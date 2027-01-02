import SwiftUI
import CalMirrorKit

// Sharing one setup through iCloud: the rows both apps show. Bare form rows, as
// in `MirrorForm`.

/// The owner's devices, a check at the one that writes.
struct DeviceRows: View {
    @ObservedObject var model: Store

    var body: some View {
        ForEach(model.devices) { d in
            HStack(spacing: 12) {
                Image(systemName: symbol(d)).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name(d))
                    Text(detail(d)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if d.id == model.writer?.id {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                        .accessibilityLabel("Writes to your calendars")
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ d: DeviceRecord) -> String {
        switch d.platform {
        case .mac: return "laptopcomputer"
        case .iPhone: return "iphone"
        case .iPad: return "ipad"
        }
    }

    private func detail(_ d: DeviceRecord) -> String {
        let me = model.isMe(d)
        var parts: [String] = []
        if d.id == model.writer?.id { parts.append(me ? "Writing" : "Writing · \(d.seen.ago)") }
        else if !me { parts.append("Last seen \(d.seen.ago)") }
        if let c = model.coverage(d) { parts.append(parts.isEmpty ? c : c.prefix(1).lowercased() + c.dropFirst()) }
        return parts.isEmpty ? "Ready to take over" : parts.joined(separator: " · ")
    }
}

/// Which device writes, when the owner would rather say.
struct WriterPicker: View {
    @ObservedObject var model: Store

    var body: some View {
        Picker("Prefer", selection: Binding(get: { model.preferredWriter ?? "" },
                                            set: { model.prefer($0.isEmpty ? nil : $0) })) {
            Text("Automatic").tag("")
            ForEach(model.devices) { Text(model.name($0)).tag($0.id) }
            // One that has not been seen for long, or has left.
            if let id = model.preferredWriter, !model.devices.contains(where: { $0.id == id }) {
                Text("A device no longer here").tag(id)
            }
        }
    }
}

@MainActor
enum CloudCopy {
    static let oneWrites = "One device writes to your calendars at a time, so nothing is copied twice. If it is away for two hours, the next one takes over."
    static let kept = "Mirrors, rules and your request page settings are kept in your own iCloud. Events are not."
    static var alone: String {
        "\(Cloud.here.capitalizedFirst) works on its own. Mirrors and rules that need a calendar it doesn’t have are left to your other devices."
    }
}

/// “It’s Here Under Another Name…”: one account can be called something else on
/// each device, and only the owner knows which calendar is which.
struct LinkCalendarSection: View {
    @ObservedObject var model: Store
    let ref: CalRef
    @State private var choosing = false

    var body: some View {
        Section {
            Button("It’s Here Under Another Name…") { choosing = true }
        } footer: {
            Text("Your other devices keep their own name for it.")
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                Form {
                    Section {
                        ForEach(model.calendars) { c in
                            Button {
                                model.link(ref, to: c)
                                choosing = false
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).foregroundStyle(Color.primary)
                                    Text(c.account).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("Which one is “\(ref.title)”?").textCase(nil)
                    } footer: {
                        Text("Pick only the same calendar under another name. \(Cloud.here.capitalizedFirst) then copies from it and writes to it as your other devices do.")
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Calendars")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 420)
            #endif
        }
    }
}

/// A calendar the setup names and this device does not have, where its picker
/// would be.
struct MissingCalendarRow: View {
    let label: String
    let ref: CalRef

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(label): \(ref.title)")
                Text([ref.account, "Not on \(Cloud.here)"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Date {
    /// "4 minutes ago". A moment ago reads better than "in 0 seconds".
    var ago: String {
        Date().timeIntervalSince(self) < 60 ? "just now" : formatted(.relative(presentation: .named))
    }
}

extension Store {
    func coverage(_ d: DeviceRecord) -> String? {
        fixture ? (d.platform == .mac ? nil : "Has 4 of the 5 calendars in use")
                : Runner.coverage(d, config: config, names: cloud.state.names)
    }
}
