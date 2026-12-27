import Foundation

/// Which days a rule falls on.
public struct RuleSchedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case weekly     // chosen weekdays, every N weeks
        case monthly    // the nth chosen weekday of the month
        case dates      // exactly these dates
    }
    public var kind: Kind
    /// `Calendar` numbering, 1 = Sunday. Read by `weekly` and `monthly`.
    public var weekdays: [Int]
    public var everyWeeks: Int
    /// Any day in a week that counts, when `everyWeeks` is more than 1. It sets
    /// which weeks, not when the rule starts.
    public var anchor: CalendarDay?
    /// 1 to 5, or -1 for the last. Read by `monthly`.
    public var ordinals: [Int]
    public var dates: [CalendarDay]

    public init(kind: Kind = .weekly, weekdays: [Int] = [], everyWeeks: Int = 1,
                anchor: CalendarDay? = nil, ordinals: [Int] = [], dates: [CalendarDay] = []) {
        self.kind = kind; self.weekdays = weekdays; self.everyWeeks = everyWeeks
        self.anchor = anchor; self.ordinals = ordinals; self.dates = dates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
        everyWeeks = try c.decodeIfPresent(Int.self, forKey: .everyWeeks) ?? 1
        anchor = try c.decodeIfPresent(CalendarDay.self, forKey: .anchor)
        ordinals = try c.decodeIfPresent([Int].self, forKey: .ordinals) ?? []
        dates = try c.decodeIfPresent([CalendarDay].self, forKey: .dates) ?? []
    }

    public func contains(_ day: CalendarDay) -> Bool {
        switch kind {
        case .weekly:
            guard weekdays.contains(day.weekday) else { return false }
            guard everyWeeks > 1 else { return true }
            guard let anchor else { return false }
            return CalendarDay.mod(day.week - anchor.week, everyWeeks) == 0
        case .monthly:
            guard weekdays.contains(day.weekday) else { return false }
            return ordinals.contains(day.ordinalInMonth)
                || (ordinals.contains(-1) && day.isLastOfItsWeekdayInMonth)
        case .dates:
            return dates.contains(day)
        }
    }
}

/// One "unless": leave a date alone when a matching event sits near it.
public struct SkipCondition: Codable, Equatable, Sendable {
    public enum Match: String, Codable, Sendable { case anyEvent, titleContains, tag, allDay, multiDay }
    public enum Scope: String, Codable, Sendable { case sameDay, sameWeek, withinDays }

    public var calendars: [CalRef]
    public var match: Match
    /// The words or the #tag, for the two matches that need them.
    public var text: String
    public var scope: Scope
    /// How far either side of the date `withinDays` looks.
    public var days: Int

    public init(calendars: [CalRef], match: Match = .anyEvent, text: String = "",
                scope: Scope = .sameDay, days: Int = 1) {
        self.calendars = calendars; self.match = match; self.text = text
        self.scope = scope; self.days = days
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        calendars = try c.decode([CalRef].self, forKey: .calendars)
        match = try c.decodeIfPresent(Match.self, forKey: .match) ?? .anyEvent
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        scope = try c.decodeIfPresent(Scope.self, forKey: .scope) ?? .sameDay
        days = try c.decodeIfPresent(Int.self, forKey: .days) ?? 1
    }

    /// `days`, kept to what the engine will read events for.
    var reach: Int { min(max(days, 0), 60) }
    var needsText: Bool { match == .titleContains || match == .tag }

    func matches(_ ev: RuleEvent, on day: CalendarDay) -> Bool {
        switch scope {
        case .sameDay:
            guard ev.firstDay <= day, day <= ev.lastDay else { return false }
        case .sameWeek:
            guard ev.firstDay.week <= day.week, day.week <= ev.lastDay.week else { return false }
        case .withinDays:
            guard ev.firstDay <= day + reach, day - reach <= ev.lastDay else { return false }
        }
        switch match {
        case .anyEvent: return true
        case .allDay: return ev.isAllDay
        case .multiDay: return ev.firstDay < ev.lastDay
        case .tag: return ev.tags.matchesAny([text])
        case .titleContains:
            let words = text.trimmingCharacters(in: .whitespaces)
            return !words.isEmpty && ev.title.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// What to do when something busy is already in the way.
public struct ConflictRule: Codable, Equatable, Sendable {
    public enum Policy: String, Codable, Sendable { case createAnyway, skip }
    public var policy: Policy
    /// Where to look. Read only when the policy is `skip`.
    public var calendars: [CalRef]
    public init(policy: Policy = .createAnyway, calendars: [CalRef] = []) {
        self.policy = policy; self.calendars = calendars
    }
}

/// An event the app places by itself, on a schedule. See
/// `apple/design/rules-and-sync.md`.
///
/// Decoding is lenient about what is absent and strict about what is wrong: a
/// malformed "unless" read as "no unless" would put events in a calendar the
/// owner had asked to leave alone. A rule that does not decode is dropped by
/// `Config`, and does nothing.
public struct Rule: Codable, Identifiable, Equatable, Sendable {
    public enum Availability: String, Codable, CaseIterable, Sendable { case busy, free, tentative, outOfOffice }
    public enum Placement: String, Codable, Sendable {
        case fixed      // once placed, it stays
        case live       // checked again until the day, and taken back if it should not be there
    }

    public var id: String
    public var name: String
    public var enabled: Bool

    // When
    public var schedule: RuleSchedule
    public var leadDays: Int
    /// The zone the times are read in, by identifier.
    public var timeZone: String

    // What
    public var target: CalRef
    public var title: String
    public var notes: String
    public var allDay: Bool
    /// Minutes from midnight. An end at or before the start is on the next day.
    public var startMinute: Int
    public var endMinute: Int
    public var availability: Availability
    /// Minutes before the start.
    public var alarms: [Int]

    // Visibility
    public var hideFromMirrors: Bool
    public var hideFromAskWhen: Bool

    // Unless, conflict, afterwards
    public var unless: [SkipCondition]
    public var conflict: ConflictRule
    public var placement: Placement
    /// Dates the owner has said to leave out.
    public var skippedDays: [CalendarDay]
    /// How many days before a date is placed to say so. 0 = say nothing.
    public var noticeDays: Int

    public init(id: String, name: String, enabled: Bool = true,
                schedule: RuleSchedule = RuleSchedule(), leadDays: Int = 21,
                timeZone: String = TimeZone.current.identifier,
                target: CalRef, title: String, notes: String = "", allDay: Bool = false,
                startMinute: Int = 9 * 60, endMinute: Int = 17 * 60,
                availability: Availability = .busy, alarms: [Int] = [],
                hideFromMirrors: Bool = false, hideFromAskWhen: Bool = false,
                unless: [SkipCondition] = [], conflict: ConflictRule = ConflictRule(),
                placement: Placement = .fixed, skippedDays: [CalendarDay] = [], noticeDays: Int = 3) {
        self.id = id; self.name = name; self.enabled = enabled
        self.schedule = schedule; self.leadDays = leadDays; self.timeZone = timeZone
        self.target = target; self.title = title; self.notes = notes; self.allDay = allDay
        self.startMinute = startMinute; self.endMinute = endMinute
        self.availability = availability; self.alarms = alarms
        self.hideFromMirrors = hideFromMirrors; self.hideFromAskWhen = hideFromAskWhen
        self.unless = unless; self.conflict = conflict; self.placement = placement
        self.skippedDays = skippedDays; self.noticeDays = noticeDays
    }

    enum CodingKeys: String, CodingKey {
        case id, name, enabled, schedule, leadDays, timeZone
        case target, title, notes, allDay, start, end, availability, alarms
        case hideFromMirrors, hideFromAskWhen
        case unless, conflict, placement, skippedDays, noticeDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Times are "HH:mm" in the file, as in the hours filter.
        func minute(_ key: CodingKeys, or fallback: Int) throws -> Int {
            guard let s = try c.decodeIfPresent(String.self, forKey: key) else { return fallback }
            guard let m = EventFilters.HoursRule.minutes(s), m <= 1440 else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a HH:mm time: \(s)")
            }
            return m
        }
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        schedule = try c.decode(RuleSchedule.self, forKey: .schedule)
        leadDays = try c.decodeIfPresent(Int.self, forKey: .leadDays) ?? 21
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone) ?? TimeZone.current.identifier
        target = try c.decode(CalRef.self, forKey: .target)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        startMinute = try minute(.start, or: 9 * 60)
        endMinute = try minute(.end, or: 17 * 60)
        availability = try c.decodeIfPresent(Availability.self, forKey: .availability) ?? .busy
        alarms = try c.decodeIfPresent([Int].self, forKey: .alarms) ?? []
        hideFromMirrors = try c.decodeIfPresent(Bool.self, forKey: .hideFromMirrors) ?? false
        hideFromAskWhen = try c.decodeIfPresent(Bool.self, forKey: .hideFromAskWhen) ?? false
        unless = try c.decodeIfPresent([SkipCondition].self, forKey: .unless) ?? []
        conflict = try c.decodeIfPresent(ConflictRule.self, forKey: .conflict) ?? ConflictRule()
        placement = try c.decodeIfPresent(Placement.self, forKey: .placement) ?? .fixed
        skippedDays = try c.decodeIfPresent([CalendarDay].self, forKey: .skippedDays) ?? []
        noticeDays = try c.decodeIfPresent(Int.self, forKey: .noticeDays) ?? 3
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(schedule, forKey: .schedule)
        try c.encode(leadDays, forKey: .leadDays)
        try c.encode(timeZone, forKey: .timeZone)
        try c.encode(target, forKey: .target)
        try c.encode(title, forKey: .title)
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
        try c.encode(allDay, forKey: .allDay)
        try c.encode(EventFilters.HoursRule.hhmm(startMinute), forKey: .start)
        try c.encode(EventFilters.HoursRule.hhmm(endMinute), forKey: .end)
        try c.encode(availability, forKey: .availability)
        if !alarms.isEmpty { try c.encode(alarms, forKey: .alarms) }
        try c.encode(hideFromMirrors, forKey: .hideFromMirrors)
        try c.encode(hideFromAskWhen, forKey: .hideFromAskWhen)
        if !unless.isEmpty { try c.encode(unless, forKey: .unless) }
        try c.encode(conflict, forKey: .conflict)
        try c.encode(placement, forKey: .placement)
        if !skippedDays.isEmpty { try c.encode(skippedDays, forKey: .skippedDays) }
        try c.encode(noticeDays, forKey: .noticeDays)
    }

    /// Why this rule cannot run yet, in words for its owner. Nil when it can.
    /// A half-finished rule places nothing rather than placing a guess.
    public var problem: String? {
        if target.title.isEmpty { return "Pick a calendar to place events in" }
        if TimeZone(identifier: timeZone) == nil { return "Unknown time zone “\(timeZone)”" }
        switch schedule.kind {
        case .weekly:
            if schedule.weekdays.isEmpty { return "Pick at least one day of the week" }
            if schedule.everyWeeks > 1, schedule.anchor == nil { return "Pick a week to count from" }
        case .monthly:
            if schedule.weekdays.isEmpty || schedule.ordinals.isEmpty { return "Pick which weekday of the month" }
        case .dates:
            if schedule.dates.isEmpty { return "Pick at least one date" }
        }
        if !allDay, startMinute == endMinute { return "The event ends when it starts" }
        if unless.contains(where: { $0.calendars.isEmpty }) { return "Pick a calendar for each “unless”" }
        if unless.contains(where: { $0.needsText && $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "Say what each “unless” should look for"
        }
        if conflict.policy == .skip, conflict.calendars.isEmpty { return "Pick where to look for conflicts" }
        return nil
    }

    var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }
    /// Hand-edited files can hold anything; a year is as far as the engine looks.
    var lead: Int { min(max(leadDays, 0), 365) }

    /// The occurrence on `day`. An all-day event has no zone of its own:
    /// EventKit reads its dates in the device's, so that is what it is given.
    func span(on day: CalendarDay, deviceZone: TimeZone) -> (start: Date, end: Date) {
        if allDay { return (day.at(minute: 0, in: deviceZone), (day + 1).at(minute: 0, in: deviceZone)) }
        let end = endMinute <= startMinute ? endMinute + 1440 : endMinute
        return (day.at(minute: startMinute, in: zone), day.at(minute: end, in: zone))
    }
}

/// What the app has to remember about a rule because the calendar cannot say
/// it: an event the owner deleted looks exactly like one never placed.
public struct RuleState: Codable, Equatable, Sendable {
    /// The dates placed, and the calendar each went into.
    public var placed: [CalendarDay: CalRef]
    /// The dates placed and then deleted by the owner. Never placed again.
    public var removed: Set<CalendarDay>
    /// The dates the owner has been told are coming.
    public var noticed: Set<CalendarDay>

    public init(placed: [CalendarDay: CalRef] = [:], removed: Set<CalendarDay> = [], noticed: Set<CalendarDay> = []) {
        self.placed = placed; self.removed = removed; self.noticed = noticed
    }

    /// Without the dates that are over, which no pass looks at again.
    func pruned(before day: CalendarDay) -> RuleState {
        RuleState(placed: placed.filter { $0.key >= day }, removed: removed.filter { $0 >= day },
                  noticed: noticed.filter { $0 >= day })
    }
}

/// The states of every rule, in a file of their own beside `config.json`: the
/// config is what the owner asked for, and this is what happened.
public enum RuleStateStore {
    /// Throws when the file is there and cannot be read. Reading that as "no
    /// state" would put back every event the owner has deleted.
    public static func load(from url: URL) throws -> [String: RuleState] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: RuleState].self, from: Data(contentsOf: url))
    }

    public static func save(_ states: [String: RuleState], to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(states).write(to: url, options: .atomic)
    }
}
