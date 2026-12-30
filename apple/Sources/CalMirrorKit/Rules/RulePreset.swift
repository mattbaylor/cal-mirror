import Foundation

/// Starting points for a rule. Each fills in every part, so a new rule is a
/// thing to adjust and not a form to complete. All of them start turned off:
/// nothing reaches a calendar until the owner has seen the dates.
public enum RulePreset: String, CaseIterable, Identifiable, Sendable {
    case dayOff, everyOtherFriday, focusBlock, lunchHold, allDayMarker, blank
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dayOff: return "Day Off Every Week"
        case .everyOtherFriday: return "Every Other Friday Off"
        case .focusBlock: return "Focus Block"
        case .lunchHold: return "Lunch Hold"
        case .allDayMarker: return "All-Day Marker"
        case .blank: return "Blank Rule"
        }
    }

    /// `calendars` is what the device has: a holiday calendar among them goes
    /// into the “unless” of the days off. No target is guessed.
    public func rule(id: String, calendars: [CalendarInfo], today: CalendarDay,
                     timeZone: String = TimeZone.current.identifier) -> Rule {
        var r = Rule(id: id, name: "New rule", enabled: false, timeZone: timeZone,
                     target: CalRef(title: ""), title: "")
        let holidays = calendars.first { $0.title.localizedCaseInsensitiveContains("holiday") }
        func unlessHoliday(_ scope: SkipCondition.Scope) -> [SkipCondition] {
            holidays.map { [SkipCondition(calendars: [CalRef($0)], match: .allDay, scope: scope)] } ?? []
        }
        switch self {
        case .dayOff:
            r.name = "Mondays off"; r.title = "Out"
            r.schedule = RuleSchedule(weekdays: [2])
            r.startMinute = 8 * 60; r.endMinute = 18 * 60
            r.hideFromMirrors = true; r.hideFromAskWhen = true
            r.unless = unlessHoliday(.sameWeek)
        case .everyOtherFriday:
            r.name = "Every other Friday off"; r.title = "Out"
            // Counting from the coming Friday; the editor can shift it a week.
            let friday = (0..<7).map { today + $0 }.first { $0.weekday == 6 } ?? today
            r.schedule = RuleSchedule(weekdays: [6], everyWeeks: 2, anchor: friday)
            r.startMinute = 8 * 60; r.endMinute = 17 * 60
            r.hideFromMirrors = true; r.hideFromAskWhen = true
            r.unless = unlessHoliday(.sameDay)
        case .focusBlock:
            r.name = "Focus"; r.title = "Focus"
            r.schedule = RuleSchedule(weekdays: [3, 5]); r.leadDays = 14
            r.startMinute = 9 * 60; r.endMinute = 11 * 60
            r.conflict.policy = .skip; r.placement = .live; r.noticeDays = 0
        case .lunchHold:
            r.name = "Lunch"; r.title = "Lunch"
            r.schedule = RuleSchedule(weekdays: [2, 3, 4, 5, 6]); r.leadDays = 14
            r.startMinute = 12 * 60; r.endMinute = 13 * 60
            r.conflict.policy = .skip; r.placement = .live; r.noticeDays = 0
        case .allDayMarker:
            r.name = "Working from home"; r.title = "Working from home"
            r.schedule = RuleSchedule(weekdays: [6]); r.leadDays = 28
            r.allDay = true; r.availability = .free; r.noticeDays = 0
        case .blank:
            break
        }
        return r
    }
}

/// One-line descriptions of a rule, as `MirrorSummary` has for a mirror.
public enum RuleSummary {
    public static func when(_ r: Rule) -> String {
        let time = r.allDay ? "all day" : "\(MirrorSummary.clock(r.startMinute))–\(MirrorSummary.clock(r.endMinute))"
        return "\(days(r.schedule)), \(time) · \(ahead(r.leadDays))"
    }

    /// The sidebar's line: which days, and how far ahead.
    public static func row(_ r: Rule) -> String { "\(days(r.schedule)) · \(ahead(r.leadDays))" }

    public static func days(_ s: RuleSchedule) -> String {
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let picked = Array(Set(s.weekdays.filter { (1...7).contains($0) })).sorted()
        switch s.kind {
        case .weekly:
            if picked.isEmpty { return "No days yet" }
            if picked.count == 1 {
                let name = names[picked[0] - 1]
                switch s.everyWeeks {
                case ...1: return "Every \(name)"
                case 2: return "Every other \(name)"
                default: return "\(name) every \(s.everyWeeks) weeks"
                }
            }
            let list = MirrorSummary.dayList(picked)
            let text = list == "every day" ? "Every day" : list
            return s.everyWeeks > 1 ? "\(text) every \(s.everyWeeks) weeks" : text
        case .monthly:
            if picked.isEmpty || s.ordinals.isEmpty { return "No days yet" }
            let which = s.ordinals.map { [1: "1st", 2: "2nd", 3: "3rd", 4: "4th", 5: "5th", -1: "Last"][$0] ?? "\($0)th" }
            return "\(which.joined(separator: ", ")) \(picked.map { names[$0 - 1] }.joined(separator: ", ")) of the month"
        case .dates:
            return s.dates.isEmpty ? "No dates yet" : s.dates.count == 1 ? "1 date" : "\(s.dates.count) dates"
        }
    }

    public static func ahead(_ days: Int) -> String {
        if days <= 0 { return "on the day" }
        if days % 7 == 0 { return days == 7 ? "1 week ahead" : "\(days / 7) weeks ahead" }
        return days == 1 ? "1 day ahead" : "\(days) days ahead"
    }

    public static func unless(_ r: Rule) -> String {
        guard let first = r.unless.first else { return "Nothing keeps it from being placed" }
        let more = r.unless.count - 1
        return condition(first) + (more > 0 ? ", or \(more) more" : "")
    }

    static func condition(_ c: SkipCondition) -> String {
        let what: String
        switch c.match {
        case .anyEvent: what = "Any event"
        case .allDay: what = "Any all-day event"
        case .multiDay: what = "Any event over several days"
        case .titleContains: what = "“\(c.text)” in a title"
        case .tag: what = "Tagged \(c.text.hasPrefix("#") ? c.text : "#" + c.text)"
        }
        let place = c.calendars.isEmpty ? "no calendar yet"
            : c.calendars.count == 1 ? c.calendars[0].title : "\(c.calendars.count) calendars"
        let near: String
        switch c.scope {
        case .sameDay: near = "that day"
        case .sameWeek: near = "that week"
        case .withinDays: near = c.days == 1 ? "within a day" : "within \(c.days) days"
        }
        return "\(what) on \(place), \(near)"
    }

    public static func visibility(_ r: Rule) -> String {
        switch (r.hideFromMirrors, r.hideFromAskWhen) {
        case (true, true): return "Hidden from mirrors and AskWhen.me"
        case (true, false): return "Hidden from mirrors"
        case (false, true): return "Hidden from AskWhen.me"
        case (false, false): return "Mirrored, and busy on AskWhen.me"
        }
    }

    public static func advanced(_ r: Rule) -> String {
        [r.conflict.policy == .skip ? "Not placed if busy" : "Placed even if busy",
         r.placement == .live ? "taken back if something comes up" : "stays once placed",
         r.noticeDays > 0 ? "tells you \(r.noticeDays) day\(r.noticeDays == 1 ? "" : "s") before" : "no notification"]
            .joined(separator: " · ")
    }

    /// Heads the list of dates to come.
    public static func ahead(_ rule: Rule) -> String {
        let weeks = max(RulePlanner.previewDays, rule.leadDays) / 7
        return "\(rule.enabled ? "What this rule will do" : "Preview") · next \(weeks) weeks"
    }

    /// Goes above the dates of a rule that is off: what they are not. Nil when
    /// it is on. `placed` counts the events it left behind when it was on.
    public static func preview(_ rule: Rule, placed: Int) -> (title: String, detail: String)? {
        guard !rule.enabled else { return nil }
        guard placed > 0 else {
            return ("Nothing is on your calendar yet", "What the rule would do if you turned it on.")
        }
        return ("This rule is off", "\(placed) event\(placed == 1 ? "" : "s") it placed earlier \(placed == 1 ? "is" : "are") still there. The other dates show what it would do.")
    }

    /// Goes below the dates of a rule that is on.
    public static let placedKey = "Only the dates with a green check are on your calendar now."

    /// What becomes of one date. `on` formats a day, "Jan 4". A rule that is
    /// off says "would", so that its preview is not read as events that exist.
    public static func status(_ o: RuleOccurrence, enabled: Bool, on format: (CalendarDay) -> String) -> String {
        switch o.status {
        case .placed: return "On your calendar"
        case .due: return enabled ? "Will be placed at the next sync" : "Would be placed right away"
        case .pending(let day): return "\(enabled ? "Will" : "Would") be placed \(format(day))"
        case .skipped(let title, let calendar): return "\(enabled ? "Skipped" : "Would be left out"): \(title) on \(calendar)"
        case .skippedByYou: return "Skipped by you"
        case .conflict(let title, let calendar): return "\(enabled ? "Not placed" : "Would not be placed"): “\(title)” on \(calendar) is in the way"
        case .removedByYou: return "You deleted it"
        case .notScheduled: return "No longer one of this rule's days"
        }
    }
}

extension Rule {
    /// Whether an event placed under `other` would look different now. Who may
    /// see it is left out: that follows the rule by itself.
    public func placesDifferently(from other: Rule) -> Bool {
        func strip(_ r: Rule) -> Rule {
            var s = r
            s.title = r.title.isEmpty ? r.name : r.title
            s.name = ""; s.enabled = true; s.leadDays = 0
            s.hideFromMirrors = false; s.hideFromAskWhen = false
            s.unless = []; s.conflict = ConflictRule(); s.placement = .fixed
            s.skippedDays = []; s.noticeDays = 0
            return s
        }
        return strip(self) != strip(other)
    }
}
