// Self-check of CalMirrorKit's pure logic (no EventKit access needed).
// Run: swift run cmk-check   — exits non-zero on any failure.
import Foundation
import CalMirrorKit

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("  ✓ \(msg)") } else { print("  ✗ \(msg)"); failures += 1 }
}

print("Markers:")
let key = "MjV0ODdsOTYz-l4g_4766"   // base64url-style (contains - and _)
let url = Markers.copyURL(mirrorId: "jh", key: key)
check(url != nil, "copyURL builds a URL")
let owner = Markers.owner(of: url, mirrors: [])
check(owner?.id == "jh", "owner id parses")
check(owner?.key == key, "~ delimiter round-trips (key intact)")

let pipe = URL(string: "x-calmirror:jh|abc123")
check(Markers.owner(of: pipe, mirrors: [])?.key == "abc123", "legacy | delimiter still parses")

let m = Mirror(id: "jh", name: "JH", source: CalRef(title: "S"), dest: CalRef(title: "D"),
               legacyScheme: "x-jhmirror")
let legacy = URL(string: "x-jhmirror:deadbeef")
check(Markers.owner(of: legacy, mirrors: [m])?.id == "jh", "legacyScheme adoption")
check(Markers.owner(of: URL(string: "https://example.com"), mirrors: []) == nil, "untagged → nil")
check(Markers.owner(of: Markers.heartbeatURL(mirrorId: "jh"), mirrors: []) == nil, "heartbeat not a copy")
check(Markers.isMirrorTag(URL(string: "x-calmirror-status:jh")), "isMirrorTag heartbeat")
check(!Markers.isMirrorTag(URL(string: "https://example.com")), "isMirrorTag ignores http")

print("Config:")
let json = """
{ "mirrors": [ { "id": "work",
    "source": { "title": "Work" },
    "dest": { "title": "Work Copy", "account": "me@example.com" } } ] }
""".data(using: .utf8)!
do {
    let cfg = try JSONDecoder().decode(Config.self, from: json)
    check(cfg.intervalSeconds == 900, "intervalSeconds defaults to 900")
    check(cfg.paused == false, "paused defaults to false")
    check(cfg.mirrors.count == 1, "one mirror decoded")
    check(cfg.mirrors[0].name == "work", "name defaults to id")
    check(cfg.mirrors[0].enabled, "enabled defaults true")
    check(cfg.mirrors[0].windowFutureDays == 365, "windowFutureDays defaults 365")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "encode → decode is stable")
} catch {
    check(false, "config decode threw: \(error)")
}

print("Projection + tags:")
// Absent projection block → historical defaults, and round-trips.
do {
    let cfg = try JSONDecoder().decode(Config.self, from: json)
    let p = cfg.mirrors[0].projection
    check(p.title == .copy && p.location && p.notes == .none && !p.alarms && p.availability == .source,
          "absent projection → historical defaults")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "projection round-trips through encode/decode")
}
// A projection block decodes its fields; a bad value never nukes the config.
do {
    let j = """
    { "mirrors": [ { "id": "w", "source": {"title":"S"}, "dest": {"title":"D"},
      "projection": { "title": "redact", "titleText": "Out", "location": false,
        "notes": true, "availability": "busy", "custom": true, "alarms": "oops" } } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: j)
    let p = cfg.mirrors[0].projection
    check(p.title == .redact && p.titleText == "Out" && !p.location && p.notes == .full
          && p.availability == .busy && p.custom, "projection fields decode")
    check(p.alarms == false, "malformed field falls back to default (no throw)")
}
// NotesMode: the wire format is a string now, but pre-tags-only configs wrote a
// Bool — both must decode, or an upgrade would silently change what gets copied.
func notesConfig(_ literal: String) -> Data {
    """
    { "mirrors": [ { "id": "w", "source": {"title":"S"}, "dest": {"title":"D"},
      "projection": { "notes": \(literal) } } ] }
    """.data(using: .utf8)!
}
do {
    let d = JSONDecoder()
    check(try d.decode(Config.self, from: notesConfig("true")).mirrors[0].projection.notes == .full,
          "legacy notes:true → .full")
    check(try d.decode(Config.self, from: notesConfig("false")).mirrors[0].projection.notes == .none,
          "legacy notes:false → .none")
    check(try d.decode(Config.self, from: notesConfig("\"tags\"")).mirrors[0].projection.notes == .tags,
          "notes:\"tags\" decodes")
    check(try d.decode(Config.self, from: notesConfig("\"full\"")).mirrors[0].projection.notes == .full,
          "notes:\"full\" decodes")
    check(try d.decode(Config.self, from: notesConfig("\"nonsense\"")).mirrors[0].projection.notes == .none,
          "unknown notes mode → .none, no throw")
} catch {
    check(false, "notes mode decode threw: \(error)")
}
// renderTagsOnly: tags are the payload; prose and control tags never cross.
check(renderTagsOnly("dentist #ref-conflict 3pm") == "#ref-conflict", "prose dropped, tag kept")
check(renderTagsOnly("no tags here") == nil, "no tags → nil (copy gets no notes)")
check(renderTagsOnly("#a details #b") == "#a #b", "several tags joined in source order")
check(renderTagsOnly("x #nomirror #private #public #keep") == "#keep", "control tags never copied")
check(renderTagsOnly("#-secret #+shown") == "#+shown", "#- dropped, #+ kept verbatim")
check(renderTagsOnly(nil) == nil, "nil notes → nil")
// scanNoteTags: control tags now live in NOTES, parsed as whole tokens.
check(scanNoteTags(nil).tokens.isEmpty && !scanNoteTags(nil).skip, "nil notes → no tags")
check(!scanNoteTags("just a plain note").skip, "prose without # → no tags")
check(scanNoteTags("Lunch #private").forcePrivate, "#private detected in notes")
check(scanNoteTags("sync #PUBLIC").forcePublic, "notes tag is case-insensitive")
check(scanNoteTags("hush #nomirror please").skip, "#nomirror detected in notes")
check(scanNoteTags("a#b not-a-tag").tokens.isEmpty, "# mid-word (a#b) is not a tag")
check(scanNoteTags("line one\n#ref-cal").tokens == ["#ref-cal"], "tag after newline; ends at whitespace")
check(scanNoteTags("bare # then #ok").tokens == ["#ok"], "bare # ignored; real tag kept")
check(scanNoteTags("#a #b #a").tokens == ["#a", "#b", "#a"], "multiple tags captured in order")

// Whole-token matching: #ref and #ref-cal are DISTINCT; +/- are part of the token.
let nt = scanNoteTags("#ref-cal #+agenda #-internal")
check(nt.matchesAny(["#ref-cal"]) && !nt.matchesAny(["#ref"]), "#ref does not match #ref-cal (whole token)")
check(nt.matchesAny(["ref-cal"]), "config tag without leading # is normalized")
check(nt.matchesAny(["#+agenda"]) && !nt.matchesAny(["#agenda"]), "+/- is part of the tag identity")
check(!nt.matchesAny([]) && !nt.matchesAny(["#nope"]), "no match → false")

// TagFilter.admits: include copies only matches; reject skips matches; reject wins over include is n/a (one mode).
let inc = TagFilter(mode: .include, tags: ["#ref"])
check(inc.admits(scanNoteTags("x #ref")) && !inc.admits(scanNoteTags("x #other")), "include: only tagged events admitted")
let rej = TagFilter(mode: .reject, tags: ["#skip"])
check(!rej.admits(scanNoteTags("x #skip")) && rej.admits(scanNoteTags("x #keep")), "reject: tagged events skipped")
check(TagFilter(mode: .include, tags: []).admits(scanNoteTags("anything")), "empty tag list → filter inactive (copy all)")

// renderCopiedNotes: control tags always stripped; others obey copyNotesTags + #±.
check(renderCopiedNotes("plain note", copyNotesTags: false) == "plain note", "no tags → notes untouched")
check(renderCopiedNotes("meet #nomirror", copyNotesTags: true) == "meet", "control tag stripped even when copying tags")
check(renderCopiedNotes("bring #gear", copyNotesTags: false) == "bring", "plain tag stripped by default")
check(renderCopiedNotes("bring #gear", copyNotesTags: true) == "bring #gear", "plain tag kept when copyNotesTags on")
check(renderCopiedNotes("a #-hide b", copyNotesTags: true) == "a b", "#- always hidden")
check(renderCopiedNotes("a #+show b", copyNotesTags: false) == "a #+show b", "#+ always kept, verbatim")
check(renderCopiedNotes("keep this\n#-drop", copyNotesTags: true) == "keep this", "untouched line preserved; tag-only line trimmed")
check(renderCopiedNotes("#nomirror", copyNotesTags: false) == nil, "notes that are only a stripped tag → nil")

// Config: tagFilter + copyNotesTags decode and round-trip; bad mode → no filter.
do {
    let j = """
    { "mirrors": [ { "id": "r", "source": {"title":"S"}, "dest": {"title":"D"},
      "tagFilter": { "mode": "include", "tags": ["#ref"] }, "copyNotesTags": true } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: j)
    let m = cfg.mirrors[0]
    check(m.tagFilter?.mode == .include && m.tagFilter?.tags == ["#ref"], "tagFilter decodes")
    check(m.copyNotesTags, "copyNotesTags decodes")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "tagFilter + copyNotesTags round-trip")
}
do {
    let j = """
    { "mirrors": [ { "id": "r", "source": {"title":"S"}, "dest": {"title":"D"},
      "tagFilter": { "mode": "bogus", "tags": ["#ref"] } } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: j)
    check(cfg.mirrors[0].tagFilter == nil && !cfg.mirrors[0].copyNotesTags,
          "unknown mode → nil filter (copy all); copyNotesTags defaults false")
}

print("ReverseDetector:")
func P(_ id: String, _ s: String, _ d: String) -> ReverseDetector.Pair { .init(id: id, source: s, dest: d) }
// A->B and B->A: both flagged
do {
    let r = ReverseDetector.reversedIds([P("a", "A", "B"), P("b", "B", "A")])
    check(r == ["a", "b"], "A→B + B→A flags both")
}
// A->B and A->C: no reverse
check(ReverseDetector.reversedIds([P("a", "A", "B"), P("c", "A", "C")]).isEmpty, "same source, different dest → none")
// unrelated pair stays clear; only the reverse pair is flagged
do {
    let r = ReverseDetector.reversedIds([P("a", "A", "B"), P("b", "B", "A"), P("x", "C", "D")])
    check(r == ["a", "b"], "unrelated mirror not flagged")
}
check(ReverseDetector.reversedIds([P("a", "A", "B")]).isEmpty, "single mirror → none")
// 3-cycle (A→B→C→A) is NOT a direct reverse — documents the intentional limit
check(ReverseDetector.reversedIds([P("a", "A", "B"), P("b", "B", "C"), P("c", "C", "A")]).isEmpty,
      "3-way cycle not treated as a reverse pair (by design)")
// self-referential (source == dest) is not a reverse of itself
check(ReverseDetector.reversedIds([P("a", "A", "A")]).isEmpty, "source==dest is not a reverse")

print("Reconciler:")
func D(_ key: String, _ fp: String) -> Reconciler.Desired { .init(key: key, fingerprint: fp) }
func E(_ ref: Int, _ key: String, _ fp: String) -> Reconciler.Existing { .init(ref: ref, key: key, fingerprint: fp) }

// Steady state: one source event, one matching copy → match, no create/delete.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")], existing: [E(0, "k1", "fpA")])
    check(p.match == [0: 0] && p.create.isEmpty && p.delete.isEmpty, "steady state → match only")
}
// New source event, no copy yet → create.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")], existing: [])
    check(p.create == [0] && p.match.isEmpty && p.delete.isEmpty, "new event → create")
}
// Stale copy, source gone → delete.
do {
    let p = Reconciler.plan(desired: [], existing: [E(0, "k1", "fpA")])
    check(p.delete == [0] && p.match.isEmpty && p.create.isEmpty, "source gone → delete copy")
}
// THE ISSUE #2 BUG: identical-key duplicate twins collapse to one, extra deleted.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")], existing: [E(0, "k1", "fpA"), E(1, "k1", "fpA")])
    check(p.match == [0: 0] && p.delete == [1] && p.create.isEmpty,
          "identical-key twins → keep one, delete the twin")
}
// Three-way identical-key pileup → keep lowest ref, delete the other two.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")],
                            existing: [E(0, "k1", "fpA"), E(1, "k1", "fpA"), E(2, "k1", "fpA")])
    check(p.match == [0: 0] && p.delete == [1, 2], "3 identical-key copies → keep one")
}
// Divergent-key duplicate (same content, different keys) → fuzzy-match one, delete other.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")], existing: [E(0, "kX", "fpA"), E(1, "kY", "fpA")])
    check(p.match.count == 1 && p.delete.count == 1 && p.create.isEmpty,
          "divergent-key dupes → adopt one by fingerprint, delete the rest (no new copy)")
}
// Fuzzy adoption: copy exists with a stale key but same content → reuse, don't create.
do {
    let p = Reconciler.plan(desired: [D("newkey", "fpA")], existing: [E(0, "oldkey", "fpA")])
    check(p.match == [0: 0] && p.create.isEmpty && p.delete.isEmpty,
          "stale-key copy adopted by fingerprint (no duplicate created)")
}
// Exact key wins over fingerprint even when a same-fp decoy is present.
do {
    let p = Reconciler.plan(desired: [D("k1", "fpA")], existing: [E(0, "k1", "fpA"), E(1, "kZ", "fpA")])
    check(p.match == [0: 0] && p.delete == [1], "exact-key match preferred; same-fp extra deleted")
}
// Reschedule (key + fp both change): old copy deleted, new created — never duplicated.
do {
    let p = Reconciler.plan(desired: [D("k2", "fpB")], existing: [E(0, "k1", "fpA")])
    check(p.create == [0] && p.delete == [0] && p.match.isEmpty, "rescheduled event → replace, not duplicate")
}
// Determinism: same inputs → identical plan.
do {
    let a = Reconciler.plan(desired: [D("k1", "f"), D("k2", "f")],
                            existing: [E(0, "k1", "f"), E(1, "k2", "f"), E(2, "k1", "f")])
    let b = Reconciler.plan(desired: [D("k1", "f"), D("k2", "f")],
                            existing: [E(0, "k1", "f"), E(1, "k2", "f"), E(2, "k1", "f")])
    check(a == b, "planner is deterministic")
}

print("Title prefix:")
do {
    let plain = Projection()
    check(plain.prefixed("Standup") == "Standup", "no prefix leaves the title alone")
    let pre = Projection(titlePrefix: "[Work]")
    check(pre.prefixed("Standup") == "[Work] Standup", "prefix is prepended with one space")
    check(Projection(titlePrefix: "  [Work]  ").prefixed("Standup") == "[Work] Standup",
          "surrounding whitespace is trimmed, not doubled")
    check(Projection(titlePrefix: "   ").prefixed("Standup") == "Standup",
          "a whitespace-only prefix counts as none")
    // The prefix rides on the REDACTED title too, so a busy-only mirror can
    // still say which mirror a block came from.
    let busy = Projection(title: .redact, titleText: "Busy", titlePrefix: "[Work]")
    check(busy.prefixed(busy.titleText) == "[Work] Busy", "prefix applies to a redacted title")

    // A prefix is never part of a preset.
    check(MirrorSummary.preset(of: Projection()) == .details, "no prefix → still the details preset")
    check(MirrorSummary.preset(of: pre) == .custom, "a prefix forces Custom")
    check(MirrorSummary.projection(pre).contains("prefixed"), "the summary names the prefix")

    // Absent in JSON → empty, and it round-trips.
    let j = """
    { "mirrors": [ { "id": "w", "source": {"title":"S"}, "dest": {"title":"D"},
      "projection": { "titlePrefix": "[Work]" } } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: j)
    check(cfg.mirrors[0].projection.titlePrefix == "[Work]", "titlePrefix decodes")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "titlePrefix round-trips")
    let absent = try JSONDecoder().decode(Config.self, from: json)
    check(absent.mirrors[0].projection.titlePrefix == "", "absent titlePrefix → empty (no change)")
}

print("SourceDigest:")
do {
    func d(_ k: String, _ f: String) -> Reconciler.Desired { .init(key: k, fingerprint: f) }
    let a = [d("k1", "fpA"), d("k2", "fpB")]
    check(SourceDigest.of(a) == SourceDigest.of(a), "same input → same digest")
    check(SourceDigest.of(a) == SourceDigest.of(a.reversed()),
          "order-independent — EventKit's ordering must not look like a change")
    check(SourceDigest.of(a) != SourceDigest.of([d("k1", "fpA")]),
          "a removed event changes the digest")
    check(SourceDigest.of(a) != SourceDigest.of([d("k1", "fpA"), d("k2", "fpC")]),
          "a moved event changes the digest (fingerprint carries time)")
    check(SourceDigest.of(a) != SourceDigest.of([d("k1", "fpA"), d("k3", "fpB")]),
          "a re-keyed event changes the digest")
    check(SourceDigest.of([]) == SourceDigest.of([]), "empty is stable")
    check(SourceDigest.of([]) != SourceDigest.of(a), "empty differs from non-empty")
    // The separator matters: without it, ("ab","c") and ("a","bc") would collide.
    check(SourceDigest.of([d("ab", "c")]) != SourceDigest.of([d("a", "bc")]),
          "field boundaries are respected")
}

print("Config.realtime:")
do {
    // A fresh config gets realtime; a decoded one that predates the key does not.
    // Upgrading must never silently change how an existing setup syncs.
    check(Config().realtime, "a newly constructed config has realtime on")
    let old = try JSONDecoder().decode(Config.self, from: json)
    check(!old.realtime, "a config without the key decodes to realtime OFF")
    check(old.effectiveIntervalSeconds == old.intervalSeconds,
          "scheduled mode uses the configured interval")
    var rt = old; rt.realtime = true
    check(rt.effectiveIntervalSeconds == Config.realtimeFloorSeconds,
          "realtime pins the floor, whatever the configured interval says")
    let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(rt))
    check(back.realtime, "realtime round-trips")
}

print("SyncScheduler:")
do {
    let t0 = Date(timeIntervalSince1970: 1_756_000_000)
    func at(_ secs: TimeInterval) -> Date { t0.addingTimeInterval(secs) }
    let FLOOR = 300     // the 5-minute backstop realtime pins

    // Cold start.
    do {
        let s = SyncScheduler()
        check(s.decide(now: t0, intervalSeconds: FLOOR) == .sync(.first), "nothing has run yet → sync")
    }

    // The floor fires on its own, with no changes at all.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        check(s.decide(now: at(120), intervalSeconds: FLOOR) == .wait(180), "idle → wait out the floor")
        check(s.decide(now: at(300), intervalSeconds: FLOOR) == .sync(.floor), "floor reached → sync")
        check(s.decide(now: at(900), intervalSeconds: FLOOR) == .sync(.floor), "long past the floor → sync")
    }

    // A change syncs once quiet, not immediately.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        s.noteChange(at: at(100))
        check(s.decide(now: at(101), intervalSeconds: FLOOR) == .wait(9), "one change → wait out the debounce")
        check(s.decide(now: at(110), intervalSeconds: FLOOR) == .sync(.change), "debounce elapsed → sync")
    }

    // A burst collapses into ONE sync: each change restarts the quiet period.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        for i in 0..<20 { s.noteChange(at: at(100 + Double(i))) }   // one a second for 20s
        check(s.decide(now: at(120), intervalSeconds: FLOOR) != .sync(.change),
              "still arriving → not yet")
        check(s.decide(now: at(129), intervalSeconds: FLOOR) == .sync(.change),
              "quiet for the debounce after the last one → one sync for the whole burst")
    }

    // ...but a slow drip can't defer forever: the cap wins.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        var when = 100.0
        while when < 200 { s.noteChange(at: at(when)); when += 5 }   // never quiet for 10s
        check(s.decide(now: at(160), intervalSeconds: FLOOR) == .sync(.change),
              "maxDebounce reached → sync even though changes keep coming")
    }

    // Our own writes are ignored — this is what stops a sync triggering itself.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        s.noteWrite(at: at(100))
        check(s.noteChange(at: at(101)) == false, "a change right after our write is our echo")
        check(s.decide(now: at(200), intervalSeconds: FLOOR) == .wait(100),
              "the echo did not schedule anything")
        check(s.noteChange(at: at(110)) == true, "past the window, changes count again")
    }

    // Change-driven syncs respect the minimum gap; the floor does not.
    do {
        var s = SyncScheduler(tuning: .init(debounce: 10, maxDebounce: 60, minGap: 60, selfWriteWindow: 5))
        s.noteSyncFinished(at: t0)
        s.noteChange(at: at(5))
        check(s.decide(now: at(20), intervalSeconds: FLOOR) == .wait(40),
              "debounced but inside minGap → wait out the gap")
        check(s.decide(now: at(60), intervalSeconds: FLOOR) == .sync(.change), "gap elapsed → sync")
    }
    do {
        // minGap must never suppress the backstop — it protects against exactly
        // the notification stream that would be suppressing it.
        var s = SyncScheduler(tuning: .init(debounce: 10, maxDebounce: 60, minGap: 600, selfWriteWindow: 5))
        s.noteSyncFinished(at: t0)
        check(s.decide(now: at(300), intervalSeconds: FLOOR) == .sync(.floor),
              "the floor outranks minGap")
    }

    // Finishing a cycle clears the burst — it has already seen those changes.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        s.noteChange(at: at(100))
        s.noteSyncFinished(at: at(115))
        check(s.decide(now: at(130), intervalSeconds: FLOOR) == .wait(285),
              "after a cycle, only the floor is pending")
    }

    // A nonsense interval can't produce a hot loop.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        check(s.decide(now: at(1), intervalSeconds: 0) == .wait(59), "interval is clamped to 60s")
        check(s.decide(now: at(60), intervalSeconds: -5) == .sync(.floor), "negative interval clamps too")
    }

    // Never a zero or negative wait, whatever the arithmetic.
    do {
        var s = SyncScheduler()
        s.noteSyncFinished(at: t0)
        s.noteChange(at: at(299.9))
        if case let .wait(w) = s.decide(now: at(299.95), intervalSeconds: FLOOR) {
            check(w >= 0.5, "waits are always positive")
        } else { check(true, "syncing instead of waiting is fine here") }
    }
}

print("HeartbeatPolicy:")
do {
    typealias HP = HeartbeatPolicy
    let now = Date(timeIntervalSince1970: 1_756_000_000)
    let yesterday = now.addingTimeInterval(-86400)

    // Healthy is silent: nothing written, and any earlier warning is cleared.
    check(HP.decide(enabled: true, health: .ok, existingTitle: nil,
                    mirrorName: "M", lastSuccess: nil, now: now) == .none,
          "healthy with no banner → write nothing")
    check(HP.decide(enabled: true, health: .ok, existingTitle: "⚠︎ old",
                    mirrorName: "M", lastSuccess: nil, now: now) == .remove,
          "recovering clears the standing warning")

    // A failure raises one.
    if case let .write(t) = HP.decide(enabled: true, health: .failing("Source not found"),
                                      existingTitle: nil, mirrorName: "Work Mirror",
                                      lastSuccess: nil, now: now) {
        check(t.contains("Work Mirror") && t.contains("Source not found"),
              "the warning names the mirror and the reason")
    } else { check(false, "a failure should write a banner") }

    // THE loop-safety rule: an unchanged warning must not be re-saved. Every
    // write posts an EventKit change notification, which is what event-driven
    // sync will key off.
    let standing = HP.title(mirrorName: "M", reason: "Source not found",
                            lastSuccess: nil, now: now)
    check(HP.decide(enabled: true, health: .failing("Source not found"),
                    existingTitle: standing, mirrorName: "M",
                    lastSuccess: nil, now: now) == .none,
          "an unchanged warning is NOT rewritten (no self-triggering write)")
    check(HP.decide(enabled: true, health: .failing("Destination is read-only"),
                    existingTitle: standing, mirrorName: "M",
                    lastSuccess: nil, now: now) != .none,
          "a changed reason does rewrite")

    // A deferral is not evidence of health either way.
    check(HP.decide(enabled: true, health: .unknown, existingTitle: nil,
                    mirrorName: "M", lastSuccess: nil, now: now) == .none,
          "deferred raises nothing")
    check(HP.decide(enabled: true, health: .unknown, existingTitle: "⚠︎ old",
                    mirrorName: "M", lastSuccess: nil, now: now) == .none,
          "deferred does NOT clear a standing warning")

    // Turning it off clears up — this is also what retires the old always-on
    // banners on the first upgrade cycle.
    check(HP.decide(enabled: false, health: .failing("x"), existingTitle: "⚠︎ old",
                    mirrorName: "M", lastSuccess: nil, now: now) == .remove,
          "disabled clears any banner (and migrates the old ones away)")
    check(HP.decide(enabled: false, health: .ok, existingTitle: nil,
                    mirrorName: "M", lastSuccess: nil, now: now) == .none,
          "disabled with nothing there does nothing")

    // The last-clean-sync date is what tells you how alarmed to be — but only
    // once it is old news.
    let dated = HP.title(mirrorName: "M", reason: "Source not found",
                         lastSuccess: yesterday, now: now)
    check(dated.contains("last synced"), "an older success is dated in the warning")
    let sameDay = HP.title(mirrorName: "M", reason: "Source not found",
                           lastSuccess: now, now: now)
    check(!sameDay.contains("last synced"), "a success earlier today adds no date")
    check(HP.dayLabel(now) == HP.dayLabel(now), "dayLabel is stable")
}

print("Destination dedupe:")
do {
    var c = DestinationClaims()
    // First mirror to ask for a block gets it; a second asking for the same
    // block in the same destination is told no.
    check(c.claim(dest: "DEST", fingerprint: "Busy|9|10|0"), "first claim wins")
    check(!c.claim(dest: "DEST", fingerprint: "Busy|9|10|0"), "an identical block is refused")

    // THE safety property: mirrors that redact differently fingerprint
    // differently, so a busy-only mirror can never suppress a full-detail copy.
    check(c.claim(dest: "DEST", fingerprint: "Standup|9|10|0"),
          "a differently projected copy of the same slot still gets written")

    // Same block, different destination, is a different question entirely.
    check(c.claim(dest: "OTHER", fingerprint: "Busy|9|10|0"),
          "the same block in another destination is unaffected")

    // Two blocks that only differ by time do not collide.
    check(c.claim(dest: "DEST", fingerprint: "Busy|11|12|0"), "a different slot is its own claim")

    // Reading must not take.
    var d = DestinationClaims()
    check(!d.isClaimed(dest: "D", fingerprint: "F"), "nothing is claimed to begin with")
    check(d.claim(dest: "D", fingerprint: "F"), "claiming works after a peek")
    check(d.isClaimed(dest: "D", fingerprint: "F"), "and the peek then sees it")

    // The switch has to survive a save/load round trip, and must default off so
    // an existing setup never changes what it writes on upgrade.
    let enc = JSONEncoder(), dec = JSONDecoder()
    let on = Config(dedupeDestinations: true, mirrors: [])
    if let d = try? enc.encode(on), let back = try? dec.decode(Config.self, from: d) {
        check(back.dedupeDestinations, "dedupeDestinations round-trips")
    } else { check(false, "dedupeDestinations round-trips") }
    if let d = "{\"mirrors\":[]}".data(using: .utf8),
       let old = try? dec.decode(Config.self, from: d) {
        check(!old.dedupeDestinations, "absent → off (an upgrade changes nothing)")
    } else { check(false, "absent → off (an upgrade changes nothing)") }

    // The separator must not let two halves run together into a false match.
    var e = DestinationClaims()
    _ = e.claim(dest: "a", fingerprint: "bc")
    check(e.claim(dest: "ab", fingerprint: "c"),
          "dest and fingerprint cannot be confused for one another")
}

print("Source link:")
do {
    let https = URL(string: "https://zoom.us/j/12345")!
    check(withSourceLink(nil, https) == "https://zoom.us/j/12345",
          "no notes → the link becomes the notes")
    check(withSourceLink("Agenda attached", https) == "Agenda attached\n\nhttps://zoom.us/j/12345",
          "appended as its own trailing line")
    check(withSourceLink("Notes", nil) == "Notes", "no link → notes untouched")
    check(withSourceLink(nil, nil) == nil, "no notes and no link → nil")

    // Only followable links. An event's url can hold a message: reference to the
    // invitation mail or a local file, and neither resolves for anyone the
    // destination is shared with — an unfollowable link is just a leak.
    check(withSourceLink("Notes", URL(string: "message://%3c123@mail%3e")!) == "Notes",
          "message: links are not carried")
    check(withSourceLink("Notes", URL(string: "file:///Users/me/x.txt")!) == "Notes",
          "file: links are not carried")
    check(withSourceLink(nil, URL(string: "http://example.com/e")!) == "http://example.com/e",
          "plain http is carried")

    // Invitations routinely put the meeting URL in the body AND the url field;
    // printing it twice makes the copy look broken.
    let already = "Join here: https://zoom.us/j/12345 — see you then"
    check(withSourceLink(already, https) == already, "a link already in the notes is not repeated")

    // Idempotent: rendering the same source twice gives the same notes, which is
    // what keeps differ() from rewriting the copy every cycle.
    let once = withSourceLink("Agenda", https)
    check(withSourceLink(once, https) == once, "applying twice changes nothing")

    // Not part of any preset, and named in the summaries.
    let p = Projection(sourceLink: true)
    check(MirrorSummary.preset(of: p) == .custom, "a source link forces Custom")
    check(MirrorSummary.projection(p).contains("source link"), "the summary names it")
    check(MirrorSummary.preset(of: Projection()) == .details, "absent → still the details preset")

    // Absent in JSON → off, and it round-trips.
    let j = """
    { "mirrors": [ { "id": "w", "source": {"title":"S"}, "dest": {"title":"D"},
      "projection": { "sourceLink": true } } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: j)
    check(cfg.mirrors[0].projection.sourceLink, "sourceLink decodes")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "sourceLink round-trips")
    let absent = try JSONDecoder().decode(Config.self, from: json)
    check(!absent.mirrors[0].projection.sourceLink, "absent sourceLink → off (no change)")
}

print("EventFilters:")
// Absent block → copies everything (the historical contract).
do {
    let cfg = try JSONDecoder().decode(Config.self, from: json)
    let f = cfg.mirrors[0].filters
    check(!f.isActive && f.activeRuleCount == 0, "absent filters block → no rules, copies everything")
    let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(cfg == again, "filters round-trip through encode/decode")
}

let t0 = Date(timeIntervalSince1970: 1_756_000_000)
func ev(_ title: String = "Standup", startHour: Int = 10, minutes: Int = 60,
        allDay: Bool = false, free: Bool = false, canceled: Bool = false,
        reply: FilterableEvent.Reply = .none, dayOffset: Int = 0) -> FilterableEvent {
    let day = Calendar.current.startOfDay(for: t0.addingTimeInterval(Double(dayOffset) * 86400))
    let s = day.addingTimeInterval(Double(startHour) * 3600)
    return FilterableEvent(title: title, start: s, end: s.addingTimeInterval(Double(minutes) * 60),
                           isAllDay: allDay, isFree: free, isCanceled: canceled, reply: reply)
}

// Invitation state.
check(EventFilters(declined: true).admits(ev(reply: .declined)) == false, "declined → skipped")
check(EventFilters(declined: true).admits(ev(reply: .accepted)), "accepted survives the declined rule")
check(EventFilters(unanswered: true).admits(ev(reply: .pending)) == false, "pending invite → skipped")
check(EventFilters(unanswered: true).admits(ev(reply: .none)),
      "self-made event (no attendees) survives the unanswered rule")
check(EventFilters(canceled: true).admits(ev(canceled: true)) == false, "canceled → skipped")
check(EventFilters().admits(ev(canceled: true, reply: .declined)),
      "all-default filters admit even a declined, canceled event")

// Shape.
check(EventFilters(allDay: true).admits(ev(allDay: true)) == false, "all-day → skipped")
check(EventFilters(free: true).admits(ev(free: true)) == false, "free event → skipped")
check(EventFilters(shorterThanMinutes: 15).admits(ev(minutes: 10)) == false, "shorter-than → skipped")
check(EventFilters(shorterThanMinutes: 15).admits(ev(minutes: 30)), "long enough survives")
check(EventFilters(longerThanMinutes: 240).admits(ev(minutes: 600)) == false, "longer-than → skipped")

// Title substring, case-insensitive.
let reject = EventFilters(title: .init(mode: .reject, patterns: ["lunch", "Focus time"]))
check(reject.admits(ev("Team Lunch")) == false, "reject matches case-insensitively")
check(reject.admits(ev("Standup")), "reject leaves non-matching titles alone")
let only = EventFilters(title: .init(mode: .include, patterns: ["game"]))
check(only.admits(ev("Varsity Game")), "include keeps a match")
check(only.admits(ev("Standup")) == false, "include drops a non-match")
check(EventFilters(title: .init(mode: .reject, patterns: [])).admits(ev("anything")),
      "empty pattern list constrains nothing")

// Time of day — overlap, not containment.
let work = EventFilters(hours: .init(mode: .keep, startMinute: 8 * 60, endMinute: 18 * 60))
check(work.admits(ev(startHour: 10)), "10am event inside an 8-6 keep-window")
check(work.admits(ev(startHour: 7, minutes: 120)), "7-9am event kept — it OVERLAPS the window")
check(work.admits(ev(startHour: 20)) == false, "8pm event outside the window → skipped")
check(work.admits(ev(startHour: 3, allDay: true)),
      "all-day events are exempt from an hours rule (use the all-day switch)")
let evenings = EventFilters(hours: .init(mode: .drop, startMinute: 8 * 60, endMinute: 18 * 60))
check(evenings.admits(ev(startHour: 20)), "drop-mode keeps what falls outside the window")
check(evenings.admits(ev(startHour: 10)) == false, "drop-mode skips what falls inside")
// A window that wraps midnight (overnight on-call).
let overnight = EventFilters(hours: .init(mode: .keep, startMinute: 22 * 60, endMinute: 6 * 60))
check(overnight.admits(ev(startHour: 23)), "wrapped window keeps 11pm")
check(overnight.admits(ev(startHour: 2)), "wrapped window keeps 2am")
check(overnight.admits(ev(startHour: 12)) == false, "wrapped window skips midday")

// Day-of-week restriction.
do {
    let sunday = Calendar.current.component(.weekday, from: Calendar.current.startOfDay(for: t0))
    let onlyThatDay = EventFilters(hours: .init(mode: .keep, startMinute: 0, endMinute: 24 * 60,
                                                days: [sunday]))
    check(onlyThatDay.admits(ev(startHour: 10)), "event on an allowed weekday is kept")
    check(onlyThatDay.admits(ev(startHour: 10, dayOffset: 1)) == false,
          "event on a disallowed weekday is skipped")
}

// Rule counting drives the UI summary.
check(EventFilters(declined: true, canceled: true, allDay: true).activeRuleCount == 3,
      "activeRuleCount counts each enabled rule")
check(EventFilters(hours: .init(mode: .keep, startMinute: 0, endMinute: 24 * 60)).activeRuleCount == 0,
      "an all-day every-day window counts as no rule")

// Lenient decoding: a malformed rule degrades to no rule, never a half-set one.
do {
    let bad = """
    { "mirrors": [ { "id": "x", "source": { "title": "S" }, "dest": { "title": "D" },
      "filters": { "declined": true, "title": { "mode": "nonsense", "patterns": ["a"] },
                   "shorterThanMinutes": -5 } } ] }
    """.data(using: .utf8)!
    let cfg = try JSONDecoder().decode(Config.self, from: bad)
    let f = cfg.mirrors[0].filters
    check(f.declined, "good keys survive alongside a malformed one")
    check(f.title == nil, "unknown title mode → no title rule (not a half-set one)")
    check(f.shorterThanMinutes == 0, "negative duration clamps to off")
}

print("Summaries:")
check(MirrorSummary.clock(480) == "8am", "480 → 8am")
check(MirrorSummary.clock(1050) == "5:30pm", "1050 → 5:30pm")
check(MirrorSummary.clock(0) == "12am", "midnight → 12am")
check(MirrorSummary.clock(12 * 60) == "12pm", "noon → 12pm")
check(MirrorSummary.dayList([2, 3, 4, 5, 6]) == "Mon–Fri", "contiguous weekdays collapse to a range")
check(MirrorSummary.dayList([1, 7]) == "Sun, Sat", "non-contiguous days are listed")
check(MirrorSummary.dayList([1, 2, 3, 4, 5, 6, 7]) == "every day", "all seven → every day")

check(MirrorSummary.projection(Projection()) == "Title and location", "default projection summary")
check(MirrorSummary.projection(Projection(title: .redact, location: false, availability: .busy)) == "Busy only",
      "busy preset summary")
check(MirrorSummary.projection(Projection(notes: .tags, custom: true)).contains("tags only"),
      "custom projection lists its parts")

check(MirrorSummary.selection(EventFilters(), tagFilter: nil) == "Every event",
      "no rules → Every event")
check(MirrorSummary.selection(EventFilters(declined: true, allDay: true), tagFilter: nil)
        == "Skips declined, all-day", "skip list reads as prose")
do {
    let f = EventFilters(declined: true, allDay: true,
                         hours: .init(mode: .keep, startMinute: 8 * 60, endMinute: 18 * 60))
    check(MirrorSummary.selection(f, tagFilter: TagFilter(mode: .include, tags: ["#ref"]))
            == "Skips declined, all-day · 8am–6pm · only #ref", "full selection summary")
}

// The list row's second line: silent for an ordinary mirror, loud for an odd one.
do {
    let plain = Mirror(id: "a", name: "A", source: CalRef(title: "S"), dest: CalRef(title: "D"))
    check(MirrorSummary.delta(plain) == nil, "a plain copy-everything mirror has no delta line")
    var odd = plain
    odd.projection = Projection(notes: .tags, custom: true)
    odd.filters = EventFilters(declined: true)
    check(MirrorSummary.delta(odd) == "tags only · 1 filter",
          "delta is terse: diverging projection bits, then a filter count")
    var busy = plain
    busy.projection = Projection(title: .redact, location: false, availability: .busy)
    check(MirrorSummary.delta(busy) == "Busy only", "a preset mirror names its preset")
}

print("Config write-back:")
// config.json is hand-editable, so an inactive block must not be spelled out as
// defaults — and absent must decode identically to all-default.
do {
    var m = Mirror(id: "x", name: "X", source: CalRef(title: "S"), dest: CalRef(title: "D"))
    let enc = JSONEncoder()
    let bare = String(data: try enc.encode(m), encoding: .utf8)!
    check(!bare.contains("filters"), "an inactive filters block is not written")
    check(!bare.contains("tagFilter"), "an absent tagFilter is not written")
    check(!bare.contains("copyNotesTags"), "a false copyNotesTags is not written")

    m.filters = EventFilters(declined: true)
    m.tagFilter = TagFilter(mode: .include, tags: ["#ref"])
    m.copyNotesTags = true
    let full = String(data: try enc.encode(m), encoding: .utf8)!
    check(full.contains("filters") && full.contains("tagFilter") && full.contains("copyNotesTags"),
          "active blocks ARE written")
    let back = try JSONDecoder().decode(Mirror.self, from: try enc.encode(m))
    check(back == m, "an active mirror round-trips unchanged")

    // An empty tag list means the filter constrains nothing, so it's dropped —
    // and comes back as nil, which decodes to the same behavior.
    var empty = m
    empty.tagFilter = TagFilter(mode: .include, tags: [])
    let e2 = try JSONDecoder().decode(Mirror.self, from: try enc.encode(empty))
    check(e2.tagFilter == nil, "an empty tagFilter drops to nil (same behavior, less noise)")
}

print("SnapshotGuard:")
func isSkip(_ d: SnapshotGuard.Decision) -> Bool { if case .skip = d { return true }; return false }
check(SnapshotGuard.decide(stabilized: true,  count: 441, lastKnown: 441) == .proceed, "stable, matching count → proceed")
check(SnapshotGuard.decide(stabilized: true,  count: 441, lastKnown: nil) == .proceed, "stable, first run → proceed")
check(SnapshotGuard.decide(stabilized: true,  count: 0,   lastKnown: nil) == .proceed, "stable, first run, empty dest → proceed (initial populate)")
check(isSkip(SnapshotGuard.decide(stabilized: false, count: 441, lastKnown: 441)), "unsettled view → skip")
check(isSkip(SnapshotGuard.decide(stabilized: true,  count: 0,   lastKnown: 441)), "collapsed to 0 vs known 441 → skip (stale)")
check(isSkip(SnapshotGuard.decide(stabilized: true,  count: 50,  lastKnown: 441)), "collapsed to <25% → skip (stale)")
check(SnapshotGuard.decide(stabilized: true, count: 430, lastKnown: 441) == .proceed, "minor drop (deletions) → proceed")
check(SnapshotGuard.decide(stabilized: true, count: 1, lastKnown: 3) == .proceed, "tiny baseline not treated as collapse")

print("RequestPolicy:")
// The horizon bounds are product decisions, not preferences, so nothing may get
// past them — not the initializer, not a later assignment, not a hand-edited file.
check(RequestPolicy().horizonDays == 14, "the default horizon is two weeks")
check(RequestPolicy(horizonDays: 0).horizonDays == 2, "a horizon below two days clamps up")
check(RequestPolicy(horizonDays: 400).horizonDays == 45, "a horizon beyond 45 days clamps down")
do {
    var stretched = RequestPolicy()
    stretched.horizonDays = 90
    check(stretched.horizonDays == 45, "assigning past the ceiling clamps too")
}
do {
    let junk = """
    { "horizonDays": 90, "weekdays": ["mon", "funday"], "minNoticeHours": -4,
      "align": 900, "slotMinutes": 0 }
    """.data(using: .utf8)!
    let p = try JSONDecoder().decode(RequestPolicy.self, from: junk)
    check(p.horizonDays == 45, "an out-of-range horizon in JSON clamps on decode")
    check(p.weekdays == [.mon], "an unknown weekday name is dropped, the rest survive")
    check(p.minNoticeHours == 0, "negative notice clamps to none")
    check(p.align == 60, "an absurd alignment clamps to the hour")
    check(p.slotMinutes == 1, "a zero-length slot clamps to something offerable")
    check(p.maxPerDay == 4, "an absent field takes its default rather than throwing")
}
do {
    let p = RequestPolicy(lunch: .init(), blackout: ["2026-09-10"], timeZone: "America/Denver")
    let data = try JSONEncoder().encode(p)
    check(try JSONDecoder().decode(RequestPolicy.self, from: data) == p, "a policy round-trips through encode/decode")
    check(String(data: data, encoding: .utf8)!.contains("\"mon\""), "weekdays are written as names, not Calendar numbers")
    check(RequestPolicy.Weekday.mon.calendarWeekday == 2, "mon is Calendar's 2 (Sunday is 1)")

    // The settings UI binds a time picker to these strings, so this parse is
    // now a shared contract rather than a private helper. Both sides have to
    // agree about the edges or the UI accepts what the deriver then refuses.
    check(RequestPolicy.minutesPastMidnight("09:30") == 570, "09:30 is 570 minutes past midnight")
    check(RequestPolicy.minutesPastMidnight("00:00") == 0, "midnight is zero, not nil")
    check(RequestPolicy.minutesPastMidnight("24:00") == 1440, "24:00 is a usable end — 'my day ends at midnight'")
    check(RequestPolicy.minutesPastMidnight("24:01") == nil, "but nothing past it is")
    check(RequestPolicy.minutesPastMidnight("07:60") == nil, "a 60th minute is refused, not carried into the next hour")
    check(RequestPolicy.minutesPastMidnight("9:30") == 570, "a single-digit hour parses")
    check(RequestPolicy.minutesPastMidnight("0930") == nil, "a missing separator is refused rather than guessed at")
    check(RequestPolicy.minutesPastMidnight("") == nil, "and so is an empty string")
    check(RequestPolicy(timeZone: "Mars/Olympus").resolvedTimeZone == nil, "an unknown zone resolves to nil, not to the device's own")
}

print("SlotDeriver:")
// Everything below is America/Denver, because the DST checks further down need a
// real zone with a real transition and mixing zones would only hide mistakes.
let denver = TimeZone(identifier: "America/Denver")!
var mtnCal = Calendar(identifier: .gregorian)
mtnCal.timeZone = denver
func mtn(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
    mtnCal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}
let utcISO: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    f.timeZone = TimeZone(identifier: "UTC")
    return f
}()
func iso(_ d: Date) -> String { utcISO.string(from: d) }
func localHours(_ slots: [Slot]) -> [Int] { slots.map { mtnCal.component(.hour, from: $0.start) } }
func onDay(_ slots: [Slot], _ mo: Int, _ d: Int) -> [Slot] {
    slots.filter { mtnCal.component(.month, from: $0.start) == mo && mtnCal.component(.day, from: $0.start) == d }
}
// Hourly 9–5, every rule switched off, so each check below turns exactly one on.
// `weekdays` narrows to a single day where a test only cares about one; the
// horizon floor is two days and clamping is not negotiable.
func reqPolicy(horizonDays: Int = 2, minNoticeHours: Int = 0, slotMinutes: Int = 60,
               align: Int = 60, bufferMinutes: Int = 0, maxPerDay: Int = 24,
               starts: String = "09:00", ends: String = "17:00",
               lunch: RequestPolicy.Lunch? = nil,
               weekdays: [RequestPolicy.Weekday] = RequestPolicy.Weekday.allCases,
               blackout: [String] = []) -> RequestPolicy {
    RequestPolicy(horizonDays: horizonDays, minNoticeHours: minNoticeHours,
                  slotMinutes: slotMinutes, align: align, bufferMinutes: bufferMinutes,
                  maxPerDay: maxPerDay, day: .init(starts: starts, ends: ends),
                  lunch: lunch, weekdays: weekdays, blackout: blackout,
                  timeZone: "America/Denver")
}
let wed = mtn(2026, 9, 2)   // Wednesday, local midnight

do {
    let plain = SlotDeriver.derive(policy: reqPolicy(weekdays: [.wed]), busy: [], now: wed)
    check(localHours(plain) == [9, 10, 11, 12, 13, 14, 15, 16], "a 9–5 day at hourly slots runs 9am to 4pm local")
    check(plain.last?.end == mtn(2026, 9, 2, 17), "the last slot ends exactly when the day does")
    check(SlotDeriver.derive(policy: reqPolicy(slotMinutes: 45, align: 30, starts: "09:15",
                                               ends: "11:00", weekdays: [.wed]),
                             busy: [], now: wed).first?.start == mtn(2026, 9, 2, 9, 30),
          "a 9:15 start still lands on the :00/:30 grid, never on :15")
    var badZone = reqPolicy(weekdays: [.wed]); badZone.timeZone = "Mars/Olympus"
    check(SlotDeriver.derive(policy: badZone, busy: [], now: wed).isEmpty,
          "an unknown zone offers nothing rather than guessing at the device's own")
}

// Buffers. A 10–11 meeting with 15 minutes either side eats the half-hours that
// butt up against it, and leaves the ones clear of it alone.
do {
    let p = reqPolicy(slotMinutes: 30, align: 30, bufferMinutes: 15, ends: "12:00", weekdays: [.wed])
    let meeting = [BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))]
    let got = Set(SlotDeriver.derive(policy: p, busy: meeting, now: wed).map(\.start))
    check(!got.contains(mtn(2026, 9, 2, 9, 30)), "buffer excludes the slot butting up against a meeting")
    check(!got.contains(mtn(2026, 9, 2, 11)), "buffer excludes the slot right after it too")
    check(got.contains(mtn(2026, 9, 2, 9)), "a slot clear of the buffer survives")
    check(got.contains(mtn(2026, 9, 2, 11, 30)), "and so does the one on the far side")
}
// With no buffer, a gap exactly one slot wide is offered — the boundary is
// half-open, so touching a busy interval is not overlapping it.
do {
    let p = reqPolicy(slotMinutes: 30, align: 30, ends: "12:00", weekdays: [.wed])
    let busy = [BusyInterval(start: mtn(2026, 9, 2, 9), end: mtn(2026, 9, 2, 9, 30)),
                BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 12))]
    check(SlotDeriver.derive(policy: p, busy: busy, now: wed).map(\.start) == [mtn(2026, 9, 2, 9, 30)],
          "a gap exactly one slot wide is offered, and nothing else is")
}

// Minimum notice.
do {
    let p = reqPolicy(minNoticeHours: 12, weekdays: [.wed])
    check(localHours(SlotDeriver.derive(policy: p, busy: [], now: mtn(2026, 9, 2))) == [12, 13, 14, 15, 16],
          "notice drops the imminent slots and keeps the rest")
    check(SlotDeriver.derive(policy: p, busy: [], now: mtn(2026, 9, 2, 8)).isEmpty,
          "twelve hours' notice asked at 8am empties the whole day")
}

// maxPerDay. Four consecutive morning slots would say "and then the afternoon
// filled up"; four spread across the day say nothing about the twenty behind them.
do {
    let four = SlotDeriver.derive(policy: reqPolicy(maxPerDay: 4, weekdays: [.wed]), busy: [], now: wed)
    check(four.count == 4, "maxPerDay caps the day")
    check(localHours(four) == [9, 11, 14, 16], "the cap is spread across the day, not taken off the front")
    check(localHours(SlotDeriver.derive(policy: reqPolicy(maxPerDay: 1, weekdays: [.wed]), busy: [], now: wed)) == [9],
          "a cap of one still offers something")
    check(SlotDeriver.derive(policy: reqPolicy(maxPerDay: 0, weekdays: [.wed]), busy: [], now: wed).isEmpty,
          "a cap of zero offers nothing at all")
}

// Blackout dates and the weekday filter.
do {
    let p = reqPolicy(horizonDays: 3, weekdays: [.wed, .thu], blackout: ["2026-09-03"])
    let days = Set(SlotDeriver.derive(policy: p, busy: [], now: wed).map { mtnCal.component(.day, from: $0.start) })
    check(days == [2], "a blackout date is removed entirely")
}
do {
    let week = SlotDeriver.derive(policy: reqPolicy(horizonDays: 7, weekdays: [.mon, .tue, .wed, .thu, .fri]),
                                  busy: [], now: wed)
    let offered = Set(week.map { mtnCal.component(.weekday, from: $0.start) })
    check(offered == [2, 3, 4, 5, 6], "only the listed weekdays are offered")
    check(!offered.contains(1) && !offered.contains(7), "the weekend is not offered")
}

// Lunch.
do {
    let p = reqPolicy(slotMinutes: 30, align: 30, lunch: .init(from: "12:00", to: "13:30"), weekdays: [.wed])
    let got = Set(SlotDeriver.derive(policy: p, busy: [], now: wed).map(\.start))
    check(!got.contains(where: { $0 >= mtn(2026, 9, 2, 12) && $0 < mtn(2026, 9, 2, 13, 30) }),
          "nothing is offered inside lunch")
    check(got.contains(mtn(2026, 9, 2, 11, 30)), "the slot ending as lunch begins survives")
    check(got.contains(mtn(2026, 9, 2, 13, 30)), "and the one starting as it ends")
}

// All-day events. EventKit is inconsistent about whether one ends at 23:59:59 or
// at the following midnight, so both spellings must block the same single day.
do {
    let p = reqPolicy(horizonDays: 3, weekdays: [.wed, .thu, .fri])
    func daysOffered(_ busy: [BusyInterval]) -> Set<Int> {
        Set(SlotDeriver.derive(policy: p, busy: busy, now: wed).map { mtnCal.component(.day, from: $0.start) })
    }
    check(daysOffered([BusyInterval(start: mtn(2026, 9, 3), end: mtn(2026, 9, 4), isAllDay: true)]) == [2, 4],
          "an all-day event blocks its whole day and only its day")
    check(daysOffered([BusyInterval(start: mtn(2026, 9, 3), end: mtn(2026, 9, 3, 23, 59), isAllDay: true)]) == [2, 4],
          "an all-day event that ends at 23:59 blocks the same one day")
    check(daysOffered([BusyInterval(start: mtn(2026, 9, 3, 2), end: mtn(2026, 9, 3, 3))]) == [2, 3, 4],
          "the same span NOT marked all-day only blocks the hours it covers")
}

// Derivation walks the clamped horizon, not the number it was handed.
check(SlotDeriver.derive(policy: reqPolicy(horizonDays: 400, maxPerDay: 1), busy: [], now: wed).count == 45,
      "derivation walks exactly the clamped horizon")

print("SendTimes:")
do {
    let us = Locale(identifier: "en_US")
    let de = Locale(identifier: "de_DE")
    // Monday 14 Sept 2026, 8am Denver. Slots on Tue, Tue, Wed, Thu, Thu, then
    // the following Tue (eight days out).
    let now = mtn(2026, 9, 14, 8)
    func slot(_ d: Int, _ h: Int, _ mi: Int = 0, minutes: Int = 30) -> Slot {
        let start = mtn(2026, 9, d, h, mi)
        return Slot(start: start, end: start.addingTimeInterval(Double(minutes) * 60))
    }
    let slots = [slot(15, 14), slot(15, 15), slot(16, 10), slot(17, 15), slot(17, 16), slot(22, 9)]

    let three = SendTimes.pick(slots, zone: denver)
    check(three.map { $0.start } == [slots[0].start, slots[2].start, slots[3].start],
          "pick takes the earliest slot on each of the next three days")
    let two = SendTimes.pick([slots[0], slots[1], slots[2]], zone: denver)
    check(two.map { $0.start } == [slots[0].start, slots[1].start, slots[2].start],
          "with only two days on offer, a day is used twice rather than a slot left out")
    check(SendTimes.pick([], zone: denver).isEmpty, "no slots, no picks")

    let line = SendTimes.text(three, zone: denver, link: "askwhen.me/k9x2f", now: now, locale: us)
    check(line == "Tue 2–2:30pm, Wed 10–10:30am or Thu 3–3:30pm MDT — or pick one: askwhen.me/k9x2f",
          "the line: days, spans with the period said once, the zone once, then the link — got \(line)")
    let noLink = SendTimes.text(three, zone: denver, link: nil, now: now, locale: us)
    check(noLink == "Tue 2–2:30pm, Wed 10–10:30am or Thu 3–3:30pm MDT", "no page, no link, still the times")
    check(SendTimes.text([three[0]], zone: denver, link: nil, now: now, locale: us) == "Tue 2–2:30pm MDT",
          "one pick reads as one offer, no 'or'")
    check(SendTimes.text([], zone: denver, link: "x", now: now, locale: us) == "", "no picks, no text")

    // Across noon the period is said on both ends; more than six days out the
    // day carries its number; a 24-hour locale counts to 24.
    let noon = Slot(start: mtn(2026, 9, 15, 11, 30), end: mtn(2026, 9, 15, 12, 30))
    check(SendTimes.span(noon, zone: denver, locale: us) == "11:30am–12:30pm", "a span across noon names both periods")
    check(SendTimes.label(slots[5], zone: denver, now: now, locale: us) == "Tue 22 9–9:30am",
          "eight days out, the day carries its number")
    check(SendTimes.span(slots[0], zone: denver, locale: de) == "14:00–14:30", "a 24-hour locale counts to 24")

    // The fall-back day: 1 Nov 2026, 1:30 happens twice. Two picks with the
    // same wall-clock label are still two picks; the date arithmetic is the
    // deriver's, and the text just has to not merge them.
    let fold = [Slot(start: mtn(2026, 11, 1, 1, 30), end: mtn(2026, 11, 1, 2, 0)),
                Slot(start: mtn(2026, 11, 1, 1, 30).addingTimeInterval(3600),
                     end: mtn(2026, 11, 1, 1, 30).addingTimeInterval(5400))]
    check(SendTimes.pick(fold, zone: denver).count == 2, "both passes through the repeated hour survive the pick")
}

print("SlotDeriver — DST:")
// The whole module exists to pass these. On 8 March 2026 Denver's clocks jump
// 2am → 3am and the local day is 23 hours; on 1 November they fall back and it is
// 25. Deriving by adding 86400 to a UTC instant shifts every slot after the
// change by an hour — silently, plausibly, and only for the people reading the
// page. Each check below states the UTC instant the correct local time maps to.
do {
    let spring = SlotDeriver.derive(policy: reqPolicy(horizonDays: 4), busy: [], now: mtn(2026, 3, 6))
    check(spring.count == 32, "four days of eight slots survive the spring-forward week")
    check(spring.allSatisfy { (9...16).contains(mtnCal.component(.hour, from: $0.start)) },
          "every slot lands inside 9–5 local, on both sides of the change")
    check(localHours(onDay(spring, 3, 8)) == [9, 10, 11, 12, 13, 14, 15, 16],
          "the 23-hour day itself is a full, ordinary working day")
    check(iso(onDay(spring, 3, 7).first!.start) == "2026-03-07T16:00:00Z", "7 March: 9am MST is 16:00Z")
    check(iso(onDay(spring, 3, 8).first!.start) == "2026-03-08T15:00:00Z", "8 March: 9am MDT is 15:00Z")
    check(iso(onDay(spring, 3, 9).first!.start) == "2026-03-09T15:00:00Z", "9 March: the day after is unshifted")
    check(onDay(spring, 3, 8).first!.start.timeIntervalSince(onDay(spring, 3, 7).first!.start) == 82_800,
          "9am to 9am across the jump is 23 hours — a naive +86400 would offer 10am")
}
do {
    let fall = SlotDeriver.derive(policy: reqPolicy(horizonDays: 4), busy: [], now: mtn(2026, 10, 30))
    check(fall.count == 32, "four days of eight slots survive the fall-back week")
    check(fall.allSatisfy { (9...16).contains(mtnCal.component(.hour, from: $0.start)) },
          "every slot lands inside 9–5 local, on both sides of the change")
    check(localHours(onDay(fall, 11, 1)) == [9, 10, 11, 12, 13, 14, 15, 16],
          "the 25-hour day itself is a full, ordinary working day")
    check(iso(onDay(fall, 10, 31).first!.start) == "2026-10-31T15:00:00Z", "31 October: 9am MDT is 15:00Z")
    check(iso(onDay(fall, 11, 1).first!.start) == "2026-11-01T16:00:00Z", "1 November: 9am MST is 16:00Z")
    check(iso(onDay(fall, 11, 2).first!.start) == "2026-11-02T16:00:00Z", "2 November: the day after is unshifted")
    check(onDay(fall, 11, 1).first!.start.timeIntervalSince(onDay(fall, 10, 31).first!.start) == 90_000,
          "9am to 9am across the fall back is 25 hours — a naive +86400 would offer 8am")
}
// A busy event stated in UTC still lands on the local day it belongs to.
do {
    let p = reqPolicy(horizonDays: 4, weekdays: [.sun])
    let busy = [BusyInterval(start: utcISO.date(from: "2026-11-01T17:00:00Z")!,
                             end: utcISO.date(from: "2026-11-01T19:00:00Z")!)]
    check(localHours(SlotDeriver.derive(policy: p, busy: busy, now: mtn(2026, 10, 30))) == [9, 12, 13, 14, 15, 16],
          "17:00–19:00Z on the fall-back day removes 10am and 11am local, and nothing either side")
}

print("PolicyDump:")
// The schema forbids extra properties on purpose: the dump is the only artifact
// that leaves the device, so a field added here in passing is a disclosure. These
// checks mirror askwhen/schema/policy-dump.schema.json key for key.
do {
    let slots = SlotDeriver.derive(policy: reqPolicy(maxPerDay: 3, weekdays: [.wed]), busy: [], now: wed)
    let dump = PolicyDump(slug: "x7f2k9",
                          generated: mtn(2026, 9, 1, 9), expires: mtn(2026, 9, 2, 9),
                          display: .init(name: "Matt Baylor", blurb: "30 minutes.", tz: "America/Denver"),
                          meeting: .init(minutes: 60, title: "Intro call"),
                          slots: slots)
    let data = try dump.encoded()
    let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    check(Set(obj.keys) == ["v", "slug", "generated", "expires", "display", "meeting", "slots"],
          "the dump has exactly the seven keys the schema allows, and no eighth")
    check(obj["v"] as? Int == 1, "v is the constant 1")
    check(Set((obj["display"] as! [String: Any]).keys) == ["name", "blurb", "tz"],
          "display carries a name, a blurb and a zone — nothing that identifies a calendar")
    check(Set((obj["meeting"] as! [String: Any]).keys) == ["minutes", "title"],
          "a nil location is omitted rather than written")
    let slotObjs = obj["slots"] as! [[String: Any]]
    check(slotObjs.allSatisfy { Set($0.keys) == ["s", "e"] }, "every slot is exactly {s, e}")
    check(slotObjs.allSatisfy { ($0["s"] as? String)?.hasSuffix("Z") == true }, "slot times are Z-terminated UTC")
    check(slotObjs.first?["s"] as? String == "2026-09-02T15:00:00Z", "the first slot is 9am Denver, published as UTC")
    check(obj["generated"] as? String == "2026-09-01T15:00:00Z", "generated is ISO-8601 UTC too")
    check(dump.isSchemaValid, "the dump satisfies the schema's patterns and ranges")
    check(try JSONDecoder().decode(PolicyDump.self, from: data) == dump, "the dump round-trips through encode/decode")

    // The service adds `held` on the way out (10 Sept 2026). A device that
    // reads a served dump back must not carry that field into what it next
    // publishes — the service refuses it — so the decoder drops it and the
    // encoder has no way to write it.
    let served = String(data: data, encoding: .utf8)!
        .replacingOccurrences(of: "\"slots\":", with: "\"held\":[\"2026-09-02T15:00:00Z\"],\"slots\":")
    let back = try JSONDecoder().decode(PolicyDump.self, from: served.data(using: .utf8)!)
    check(back == dump, "a served dump with `held` decodes to the same dump")
    check(!String(data: try back.encoded(), encoding: .utf8)!.contains("held"), "and re-encoding never writes held")

    // Dates are formatted by the type, not by whoever configured the encoder —
    // the page reading this has never heard of a DateEncodingStrategy.
    check(String(data: try JSONEncoder().encode(dump), encoding: .utf8)!.contains("2026-09-02T15:00:00Z"),
          "an unconfigured encoder still produces ISO-8601, not a unix timestamp")

    // Caught on the device, so the owner hears about it rather than the page
    // quietly going dark when the service rejects the write.
    var bad = dump; bad.slug = "NOPE"
    check(bad.validationProblems.contains { $0.contains("slug") }, "a slug that breaks the pattern is caught before publishing")
    bad = dump; bad.display.name = ""
    check(!bad.isSchemaValid, "an empty display name is invalid — the page always shows a label")
    bad = dump; bad.meeting.minutes = 1
    check(!bad.isSchemaValid, "a meeting shorter than five minutes is out of range")

    let many = (0..<600).map { Slot(start: wed.addingTimeInterval(Double($0) * 3600),
                                    end: wed.addingTimeInterval(Double($0) * 3600 + 1800)) }
    check(PolicyDump(slug: "x7f2k9", generated: wed, expires: wed,
                     display: dump.display, meeting: dump.meeting, slots: many).slots.count == 500,
          "slots truncate to the schema's ceiling rather than publishing an invalid document")
}


print("SlotDeriver.explain:")
// The diagnosis exists so that "why is nothing showing on Thursday?" has an
// answer. Everything here is counts — a Rejection cannot carry an event even if
// a caller wanted one, which is what makes it safe to hand to an assistant.
do {
    func day(_ d: Diagnosis, _ key: String) -> DayDiagnosis? { d.days.first { $0.day == key } }

    // The invariant that makes the numbers checkable rather than merely
    // plausible: every grid position is attributed to exactly one outcome.
    func addsUp(_ d: Diagnosis) -> Bool {
        d.days.allSatisfy { day in
            day.offered + day.rejections.values.reduce(0, +) == day.considered
        }
    }

    // Mid-morning, so `minNoticeHours` actually bites — from local midnight it
    // would not, and a check that cannot fail is not a check.
    let wedMorning = mtn(2026, 9, 2, 10)
    let busyPolicy = reqPolicy(minNoticeHours: 2, lunch: .init(from: "12:00", to: "13:00"), weekdays: [.wed])
    let meeting = [BusyInterval(start: mtn(2026, 9, 2, 14), end: mtn(2026, 9, 2, 16), isAllDay: false)]
    let d = SlotDeriver.explain(policy: busyPolicy, busy: meeting, now: wedMorning)

    check(addsUp(d), "offered plus every rejection equals considered, on every day")
    check(d.totalOffered == SlotDeriver.derive(policy: busyPolicy, busy: meeting, now: wedMorning).count,
          "explain and derive agree about how many slots are offered")
    check(d.policyProblem == nil, "a workable policy reports no policy problem")

    let wedDay = day(d, "2026-09-02")
    check(wedDay?.considered == 8, "a 9–5 day at hourly slots considers eight grid positions")
    check(wedDay?.rejections[.lunch] == 1, "the noon slot is attributed to lunch")
    check(wedDay?.rejections[.busy] == 2, "the two slots inside the meeting are attributed to busy")
    check(wedDay?.rejections[.minimumNotice] == 3, "three morning slots fall inside two hours' notice")
    check(wedDay?.offered == 2, "leaving two the requester can actually ask for")

    // First reason wins, in the order the checks run. A slot inside both lunch
    // and a meeting is counted once — as lunch — so the totals keep meaning
    // something.
    let overlapping = [BusyInterval(start: mtn(2026, 9, 2, 12), end: mtn(2026, 9, 2, 13), isAllDay: false)]
    let both = SlotDeriver.explain(policy: reqPolicy(lunch: .init(from: "12:00", to: "13:00"), weekdays: [.wed]),
                                   busy: overlapping, now: wed)
    check(day(both, "2026-09-02")?.rejections[.lunch] == 1, "a doubly-rejected slot counts once")
    check(day(both, "2026-09-02")?.rejections[.busy] == nil, "and it counts under the first reason, not the second")
    check(addsUp(both), "which is what keeps the totals summing to considered")
}

do {
    // Whole-day exclusions, each reported as itself rather than as an absence.
    let offDay = SlotDeriver.explain(policy: reqPolicy(weekdays: [.thu]), busy: [], now: wed)
    check(offDay.days.first?.dayRejection == .weekdayNotOffered,
          "a weekday the owner does not offer says so")
    check(offDay.days.first?.considered == 0, "and considers nothing")

    let blacked = SlotDeriver.explain(policy: reqPolicy(weekdays: [.wed], blackout: ["2026-09-02"]),
                                      busy: [], now: wed)
    check(blacked.days.first?.dayRejection == .blackoutDate, "a blackout date says so")

    let allDay = [BusyInterval(start: mtn(2026, 9, 2), end: mtn(2026, 9, 3), isAllDay: true)]
    let covered = SlotDeriver.explain(policy: reqPolicy(weekdays: [.wed]), busy: allDay, now: wed)
    check(covered.days.first?.dayRejection == .allDayEvent,
          "an all-day event blocks the day and names itself as the reason")
    check(covered.emptyDays.count == covered.days.count, "so the day offers nothing")
}

do {
    // The cap is separated from the rest on purpose: these are slots the owner
    // *could* have offered and chose not to, which is a different answer to
    // "why is nothing showing" than "you were busy".
    let capped = SlotDeriver.explain(policy: reqPolicy(maxPerDay: 3, weekdays: [.wed]), busy: [], now: wed)
    let wedDay = capped.days.first
    check(wedDay?.offered == 3, "maxPerDay caps the offer")
    check(wedDay?.rejections[.cappedPerDay] == 5, "and the five it thinned out are attributed to the cap")
    check(wedDay?.considered == 8, "having considered all eight")
}

do {
    // The morning the clock skips an hour. A 1am–5am window is the only way to
    // put the gap inside the offered day.
    let springForward = mtn(2026, 3, 8)
    let d = SlotDeriver.explain(policy: reqPolicy(starts: "01:00", ends: "05:00", weekdays: [.sun]),
                                busy: [], now: springForward)
    check(d.days.first?.rejections[.clockSkipped] == 1,
          "the hour spring-forward deletes is reported as skipped, not silently missing")
}

do {
    // A policy that cannot work says why, once, instead of returning an empty
    // day list that looks like a quiet week.
    var badZone = reqPolicy(); badZone.timeZone = "Mars/Olympus"
    check(SlotDeriver.explain(policy: badZone, busy: [], now: wed).policyProblem == .unknownTimeZone,
          "an unknown zone is reported as a policy problem, not as empty days")
    check(SlotDeriver.explain(policy: reqPolicy(starts: "17:00", ends: "09:00"), busy: [], now: wed)
            .policyProblem == .dayWindowInvalid,
          "a day that ends before it starts says so")
    check(SlotDeriver.explain(policy: reqPolicy(maxPerDay: 0), busy: [], now: wed)
            .policyProblem == .maxPerDayNotPositive,
          "a zero cap says so rather than looking like a full calendar")
}

do {
    // Rejections are ordered for output, and encode as a JSON object. Both
    // matter because the reader is a model: a dictionary that iterates
    // arbitrarily reads like a different answer each time, and an alternating
    // array is a puzzle that will occasionally be read wrong.
    let d = SlotDeriver.explain(policy: reqPolicy(minNoticeHours: 2, weekdays: [.wed]),
                                busy: [], now: mtn(2026, 9, 2, 10))
    let ordered = d.days.first?.orderedRejections ?? []
    check(ordered.allSatisfy { $0.1 > 0 }, "orderedRejections drops the zero counts")
    check(ordered.map(\.0) == Rejection.allCases.filter { r in ordered.contains { $0.0 == r } },
          "and returns them in a stable order")

    let json = try! JSONEncoder().encode(d.days.first!)
    let text = String(decoding: json, as: UTF8.self)
    check(text.contains("\"minimumNotice\":3"),
          "rejection counts encode as a JSON object, not as an alternating array")
    check(!text.contains("["), "and a day carries no list of anything that could name an event")
}


// MARK: - Device client (step 4)

print("RequestPageConfig:")
do {
    // A config that predates the page decodes to nil, and a malformed block
    // must not take the mirrors down with it.
    let old = try! JSONDecoder().decode(Config.self, from: json)
    check(old.requestPage == nil, "absent requestPage → nil")
    let bad = """
    { "mirrors": [], "requestPage": { "policy": 42, "blocking": "nope" } }
    """.data(using: .utf8)!
    let lenient = try! JSONDecoder().decode(Config.self, from: bad)
    check(lenient.requestPage != nil && lenient.requestPage!.policy == RequestPolicy() && lenient.requestPage!.blocking.isEmpty,
          "malformed fields fall back to defaults rather than failing the config")

    var page = RequestPageConfig(slug: "x7f2k9", enabled: true, policy: reqPolicy(), displayName: "Matt Baylor",
                                 blurb: "30 minutes.", meetingTitle: "Chat with Matt",
                                 blocking: [CalRef(title: "Work"), CalRef(title: "Home", account: "iCloud")],
                                 requestCalendar: CalRef(title: "Requests"),
                                 lastPublishedFingerprint: "abc", lastPublishedAt: mtn(2026, 9, 2, 10),
                                 queueETag: "W/\"7\"")
    let cfg = Config(mirrors: [], requestPage: page)
    let again = try! JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    check(again == cfg, "requestPage round-trips through Config, timestamps included")
    check(page.isReady, "a page with slug, name and a request calendar is ready")
    page.requestCalendar = nil
    check(!page.isReady, "no request calendar → not ready (nowhere to put an acceptance)")
    page.requestCalendar = CalRef(title: "Requests"); page.slug = ""
    check(!page.isReady, "no slug → not ready (not created yet)")
    let text = String(decoding: try! JSONEncoder().encode(Config()), as: UTF8.self)
    check(!text.contains("requestPage"), "a config with no page does not write the key")
}

print("Opt-in:")
do {
    // The privacy position: an owner who never turns the request page on has
    // exactly what 1.x had. Every path to a RequestPageConfig starts off.
    check(!RequestPageConfig().enabled, "a fresh page config is off")
    check(Config().requestPage == nil, "a fresh Config has no page at all")
    let missing = try! JSONDecoder().decode(RequestPageConfig.self, from: Data("{}".utf8))
    check(!missing.enabled, "a decoded config with no `enabled` key is off")
    let garbage = try! JSONDecoder().decode(RequestPageConfig.self, from: Data(#"{"enabled":"yes"}"#.utf8))
    check(!garbage.enabled, "a malformed `enabled` is off, not on")
    let full = RequestPageConfig(slug: "x7f2k9", policy: reqPolicy(), displayName: "Matt",
                                 requestCalendar: CalRef(title: "R"))
    check(!full.isReady, "a page with a slug, a name and a calendar is still not ready until it is turned on")
    var on = full; on.enabled = true
    check(on.isReady, "and is, once it is")
}

print("PolicyDump.make:")
do {
    let page = RequestPageConfig(slug: "x7f2k9", policy: reqPolicy(slotMinutes: 45, align: 15, weekdays: [.wed]),
                                 displayName: "Matt Baylor", meetingTitle: "Chat", meetingLocation: nil,
                                 blocking: [], requestCalendar: CalRef(title: "R"))
    let dump = PolicyDump.make(from: page, busy: [], now: wed)
    check(dump.meeting.minutes == 45, "meeting.minutes is policy.slotMinutes — one number, written once")
    check(dump.display.tz == "America/Denver", "display.tz is the policy's zone, not the device's")
    check(dump.expires == wed.addingTimeInterval(86400), "expires is 24h out, matching the service's ceiling")
    check(dump.isSchemaValid, "the built dump passes the device-side schema check")
    check(!dump.slots.isEmpty, "and carries slots")

    let a = PolicyDump.make(from: page, busy: [], now: wed)
    let b = PolicyDump.make(from: page, busy: [], now: wed.addingTimeInterval(60))
    check(try! a.encoded() != (try! b.encoded()), "two derivations a minute apart differ on the wire")
    check(a.contentFingerprint() == b.contentFingerprint(), "but fingerprint the same — timestamps are pinned")
    let c = PolicyDump.make(from: page, busy: [BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))], now: wed)
    check(a.contentFingerprint() != c.contentFingerprint(), "a meeting that removes an offer changes the fingerprint")
    check(a.contentFingerprint().count == 64, "fingerprint is SHA-256 hex")
}

print("PublishPlanner:")
do {
    let t0 = wed
    check(PublishPlanner.decide(fingerprint: "f", lastFingerprint: nil, lastPublishedAt: nil, now: t0)
          == .publish(reason: .firstPublish), "never published → publish")
    check(PublishPlanner.decide(fingerprint: "f", lastFingerprint: "f", lastPublishedAt: t0, now: t0.addingTimeInterval(600))
          == .skip, "same offers ten minutes later → skip")
    check(PublishPlanner.decide(fingerprint: "g", lastFingerprint: "f", lastPublishedAt: t0, now: t0.addingTimeInterval(600))
          == .publish(reason: .offersChanged), "different offers → publish")
    check(PublishPlanner.decide(fingerprint: "f", lastFingerprint: "f", lastPublishedAt: t0, now: t0.addingTimeInterval(13 * 3600))
          == .publish(reason: .refresh), "same offers thirteen hours later → refresh before the service expires it")
    check(PublishPlanner.refreshAfter == 12 * 3600, "refresh is half the 24h dump TTL")
}

print("RequestChecker:")
do {
    let policy = reqPolicy(bufferMinutes: 15, weekdays: [.wed])
    let slot = Slot(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))
    let now = mtn(2026, 9, 2, 6)
    check(RequestChecker.check(slot: slot, policy: policy, busy: [], now: now) == .clear, "empty calendar → clear")
    check(RequestChecker.check(slot: slot, policy: policy,
                               busy: [BusyInterval(start: mtn(2026, 9, 2, 10, 30), end: mtn(2026, 9, 2, 10, 45))],
                               now: now) != .clear, "a meeting inside the slot → conflict")
    check(RequestChecker.check(slot: slot, policy: policy,
                               busy: [BusyInterval(start: mtn(2026, 9, 2, 11, 10), end: mtn(2026, 9, 2, 12))],
                               now: now) != .clear, "a meeting 10 minutes after, inside the 15-minute buffer → conflict")
    check(RequestChecker.check(slot: slot, policy: policy,
                               busy: [BusyInterval(start: mtn(2026, 9, 2, 11, 20), end: mtn(2026, 9, 2, 12))],
                               now: now) == .clear, "a meeting 20 minutes after, outside the buffer → clear")
    check(RequestChecker.check(slot: slot, policy: policy,
                               busy: [BusyInterval(start: mtn(2026, 9, 2), end: mtn(2026, 9, 3), isAllDay: true)],
                               now: now) != .clear, "an all-day event on the day → conflict")
    check(RequestChecker.check(slot: slot, policy: policy,
                               busy: [BusyInterval(start: mtn(2026, 9, 3), end: mtn(2026, 9, 4), isAllDay: true)],
                               now: now) == .clear, "an all-day event the next day → clear")
    check(RequestChecker.check(slot: slot, policy: reqPolicy(minNoticeHours: 48, weekdays: [.wed]), busy: [], now: now) == .clear,
          "inside the owner's own minimum notice is a choice, not a conflict")

    // Alternatives: nearest first, never the conflicted slot itself.
    let v = RequestChecker.check(slot: slot, policy: policy,
                                 busy: [BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))], now: now)
    if case .conflict(let alts) = v {
        check(alts.count == 3, "three alternatives by default")
        check(!alts.contains(slot), "none of them is the slot that clashed")
        // 9–10 and 11–12 both touch the 15-minute buffer round the 10–11 meeting,
        // so the nearest open slot is 12:00, then 13:00, then 14:00.
        check(alts.map { mtnCal.component(.hour, from: $0.start) } == [12, 13, 14],
              "nearest open slots first, buffer respected: \(alts.map { mtnCal.component(.hour, from: $0.start) })")
        check(alts.map(\.start) == alts.map(\.start).sorted { abs($0.timeIntervalSince(slot.start)) < abs($1.timeIntervalSince(slot.start)) },
              "ordered by distance from the requested time")
    } else { check(false, "expected a conflict") }
}

print("IncomingRequest:")
do {
    // Exactly what the service's queue returned on 10 Sept 2026.
    let body = """
    {"requests":[{"id":"d582f93a2877c32ea5dff31b6259869e","slot_start":"2026-09-13T16:00:00Z","slot_end":"2026-09-13T16:30:00Z","name":"Ada Lovelace","email":"ada@example.com","note":"one to accept; one to decline","hold_until":"2026-09-11T17:49:24Z"},{"id":"c2847d668bbcfb62cc2551e4788b0754","slot_start":"2026-09-13T17:00:00Z","slot_end":"2026-09-13T17:30:00Z","name":"Bob","email":"bob@example.com","hold_until":"2026-09-11T17:49:24Z"}]}
    """.data(using: .utf8)!
    struct Reply: Decodable { let requests: [IncomingRequest] }
    let r = try! JSONDecoder().decode(Reply.self, from: body).requests
    check(r.count == 2, "both decode")
    check(r[0].id == "d582f93a2877c32ea5dff31b6259869e" && r[0].name == "Ada Lovelace" && r[0].note == "one to accept; one to decline",
          "fields land where they should")
    check(iso(r[0].slot.start) == "2026-09-13T16:00:00Z" && iso(r[0].slot.end) == "2026-09-13T16:30:00Z", "slot timestamps parse")
    check(r[1].note == nil, "an omitted note is nil, not empty")
    let again = try! JSONDecoder().decode(IncomingRequest.self, from: JSONEncoder().encode(r[0]))
    check(again == r[0], "round-trips")
}

// A stand-in for the service: records every request, answers from a script.
final class FakeTransport: Transport, @unchecked Sendable {
    struct Call { let method: String; let path: String; let headers: [String: String]; let body: Data? }
    var calls: [Call] = []
    var answers: [(status: Int, headers: [String: String], body: String)] = []
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        calls.append(Call(method: request.httpMethod ?? "", path: request.url?.path ?? "",
                          headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody))
        let a = answers.isEmpty ? (status: 500, headers: [:], body: "") : answers.removeFirst()
        let resp = HTTPURLResponse(url: request.url!, statusCode: a.status, httpVersion: "HTTP/1.1", headerFields: a.headers)!
        return (a.body.data(using: .utf8)!, resp)
    }
}
func run<T>(_ body: @escaping () async throws -> T) -> Result<T, Error> {
    // cmk-check is synchronous top-level code; bridge the async client with a
    // semaphore rather than pulling in a test runner for one section.
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var out: Result<T, Error>!
    Task.detached { do { out = .success(try await body()) } catch { out = .failure(error) }; sem.signal() }
    sem.wait()
    return out
}

print("AskwhenClient:")
do {
    let t = FakeTransport()
    let c = AskwhenClient(baseURL: URL(string: "https://askwhen.test")!, transport: t)

    t.answers = [(201, [:], #"{"slug":"x7f2k9","write_token":"tok_123"}"#)]
    let created = try! run { try await c.createPage(.subscription("eyJ.signed.byApple"),
                                                    display: .init(name: "Matt", tz: "America/Denver")) }.get()
    check(created.slug == "x7f2k9" && created.writeToken == "tok_123", "create parses slug and token")
    check(t.calls[0].method == "POST" && t.calls[0].path == "/v1/pages" && t.calls[0].headers["Authorization"] == nil,
          "create is POST /v1/pages with no bearer")
    check(String(decoding: t.calls[0].body!, as: UTF8.self).contains(#""transaction":"eyJ.signed.byApple"#),
          "and carries Apple's signed transaction, not a hash")
    check(!String(decoding: t.calls[0].body!, as: UTF8.self).contains("app_transaction"),
          "a subscription create sends no app transaction")

    t.answers = [(204, ["ETag": "\"deadbeef\""], "")]
    let etag = try! run { try await c.publish(Data("{\"v\":1}".utf8), slug: "x7f2k9", token: "tok_123") }.get()
    check(etag == "\"deadbeef\"", "publish returns the ETag")
    check(t.calls[1].method == "PUT" && t.calls[1].path == "/v1/pages/x7f2k9" && t.calls[1].headers["Authorization"] == "Bearer tok_123",
          "publish is PUT /v1/pages/{slug} with the bearer")
    check(t.calls[1].body == Data("{\"v\":1}".utf8), "and sends the dump bytes verbatim")

    t.answers = [(304, [:], "")]
    check((try? run { try await c.queue(slug: "x7f2k9", token: "tok_123", ifNoneMatch: "W/\"3\"") }.get()) == .unchanged,
          "304 → unchanged")
    check(t.calls[2].headers["If-None-Match"] == "W/\"3\"", "the ETag went up as If-None-Match")
    t.answers = [(200, ["ETag": "W/\"4\""], #"{"requests":[]}"#)]
    check((try? run { try await c.queue(slug: "x7f2k9", token: "tok_123", ifNoneMatch: nil) }.get()) == .changed([], etag: "W/\"4\""),
          "200 → the requests and the new ETag")

    t.answers = [(204, [:], "")]
    _ = try! run { try await c.resolve(requestID: "r1", slug: "x7f2k9", decision: .decline, token: "tok_123") }.get()
    check(t.calls[4].method == "POST" && t.calls[4].path == "/v1/requests/r1/resolve", "resolve is POST /v1/requests/{id}/resolve")
    check(String(decoding: t.calls[4].body!, as: UTF8.self) == #"{"decision":"decline","slug":"x7f2k9"}"#
          || String(decoding: t.calls[4].body!, as: UTF8.self) == #"{"slug":"x7f2k9","decision":"decline"}"#,
          "with slug and decision in the body")

    t.answers = [(201, [:], #"{"host":"ask.example.com","kind":"custom","verified":false,"check":"not-found","advice":"Create a CNAME for ask.example.com pointing at edge.askwhen.me.","point":"edge.askwhen.me"}"#)]
    let claimed = try! run { try await c.claimDomain("ask.example.com", slug: "x7f2k9", token: "tok_123") }.get()
    check(t.calls.last?.method == "PUT" && t.calls.last?.path == "/v1/pages/x7f2k9/domains/ask.example.com",
          "claimDomain is PUT /v1/pages/{slug}/domains/{host}")
    check(claimed.kind == "custom" && !claimed.verified && claimed.point == "edge.askwhen.me" && claimed.advice?.contains("CNAME") == true,
          "and hands back what the customer has to set up")
    t.answers = [(200, [:], #"{"domains":[{"host":"matt.askwhen.me","kind":"subdomain","verified":true}],"point":"edge.askwhen.me"}"#)]
    let listed = try! run { try await c.domains(slug: "x7f2k9", token: "tok_123") }.get()
    check(listed.count == 1 && listed[0].verified && listed[0].check == nil, "domains lists them; a subdomain is verified with nothing to check")
    t.answers = [(204, [:], "")]
    _ = try! run { try await c.releaseDomain("matt.askwhen.me", slug: "x7f2k9", token: "tok_123") }.get()
    check(t.calls.last?.method == "DELETE" && t.calls.last?.path == "/v1/pages/x7f2k9/domains/matt.askwhen.me", "releaseDomain is DELETE")

    // Asking for a name before there is anything to authenticate with. These
    // two are the only owner-side calls that carry no token, and the check
    // that they do not is the point: a token on the offer screen would mean
    // the app had already created something.
    t.answers = [(200, [:], #"{"label":"dana","host":"dana.askwhen.me","available":true}"#)]
    let free = try! run { try await c.subdomainAvailability("dana") }.get()
    check(t.calls.last?.method == "GET" && t.calls.last?.path == "/v1/subdomains/dana",
          "subdomainAvailability is GET /v1/subdomains/{label}")
    check(t.calls.last?.headers["Authorization"] == nil, "and carries no token, because there is nothing to be yet")
    check(free.available && free.host == "dana.askwhen.me", "a free label comes back available")

    t.answers = [(200, [:], #"{"label":"www","host":"","available":false,"reason":"invalid","why":"that label is reserved"}"#)]
    let no = try! run { try await c.subdomainAvailability("www") }.get()
    check(!no.available && no.reason == "invalid" && no.why == "that label is reserved",
          "a refusal carries the service's own sentence, so the app need not guess at it")

    t.answers = [(201, [:], #"{"host":"dana.askwhen.me","secret":"s3cr3t","expires":"2026-09-24T12:00:00Z"}"#)]
    let held = try! run { try await c.holdSubdomain("dana") }.get()
    check(t.calls.last?.method == "POST" && t.calls.last?.path == "/v1/subdomains/dana/hold",
          "holdSubdomain is POST /v1/subdomains/{label}/hold")
    check(held.secret == "s3cr3t" && held.host == "dana.askwhen.me", "and hands back the one proof of the reservation")
    check(t.calls.last?.headers["X-Askwhen-App"] == nil,
          "a build with no hold key sends no gate header, and is refused by the service rather than failing here")

    // The build key, which is not a secret and is not treated as one — it is
    // the floor under the one unauthenticated write the service has.
    let keyed = AskwhenClient(baseURL: URL(string: "https://askwhen.test")!, transport: t, appKey: "cm15-abc")
    t.answers = [(201, [:], #"{"host":"erin.askwhen.me","secret":"s3cr3t","expires":"2026-09-24T12:00:00Z"}"#)]
    _ = try! run { try await keyed.holdSubdomain("erin") }.get()
    check(t.calls.last?.headers["X-Askwhen-App"] == "cm15-abc", "a build with one presents it on hold")
    t.answers = [(200, [:], #"{"label":"erin","host":"erin.askwhen.me","available":true}"#)]
    _ = try! run { try await keyed.subdomainAvailability("erin") }.get()
    check(t.calls.last?.headers["X-Askwhen-App"] == nil,
          "and never on the check, which is open on purpose so a keyless build can still ask")

    t.answers = [(409, [:], "that hostname is not available")]
    if case .success = run({ try await c.holdSubdomain("dana") }) {
        check(false, "a name already held must not come back as a hold")
    } else {
        check(true, "a name already held is refused rather than double-booked")
    }

    t.answers = [(201, [:], #"{"host":"dana.askwhen.me","kind":"subdomain","verified":true}"#)]
    _ = try! run { try await c.claimDomain("dana.askwhen.me", slug: "x7f2k9", token: "tok_123", hold: "s3cr3t") }.get()
    check(t.calls.last?.headers["X-Askwhen-Hold"] == "s3cr3t",
          "claiming a held name presents the secret, which is the only thing that proves it is ours")
    t.answers = [(201, [:], #"{"host":"other.askwhen.me","kind":"subdomain","verified":true}"#)]
    _ = try! run { try await c.claimDomain("other.askwhen.me", slug: "x7f2k9", token: "tok_123") }.get()
    check(t.calls.last?.headers["X-Askwhen-Hold"] == nil, "and an unheld name sends no hold header at all")

    t.answers = [(402, [:], #"{"error":"subscription has expired"}"#)]
    check((run { try await c.createPage(.subscription("eyJ.old"), display: .init(name: "M", tz: "UTC")) }.failure as? AskwhenError)
          == .rejected(#"{"error":"subscription has expired"}"#), "402 → rejected, with the service's reason")
    t.answers = [(404, [:], "404 page not found")]
    check((run { try await c.resolve(requestID: "r1", slug: "x7f2k9", decision: .accept, token: "bad") }.failure as? AskwhenError) == .notFound,
          "404 → notFound, whichever of token/page/request it was")
    t.answers = [(400, [:], "too many slots")]
    check((run { try await c.publish(Data(), slug: "x7f2k9", token: "tok_123") }.failure as? AskwhenError) == .rejected("too many slots"),
          "400 → rejected with the service's words")
    t.answers = [(503, [:], "unavailable")]
    check((run { try await c.publish(Data(), slug: "x7f2k9", token: "tok_123") }.failure as? AskwhenError) == .unavailable,
          "503 → unavailable")
    t.answers = [(200, [:], "not json")]
    check((run { try await c.queue(slug: "x7f2k9", token: "tok_123", ifNoneMatch: nil) }.failure as? AskwhenError) == .malformed,
          "a 200 that is not the contract → malformed")
}

print("Calendar references:")
do {
    func cal(_ title: String, _ account: String, _ id: String) -> CalendarInfo {
        CalendarInfo(title: title, account: account, identifier: id, writable: true)
    }
    // Two calendars called "Home" in two accounts, in EventKit's order.
    let device = [cal("Work", "Exchange", "w1"), cal("Home", "iCloud", "h1"), cal("Home", "Google", "h2")]

    let pickedGoogleHome = CalRef(device[2])
    check(pickedGoogleHome.resolve(in: device)?.identifier == "h2", "a picked calendar resolves by identifier")
    let renamed = [cal("Work", "Exchange", "w1"), cal("Home", "iCloud", "h1"), cal("Family", "Google", "h2")]
    check(pickedGoogleHome.resolve(in: renamed)?.identifier == "h2", "a renamed calendar keeps its mirror")
    check(CalRef(title: "Home", identifier: "h2").resolve(in: device)?.identifier == "h2",
          "the identifier decides between two calendars with the same title")

    // Configs written before identifiers: the name decides, exactly as before.
    check(CalRef(title: "Home", account: "Google").resolve(in: device)?.identifier == "h2", "legacy: title and account")
    check(CalRef(title: "Home").resolve(in: device)?.identifier == "h1", "legacy: title alone takes the first, as before")
    check(CalRef(title: "Gone").resolve(in: device) == nil, "a calendar that is not there resolves to nothing")
    // An identifier EventKit has reissued (a full resync) falls back to the name.
    check(CalRef(title: "Work", account: "Exchange", identifier: "stale").resolve(in: device)?.identifier == "w1",
          "a stale identifier falls back to title and account")

    check(CalRef(title: "Home", account: "Google").refers(to: device[2], among: device),
          "a legacy reference still shows as the calendar it names")
    check(!CalRef(title: "Home", account: "Google").refers(to: device[1], among: device),
          "and not as its namesake")

    // Pinning fills identifiers only where the name fits one calendar.
    check(CalRef(title: "Work").pinned(in: device) == CalRef(device[0]), "an unambiguous name is pinned")
    check(CalRef(title: "Home", account: "iCloud").pinned(in: device) == CalRef(device[1]), "an account narrows to one, pinned")
    check(CalRef(title: "Home").pinned(in: device) == CalRef(title: "Home"), "two calendars fit: left unpinned, not guessed")
    check(pickedGoogleHome.pinned(in: renamed) == CalRef(renamed[2]), "a rename catches up the stored title")
    let stale = CalRef(title: "Work", account: "Exchange", identifier: "stale")
    check(stale.pinned(in: device) == stale, "a stale identifier is left for the name to find")

    var cfg = Config.empty
    cfg.mirrors = [Mirror(id: "m", name: "M", source: CalRef(title: "Work"), dest: CalRef(title: "Home", account: "Google"))]
    cfg.requestPage = RequestPageConfig(blocking: [CalRef(title: "Home")], requestCalendar: CalRef(title: "Work"))
    let pinned = cfg.pinningCalendars(device)
    check(pinned.mirrors[0].source.identifier == "w1" && pinned.mirrors[0].dest.identifier == "h2", "a config's mirrors are pinned")
    check(pinned.requestPage?.requestCalendar?.identifier == "w1" && pinned.requestPage?.blocking[0].identifier == nil,
          "and its request page, ambiguous ones left alone")
    check(cfg.pinningCalendars([]) == cfg, "no calendars, no change")
    check(pinned.pinningCalendars(device) == pinned, "pinning twice changes nothing")

    // Old configs decode; new ones round-trip the identifier.
    let legacy = try! JSONDecoder().decode(CalRef.self, from: Data(#"{"title":"Work","account":"Exchange"}"#.utf8))
    check(legacy == CalRef(title: "Work", account: "Exchange"), "a reference without an identifier decodes")
    let round = try! JSONDecoder().decode(CalRef.self, from: try! JSONEncoder().encode(CalRef(device[0])))
    check(round.identifier == "w1", "the identifier round-trips")
    let bare = String(decoding: try! JSONEncoder().encode(CalRef(title: "Work")), as: UTF8.self)
    check(!bare.contains("identifier"), "no identifier, no key written")
}

print("CalendarDay:")
do {
    let denver = TimeZone(identifier: "America/Denver")!
    let dec7 = CalendarDay("2026-12-07")!
    check(dec7.description == "2026-12-07" && dec7.weekday == 2, "a day round-trips and knows it is a Monday")
    check(CalendarDay("2026-02-30") == nil && CalendarDay("2026-2-3") == nil && CalendarDay("x") == nil,
          "a date that does not exist, or is not yyyy-mm-dd, is nil")
    check(CalendarDay("2028-02-28")! + 1 == CalendarDay("2028-02-29")!, "leap days count")
    // Every day of 40 years against Foundation, which is the authority.
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    let wrong = (0..<14_610).filter { n in
        let c = utc.dateComponents([.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: Double(n) * 86400))
        let day = CalendarDay(number: n)
        return day != CalendarDay(year: c.year!, month: c.month!, day: c.day!) || day.weekday != c.weekday!
            || day.parts != (c.year!, c.month!, c.day!)
    }
    check(wrong.isEmpty, "forty years agree with Foundation (\(wrong.count) differ)")
    check(CalendarDay("2026-12-13")!.week == dec7.week && CalendarDay("2026-12-06")!.week == dec7.week - 1,
          "weeks run Monday to Sunday")
    // 1 Nov 2026 is 25 hours long in Denver.
    let nine = [CalendarDay("2026-10-31")!, CalendarDay("2026-11-01")!, CalendarDay("2026-11-02")!].map { $0.at(minute: 540, in: denver) }
    check(nine[1].timeIntervalSince(nine[0]) == 25 * 3600 && nine[2].timeIntervalSince(nine[1]) == 24 * 3600,
          "nine o'clock stays nine o'clock across a clock change")
    check(CalendarDay(nine[1], in: denver) == CalendarDay("2026-11-01")!, "and reads back as its own day")
    check(dec7.at(minute: 1440, in: denver) == (dec7 + 1).at(minute: 0, in: denver), "24:00 is the next midnight")
}

print("Rules — config:")
let ruleZone = TimeZone(identifier: "America/Denver")!
func day(_ s: String) -> CalendarDay { CalendarDay(s)! }
/// The 4x10 case the design starts from.
func mondayRule() -> Rule {
    Rule(id: "r1", name: "Mondays off",
         schedule: RuleSchedule(kind: .weekly, weekdays: [2]), leadDays: 21, timeZone: "America/Denver",
         target: CalRef(title: "Work"), title: "Out (4×10)", startMinute: 8 * 60, endMinute: 18 * 60,
         hideFromMirrors: true, hideFromAskWhen: true,
         unless: [SkipCondition(calendars: [CalRef(title: "US Holidays")], match: .allDay, scope: .sameWeek)])
}
do {
    var cfg = Config(rules: [mondayRule()])
    cfg.rules[0].schedule.anchor = day("2026-12-07")
    cfg.rules[0].skippedDays = [day("2026-12-21")]
    let data = try! JSONEncoder().encode(cfg)
    check(try! JSONDecoder().decode(Config.self, from: data) == cfg, "a rule round-trips")
    let text = String(decoding: data, as: UTF8.self)
    check(text.contains("\"08:00\"") && text.contains("\"2026-12-21\""), "times and dates are written readably")
    check(!String(decoding: try! JSONEncoder().encode(Config()), as: UTF8.self).contains("rules"), "no rules, no key")

    let minimal = #"{"id":"r","schedule":{"kind":"weekly","weekdays":[2]},"target":{"title":"Work"}"#
    func rules(_ list: String) -> Config { try! JSONDecoder().decode(Config.self, from: Data(#"{"rules":[\#(list)]}"#.utf8)) }
    check(rules(minimal + "}").rules.first?.problem == nil && rules(minimal + "}").rules.first?.leadDays == 21,
          "a rule written by hand with only the essentials decodes")
    let badUnless = minimal + #","unless":[{"calendars":[{"title":"US Holidays"}],"match":"nonsense"}]}"#
    check(rules(badUnless).rules.isEmpty, "a rule whose “unless” is malformed is dropped, not run without it")
    check(rules(badUnless + "," + minimal + "}").rules.count == 1, "and costs only itself")

    var r = mondayRule(); r.unless[0].calendars = []
    check(r.problem != nil, "an unfinished “unless” stops the rule")
    r = mondayRule(); r.schedule.everyWeeks = 2
    check(r.problem != nil, "every other week needs a week to count from")
    check(mondayRule().problem == nil, "the 4×10 rule is complete")

    let pinnedRule = cfg.pinningCalendars([CalendarInfo(title: "Work", account: "A", identifier: "w", writable: true),
                                           CalendarInfo(title: "US Holidays", account: "B", identifier: "h", writable: false)]).rules[0]
    check(pinnedRule.target.identifier == "w" && pinnedRule.unless[0].calendars[0].identifier == "h", "a rule's calendars are pinned")
}

print("Rules — markers:")
do {
    let marker = Markers.RuleMarker(mondayRule(), on: day("2026-12-07"))
    check(marker.url?.absoluteString == "x-calmirror-rule:r1~2026-12-07~ma", "the marker is the one tested against Google")
    check(Markers.rule(of: marker.url) == marker, "and reads back")
    let open = Markers.RuleMarker(ruleId: "r1", day: day("2026-12-07"), hiddenFromMirrors: false, hiddenFromAskWhen: false)
    check(Markers.rule(of: open.url) == open && !Markers.hiddenFromAskWhen(open.url), "no flags reads as visible")
    check(Markers.isMirrorTag(marker.url) && Markers.owner(of: marker.url, mirrors: []) == nil,
          "purge covers a rule event, and no mirror owns it")
    check(Markers.rule(of: Markers.copyURL(mirrorId: "jh", key: "abc")) == nil, "a mirror copy is not a rule event")
    check(Markers.hiddenFromAskWhen(marker.url), "a rule event can be hidden from the Request Page")
    check(Markers.hiddenFromAskWhen(Markers.copyURL(mirrorId: "jh", key: "abc" + Markers.hiddenFromAskWhenSuffix)),
          "and so can a mirror's copy of it")
    check(!Markers.hiddenFromAskWhen(Markers.copyURL(mirrorId: "jh", key: "abca")) && !Markers.hiddenFromAskWhen(nil),
          "every other event still counts")
}

print("Rules — schedule:")
do {
    func days(_ s: RuleSchedule, _ from: String, _ count: Int) -> [String] {
        (0..<count).map { day(from) + $0 }.filter(s.contains).map(\.description)
    }
    check(days(RuleSchedule(kind: .weekly, weekdays: [2]), "2026-12-01", 21) == ["2026-12-07", "2026-12-14", "2026-12-21"], "weekly")
    let other = RuleSchedule(kind: .weekly, weekdays: [6], everyWeeks: 2, anchor: day("2026-12-09"))
    check(days(other, "2026-11-20", 40) == ["2026-11-27", "2026-12-11", "2026-12-25"],
          "every other Friday, counted from any day in a week that counts, both ways")
    check(days(RuleSchedule(kind: .monthly, weekdays: [5], ordinals: [2]), "2026-12-01", 62) == ["2026-12-10", "2027-01-14"],
          "second Thursday")
    check(days(RuleSchedule(kind: .monthly, weekdays: [6], ordinals: [-1]), "2026-12-01", 62) == ["2026-12-25", "2027-01-29"],
          "last Friday")
    check(days(RuleSchedule(kind: .dates, dates: [day("2026-12-24")]), "2026-12-01", 31) == ["2026-12-24"], "specific dates")
}

print("RulePlanner:")
do {
    // Tuesday 1 December 2026, noon.
    let now = day("2026-12-01").at(minute: 720, in: ruleZone)
    func event(_ title: String, _ from: String, _ to: String? = nil, allDay: Bool = true, busy: Bool = true,
               start: Int = 0, end: Int = 0, notes: String? = nil) -> RuleEvent {
        RuleEvent(title: title, calendar: "US Holidays",
                  start: day(from).at(minute: allDay ? 0 : start, in: ruleZone),
                  end: allDay ? (day(to ?? from) + 1).at(minute: 0, in: ruleZone) : day(to ?? from).at(minute: end, in: ruleZone),
                  isAllDay: allDay, isBusy: busy, notes: notes, ruleZone: ruleZone, deviceZone: ruleZone)
    }
    func plan(_ rule: Rule, skip: [RuleEvent] = [], conflicts: [RuleEvent] = [], existing: [String] = [],
              state: RuleState = RuleState(), unreachable: [String] = [], at t: Date? = nil) -> [String: RuleOccurrence] {
        let input = RulePlanner.Input(skipEvents: rule.unless.map { _ in skip }, conflictEvents: conflicts,
                                      existing: Set(existing.map(day)), state: state,
                                      unreachable: Set(unreachable.map(day)), now: t ?? now, deviceZone: ruleZone)
        return Dictionary(uniqueKeysWithValues: RulePlanner.plan(rule, input).map { ($0.day.description, $0) })
    }
    let rule = mondayRule()
    let work = CalRef(title: "Work")

    var p = plan(rule)
    check(p.count == 8 && p.keys.min() == "2026-12-07", "the preview covers eight weeks (\(p.count))")
    check(["2026-12-07", "2026-12-14", "2026-12-21"].allSatisfy { p[$0]?.action == .place }, "three weeks ahead is due")
    check(p["2026-12-28"]?.status == .pending(on: day("2026-12-07")) && p["2026-12-28"]?.action == RuleOccurrence.Action.none,
          "the fourth waits for its day")
    check(p["2026-12-07"]?.start == day("2026-12-07").at(minute: 480, in: ruleZone)
          && p["2026-12-07"]?.end == day("2026-12-07").at(minute: 1080, in: ruleZone), "at the rule's hours")

    p = plan(rule, skip: [event("Christmas Day", "2026-12-25", busy: false)])
    check(p["2026-12-21"]?.status == .skipped(title: "Christmas Day", calendar: "US Holidays") && p["2026-12-21"]?.action == RuleOccurrence.Action.none,
          "a holiday later in the week skips the Monday, and says which")
    check(p["2026-12-14"]?.action == .place && p["2026-12-28"]?.action == RuleOccurrence.Action.none, "and only that week")
    p = plan(rule, skip: [event("New Year's Day", "2027-01-01")])
    check(p["2026-12-28"]?.status == .skipped(title: "New Year's Day", calendar: "US Holidays"), "a skip shows before the date is due")
    check(plan(rule, skip: [event("Standup", "2026-12-09", allDay: false, start: 540, end: 570)])["2026-12-07"]?.action == .place,
          "a timed event does not match “all-day”")

    var other = rule
    func first(_ c: SkipCondition, _ ev: RuleEvent) -> RuleOccurrence.Action? { other.unless = [c]; return plan(other, skip: [ev])["2026-12-07"]?.action }
    let hol = [CalRef(title: "US Holidays")]
    check(first(SkipCondition(calendars: hol, scope: .sameDay), event("Trip", "2026-12-06")) == .place, "all-day the day before ends before Monday")
    check(first(SkipCondition(calendars: hol, scope: .withinDays, days: 1), event("Trip", "2026-12-06")) == RuleOccurrence.Action.none, "within one day reaches it")
    check(first(SkipCondition(calendars: hol, match: .multiDay), event("Trip", "2026-12-06", "2026-12-09")) == RuleOccurrence.Action.none, "a trip across the date is multi-day")
    check(first(SkipCondition(calendars: hol, match: .multiDay), event("Trip", "2026-12-07")) == .place, "one all-day event is not")
    check(first(SkipCondition(calendars: hol, match: .titleContains, text: "offsite"), event("Team OFFSITE", "2026-12-07")) == RuleOccurrence.Action.none, "title, any case")
    check(first(SkipCondition(calendars: hol, match: .tag, text: "travel"), event("Trip", "2026-12-07", notes: "x #travel")) == RuleOccurrence.Action.none, "a tag in the notes")

    // Conflicts
    let meeting = event("Review", "2026-12-07", allDay: false, start: 600, end: 660)
    check(plan(rule, conflicts: [meeting])["2026-12-07"]?.action == .place, "“create anyway” ignores conflicts")
    other = rule; other.conflict = ConflictRule(policy: .skip, calendars: [work])
    check(plan(other, conflicts: [meeting])["2026-12-07"]?.status == .conflict(title: "Review", calendar: "US Holidays"), "“skip” does not")
    check(plan(other, conflicts: [event("Early", "2026-12-07", allDay: false, start: 420, end: 480)])["2026-12-07"]?.action == .place, "ending as it starts is no conflict")
    check(plan(other, conflicts: [event("Birthday", "2026-12-07", busy: false)])["2026-12-07"]?.action == .place, "nor is a free event")

    // Once placed
    var state = RuleState(placed: [day("2026-12-07"): work, day("2026-12-14"): work])
    p = plan(rule, skip: [event("Snow day", "2026-12-09")], existing: ["2026-12-07"], state: state)
    check(p["2026-12-07"]?.status == .placed && p["2026-12-07"]?.action == RuleOccurrence.Action.none, "a fixed event stays whatever comes up later")
    check(p["2026-12-14"]?.status == .removedByYou && p["2026-12-14"]?.action == RuleOccurrence.Action.none, "one you deleted is not put back")
    check(plan(rule, state: state, unreachable: ["2026-12-14"])["2026-12-14"]?.status == .placed, "a calendar that is offline is not a deletion")
    state = RuleState(removed: [day("2026-12-14")])
    check(plan(rule, state: state)["2026-12-14"]?.status == .removedByYou, "nor put back on any later pass")
    check(plan(rule, existing: ["2026-12-14"], state: state)["2026-12-14"]?.status == .placed, "unless it turns out to be there after all")

    var live = rule; live.placement = .live
    p = plan(live, skip: [event("Snow day", "2026-12-09")], existing: ["2026-12-07", "2026-12-14"])
    check(p["2026-12-07"]?.action == .remove && p["2026-12-14"]?.action == RuleOccurrence.Action.none, "a live event is taken back when a reason appears")
    let morning = day("2026-12-07").at(minute: 60, in: ruleZone)
    check(plan(live, skip: [event("Snow day", "2026-12-09")], existing: ["2026-12-07"], at: morning)["2026-12-07"]?.action == RuleOccurrence.Action.none,
          "but not on the day itself")
    live.schedule.weekdays = [3]
    check(plan(live, existing: ["2026-12-07"])["2026-12-07"]?.status == .notScheduled, "a live rule moved to Tuesdays takes its Mondays back")
    other = rule; other.schedule.weekdays = [3]
    check(plan(other, existing: ["2026-12-07"])["2026-12-07"]?.status == .placed, "a fixed one leaves them")

    other = rule; other.skippedDays = [day("2026-12-07"), day("2026-12-14")]
    p = plan(other, existing: ["2026-12-07"])
    check(p["2026-12-07"]?.action == .remove && p["2026-12-14"]?.status == .skippedByYou && p["2026-12-14"]?.action == RuleOccurrence.Action.none,
          "skipping a week by hand removes it, or keeps it from being placed")

    // The day itself, and a night shift
    other = rule; other.leadDays = 0
    check(plan(other, at: morning)["2026-12-07"]?.action == .place, "no lead places it on the day")
    check(plan(rule, at: day("2026-12-07").at(minute: 1100, in: ruleZone))["2026-12-07"] == nil, "a date that is over is not placed")
    let begun = day("2026-12-07").at(minute: 500, in: ruleZone)
    other = rule; other.skippedDays = [day("2026-12-07")]
    check(plan(other, existing: ["2026-12-07"], at: begun)["2026-12-07"]?.action == RuleOccurrence.Action.none, "one that has begun is not removed")
    other = rule; other.startMinute = 22 * 60; other.endMinute = 6 * 60
    let night = plan(other)["2026-12-07"]!
    check(night.end.timeIntervalSince(night.start) == 8 * 3600, "an end before the start is the next morning")

    // A year ahead reaches past the preview, and the clocks change on the way.
    other = rule; other.unless = []; other.leadDays = 120
    p = plan(other)
    check(p["2027-03-15"]?.start == day("2027-03-15").at(minute: 480, in: ruleZone) && p["2027-03-15"]?.action == .place, "eight o'clock after the clocks change")

    // Its own file
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rule-state-\(UUID().uuidString).json")
    check(try! RuleStateStore.load(from: url).isEmpty, "no state file is no state")
    let states = ["r1": RuleState(placed: [day("2026-12-07"): work], removed: [day("2026-12-14")])]
    try! RuleStateStore.save(states, to: url)
    check(try! RuleStateStore.load(from: url) == states, "rule state round-trips")
    check(try! String(contentsOf: url, encoding: .utf8).contains("\"2026-12-07\" : {"), "keyed by date")
    try! Data("{".utf8).write(to: url)
    check((try? RuleStateStore.load(from: url)) == nil, "a damaged state file is an error, not an empty one")
    try? FileManager.default.removeItem(at: url)
}

print("Rules — presets and wording:")
do {
    let cals = [CalendarInfo(title: "Work", account: "A", identifier: "w", writable: true),
                CalendarInfo(title: "US Holidays", account: "B", identifier: "h", writable: false)]
    let made = RulePreset.allCases.map { $0.rule(id: "x", calendars: cals, today: day("2026-12-27"), timeZone: "America/Denver") }
    check(made.allSatisfy { !$0.enabled }, "every preset starts turned off")
    check(made.dropLast().allSatisfy { r in
        var done = r; done.target = CalRef(cals[0])
        if done.conflict.policy == .skip { done.conflict.calendars = [done.target] }
        return r.problem != nil && done.problem == nil
    }, "and needs only a calendar to run")
    check(made[0].unless.first?.calendars.first?.identifier == "h", "a holiday calendar is found for the day off")
    check(RulePreset.dayOff.rule(id: "x", calendars: [], today: day("2026-12-27")).unless.isEmpty, "and not missed when there is none")
    check(made[1].schedule.contains(day("2027-01-01")) && !made[1].schedule.contains(day("2027-01-08")), "every other Friday counts from the coming one")

    check(RuleSummary.when(made[0]) == "Every Monday, 8am–6pm · 3 weeks ahead", "when: \(RuleSummary.when(made[0]))")
    check(RuleSummary.row(made[1]) == "Every other Friday · 3 weeks ahead" && RuleSummary.row(made[3]) == "Mon–Fri · 2 weeks ahead", "the sidebar's line")
    check(RuleSummary.when(made[4]) == "Every Friday, all day · 4 weeks ahead", "all day")
    check(RuleSummary.days(RuleSchedule(kind: .monthly, weekdays: [5], ordinals: [-1])) == "Last Thursday of the month", "monthly")
    check(RuleSummary.unless(made[0]) == "Any all-day event on US Holidays, that week", "unless")
    check(RuleSummary.visibility(made[0]) == "Hidden from mirrors and AskWhen.me", "who sees it")
    check(RuleSummary.advanced(made[0]) == "Placed even if busy · stays once placed · tells you 3 days before", "advanced")

    // A rule that is off shows what it would do, never as if it had done it.
    do {
        var off = mondayRule(); off.enabled = false
        let on = mondayRule()
        let now = day("2026-12-30").at(minute: 600, in: ruleZone)
        func lines(_ r: Rule) -> [String] {
            RulePlanner.plan(r, .init(now: now, deviceZone: ruleZone)).map { RuleSummary.status($0, enabled: r.enabled) { $0.description } }
        }
        check(!lines(off).isEmpty && lines(off).allSatisfy { $0.hasPrefix("Would ") }, "off: every date says would: \(lines(off))")
        check(!lines(on).isEmpty && lines(on).allSatisfy { $0.hasPrefix("Will ") }, "on: every date says will: \(lines(on))")
        check(RuleSummary.ahead(off) == "Preview · next 8 weeks" && RuleSummary.ahead(on) == "What this rule will do · next 8 weeks", "the list's heading")
        check(RuleSummary.preview(on, placed: 0) == nil && RuleSummary.preview(off, placed: 0)?.title == "Nothing is on your calendar yet", "nothing placed yet")
        check(RuleSummary.preview(off, placed: 1)?.detail.hasPrefix("1 event it placed earlier is still there.") == true
              && RuleSummary.preview(off, placed: 2)?.detail.hasPrefix("2 events it placed earlier are still there.") == true, "what it left behind is owned up to")
    }

    // Notices: Monday 25 Jan is placed on 4 Jan, three weeks ahead.
    var r = mondayRule()
    func notices(_ today: String, _ state: RuleState = RuleState()) -> [String] {
        let now = day(today).at(minute: 600, in: ruleZone)
        return RulePlanner.notices(r, RulePlanner.plan(r, .init(now: now, deviceZone: ruleZone)), state: state, now: now).map(\.day.description)
    }
    check(notices("2026-12-31").isEmpty && notices("2027-01-01") == ["2027-01-25"], "three days before it is placed, and not sooner")
    check(notices("2027-01-02", RuleState(noticed: [day("2027-01-25")])).isEmpty, "once")
    r.noticeDays = 0
    check(notices("2027-01-02").isEmpty, "never when turned off")

    var edited = mondayRule()
    edited.leadDays = 7; edited.hideFromMirrors = false; edited.unless = []; edited.name = "Other"
    check(!edited.placesDifferently(from: mondayRule()), "when to place, and who sees it, leave placed events right")
    edited.title = "Away"
    check(edited.placesDifferently(from: mondayRule()), "a new title does not")
}

print("Zero-decision setup:")
do {
    func cal(_ title: String, _ account: String, writable: Bool) -> CalendarInfo {
        CalendarInfo(title: title, account: account, identifier: title, writable: writable)
    }
    let device = [cal("Work", "Exchange", writable: true), cal("Personal", "iCloud", writable: true),
                  cal("Birthdays", "Other", writable: false), cal("US Holidays", "Subscribed", writable: false)]
    var page = RequestPageConfig()
    page.infer(calendars: device, receiver: cal("Personal", "iCloud", writable: true))
    check(page.blocking.map(\.title) == ["Work", "Personal"], "writable calendars block; subscribed and read-only do not")
    check(page.requestCalendar == CalRef(title: "Personal", account: "iCloud", identifier: "Personal"),
          "the calendar new events go to receives, by identifier")
    check(!page.isReady && !page.enabled, "inference turns nothing on and publishes nothing — no name, no slug")

    var chosen = RequestPageConfig(blocking: [CalRef(title: "Work", account: "Exchange")],
                                   requestCalendar: CalRef(title: "Work", account: "Exchange"))
    chosen.infer(calendars: device, receiver: cal("Personal", "iCloud", writable: true))
    check(chosen.blocking.map(\.title) == ["Work"] && chosen.requestCalendar?.title == "Work",
          "an owner who already chose keeps their choices")

    var noDefault = RequestPageConfig()
    noDefault.infer(calendars: device, receiver: cal("US Holidays", "Subscribed", writable: false))
    check(noDefault.requestCalendar?.title == "Work", "a read-only default falls back to the first writable calendar")
    var nothing = RequestPageConfig()
    nothing.infer(calendars: [cal("US Holidays", "Subscribed", writable: false)], receiver: nil)
    check(nothing.blocking.isEmpty && nothing.requestCalendar == nil, "a device with nothing writable infers nothing, and says so on the preview")
}

print("Purge spans:")
do {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), day = 86400.0
    let wide = MirrorEngine.yearSpans(from: t0.addingTimeInterval(-800 * day), to: t0.addingTimeInterval(800 * day))
    check(wide.count == 5, "±800 days is five fetches, none wider than EventKit's four years")
    check(wide.allSatisfy { $0.end.timeIntervalSince($0.start) <= 365 * day }, "each span is at most a year")
    check(wide.first?.start == t0.addingTimeInterval(-800 * day) && wide.last?.end == t0.addingTimeInterval(800 * day),
          "together they cover the whole range")
    check(zip(wide, wide.dropFirst()).allSatisfy { $0.end == $1.start }, "with no gap between them")
    check(MirrorEngine.yearSpans(from: t0, to: t0).isEmpty, "an empty range fetches nothing")
}

print("TokenStore:")
do {
    // slugs() is how a fresh install learns which page its iCloud Keychain
    // holds the key to. The Keychain itself cannot run here; the in-memory
    // store proves the protocol's shape, and the app's resume logic below
    // proves what the app does with an answer.
    let tokens = InMemoryTokenStore()
    check((try? tokens.slugs()) == [], "no tokens, no slugs")
    try? tokens.store("t1", for: "x7f2k9")
    try? tokens.store("t2", for: "a1b2c3")
    check((try? tokens.slugs()) == ["a1b2c3", "x7f2k9"], "slugs() lists every slug with a token, sorted")
    try? tokens.remove(for: "x7f2k9")
    check((try? tokens.slugs()) == ["a1b2c3"], "a removed token's slug is gone")

    // A page carried over through iCloud Keychain: the slug and enabled,
    // nothing local. It must not be ready — publishing it would overwrite
    // the live page with an empty name — and it must still be on, so the
    // queue is collected from the next poll.
    let carried = RequestPageConfig(slug: "x7f2k9", enabled: true)
    check(carried.enabled && !carried.isReady, "a carried-over page is on but not ready to publish")
}

print("A page the service no longer has:")
do {
    let t = FakeTransport()
    let tokens = InMemoryTokenStore()
    final class NoCalendar: CalendarAccess {
        func busyIntervals(in: [CalRef], from: Date, to: Date) -> [BusyInterval] { [] }
        func writeAcceptedEvent(requestID: String, title: String, location: String?, notes: String?,
                                start: Date, end: Date, into ref: CalRef) throws -> String { "e" }
    }
    let coord = RequestPageCoordinator(engine: NoCalendar(),
                                       client: AskwhenClient(baseURL: URL(string: "https://askwhen.test")!, transport: t),
                                       tokens: tokens, busySource: { _, _, _ in [] })
    var page = RequestPageConfig(slug: "gone01", enabled: true, policy: reqPolicy(weekdays: [.wed]),
                                 displayName: "Dana Cho", meetingTitle: "Chat", blocking: [CalRef(title: "Work")],
                                 requestCalendar: CalRef(title: "Work"), lastPublishedFingerprint: "f",
                                 lastPublishedAt: wed, queueETag: "W/\"1\"")
    try! tokens.store("tok_gone", for: "gone01")
    func gone(_ r: Result<some Any, Error>) -> Bool { (r.failure as? RequestPageError) == .pageGone }

    t.answers = [(404, [:], "")]
    check(gone(run { try await coord.collect(page: &page) }), "a 404 on the queue → page gone")
    check((try? tokens.token(for: "gone01")) == "tok_gone" && page.slug == "gone01",
          "and nothing is dropped until the caller forgets it")
    t.answers = [(404, [:], "")]
    page.lastPublishedFingerprint = nil
    check(gone(run { try await coord.publishIfNeeded(page: &page, now: wed) }), "a 404 on publish → page gone")
    t.answers = [(404, [:], "")]
    check(gone(run { try await coord.domains(page: page) }), "a 404 listing domains → page gone, not \"already claimed\"")
    t.answers = [(404, [:], "")]
    check(gone(run { try await coord.claimDomain("dana.askwhen.me", page: page) }), "a 404 on a claim → page gone")
    t.answers = [(409, [:], "that hostname is not available")]
    check((run { try await coord.claimDomain("dana.askwhen.me", page: page) }.failure as? AskwhenError)
          == .rejected("that hostname is not available"), "a name somebody else holds is still a 409, in the service's words")

    // Resolve and release keep their meaning: a 404 there is already done.
    let req = IncomingRequest(id: "r1", slot: Slot(start: mtn(2026, 9, 2, 14), end: mtn(2026, 9, 2, 15)),
                              name: "Ada", email: "ada@example.com", note: nil, holdUntil: wed, personal: false)
    t.answers = [(404, [:], "")]
    check(run { try await coord.decline(req, page: &page) }.failure == nil, "declining something already gone is still success")
    t.answers = [(404, [:], "")]
    check(run { try await coord.releaseDomain("dana.askwhen.me", page: page) }.failure == nil, "so is releasing a hostname already gone")

    let sent = t.calls.count
    try! coord.forget(page: &page)
    check(page.slug.isEmpty && page.lastPublishedFingerprint == nil && page.lastPublishedAt == nil && page.queueETag == nil,
          "forget drops the slug and what was remembered about publishing")
    check((try? tokens.token(for: "gone01")) == nil, "and the key")
    check(page.displayName == "Dana Cho" && page.requestCalendar == CalRef(title: "Work") && page.enabled,
          "and keeps what the owner set up")
    check(t.calls.count == sent, "without a word to the service")
    check(!page.isReady && (try? run { try await coord.collect(page: &page) }.get()) == nil && t.calls.count == sent,
          "after which the page polls nothing")
}

print("RequestPageCoordinator:")
do {
    let t = FakeTransport()
    let tokens = InMemoryTokenStore()
    nonisolated(unsafe) var busy: [BusyInterval] = []
    // Busy intervals come from the closure; this stands in for the calendar.
    // It used to trap on write, on the grounds that every path here stopped
    // before one — which stopped being true when accept gained
    // `overridingConflict`, the one path that writes without re-checking. It
    // records instead, so the write can be asserted rather than assumed.
    final class RecordingCalendar: CalendarAccess {
        var written: [(id: String, title: String)] = []
        func busyIntervals(in: [CalRef], from: Date, to: Date) -> [BusyInterval] { [] }
        func writeAcceptedEvent(requestID: String, title: String, location: String?, notes: String?,
                                start: Date, end: Date, into ref: CalRef) throws -> String {
            written.append((requestID, title))
            return "event-\(requestID)"
        }
    }
    let calendar = RecordingCalendar()
    let coord = RequestPageCoordinator(engine: calendar,
                                       client: AskwhenClient(baseURL: URL(string: "https://askwhen.test")!, transport: t),
                                       tokens: tokens, busySource: { _, _, _ in busy })
    var page = RequestPageConfig(enabled: true, policy: reqPolicy(weekdays: [.wed]), displayName: "Matt Baylor",
                                 meetingTitle: "Chat", blocking: [CalRef(title: "Work")],
                                 requestCalendar: CalRef(title: "Requests"))

    check((try? run { try await coord.publishIfNeeded(page: &page, now: wed) }.get()) == .notReady,
          "no slug → not ready, and nothing was sent (\(t.calls.count) calls)")
    // Opt-in is structural: a page that has everything but the owner's yes
    // makes no request — not a publish, not a poll.
    var off = page; off.slug = "x7f2k9"; off.enabled = false
    try! tokens.store("tok_off", for: "x7f2k9")
    check((try? run { try await coord.publishIfNeeded(page: &off, now: wed) }.get()) == .notReady
          && (try? run { try await coord.collect(page: &off) }.get()) == nil && t.calls.isEmpty,
          "a page that is not turned on sends nothing, even with a slug and a token (\(t.calls.count) calls)")
    try! tokens.remove(for: "x7f2k9")

    t.answers = [(201, [:], #"{"slug":"x7f2k9","write_token":"tok_123"}"#)]
    _ = try! run { try await coord.create(page: &page, proof: .subscription("eyJ.signed.byApple")) }.get()
    check(page.slug == "x7f2k9" && (try? tokens.token(for: "x7f2k9")) == "tok_123", "create sets the slug and stores the token")

    t.answers = [(204, ["ETag": "\"a\""], "")]
    let first = try! run { try await coord.publishIfNeeded(page: &page, now: wed) }.get()
    if case .published(let n, let why) = first { check(n > 0 && why == .firstPublish, "first cycle publishes (\(n) slots)") }
    else { check(false, "first cycle should publish, got \(first)") }
    check(page.lastPublishedFingerprint != nil && page.lastPublishedAt == wed, "and records what it sent")
    check(t.calls.last?.method == "PUT", "as a PUT")
    let sent = try! JSONDecoder().decode(PolicyDump.self, from: t.calls.last!.body!)
    check(sent.meeting.minutes == 60 && sent.display.name == "Matt Baylor", "of a schema-shaped dump")

    let calls = t.calls.count
    check((try? run { try await coord.publishIfNeeded(page: &page, now: wed.addingTimeInterval(300)) }.get()) == .unchanged
          && t.calls.count == calls, "five minutes later, same offers → nothing sent")

    busy = [BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))]
    t.answers = [(204, ["ETag": "\"b\""], "")]
    let second = try! run { try await coord.publishIfNeeded(page: &page, now: wed.addingTimeInterval(600)) }.get()
    if case .published(_, let why) = second { check(why == .offersChanged, "a meeting landing → republished for changed offers") }
    else { check(false, "expected a publish, got \(second)") }

    t.answers = [(200, ["ETag": "W/\"1\""],
                  #"{"requests":[{"id":"r1","slot_start":"2026-09-02T16:00:00Z","slot_end":"2026-09-02T17:00:00Z","name":"Ada","email":"ada@example.com","hold_until":"2026-09-03T00:00:00Z"}]}"#)]
    let q = try! run { try await coord.collect(page: &page) }.get()
    check(q?.count == 1 && page.queueETag == "W/\"1\"", "collect returns the queue and keeps the ETag")
    t.answers = [(304, [:], "")]
    check((try? run { try await coord.collect(page: &page) }.get()) == nil, "an idle poll returns nil")
    check(t.calls.last?.headers["If-None-Match"] == "W/\"1\"", "and sent the ETag")

    // 16:00Z is 10:00 Denver — where the meeting now is. Accept must refuse
    // before writing anything or telling the service.
    let req = q![0]
    let before = t.calls.count
    let verdict = try! run { try await coord.accept(req, page: &page, now: mtn(2026, 9, 2, 6)) }.get()
    if case .conflict(let alts) = verdict { check(!alts.isEmpty, "accept re-checks the calendar and reports the conflict with alternatives") }
    else { check(false, "expected conflict, got \(verdict)") }
    check(t.calls.count == before, "and made no call to the service")

    // Accept anyway: the owner has seen the clash on the conflict sheet and
    // said to write it regardless. The re-check is skipped, the event is
    // written, and the service is told — the path the sheet's last button
    // takes, and the only caller allowed to set this.
    t.answers = [(204, [:], "")]
    let forced = try! run {
        try await coord.accept(req, page: &page, overridingConflict: true)
    }.get()
    if case .accepted = forced {
        check(true, "accept overriding a conflict writes and resolves rather than reporting the clash again")
    } else {
        check(false, "expected accepted when overriding, got \(forced)")
    }
    check(t.calls.last?.path == "/v1/requests/r1/resolve", "and it tells the service, so the .ics is sent")
    check(calendar.written.count == 1 && calendar.written.first?.title == "Chat",
          "the event written carries the owner's title, never the requester's words")

    t.answers = [(204, [:], "")]
    _ = try! run { try await coord.decline(req, page: &page) }.get()
    check(t.calls.last?.path == "/v1/requests/r1/resolve" && page.queueETag == nil,
          "decline resolves and drops the queue ETag so the next poll is not a 304")
    t.answers = [(404, [:], "")]
    check((try? run { try await coord.decline(req, page: &page) }.get()) != nil, "declining something already gone is not an error")

    try! tokens.remove(for: "x7f2k9")
    check((run { try await coord.collect(page: &page) }.failure as? RequestPageError) == .noToken,
          "a page whose token is gone says so rather than 404-looping")

    // A hostname as typed is not a hostname as DNS holds it. Each of these
    // would otherwise claim a name that can never verify, and the owner would
    // be left staring at a CNAME they had set correctly.
    check(RequestPageCoordinator.normalize("  Ask.Example.COM ") == "ask.example.com",
          "a hostname is trimmed and case-folded")
    check(RequestPageCoordinator.normalize("https://ask.example.com/") == "ask.example.com",
          "a pasted URL is reduced to its host")
    check(RequestPageCoordinator.normalize("ask.example.com.") == "ask.example.com",
          "a fully-qualified trailing dot is dropped")
    check(RequestPageCoordinator.normalize("ask.example.com") == "ask.example.com",
          "and an already-clean hostname is left alone")

    // Personal links (decisions.md, "Personal links, accepted at send time").
    // Minting publishes first — the link carries a fresh publish of the
    // moment it was sent — then POSTs, and the answer is the URL that goes
    // after the times in "Send times".
    try! tokens.store("tok_123", for: "x7f2k9")
    busy = [BusyInterval(start: mtn(2026, 9, 2, 13), end: mtn(2026, 9, 2, 14))]   // offers changed → a publish
    t.answers = [(204, ["ETag": "\"c\""], ""),
                 (201, [:], #"{"code":"abcdefghij12","url":"https://askwhen.me/abcdefghij12","expires_at":"2026-09-09T12:00:00Z"}"#)]
    let minted = try! run { try await coord.mintLink(page: &page, now: wed.addingTimeInterval(900)) }.get()
    check(minted.code == "abcdefghij12" && minted.display == "askwhen.me/abcdefghij12",
          "mintLink returns the code and the address without its scheme")
    check(t.calls[t.calls.count - 2].method == "PUT" && t.calls.last?.method == "POST"
          && t.calls.last?.path == "/v1/pages/x7f2k9/links",
          "mintLink publishes first, then POSTs /v1/pages/{slug}/links")

    // A personal request collected: flagged by the service, accepted without
    // a tap when the slot is clear — same re-check, same write, same resolve.
    t.answers = [(200, ["ETag": "W/\"2\""],
                  #"{"requests":[{"id":"r2","slot_start":"2026-09-02T20:00:00Z","slot_end":"2026-09-02T21:00:00Z","name":"Ben","email":"ben@example.com","hold_until":"2026-09-03T00:00:00Z","personal":true}]}"#)]
    let pq = try! run { try await coord.collect(page: &page) }.get()
    check(pq?.first?.personal == true, "a request through a personal link is flagged in the queue")
    let plain = IncomingRequest(id: "r3", slot: pq![0].slot, name: "C", email: "c@example.com", note: nil, holdUntil: Date())
    check(plain.personal == false, "and a request without the flag is not")
    let writtenBefore = calendar.written.count
    t.answers = [(204, [:], "")]
    let auto = try! run { try await coord.acceptIfClear(pq![0], page: &page, now: mtn(2026, 9, 2, 6)) }.get()
    if case .accepted = auto { check(true, "a clear slot is accepted with nobody tapping") }
    else { check(false, "expected accepted, got \(auto)") }
    check(calendar.written.count == writtenBefore + 1 && t.calls.last?.path == "/v1/requests/r2/resolve",
          "the event is written and the service told, so the .ics goes")

    // 16:00Z is 10:00 Denver, where the seeded meeting is: a personal request
    // on a taken slot is a conflict for the sheet, exactly like a public one.
    let clash = IncomingRequest(id: "r4", slot: Slot(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11)),
                                name: "D", email: "d@example.com", note: nil, holdUntil: Date(), personal: true)
    busy = [BusyInterval(start: mtn(2026, 9, 2, 10), end: mtn(2026, 9, 2, 11))]
    let callsBefore = t.calls.count
    let held = try! run { try await coord.acceptIfClear(clash, page: &page, now: mtn(2026, 9, 2, 6)) }.get()
    if case .conflict = held { check(true, "a personal request on a taken slot falls back to the conflict sheet") }
    else { check(false, "expected conflict, got \(held)") }
    check(t.calls.count == callsBefore && calendar.written.count == writtenBefore + 1,
          "and neither writes nor tells the service")

    t.answers = [(404, [:], "")]
    _ = try! run { try await coord.delete(page: &page) }.get()
    check(page.slug.isEmpty && (try? tokens.token(for: "x7f2k9")) == nil, "delete forgets slug and token, even on a 404")

    // Reconnect. The Keychain outlives the page, so a key has to be asked
    // about before a fresh install carries on with it.
    try! tokens.store("tok_live", for: "live01")
    t.answers = [(200, [:], #"{"requests":[]}"#)]
    let live = try! run { try await coord.keyStillOpensPage(slug: "live01") }.get()
    check(live && t.calls.last?.path == "/v1/pages/live01/queue"
          && t.calls.last?.headers["Authorization"] == "Bearer tok_live",
          "a key whose page answers is kept, asked with that key")
    check((try? tokens.token(for: "live01")) == "tok_live", "and stays in the Keychain")

    t.answers = [(404, [:], "")]
    let dead = try! run { try await coord.keyStillOpensPage(slug: "live01") }.get()
    check(!dead && (try? tokens.token(for: "live01")) == nil, "a 404 forgets the key, so Reconnect stops being offered")

    try! tokens.store("tok_maybe", for: "maybe1")
    t.answers = [(503, [:], "")]
    let down = run { try await coord.keyStillOpensPage(slug: "maybe1") }
    if case .failure = down { check(true, "the service down is not evidence: it throws") }
    else { check(false, "expected a throw, got \(down)") }
    check((try? tokens.token(for: "maybe1")) == "tok_maybe", "and the key is left where it was")
}


print("Free Request Page:")
do {
    let t = FakeTransport()
    let c = AskwhenClient(baseURL: URL(string: "https://askwhen.test")!, transport: t)

    t.answers = [(201, [:], #"{"slug":"fr33pg01","write_token":"tok_free"}"#)]
    let created = try! run { try await c.createPage(.app("eyJ.app.byApple"), display: .init(name: "M", tz: "UTC")) }.get()
    let body = String(decoding: t.calls[0].body!, as: UTF8.self)
    check(created.slug == "fr33pg01", "a free page is created like any other")
    check(body.contains(#""app_transaction":"eyJ.app.byApple"#) && !body.contains(#""transaction""#),
          "with the app transaction and no subscription transaction")

    t.answers = [(204, [:], "")]
    _ = try! run { try await c.upgradePage(slug: "fr33pg01", token: "tok_free", transaction: "eyJ.sub") }.get()
    check(t.calls[1].method == "PUT" && t.calls[1].path == "/v1/pages/fr33pg01/entitlement"
          && t.calls[1].headers["Authorization"] == "Bearer tok_free",
          "upgrade is PUT /v1/pages/{slug}/entitlement with the bearer")
    check(String(decoding: t.calls[1].body!, as: UTF8.self).contains(#""transaction":"eyJ.sub"#),
          "and carries the new subscription's transaction")

    let fake = FakeSubscriptions()
    check((try? run { try await fake.appTransaction() }.get()) == "fake.app.jws", "the fake hands over an app transaction")
    fake.appTransactionToReturn = nil
    check(run { try await fake.appTransaction() }.failure != nil,
          "and refuses like StoreKit when there is none (a build not from the App Store)")
}

print("Subscriptions:")
do {
    // The tier table, the service's tier.go and App Store Connect must agree.
    // AskWhen.storekit is what Xcode synced from ASC on 15 Sept, so it is the
    // one of the three that Apple wrote.
    let url = URL(fileURLWithPath: "AskWhen.storekit")
    if let data = try? Data(contentsOf: url),
       let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let groups = doc["subscriptionGroups"] as? [[String: Any]],
       let subs = groups.first?["subscriptions"] as? [[String: Any]] {
        // The manage sheet is opened on this group. A wrong ID does not fail
        // loudly — StoreKit just shows every subscription the customer has, or
        // nothing — so it is pinned to the file ASC synced, like the products.
        let groupID = groups.first?["id"] as? String
        check(groupID == AskWhenTier.subscriptionGroupID,
              "AskWhenTier.subscriptionGroupID (\(AskWhenTier.subscriptionGroupID)) is the group in AskWhen.storekit (\(groupID ?? "none"))")
        let ids = Set(subs.compactMap { $0["productID"] as? String })
        check(ids == Set(AskWhenTier.allCases.map(\.rawValue)),
              "AskWhenTier's product ids are exactly the ones App Store Connect has: \(ids.sorted())")
        check(groups.first?["name"] as? String == "AskWhen.me", "the group is named AskWhen.me")
        for sub in subs {
            guard let id = sub["productID"] as? String, let tier = AskWhenTier(rawValue: id) else { continue }
            let hasIntro = sub["introductoryOffer"] != nil && !(sub["introductoryOffer"] is NSNull)
            check(hasIntro == tier.hasTrial, "\(id): trial in ASC (\(hasIntro)) matches the Kit (\(tier.hasTrial))")
            check(sub["recurringSubscriptionPeriod"] as? String == "P1Y", "\(id) is annual")
        }
        let prices = Dictionary(uniqueKeysWithValues: subs.compactMap { s -> (String, String)? in
            guard let id = s["productID"] as? String, let p = s["displayPrice"] as? String else { return nil }
            return (id, p)
        })
        check(prices[AskWhenTier.subdomain.rawValue] == "19.99" && prices[AskWhenTier.domain.rawValue] == "34.99",
              "prices are the decided $20 / $35 (26 Oct 2026): \(prices)")
    } else {
        check(false, "AskWhen.storekit is present beside Package.swift and parses (run cmk-check from apple/)")
    }

    // What each tier buys, as tier.go has it.
    // The free page is not a tier: no App Store product carries it.
    check(AskWhenTier(rawValue: "me.askwhen.page.annual") == nil, "the retired Page product is not a tier")
    check(AskWhenTier.subdomain.pages == 5 && AskWhenTier.domain.pages == 5, "pages per paid tier: 5 / 5")
    check(AskWhenTier.subdomain.includesSubdomain && AskWhenTier.domain.includesSubdomain, "subdomains on both paid tiers")
    check(!AskWhenTier.subdomain.includesCustomDomain && AskWhenTier.domain.includesCustomDomain, "custom domains at $35 only")
    check(AskWhenTier.subdomain.rank < AskWhenTier.domain.rank, "ranked Subdomain < Domain")

    // The fake, which is what the UI is built against.
    let fake = FakeSubscriptions()
    check(fake.offersFetched == 0, "nothing is fetched until asked — opt-in")
    let offers = try! run { try await fake.offers() }.get()
    check(offers.map(\.tier) == [.subdomain, .domain] && offers.allSatisfy { $0.trial == nil },
          "offers carry Apple's price and no trial")
    check((run { await fake.current() }.value) == SubscriptionState.none, "nothing owned to start")
    let bought = try! run { try await fake.purchase(.subdomain) }.get()
    if case .purchased(let st) = bought, case .active(let tier, _, let jws) = st {
        check(tier == .subdomain && jws.hasPrefix("fake.jws."), "purchase → active with a transaction to hand to create")
    } else { check(false, "purchase did not yield an active state: \(bought)") }
    check((run { await fake.current() }.value)?.isActive == true, "current reflects the purchase")

    // Apple later says it expired; whoever is listening hears it.
    let stream = fake.updates()
    fake.set(.expired(tier: .subdomain, at: Date()))
    let heard = run { await stream.first(where: { _ in true }) }.value
    if case .expired(let tier, _)? = heard { check(tier == .subdomain, "updates stream delivers Apple's later word") }
    else { check(false, "updates stream heard \(String(describing: heard))") }
    check((run { await fake.current() }.value)?.isActive == false, "and current agrees")
    check(SubscriptionState.revoked(tier: .domain).tier == .domain && !SubscriptionState.revoked(tier: .domain).isActive, "revoked is not active")
}

extension Result { var failure: Failure? { if case .failure(let e) = self { return e }; return nil } }
extension Result { var value: Success? { if case .success(let v) = self { return v }; return nil } }

syncChecks()

print(failures == 0 ? "\nALL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
