import Foundation

/// The key an item is stored under in iCloud. One item to a key, because iCloud
/// settles conflicts key by key: two devices that edit two different mirrors
/// both keep their edit.
public enum SyncKey: Hashable, Sendable {
    case mirror(String), rule(String), ruleState(String), device(String)
    case requestPage, settings

    public var string: String {
        switch self {
        case .mirror(let id): return "mirror.\(id)"
        case .rule(let id): return "rule.\(id)"
        case .ruleState(let id): return "rulestate.\(id)"
        case .device(let id): return "device.\(id)"
        case .requestPage: return "requestPage"
        case .settings: return "settings"
        }
    }

    public init?(_ string: String) {
        switch string {
        case "requestPage": self = .requestPage
        case "settings": self = .settings
        default:
            guard let dot = string.firstIndex(of: ".") else { return nil }
            let id = String(string[string.index(after: dot)...])
            guard !id.isEmpty else { return nil }
            switch string[..<dot] {
            case "mirror": self = .mirror(id)
            case "rule": self = .rule(id)
            case "rulestate": self = .ruleState(id)
            case "device": self = .device(id)
            default: return nil
            }
        }
    }

    /// iCloud takes keys of up to 64 bytes. The app's own ids are far shorter;
    /// one typed into config.json by hand may not be, and stays on its device.
    public var fits: Bool { string.utf8.count <= 64 }
}

/// One item as iCloud holds it, with who wrote it and when.
public struct SyncRecord: Codable, Equatable, Sendable {
    /// Raise this when an older app must not touch what a newer one writes. It
    /// leaves records with a higher number alone.
    public static let currentVersion = 1
    /// The time given to everything a device had before it first synced. Older
    /// than any edit, so what a device brings along never overrides one.
    static let baseline = 1

    public var version: Int
    /// Milliseconds since 1970.
    public var at: Int
    /// The device that wrote it (`DeviceRecord.id`).
    public var by: String
    /// Deleting leaves this behind. A key that is merely missing may only not
    /// have arrived yet.
    public var deleted: Bool
    /// On a deleted mirror that was the same as another one: the one kept. Its
    /// device takes over the copies.
    public var mergedInto: String?
    /// On a deleted rule whose upcoming events are still in the calendar,
    /// because the device that deleted it does not have that calendar.
    public var sweep: Bool
    /// The item, as JSON.
    public var item: String?

    init(item: String?, at: Int, by: String, deleted: Bool = false, mergedInto: String? = nil, sweep: Bool = false) {
        version = Self.currentVersion
        self.item = item; self.at = at; self.by = by
        self.deleted = deleted; self.mergedInto = mergedInto; self.sweep = sweep
    }

    enum CodingKeys: String, CodingKey { case version = "v", at, by, deleted, mergedInto, sweep, item }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        at = try c.decode(Int.self, forKey: .at)
        by = try c.decode(String.self, forKey: .by)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        mergedInto = try c.decodeIfPresent(String.self, forKey: .mergedInto)
        sweep = try c.decodeIfPresent(Bool.self, forKey: .sweep) ?? false
        item = try c.decodeIfPresent(String.self, forKey: .item)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(at, forKey: .at)
        try c.encode(by, forKey: .by)
        if deleted { try c.encode(deleted, forKey: .deleted) }
        try c.encodeIfPresent(mergedInto, forKey: .mergedInto)
        if sweep { try c.encode(sweep, forKey: .sweep) }
        try c.encodeIfPresent(item, forKey: .item)
    }

    /// The later one stands. The device id settles a tie the same way everywhere.
    func isNewer(than other: SyncRecord) -> Bool { (at, by) > (other.at, other.by) }
}

/// The settings that hold on every device.
public struct SyncedSettings: Codable, Equatable, Sendable {
    public var paused: Bool
    public var dedupeDestinations: Bool
    /// The device the owner chose to do the writing. Nil leaves it to `Runner`.
    public var writer: String?
}

/// An item as it travels: calendars by their iCloud names, and nothing that is
/// only true of one device.
enum SyncItem: Equatable {
    case mirror(Mirror), rule(Rule), ruleState(RuleState)
    case requestPage(RequestPageConfig), settings(SyncedSettings)

    init?(_ key: SyncKey, json: String) {
        let data = Data(json.utf8), d = JSONDecoder()
        do {
            switch key {
            case .mirror(let id):
                let m = try d.decode(Mirror.self, from: data)
                guard m.id == id else { return nil }
                self = .mirror(m)
            case .rule(let id):
                let r = try d.decode(Rule.self, from: data)
                guard r.id == id else { return nil }
                self = .rule(r)
            case .ruleState: self = .ruleState(try d.decode(RuleState.self, from: data))
            case .requestPage: self = .requestPage(try d.decode(RequestPageConfig.self, from: data))
            case .settings: self = .settings(try d.decode(SyncedSettings.self, from: data))
            case .device: return nil
            }
        } catch { return nil }
    }

    var json: String? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data?
        switch self {
        case .mirror(let x): data = try? e.encode(x)
        case .rule(let x): data = try? e.encode(x)
        case .ruleState(let x): data = try? e.encode(x)
        case .requestPage(let x): data = try? e.encode(x)
        case .settings(let x): data = try? e.encode(x)
        }
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    /// As another device will read it. Encoding leaves out what does nothing,
    /// an empty filter for one, and without this such an item would look edited
    /// on every pass.
    func settled(_ key: SyncKey) -> SyncItem? { json.flatMap { SyncItem(key, json: $0) } }
}
