import Foundation

/// A device, as the others see it. Each writes only its own.
public struct DeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Platform: String, Codable, Sendable { case mac, iPhone, iPad }
    public var id: String
    public var name: String
    public var platform: Platform
    /// When it first synced, and when it last ran. Milliseconds since 1970.
    public var registered: Int
    public var lastSeen: Int
    /// The calendars it has, by their iCloud names (`CalendarNames.published`).
    public var calendars: [CalRef]

    public init(id: String, name: String, platform: Platform, registered: Date, lastSeen: Date, calendars: [CalRef]) {
        self.id = id; self.name = name; self.platform = platform
        self.registered = registered.milliseconds; self.lastSeen = lastSeen.milliseconds
        self.calendars = calendars
    }

    /// A new id. It says whether this is a Mac, so that a record can be judged
    /// by who wrote it before that device's own record has arrived.
    public static func newID(_ platform: Platform) -> String {
        (platform == .mac ? "mac-" : "ios-") + UUID().uuidString
    }
    static func isMac(_ id: String) -> Bool { id.hasPrefix("mac-") }

    public var seen: Date { Date(milliseconds: lastSeen) }

    /// Whether this record says anything `other` does not, apart from the time.
    /// iCloud limits how often an app may write, so a device that is only still
    /// there says so every quarter of an hour and not every cycle.
    public func isWorthWriting(over other: DeviceRecord?) -> Bool {
        guard var other else { return true }
        if lastSeen - other.lastSeen >= 15 * 60_000 { return true }
        other.lastSeen = lastSeen
        return other != self
    }
}

/// Which device writes. Exactly one should: two that copy the same event at the
/// same moment both create it.
///
/// Every device works this out for itself from the same records, so nothing has
/// to be agreed on. When they briefly disagree, because a record is still on
/// its way, two devices write for one cycle, and the markers let the next one
/// recognize and remove the twins.
public enum Runner {
    /// How long a device may be silent before another takes over. Longer than a
    /// lunch break with the lid closed.
    public static let takeover: TimeInterval = 2 * 3600
    /// How long a device that is never seen again is remembered.
    public static let forget: TimeInterval = 90 * 86400

    /// The devices that could write now, best first: the one the owner chose,
    /// then Macs, which are awake and unattended more than a phone is, then
    /// whichever has been syncing longest.
    public static func order(_ devices: [DeviceRecord], writer: String?, now: Date) -> [DeviceRecord] {
        func rank(_ d: DeviceRecord) -> (Int, Int, String) {
            (d.id == writer ? 0 : d.platform == .mac ? 1 : 2, d.registered, d.id)
        }
        return devices.filter { now.timeIntervalSince($0.seen) < takeover }.sorted { rank($0) < rank($1) }
    }

    /// Who does what. An item goes to the first device that has all of its
    /// calendars, so a mirror of a work account that is only on the Mac is
    /// never tried by the phone.
    public struct Duties: Equatable, Sendable {
        public var mirrors: [String: DeviceRecord] = [:]
        public var rules: [String: DeviceRecord] = [:]
        /// Publishes the Request Page. It has every calendar that blocks a
        /// time; one that did not would offer times that are taken.
        public var requestPage: DeviceRecord?

        public init() {}

        public func mirrors(of device: String) -> Set<String> { Set(mirrors.filter { $0.value.id == device }.keys) }
        public func rules(of device: String) -> Set<String> { Set(rules.filter { $0.value.id == device }.keys) }
    }

    public static func duties(_ config: Config, names: CalendarNames, devices: [DeviceRecord],
                              writer: String?, now: Date) -> Duties {
        let ranked = order(devices, writer: writer, now: now)
        let has = Dictionary(ranked.map { ($0.id, Set($0.calendars)) }, uniquingKeysWith: { a, _ in a })
        func first(_ refs: [CalRef]) -> DeviceRecord? {
            // One not chosen yet is no reason to keep an item from running: the
            // engine says what is missing.
            let needed = refs.filter { !$0.title.isEmpty }.map(names.shared)
            return ranked.first { d in needed.allSatisfy { has[d.id]?.contains($0) == true } }
        }
        var out = Duties()
        for m in config.mirrors { out.mirrors[m.id] = first([m.source, m.dest]) }
        for r in config.rules { out.rules[r.id] = first(r.calendarsNeeded) }
        if let page = config.requestPage { out.requestPage = first(page.blocking + [page.requestCalendar].compactMap { $0 }) }
        return out
    }
}

extension Rule {
    /// The calendars a device needs to run this rule.
    public var calendarsNeeded: [CalRef] {
        [target] + unless.flatMap(\.calendars) + (conflict.policy == .skip ? conflict.calendars : [])
    }
}

extension Date {
    var milliseconds: Int { Int((timeIntervalSince1970 * 1000).rounded()) }
    init(milliseconds: Int) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }
}
