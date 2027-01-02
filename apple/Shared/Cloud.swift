import Foundation
import CalMirrorKit
#if os(macOS)
import IOKit
#else
import UIKit
#endif

/// This app's corner of the owner's iCloud: a dictionary that is the same on
/// all their devices. Nothing in it reaches us.
///
/// Without the iCloud entitlement `synchronize` says no, and the app then works
/// alone, as it did before 2.2.
@MainActor
final class Cloud {
    private let store = NSUbiquitousKeyValueStore.default
    private(set) lazy var isAvailable = store.synchronize()

    /// What this device last agreed with iCloud about.
    var state: SyncState { didSet { if state != oldValue { try? state.save(to: url) } } }
    private let url: URL
    private var token: NSObjectProtocol?

    init(url: URL) {
        self.url = url
        let id = Self.deviceID()
        // One written under another id came with a backup from another device.
        state = SyncState.load(from: url).flatMap { $0.device == id ? $0 : nil } ?? SyncState(device: id)
    }

    /// The owner's switch. On unless turned off.
    var isWanted: Bool {
        get { !UserDefaults.standard.bool(forKey: "cloudOff") }
        set { UserDefaults.standard.set(!newValue, forKey: "cloudOff") }
    }
    var isOn: Bool { isWanted && isAvailable }

    var items: [String: Data] { store.dictionaryRepresentation.compactMapValues { $0 as? Data } }

    func write(_ items: [String: Data]) {
        for (key, data) in items { store.set(data, forKey: key) }
        if !items.isEmpty { store.synchronize() }
    }

    func pull() { if isOn { store.synchronize() } }

    /// Another device wrote something, or the first download has arrived.
    func observe(_ onChange: @escaping @MainActor () -> Void) {
        guard token == nil else { return }
        token = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main) { [weak self] note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                // Somebody else's iCloud: what was agreed with the last one
                // says nothing about it.
                if reason == NSUbiquitousKeyValueStoreAccountChange, let self { self.startOver() }
                onChange()
            }
        }
    }

    func startOver() { state = SyncState(device: state.device) }

    // MARK: Devices

    var devices: [DeviceRecord] {
        items.compactMap { key, data in
            guard case .device? = SyncKey(key) else { return nil }
            return try? JSONDecoder().decode(DeviceRecord.self, from: data)
        }
    }

    /// Say that this device is here, and forget ones long gone.
    func announce(_ me: DeviceRecord, now: Date) {
        let known = devices
        if me.isWorthWriting(over: known.first { $0.id == me.id }), let data = try? JSONEncoder().encode(me) {
            write([SyncKey.device(me.id).string: data])
        }
        for d in known where d.id != me.id && now.timeIntervalSince(d.seen) > Runner.forget {
            store.removeObject(forKey: SyncKey.device(d.id).string)
        }
    }

    /// So that the others take over at once and not in two hours.
    func leave() {
        store.removeObject(forKey: SyncKey.device(state.device).string)
        store.synchronize()
        startOver()
    }

    static var platform: DeviceRecord.Platform {
        #if os(macOS)
        return .mac
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #endif
    }

    static var deviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    /// "This iPhone", in a sentence.
    static var here: String {
        switch platform {
        case .mac: return "this Mac"
        case .iPhone: return "this iPhone"
        case .iPad: return "this iPad"
        }
    }

    /// Kept for good, unless a backup or a migration put it on other hardware.
    /// Two devices with one id would both take themselves for the one that
    /// writes.
    private static func deviceID() -> String {
        let defaults = UserDefaults.standard, hardware = hardwareID()
        if let id = defaults.string(forKey: "cloudDevice") {
            let was = defaults.string(forKey: "cloudHardware")
            // Not readable yet, before the first unlock after a restart.
            if hardware == nil || was == hardware { return id }
            if was == nil { defaults.set(hardware, forKey: "cloudHardware"); return id }
        }
        let id = DeviceRecord.newID(platform)
        defaults.set(id, forKey: "cloudDevice")
        defaults.set(hardware, forKey: "cloudHardware")
        return id
    }

    /// Compared here and never sent anywhere.
    private static func hardwareID() -> String? {
        #if os(macOS)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        #else
        return UIDevice.current.identifierForVendor?.uuidString
        #endif
    }
}
