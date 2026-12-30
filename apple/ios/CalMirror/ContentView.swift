import SwiftUI
import CalMirrorKit

struct ContentView: View {
    @EnvironmentObject var model: Store
    @Environment(\.scenePhase) private var phase
    /// The explainer is a first-run sheet presented from the row, not a
    /// screen on the stack (native.md, §1); Continue on it dismisses the
    /// sheet and pushes the setup at its first real step.
    @State private var showingExplainer = false
    @State private var pushingSetup = false
    /// A rule just added, and the iCloud screen from the first-launch card.
    @State private var pushedRule: String?
    @State private var pushingCloud = false
    /// One round trip while Reconnect asks whether its page still exists;
    /// the row is disabled for it so a second tap does not ask twice.
    @State private var reconnecting = false
    /// The "Send times" line, recomputed after every sync. Local: the
    /// deriver against this device's calendars, no service.
    @State private var sendTimes: String?
    /// Regular width — iPad, and the iPhone Duo's inner display — puts the
    /// list in a sidebar with this beside it. Compact pushes, as it always
    /// has, and never reads it.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: Pane?

    /// What the detail column shows.
    enum Pane: Hashable { case mirror(String), rule(String), cloud, requestPage }

    var body: some View {
        #if DEBUG
        // Screenshot mode: open straight at one screen rather than automating
        // taps to reach it. RequestPageSetupView already takes a starting
        // step, so this only says which from outside. Gated to the simulator
        // and to an explicit launch argument inside DebugSeed.
        if let step = DebugSeed.startStep {
            NavigationStack {
                if step == .explainer {
                    // As the owner meets it: a sheet over the app's root.
                    mainListBody
                        .sheet(isPresented: .constant(true)) { explainerSheet }
                } else {
                    RequestPageSetupView(start: step, page: model.config.requestPage)
                }
            }
            .environmentObject(model)
            .task { await DebugSeed.apply(to: model) }
            .sheet(item: $model.conflict) { conflict in
                // Accept and Decline are inert here: the request is invented,
                // and either would call the service about it. Leaving it is
                // real, so a hand walk through this mode is not stuck on it.
                RequestConflictSheet(conflict: conflict,
                                     onDecline: {}, onAcceptAnyway: {},
                                     onLater: { model.conflict = nil })
            }
            .task { if DebugSeed.wantsConflict { model.conflict = DebugSeed.sampleConflict(model.zone) } }
        } else if model.fixture, let screen = MacFixture.screen, screen != "welcome", screen != "main" {
            NavigationStack {
                switch screen {
                case "cloud": CloudView(model: model)
                case "mirror": MirrorEditView(mirror: model.binding(model.config.mirrors[0]))
                default: ruleEditor(model.config.rules[0].id)
                }
            }
        } else {
            // The seed without a screen: the app's own root, with the synthetic
            // owner's calendar and — with -AskWhenRequest — a request waiting
            // in the queue, so Accept and Decline can be walked where they
            // actually live.
            mainList.task { await DebugSeed.apply(to: model) }        }
        #else
        mainList
        #endif
    }

    private var mainList: some View {
        Group {
            if sizeClass == .regular {
                splitView
            } else {
                NavigationStack { mainListBody }
            }
        }
        // Up here rather than on the list, so a fold or a resize that swaps
        // the stack for the split does not take a sheet down with it.
        .sheet(isPresented: $showingExplainer) { explainerSheet }
        .sheet(item: $model.conflict) { conflict in
            RequestConflictSheet(
                conflict: conflict,
                onDecline: { Task { await model.decline(conflict.request) } },
                onAcceptAnyway: { Task { await model.acceptAnyway(conflict.request) } },
                onLater: { model.conflict = nil })
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .background {
                BackgroundSync.schedule(after: TimeInterval(model.config.intervalSeconds))
                Task { await model.shareNow() }
            }
            // On open, alongside the sync — the reliable path on iOS, since
            // background refresh is opportunistic and promising better would
            // be promising something the platform will not keep.
            if newPhase == .active {
                model.cloud.pull()
                Task { await model.collectRequests() }
            }
        }
    }

    private var explainerSheet: some View {
        RequestPageExplainer(
            onContinue: { model.inferRequestPage(); showingExplainer = false; openSetup() },
            onDismiss: { showingExplainer = false })
    }

    /// The setup at its first real step: pushed on the stack, or into the
    /// detail column beside the list.
    private func openSetup() {
        if sizeClass == .regular { selection = .requestPage } else { pushingSetup = true }
    }

    /// The Mac's `ManageView` shape: the same list as the sidebar, the
    /// selected mirror or the request page beside it. Balanced, so both
    /// columns stay up in portrait rather than the sidebar hiding behind a
    /// button. Nothing is placed around the fold by hand: the split view's
    /// columns are what adapt to it, and no public API says where it is.
    private var splitView: some View {
        NavigationSplitView {
            listBody(sidebar: $selection)
        } detail: {
            // A stack per selection, so the editor's own pushes stay in this
            // column and a new selection starts at its root.
            NavigationStack { detail }
                .id(selection)
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear {
            // As on the Mac: an empty pane beside a list of mirrors says nothing.
            if selection == nil { selection = model.config.mirrors.first.map { .mirror($0.id) } }
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .mirror(let id):
            if let m = model.config.mirrors.first(where: { $0.id == id }) {
                MirrorEditView(mirror: model.binding(m))
            } else {
                noSelection
            }
        case .rule(let id):
            if model.rule(id) != nil { ruleEditor(id) } else { noSelection }
        case .cloud:
            CloudView(model: model)
        case .requestPage:
            RequestPageSetupView(page: model.config.requestPage)
        case nil:
            noSelection
        }
    }

    private var noSelection: some View {
        ContentUnavailableView("Nothing Selected", systemImage: "arrow.left.arrow.right",
                               description: Text("Pick a mirror or a rule in the list, or add one."))
    }

    @ViewBuilder private func ruleEditor(_ id: String) -> some View {
        if let rule = model.rule(id) {
            RuleEditView(model: model, rule: Binding(
                get: { model.rule(id) ?? rule }, set: { model.updateRule($0) }))
        }
    }

    /// A row that pushes its screen on the stack, or selects it for the
    /// detail column in the split.
    @ViewBuilder
    private func link<Destination: View, Label: View>(
        _ pane: Pane, split: Bool,
        @ViewBuilder destination: @escaping () -> Destination,
        @ViewBuilder label: () -> Label) -> some View {
        if split {
            NavigationLink(value: pane, label: label)
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }

    @ViewBuilder
    private func list<Rows: View>(sidebar: Binding<Pane?>?, @ViewBuilder rows: () -> Rows) -> some View {
        if let sidebar { List(selection: sidebar, content: rows) } else { List(content: rows) }
    }

    private var mainListBody: some View { listBody(sidebar: nil) }

    /// The list: the root of the stack, or, given a selection, the sidebar.
    private func listBody(sidebar: Binding<Pane?>?) -> some View {
        let split = sidebar != nil
        return list(sidebar: sidebar) {
                if model.syncNews != nil {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SyncNews.title).fontWeight(.semibold)
                            Text(model.newsText).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Button("iCloud Settings") {
                            model.dismissNews()
                            if split { selection = .cloud } else { pushingCloud = true }
                        }
                        Button("OK") { model.dismissNews() }
                    }
                }
                Section {
                    if !model.access {
                        Label("Grant Calendar access to enable syncing", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if model.canShareSetup {
                        link(.cloud, split: split) { CloudView(model: model) } label: { WriterRow(model: model) }
                    } else {
                        WriterRow(model: model)
                    }
                    if model.config.paused {
                        HStack {
                            Label(model.duties == nil ? "Paused" : "Paused on all your devices", systemImage: "pause.circle")
                            Spacer()
                            Button("Resume") { model.togglePause(); Task { await model.syncNow() } }.buttonStyle(.borderless)
                        }
                    }
                }
                if model.config.mirrors.isEmpty {
                    Text(model.config.rules.isEmpty ? "No mirrors yet. Tap + to add one." : "No mirrors yet.").foregroundStyle(.secondary)
                }
                // Grouped by DESTINATION, because that's the structure a real
                // config has: several sources feeding one shared calendar. It
                // also frees the row's subtitle — with the destination in the
                // header, each row need only name its source, which is what
                // fits on a phone.
                ForEach(destinationGroups, id: \.name) { group in
                    Section("\(group.name) · \(group.mirrors.count)") {
                        ForEach(group.mirrors) { m in
                            link(.mirror(m.id), split: split) {
                                MirrorEditView(mirror: model.binding(m))
                            } label: {
                                MirrorRow(model: model, mirror: m)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { group.mirrors[$0].id }.forEach(model.delete(id:))
                        }
                    }
                }
                if !model.config.rules.isEmpty {
                    // No swipe to delete: removing a rule takes events with it,
                    // and its screen says how many.
                    Section("Rules · \(model.config.rules.count)") {
                        ForEach(model.config.rules) { rule in
                            link(.rule(rule.id), split: split) { ruleEditor(rule.id) } label: {
                                RuleRow(model: model, rule: rule)
                            }
                        }
                    }
                }
                // Below the mirrors and above the sync settings: this is a
                // second thing the app does, not a setting of the first. Off
                // by default, and drawing it costs no network.
                // Requests waiting, above the setup row: an unanswered
                // request is the only thing in this app somebody else is
                // waiting on, so it outranks everything else on the screen.
                if !model.pendingRequests.isEmpty {
                    Section("Waiting for you") {
                        ForEach(model.pendingRequests) { request in
                            RequestRow(request: request, zone: model.zone,
                                       note: model.canAccept ? nil : model.cannotAccept,
                                       accept: { Task { await model.accept(request) } },
                                       decline: { Task { await model.decline(request) } })
                        }
                    }
                }
                // "When are you free?" answered as a message. Above the
                // request page because it is the daily-use thing; the page is
                // the upsell after it, and the link rides along once it exists.
                if model.access {
                    Section {
                        if let line = sendTimes {
                            // A String, on purpose: the share sheet offers
                            // Copy and pastes it as text. Any other
                            // representation becomes a file attachment.
                            ShareLink(item: line) {
                                Label(RequestCopy.SendTimes.row, systemImage: "text.bubble")
                            }
                        } else {
                            Label(RequestCopy.SendTimes.row, systemImage: "text.bubble")
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(model.missingBlocking.first.map { model.cannotTellTimes($0) } ?? (sendTimes == nil
                             ? String(format: RequestCopy.SendTimes.empty, model.requestPage.policy.horizonDays)
                             : model.requestPage.isReady ? RequestCopy.SendTimes.footerPage
                                                         : RequestCopy.SendTimes.footer))
                    }
                }
                Section {
                    if model.hasRequestPage {
                        // A page that exists, or a setup that was started:
                        // straight to it. The pitch is over.
                        link(.requestPage, split: split) {
                            RequestPageSetupView(page: model.config.requestPage)
                        } label: {
                            RequestPageRow(page: model.config.requestPage)
                        }
                    } else if let slug = model.recoverableSlug {
                        // The key is here, the config is not: carry on at
                        // the same address, straight to the calendars — if
                        // the page is still there. A dead key is forgotten
                        // and, with no other, this is a first run.
                        Button {
                            reconnecting = true
                            Task {
                                if await model.reconnectRequestPage() {
                                    model.inferRequestPage(); openSetup()
                                } else if model.recoverableSlug == nil {
                                    showingExplainer = true
                                }
                                reconnecting = false
                            }
                        } label: {
                            HStack {
                                RequestPageRow(page: nil, recoverable: slug)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(reconnecting)
                    } else {
                        // Nothing yet: the row presents the explainer as a
                        // sheet, and Continue on it pushes the setup.
                        Button { showingExplainer = true } label: {
                            HStack {
                                RequestPageRow(page: model.config.requestPage)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                // iOS has no launchd; background refresh is the only unattended
                // path, and until now there was no way to set its interval here.
                Section("Background sync") {
                    Picker("Run no sooner than", selection: Binding(
                        get: { model.config.intervalSeconds },
                        set: { secs in
                            model.setInterval(secs)
                            BackgroundSync.schedule(after: TimeInterval(secs))
                        })) {
                        ForEach(BackgroundSync.intervalChoices, id: \.1) { name, secs in
                            Text(name).tag(secs)
                        }
                    }
                    Text("iOS decides when background refreshes actually run — this is the earliest one may start, not a guarantee. It needs Background App Refresh enabled for Calendar Mirror in Settings, and fires more reliably on a phone you use regularly. Pull to refresh any time for an immediate sync.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Calendar Mirror")
            .toolbar {
                // Both actions trailing, as symbols (native.md, §8). Pull to
                // refresh already covers the common case for sync.
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { Task { await model.syncNow() } } label: {
                        Label("Sync now", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.syncing)
                    Menu {
                        Button("New Mirror") {
                            model.addMirror()
                            // Beside the list, the new mirror opens for editing.
                            if split { selection = model.config.mirrors.last.map { .mirror($0.id) } }
                        }
                        Section("New Rule") {
                            ForEach(RulePreset.allCases) { preset in
                                Button(preset.title) {
                                    let id = model.addRule(preset)
                                    if split { selection = .rule(id) } else { pushedRule = id }
                                }
                            }
                        }
                    } label: { Label("Add", systemImage: "plus") }
                }
            }
            .refreshable { await model.syncNow(); await model.collectRequests() }
            .task(id: model.lastRun) {
                guard model.access else { return }
                // On open and after every foreground sync: the line, with a
                // personal link minted for it when there is a live page. A
                // link that is never sent expires in seven days and the
                // service sweeps it; the share sheet needs a String ready.
                sendTimes = await model.sendTimesLine()
            }
            .navigationDestination(isPresented: $pushingSetup) {
                RequestPageSetupView(start: .preview, page: model.config.requestPage)
            }
            .navigationDestination(isPresented: $pushingCloud) { CloudView(model: model) }
            .navigationDestination(isPresented: Binding(
                get: { pushedRule != nil }, set: { if !$0 { pushedRule = nil } })) {
                if let id = pushedRule { ruleEditor(id) }
            }
    }

    /// Mirrors bucketed by destination, in first-appearance order so the list
    /// doesn't reshuffle as mirrors are edited.
    private var destinationGroups: [(name: String, mirrors: [Mirror])] {
        var order: [String] = []
        var buckets: [String: [Mirror]] = [:]
        for m in model.config.mirrors {
            let name = m.dest.title.isEmpty ? "No destination" : m.dest.title
            if buckets[name] == nil { order.append(name) }
            buckets[name, default: []].append(m)
        }
        return order.map { (name: $0, mirrors: buckets[$0] ?? []) }
    }
}

struct MirrorRow: View {
    @ObservedObject var model: Store
    let mirror: Mirror
    private var status: MirrorResult? { model.statuses[mirror.id] }
    private var paused: Bool { model.config.paused }
    /// Another device should run it, and none can.
    private var idle: Bool { status?.isElsewhere == true && model.elsewhere(mirror: mirror.id) == nil }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(mirror.name.isEmpty ? "Untitled" : mirror.name)
                Text(orDash(mirror.source.title))
                    .font(.caption).foregroundStyle(.secondary)
                // Only what makes THIS mirror unusual. An ordinary
                // copy-everything mirror shows nothing here, so the ones
                // carrying a projection or a filter stand out in a long list.
                // Secondary, not tinted: blue text in a row reads as a link,
                // and this is not one.
                if let delta = model.isMissing(mirror) ? "Not on \(Cloud.here)" : MirrorSummary.delta(mirror) {
                    Text(delta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let s = status, s.error == nil, !s.isElsewhere {
                Text("\(s.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func orDash(_ s: String) -> String { s.isEmpty ? "—" : s }

    private var icon: String {
        if paused { return "pause.circle" }
        if !mirror.enabled { return "minus.circle" }
        guard let s = status, !idle else { return "circle.dashed" }
        if let e = s.error, !e.isEmpty { return "xmark.octagon.fill" }
        return s.ok ? "checkmark.circle.fill" : "xmark.octagon.fill"
    }
    private var color: Color {
        if paused || !mirror.enabled { return .secondary }
        guard let s = status, !idle else { return .secondary }
        return (s.error == nil && s.ok) ? .green : .red
    }
}
