public import AppKit

/// The connected displays, in Accessibility coordinates and `DisplayInfo.ordered` order.
public enum DisplayReader {
    /// Reads `NSScreen`, which belongs to the main thread; it costs microseconds.
    @MainActor
    public static func current() -> [DisplayInfo] {
        let screens = NSScreen.screens
        let primaryTop = screens.first?.frame.maxY ?? 0
        return DisplayInfo.ordered(screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let uuid = number.flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            let id = uuid.flatMap { CFUUIDCreateString(nil, $0) as String? } ?? screen.localizedName
            return DisplayInfo(id: id, name: screen.localizedName,
                               frame: WindowGeometry.accessibilityRect(screen.frame, primaryTop: primaryTop),
                               visibleFrame: WindowGeometry.accessibilityRect(screen.visibleFrame, primaryTop: primaryTop))
        })
    }
}

/// The Desktop & Dock settings that decide where macOS itself puts windows (`com.apple.WindowManager`). Read only.
public struct MacWindowManagerSettings: Equatable, Sendable {
    /// Stage Manager is on and shows its strip on the left: layouts keep `WindowLayoutOptions.stageManagerInset` free.
    public var stageManager: Bool
    /// Dragging a window to a screen edge tiles it (macOS's own tiling, which competes with snapping).
    public var edgeTiling: Bool
    public var topEdgeTiling: Bool
    /// Holding Option while dragging tiles a window.
    public var optionAccelerator: Bool

    static var domain: CFString { "com.apple.WindowManager" as CFString }
    static let keys = ["GloballyEnabled", "EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag", "EnableTilingOptionAccelerator"]

    public init(stageManager: Bool = false, edgeTiling: Bool = true, topEdgeTiling: Bool = true, optionAccelerator: Bool = true) {
        self.stageManager = stageManager; self.edgeTiling = edgeTiling
        self.topEdgeTiling = topEdgeTiling; self.optionAccelerator = optionAccelerator
    }

    /// The stored values by key. Tiling is on until switched off (macOS 15 and later); Stage Manager off until on.
    public init(values: [String: Bool]) {
        self.init(stageManager: values[Self.keys[0]] ?? false, edgeTiling: values[Self.keys[1]] ?? true,
                  topEdgeTiling: values[Self.keys[2]] ?? true, optionAccelerator: values[Self.keys[3]] ?? true)
    }

    /// The current values. Stage Manager sends no event when switched, so read again before each action; it takes
    /// microseconds.
    public static func read() -> MacWindowManagerSettings {
        CFPreferencesAppSynchronize(domain)
        var values: [String: Bool] = [:]
        for key in keys {
            if let number = CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber { values[key] = number.boolValue }
        }
        return MacWindowManagerSettings(values: values)
    }

    /// System Settings → Desktop & Dock, where macOS's own tiling is switched off.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!
}
