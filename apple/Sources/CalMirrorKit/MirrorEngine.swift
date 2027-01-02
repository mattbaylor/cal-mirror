import Foundation
import EventKit

/// The result of syncing one mirror.
public struct MirrorResult: Identifiable, Sendable {
    public let id: String
    public let name: String
    public var ok: Bool
    /// A real failure — something the user has to fix. Drives the ✗ health icon.
    public var error: String?
    /// How many events this mirror skipped because an earlier mirror already
    /// writes an identical block into the same destination.
    public var deduped = 0
    /// A benign explanation for a cycle that did nothing: disabled, paused,
    /// deferred, or skipped because the source hadn't moved. Kept apart from
    /// `error` because these used to share a field, which made a healthy skip
    /// render as a hard failure in the menu bar.
    public var note: String?
    public var created = 0, updated = 0, unchanged = 0, deleted = 0
    public var total: Int { created + updated + unchanged }

    /// The note on a mirror that another device runs.
    public static let elsewhere = "another device"
    public var isElsewhere: Bool { note == Self.elsewhere }

    public init(id: String, name: String, ok: Bool, error: String? = nil, note: String? = nil,
                created: Int = 0, updated: Int = 0, unchanged: Int = 0, deleted: Int = 0) {
        self.id = id; self.name = name; self.ok = ok; self.error = error; self.note = note
        self.created = created; self.updated = updated; self.unchanged = unchanged; self.deleted = deleted
    }
}

/// Cross-platform EventKit sync engine. Identical on macOS and iOS/iPadOS —
/// only scheduling and UI differ per platform.
/// `@unchecked Sendable`: the store and `lastOwned` are touched only during a
/// sync, and callers serialize syncs (the Store's `!syncing` guard), so the one
/// long-lived engine can be handed to a background task safely.
public final class MirrorEngine: CalendarAccess, @unchecked Sendable {
    private let store: EKEventStore
    /// Owned-copy count from each mirror's last successful sync, used by
    /// `SnapshotGuard` to veto reconciling against a collapsed/stale view.
    /// Meaningful only on a long-lived engine (reuse one instance across syncs).
    private var lastOwned: [String: Int] = [:]
    /// When each mirror last synced cleanly, so a warning banner can say how
    /// long it has been broken. Engine-lifetime only — a daemon restart forgets,
    /// and the banner simply omits the date until the first clean cycle.
    private var lastSuccessAt: [String: Date] = [:]
    /// The source digest from each mirror's last completed cycle, so a
    /// change-driven pass can skip mirrors whose source hasn't moved.
    private var lastSourceDigest: [String: UInt64] = [:]
    /// `store` is for the engine check (`EngineCheck`), which writes its
    /// fixtures through the same store the engine reads, so a fixture is
    /// never waiting on another store instance to notice it. Everything else
    /// takes the default.
    public init(store: EKEventStore = EKEventStore()) { self.store = store }

    // MARK: Change notifications

    /// Call `onChange` whenever this engine's store reports a change — local
    /// edits, and remote changes once a CalDAV/Exchange pull lands. Scoped to our
    /// own store, and returns the observer token for the caller to hold.
    ///
    /// The engine owns the `EKEventStore`, so it owns the observation too; the
    /// daemon just decides what to do about it.
    public func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: nil) { _ in onChange() }
    }

    public func stopObserving(_ token: NSObjectProtocol) {
        NotificationCenter.default.removeObserver(token)
    }

    // MARK: Access

    public func requestAccess() async -> Bool {
        do { return try await store.requestFullAccessToEvents() } catch { return false }
    }

    /// Ask EventKit to pull the local CalDAV cache up to date. Cheap and async on
    /// the daemon side; the per-mirror stability check below is what actually waits
    /// for the snapshot to settle before we reconcile.
    public func refreshSources() { store.refreshSourcesIfNecessary() }

    /// Diagnostic: totals + duplicate-group count for a destination, read through
    /// the engine's OWN store (the authoritative one in production).
    public func debugStats(title: String, pastDays: Double = 400, futureDays: Double = 400)
        -> (total: Int, unique: Int, dupGroups: Int) {
        guard let cal = store.calendars(for: .event).first(where: { $0.title == title }) else { return (-1, -1, -1) }
        let now = Date()
        let evs = store.events(matching: store.predicateForEvents(
            withStart: now.addingTimeInterval(-pastDays * 86400),
            end: now.addingTimeInterval(futureDays * 86400), calendars: [cal]))
        var fp: [String: Int] = [:]
        for e in evs where (e.url?.scheme ?? "").hasPrefix("x-calmirror") && !(e.url?.scheme ?? "").contains("status") {
            fp[fingerprint(e, now: now), default: 0] += 1
        }
        return (evs.count, fp.count, fp.filter { $0.value > 1 }.count)
    }

    public func calendars() -> [CalendarInfo] {
        store.calendars(for: .event).map(Self.info).sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    /// The calendar the system would put a new event in — what zero-decision
    /// setup infers as the one accepted requests are written to. Nil when
    /// there is none, or it cannot be written to; the caller falls back to
    /// the first writable calendar and says so.
    public func defaultCalendar() -> CalendarInfo? {
        guard let c = store.defaultCalendarForNewEvents, c.allowsContentModifications else { return nil }
        return CalendarInfo(title: c.title, account: c.source.title,
                            identifier: c.calendarIdentifier, writable: true)
    }

    // MARK: Sync

    /// Sync every enabled mirror in `config`. `log` receives progress lines.
    ///
    /// `trigger` says why this cycle is running. A `.change` cycle may skip
    /// mirrors whose source hasn't moved; `.floor` and `.first` always do the
    /// full reconcile, which is what keeps the destination self-healing — see
    /// `syncMirror`.
    ///
    /// `only` names the mirrors this device writes, when several share the
    /// config (`Runner`); nil is all of them. `retired` maps mirrors that were
    /// merged into another to that one, which takes over their copies
    /// (`SyncState.retired`).
    @discardableResult
    public func syncAll(_ config: Config, now: Date = Date(),
                        trigger: SyncScheduler.Reason = .floor,
                        only: Set<String>? = nil, retired: [String: String] = [:],
                        log: ((String) -> Void)? = nil) -> [MirrorResult] {
        let reversed = reversedMirrorIds(in: config)
        // Shared across the cycle so a later mirror can see that an earlier one
        // already put an identical block in the same destination. Config order
        // decides the winner, which keeps the outcome stable between runs.
        var claims = DestinationClaims()
        return config.mirrors.map { m in
            if !m.enabled { return MirrorResult(id: m.id, name: m.name, ok: true, note: "disabled") }
            if let only, !only.contains(m.id) { return MirrorResult(id: m.id, name: m.name, ok: true, note: MirrorResult.elsewhere) }
            if reversed.contains(m.id) {
                log?("[\(m.id)] REFUSED: reverse of another mirror — would create a copy loop")
                return MirrorResult(id: m.id, name: m.name, ok: false,
                                    error: "Reverse of another mirror — refused to avoid a loop")
            }
            return syncMirror(m, allMirrors: config.mirrors, now: now, trigger: trigger,
                              dedupe: config.dedupeDestinations, retired: retired, claims: &claims, log: log)
        }
    }

    /// Mirror ids that form an A->B / B->A reverse pair — both sides are refused.
    /// Resolves each mirror to calendar identifiers, then defers to the pure
    /// `ReverseDetector` (unit-tested without EventKit).
    private func reversedMirrorIds(in config: Config) -> Set<String> {
        let pairs: [ReverseDetector.Pair] = config.mirrors.filter { $0.enabled }.compactMap { m in
            guard let s = findCalendar(m.source)?.calendarIdentifier,
                  let d = findCalendar(m.dest)?.calendarIdentifier else { return nil }
            return ReverseDetector.Pair(id: m.id, source: s, dest: d)
        }
        return ReverseDetector.reversedIds(pairs)
    }

    /// For the UI: would a (source -> dest) mirror reverse an existing one?
    /// Returns the conflicting mirror if so.
    public func reverseConflict(source: CalRef, dest: CalRef,
                                in mirrors: [Mirror], excluding id: String? = nil) -> Mirror? {
        guard let s = findCalendar(source)?.calendarIdentifier,
              let d = findCalendar(dest)?.calendarIdentifier else { return nil }
        return mirrors.first { m in
            m.id != id
                && findCalendar(m.source)?.calendarIdentifier == d
                && findCalendar(m.dest)?.calendarIdentifier == s
        }
    }

    /// Remove ALL mirror-tagged events from every configured destination, and
    /// every rule event from the calendars rules place into.
    ///
    /// One commit per mirror, and every one reported: a destination EventKit
    /// refuses is named in `failures` and its removals are not counted, and it
    /// does not take the other destinations' removals down with it. The span
    /// is at least 800 days either side and never narrower than the mirror's
    /// own window, fetched a year at a time (`events(in:from:to:)`).
    public func purge(_ config: Config, now: Date = Date(),
                      log: ((String) -> Void)? = nil) -> (removed: Int, failures: [String]) {
        var removed = 0
        var failures: [String] = []
        let targets: [(id: String, dest: CalRef, past: Double, future: Double)] = config.mirrors.map { (id: $0.id, dest: $0.dest, past: $0.windowPastDays, future: $0.windowFutureDays) }
            + config.rules.map { (id: $0.id, dest: $0.target, past: 0, future: 0) }
        for m in targets {
            guard let dest = findCalendar(m.dest) else {
                log?("[\(m.id)] purge: destination not found, skipped")
                continue
            }
            let past = max(800, m.past + 1) * 86400
            let future = max(800, m.future + 1) * 86400
            let tagged = events(in: dest, from: now.addingTimeInterval(-past), to: now.addingTimeInterval(future))
                .filter { Markers.isMirrorTag($0.url) }
            var staged = 0
            var refused: String?
            for ev in tagged {
                do { try store.remove(ev, span: .thisEvent, commit: false); staged += 1 }
                catch { refused = refused ?? error.localizedDescription }
            }
            do {
                try store.commit()
            } catch {
                store.reset()
                failures.append("[\(m.id)] \(dest.title): nothing removed, commit failed: \(error.localizedDescription)")
                continue
            }
            removed += staged
            log?("[\(m.id)] purge: removed \(staged) of \(tagged.count) from \(dest.title)")
            if let refused {
                failures.append("[\(m.id)] \(dest.title): \(tagged.count - staged) not removed: \(refused)")
            }
        }
        return (removed, failures)
    }

    /// Every event in `cal` between two instants. EventKit matches at most
    /// four years per predicate and drops the rest without saying so, so a
    /// wide span is fetched a year at a time. An event that straddles a
    /// boundary comes back from both years; it is kept once.
    private func events(in cal: EKCalendar, from: Date, to: Date) -> [EKEvent] {
        var out: [EKEvent] = []
        var seen = Set<String>()
        for (start, end) in Self.yearSpans(from: from, to: to) {
            for ev in store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [cal]))
            where seen.insert("\(ev.calendarItemIdentifier)#\(ev.startDate?.timeIntervalSince1970 ?? 0)").inserted {
                out.append(ev)
            }
        }
        return out
    }

    /// `from`..<`to` cut into consecutive spans of at most 365 days, the last
    /// one short. Public for cmk-check.
    public static func yearSpans(from: Date, to: Date) -> [(start: Date, end: Date)] {
        var spans: [(start: Date, end: Date)] = []
        var start = from
        while start < to {
            let end = min(start.addingTimeInterval(365 * 86400), to)
            spans.append((start, end))
            start = end
        }
        return spans
    }

    // MARK: Request page

    /// Everything in the blocking calendars between two instants, reduced to
    /// the three facts derivation may see. This is the boundary the privacy
    /// claim is made at: title, location, attendees, calendar and account stop
    /// here. Free-marked and cancelled events do not block — the owner said so
    /// on the event itself. Heartbeat banners and mirror copies are skipped;
    /// the source they copy is already counted, and the banner is not a meeting.
    ///
    /// The one deliberate exception to "every event on a watched calendar
    /// blocks" is a rule event whose own marker says to look past it, and
    /// mirror copies of one. The owner chose that on the rule.
    public func busyIntervals(in calendars: [CalRef], from: Date, to: Date) -> [BusyInterval] {
        let cals = calendars.compactMap(findCalendar)
        guard !cals.isEmpty else { return [] }
        let evs = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: cals))
        return evs.compactMap { ev in
            guard let start = ev.startDate, let end = ev.endDate else { return nil }
            if ev.availability == .free || ev.status == .canceled { return nil }
            if let sc = ev.url?.scheme, sc.hasPrefix(Markers.heartbeatScheme) { return nil }
            if Markers.hiddenFromAskWhen(ev.url) { return nil }
            if let me = ev.attendees?.first(where: { $0.isCurrentUser }), me.participantStatus == .declined { return nil }
            return BusyInterval(start: start, end: end, isAllDay: ev.isAllDay)
        }
    }

    /// The URL scheme an accepted request's event carries, so a second accept
    /// of the same request finds the event it already wrote instead of writing
    /// twice. Not an `x-calmirror` prefix on purpose: those mark copies the
    /// mirrors own and skip as sources, and an accepted request is a real event
    /// that mirrors should copy like any other.
    public static let requestScheme = "x-askwhen"

    /// Write the accepted request into the owner's request calendar. Idempotent
    /// on `requestID`: if an event tagged with it already exists there, that is
    /// returned untouched. Returns the event identifier.
    public func writeAcceptedEvent(requestID: String, title: String, location: String?, notes: String?,
                                   start: Date, end: Date, into ref: CalRef) throws -> String {
        guard let cal = findCalendar(ref) else { throw RequestPageError.noRequestCalendar }
        guard cal.allowsContentModifications else { throw RequestPageError.calendarReadOnly(cal.title) }
        let tag = URL(string: "\(Self.requestScheme):\(requestID)")
        let window = store.predicateForEvents(withStart: start.addingTimeInterval(-86400),
                                              end: end.addingTimeInterval(86400), calendars: [cal])
        if let existing = store.events(matching: window).first(where: { $0.url == tag }) {
            return existing.eventIdentifier
        }
        let ev = EKEvent(eventStore: store)
        ev.calendar = cal
        ev.title = title
        ev.location = location
        ev.notes = notes
        ev.startDate = start
        ev.endDate = end
        ev.url = tag
        ev.availability = .busy
        try store.save(ev, span: .thisEvent, commit: true)
        return ev.eventIdentifier
    }

    // MARK: - Internals

    /// EventKit's own order, unsorted, so a name-only match picks the same
    /// calendar it always did.
    private func findCalendar(_ ref: CalRef) -> EKCalendar? {
        let all = store.calendars(for: .event)
        guard let hit = ref.resolve(in: all.map(Self.info)) else { return nil }
        return all.first { $0.calendarIdentifier == hit.identifier }
    }

    private static func info(_ c: EKCalendar) -> CalendarInfo {
        CalendarInfo(title: c.title, account: c.source.title,
                     identifier: c.calendarIdentifier, writable: c.allowsContentModifications)
    }

    private func keyFor(_ ev: EKEvent, now: Date) -> String {
        let start = Int((ev.startDate ?? now).timeIntervalSince1970)
        // Prefer the stable external identifier. Subscribed/feed calendars often
        // expose no external id (and an unstable eventIdentifier); the old fallback
        // to a random UUID re-keyed those events on every fetch. Fall back to a
        // deterministic content hash instead.
        let base: String
        if let ext = ev.calendarItemExternalIdentifier, !ext.isEmpty {
            base = ext
        } else {
            let end = Int((ev.endDate ?? ev.startDate ?? now).timeIntervalSince1970)
            base = "c:\(ev.title ?? "")#\(end)#\(ev.isAllDay ? 1 : 0)#\(ev.location ?? "")"
        }
        return Data("\(base)#\(start)".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Content signature used as the *fuzzy* dedup axis: two events that match on
    /// title + start + end + all-day are treated as the same event even if their
    /// marker keys diverge. The title MUST be the *projected* title (what the copy
    /// actually contains) so a redacted copy still fuzzy-matches its source.
    private func fingerprintOf(title: String, start: Date?, end: Date?, allDay: Bool, now: Date) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = Int((start ?? now).timeIntervalSince1970)
        let e = Int((end ?? now).timeIntervalSince1970)
        return "\(t)|\(s)|\(e)|\(allDay)"
    }
    private func fingerprint(_ ev: EKEvent, now: Date) -> String {
        fingerprintOf(title: ev.title ?? "", start: ev.startDate, end: ev.endDate, allDay: ev.isAllDay, now: now)
    }

    // MARK: Projection

    private struct Snap { var title: String; var location: String?; var notes: String?
                          var availability: EKEventAvailability; var alarmSig: String; var copyAlarms: Bool }

    /// The single source of truth for what a copy should contain, given the
    /// mirror's projection and any per-event control tag in the source NOTES
    /// (parsed once by the caller and passed in as `nt`).
    private func snapshot(_ src: EKEvent, tags nt: NoteTags, mirror m: Mirror) -> Snap {
        let p = m.projection
        let redact: Bool, loc: Bool, alarms: Bool, busy: Bool
        let notes: NotesMode
        if nt.forcePrivate {            // #private wins: nothing but a block
            redact = true; loc = false; notes = .none; alarms = false; busy = true
        } else if nt.forcePublic {      // #public: replicate content, availability from source
            redact = false; loc = true; notes = .full; alarms = p.alarms; busy = false
        } else {
            redact = (p.title == .redact); loc = p.location; notes = p.notes
            alarms = p.alarms; busy = (p.availability == .busy)
        }
        // Title is copied verbatim now — tags live in notes, not the title.
        let raw = src.title ?? ""
        let base = redact ? (p.titleText.isEmpty ? "Busy" : p.titleText)
                          : (raw.isEmpty ? "(no title)" : raw)
        // The prefix rides on whatever title survived redaction, so a busy-only
        // mirror can still label which mirror a block came from.
        let title = p.prefixed(base)
        // Subscribed feeds report .notSupported, which the destination coerces to
        // .busy on write, so comparing against it would flag a diff every run.
        let resolved: EKEventAvailability = busy ? .busy : src.availability
        let avail: EKEventAvailability = (resolved == .notSupported) ? .busy : resolved
        var copiedNotes: String?
        switch notes {
        case .none: copiedNotes = nil
        case .tags: copiedNotes = renderTagsOnly(src.notes)
        case .full: copiedNotes = renderCopiedNotes(src.notes, copyNotesTags: m.copyNotesTags)
        }
        // The link rides on whatever notes survived, and orthogonally to them —
        // a copy with no notes at all still gets the link if it is asked for.
        // #private suppresses it along with everything else: the point of a
        // redacted block is that it says nothing about the meeting, and a
        // meeting URL says plenty.
        if p.sourceLink && !nt.forcePrivate {
            copiedNotes = withSourceLink(copiedNotes, src.url)
        }
        return Snap(title: title, location: loc ? src.location : nil, notes: copiedNotes,
                    availability: avail, alarmSig: alarms ? alarmSig(src.alarms) : "", copyAlarms: alarms)
    }

    /// Order-independent fingerprint of an alarm set, so differ() can tell whether
    /// the copy's alarms already match without re-saving every run.
    private func alarmSig(_ alarms: [EKAlarm]?) -> String {
        guard let a = alarms, !a.isEmpty else { return "" }
        return a.map { $0.absoluteDate.map { "@\(Int($0.timeIntervalSince1970))" } ?? "r\(Int($0.relativeOffset))" }
            .sorted().joined(separator: ",")
    }
    private func cloneAlarm(_ a: EKAlarm) -> EKAlarm {
        if let d = a.absoluteDate { return EKAlarm(absoluteDate: d) }
        return EKAlarm(relativeOffset: a.relativeOffset)
    }

    // MARK: Status banner

    /// The mirror's existing banner in `dest`, if any. Searched over a wide past
    /// window because a warning can sit on the day it was raised for as long as
    /// the outage lasts.
    private func findBanner(dest: EKCalendar, mirror m: Mirror, now: Date) -> EKEvent? {
        let evs = store.events(matching: store.predicateForEvents(
            withStart: now.addingTimeInterval(-400 * 86400),
            end: now.addingTimeInterval(2 * 86400), calendars: [dest]))
        let legacyHB = m.legacyScheme.map { $0 + "-status" }
        return evs.first { ev in
            guard let sc = ev.url?.scheme, sc == Markers.heartbeatScheme || sc == legacyHB else { return false }
            if sc == legacyHB { return true }
            let opaque = ev.url!.absoluteString.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            return opaque == m.id
        }
    }

    /// Carry out whatever `HeartbeatPolicy` decided. Pinned to today, so a
    /// standing warning moves forward once a day rather than stranding itself on
    /// the date the outage began — presence is the signal here, not position.
    ///
    /// Throws when EventKit refuses the write. A warning that cannot be
    /// raised, or one left standing that cannot be cleared, is something the
    /// owner has to hear about from the app, since the calendar cannot say it.
    private func applyBanner(_ health: HeartbeatPolicy.Health, mirror m: Mirror,
                             dest: EKCalendar, existing: EKEvent?, now: Date,
                             lookUpIfMissing: Bool = true) throws {
        // The success path has already scanned the destination and passes what it
        // found, so it opts out of the lookup: searching again on every healthy
        // cycle would be a wide query per mirror for a banner that is almost
        // always absent — and once syncs are change-driven, cycles are frequent.
        var banner = existing
        if banner == nil, lookUpIfMissing, health != .unknown {
            banner = findBanner(dest: dest, mirror: m, now: now)
        }
        let dayStart = Calendar.current.startOfDay(for: now)
        let action = HeartbeatPolicy.decide(
            enabled: m.showHeartbeat, health: health, existingTitle: banner?.title,
            mirrorName: m.name, lastSuccess: lastSuccessAt[m.id], now: now)

        switch action {
        case .none:
            // A banner whose text is right but which is sitting on an older day
            // still needs moving to today; that is the one write an ongoing
            // outage costs, and it costs it once a day.
            if case .failing = health, let b = banner, b.startDate != dayStart {
                b.isAllDay = true; b.startDate = dayStart; b.endDate = dayStart
                try store.save(b, span: .thisEvent, commit: true)
            }
        case .remove:
            if let b = banner { try store.remove(b, span: .thisEvent, commit: true) }
        case .write(let title):
            let ev = banner ?? EKEvent(eventStore: store)
            ev.calendar = dest
            ev.isAllDay = true; ev.startDate = dayStart; ev.endDate = dayStart
            ev.title = title
            ev.url = Markers.heartbeatURL(mirrorId: m.id)
            try store.save(ev, span: .thisEvent, commit: true)
        }
    }

    /// Adapt an `EKEvent` into the pure slice `EventFilters` reads, so every
    /// selection rule stays testable without EventKit.
    private func filterable(_ ev: EKEvent) -> FilterableEvent {
        let now = Date()
        // An event with no attendees is one the user made for themselves: neither
        // accepted nor pending, so the `unanswered` rule must not eat it.
        var reply = FilterableEvent.Reply.none
        if let me = ev.attendees?.first(where: { $0.isCurrentUser }) {
            switch me.participantStatus {
            case .declined: reply = .declined
            case .accepted: reply = .accepted
            case .pending, .tentative: reply = .pending
            default: reply = .none
            }
        }
        return FilterableEvent(
            title: ev.title ?? "",
            start: ev.startDate ?? now,
            end: ev.endDate ?? ev.startDate ?? now,
            isAllDay: ev.isAllDay,
            isFree: ev.availability == .free,
            isCanceled: ev.status == .canceled,
            reply: reply)
    }

    /// True if `ev` is itself a cal-mirror artifact — a copy some mirror wrote, or
    /// a heartbeat banner — so it's skipped as a source (no copy-of-a-copy).
    /// A rule's event is an original, and is copied like one unless its marker
    /// says to keep it out of mirrors.
    private func isMirrorArtifact(_ ev: EKEvent, mirrors: [Mirror]) -> Bool {
        guard let sc = ev.url?.scheme else { return false }
        if sc == Markers.ruleScheme { return Markers.rule(of: ev.url)?.hiddenFromMirrors ?? true }
        if sc.hasPrefix(Markers.scheme) { return true }              // x-calmirror marker + status
        if Markers.owner(of: ev.url, mirrors: mirrors) != nil { return true }
        return mirrors.contains { ($0.legacyScheme.map { $0 + "-status" }) == sc }
    }

    /// Read `count` until it holds still, or give up after 12 seconds. A cold
    /// store hands out a partial calendar at first.
    private func settle(_ count: () -> Int) -> (stable: Bool, count: Int) {
        var prev = -1, stableReads = 0, waited = 0.0
        let pollStep = 1.5, pollMax = 12.0
        while stableReads < 2 && waited <= pollMax {
            let c = count()
            if c == prev { stableReads += 1 } else { stableReads = 0; prev = c }
            if stableReads < 2 { Thread.sleep(forTimeInterval: pollStep); waited += pollStep }
        }
        return (stableReads >= 2, prev)
    }

    private func syncMirror(_ m: Mirror, allMirrors: [Mirror], now: Date,
                            trigger: SyncScheduler.Reason = .floor,
                            dedupe: Bool = false, retired: [String: String] = [:],
                            claims: inout DestinationClaims,
                            log: ((String) -> Void)?) -> MirrorResult {
        var r = MirrorResult(id: m.id, name: m.name, ok: true)
        // Destination first: the banner lives there, so a failure we can't write
        // anywhere is a failure we can't announce. A missing or read-only
        // destination is exactly that case — nothing to do but report it.
        guard let dest = findCalendar(m.dest) else {
            r.ok = false; r.error = "Destination not found"; return r
        }
        guard dest.allowsContentModifications else {
            r.ok = false; r.error = "Destination is read-only"; return r
        }
        func fail(_ why: String) -> MirrorResult {
            r.ok = false; r.error = why
            // Looked up again: after a failed commit the store has been reset,
            // and the calendar fetched before it is no longer one to save into.
            let target = findCalendar(m.dest) ?? dest
            do {
                try applyBanner(.failing(why), mirror: m, dest: target,
                                existing: findBanner(dest: target, mirror: m, now: now), now: now)
            } catch {
                r.error = "\(why) (the warning could not be written: \(error.localizedDescription))"
                log?("[\(m.id)] ERROR — warning not written: \(error.localizedDescription)")
            }
            return r
        }
        // Synced or deferred, but the banner write was refused: the copies are
        // fine, a stale warning may be standing in the calendar, and only the
        // app can say so.
        func bannerFailed(_ error: Error) {
            r.ok = false
            r.error = "The warning in this calendar could not be updated: \(error.localizedDescription)"
            log?("[\(m.id)] ERROR — warning not updated: \(error.localizedDescription)")
        }
        guard let source = findCalendar(m.source) else { return fail("Source not found") }
        if source.calendarIdentifier == dest.calendarIdentifier {
            return fail("Source and destination are the same")
        }

        let winStart = now.addingTimeInterval(-m.windowPastDays * 86400)
        let winEnd = now.addingTimeInterval(m.windowFutureDays * 86400)

        store.refreshSourcesIfNecessary()

        let srcEvents = store.events(matching:
            store.predicateForEvents(withStart: winStart, end: winEnd, calendars: [source]))
        var srcList: [EKEvent] = []
        var snaps: [Snap] = []                 // parallel to srcList; built once per event
        var desiredList: [Reconciler.Desired] = []
        var deduped = 0
        for ev in srcEvents {
            if isMirrorArtifact(ev, mirrors: allMirrors) { continue }   // don't re-mirror a copy/heartbeat
            let nt = scanNoteTags(ev.notes)
            if nt.skip { continue }                                     // honor #nomirror
            // Property selection (declined/canceled/all-day/hours/…) runs before
            // the tag filter and is FINAL: #public and #private govern how much
            // of an event crosses over, not whether it does, so neither rescues
            // an event a filter dropped.
            if !m.filters.admits(filterable(ev)) { continue }
            if let f = m.tagFilter, !f.admits(nt) { continue }          // include/reject by notes tag
            let snap = snapshot(ev, tags: nt, mirror: m)
            srcList.append(ev)
            snaps.append(snap)
            // Fingerprint uses the PROJECTED title so a redacted copy still
            // fuzzy-matches its source (the copy carries the projected title).
            let fp = fingerprintOf(title: snap.title, start: ev.startDate,
                                   end: ev.endDate, allDay: ev.isAllDay, now: now)
            // An earlier mirror already writing this exact block here means a
            // second copy would be a visible duplicate on a calendar the user
            // very likely shares. Because the fingerprint carries the PROJECTED
            // title, mirrors that redact differently never collide — only
            // genuinely identical blocks collapse.
            if dedupe && !claims.claim(dest: dest.calendarIdentifier, fingerprint: fp) {
                srcList.removeLast(); snaps.removeLast()
                deduped += 1
                continue
            }
            // A copy of a rule event keeps its source's "not on AskWhen.me".
            let suffix = Markers.hiddenFromAskWhen(ev.url) ? Markers.hiddenFromAskWhenSuffix : ""
            desiredList.append(.init(key: keyFor(ev, now: now) + suffix, fingerprint: fp))
        }


        // Has this mirror's source actually moved? Digesting what we want is
        // cheap; the settle-wait and destination scan below are not. On a
        // change-driven cycle a store-wide notification means SOMETHING changed
        // somewhere — usually in one calendar — and without this every mirror
        // pays full price for it.
        //
        // Only ever skipped on a `.change` cycle. The scheduled floor always does
        // the full reconcile, so the destination stays self-healing: a copy
        // someone deleted by hand is restored within the interval, and the
        // fast path can never quietly become the only path.
        let digest = SourceDigest.of(desiredList)
        if trigger == .change, lastSuccessAt[m.id] != nil, lastSourceDigest[m.id] == digest {
            r.ok = true; r.note = "unchanged"
            return r
        }

        // The mirror a copy belongs to, seeing through one that was merged.
        func copyOwner(of url: URL?) -> (id: String, key: String, isRetired: Bool)? {
            guard let o = Markers.owner(of: url, mirrors: allMirrors) else { return nil }
            guard let kept = retired[o.id] else { return (o.id, o.key, false) }
            return (kept, o.key, true)
        }

        // --- Stale-snapshot protection ---------------------------------------
        // A fresh EKEventStore serves a partial CalDAV snapshot until it settles.
        // Refresh, then wait until the destination's owned-copy count is stable
        // across reads; SnapshotGuard then vetoes acting on an unsettled or
        // collapsed view (which is what created/kept duplicates). Runs on a
        // background queue, so the brief blocking waits are fine.
        func ownedCount() -> Int {
            store.events(matching: store.predicateForEvents(
                withStart: winStart.addingTimeInterval(-86400),
                end: winEnd.addingTimeInterval(86400), calendars: [dest]))
                .reduce(0) { copyOwner(of: $1.url)?.id == m.id ? $0 + 1 : $0 }
        }
        let view = settle(ownedCount)
        if case let .skip(why) = SnapshotGuard.decide(
            stabilized: view.stable, count: view.count, lastKnown: lastOwned[m.id]) {
            r.ok = true; r.note = "deferred: \(why)"
            log?("[\(m.id)] DEFER — \(why)")
            // .unknown, deliberately: a deferral neither raises a warning nor
            // clears one that is already up.
            do { try applyBanner(.unknown, mirror: m, dest: dest, existing: nil, now: now) }
            catch { bannerFailed(error) }
            return r
        }

        let dstEvents = store.events(matching: store.predicateForEvents(
            withStart: winStart.addingTimeInterval(-86400),
            end: winEnd.addingTimeInterval(86400), calendars: [dest]))
        // Collect every mirror-owned copy (NOT a dictionary — duplicate keys must
        // survive so the reconciler can collapse them). Heartbeat handled apart.
        var ownedEvents: [EKEvent] = []
        var ownedRaw: [(key: String, fp: String, id: String)] = []
        var heartbeat: EKEvent?
        let legacyHB = m.legacyScheme.map { $0 + "-status" }
        for ev in dstEvents {
            if let sc = ev.url?.scheme, sc == Markers.heartbeatScheme || sc == legacyHB {
                let opaque = ev.url!.absoluteString.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                if sc == legacyHB || opaque == m.id { heartbeat = ev }
                continue
            }
            if let owner = copyOwner(of: ev.url), owner.id == m.id {
                ownedEvents.append(ev)
                ownedRaw.append((owner.key, fingerprint(ev, now: now), ev.calendarItemIdentifier))
            }
        }
        // Sort owned copies by a durable id so the reconciler's survivor pick
        // (lowest ref) is stable across runs; `ref` indexes `owned`.
        let sortedIdx = ownedEvents.indices.sorted { ownedRaw[$0].id < ownedRaw[$1].id }
        var owned: [EKEvent] = []
        var existingList: [Reconciler.Existing] = []
        for (ref, old) in sortedIdx.enumerated() {
            owned.append(ownedEvents[old])
            existingList.append(.init(ref: ref, key: ownedRaw[old].key, fingerprint: ownedRaw[old].fp))
        }

        // Which fields disagree, rather than merely whether any do. The counts
        // go into the cycle's log line: a mirror that rewrites the same events
        // every run is a real bug — wasted writes on a calendar you share, and
        // under realtime a periodic write is the one shape that can re-trigger
        // the sync that made it — and "~3" alone gives you nothing to chase.
        // A destination reads back only the availabilities it can hold. A local
        // ("On My iPhone/Mac") calendar holds none and reads .notSupported; one
        // that holds busy and free cannot keep a source's tentative. Comparing
        // against a value that cannot be stored flags it on every cycle and
        // rewrites every copy forever. Found by the engine check (EngineCheck).
        let holds = dest.supportedEventAvailabilities
        func storable(_ a: EKEventAvailability) -> Bool {
            switch a {
            case .busy: return holds.contains(.busy)
            case .free: return holds.contains(.free)
            case .tentative: return holds.contains(.tentative)
            case .unavailable: return holds.contains(.unavailable)
            default: return false
            }
        }
        func diffFields(_ copy: EKEvent, _ src: EKEvent, _ s: Snap, key: String) -> [String] {
            var out: [String] = []
            if copy.title != s.title { out.append("title") }
            if copy.startDate != src.startDate { out.append("start") }
            if copy.endDate != src.endDate { out.append("end") }
            if copy.isAllDay != src.isAllDay { out.append("allDay") }
            if (copy.location ?? "") != (s.location ?? "") { out.append("location") }
            if (copy.notes ?? "") != (s.notes ?? "") { out.append("notes") }
            if storable(s.availability), copy.availability != s.availability { out.append("availability") }
            if alarmSig(copy.alarms) != s.alarmSig { out.append("alarms") }
            if copy.url != Markers.copyURL(mirrorId: m.id, key: key) { out.append("marker") }
            // Apart from "marker", because a marker-only difference is left alone.
            if Markers.hiddenFromAskWhen(copy.url) != key.hasSuffix(Markers.hiddenFromAskWhenSuffix) { out.append("flags") }
            // Restamped, or the copy would answer to the merged mirror for good.
            if copyOwner(of: copy.url)?.isRetired == true { out.append("owner") }
            return out
        }
        func apply(_ copy: EKEvent, _ src: EKEvent, _ s: Snap, key: String) {
            copy.title = s.title
            copy.startDate = src.startDate; copy.endDate = src.endDate
            copy.isAllDay = src.isAllDay; copy.timeZone = src.timeZone
            copy.location = s.location; copy.notes = s.notes
            copy.availability = s.availability
            copy.alarms?.forEach { copy.removeAlarm($0) }
            if s.copyAlarms, let alarms = src.alarms { for a in alarms { copy.addAlarm(cloneAlarm(a)) } }
            copy.url = Markers.copyURL(mirrorId: m.id, key: key); copy.calendar = dest
        }
        // A write counts once EventKit takes it. A refused save used to be
        // counted as done, and the mirror shown healthy, while the copy never
        // landed; now the first refusal becomes the mirror's error.
        var pending = 0
        var refusedWrites = 0
        var firstRefusal: String?
        var aborted = false
        func attempt(_ write: () throws -> Void) -> Bool {
            do { try write(); return true } catch {
                refusedWrites += 1
                firstRefusal = firstRefusal ?? error.localizedDescription
                return false
            }
        }
        func maybeCommit(_ force: Bool = false) {
            guard !aborted, force || pending >= 50 else { return }
            do {
                try store.commit(); pending = 0
            } catch {
                // What was staged since the last commit is lost. Reset so it
                // cannot fail the next mirror's commit too; the events fetched
                // above are invalid after a reset, so this cycle stops writing
                // and the next one reconciles from what actually landed.
                store.reset()
                refusedWrites += pending; pending = 0; aborted = true
                firstRefusal = firstRefusal ?? "commit failed: \(error.localizedDescription)"
            }
        }

        // Pure planner decides create/match/delete and collapses duplicates.
        let plan = Reconciler.plan(desired: desiredList, existing: existingList)
        var changedFields: [String: Int] = [:]
        var staleKeys = 0
        for (di, ref) in plan.match {
            if aborted { break }
            let copy = owned[ref], src = srcList[di], s = snaps[di], key = desiredList[di].key
            let fields = diffFields(copy, src, s, key: key)

            // A marker-only difference means the copy's CONTENT is already right
            // and only its occurrence key is older than the one the source hashes
            // to now. Some feeds — on-call rotations especially — regenerate
            // `calendarItemExternalIdentifier` on every fetch, so the key churns
            // even though nothing about the event moved. Re-stamping buys nothing
            // and rewrites the same events forever: wasted writes on a calendar
            // you share, and under realtime a periodic write is the one shape
            // that can re-trigger the sync that produced it.
            //
            // Leaving the older key is safe. It still names this mirror, so
            // ownership and the delete-sweep are unaffected; the reconciler's
            // fingerprint pass re-adopts the copy each cycle at no cost. And any
            // real content change re-stamps anyway, because `apply` always
            // rewrites the marker.
            if fields == ["marker"] {
                staleKeys += 1
                r.unchanged += 1
            } else if !fields.isEmpty {
                for f in fields { changedFields[f, default: 0] += 1 }
                apply(copy, src, s, key: key)
                if attempt({ try store.save(copy, span: .thisEvent, commit: false) }) {
                    pending += 1; r.updated += 1
                }
            } else { r.unchanged += 1 }
            maybeCommit()
        }
        for di in plan.create {
            if aborted { break }
            let c = EKEvent(eventStore: store); apply(c, srcList[di], snaps[di], key: desiredList[di].key)
            if attempt({ try store.save(c, span: .thisEvent, commit: false) }) {
                pending += 1; r.created += 1
            }
            maybeCommit()
        }
        for ref in plan.delete {             // duplicate twins + stale copies (owned-only, safe)
            if aborted { break }
            if attempt({ try store.remove(owned[ref], span: .thisEvent, commit: false) }) {
                pending += 1; r.deleted += 1
            }
            maybeCommit()
        }
        maybeCommit(true)

        // Not a clean cycle, so none of the baselines below move: the change
        // digest especially, or a change-driven cycle would skip this mirror
        // as up to date and leave the refused writes unretried until the floor.
        if refusedWrites > 0 {
            let why = "\(refusedWrites) write\(refusedWrites == 1 ? "" : "s") refused by the calendar: \(firstRefusal ?? "no reason given")"
            log?("[\(m.id)] ERROR — \(why)")
            return fail(why)
        }

        // Status banner. Healthy is silent — this only clears whatever an
        // earlier failure left behind.
        lastSuccessAt[m.id] = now
        lastSourceDigest[m.id] = digest
        do {
            try applyBanner(.ok, mirror: m, dest: dest, existing: heartbeat, now: now,
                            lookUpIfMissing: false)
        } catch { bannerFailed(error) }

        // Trust this cycle's owned-copy count as the baseline the guard compares
        // future (possibly stale) snapshots against.
        lastOwned[m.id] = r.total

        var why = changedFields.isEmpty ? ""
            : " · changed: " + changedFields.sorted { $0.key < $1.key }
                .map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        // Surfaced rather than silently absorbed: it means the source feed
        // regenerates its event identifiers, which is worth knowing about even
        // though it now costs nothing.
        if staleKeys > 0 { why += " · stale keys×\(staleKeys) (source re-issues ids)" }
        // Say so rather than leaving a mirror looking like it found nothing.
        r.deduped = deduped
        if deduped > 0 { why += " · deduped×\(deduped) (already written by an earlier mirror)" }
        log?("[\(m.id)] +\(r.created) ~\(r.updated) =\(r.unchanged) -\(r.deleted)\(why)")
        return r
    }

    // MARK: - Rules

    /// Run every enabled rule in `config`: place what is due, take back what a
    /// live rule or the owner no longer wants. Call it before `syncAll`, so the
    /// mirrors see this cycle's events. `only` is as in `syncAll`. Returns the
    /// states to save.
    public func syncRules(_ config: Config, states: [String: RuleState], now: Date = Date(),
                          only: Set<String>? = nil,
                          log: ((String) -> Void)? = nil) -> (results: [RuleResult], states: [String: RuleState]) {
        var states = states
        let results = config.rules.map { rule -> RuleResult in
            guard rule.enabled else { return RuleResult(id: rule.id, name: rule.name, note: "disabled") }
            if let only, !only.contains(rule.id) { return RuleResult(id: rule.id, name: rule.name, note: MirrorResult.elsewhere) }
            var state = states[rule.id] ?? RuleState()
            let result = syncRule(rule, state: &state, now: now, log: log)
            states[rule.id] = state
            return result
        }
        return (results, states)
    }

    /// What the rule would do from here, without writing anything. The same
    /// plan the pass follows.
    public func previewRule(_ rule: Rule, state: RuleState, now: Date = Date()) -> RuleResult {
        var r = RuleResult(id: rule.id, name: rule.name)
        do { r.occurrences = try view(of: rule, state: state, now: now).plan }
        catch { r.error = error.localizedDescription }
        return r
    }

    /// How many of this rule's events have not begun yet: the ones
    /// `removeRuleEvents` would take out.
    public func upcomingRuleEvents(_ rule: Rule, state: RuleState, now: Date = Date()) -> Int {
        ruleEvents(of: rule, state: state, now: now).filter { $0.event.startDate > now }.count
    }

    /// Remove the events a rule has placed that have not begun, for when the
    /// rule itself is being deleted. Past ones stay. All of them or, when the
    /// calendar refuses, none.
    public func removeRuleEvents(_ rule: Rule, state: RuleState, now: Date = Date()) throws -> Int {
        let upcoming = ruleEvents(of: rule, state: state, now: now).filter { $0.event.startDate > now }
        do {
            for (_, ev) in upcoming { try store.remove(ev, span: .thisEvent, commit: false) }
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
        return upcoming.count
    }

    /// Bring the events that are placed and have not begun in line with the rule
    /// as it reads now, for when the owner has edited it and says to. An event
    /// in the rule's calendar on one of its dates is rewritten where it is; any
    /// other is taken out, and the next pass places what is due.
    public func reapplyRule(_ rule: Rule, state: RuleState, now: Date = Date()) throws -> RuleState {
        if let problem = rule.problem { throw RuleFailure(problem) }
        guard let target = findCalendar(rule.target), target.allowsContentModifications else {
            throw RuleFailure("Calendar “\(rule.target.title)” not found, or read-only")
        }
        var next = state
        do {
            for (marker, ev) in ruleEvents(of: rule, state: state, now: now) where ev.startDate > now {
                let day = marker.day
                let span = rule.span(on: day, deviceZone: .current)
                // A new start that is already past would drop out of the plan.
                if ev.calendar.calendarIdentifier == target.calendarIdentifier,
                   rule.schedule.contains(day), span.start > now {
                    fill(ev, from: rule, day: day, span: span, in: target)
                    try store.save(ev, span: .thisEvent, commit: false)
                } else {
                    try store.remove(ev, span: .thisEvent, commit: false)
                    next.placed[day] = nil
                }
            }
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
        return next
    }

    /// Which of a rule's availabilities a calendar can hold. Empty for one that
    /// holds none, such as a calendar kept only on this Mac.
    public func availabilities(in ref: CalRef) -> [Rule.Availability] {
        guard let holds = findCalendar(ref)?.supportedEventAvailabilities else { return [] }
        return Rule.Availability.allCases.filter {
            switch $0 {
            case .busy: return holds.contains(.busy)
            case .free: return holds.contains(.free)
            case .tentative: return holds.contains(.tentative)
            case .outOfOffice: return holds.contains(.unavailable)
            }
        }
    }

    private struct RuleFailure: LocalizedError {
        let errorDescription: String?
        init(_ why: String) { errorDescription = why }
    }

    /// The calendars as one rule sees them at one moment.
    private struct RuleView {
        let target: EKCalendar
        let owned: [(marker: Markers.RuleMarker, event: EKEvent)]
        let plan: [RuleOccurrence]
        /// Every event the plan was made from, counted, to tell a settled view.
        let count: Int
    }

    /// This rule's events, by their markers, in every calendar it has placed
    /// into: the owner may have pointed the rule at another one since. Sorted
    /// by a durable id, so which twin survives does not change between runs.
    private func ruleEvents(of rule: Rule, state: RuleState, now: Date)
        -> [(marker: Markers.RuleMarker, event: EKEvent)] {
        var seen = Set<String>()
        let calendars = ([rule.target] + state.placed.values).compactMap(findCalendar)
            .filter { seen.insert($0.calendarIdentifier).inserted }
        // Wider than the plan, so an event the owner dragged to another date
        // is found and not taken for a deleted one.
        return calendars.flatMap { events(in: $0, from: now.addingTimeInterval(-30 * 86400), to: now.addingTimeInterval(430 * 86400)) }
            .compactMap { ev in
                guard let marker = Markers.rule(of: ev.url), marker.ruleId == rule.id else { return nil }
                return (marker, ev)
            }
            .sorted { $0.event.calendarItemIdentifier < $1.event.calendarItemIdentifier }
    }

    private func view(of rule: Rule, state: RuleState, now: Date) throws -> RuleView {
        if let problem = rule.problem { throw RuleFailure(problem) }
        guard let target = findCalendar(rule.target) else {
            throw RuleFailure("Calendar “\(rule.target.title)” not found")
        }
        guard target.allowsContentModifications else {
            throw RuleFailure("Calendar “\(target.title)” is read-only")
        }
        let owned = ruleEvents(of: rule, state: state, now: now)
        let ownKeys = Set(owned.map { keyFor($0.event, now: now) })

        let range = RulePlanner.range(of: rule, now: now)
        // A week for "the same week", and a day for the zones.
        let margin = max(8, (rule.unless.map(\.reach).max() ?? 0) + 1)
        let from = (range.lowerBound - margin).at(minute: 0, in: rule.zone)
        let to = (range.upperBound + margin).at(minute: 0, in: rule.zone)
        var fetched: [String: [RuleEvent]] = [:]
        func evidence(in refs: [CalRef]) throws -> [RuleEvent] {
            try refs.flatMap { ref -> [RuleEvent] in
                // Not being able to check is no reason to go ahead: a holiday
                // calendar that has gone missing would read as no holidays.
                guard let cal = findCalendar(ref) else { throw RuleFailure("Calendar “\(ref.title)” not found") }
                if let known = fetched[cal.calendarIdentifier] { return known }
                let found = events(in: cal, from: from, to: to).compactMap { ev -> RuleEvent? in
                    guard let start = ev.startDate, let end = ev.endDate else { return nil }
                    if ev.status == .canceled || filterable(ev).reply == .declined { return nil }
                    if ev.url?.scheme == Markers.heartbeatScheme { return nil }
                    // A rule must not trip over its own event, or over a
                    // mirror's copy of it: it would take the event back, the
                    // copy would go, and the next pass would place it again.
                    if Markers.rule(of: ev.url)?.ruleId == rule.id { return nil }
                    if let copied = Markers.owner(of: ev.url, mirrors: [])?.key,
                       ownKeys.contains(copied.replacingOccurrences(of: Markers.hiddenFromAskWhenSuffix, with: "")) { return nil }
                    return RuleEvent(title: ev.title ?? "", calendar: cal.title, start: start, end: end,
                                     isAllDay: ev.isAllDay, isBusy: ev.availability != .free, notes: ev.notes,
                                     ruleZone: rule.zone, deviceZone: .current)
                }
                fetched[cal.calendarIdentifier] = found
                return found
            }
        }
        let skipEvents = try rule.unless.map { try evidence(in: $0.calendars) }
        let conflictEvents = rule.conflict.policy == .skip ? try evidence(in: rule.conflict.calendars) : []

        let plan = RulePlanner.plan(rule, RulePlanner.Input(
            skipEvents: skipEvents, conflictEvents: conflictEvents,
            existing: Set(owned.map { $0.marker.day }), state: state,
            unreachable: Set(state.placed.filter { findCalendar($0.value) == nil }.keys), now: now))
        return RuleView(target: target, owned: owned, plan: plan,
                        count: owned.count + fetched.values.reduce(0) { $0 + $1.count })
    }

    private func syncRule(_ rule: Rule, state: inout RuleState, now: Date,
                          log: ((String) -> Void)?) -> RuleResult {
        var r = RuleResult(id: rule.id, name: rule.name)
        func fail(_ why: String) -> RuleResult {
            r.error = why; r.created = 0; r.removed = 0
            log?("[\(rule.id)] rule ERROR — \(why)")
            return r
        }
        store.refreshSourcesIfNecessary()

        var v: RuleView
        do {
            v = try view(of: rule, state: state, now: now)
            // Waiting for the store to settle takes seconds, and most passes
            // have nothing to do. Wait only before acting on what was read.
            let acts = v.plan.contains {
                $0.action != .none || ($0.status == .removedByYou && !state.removed.contains($0.day))
            }
            if acts {
                var latest: RuleView?
                let settled = settle {
                    latest = try? view(of: rule, state: state, now: now)
                    return latest?.count ?? -2
                }
                // No comparison with an earlier count, as the mirrors make:
                // deleting most of a rule's few events by hand is normal, and a
                // date wrongly taken for deleted is placed again below once its
                // event shows up.
                guard settled.stable else {
                    r.occurrences = v.plan
                    r.note = "deferred: calendars never settled"
                    log?("[\(rule.id)] rule DEFER — calendars never settled")
                    return r
                }
                guard let read = latest else { return fail("The calendars could not be read") }
                v = read
            }
        } catch {
            return fail(error.localizedDescription)
        }
        r.occurrences = v.plan
        let byDay = Dictionary(grouping: v.owned) { $0.marker.day }

        // What the calendar shows wins over what was remembered, so a lost
        // state file or a cold read repairs itself.
        var next = state
        for (day, found) in byDay {
            next.placed[day] = found[0].event.calendar.map { CalRef(Self.info($0)) } ?? rule.target
            next.removed.remove(day)
        }

        do {
            var staged = false
            for o in v.plan {
                switch o.action {
                case .place:
                    let ev = EKEvent(eventStore: store)
                    fill(ev, from: rule, day: o.day, span: (o.start, o.end), in: v.target)
                    try store.save(ev, span: .thisEvent, commit: false)
                    next.placed[o.day] = CalRef(Self.info(v.target))
                    staged = true; r.created += 1
                case .remove:
                    for (_, ev) in byDay[o.day] ?? [] {
                        try store.remove(ev, span: .thisEvent, commit: false)
                        staged = true; r.removed += 1
                    }
                    next.placed[o.day] = nil
                case .none:
                    if o.status == .removedByYou { next.placed[o.day] = nil; next.removed.insert(o.day) }
                    guard let found = byDay[o.day] else { continue }
                    // Twins from a cold read, exactly alike. One that differs is
                    // the owner's own copy of the event, and is left alone.
                    let first = fingerprint(found[0].event, now: now)
                    for (_, twin) in found.dropFirst() where fingerprint(twin, now: now) == first && twin.startDate > now {
                        try store.remove(twin, span: .thisEvent, commit: false)
                        staged = true; r.removed += 1
                    }
                    // Who may see the event follows the rule even after it is
                    // placed. The rest of a placed event is the owner's to edit.
                    let marker = Markers.RuleMarker(rule, on: o.day)
                    if found[0].marker != marker, found[0].event.startDate > now {
                        found[0].event.url = marker.url
                        try store.save(found[0].event, span: .thisEvent, commit: false)
                        staged = true
                    }
                }
            }
            if staged { try store.commit() }
        } catch {
            // Nothing landed: the reset drops what was staged, the state stays
            // as it was, and the next pass starts over from the calendar.
            store.reset()
            return fail("The calendar refused a change: \(error.localizedDescription)")
        }
        for i in r.occurrences.indices where r.occurrences[i].action == .place {
            r.occurrences[i].status = .placed
        }
        state = next.pruned(before: RulePlanner.range(of: rule, now: now).lowerBound - 7)
        if r.created + r.removed > 0 { log?("[\(rule.id)] rule +\(r.created) -\(r.removed)") }
        return r
    }

    private func fill(_ ev: EKEvent, from rule: Rule, day: CalendarDay, span: (start: Date, end: Date), in calendar: EKCalendar) {
        ev.calendar = calendar
        ev.title = rule.title.isEmpty ? rule.name : rule.title
        ev.notes = rule.notes.isEmpty ? nil : rule.notes
        ev.isAllDay = rule.allDay
        ev.startDate = span.start
        // An all-day event ends on its last day, as the banner's does.
        ev.endDate = rule.allDay ? span.start : span.end
        if !rule.allDay { ev.timeZone = rule.zone }
        // Asking for one the calendar cannot hold gets it changed to busy
        // without a word. The editor offers only what it can hold.
        let holds = calendar.supportedEventAvailabilities
        switch rule.availability {
        case .busy: if holds.contains(.busy) { ev.availability = .busy }
        case .free: if holds.contains(.free) { ev.availability = .free }
        case .tentative: if holds.contains(.tentative) { ev.availability = .tentative }
        case .outOfOffice: if holds.contains(.unavailable) { ev.availability = .unavailable }
        }
        ev.alarms?.forEach { ev.removeAlarm($0) }
        for minutes in rule.alarms { ev.addAlarm(EKAlarm(relativeOffset: TimeInterval(-minutes * 60))) }
        ev.url = Markers.RuleMarker(rule, on: day).url
    }
}
