public import Foundation
import AppKit
import ApplicationServices
import Carbon
import Synchronization

/// What the paster asks the Mac. The live one asks AppKit, the window server and Accessibility (with timeouts, never
/// on the main actor except for activation and the keyboard layout); tests pass a fake that records every call.
public protocol PasteSystem: Sendable {
    var ownPID: pid_t { get }
    /// Frog may post events and use Accessibility.
    func isTrusted() -> Bool
    func frontmostApp() async -> PasteTarget?
    func frontmostPID() async -> pid_t?
    /// The window-server number of the app's frontmost normal window.
    func frontWindowID(pid: pid_t) -> UInt32?
    func activate(pid: pid_t) async
    /// Secure keyboard entry is on anywhere.
    func isSecureInputEnabled() -> Bool
    /// True when the focused element is a password field, false when it is another element, nil when the app does
    /// not say (Chromium and Electron hide their fields: that is not a reason to refuse).
    func focusedFieldIsSecure(pid: pid_t) -> Bool?
    /// Presses the app's enabled menu item for ⌘ plus `character` (Edit ▸ Paste for "v"). True when it was pressed.
    func pressMenuCommand(_ character: Character, pid: pid_t) async -> Bool
    /// Physical modifier keys are down.
    func modifiersHeld() -> Bool
    /// The key code that types `letter` with ⌘ on the current layout.
    func keyCode(for letter: Character, fallback: UInt16) async -> UInt16
    func traits(of target: PasteTarget) -> AppTraits
}

public struct LivePasteSystem: PasteSystem {
    /// Longest wait for one Accessibility answer. A hung app makes one paste fail, never Frog hang.
    public static let axTimeout: Float = 0.15

    private static let menuPressQueue = DispatchQueue(label: "xyz.beffa.frog.paste.menu-press", qos: .userInitiated)
    private let traitsCache = TraitsCache()

    public init() {}

    public var ownPID: pid_t { ProcessInfo.processInfo.processIdentifier }

    public func isTrusted() -> Bool { AXIsProcessTrusted() }

    public func frontmostApp() async -> PasteTarget? {
        let app = await MainActor.run { () -> PasteTarget? in
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return PasteTarget(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName,
                               bundleURL: app.bundleURL)
        }
        guard var app else { return nil }
        app.windowID = frontWindowID(pid: app.pid)
        return app
    }

    public func frontmostPID() async -> pid_t? {
        await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    public func frontWindowID(pid: pid_t) -> UInt32? {
        // From the window server, so the app itself is not asked anything. Front to back, normal windows only.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return windows.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }.flatMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    }

    public func activate(pid: pid_t) async {
        await MainActor.run { _ = NSRunningApplication(processIdentifier: pid)?.activate(options: []) }
    }

    public func isSecureInputEnabled() -> Bool { IsSecureEventInputEnabled() }

    public func focusedFieldIsSecure(pid: pid_t) -> Bool? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.axTimeout)
        guard let focused = AX.element(application, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, Self.axTimeout)
        return AX.string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
    }

    public func pressMenuCommand(_ character: Character, pid: pid_t) async -> Bool {
        // AXUIElementPerformAction can block up to the default 6 s messaging timeout on a slow app; run off the Swift
        // cooperative thread pool so other async work is never starved.
        await withCheckedContinuation { continuation in
            Self.menuPressQueue.async {
                continuation.resume(returning: Self.pressMenuCommandSynchronously(character, pid: pid))
            }
        }
    }

    private static func pressMenuCommandSynchronously(_ character: Character, pid: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.axTimeout)
        guard let bar = AX.element(application, kAXMenuBarAttribute),
              let item = MenuCommandSearch.find(character: String(character).lowercased(), modifiers: 0, under: bar,
                                                depthLimit: 4, reader: .live) else { return false }
        // A press that outlasts a short timeout reports failure although the app may still carry it out, and a key
        // sent in its place would then paste twice. So the press waits as long as macOS waits by default.
        AXUIElementSetMessagingTimeout(item, 0)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    public func modifiersHeld() -> Bool {
        // Physical keys, not flags left on synthetic events: shift, control, option, command (both sides), fn.
        [56, 60, 59, 62, 58, 61, 55, 54, 63].contains { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    }

    public func keyCode(for letter: Character, fallback: UInt16) async -> UInt16 {
        await MainActor.run { CommandKey.liveCode(for: letter, fallback: fallback) }
    }

    public func traits(of target: PasteTarget) -> AppTraits {
        guard let url = target.bundleURL else { return AppTraits() }
        return traitsCache.traits(of: url)
    }
}

/// Bundle traits by app URL, read from disk once per app.
final class TraitsCache: Sendable {
    private let cache = Mutex<[URL: AppTraits]>([:])

    func traits(of app: URL) -> AppTraits {
        if let known = cache.withLock({ $0[app] }) { return known }
        let found = Self.read(app)
        cache.withLock { $0[app] = found }
        return found
    }

    static func read(_ app: URL) -> AppTraits {
        let files = FileManager.default
        let frameworks = app.appendingPathComponent("Contents/Frameworks")
        let names = (try? files.contentsOfDirectory(atPath: frameworks.path)) ?? []
        let chromium = names.contains { name in
            name.hasSuffix(".framework")
                && files.fileExists(atPath: frameworks.appendingPathComponent(name).appendingPathComponent("Versions/Current/Helpers").path)
        }
        let electron = names.contains("Electron Framework.framework")
        let java = ["Contents/jbr", "Contents/Java", "Contents/PlugIns/jdk", "Contents/runtime"].contains {
            files.fileExists(atPath: app.appendingPathComponent($0).path)
        }
        return AppTraits(builtOnChromium: chromium || electron, builtOnElectron: electron, builtOnJava: java)
    }
}

/// Small Accessibility readers.
enum AX {
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }
    static func bool(_ element: AXUIElement, _ name: String) -> Bool? { (attribute(element, name) as? NSNumber)?.boolValue }
}

/// Finds the enabled menu item for a keyboard command below a menu bar. Generic over the element so tests can walk a
/// fake menu.
public enum MenuCommandSearch {
    /// What the search asks of one menu element.
    public struct Reader<Element> {
        public var prepare: (Element) -> Void
        public var role: (Element) -> String?
        public var character: (Element) -> String?
        public var modifiers: (Element) -> Int?
        public var enabled: (Element) -> Bool?
        public var children: (Element) -> [Element]?

        public init(prepare: @escaping (Element) -> Void = { _ in }, role: @escaping (Element) -> String?,
                    character: @escaping (Element) -> String?, modifiers: @escaping (Element) -> Int?,
                    enabled: @escaping (Element) -> Bool?, children: @escaping (Element) -> [Element]?) {
            self.prepare = prepare; self.role = role; self.character = character; self.modifiers = modifiers
            self.enabled = enabled; self.children = children
        }
    }

    public static let menuItemRole = "AXMenuItem"

    /// Whether `element` is the enabled item for ⌘ plus `character` with exactly `modifiers` (0 = ⌘ alone).
    public static func matches<Element>(_ element: Element, character: String, modifiers: Int, reader: Reader<Element>) -> Bool {
        reader.role(element) == menuItemRole && reader.character(element)?.lowercased() == character
            && reader.modifiers(element) == modifiers && reader.enabled(element) == true
    }

    /// Depth first in the order menus are shown, so the Edit menu on the left comes before a long Bookmarks menu.
    /// Gives up after `elementLimit` elements or `seconds`.
    public static func find<Element>(character: String, modifiers: Int, under root: Element, depthLimit: Int,
                                     elementLimit: Int = 1_000, seconds: TimeInterval = 0.75, reader: Reader<Element>,
                                     now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> Element? {
        var pending = [(root, 0)]
        var visited = 0
        let deadline = now() + seconds
        while let (element, depth) = pending.popLast(), visited < elementLimit, now() < deadline {
            visited += 1
            reader.prepare(element)
            if matches(element, character: character, modifiers: modifiers, reader: reader) { return element }
            if depth < depthLimit, let children = reader.children(element) {
                pending.append(contentsOf: children.prefix(elementLimit - visited).reversed().map { ($0, depth + 1) })
            }
        }
        return nil
    }
}

extension MenuCommandSearch.Reader where Element == AXUIElement {
    static var live: Self {
        .init(prepare: { AXUIElementSetMessagingTimeout($0, LivePasteSystem.axTimeout) },
              role: { AX.string($0, kAXRoleAttribute) },
              character: { AX.string($0, kAXMenuItemCmdCharAttribute) },
              modifiers: { (AX.attribute($0, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue },
              enabled: { AX.bool($0, kAXEnabledAttribute) },
              children: { AX.attribute($0, kAXChildrenAttribute) as? [AXUIElement] })
    }
}
