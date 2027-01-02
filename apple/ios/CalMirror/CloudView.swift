import SwiftUI
import CalMirrorKit

/// The iCloud screen: the switch, the devices, and which one writes.
struct CloudView: View {
    @ObservedObject var model: Store

    var body: some View {
        Form {
            Section {
                Toggle("Share with my devices", isOn: Binding(get: { model.sharesSetup }, set: { model.setSharing($0) }))
            } footer: {
                Text(model.sharesSetup ? CloudCopy.kept : CloudCopy.alone)
            }
            if model.sharesSetup, !model.devices.isEmpty {
                Section {
                    DeviceRows(model: model)
                } header: {
                    Text("Your devices").textCase(nil)
                } footer: {
                    Text(CloudCopy.oneWrites)
                }
                if model.devices.count > 1 || model.preferredWriter != nil {
                    Section { WriterPicker(model: model) } footer: { Text("Automatic picks a Mac when there is one.") }
                }
            }
        }
        .navigationTitle("iCloud")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The top row of the main screen: which device writes, and when it last did.
struct WriterRow: View {
    @ObservedObject var model: Store

    var body: some View {
        HStack(spacing: 12) {
            if let w = model.writer, !model.isMe(w) {
                Image(systemName: w.platform == .mac ? "laptopcomputer" : w.platform == .iPad ? "ipad" : "iphone")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(w.name) is writing")
                    Text(w.seen.ago).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(lastSync).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.syncing { ProgressView() }
        }
    }

    private var lastSync: String {
        guard let last = model.lastRun else { return "No sync yet" }
        return "Last sync \(last.formatted(.relative(presentation: .named)))"
    }
}
