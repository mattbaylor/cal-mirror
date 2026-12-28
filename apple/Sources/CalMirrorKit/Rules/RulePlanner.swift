import Foundation

/// An event a rule reads to decide about a date, reduced to what the decision
/// needs. The engine adapts each `EKEvent` into one, as it does for
/// `FilterableEvent`, so every rule is testable without a calendar.
public struct RuleEvent: Equatable, Sendable {
    public let title: String
    /// The title of the calendar it is on, for saying why.
    public let calendar: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let isBusy: Bool
    public let tags: NoteTags
    /// The first and last day it touches.
    public let firstDay: CalendarDay
    public let lastDay: CalendarDay

    /// An all-day event's instants are midnights in the device's zone, so its
    /// days are read there; a timed event's are read in the rule's.
    public init(title: String, calendar: String, start: Date, end: Date, isAllDay: Bool = false,
                isBusy: Bool = true, notes: String? = nil, ruleZone: TimeZone, deviceZone: TimeZone) {
        self.title = title; self.calendar = calendar
        self.start = start; self.end = end
        self.isAllDay = isAllDay; self.isBusy = isBusy
        tags = scanNoteTags(notes)
        let zone = isAllDay ? deviceZone : ruleZone
        firstDay = CalendarDay(start, in: zone)
        // The end is exclusive: midnight belongs to the day before. EventKit
        // ends some all-day events at 23:59:59, which this reads the same way.
        lastDay = max(firstDay, CalendarDay(end.addingTimeInterval(-1), in: zone))
    }
}

/// One date of a rule, and what becomes of it.
public struct RuleOccurrence: Equatable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case placed
        /// Should be in the calendar and is not yet; the next pass places it.
        case due
        /// Will be placed on this day, if nothing changes.
        case pending(on: CalendarDay)
        case skipped(title: String, calendar: String)
        case skippedByYou
        case conflict(title: String, calendar: String)
        case removedByYou
        /// Placed, and no longer one of the rule's dates.
        case notScheduled
    }
    /// What the engine has to do about it.
    public enum Action: Equatable, Sendable { case none, place, remove }

    public let day: CalendarDay
    public let start: Date
    public let end: Date
    public var status: Status
    public var action: Action
    public var id: CalendarDay { day }
}

/// Everything a rule comes to, from the rule, the events it needs, what it has
/// done before and the time. Pure: the engine's pass and the preview both ask
/// this, so what the preview says is what happens.
public enum RulePlanner {
    /// How far the preview looks.
    public static let previewDays = 56

    public struct Input: Sendable {
        /// One list per `Rule.unless`, in order.
        public var skipEvents: [[RuleEvent]]
        public var conflictEvents: [RuleEvent]
        /// The dates whose events are in the calendar now, by their markers.
        public var existing: Set<CalendarDay>
        public var state: RuleState
        /// Placed dates whose calendar cannot be read at the moment. An event
        /// that is missing there has not been deleted.
        public var unreachable: Set<CalendarDay>
        public var now: Date
        public var deviceZone: TimeZone

        public init(skipEvents: [[RuleEvent]] = [], conflictEvents: [RuleEvent] = [],
                    existing: Set<CalendarDay> = [], state: RuleState = RuleState(),
                    unreachable: Set<CalendarDay> = [], now: Date, deviceZone: TimeZone = .current) {
            self.skipEvents = skipEvents; self.conflictEvents = conflictEvents
            self.existing = existing; self.state = state; self.unreachable = unreachable
            self.now = now; self.deviceZone = deviceZone
        }
    }

    /// The dates from today that a plan covers. The engine reads events for
    /// these, and a little either side.
    public static func range(of rule: Rule, now: Date) -> ClosedRange<CalendarDay> {
        let today = CalendarDay(now, in: rule.zone)
        return today...(today + max(previewDays, rule.lead))
    }

    public static func plan(_ rule: Rule, _ input: Input) -> [RuleOccurrence] {
        let range = range(of: rule, now: input.now)
        let today = range.lowerBound
        var days = Set((today.number...range.upperBound.number).map(CalendarDay.init(number:))
            .filter(rule.schedule.contains))
        // Whatever is in the calendar is accounted for, scheduled or not.
        days.formUnion(input.existing.filter { $0 >= today })

        return days.sorted().compactMap { day in
            let span = rule.span(on: day, deviceZone: input.deviceZone)
            func occurrence(_ status: RuleOccurrence.Status, _ action: RuleOccurrence.Action = .none) -> RuleOccurrence {
                RuleOccurrence(day: day, start: span.start, end: span.end, status: status, action: action)
            }

            if input.existing.contains(day) {
                // Once it has begun it is the owner's history, not the rule's.
                guard span.start > input.now else { return occurrence(.placed) }
                if rule.skippedDays.contains(day) { return occurrence(.skippedByYou, .remove) }
                guard rule.placement == .live, day > today else { return occurrence(.placed) }
                if !rule.schedule.contains(day) { return occurrence(.notScheduled, .remove) }
                if let reason = obstacle(rule, input, day, span) { return occurrence(reason, .remove) }
                return occurrence(.placed)
            }

            guard span.end > input.now else { return nil }
            if rule.skippedDays.contains(day) { return occurrence(.skippedByYou) }
            if input.state.placed[day] != nil {
                return occurrence(input.unreachable.contains(day) ? .placed : .removedByYou)
            }
            if input.state.removed.contains(day) { return occurrence(.removedByYou) }
            if let reason = obstacle(rule, input, day, span) { return occurrence(reason) }
            let placedOn = day - rule.lead
            return placedOn > today ? occurrence(.pending(on: placedOn)) : occurrence(.due, .place)
        }
    }

    /// The dates to tell the owner about now: soon to be placed, and not
    /// mentioned before.
    public static func notices(_ rule: Rule, _ occurrences: [RuleOccurrence], state: RuleState, now: Date) -> [RuleOccurrence] {
        guard rule.enabled, rule.noticeDays > 0 else { return [] }
        let today = CalendarDay(now, in: rule.zone)
        return occurrences.filter { o in
            guard case .pending(let placedOn) = o.status else { return false }
            return placedOn <= today + rule.noticeDays && !state.noticed.contains(o.day)
        }
    }

    /// The first thing that keeps `day` from being placed.
    private static func obstacle(_ rule: Rule, _ input: Input, _ day: CalendarDay,
                                 _ span: (start: Date, end: Date)) -> RuleOccurrence.Status? {
        for (condition, events) in zip(rule.unless, input.skipEvents) {
            if let ev = events.first(where: { condition.matches($0, on: day) }) {
                return .skipped(title: ev.title, calendar: ev.calendar)
            }
        }
        guard rule.conflict.policy == .skip else { return nil }
        // Days when either side is all-day, instants otherwise.
        let lastDay = rule.allDay ? day : max(day, CalendarDay(span.end.addingTimeInterval(-1), in: rule.zone))
        let hit = input.conflictEvents.first { ev in
            guard ev.isBusy else { return false }
            if rule.allDay || ev.isAllDay { return ev.firstDay <= lastDay && day <= ev.lastDay }
            return ev.start < span.end && span.start < ev.end
        }
        return hit.map { .conflict(title: $0.title, calendar: $0.calendar) }
    }
}

/// The result of one rule's pass.
public struct RuleResult: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// What the owner has to fix. Nil when the pass went through.
    public var error: String?
    /// Why a healthy pass did nothing: disabled, or deferred.
    public var note: String?
    public var occurrences: [RuleOccurrence] = []
    public var created = 0, removed = 0
    public var ok: Bool { error == nil }

    public init(id: String, name: String, error: String? = nil, note: String? = nil) {
        self.id = id; self.name = name; self.error = error; self.note = note
    }
}
