import SwiftUI
import CalMirrorKit

/// A rule in the list, in the mirror row's shape.
struct RuleRow: View {
    @ObservedObject var model: Store
    let rule: Rule

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.ruleIcon(rule)).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name.isEmpty ? "Untitled" : rule.name)
                Text(rule.target.title.isEmpty ? "No calendar" : rule.target.title)
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.isMissing(rule) ? "Not on \(Cloud.here)" : RuleSummary.row(rule))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let day = model.nextDay(rule) {
                Text(day.formatted("MMMd")).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityLabel("Next, \(day.formatted("MMMMd"))")
            }
        }
    }

    private var tint: Color {
        switch model.ruleIcon(rule) {
        case "checkmark.circle.fill": return .green
        case "xmark.octagon.fill": return .red
        default: return .secondary
        }
    }
}

/// One rule, with the parts of the Mac's window in the same order. Each group
/// of settings is a screen of its own, as a mirror's are.
struct RuleEditView: View {
    @ObservedObject var model: Store
    @Binding var rule: Rule
    @Environment(\.dismiss) private var dismiss
    @State private var showAll = false
    @State private var removing = false
    @State private var upcoming = 0

    var body: some View {
        Form {
            Section {
                RuleBasics(rule: $rule, calendars: model.calendars, isMissing: { model.isMissing($0) })
                Toggle("Enabled", isOn: $rule.enabled).disabled(!rule.enabled && rule.problem != nil)
                if let why = rule.problem {
                    Label(why, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                } else if rule.enabled, let e = model.ruleResults[rule.id]?.error {
                    Label(e, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                }
            } footer: {
                if model.isMissing(rule) { Text(model.missingNote("rule", on: rule.enabled, runBy: model.duties?.rules[rule.id])) }
            }

            if let missing = rule.calendarsNeeded.first(where: { model.isMissing($0) }) {
                LinkCalendarSection(model: model, ref: missing)
            }

            let outdated = model.outdatedEvents(rule)
            if outdated > 0 {
                Section {
                    Button(outdated == 1 ? "Change It Too" : "Change Them Too") { Task { await model.changePlaced(rule.id) } }
                        .disabled(rule.problem != nil)
                    Button("Only New Ones") { model.keepPlaced(rule.id) }
                } header: {
                    Text(outdated == 1 ? "Change the event already placed too?" : "Change the \(outdated) events already placed too?")
                }
            }

            if rule.problem == nil, !model.isMissing(rule) { weeks }

            Section {
                page("When", RuleSummary.when(rule)) { RuleWhenFields(rule: $rule) }
                page("Unless", RuleSummary.unless(rule), value: rule.unless.isEmpty ? nil : "\(rule.unless.count)") {
                    RuleUnlessFields(rule: $rule, calendars: model.calendars)
                }
                page("Who sees it", RuleSummary.visibility(rule)) { RuleVisibilityFields(rule: $rule) }
                page("Advanced", RuleSummary.advanced(rule)) {
                    RuleAdvancedFields(rule: $rule, calendars: model.calendars, availabilities: model.ruleAvailabilities(rule))
                }
            }

            Section {
                Button("Remove Rule…", role: .destructive) {
                    Task { upcoming = await model.upcomingEvents(rule); removing = true }
                }
            }
        }
        .navigationTitle(rule.name.isEmpty ? "Rule" : rule.name)
        .navigationBarTitleDisplayMode(.inline)
        // Reads calendars, so it waits for a pause in the typing.
        .task(id: rule) {
            if model.rulePreviews[rule.id] != nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await model.refreshPreview(rule.id)
        }
        .alert("Remove “\(rule.name)”?", isPresented: $removing) {
            Button(RuleRemoval.button(upcoming), role: .destructive) {
                Task { if await model.removeRule(rule.id) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RuleRemoval.message(upcoming))
        }
        .alert("That didn’t work", isPresented: Binding(
            get: { model.ruleProblem != nil }, set: { if !$0 { model.ruleProblem = nil } })) {
            Button("OK") {}
        } message: { Text(model.ruleProblem ?? "") }
    }

    @ViewBuilder private var weeks: some View {
        let preview = model.rulePreviews[rule.id]
        let all = preview?.occurrences ?? []
        Section {
            if (preview ?? model.ruleResults[rule.id]) != nil { RulePreviewNote(rule: rule, placed: model.placedCount(rule.id)) }
            if let e = preview?.error {
                Text(e).foregroundStyle(.secondary)
            } else if preview == nil {
                Text(model.access ? "Reading your calendars…" : "Calendar access is needed to show this.").foregroundStyle(.secondary)
            } else if all.isEmpty {
                Text("Nothing in this time.").foregroundStyle(.secondary)
            }
            ForEach(showAll || all.count <= 7 ? all : Array(all.prefix(6))) { o in
                RuleDateLine(occurrence: o, enabled: rule.enabled,
                             skip: { on in Task { await model.skipRuleDay(rule.id, o.day, on) } },
                             putBack: { Task { await model.putBack(rule.id, o.day) } })
            }
            if !showAll, all.count > 7 { Button("Show All \(all.count)") { showAll = true } }
        } header: {
            Text(RuleSummary.ahead(rule)).textCase(nil)
        } footer: {
            if rule.enabled { Text(RuleSummary.placedKey) }
        }
    }

    private func page<Fields: View>(_ title: String, _ detail: String, value: String? = nil,
                                    @ViewBuilder fields: @escaping () -> Fields) -> some View {
        NavigationLink {
            Form { Section { fields() } }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            SummaryRow(title: title, value: value, detail: detail)
        }
    }
}

/// One date, with what becomes of it under it and the one thing to do about it.
struct RuleDateLine: View {
    let occurrence: RuleOccurrence
    let enabled: Bool
    let skip: (Bool) -> Void
    let putBack: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: occurrence.icon).foregroundStyle(occurrence.tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(occurrence.day.formatted("EEEMMMd"))
                    .foregroundStyle(occurrence.isComing ? .primary : .secondary)
                Text(RuleSummary.status(occurrence, enabled: enabled) { $0.formatted("MMMd") })
                    .font(.caption).foregroundStyle(.secondary)
            }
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
        // Borderless, or the whole row would be the button.
        Button(title, action: action).buttonStyle(.borderless)
            .accessibilityLabel("\(title), \(occurrence.day.formatted("EEEEMMMMd"))")
    }
}
