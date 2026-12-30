import AppIntents
import CalMirrorKit
import Foundation

/// "Sync Now" as a Shortcuts action, on iPhone, iPad and Mac.
///
/// Through `Store.shared`, which the system's launch of the app has made: a
/// second engine beside it would write to the same calendars at the same time.
struct SyncNowIntent: AppIntent {
    static var title: LocalizedStringResource = "Sync Now"
    static var description = IntentDescription(
        "Copies every enabled mirror once, right now, instead of waiting for the next scheduled run.")

    /// Runs in the background. Bringing the app forward to press its own button
    /// would defeat the point of automating it.
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = await Store.shared

        // Calendar access is a one-time prompt the app has to show; an intent
        // firing from an automation cannot present it, so say what to do rather
        // than failing silently.
        guard await store.wake() else {
            return .result(dialog: "Calendar Mirror doesn't have calendar access yet. Open the app once to allow it.")
        }

        // Before the questions below: what is new may have come from another
        // device a moment ago.
        await store.syncNow()
        let cfg = await store.config
        guard !cfg.mirrors.isEmpty || !cfg.rules.isEmpty else {
            return .result(dialog: "No mirrors are set up yet.")
        }
        guard !cfg.paused else {
            return .result(dialog: "Syncing is paused.")
        }

        let statuses = await store.statuses
        let results = cfg.mirrors.compactMap { statuses[$0.id] }
        if !results.isEmpty, results.allSatisfy(\.isElsewhere), let writer = await store.writer {
            return .result(dialog: "\(writer.name) does the writing. This device is up to date with it.")
        }
        return .result(dialog: IntentDialog(stringLiteral: Self.summary(results.filter { !$0.isElsewhere })))
    }

    /// What the shortcut says when it finishes. Reports what changed rather than
    /// "done", because the useful question after a manual sync is whether it
    /// actually moved anything.
    static func summary(_ results: [MirrorResult]) -> String {
        let failed = results.filter { $0.error != nil }
        if !failed.isEmpty {
            let names = failed.map { $0.name }.joined(separator: ", ")
            return failed.count == 1
                ? "\(names) failed to sync: \(failed[0].error ?? "unknown error")."
                : "\(failed.count) mirrors failed to sync: \(names)."
        }
        let created = results.reduce(0) { $0 + $1.created }
        let updated = results.reduce(0) { $0 + $1.updated }
        let deleted = results.reduce(0) { $0 + $1.deleted }
        if created == 0 && updated == 0 && deleted == 0 {
            return results.count == 1 ? "1 mirror checked, nothing to change."
                                      : "\(results.count) mirrors checked, nothing to change."
        }
        var bits: [String] = []
        if created > 0 { bits.append("\(created) added") }
        if updated > 0 { bits.append("\(updated) updated") }
        if deleted > 0 { bits.append("\(deleted) removed") }
        return bits.joined(separator: ", ") + "."
    }
}

/// Offers the action in Shortcuts and to Siri without the user building anything
/// first. The phrases must contain `\(.applicationName)`; Apple rejects
/// providers whose phrases do not.
struct CalMirrorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SyncNowIntent(),
            phrases: ["Sync my calendars with \(.applicationName)",
                      "Sync \(.applicationName) now"],
            shortTitle: "Sync Now",
            systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(
            intent: SendTimesIntent(),
            phrases: ["Send times with \(.applicationName)",
                      "When am I free in \(.applicationName)"],
            shortTitle: "Send Times",
            systemImageName: "text.bubble")
    }
}
