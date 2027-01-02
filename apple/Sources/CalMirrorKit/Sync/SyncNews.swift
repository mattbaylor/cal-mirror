import Foundation

/// What came together when this device first shared a setup with another, for
/// the owner to read once.
public struct SyncNews: Codable, Equatable, Sendable {
    public var mirrors = 0
    public var rules = 0
    /// Mirrors that were set up on both and are now one.
    public var merged = 0

    /// Nil when nothing the owner would notice has changed.
    public init?(before: Config, state old: SyncState, after: Config, state new: SyncState) {
        let had = Set(before.mirrors.map(\.id)), hadRules = Set(before.rules.map(\.id))
        let dropped = new.retired.filter { old.retired[$0.key] == nil }
        // The other device's half of a merged pair did not come from there; it
        // was here all along under another id.
        let twins = Set(dropped.values)
        mirrors = after.mirrors.filter { !had.contains($0.id) && !twins.contains($0.id) }.count
        rules = after.rules.filter { !hadRules.contains($0.id) }.count
        merged = dropped.count
        if mirrors + rules + merged == 0 { return nil }
    }

    public static let title = "Your devices now share one setup"

    /// `others` are the other devices' names, `writer` the one that writes.
    public func text(others: [String], writer: String?) -> String {
        func n(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        var lines: [String] = []
        let came = [mirrors > 0 ? n(mirrors, "mirror") : nil, rules > 0 ? n(rules, "rule") : nil].compactMap { $0 }
        if !came.isEmpty {
            lines.append("\(came.joined(separator: " and ")) came from \(others.count == 1 ? others[0] : "your other devices").")
        }
        if merged > 0 {
            lines.append("\(n(merged, "mirror")) \(merged == 1 ? "was the same on both and is now one" : "were the same on both and are now shared").")
        }
        if let writer { lines.append("\(writer) does the writing.") }
        return lines.joined(separator: " ")
    }
}

extension Runner {
    /// Every calendar the setup uses, by its iCloud name.
    public static func calendarsInUse(_ config: Config, names: CalendarNames) -> Set<CalRef> {
        var used = Set<CalRef>()
        _ = config.mapCalendars { ref in
            if !ref.title.isEmpty { used.insert(names.shared(ref)) }
            return ref
        }
        return used
    }

    /// "Has 4 of the 5 calendars in use". Nil when it has them all.
    public static func coverage(_ device: DeviceRecord, config: Config, names: CalendarNames) -> String? {
        let used = calendarsInUse(config, names: names)
        let has = used.intersection(device.calendars).count
        guard has < used.count else { return nil }
        return "Has \(has) of the \(used.count) calendar\(used.count == 1 ? "" : "s") in use"
    }
}

extension SyncState {
    /// Kept in a file beside `config.json`. Nil when it is missing or cannot be
    /// read, which is the same as never having synced.
    public static func load(from url: URL) -> SyncState? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) }
    }

    public func save(to url: URL) throws { try JSONEncoder().encode(self).write(to: url, options: .atomic) }
}
