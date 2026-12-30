import Foundation
import CalMirrorKit

/// One setup on all the owner's devices, and one of them writing.
///
/// `share` brings this device and iCloud into agreement (`SyncMerge`) and works
/// out who does what (`Runner`). It runs before and after every pass, a moment
/// after an edit, and when another device has written something.
extension Store {
    /// Called with nothing else running, or from inside the pass.
    /// Returns whether another device changed the setup.
    @discardableResult
    func share(now: Date = Date()) async -> Bool {
        guard !fixture else { return false }
        guard cloud.isOn else { duties = nil; devices = []; writer = nil; holdsBack = false; return false }
        // Unreadable is not empty. Sharing it as empty would make every device
        // put back what the owner has deleted; the rules say what is wrong.
        guard let states = try? await ruleDesk.states() else { assign(now: now); return false }

        // From here to the end of the merge nothing waits, so no edit can fall
        // between what was read and what is kept.
        let before = config, old = cloud.state
        let out = SyncMerge.merge(config: before, ruleStates: states, state: old,
                                  remote: cloud.items, calendars: calendars, now: now)
        cloud.state = out.state
        sweeps = out.sweeps
        if out.config != before { config = out.config; persist() }
        if let news = SyncNews(before: before, state: old, after: config, state: cloud.state),
           !UserDefaults.standard.bool(forKey: "cloudWelcomed") {
            syncNews = news
        }
        cloud.write(out.writes)
        assign(now: now)
        #if os(macOS)
        if out.config.paused != before.paused { scheduleTimer() }
        #endif
        if out.ruleStates != states { try? await ruleDesk.replace(out.ruleStates) }
        findRecoverableRequestPage()
        return out.config != before
    }

    /// Who writes what, as every device works it out for itself.
    private func assign(now: Date) {
        let stored = cloud.devices
        var others = stored.filter { $0.id != cloud.state.device }
        // Calendars that are all gone for a moment are not gone.
        let mine = calendars.isEmpty ? stored.first { $0.id == cloud.state.device }?.calendars ?? []
                                     : cloud.state.names.published(calendars, config: config)
        let me = DeviceRecord(id: cloud.state.device, name: Cloud.deviceName, platform: Cloud.platform,
                              registered: cloud.state.joined.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now, lastSeen: now, calendars: mine)
        // One that may not read calendars can't write any.
        if access { cloud.announce(me, now: now); others.append(me) }
        let writer = cloud.state.writer
        duties = Runner.duties(config, names: cloud.state.names, devices: others, writer: writer, now: now)
        let live = Runner.order(others, writer: writer, now: now)
        devices = live + others.filter { d in !live.contains { $0.id == d.id } }.sorted { $0.lastSeen > $1.lastSeen }
        self.writer = live.first
        if let w = live.first, !isMe(w) {
            UserDefaults.standard.set(w.id, forKey: "cloudWriter")
            UserDefaults.standard.removeObject(forKey: "cloudTakeover")
        }
        holdsBack = live.first.map { isMe($0) && takesOver(now: now, known: stored) } ?? false
    }

    /// Whether to wait before taking over from another device.
    ///
    /// An app that was closed for a day opens on what iCloud held a day ago,
    /// and by that the Mac has been silent since. A minute is enough for the
    /// news to arrive that it has not, and saves both from writing at once.
    private func takesOver(now: Date, known: [DeviceRecord]) -> Bool {
        let defaults = UserDefaults.standard, me = cloud.state.device
        guard let last = defaults.string(forKey: "cloudWriter"), last != me, known.contains(where: { $0.id == last }) else {
            defaults.set(me, forKey: "cloudWriter")
            return false
        }
        // One noticed long ago says nothing about now.
        let noticed = (defaults.object(forKey: "cloudTakeover") as? Date).flatMap { now.timeIntervalSince($0) < 3 * 3600 ? $0 : nil }
        if let noticed, now.timeIntervalSince(noticed) >= 60 {
            defaults.removeObject(forKey: "cloudTakeover")
            defaults.set(me, forKey: "cloudWriter")
            return false
        }
        if noticed == nil {
            defaults.set(now, forKey: "cloudTakeover")
            cloud.pull()
            Task { try? await Task.sleep(for: .seconds(61)); await syncNow() }
        }
        return true
    }

    /// Soon after an edit, once the typing stops: iCloud limits how often an
    /// app may write.
    func shareSoon() {
        guard cloud.isOn, !fixture else { return }
        sharing?.cancel()
        sharing = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await self.whileIdle { await self.share() }
        }
    }

    /// Now, because the app is about to be suspended.
    func shareNow() async {
        guard cloud.isOn, !fixture else { return }
        sharing?.cancel()
        await whileIdle { await share() }
    }

    /// Something arrived from another device.
    func cloudChanged() {
        guard cloud.isOn, !fixture else { return }
        Task {
            var changed = false
            await whileIdle { changed = await share() }
            // An edit made on the phone takes effect on the Mac that writes.
            if changed { await syncNow() }
            for id in rulePreviews.keys { await refreshPreview(id) }
        }
    }

    // MARK: The switch and the choices

    var sharesSetup: Bool { fixture || cloud.isWanted }
    /// Nothing about iCloud is shown where it can't work.
    var canShareSetup: Bool { fixture || cloud.isAvailable }

    func setSharing(_ on: Bool) {
        guard !fixture, cloud.isWanted != on else { return }
        objectWillChange.send()
        sharing?.cancel()
        if on {
            cloud.isWanted = true
            Task { await syncNow() }
        } else {
            // Alone, a calendar is found by its title. One that is not here
            // could then be taken for another of the same name.
            if config.requestPage != nil, !missingBlocking.isEmpty { config.requestPage = nil }
            config.mirrors.removeAll { isMissing($0) }
            config.rules.removeAll { isMissing($0) }
            cloud.leave()
            cloud.isWanted = false
            duties = nil; devices = []; writer = nil; holdsBack = false; syncNews = nil
            save()
            findRecoverableRequestPage()
        }
    }

    /// Nil lets the app choose.
    var preferredWriter: String? { cloud.state.writer }
    func prefer(_ device: String?) {
        objectWillChange.send()
        cloud.state.writer = device
        guard !fixture else { return }
        Task { await syncNow() }
    }

    func dismissNews() {
        syncNews = nil
        UserDefaults.standard.set(true, forKey: "cloudWelcomed")
    }

    var newsText: String {
        syncNews?.text(others: devices.filter { !isMe($0) }.map(\.name), writer: writer.map(name)) ?? ""
    }

    // MARK: Which device

    var myID: String { fixture ? "fx-me" : cloud.state.device }
    func isMe(_ d: DeviceRecord) -> Bool { d.id == myID }

    /// "This iPhone", or the other device's name.
    func name(_ d: DeviceRecord) -> String { isMe(d) ? Cloud.here.capitalizedFirst : d.name }

    /// The other device that runs this mirror, when one does.
    func elsewhere(mirror id: String) -> DeviceRecord? { duties?.mirrors[id].flatMap { isMe($0) ? nil : $0 } }
    func elsewhere(rule id: String) -> DeviceRecord? { duties?.rules[id].flatMap { isMe($0) ? nil : $0 } }

    /// What the pass may write. Nil is everything.
    var myMirrors: Set<String>? { holdsBack ? [] : duties?.mirrors(of: myID) }
    var myRules: Set<String>? { holdsBack ? [] : duties?.rules(of: myID) }

    /// A calendar the setup uses and this device does not have.
    func isMissing(_ ref: CalRef) -> Bool {
        guard duties != nil, !ref.title.isEmpty, !calendars.isEmpty else { return false }
        // Shared, a title alone is not enough: “Calendar” is on every device.
        return !calendars.contains { $0.identifier == ref.identifier }
    }
    func isMissing(_ m: Mirror) -> Bool { isMissing(m.source) || isMissing(m.dest) }
    func isMissing(_ r: Rule) -> Bool { r.calendarsNeeded.contains { isMissing($0) } }

    /// Why something with a missing calendar still runs, or does not.
    func missingNote(_ what: String, on: Bool, runBy device: DeviceRecord?) -> String {
        if !on { return "This \(what) is off. Turned on, it runs on a device that has this calendar." }
        if let device { return "\(device.name) has this calendar and runs this \(what). \(Cloud.here.capitalizedFirst) can’t stand in for it." }
        return "No device that has this calendar has been on in the last two hours, so this \(what) isn’t running."
    }

    /// The owner says which calendar it is on this device.
    func link(_ ref: CalRef, to calendar: CalendarInfo) {
        guard !fixture else { return }
        cloud.state.link(ref, to: calendar)
        Task { await syncNow() }
    }

    /// Calendars that make times on the Request Page busy, and are not here.
    /// Offering times without them would offer times that are taken.
    var missingBlocking: [CalRef] { requestPage.blocking.filter { isMissing($0) } }

    /// Accepting checks every calendar that makes the owner busy and writes to
    /// one. A device without them would write on top of something, or into a
    /// calendar that only has the same name.
    var canAccept: Bool { missingBlocking.isEmpty && !(requestPage.requestCalendar.map { isMissing($0) } ?? false) }

    var cannotAccept: String {
        guard let d = duties?.requestPage, !isMe(d) else { return "Accept it on a device that has all the calendars your page uses." }
        return "Accept it on \(d.name), which has all the calendars your page uses."
    }

    func cannotTellTimes(_ missing: CalRef) -> String {
        "“\(missing.title)” makes you busy and isn’t on \(Cloud.here), so it can’t tell when you’re free."
    }

    /// Whether this is the device to answer personal links by itself. Two that
    /// did would both write the event.
    var answersPersonalLinks: Bool {
        guard !holdsBack else { return false }
        guard let duties else { return true }
        return duties.requestPage.map(isMe) ?? false
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
