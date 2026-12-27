import SwiftUI
import CalMirrorKit
#if os(macOS)
import ServiceManagement
#endif

/// Shared view-model for both apps. Cross-platform logic lives here; the only
/// platform-specific bits are the macOS sync loop + login item (`#if os(macOS)`).
/// iOS drives syncs on-open / pull-to-refresh and schedules `BGAppRefreshTask`
/// from the app scene, so it needs no loop here.
@MainActor
final class Store: ObservableObject {
    @Published var config = Config.empty
    @Published var statuses: [String: MirrorResult] = [:]
    @Published var calendars: [CalendarInfo] = []
    @Published var access = false
    @Published var lastRun: Date?
    @Published var syncing = false
    /// Requests collected and not yet answered. The queue is the service's;
    /// this is what this device currently knows of it, and it is what the
    /// notification actions resolve an id against.
    @Published var pendingRequests: [IncomingRequest] = []
    /// See `findRecoverableRequestPage()`.
    @Published var recoverableSlug: String?
    /// Set when an accept found the slot taken. Presenting it is the UI's.
    @Published var conflict: RequestConflict?
    /// A request the owner tapped through to from a notification.
    @Published var openedRequestID: String?
    /// The hostnames this page answers on, as the service last reported them.
    @Published var claimedDomains: [AskwhenClient.ClaimedDomain] = []
    @Published var domainsBusy = false
    @Published var domainError: String?
    /// What StoreKit says is owned. Read from the device's own cache, so
    /// holding it costs no network; `.none` until the setup is opened.
    @Published var subscriptionState: SubscriptionState = .none
    #if os(macOS)
    @Published var launchAtLogin = false
    /// The last pass of each rule. Rules run on the Mac only (2.1).
    @Published var ruleResults: [String: RuleResult] = [:]
    /// Whether the change observer is actually up, so the UI can tell a working
    /// realtime setup from one that merely has the switch on.
    @Published var observing = false
    private var loop: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var scheduler = SyncScheduler()
    private var observerToken: NSObjectProtocol?
    #endif

    // Not private: the request page's preview derives slots against these same
    // calendars, and it must ask the one engine rather than stand up a second
    // EventKit store. `busyIntervals` is the only thing it uses, and that is
    // where title, location, attendees and account already stop.
    let engine = MirrorEngine()

    /// Config lives in the app container's Application Support (sandbox-safe).
    /// `nonisolated` so background code (iOS `BackgroundSync`) can read it too.
    nonisolated static var configURL: URL {
        let dir = try! FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return dir.appendingPathComponent("config.json")
    }

    /// What each rule has placed and what the owner has deleted since.
    nonisolated static var ruleStateURL: URL {
        configURL.deletingLastPathComponent().appendingPathComponent("rule-state.json")
    }

    /// `-CalMirrorFixture`: a synthetic Mac for captures. EventKit is never
    /// asked, nothing is saved, and the sync loop never starts. Debug-only;
    /// see `MacFixture`.
    #if DEBUG
    let fixture = MacFixture.isRequested
    #else
    let fixture = false
    #endif

    init() {
        #if DEBUG
        if fixture {
            config = MacFixture.config
            calendars = MacFixture.calendars
            statuses = MacFixture.statuses
            access = true
            lastRun = Date().addingTimeInterval(-140)
            return
        }
        #endif
        config = ConfigStore.load(from: Store.configURL)
        lastRun = UserDefaults.standard.object(forKey: "lastRun") as? Date
        #if os(macOS)
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        scheduleTimer()
        #endif
        Task { await bootstrap() }
    }

    func bootstrap() async {
        guard !fixture else { return }
        access = await engine.requestAccess()
        if access {
            calendars = engine.calendars()
            pinCalendars()
            await syncNow()
        }
        // Only once a page exists. StoreKit's update stream is local, but
        // starting it for an owner who never opted in would still be this app
        // reaching for something it has no business touching — and the slug is
        // the honest test of whether they opted in.
        if config.requestPage?.slug.isEmpty == false {
            Task { await watchSubscription() }
            await refreshSubscription()
        }
        findRecoverableRequestPage()
    }

    /// Fill in calendar identifiers a config saved before they were stored,
    /// and catch up titles after a rename (`Config.pinningCalendars`). Saves
    /// only when something changed.
    func pinCalendars() {
        let pinned = config.pinningCalendars(calendars)
        guard pinned != config else { return }
        config = pinned
        save()
    }

    func save() {
        // The synthetic Mac must never write over the real container's config.
        guard !fixture else { return }
        try? ConfigStore.save(config, to: Store.configURL)
        #if os(macOS)
        scheduleTimer()
        #endif
    }

    func syncNow() async {
        guard access, !syncing, !fixture else { return }
        syncing = true
        let cfg = config
        // Reuse the ONE long-lived engine/store (not a fresh one per sync): a
        // persistent EKEventStore stays warm, and the engine's per-mirror
        // stability guard needs its baseline count to persist across syncs.
        let eng = engine
        eng.refreshSources()
        #if os(macOS)
        // Before the mirrors, so they copy this cycle's events in this cycle.
        await runRules(cfg)
        #endif
        let results = await Task.detached { eng.syncAll(cfg) }.value
        statuses = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        lastRun = Date()
        UserDefaults.standard.set(lastRun, forKey: "lastRun")
        syncing = false
    }

    // MARK: Config edits

    func addMirror() {
        config.mirrors.append(Mirror(id: freshMirrorId(),
            name: "New mirror", source: CalRef(title: ""), dest: CalRef(title: "")))
        save()
    }
    /// Unique mirror id. The old timestamp-second scheme collided when two mirrors
    /// were added within the same second, making them share a marker tag.
    private func freshMirrorId() -> String {
        func gen() -> String { "m\(UUID().uuidString.prefix(12))" }
        var id = gen()
        while config.mirrors.contains(where: { $0.id == id }) { id = gen() }
        return id
    }
    func delete(id: String) { config.mirrors.removeAll { $0.id == id }; save() }
    func delete(_ id: String) { delete(id: id) }
    func togglePause() { config.paused.toggle(); save() }
    func toggleDedupe() { config.dedupeDestinations.toggle(); save() }
    func setInterval(_ seconds: Int) { config.intervalSeconds = seconds; save() }
    func toggleEnabled(_ id: String) {
        if let i = config.mirrors.firstIndex(where: { $0.id == id }) { config.mirrors[i].enabled.toggle(); save() }
    }
    func toggleHeartbeat(_ id: String) {
        if let i = config.mirrors.firstIndex(where: { $0.id == id }) { config.mirrors[i].showHeartbeat.toggle(); save() }
    }

    // MARK: Reverse-direction guard (both names, one implementation)

    func reverseConflict(source: CalRef, dest: CalRef, excluding id: String) -> Mirror? {
        engine.reverseConflict(source: source, dest: dest, in: config.mirrors, excluding: id)
    }
    func wouldReverse(source: CalRef, dest: CalRef, excluding id: String) -> Mirror? {
        reverseConflict(source: source, dest: dest, excluding: id)
    }

    // MARK: Health (menu-bar icon / status text)

    var headline: String {
        if config.paused { return "Paused" }
        guard let last = lastRun else { return "No sync yet" }
        let rel = RelativeDateTimeFormatter(); rel.unitsStyle = .short
        return "Last sync \(rel.localizedString(for: last, relativeTo: Date()))"
    }
    // What the menu-bar icon shows. Rows inside the menu keep their SF Symbols
    // (iconFor) — a face next to a line of text reads worse than a checkmark.
    #if os(macOS)
    var menuBarState: MenuBarState {
        if config.paused { return .paused }
        let enabled = config.mirrors.filter { $0.enabled }
        if enabled.isEmpty { return .unconfigured }
        let icons = enabled.map { iconFor($0.id) }
        if icons.contains("xmark.octagon.fill") { return .failing }
        // Stale and never-run both fold into degraded: either way the mirror is
        // not known to be current.
        if icons.contains("exclamationmark.triangle.fill") { return .degraded }
        if icons.contains("questionmark.circle") { return .degraded }
        return .ok
    }
    #endif
    func iconFor(_ id: String) -> String {
        if config.paused { return "pause.circle" }
        guard let s = statuses[id] else { return "questionmark.circle" }
        if let e = s.error, !e.isEmpty { return "xmark.octagon.fill" }
        if s.note == "disabled" { return "minus.circle" }
        if !s.ok { return "xmark.octagon.fill" }
        if let last = lastRun, Date().timeIntervalSince(last) > Double(config.intervalSeconds) * 2 + 120 {
            return "exclamationmark.triangle.fill"
        }
        return "checkmark.circle.fill"
    }

    // MARK: macOS-only (rules, sync loop + login item)

    #if os(macOS)
    private func runRules(_ cfg: Config) async {
        guard !cfg.rules.isEmpty else { ruleResults = [:]; return }
        let eng = engine
        let outcome = await Task.detached { () -> Result<[RuleResult], Error> in
            Result {
                // Unreadable is not empty: without the record, every event the
                // owner has deleted would be put back. So nothing runs.
                let before = try RuleStateStore.load(from: Store.ruleStateURL)
                let pass = eng.syncRules(cfg, states: before)
                if pass.states != before { try RuleStateStore.save(pass.states, to: Store.ruleStateURL) }
                return pass.results
            }
        }.value
        switch outcome {
        case .success(let results):
            ruleResults = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        case .failure(let error):
            ruleResults = Dictionary(cfg.rules.map {
                ($0.id, RuleResult(id: $0.id, name: $0.name,
                                   error: "The record of placed events could not be used: \(error.localizedDescription)"))
            }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// The same three-way decision the standalone daemon makes — debounced
    /// calendar changes, a minimum gap between change-driven runs, and the
    /// scheduled floor — rather than a fixed repeating Timer.
    ///
    /// The floor never goes away. EKEventStoreChanged is best-effort: subscribed
    /// ICS feeds refresh without announcing it and sleep drops notifications
    /// outright, so without a backstop a missed notification means a mirror
    /// stale forever with nothing to notice. With realtime on, the floor is
    /// pinned to five minutes and the configured interval steps aside.
    func scheduleTimer() {
        loop?.cancel()
        applyObserver()
        guard !config.paused else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let wait = await self.step()
                guard wait > 0 else { continue }
                await self.nap(wait)
            }
        }
    }

    /// One pass: decide, and either sync or report how long to wait.
    private func step() async -> TimeInterval {
        switch scheduler.decide(now: Date(), intervalSeconds: config.effectiveIntervalSeconds) {
        case .sync:
            await syncNow()
            // Every few minutes and after each sync, per the settled pace.
            await collectRequests()
            let done = Date()
            // Order matters: open the self-write window BEFORE clearing the
            // pending burst, so an echo of our own writes landing in between is
            // suppressed rather than scheduling the cycle that just finished all
            // over again.
            scheduler.noteWrite(at: done)
            scheduler.noteSyncFinished(at: done)
            return 0
        case .wait(let seconds):
            return seconds
        }
    }

    /// Sleep, but let a calendar change cut it short.
    private func nap(_ seconds: TimeInterval) async {
        // Explicitly Task<Void, Never>: `try?` would make the closure return
        // Void? and the type would not match `sleeper`.
        let t = Task<Void, Never> {
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { }
        }
        sleeper = t
        await t.value          // returns immediately once cancelled
        sleeper = nil
    }

    /// Follow the config: realtime can be switched on or off at any time.
    private func applyObserver() {
        let wanted = config.realtime && !config.paused
        if wanted, observerToken == nil {
            observerToken = engine.observeChanges { [weak self] in
                Task { @MainActor in self?.noteCalendarChange() }
            }
            observing = true
        } else if !wanted, let token = observerToken {
            engine.stopObserving(token)
            observerToken = nil
            observing = false
        }
    }

    private func noteCalendarChange() {
        // Only interrupt the wait for a change we actually intend to act on —
        // our own write echoing back should not even wake us.
        if scheduler.noteChange(at: Date()) { sleeper?.cancel() }
    }

    func toggleRealtime() {
        config.realtime.toggle()
        save()
    }
    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { NSLog("SMAppService error: \(error)") }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }
    #endif
}
