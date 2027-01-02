#if DEBUG
import Foundation
import CalMirrorKit

/// A synthetic Mac, for captures, and in the simulator a synthetic iPhone that
/// shares its setup. Launch with `-CalMirrorFixture` and the
/// store app never asks EventKit for anything: the calendars, the mirrors and
/// their statuses all come from here, and nothing is saved.
///
/// This exists because of the rule in `appstore/README.md` — no real calendar
/// data appears in any capture — and because the store app, unlike the
/// standalone one, reads its calendar list from EventKit. On the machine that
/// takes the screenshots that list is Matt's; a picker on screen would show
/// it. Not asking is the only version of "never" that survives someone
/// forgetting. The names are the README's invented set, and `save()` is a
/// no-op under this flag so the real container's config is never overwritten
/// by a screenshot session.
///
/// Debug-only, and on iOS simulator-only: `#if DEBUG` on the file, and the argument is
/// read nowhere else, so a release build has no path that skips EventKit.
enum MacFixture {
    static let argument = "-CalMirrorFixture"

    static var isRequested: Bool {
        #if os(macOS) || targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains(argument)
        #else
        return false
        #endif
    }

    /// `-CalMirrorFixtureExpand projection|selection|advanced` — open the
    /// window with that group expanded, for the capture of it.
    static var expand: String? { value(after: "-CalMirrorFixtureExpand") }

    /// `-CalMirrorFixtureSize 940x880` — the window's content size, so each
    /// capture matches the size the store composites crop to.
    static var size: (width: Double, height: Double)? {
        guard let v = value(after: "-CalMirrorFixtureSize") else { return nil }
        let parts = v.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    /// `-CalMirrorFixtureWarning` — the first mirror reports a failure, for
    /// the capture that shows what a broken mirror looks like.
    static var wantsWarning: Bool {
        isRequested && ProcessInfo.processInfo.arguments.contains("-CalMirrorFixtureWarning")
    }

    /// `-CalMirrorFixtureSheet` — open the request-page sheet over the
    /// window, at the explainer, for the capture of AskWhen.me's look on the
    /// Mac. The fixture has no page, so that is where the sheet starts.
    static var wantsSheet: Bool {
        isRequested && ProcessInfo.processInfo.arguments.contains("-CalMirrorFixtureSheet")
    }

    /// `-CalMirrorFixtureDark` — the dark look, whatever the Mac is set to.
    static var wantsDark: Bool {
        isRequested && ProcessInfo.processInfo.arguments.contains("-CalMirrorFixtureDark")
    }

    /// `-CalMirrorFixtureRule` — open the window on the first rule.
    static var wantsRule: Bool {
        isRequested && ProcessInfo.processInfo.arguments.contains("-CalMirrorFixtureRule")
    }

    /// `-CalMirrorFixtureScreen rule|rule-off|mirror|cloud` opens the iPhone at
    /// one screen (on the Mac, `rule-off` with `-CalMirrorFixtureRule`); `welcome` shows the first-launch card on the main one.
    static var screen: String? { toured ?? value(after: "-CalMirrorFixtureScreen") }
    /// The screen `PhoneTour` is at.
    static var toured: String?

    /// Two devices that share the setup, seen from this one.
    @MainActor static func share(_ store: Store) {
        let now = Date()
        func device(_ id: String, _ name: String, _ platform: DeviceRecord.Platform, seen: TimeInterval) -> DeviceRecord {
            DeviceRecord(id: id, name: name, platform: platform, registered: now, lastSeen: now.addingTimeInterval(-seen), calendars: [])
        }
        #if os(macOS)
        let mac = device("fx-me", "Alex’s MacBook Pro", .mac, seen: 0)
        store.devices = [mac, device("fx-phone", "iPhone", .iPhone, seen: 1200)]
        #else
        let mac = device("fx-mac", "Alex’s MacBook Pro", .mac, seen: 240)
        store.devices = [mac, device("fx-me", "iPhone", .iPhone, seen: 0), device("fx-pad", "iPad", .iPad, seen: 90_000)]
        // The work account is on the Mac only.
        store.calendars.removeAll { $0.account == "Exchange" }
        // The rules are on a calendar this phone has, so that it shows their dates.
        if let personal = store.calendars.first(where: { $0.title == "Personal" }) {
            for i in store.config.rules.indices {
                store.config.rules[i].target = CalRef(personal)
                if !store.config.rules[i].conflict.calendars.isEmpty { store.config.rules[i].conflict.calendars = [CalRef(personal)] }
            }
        }
        for id in store.statuses.keys { store.statuses[id] = MirrorResult(id: id, name: "", ok: true, note: MirrorResult.elsewhere) }
        if screen == "welcome" {
            var news = SyncNews(before: Config(), state: SyncState(device: "a"), after: store.config, state: SyncState(device: "a"))
            news?.merged = 1
            store.syncNews = news
        }
        #endif
        if screen == "rule-off" { store.config.rules[0].enabled = false; store.ruleResults = [:] }
        store.writer = mac
        var duties = Runner.Duties()
        for m in store.config.mirrors { duties.mirrors[m.id] = mac }
        for r in store.config.rules { duties.rules[r.id] = mac }
        store.duties = duties
        // As the merge leaves them: with an identifier where the calendar is here.
        store.config = store.config.pinningCalendars(store.calendars)
    }

    /// The next weeks of a fixture rule: the real planner over invented
    /// events, dated from today, with one of each thing that can happen.
    static func preview(_ rule: Rule) -> RuleResult {
        var result = RuleResult(id: rule.id, name: rule.name)
        let now = Date(), zone = TimeZone.current
        let range = RulePlanner.range(of: rule, now: now)
        // Not today: whether it is still ahead would depend on the hour.
        let days = (range.lowerBound.number + 1...range.upperBound.number).map(CalendarDay.init(number:)).filter(rule.schedule.contains)
        let due = days.filter { $0 <= range.lowerBound + rule.leadDays }
        func holiday(_ title: String, _ i: Int) -> [RuleEvent] {
            guard days.indices.contains(i) else { return [] }
            return [RuleEvent(title: title, calendar: "US Holidays", start: days[i].at(minute: 0, in: zone),
                              end: (days[i] + 1).at(minute: 0, in: zone), isAllDay: true, ruleZone: zone, deviceZone: zone)]
        }
        var state = RuleState()
        if rule.enabled, rule.id == "fx-r1", due.count > 1 { state.removed = [due[1]] }
        result.occurrences = RulePlanner.plan(rule, .init(
            skipEvents: rule.unless.map { _ in holiday("Founders' Day", 2) + holiday("Harvest Festival", 6) },
            existing: !rule.enabled ? [] : Set(due.filter { !state.removed.contains($0) && !(rule.id == "fx-r1" && $0 == days[2]) }),
            state: state, now: now, deviceZone: zone))
        return result
    }

    private static func value(after flag: String) -> String? {
        guard isRequested else { return nil }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static let calendars: [CalendarInfo] = [
        CalendarInfo(title: "Work", account: "Exchange", identifier: "fx-work", writable: true),
        CalendarInfo(title: "Team On-Call", account: "Exchange", identifier: "fx-oncall", writable: true),
        CalendarInfo(title: "Personal", account: "iCloud", identifier: "fx-personal", writable: true),
        CalendarInfo(title: "Work (Copy)", account: "iCloud", identifier: "fx-copy", writable: true),
        CalendarInfo(title: "Shared Availability", account: "iCloud", identifier: "fx-shared", writable: true),
        CalendarInfo(title: "US Holidays", account: "Subscribed", identifier: "fx-holidays", writable: false),
    ]

    static var config: Config {
        var c = Config.empty
        var work = Mirror(id: "fx-m1", name: "Work → Personal",
                          source: CalRef(title: "Work", account: "Exchange"),
                          dest: CalRef(title: "Work (Copy)", account: "iCloud"))
        work.projection.titlePrefix = "[Work]"
        work.projection.sourceLink = true
        work.filters = EventFilters(declined: true, canceled: true, allDay: true, free: true,
                                    shorterThanMinutes: 15,
                                    title: .init(mode: .reject, patterns: ["Lunch", "Focus time"]),
                                    hours: .init(mode: .keep, startMinute: 8 * 60, endMinute: 18 * 60,
                                                 days: [2, 3, 4, 5, 6]))
        work.showHeartbeat = true

        var oncall = Mirror(id: "fx-m2", name: "On-Call → Personal",
                            source: CalRef(title: "Team On-Call", account: "Exchange"),
                            dest: CalRef(title: "Work (Copy)", account: "iCloud"))
        oncall.projection.titlePrefix = "[On-Call]"
        oncall.projection.title = .redact
        oncall.projection.location = false

        var busy = Mirror(id: "fx-m3", name: "Availability → Shared",
                          source: CalRef(title: "Personal", account: "iCloud"),
                          dest: CalRef(title: "Shared Availability", account: "iCloud"))
        busy.projection.title = .redact
        busy.projection.location = false
        busy.projection.availability = .busy
        busy.filters = EventFilters(allDay: true)

        c.mirrors = [work, oncall, busy]

        let today = CalendarDay(Date(), in: .current)
        var off = RulePreset.dayOff.rule(id: "fx-r1", calendars: calendars, today: today)
        off.enabled = true; off.target = CalRef(calendars[0])
        let mondays = (1...35).map { today + $0 }.filter { $0.weekday == 2 }
        off.skippedDays = [mondays[4]]
        var lunch = RulePreset.lunchHold.rule(id: "fx-r2", calendars: calendars, today: today)
        lunch.enabled = true; lunch.target = CalRef(calendars[0]); lunch.conflict.calendars = [lunch.target]
        c.rules = [off, lunch]
        return c
    }

    static var statuses: [String: MirrorResult] { [
        "fx-m1": wantsWarning
            ? MirrorResult(id: "fx-m1", name: "Work → Personal", ok: false,
                           error: "Destination calendar “Work (Copy)” is read-only — the account no longer allows writes.")
            : MirrorResult(id: "fx-m1", name: "Work → Personal", ok: true, created: 3, updated: 1, unchanged: 435),
        "fx-m2": MirrorResult(id: "fx-m2", name: "On-Call → Personal", ok: true, unchanged: 86),
        "fx-m3": MirrorResult(id: "fx-m3", name: "Availability → Shared", ok: true, updated: 2, unchanged: 22),
    ] }
}
#endif
