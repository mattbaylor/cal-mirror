import Foundation
import CalMirrorKit

/// A device with its own calendars, talking to a cloud that is a dictionary.
private struct Device {
    var config = Config()
    var ruleStates: [String: RuleState] = [:]
    var state: SyncState
    var calendars: [CalendarInfo]
    var sweeps: [Rule] = []

    init(_ id: String, _ calendars: [CalendarInfo], _ config: Config = Config()) {
        state = SyncState(device: id)
        self.calendars = calendars
        self.config = config
    }

    /// Returns how many keys it wrote.
    @discardableResult
    mutating func sync(_ cloud: inout [String: Data], at seconds: Double) -> Int {
        let out = SyncMerge.merge(config: config, ruleStates: ruleStates, state: state, remote: cloud,
                                  calendars: calendars, now: Date(timeIntervalSince1970: seconds))
        config = out.config; ruleStates = out.ruleStates; state = out.state; sweeps = out.sweeps
        cloud.merge(out.writes) { _, new in new }
        return out.writes.count
    }

    func mirror(_ id: String) -> Mirror? { config.mirrors.first { $0.id == id } }

    func record(_ platform: DeviceRecord.Platform, registered: Double, seen: Double) -> DeviceRecord {
        DeviceRecord(id: state.device, name: state.device, platform: platform,
                     registered: Date(timeIntervalSince1970: registered), lastSeen: Date(timeIntervalSince1970: seen),
                     calendars: state.names.published(calendars, config: config))
    }
}

func syncChecks() {
    func cal(_ title: String, _ account: String, _ id: String) -> CalendarInfo {
        CalendarInfo(title: title, account: account, identifier: id, writable: true)
    }
    // One Google account, named differently by each device, and a work account
    // that only the Mac has. The phone has a "Calendar" of its own.
    let macWork = cal("Calendar", "Exchange", "M-work"), macHome = cal("Home", "iCloud", "M-home"), macTeam = cal("Team", "me@example.com", "M-team")
    let phoneOther = cal("Calendar", "iCloud", "P-other"), phoneHome = cal("Home", "iCloud", "P-home"), phoneTeam = cal("Team", "Gmail", "P-team")
    let macCals = [macWork, macHome, macTeam], phoneCals = [phoneOther, phoneHome, phoneTeam]
    func mirror(_ id: String, _ from: CalendarInfo, _ to: CalendarInfo) -> Mirror {
        Mirror(id: id, name: id, source: CalRef(from), dest: CalRef(to))
    }
    let t0 = 1_800_000_000.0

    print("What the first launch says:")
    do {
        var cloud: [String: Data] = [:]
        var mac = Device("mac-1", macCals, Config(mirrors: [mirror("work", macWork, macHome), mirror("m2", macTeam, macHome)]))
        mac.sync(&cloud, at: t0)
        var phone = Device("ios-1", phoneCals, Config(mirrors: [mirror("p2", phoneTeam, phoneHome)]))
        // The same account by the same name on both, so that the pair matches.
        phone.calendars[2] = cal("Team", "me@example.com", "P-team")
        phone.config.mirrors[0].source = CalRef(phone.calendars[2])
        let before = phone
        phone.sync(&cloud, at: t0 + 10)
        let news = SyncNews(before: before.config, state: before.state, after: phone.config, state: phone.state)
        check(news?.mirrors == 1 && news?.merged == 1 && news?.rules == 0, "one came, one was on both: \(String(describing: news))")
        check(news?.text(others: ["Alex’s MacBook Pro"], writer: "Alex’s MacBook Pro")
              == "1 mirror came from Alex’s MacBook Pro. 1 mirror was the same on both and is now one. Alex’s MacBook Pro does the writing.",
              "in words: \(news?.text(others: ["Alex’s MacBook Pro"], writer: "Alex’s MacBook Pro") ?? "nil")")
        let after = phone
        phone.sync(&cloud, at: t0 + 20)
        check(SyncNews(before: after.config, state: after.state, after: phone.config, state: phone.state) == nil, "and nothing the next time")

        let record = phone.record(.iPhone, registered: t0, seen: t0)
        check(Runner.coverage(record, config: phone.config, names: phone.state.names) == "Has 2 of the 3 calendars in use", "what a phone without the work account can do")
        check(Runner.coverage(mac.record(.mac, registered: t0, seen: t0), config: mac.config, names: mac.state.names) == nil, "a device with every calendar needs no remark")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cmk-sync-state-\(UUID().uuidString).json")
        try? phone.state.save(to: url)
        check(SyncState.load(from: url) == phone.state, "what a device remembers survives a restart")
        try? FileManager.default.removeItem(at: url)
        check(SyncState.load(from: url) == nil, "and none is none")
    }

    print("iCloud sync, two devices:")
    do {
        var cloud: [String: Data] = [:]
        var mac = Device("mac-1", macCals, Config(mirrors: [mirror("work", macWork, macHome), mirror("team", macTeam, macHome)]))
        var phone = Device("ios-1", phoneCals)
        mac.config.intervalSeconds = 1800
        phone.config.intervalSeconds = 900
        let before = mac.config
        mac.sync(&cloud, at: t0)
        check(mac.config == before, "joining an empty iCloud changes nothing here")
        check(cloud.keys.sorted() == ["mirror.team", "mirror.work", "settings"], "and uploads each item under its own key")
        check(!cloud.values.contains { String(decoding: $0, as: UTF8.self).contains("M-") }, "no calendar identifier leaves the device")
        check(mac.sync(&cloud, at: t0 + 1) == 0, "a second pass writes nothing")

        phone.sync(&cloud, at: t0 + 10)
        check(phone.config.mirrors.map(\.id).sorted() == ["team", "work"], "a new device gets every mirror")
        check(phone.config.intervalSeconds == 900, "and keeps its own interval")
        check(phone.mirror("work")?.dest.identifier == "P-home", "a calendar in the same account is found")
        check(phone.mirror("work")?.source.identifier == nil, "another calendar that only shares the title is not taken for it")
        check(phone.mirror("team")?.source.identifier == nil, "nor is one whose account goes by another name")
        check(phone.sync(&cloud, at: t0 + 11) == 0 && mac.sync(&cloud, at: t0 + 12) == 0, "and nobody writes anything back")

        // The owner says which calendar it is.
        phone.state.link(phone.mirror("team")!.source, to: phoneTeam)
        check(phone.sync(&cloud, at: t0 + 20) == 0, "linking a calendar is not an edit")
        check(phone.mirror("team")?.source == CalRef(phoneTeam), "and finds it from then on")
        check(mac.sync(&cloud, at: t0 + 21) == 0 && mac.config == before, "the Mac's names stay the Mac's")

        // Edits both ways.
        phone.config.mirrors[phone.config.mirrors.firstIndex { $0.id == "team" }!].name = "Team!"
        check(phone.sync(&cloud, at: t0 + 30) == 1, "an edit writes one key")
        mac.sync(&cloud, at: t0 + 31)
        check(mac.mirror("team")?.name == "Team!" && mac.mirror("team")?.source == CalRef(macTeam), "and arrives, with this device's calendar")
        mac.config.mirrors[0].name = "A"
        phone.config.mirrors[phone.config.mirrors.firstIndex { $0.id == "team" }!].name = "B"
        mac.sync(&cloud, at: t0 + 40); phone.sync(&cloud, at: t0 + 40); mac.sync(&cloud, at: t0 + 41)
        check(mac.mirror("work")?.name == "A" && mac.mirror("team")?.name == "B"
              && phone.mirror("work")?.name == "A" && phone.mirror("team")?.name == "B", "edits to two mirrors at once both survive")

        // Same mirror, one device out of reach.
        let offline = cloud
        var stale = offline
        mac.config.mirrors[0].name = "from the Mac"
        mac.sync(&cloud, at: t0 + 50)
        phone.config.mirrors[phone.config.mirrors.firstIndex { $0.id == "work" }!].name = "from the phone"
        phone.sync(&stale, at: t0 + 60)
        phone.sync(&cloud, at: t0 + 70); mac.sync(&cloud, at: t0 + 71)
        check(mac.mirror("work")?.name == "from the phone" && phone.mirror("work")?.name == "from the phone", "two edits to one mirror: the later one stands, on both")

        // A clock that is behind.
        mac.config.mirrors[0].name = "slow clock"
        mac.sync(&cloud, at: t0 - 5000); phone.sync(&cloud, at: t0 + 80)
        check(phone.mirror("work")?.name == "slow clock", "an edit counts as later than what it edited, whatever the clock says")

        // Rename.
        let renamed = cal("Household", "iCloud", "M-home")
        mac.calendars = [macWork, renamed, macTeam]
        mac.sync(&cloud, at: t0 + 90); phone.sync(&cloud, at: t0 + 91)
        check(phone.mirror("work")?.dest.identifier == nil, "a renamed calendar is missing on a device that has not heard")
        phone.calendars = [phoneOther, cal("Household", "iCloud", "P-home"), phoneTeam]
        phone.sync(&cloud, at: t0 + 92)
        check(phone.mirror("work")?.dest.identifier == "P-home", "and found once it has")
        check(mac.sync(&cloud, at: t0 + 93) == 0 && phone.sync(&cloud, at: t0 + 94) == 0, "with nothing left to say")
        mac.calendars = [macWork, renamed, cal("Team", "Work Google", "M-team")]
        check(mac.sync(&cloud, at: t0 + 95) == 0, "renaming an account stays on its device")
        mac.calendars = [macWork, renamed, cal("Team", "Work Google", "M-team-2")]
        check(mac.sync(&cloud, at: t0 + 96) == 0 && mac.mirror("team")?.source.identifier == "M-team-2", "as does a new identifier for the same calendar")

        // Deleting.
        phone.config.mirrors.removeAll { $0.id == "team" }
        phone.sync(&cloud, at: t0 + 100)
        check(phone.mirror("team") != nil, "a mirror that is merely missing comes back")
        phone.config.mirrors.removeAll { $0.id == "team" }
        phone.state.delete(.mirror("team"), now: Date(timeIntervalSince1970: t0 + 110))
        phone.sync(&cloud, at: t0 + 110); mac.sync(&cloud, at: t0 + 111)
        check(phone.mirror("team") == nil && mac.mirror("team") == nil, "one that was deleted goes everywhere")
        phone.sync(&cloud, at: t0 + 112)
        check(phone.mirror("team") == nil && cloud["mirror.team"] != nil, "and stays gone")
        var empty = mac
        empty.config = Config()
        empty.sync(&cloud, at: t0 + 120)
        check(empty.config.mirrors.map(\.id) == ["work"], "a config that could not be read is restored, not taken for deletions")

        // Pausing is for every device.
        mac.config.paused = true
        mac.sync(&cloud, at: t0 + 130); phone.sync(&cloud, at: t0 + 131)
        check(phone.config.paused, "pausing one pauses all")

        // iCloud can drop what is written before its first download.
        cloud["mirror.work"] = nil
        check(mac.sync(&cloud, at: t0 + 140) == 1 && cloud["mirror.work"] != nil, "what iCloud lost is uploaded again")

        // Not ours to touch.
        let future = Data(#"{"v":2,"at":1,"by":"mac-9","item":"{}"}"#.utf8)
        cloud["mirror.work"] = future
        mac.config.mirrors[0].name = "mine"
        mac.sync(&cloud, at: t0 + 150)
        check(cloud["mirror.work"] == future && mac.mirror("work")?.name == "mine", "a newer app's record is neither read nor overwritten")
        cloud["mirror.work"] = Data("junk".utf8)
        mac.sync(&cloud, at: t0 + 151)
        check(mac.mirror("work") != nil, "nor does a damaged one delete anything")
    }

    print("iCloud sync, joining with a setup on each device:")
    do {
        // Set up by hand on both, with the filters left alone.
        var cloud: [String: Data] = [:]
        var mac = Device("mac-1", macCals, Config(mirrors: [mirror("z-mac", macTeam, macHome), mirror("work", macWork, macHome)]))
        let google = cal("Team", "me@example.com", "P-team")
        var phone = Device("ios-1", [phoneOther, phoneHome, google], Config(paused: true, mirrors: [mirror("a-phone", google, phoneHome), mirror("own", phoneOther, phoneHome)]))
        mac.config.mirrors[0].enabled = false
        phone.sync(&cloud, at: t0); mac.sync(&cloud, at: t0 + 10); phone.sync(&cloud, at: t0 + 20); mac.sync(&cloud, at: t0 + 30)
        check(mac.config.mirrors.map(\.id).sorted() == ["own", "work", "z-mac"]
              && phone.config.mirrors.map(\.id).sorted() == ["own", "work", "z-mac"], "the same mirror on both becomes one, the Mac's; the rest are kept")
        check(mac.state.retired == ["a-phone": "z-mac"] && phone.state.retired == ["a-phone": "z-mac"], "and its copies have a new owner")
        check(mac.mirror("z-mac")?.enabled == true && phone.mirror("z-mac")?.enabled == true, "on, because one of them was")
        check(!mac.config.paused && !phone.config.paused, "a paused phone does not pause the Mac")

        // Both upload before either has read the other.
        var a = Device("mac-1", macCals, Config(mirrors: [mirror("m", macWork, macHome)])), b = Device("ios-1", macCals, Config(mirrors: [mirror("p", macWork, macHome)]))
        var c1: [String: Data] = [:], c2: [String: Data] = [:]
        a.sync(&c1, at: t0); b.sync(&c2, at: t0)
        var both = c1.merging(c2) { mac, _ in mac }
        b.sync(&both, at: t0 + 5); a.sync(&both, at: t0 + 6); b.sync(&both, at: t0 + 7)
        check(a.config.mirrors.map(\.id) == ["m"] && b.config.mirrors.map(\.id) == ["m"], "also when both arrive at once")

        // Later on, a second mirror of one pair is on purpose.
        var second = mirror("m2", macWork, macHome)
        second.filters = EventFilters(allDay: true)
        b.config.mirrors.append(second)
        b.sync(&both, at: t0 + 2 * 86400); a.sync(&both, at: t0 + 2 * 86400 + 1)
        check(a.config.mirrors.count == 2, "a second mirror of the same pair, made later, is left alone")

        // An iPhone taken out of the box.
        var pausedMac = Device("mac-1", macCals, Config(paused: true, mirrors: [mirror("m", macWork, macHome)]))
        var fresh = Device("ios-2", phoneCals)
        var c3: [String: Data] = [:]
        pausedMac.sync(&c3, at: t0); fresh.sync(&c3, at: t0 + 1); pausedMac.sync(&c3, at: t0 + 2)
        check(pausedMac.config.paused && fresh.config.paused, "a new device does not resume a paused Mac")

        // The Request Page.
        func page(_ slug: String, _ c: CalendarInfo) -> RequestPageConfig {
            RequestPageConfig(slug: slug, enabled: !slug.isEmpty, displayName: "Me", blocking: [CalRef(c)], requestCalendar: CalRef(c),
                              lastPublishedFingerprint: "f", lastPublishedAt: Date(timeIntervalSince1970: t0), queueETag: "e")
        }
        var half = Device("ios-1", phoneCals, Config(requestPage: page("", phoneHome)))
        var live = Device("mac-1", macCals, Config(requestPage: page("abc", macHome)))
        var c4: [String: Data] = [:]
        half.sync(&c4, at: t0); live.sync(&c4, at: t0 + 1); half.sync(&c4, at: t0 + 2); live.sync(&c4, at: t0 + 3)
        check(live.config.requestPage == page("abc", macHome), "a page started on the phone does not replace the live one")
        check(half.config.requestPage?.slug == "abc" && half.config.requestPage?.requestCalendar == CalRef(phoneHome), "which arrives on the phone")
        check(half.config.requestPage?.lastPublishedFingerprint == nil && half.config.requestPage?.queueETag == nil,
              "without what the Mac last sent and heard")
    }

    print("iCloud sync, rules:")
    do {
        var cloud: [String: Data] = [:]
        let day = CalendarDay(year: 2027, month: 2, day: 1)!
        var off = Rule(id: "off", name: "Mondays off", schedule: RuleSchedule(weekdays: [2]), target: CalRef(macWork), title: "Out")
        off.unless = [SkipCondition(calendars: [CalRef(macHome)], match: .allDay, scope: .sameWeek)]
        var mac = Device("mac-1", macCals, Config(rules: [off]))
        mac.ruleStates = ["off": RuleState(placed: [day: CalRef(macWork)], removed: [day + 7, day + 14, day + 21], noticed: [day + 28, day + 35])]
        var phone = Device("ios-1", phoneCals)
        mac.sync(&cloud, at: t0); phone.sync(&cloud, at: t0 + 1)
        check(phone.config.rules.first?.name == "Mondays off" && phone.ruleStates["off"]?.removed == [day + 7, day + 14, day + 21],
              "a rule arrives with what it has placed and what was deleted")
        check(mac.sync(&cloud, at: t0 + 2) == 0 && phone.sync(&cloud, at: t0 + 3) == 0, "and is not sent back and forth")
        phone.config.rules[0].skippedDays = [day + 42]
        phone.sync(&cloud, at: t0 + 10); mac.sync(&cloud, at: t0 + 11)
        check(mac.config.rules[0].skippedDays == [day + 42] && mac.config.rules[0].target == CalRef(macWork), "a date skipped on the phone is skipped on the Mac")

        // Deleted on the phone, which cannot reach the events.
        let gone = phone.config.rules[0]
        phone.state.deleteAndSweep(gone, now: Date(timeIntervalSince1970: t0 + 20))
        phone.config.rules = []
        phone.sync(&cloud, at: t0 + 20); mac.sync(&cloud, at: t0 + 21)
        check(phone.config.rules.isEmpty && mac.config.rules.isEmpty, "a rule deleted on the phone is deleted on the Mac")
        check(mac.sweeps.map(\.id) == ["off"] && mac.sweeps.first?.target == CalRef(macWork) && mac.ruleStates["off"] != nil,
              "which is told to take its events out, and still knows where they are")
        mac.state.swept("off", now: Date(timeIntervalSince1970: t0 + 30))
        mac.ruleStates["off"] = nil
        mac.sync(&cloud, at: t0 + 30); phone.sync(&cloud, at: t0 + 31)
        check(mac.sweeps.isEmpty && phone.sweeps.isEmpty && phone.ruleStates.isEmpty, "once")
    }

    print("Which device writes:")
    do {
        var cloud: [String: Data] = [:]
        var mac = Device("mac-1", macCals, Config(mirrors: [mirror("work", macWork, macHome), mirror("home", macHome, macTeam)]))
        var phone = Device("ios-1", phoneCals)
        mac.sync(&cloud, at: t0); phone.sync(&cloud, at: t0)
        phone.state.link(phone.mirror("home")!.dest, to: phoneTeam)
        phone.sync(&cloud, at: t0)
        phone.config.mirrors.append(mirror("own", phoneOther, phoneHome))
        phone.sync(&cloud, at: t0); mac.sync(&cloud, at: t0)
        // The phone has been syncing longer, and is a phone.
        let p = phone.record(.iPhone, registered: 1, seen: t0)
        func duties(on d: Device, _ devices: [DeviceRecord], writer: String? = nil, after: Double = 0) -> Runner.Duties {
            Runner.duties(d.config, names: d.state.names, devices: devices, writer: writer, now: Date(timeIntervalSince1970: t0 + after))
        }
        let m = mac.record(.mac, registered: 2, seen: t0)
        let normal = duties(on: mac, [p, m])
        check(normal.mirrors(of: "mac-1") == ["work", "home"], "the Mac writes what it can")
        check(normal.mirrors(of: "ios-1") == ["own"], "a mirror whose calendar only the phone has is the phone's")
        check(duties(on: phone, [m, p]) == normal, "and the phone comes to the same answer")
        var later = p
        later.lastSeen += 3 * 3_600_000
        let away = duties(on: phone, [m, later], after: 3 * 3600)
        check(away.mirrors(of: "ios-1") == ["home", "own"] && away.mirrors["work"] == nil,
              "with the Mac gone for two hours the phone takes over, except what it has no calendar for")
        check(duties(on: phone, [m, p], after: 3600).mirrors["home"]?.id == "mac-1", "an hour is not gone")
        check(duties(on: phone, [m, p], writer: "ios-1").mirrors["home"]?.id == "ios-1", "the owner can choose the phone")
        var old = m; old.id = "mac-0"; old.registered = 1
        check(duties(on: mac, [m, old]).mirrors["work"]?.id == "mac-0", "of two Macs, the one that has synced longer")

        mac.config.mirrors.append(Mirror(id: "new", name: "New", source: CalRef(title: ""), dest: CalRef(title: "")))
        check(duties(on: mac, [m, p]).mirrors["new"]?.id == "mac-1", "a mirror still being set up belongs to the usual device")

        let page = RequestPageConfig(slug: "abc", enabled: true, displayName: "Me", blocking: [CalRef(macWork), CalRef(macHome)], requestCalendar: CalRef(macHome))
        mac.config.requestPage = page
        check(duties(on: mac, [m, later], after: 3 * 3600).requestPage == nil, "nobody publishes a page without every calendar that blocks it")

        // Two calendars nobody could tell apart from their names.
        let twins = [cal("Work", "iCloud", "1"), cal("Work", "iCloud", "2")]
        let names = CalendarNames()
        check(names.published(twins, config: Config()).isEmpty, "calendars with the same name and account are not offered to other devices")
        var pinned = Config(mirrors: [mirror("w", twins[1], macHome)])
        var n = CalendarNames()
        pinned.mirrors[0].source = n.pin(pinned.mirrors[0].source, in: twins)
        check(n.published(twins, config: pinned) == [CalRef(title: "Work", account: "iCloud")], "except one that is in use here")

        check(m.isWorthWriting(over: nil) && !m.isWorthWriting(over: m), "a device record is written once")
        var tick = m; tick.lastSeen += 60_000
        check(!tick.isWorthWriting(over: m), "not again a minute later")
        tick.lastSeen += 15 * 60_000
        check(tick.isWorthWriting(over: m), "but every quarter of an hour")
        tick = m; tick.name = "Desk"
        check(tick.isWorthWriting(over: m), "and when something changed")
        check(["mirror.a.b", "rule.x", "rulestate.x", "device.x", "requestPage", "settings"].allSatisfy { SyncKey($0)?.string == $0 }
              && SyncKey("other") == nil && SyncKey("mirror.") == nil, "keys round-trip")
    }
}
