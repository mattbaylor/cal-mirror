import AppIntents
import CalMirrorKit
import Foundation

/// "Send times" as a Shortcuts action and a Siri phrase, on iPhone, iPad and
/// Mac — and, on macOS 26, in Spotlight's actions. Returns the line so a
/// shortcut can hand it straight to Messages or Mail; the dialog is the
/// same line, so Siri reads it back.
///
/// Through the store, like `SyncNowIntent`.
struct SendTimesIntent: AppIntent {
    static var title: LocalizedStringResource = "Send Times"
    static var description = IntentDescription(
        "Your next three free times as a line of text, in your time zone, with your request page's link if you have one.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let store = await Store.shared
        guard await store.wake() else {
            return .result(value: "", dialog: "Calendar Mirror doesn't have calendar access yet. Open the app once to allow it.")
        }
        if let missing = await store.missingBlocking.first {
            return .result(value: "", dialog: IntentDialog(stringLiteral: await store.cannotTellTimes(missing)))
        }
        guard let line = await store.sendTimesLine() else {
            let days = await store.requestPage.policy.horizonDays
            return .result(value: "", dialog: IntentDialog(stringLiteral: String(format: RequestCopy.SendTimes.empty, days)))
        }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}
