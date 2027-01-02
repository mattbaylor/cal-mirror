import Foundation

/// What this device's calendars are called in iCloud.
///
/// A calendar's identifier means nothing on another device, so synced items
/// name their calendars by title and account. The account's name is not the
/// same everywhere either: one Google account can be "me@example.com" on a Mac
/// and "Gmail" on an iPhone. If each device wrote its own name back, the two
/// would overwrite each other forever, and each would leave the other looking
/// for a calendar it does not have.
///
/// So a calendar keeps the name it was first shared under, and each device
/// remembers which of its own calendars that is.
///
/// Matching is strict, unlike `CalRef.resolve`: an account that does not match
/// is a miss, even when the title fits. "Calendar" and "Work" are on every
/// device, and a phone standing in for the Mac with the wrong one would copy
/// somebody's private events into a shared calendar. A miss is only shown to
/// the owner, who can say which calendar it is (`link`).
public struct CalendarNames: Codable, Equatable, Sendable {
    struct Known: Codable, Equatable, Sendable {
        /// The name in iCloud.
        var shared: CalRef
        /// The name here when that was settled, to notice a rename.
        var local: CalRef
    }
    /// By this device's calendar identifier.
    private(set) var known: [String: Known] = [:]

    public init() {}

    /// The name `ref` goes by in iCloud. Never carries an identifier.
    public func shared(_ ref: CalRef) -> CalRef {
        guard let id = ref.identifier, let k = known[id] else { return ref.bare }
        // A new title is a rename and belongs to every device. A new account
        // name is this device's business.
        return ref.title == k.local.title ? k.shared : CalRef(title: ref.title, account: k.shared.account)
    }

    /// `ref` with this device's identifier and names. Returned as it is when
    /// the calendar is not here, or when more than one could be meant.
    public mutating func pin(_ ref: CalRef, in calendars: [CalendarInfo]) -> CalRef {
        if let id = ref.identifier, let c = calendars.first(where: { $0.identifier == id }) {
            if known[id] == nil {
                let name = ref.account == nil ? CalRef(c).bare : ref.bare
                known[id] = Known(shared: name, local: name)
            }
            return CalRef(c)
        }
        guard !ref.title.isEmpty else { return ref }
        // Not `ref.bare`: EventKit may have reissued the identifier of a
        // calendar that goes by another name in iCloud.
        var name = shared(ref)
        guard let c = find(name, in: calendars) ?? find(ref.bare, in: calendars) else { return ref }
        if name.account == nil { name.account = c.account }
        known[c.identifier] = Known(shared: name, local: CalRef(c).bare)
        return CalRef(c)
    }

    private func find(_ name: CalRef, in calendars: [CalendarInfo]) -> CalendarInfo? {
        func only(_ found: [CalendarInfo]) -> CalendarInfo? { found.count == 1 ? found[0] : nil }
        let now = calendars.filter { shared(CalRef($0)) == name }
        if !now.isEmpty { return only(now) }
        // Renamed here, by a device that has not heard.
        let before = calendars.filter { known[$0.identifier]?.shared == name }
        if !before.isEmpty { return only(before) }
        // A reference from before accounts were stored.
        return name.account == nil ? only(calendars.filter { $0.title == name.title }) : nil
    }

    /// The owner says that the calendar `ref` names is `calendar` on this
    /// device. Nothing changes for the other devices.
    public mutating func link(_ ref: CalRef, to calendar: CalendarInfo) {
        let name = shared(ref)
        known = known.filter { $0.value.shared != name }
        known[calendar.identifier] = Known(shared: name, local: CalRef(calendar).bare)
    }

    /// The names of the calendars this device can act on, for the others to
    /// read. Two that share a name are left out, because nobody else could say
    /// which is meant, unless `config` already points at one of them here.
    public func published(_ calendars: [CalendarInfo], config: Config) -> [CalRef] {
        let here = Set(calendars.map(\.identifier))
        var pinned = Set<CalRef>()
        _ = config.mapCalendars { ref in
            if let id = ref.identifier, here.contains(id) { pinned.insert(shared(ref)) }
            return ref
        }
        let counts = Dictionary(calendars.map { (shared(CalRef($0)), 1) }, uniquingKeysWith: +)
        return pinned.union(counts.filter { $0.value == 1 }.keys)
            .sorted { ($0.title, $0.account ?? "") < ($1.title, $1.account ?? "") }
    }
}

extension CalRef {
    /// Title and account only.
    var bare: CalRef { CalRef(title: title, account: account) }
}
