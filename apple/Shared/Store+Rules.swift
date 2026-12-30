import SwiftUI
import UserNotifications
import CalMirrorKit

/// The one place that reads and writes the record of placed events, so a pass
/// and a button pressed during it cannot overwrite each other's.
actor RuleDesk {
    private let engine: MirrorEngine
    private let url: URL
    init(engine: MirrorEngine, url: URL) { self.engine = engine; self.url = url }

    struct Pass: Sendable {
        var results: [RuleResult]
        /// What to tell the owner is coming.
        var notices: [(rule: Rule, occurrence: RuleOccurrence)] = []
    }

    /// `mayNotify` is false while notifications are not allowed; nothing is
    /// then marked as said.
    /// `only` names the rules this device writes; nil is all of them. The
    /// others get a preview, so their dates show here too.
    func run(_ config: Config, only: Set<String>?, mayNotify: Bool, now: Date = Date()) throws -> Pass {
        // Unreadable is not empty: without the record, every event the owner
        // has deleted would be put back. So this throws and nothing runs.
        let before = try RuleStateStore.load(from: url)
        let pass = engine.syncRules(config, states: before, now: now, only: only)
        var states = pass.states
        var out = Pass(results: pass.results)
        if let only {
            for (i, rule) in config.rules.enumerated() where rule.enabled && !only.contains(rule.id) {
                out.results[i].occurrences = engine.previewRule(rule, state: before[rule.id] ?? RuleState(), now: now).occurrences
            }
        }
        if mayNotify {
            for (rule, result) in zip(config.rules, pass.results) where result.ok && only?.contains(rule.id) != false {
                let state = states[rule.id] ?? RuleState()
                for o in RulePlanner.notices(rule, result.occurrences, state: state, now: now) {
                    out.notices.append((rule, o))
                    states[rule.id, default: RuleState()].noticed.insert(o.day)
                }
            }
        }
        if states != before { try RuleStateStore.save(states, to: url) }
        return out
    }

    func states() throws -> [String: RuleState] { try RuleStateStore.load(from: url) }
    func replace(_ states: [String: RuleState]) throws { try RuleStateStore.save(states, to: url) }

    func preview(_ rule: Rule) -> RuleResult {
        do { return engine.previewRule(rule, state: try state(of: rule.id)) }
        catch { return RuleResult(id: rule.id, name: rule.name, error: error.localizedDescription) }
    }

    func upcoming(_ rule: Rule) throws -> Int { engine.upcomingRuleEvents(rule, state: try state(of: rule.id)) }

    func putBack(_ day: CalendarDay, rule id: String) throws {
        try update { $0[id]?.removed.remove(day) }
    }

    func reapply(_ rule: Rule) throws {
        let next = try engine.reapplyRule(rule, state: try state(of: rule.id))
        try update { $0[rule.id] = next }
    }

    /// Takes the upcoming events out, then forgets the rule.
    func remove(_ rule: Rule) throws {
        _ = try engine.removeRuleEvents(rule, state: try state(of: rule.id))
        try update { $0[rule.id] = nil }
    }

    private func state(of id: String) throws -> RuleState {
        try RuleStateStore.load(from: url)[id] ?? RuleState()
    }

    private func update(_ change: (inout [String: RuleState]) -> Void) throws {
        var states = try RuleStateStore.load(from: url)
        change(&states)
        try RuleStateStore.save(states, to: url)
    }
}

extension Store {
    func rule(_ id: String) -> Rule? { config.rules.first { $0.id == id } }

    // MARK: The pass

    /// Called by `syncNow`, before the mirrors.
    func runRules(_ cfg: Config) async {
        guard !cfg.rules.isEmpty else { ruleResults = [:]; return }
        let only = myRules
        #if os(macOS)
        // Turned on from the phone, a rule has never asked here.
        if cfg.rules.contains(where: { $0.enabled && $0.noticeDays > 0 && only?.contains($0.id) != false }) {
            Task { await RuleNotifications.askOnce() }
        }
        #endif
        let mayNotify = await RequestNotifications.authorization() == .authorized
        do {
            let pass = try await ruleDesk.run(cfg, only: only, mayNotify: mayNotify)
            ruleResults = Dictionary(pass.results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for n in pass.notices { RuleNotifications.post(n.rule, n.occurrence) }
        } catch {
            ruleResults = Dictionary(cfg.rules.map {
                ($0.id, RuleResult(id: $0.id, name: $0.name,
                                   error: "The record of placed events could not be used: \(error.localizedDescription)"))
            }, uniquingKeysWith: { a, _ in a })
        }
        for id in rulePreviews.keys { await refreshPreview(id) }
    }

    /// Take out what rules deleted on another device have left behind, where
    /// that device did not have the calendar.
    func sweepRules() async {
        guard !sweeps.isEmpty, duties != nil, !holdsBack else { return }
        let mine = Runner.duties(Config(rules: sweeps), names: cloud.state.names, devices: devices,
                                 writer: cloud.state.writer, now: Date()).rules(of: myID)
        for rule in sweeps where mine.contains(rule.id) {
            guard (try? await ruleDesk.remove(rule)) != nil else { continue }
            cloud.state.swept(rule.id)
        }
        sweeps = []
    }

    /// Something the owner pressed. It waits for a running sync to finish, and
    /// keeps one from starting, because both write through the same store.
    func whileIdle(_ work: () async throws -> Void) async rethrows {
        while syncing { try? await Task.sleep(for: .milliseconds(200)) }
        syncing = true
        defer { syncing = false }
        try await work()
    }

    /// Act on a change to a rule now. The mirrors follow at their next sync.
    private func runRulesNow() async {
        guard access, !fixture, !config.paused else { return }
        await whileIdle {
            await share()
            await runRules(config)
            await share()
        }
    }

    // MARK: What the window does

    @discardableResult
    func addRule(_ preset: RulePreset) -> String {
        var id: String
        repeat { id = "r\(UUID().uuidString.prefix(12))" } while rule(id) != nil
        config.rules.append(preset.rule(id: id, calendars: calendars, today: CalendarDay(Date(), in: .current)))
        save()
        return id
    }

    /// Every edit in the rule's form comes through here. The first one since
    /// the owner last decided keeps what the rule was, so the form can offer to
    /// bring placed events along.
    func updateRule(_ rule: Rule) {
        guard let i = config.rules.firstIndex(where: { $0.id == rule.id }), config.rules[i] != rule else { return }
        let old = config.rules[i]
        if ruleBaselines[rule.id] == nil, placedCount(rule.id) > 0 { ruleBaselines[rule.id] = old }
        config.rules[i] = rule
        save()
        if rule.enabled, !old.enabled {
            Task {
                if rule.noticeDays > 0 { await RuleNotifications.askOnce() }
                await runRulesNow()
                await refreshPreview(rule.id)
            }
        }
    }

    /// How many placed events still look the way the rule did before it was
    /// edited. 0 when there is nothing to ask.
    func outdatedEvents(_ rule: Rule) -> Int {
        guard let was = ruleBaselines[rule.id], rule.placesDifferently(from: was) else { return 0 }
        return placedCount(rule.id)
    }

    /// Placed and not begun.
    func placedCount(_ id: String) -> Int {
        let now = Date()
        return (rulePreviews[id] ?? ruleResults[id])?.occurrences.filter { $0.status == .placed && $0.start > now }.count ?? 0
    }

    func keepPlaced(_ id: String) { ruleBaselines[id] = nil }

    func changePlaced(_ id: String) async {
        guard let rule = rule(id), !fixture else { return }
        do {
            try await whileIdle { try await ruleDesk.reapply(rule) }
            ruleBaselines[id] = nil
            await runRulesNow()
            await refreshPreview(id)
        } catch { ruleProblem = error.localizedDescription }
    }

    func skipRuleDay(_ id: String, _ day: CalendarDay, _ skip: Bool = true) async {
        guard let i = config.rules.firstIndex(where: { $0.id == id }) else { return }
        config.rules[i].skippedDays.removeAll { $0 == day }
        if skip { config.rules[i].skippedDays = (config.rules[i].skippedDays + [day]).sorted() }
        // Dates long gone would otherwise pile up in the file.
        let old = CalendarDay(Date(), in: .current) - 30
        config.rules[i].skippedDays.removeAll { $0 < old }
        save()
        if config.rules[i].enabled { await runRulesNow() }
        await refreshPreview(id)
    }

    /// The owner deleted this one and wants it after all.
    func putBack(_ id: String, _ day: CalendarDay) async {
        guard !fixture else { return }
        do { try await whileIdle { try await ruleDesk.putBack(day, rule: id) } }
        catch { ruleProblem = error.localizedDescription; return }
        await runRulesNow()
        await refreshPreview(id)
    }

    func refreshPreview(_ id: String) async {
        guard let rule = rule(id) else { rulePreviews[id] = nil; return }
        #if DEBUG
        if fixture { rulePreviews[id] = MacFixture.preview(rule); return }
        #endif
        // Not here: the screen says who runs it.
        guard access, !isMissing(rule) else { rulePreviews[id] = nil; return }
        let result = await ruleDesk.preview(rule)
        // Edited meanwhile: another refresh is on its way.
        if self.rule(id) == rule { rulePreviews[id] = result }
    }

    func upcomingEvents(_ rule: Rule) async -> Int {
        if fixture || isMissing(rule) { return placedCount(rule.id) }
        return (try? await ruleDesk.upcoming(rule)) ?? placedCount(rule.id)
    }

    /// Deletes the rule and its upcoming events. If the calendar refuses, the
    /// rule stays, since without it nothing would know those events.
    func removeRule(_ id: String) async -> Bool {
        guard let rule = rule(id) else { return true }
        if !fixture {
            if isMissing(rule) {
                // Its events are in a calendar that only another device can reach.
                cloud.state.deleteAndSweep(rule)
            } else {
                do { try await whileIdle { try await ruleDesk.remove(rule) } }
                catch { ruleProblem = error.localizedDescription; return false }
                if cloud.isOn { cloud.state.swept(id) }
            }
        }
        config.rules.removeAll { $0.id == id }
        ruleResults[id] = nil; rulePreviews[id] = nil; ruleBaselines[id] = nil
        save()
        return true
    }

    func ruleAvailabilities(_ rule: Rule) -> [Rule.Availability] {
        if fixture { return [.busy, .free] }
        return engine.availabilities(in: rule.target)
    }

    // MARK: Health

    func ruleIcon(_ rule: Rule) -> String {
        if config.paused { return "pause.circle" }
        if !rule.enabled { return "minus.circle" }
        if rule.problem != nil { return "xmark.octagon.fill" }
        if let duties, duties.rules[rule.id] == nil { return "questionmark.circle" }
        if elsewhere(rule: rule.id) != nil { return "checkmark.circle.fill" }
        guard let r = ruleResults[rule.id] else { return "questionmark.circle" }
        return r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill"
    }

    /// The next date that is, or will be, on the calendar.
    func nextDay(_ rule: Rule) -> CalendarDay? {
        guard rule.enabled else { return nil }
        return ruleResults[rule.id]?.occurrences.first {
            switch $0.status {
            case .placed, .due, .pending: return $0.end > Date()
            default: return false
            }
        }?.day
    }
}

// MARK: - Notifications

/// "Monday, Jan 25 will be blocked on Work", a few days before it is. This is
/// where a trip gets caught: those are rarely on a calendar three weeks out.
enum RuleNotifications {
    static let skipId = "rule.skip"
    static let keepId = "rule.keep"

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: "rule.pending", actions: [
            UNNotificationAction(identifier: skipId, title: "Skip This One"),
            UNNotificationAction(identifier: keepId, title: "Keep"),
        ], intentIdentifiers: [])
    }

    static func askOnce() async {
        guard await RequestNotifications.authorization() == .notDetermined else { return }
        await RequestNotifications.requestPermission()
    }

    static func post(_ rule: Rule, _ o: RuleOccurrence) {
        guard case .pending(let placedOn) = o.status else { return }
        // Registering replaces every category at once, so there is one place
        // that does it, with both kinds.
        RequestNotifications.registerCategory()
        let content = UNMutableNotificationContent()
        let busy = rule.availability != .free
        content.title = "\(o.day.formatted("EEEEMMMd")) will be \(busy ? "blocked" : "marked") on \(rule.target.title)"
        content.body = "“\(rule.title.isEmpty ? rule.name : rule.title)” goes on your calendar \(placedOn.formatted("MMMd"))."
        content.categoryIdentifier = category.identifier
        content.userInfo = ["ruleID": rule.id, "ruleDay": o.day.description]
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "rule-\(rule.id)-\(o.day)", content: content, trigger: nil))
    }
}

extension CalendarDay {
    /// In the owner's language and order, from a template such as "EEEMMMd".
    func formatted(_ template: String) -> String {
        let utc = TimeZone(identifier: "UTC")!
        let f = DateFormatter()
        f.timeZone = utc
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: at(minute: 720, in: utc))
    }
}
