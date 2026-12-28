import Foundation

/// A date on the wall calendar, with no time and no zone: "2026-12-07".
///
/// Rules are about days, and a day is not 24 hours. Stepping a `Date` by 86,400
/// seconds lands on the wrong day twice a year, so all rule arithmetic happens
/// here on whole days, and an instant is only made at the edge, in the rule's
/// own time zone.
public struct CalendarDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Days since 1970-01-01 in the proleptic Gregorian calendar.
    public let number: Int

    public init(number: Int) { self.number = number }

    /// Nil when the parts do not name a real date (30 February).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        // Civil date to day count, with the year starting in March so that the
        // leap day falls last.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        self.init(number: era * 146_097 + dayOfEra - 719_468)
        let back = parts
        guard back.year == year, back.month == month, back.day == day else { return nil }
    }

    /// The day `date` falls on, on a wall calendar in `zone`.
    public init(_ date: Date, in zone: TimeZone) {
        let seconds = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        self.init(number: Int((seconds / 86400).rounded(.down)))
    }

    /// "2026-12-07". Anything else is nil.
    public init?(_ string: String) {
        let fields = string.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0].count == 4, fields[1].count == 2, fields[2].count == 2,
              let y = Int(fields[0]), let m = Int(fields[1]), let d = Int(fields[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var parts: (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    public var description: String {
        let p = parts
        return String(format: "%04d-%02d-%02d", p.year, p.month, p.day)
    }

    /// `Calendar` numbering, 1 = Sunday, as `EventFilters.HoursRule.days` uses.
    public var weekday: Int { Self.mod(number + 4, 7) + 1 }

    /// Weeks run Monday to Sunday, whatever the device's region says, so that
    /// "the same week" and "every other week" mean the same on every device
    /// that reads the rule.
    public var week: Int { Int((Double(number + 3) / 7).rounded(.down)) }

    /// 1 for the first Monday (or whichever weekday) of its month, and so on.
    public var ordinalInMonth: Int { (parts.day - 1) / 7 + 1 }
    public var isLastOfItsWeekdayInMonth: Bool { (self + 7).parts.month != parts.month }

    /// The instant `minute` minutes past midnight reads on a clock in `zone`.
    /// 24:00 is the next day's midnight.
    public func at(minute: Int, in zone: TimeZone) -> Date {
        let day = self + minute / 1440
        let p = day.parts
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = DateComponents(year: p.year, month: p.month, day: p.day,
                               hour: (minute % 1440) / 60, minute: minute % 60)
        // Never nil for a real date; a time skipped by daylight saving resolves
        // to the instant the clock would have shown it.
        return calendar.date(from: c) ?? Date(timeIntervalSince1970: Double(day.number) * 86400)
    }

    public static func + (day: CalendarDay, days: Int) -> CalendarDay { CalendarDay(number: day.number + days) }
    public static func - (day: CalendarDay, days: Int) -> CalendarDay { CalendarDay(number: day.number - days) }
    public static func < (a: CalendarDay, b: CalendarDay) -> Bool { a.number < b.number }

    static func mod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }
}

extension CalendarDay: Codable, CodingKeyRepresentable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let day = CalendarDay(s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a yyyy-mm-dd date: \(s)")
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    // So a dictionary keyed by day is a JSON object rather than a flat array.
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    public var codingKey: CodingKey { Key(stringValue: description) }
    public init?<T: CodingKey>(codingKey: T) { self.init(codingKey.stringValue) }
}
