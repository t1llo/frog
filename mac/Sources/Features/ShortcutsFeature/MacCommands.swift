public import Foundation
public import FrogCore
import Darwin

/// The Mac commands Shortcuts offers as actions, for a key of their own and for the command bar: folders,
/// System Settings panes, the screenshot controls, locking the screen and hiding the current app.
///
/// The old app's menu commands (Undo, Redo, Cut, Copy, Paste, Select All, Find) are not here: they pressed the
/// front app's own menu item, which its own shortcut already does, and ⌘C/⌘V/⌘X/⌘Z/⌘A can't be global shortcuts.
public enum MacCommand: String, CaseIterable, Sendable {
    case lockScreen
    case openHome, openDesktop, openDocuments, openDownloads, openApplications, openUtilities, openLibrary
    case systemSettings, wifiSettings, bluetoothSettings, displaySettings, soundSettings
    case keyboardSettings, trackpadSettings, accessibilitySettings, privacySettings, notificationSettings, storageSettings
    case screenshot, hideApplication

    public static let prefix = "shortcuts.mac."

    public var actionID: ActionID { ActionID(rawValue: Self.prefix + rawValue) }

    public init?(actionID: ActionID) {
        guard actionID.rawValue.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(actionID.rawValue.dropFirst(Self.prefix.count)))
    }

    public var title: String {
        switch self {
        case .lockScreen: "Lock screen"
        case .openHome: "Open home folder"
        case .openDesktop: "Open Desktop folder"
        case .openDocuments: "Open Documents folder"
        case .openDownloads: "Open Downloads folder"
        case .openApplications: "Open Applications folder"
        case .openUtilities: "Open Utilities folder"
        case .openLibrary: "Open Library folder"
        case .systemSettings: "Open System Settings"
        case .wifiSettings: "Wi-Fi settings"
        case .bluetoothSettings: "Bluetooth settings"
        case .displaySettings: "Display settings"
        case .soundSettings: "Sound settings"
        case .keyboardSettings: "Keyboard settings"
        case .trackpadSettings: "Trackpad settings"
        case .accessibilitySettings: "Accessibility settings"
        case .privacySettings: "Privacy & Security settings"
        case .notificationSettings: "Notification settings"
        case .storageSettings: "Storage settings"
        case .screenshot: "Screenshot controls"
        case .hideApplication: "Hide current app"
        }
    }

    /// Where it takes effect, shown under its title.
    public var scope: String {
        switch self {
        case .openHome, .openDesktop, .openDocuments, .openDownloads, .openApplications, .openUtilities, .openLibrary:
            "Finder"
        case .systemSettings, .wifiSettings, .bluetoothSettings, .displaySettings, .soundSettings, .keyboardSettings,
             .trackpadSettings, .accessibilitySettings, .privacySettings, .notificationSettings, .storageSettings:
            "System Settings"
        case .lockScreen, .screenshot: "Mac"
        case .hideApplication: "Current app"
        }
    }

    public var symbol: String {
        switch self {
        case .lockScreen: "lock.fill"
        case .openHome: "house"
        case .openDesktop: "desktopcomputer"
        case .openDocuments: "doc.text"
        case .openDownloads: "arrow.down.to.line"
        case .openApplications: "square.grid.2x2"
        case .openUtilities: "wrench.and.screwdriver"
        case .openLibrary: "folder"
        case .systemSettings, .storageSettings: "gearshape"
        case .wifiSettings: "wifi"
        case .bluetoothSettings: "antenna.radiowaves.left.and.right"
        case .displaySettings: "display"
        case .soundSettings: "speaker.wave.2"
        case .keyboardSettings: "keyboard"
        case .trackpadSettings: "rectangle.and.hand.point.up.left"
        case .accessibilitySettings: "accessibility"
        case .privacySettings: "hand.raised"
        case .notificationSettings: "bell"
        case .screenshot: "camera.viewfinder"
        case .hideApplication: "eye.slash"
        }
    }

    var keywords: [String] {
        switch self {
        case .lockScreen: ["lock", "sleep", "away"]
        case .hideApplication: ["hide", "app"]
        case .screenshot: ["screenshot", "capture", "screen", "record"]
        default: [scope.lowercased()]
        }
    }

    /// What opening it means: a folder or a System Settings pane, or nil for a command that isn't a place.
    public var destination: URL? {
        let files = FileManager.default
        switch self {
        case .openHome: return files.homeDirectoryForCurrentUser
        case .openDesktop: return files.urls(for: .desktopDirectory, in: .userDomainMask).first
        case .openDocuments: return files.urls(for: .documentDirectory, in: .userDomainMask).first
        case .openDownloads: return files.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case .openApplications: return URL(fileURLWithPath: "/Applications", isDirectory: true)
        case .openUtilities: return URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        case .openLibrary: return files.urls(for: .libraryDirectory, in: .userDomainMask).first
        case .systemSettings: return URL(string: "x-apple.systempreferences:")
        case .wifiSettings: return Self.pane("com.apple.wifi-settings-extension")
        case .bluetoothSettings: return Self.pane("com.apple.BluetoothSettings")
        case .displaySettings: return Self.pane("com.apple.Displays-Settings.extension")
        case .soundSettings: return Self.pane("com.apple.Sound-Settings.extension")
        case .keyboardSettings: return Self.pane("com.apple.Keyboard-Settings.extension")
        case .trackpadSettings: return Self.pane("com.apple.Trackpad-Settings.extension")
        case .accessibilitySettings: return Self.pane("com.apple.Accessibility-Settings.extension")
        case .privacySettings: return Self.pane("com.apple.settings.PrivacySecurity.extension")
        case .notificationSettings: return Self.pane("com.apple.Notifications-Settings.extension")
        case .storageSettings: return Self.pane("com.apple.settings.Storage")
        case .screenshot: return URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app", isDirectory: true)
        case .lockScreen, .hideApplication: return nil
        }
    }

    private static func pane(_ id: String) -> URL? { URL(string: "x-apple.systempreferences:" + id) }
}

/// Locks the screen as the Apple menu's Lock Screen does. Off the main actor: it can take a moment.
enum ScreenLock {
    enum Failure: Error { case unavailable }

    static func lock() async throws {
        try await Task.detached(priority: .userInitiated) { try lockNow() }.value
    }

    private nonisolated static func lockNow() throws {
        // The call behind the Apple menu's Lock Screen and ⌃⌘Q, in the login framework.
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let handle = dlopen(path, RTLD_LAZY) {
            defer { dlclose(handle) }
            if let symbol = dlsym(handle, "SACLockScreenImmediate") {
                typealias Lock = @convention(c) () -> Int32
                if unsafeBitCast(symbol, to: Lock.self)() == 0 { return }
            }
        }
        // Without it, sleeping the display locks a Mac that asks for the password at once (the default).
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw Failure.unavailable
        }
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
    }
}
