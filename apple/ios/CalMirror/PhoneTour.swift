#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// `-CalMirrorFixture -PhoneTour <dir>`: the app photographs its own rule and
/// iCloud screens from the invented setup, writes them to a folder on the
/// machine running the simulator, and exits.
///
/// One launch for everything, because each `simctl` call on a hosted runner may
/// be the one that never returns.
@MainActor
enum PhoneTour {
    static var folder: String? {
        let args = ProcessInfo.processInfo.arguments
        guard MacFixture.isRequested, let i = args.firstIndex(of: "-PhoneTour"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func start(_ folder: String) {
        Task {
            var window: UIWindow?
            while window == nil {
                try? await Task.sleep(for: .milliseconds(300))
                window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
            }
            guard let window else { return }
            // Taller than a phone, so that a whole screen is in the picture.
            window.frame.size.height = 1300
            for (look, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                window.overrideUserInterfaceStyle = style
                for screen in ["main", "welcome", "rule", "rule-off", "mirror", "cloud"] {
                    MacFixture.toured = screen
                    window.rootViewController = UIHostingController(rootView: ContentView()
                        .environmentObject(Store())
                        .environmentObject(RequestNotificationDelegate()))
                    try? await Task.sleep(for: .seconds(1.5))
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 2
                    let picture = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    do {
                        try picture.write(to: URL(fileURLWithPath: folder).appendingPathComponent("phone-\(screen)-\(look).png"))
                        print("\(screen) \(look)")
                    } catch { print("\(screen) \(look): \(error)") }
                }
            }
            print("TOUR DONE")
            exit(0)
        }
    }
}
#endif
