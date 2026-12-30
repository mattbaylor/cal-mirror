import SwiftUI
import CalMirrorKit

/// A rule in the sidebar, in the mirror row's shape.
struct RuleSidebarRow: View {
    @ObservedObject var model: Store
    let rule: Rule

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.ruleIcon(rule)).foregroundStyle(ruleTint(model.ruleIcon(rule)))
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.name.isEmpty ? "Untitled" : rule.name).lineLimit(1)
                Text(rule.target.title.isEmpty ? "— no calendar —" : rule.target.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(RuleSummary.row(rule)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if rule.enabled, model.ruleResults[rule.id]?.ok == true {
                Text("\(model.placedCount(rule.id))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private func ruleTint(_ icon: String) -> Color {
    switch icon {
    case "checkmark.circle.fill": return .green
    case "xmark.octagon.fill": return .red
    default: return .secondary
    }
}

/// One rule: the basics, what the next eight weeks come to, and the settings
/// folded into lines that say what they are set to.
struct RuleDetail: View {
    @ObservedObject var model: Store
    @Binding var rule: Rule
    let onRemoved: () -> Void

    @State private var open: Set<String> = []
    @State private var showAll = false
    @State private var removing = false
    @State private var upcoming = 0

    init(model: Store, rule: Binding<Rule>, onRemoved: @escaping () -> Void) {
        self.model = model; self._rule = rule; self.onRemoved = onRemoved
        #if DEBUG
        if let group = MacFixture.expand { _open = State(initialValue: Set(group.split(separator: ",").map(String.init))) }
        #endif
    }

    var body: some View {
        Form {
            Section("Rule") {
                RuleBasics(rule: $rule, calendars: model.calendars)
                Toggle("Enabled", isOn: $rule.enabled).disabled(!rule.enabled && rule.problem != nil)
                if let why = rule.problem {
                    Label(why, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                } else if rule.enabled, let e = model.ruleResults[rule.id]?.error {
                    Label(e, systemImage: "xmark.octagon.fill")
                        .font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let outdated = model.outdatedEvents(rule)
                if outdated > 0 {
                    LabeledContent {
                        Button("Only New Ones") { model.keepPlaced(rule.id) }
                        Button(outdated == 1 ? "Change It Too" : "Change Them Too") { Task { await model.changePlaced(rule.id) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(rule.problem != nil)
                    } label: {
                        Text(outdated == 1 ? "Change the event already placed too?" : "Change the \(outdated) events already placed too?")
                    }
                }
            }

            if rule.problem == nil, !hidesWeeks {
                Section {
                    // Not until the calendar has been read: it says what is there.
                    if (model.rulePreviews[rule.id] ?? model.ruleResults[rule.id]) != nil,
                       let p = RuleSummary.preview(rule, placed: model.placedCount(rule.id)) {
                        HStack(spacing: 10) {
                            Image(systemName: "eye").foregroundStyle(.tint).frame(width: 15)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.title).fontWeight(.semibold)
                                Text(p.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .listRowBackground(Color.accentColor.opacity(0.1))
                    }
                    weeks
                } header: {
                    Text(RuleSummary.ahead(rule))
                } footer: {
                    if rule.enabled { Text(RuleSummary.placedKey) }
                }
            }

            group("when", "When", RuleSummary.when(rule)) { RuleWhenFields(rule: $rule) }
            group("unless", "Unless", RuleSummary.unless(rule), trailing: conditionCount) {
                RuleUnlessFields(rule: $rule, calendars: model.calendars)
            }
            group("visibility", "Who sees it", RuleSummary.visibility(rule)) { RuleVisibilityFields(rule: $rule) }
            group("advanced", "Advanced", RuleSummary.advanced(rule)) {
                RuleAdvancedFields(rule: $rule, calendars: model.calendars, availabilities: model.ruleAvailabilities(rule))
            }

            Section {
                Button(role: .destructive) {
                    Task { upcoming = await model.upcomingEvents(rule); removing = true }
                } label: { Label("Remove Rule…", systemImage: "trash") }
            }
        }
        .formStyle(.grouped)
        // Reads calendars, so it waits for a pause in the typing.
        .task(id: rule) {
            if model.rulePreviews[rule.id] != nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await model.refreshPreview(rule.id)
        }
        .alert("Remove “\(rule.name)”?", isPresented: $removing) {
            Button(upcoming == 0 ? "Remove Rule" : upcoming == 1 ? "Remove Rule and Event" : "Remove Rule and Events", role: .destructive) {
                Task { if await model.removeRule(rule.id) { onRemoved() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(upcoming == 0 ? "It has no upcoming events. Past ones stay."
                 : upcoming == 1 ? "Its 1 upcoming event will be deleted. Past ones stay."
                 : "Its \(upcoming) upcoming events will be deleted. Past ones stay.")
        }
        .alert("That did not work", isPresented: Binding(
            get: { model.ruleProblem != nil }, set: { if !$0 { model.ruleProblem = nil } })) {
            Button("OK") {}
        } message: { Text(model.ruleProblem ?? "") }
    }

    /// A capture of an opened group leaves the weeks out, or the group would be
    /// below the edge of the window.
    private var hidesWeeks: Bool {
        #if DEBUG
        MacFixture.expand != nil
        #else
        false
        #endif
    }

    private var conditionCount: String? {
        rule.unless.isEmpty ? nil : rule.unless.count == 1 ? "1 condition" : "\(rule.unless.count) conditions"
    }

    @ViewBuilder private var weeks: some View {
        let preview = model.rulePreviews[rule.id]
        let all = preview?.occurrences ?? []
        if let e = preview?.error {
            Text(e).foregroundStyle(.secondary)
        } else if preview == nil {
            Text(model.access ? "Reading your calendars…" : "Calendar access is needed to show this.").foregroundStyle(.secondary)
        } else if all.isEmpty {
            Text("Nothing in this time.").foregroundStyle(.secondary)
        }
        // A daily rule has forty of these.
        ForEach(showAll || all.count <= 12 ? all : Array(all.prefix(10))) { o in
            RuleDateRow(occurrence: o, enabled: rule.enabled,
                        skip: { on in Task { await model.skipRuleDay(rule.id, o.day, on) } },
                        putBack: { Task { await model.putBack(rule.id, o.day) } })
        }
        if !showAll, all.count > 12 {
            Button("Show All \(all.count)") { showAll = true }.buttonStyle(.link)
        }
    }

    @ViewBuilder
    private func group<Content: View>(_ id: String, _ title: String, _ detail: String, trailing: String? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        let isOpen = open.contains(id)
        Section {
            Button { withAnimation { if isOpen { open.remove(id) } else { open.insert(id) } } } label: {
                HStack {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    SummaryLabel(title: title, trailing: trailing, detail: detail)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        if isOpen { Section { content() } }
    }
}

/// One date: what becomes of it, why, and the one thing to do about it.
struct RuleDateRow: View {
    let occurrence: RuleOccurrence
    let enabled: Bool
    let skip: (Bool) -> Void
    let putBack: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 15)
            Text(occurrence.day.formatted("EEEMMMd"))
                .foregroundStyle(coming ? .primary : .secondary)
                .monospacedDigit()
                .frame(width: 90, alignment: .leading)
            Text(RuleSummary.status(occurrence, enabled: enabled) { $0.formatted("MMMd") })
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            switch occurrence.status {
            case .placed where occurrence.start > Date(): button("Skip") { skip(true) }
            case .due, .pending: button("Skip") { skip(true) }
            case .skippedByYou: button("Undo") { skip(false) }
            case .removedByYou: button("Put Back", putBack)
            default: EmptyView()
            }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.link)
            .accessibilityLabel("\(title), \(occurrence.day.formatted("EEEEMMMMd"))")
    }

    private var coming: Bool {
        switch occurrence.status {
        case .placed, .due, .pending: return true
        default: return false
        }
    }

    private var icon: String {
        switch occurrence.status {
        case .placed: return "checkmark.circle.fill"
        case .due, .pending: return "circle.dotted"
        case .conflict: return "exclamationmark.circle.fill"
        default: return "minus.circle"
        }
    }

    private var tint: Color {
        switch occurrence.status {
        case .placed: return .green
        case .conflict: return .orange
        default: return .secondary
        }
    }
}
