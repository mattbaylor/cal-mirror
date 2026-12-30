import Foundation

/// What a device remembers about syncing, in a file beside `config.json`.
///
/// Losing it is safe: the device joins again as if for the first time, and what
/// is in iCloud wins.
public struct SyncState: Codable, Equatable, Sendable {
    /// This device (`DeviceRecord.id`).
    public let device: String
    /// When it first synced. Milliseconds since 1970.
    public internal(set) var joined: Int?
    public internal(set) var names = CalendarNames()
    /// `SyncedSettings.writer`.
    public var writer: String?
    /// Every item as this device last agreed with iCloud about it. Whatever
    /// differs from this was changed here; whatever is newer in iCloud was
    /// changed elsewhere.
    var agreed: [String: SyncRecord] = [:]

    public init(device: String) { self.device = device }

    /// Say that the owner deleted something. It has to be said: an item that is
    /// only missing from the config is put back, because a config that could
    /// not be read looks just like one with everything deleted.
    public mutating func delete(_ key: SyncKey, now: Date = Date()) {
        agreed[key.string] = SyncRecord(item: nil, at: stamp(key, now), by: device, deleted: true)
    }

    /// The owner deleted `rule` on a device without its calendar. The device
    /// that runs it takes the upcoming events out (`SyncMerge.Output.sweeps`).
    public mutating func deleteAndSweep(_ rule: Rule, now: Date = Date()) {
        let item = SyncItem.rule(rule.mapCalendars(names.shared)).json
        agreed[SyncKey.rule(rule.id).string] = SyncRecord(
            item: item, at: stamp(.rule(rule.id), now), by: device, deleted: true, sweep: item != nil)
    }

    /// The events of a deleted rule are out.
    public mutating func swept(_ rule: String, now: Date = Date()) {
        delete(.rule(rule), now: now)
        delete(.ruleState(rule), now: now)
    }

    /// The owner says which calendar here is the one `ref` means.
    public mutating func link(_ ref: CalRef, to calendar: CalendarInfo) { names.link(ref, to: calendar) }

    /// Mirrors that turned out to be the same as another, and that other one.
    /// `MirrorEngine.syncAll` hands their copies over.
    public var retired: [String: String] {
        var into: [String: String] = [:]
        for (key, record) in agreed {
            if case .mirror(let id)? = SyncKey(key), let kept = record.mergedInto { into[id] = kept }
        }
        return into.mapValues { first in
            var id = first
            // Kept once and merged away later. Bounded, should records disagree.
            for _ in 0..<into.count { guard let next = into[id] else { break }; id = next }
            return id
        }
    }

    /// Later than now if the clock here is behind the last writer's: an edit
    /// made after seeing another has to count as the later one.
    func stamp(_ key: SyncKey, _ now: Date) -> Int { max(now.milliseconds, (agreed[key.string]?.at ?? 0) + 1) }
}

/// Brings this device and iCloud into agreement. Pure: the caller reads the
/// store, and writes and saves what comes back. The same call serves the first
/// launch, a local edit and news from another device, and calling it twice
/// changes nothing.
public enum SyncMerge {
    public struct Output {
        public var config: Config
        public var ruleStates: [String: RuleState]
        public var state: SyncState
        /// To put into iCloud, by key.
        public var writes: [String: Data] = [:]
        /// Deleted rules whose upcoming events are still in a calendar, for
        /// whichever device runs them.
        public var sweeps: [Rule] = []
    }

    /// How long after joining two mirrors of the same pair are taken for one
    /// that was set up on each device. After that, the owner meant it.
    static let joining = 86_400_000

    /// - Parameter remote: everything in the store, by key.
    public static func merge(config: Config, ruleStates: [String: RuleState], state: SyncState,
                             remote: [String: Data], calendars: [CalendarInfo], now: Date = Date()) -> Output {
        var out = Output(config: config, ruleStates: ruleStates, state: state)
        let me = state.device
        let isJoining = state.joined == nil
        if isJoining { out.state.joined = now.milliseconds }
        let pinned = config.mapCalendars { out.state.names.pin($0, in: calendars) }
        out.config = pinned

        // From a newer app, or damaged. Not ours to judge: neither read nor
        // written over.
        var theirs: [SyncKey: SyncRecord] = [:]
        var foreign = Set<SyncKey>()
        for (string, data) in remote {
            guard let key = SyncKey(string) else { continue }
            if case .device = key { continue }
            if let r = try? JSONDecoder().decode(SyncRecord.self, from: data), r.version <= SyncRecord.currentVersion,
               r.deleted || r.item.flatMap({ SyncItem(key, json: $0) }) != nil {
                theirs[key] = r
            } else {
                foreign.insert(key)
            }
        }

        mergeTwins(&out, theirs, now: now)

        let local = items(out)
        let keys = Set(local.keys).union(theirs.keys).union(out.state.agreed.keys.compactMap { SyncKey($0) })
            .subtracting(foreign).filter(\.fits)
        // Sorted, so that what is new here is added in the same order each time.
        for key in keys.sorted(by: { $0.string < $1.string }) {
            let item = local[key], their = theirs[key], known = out.state.agreed[key.string]
            func record(_ item: SyncItem, at: Int) -> SyncRecord { SyncRecord(item: item.json, at: at, by: me) }

            var mine: SyncRecord?
            if let known, known.deleted {
                mine = known
            } else if let item {
                if let known, known.item.flatMap({ SyncItem(key, json: $0) }) == item { mine = known }
                else if known == nil, isJoining { mine = record(item, at: SyncRecord.baseline) }
                else { mine = record(item, at: out.state.stamp(key, now)) }
            } else {
                // Not here, and nobody said it was deleted.
                mine = known
            }

            // The two items there is only one of. Taking either side whole could
            // stop a Mac's syncing, or lose a live page to a half-made one.
            if let own = mine, own.at == SyncRecord.baseline, own.by == me,
               let their, their.by != me, let b = their.item.flatMap({ SyncItem(key, json: $0) }) {
                switch (item, b) {
                case (.settings(let a)?, .settings(let b)):
                    let fresh = config.mirrors.isEmpty && config.rules.isEmpty
                    if fresh || their.at > SyncRecord.baseline { mine = nil; break }
                    // One was syncing, so syncing goes on.
                    let both = SyncedSettings(paused: a.paused && b.paused,
                                              dedupeDestinations: a.dedupeDestinations || b.dedupeDestinations,
                                              writer: b.writer)
                    mine = both == b ? nil : record(.settings(both), at: max(now.milliseconds, their.at + 1))
                case (.requestPage(let a)?, .requestPage(let b)) where a.isReady != b.isReady:
                    mine = a.isReady ? record(.requestPage(a), at: max(now.milliseconds, their.at + 1)) : nil
                default: break
                }
            }

            let winner: SyncRecord
            switch (mine, their) {
            case (nil, nil): continue
            case (let m?, nil): winner = m
            case (nil, let t?): winner = t
            case (let m?, let t?): winner = t.isNewer(than: m) ? t : m
            }
            out.state.agreed[key.string] = winner
            if their == nil || winner.isNewer(than: their!) {
                out.writes[key.string] = try? JSONEncoder().encode(winner)
            }
            let new = winner.deleted ? nil : winner.item.flatMap { SyncItem(key, json: $0) }
            if new != item { apply(new, for: key, to: &out, calendars) }
            if winner.deleted, winner.sweep, case .rule(let rule)? = winner.item.flatMap({ SyncItem(key, json: $0) }) {
                let here = rule.mapCalendars { out.state.names.pin($0, in: calendars) }
                out.sweeps.append(here)
            }
        }
        return out
    }

    /// Everything here that is synced, as it would travel.
    private static func items(_ out: Output) -> [SyncKey: SyncItem] {
        let names = out.state.names
        var all: [SyncKey: SyncItem] = [
            .settings: .settings(SyncedSettings(paused: out.config.paused,
                                                dedupeDestinations: out.config.dedupeDestinations,
                                                writer: out.state.writer)),
        ]
        for m in out.config.mirrors { all[.mirror(m.id)] = .mirror(m.mapCalendars(names.shared)) }
        for r in out.config.rules { all[.rule(r.id)] = .rule(r.mapCalendars(names.shared)) }
        for (id, s) in out.ruleStates { all[.ruleState(id)] = .ruleState(s.mapCalendars(names.shared)) }
        if var page = out.config.requestPage?.mapCalendars(names.shared) {
            // What this device last sent and last heard. Another that took these
            // for its own would think it was up to date.
            page.lastPublishedFingerprint = nil
            page.lastPublishedAt = nil
            page.queueETag = nil
            all[.requestPage] = .requestPage(page)
        }
        return Dictionary(uniqueKeysWithValues: all.compactMap { key, item in item.settled(key).map { (key, $0) } })
    }

    private static func apply(_ item: SyncItem?, for key: SyncKey, to out: inout Output, _ calendars: [CalendarInfo]) {
        var names = out.state.names
        defer { out.state.names = names }
        func here(_ ref: CalRef) -> CalRef { names.pin(ref, in: calendars) }
        switch (key, item) {
        case (.mirror(let id), .mirror(let m)?):
            let m = m.mapCalendars(here)
            if let i = out.config.mirrors.firstIndex(where: { $0.id == id }) { out.config.mirrors[i] = m }
            else { out.config.mirrors.append(m) }
        case (.mirror(let id), _):
            out.config.mirrors.removeAll { $0.id == id }
        case (.rule(let id), .rule(let r)?):
            let r = r.mapCalendars(here)
            if let i = out.config.rules.firstIndex(where: { $0.id == id }) { out.config.rules[i] = r }
            else { out.config.rules.append(r) }
        case (.rule(let id), _):
            out.config.rules.removeAll { $0.id == id }
        case (.ruleState(let id), .ruleState(let s)?):
            out.ruleStates[id] = s.mapCalendars(here)
        case (.ruleState(let id), _):
            out.ruleStates[id] = nil
        case (.requestPage, .requestPage(let p)?):
            var p = p.mapCalendars(here)
            if let old = out.config.requestPage, old.slug == p.slug {
                p.lastPublishedFingerprint = old.lastPublishedFingerprint
                p.lastPublishedAt = old.lastPublishedAt
                p.queueETag = old.queueETag
            }
            out.config.requestPage = p
        case (.requestPage, _):
            out.config.requestPage = nil
        case (.settings, .settings(let s)?):
            out.config.paused = s.paused
            out.config.dedupeDestinations = s.dedupeDestinations
            out.state.writer = s.writer
        default: break
        }
    }

    /// The same mirror, set up by hand on two devices before they synced, is
    /// one mirror. Left as two, the writing device would make every copy twice.
    ///
    /// Both devices may get here at the same time, so which one is kept depends
    /// only on the two mirrors: a Mac's, and otherwise the lower id.
    private static func mergeTwins(_ out: inout Output, _ theirs: [SyncKey: SyncRecord], now: Date) {
        guard let joined = out.state.joined, now.milliseconds - joined < joining else { return }
        let me = out.state.device, names = out.state.names

        // Mine: here since before syncing. Theirs: never seen here.
        var mine = out.config.mirrors.filter { m in
            guard !m.source.title.isEmpty, !m.dest.title.isEmpty else { return false }
            guard theirs[.mirror(m.id)].map({ $0.by == me }) ?? true else { return false }
            guard let known = out.state.agreed[SyncKey.mirror(m.id).string] else { return true }
            return known.at == SyncRecord.baseline && known.by == me
        }
        var others: [(mirror: Mirror, record: SyncRecord)] = theirs.compactMap { key, record in
            guard case .mirror(let id) = key, !record.deleted, record.by != me, out.state.agreed[key.string] == nil,
                  !out.config.mirrors.contains(where: { $0.id == id }),
                  case .mirror(let m)? = record.item.flatMap({ SyncItem(key, json: $0) }) else { return nil }
            return (m, record)
        }.sorted { $0.mirror.id < $1.mirror.id }

        func samePair(_ a: Mirror, _ b: Mirror) -> Bool {
            names.shared(a.source) == b.source && names.shared(a.dest) == b.dest
        }
        func sameInAll(_ a: Mirror, _ b: Mirror) -> Bool {
            guard case .mirror(var x)? = SyncItem.mirror(a.mapCalendars(names.shared)).settled(.mirror(a.id)) else { return false }
            x.id = b.id; x.name = b.name; x.enabled = b.enabled
            return x == b
        }
        // Two mirrors of one pair can be deliberate, with different filters. So
        // exact matches go first, and after that only a pair with one mirror on
        // each side is unambiguous.
        for exact in [true, false] {
            for m in mine {
                let matches = others.filter { exact ? sameInAll(m, $0.mirror) : samePair(m, $0.mirror) }
                guard let other = matches.first else { continue }
                if !exact, matches.count > 1 || mine.filter({ samePair($0, other.mirror) }).count > 1 { continue }
                mine.removeAll { $0.id == m.id }
                others.removeAll { $0.mirror.id == other.mirror.id }

                let iAmMac = DeviceRecord.isMac(me), theyAreMac = DeviceRecord.isMac(other.record.by)
                let keepMine = iAmMac == theyAreMac ? m.id < other.mirror.id : iAmMac
                let (kept, dropped) = keepMine ? (m.id, other.mirror.id) : (other.mirror.id, m.id)
                let stamp = max(now.milliseconds, other.record.at + 1)
                out.state.agreed[SyncKey.mirror(dropped).string] =
                    SyncRecord(item: nil, at: stamp, by: me, deleted: true, mergedInto: kept)
                // On if either was: something was making these copies.
                let i = out.config.mirrors.firstIndex { $0.id == m.id }!
                if keepMine {
                    if other.mirror.enabled { out.config.mirrors[i].enabled = true }
                } else {
                    out.config.mirrors.remove(at: i)
                    if m.enabled, !other.mirror.enabled {
                        var on = other.mirror
                        on.enabled = true
                        out.state.agreed[SyncKey.mirror(kept).string] = SyncRecord(item: SyncItem.mirror(on).json, at: stamp, by: me)
                    }
                }
            }
        }
    }
}
