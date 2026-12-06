public import Foundation

/// An app Frog pastes into, captured before a Frog panel opened (or the app in front when the paste starts).
public struct PasteTarget: Sendable, Equatable {
    public var pid: pid_t
    public var bundleID: String?
    public var name: String?
    public var bundleURL: URL?
    /// The window-server number of its front window when captured. A paste refuses to go into another window.
    public var windowID: UInt32?

    public init(pid: pid_t, bundleID: String?, name: String? = nil, bundleURL: URL? = nil, windowID: UInt32? = nil) {
        self.pid = pid; self.bundleID = bundleID; self.name = name; self.bundleURL = bundleURL; self.windowID = windowID
    }
}

/// What an app's bundle says about how it is built, read from its files (never by asking the app).
public struct AppTraits: Sendable, Equatable {
    /// Contents/Frameworks holds a framework with Chromium's helper apps (Chrome, Helium, Arc, Electron, CEF apps).
    public var builtOnChromium: Bool
    /// Contents/Frameworks holds `Electron Framework.framework`.
    public var builtOnElectron: Bool
    /// Ships a Java runtime (JetBrains IDEs, Android Studio, other Swing and AWT apps).
    public var builtOnJava: Bool

    public init(builtOnChromium: Bool = false, builtOnElectron: Bool = false, builtOnJava: Bool = false) {
        self.builtOnChromium = builtOnChromium; self.builtOnElectron = builtOnElectron; self.builtOnJava = builtOnJava
    }
}

/// How an app family wants to be pasted into.
public enum AppFamily: String, Sendable, Equatable, CaseIterable {
    /// AppKit, SwiftUI, Catalyst. Fields are visible to Accessibility; the Edit menu works.
    case native
    /// Chrome, Helium, Arc, Brave, Edge and other Chromium browsers. They hide their text fields from
    /// Accessibility unless a screen reader is on, so Frog cannot see the field and must not require one.
    case chromium
    /// Slack, VS Code, Cursor, Claude, Discord, Notion, Obsidian. Fields hidden like Chromium's; a busy renderer can
    /// read the pasteboard late.
    case electron
    /// JetBrains IDEs and other Java apps. AWT reads keys from the HID event stream; events posted to the process
    /// and Accessibility menu presses are unreliable there.
    case java
    /// Terminal, iTerm, Ghostty, Warp, kitty, Alacritty. Fine with the Edit menu.
    case terminal
}

/// Where a synthesised key event enters the system.
public enum KeyRoute: String, Sendable, Equatable {
    /// `CGEvent.postToPid` with a private event source: only the target sees it, and keys the person still holds do
    /// not mix in. The old clipboard history's route.
    case process
    /// `CGEvent.post(tap: .cghidEventTap)`, as if typed: whatever is frontmost gets it. The old dictation's route,
    /// and the one Java apps need. Frog checks the target is frontmost right before.
    case session
}

/// How to paste into one family: activation, waits, and the command to send.
public struct PasteStrategy: Sendable, Equatable {
    public enum Command: Sendable, Equatable {
        /// Press the app's own Edit ▸ Paste through Accessibility; if there is none, post ⌘V.
        case menuThenKey
        /// Post ⌘V only.
        case keyOnly
    }

    public var family: AppFamily
    public var command: Command
    public var route: KeyRoute
    /// Bring the target forward even when it already is. A closing non-activating Frog panel can keep keyboard focus
    /// while its app stays frontmost; activating hands focus back to the window.
    public var activateAlways: Bool
    /// The longest wait for the target to become frontmost after activating.
    public var frontmostTimeout: Duration
    /// After the target is frontmost, for keyboard focus to land in its window.
    public var settle: Duration
    /// Between key down and key up.
    public var keyGap: Duration
    /// When the clipboard may be put back after the menu's Paste ran (the app has read it by then).
    public var restoreAfterMenu: Duration
    /// When the clipboard may be put back after a posted ⌘V, which the app handles whenever it gets to it.
    public var restoreAfterKey: Duration

    public init(family: AppFamily, command: Command, route: KeyRoute, activateAlways: Bool, frontmostTimeout: Duration,
                settle: Duration, keyGap: Duration, restoreAfterMenu: Duration, restoreAfterKey: Duration) {
        self.family = family; self.command = command; self.route = route; self.activateAlways = activateAlways
        self.frontmostTimeout = frontmostTimeout; self.settle = settle; self.keyGap = keyGap
        self.restoreAfterMenu = restoreAfterMenu; self.restoreAfterKey = restoreAfterKey
    }

    public static func `for`(_ family: AppFamily) -> PasteStrategy {
        switch family {
        case .native:
            PasteStrategy(family: .native, command: .menuThenKey, route: .process, activateAlways: true,
                          frontmostTimeout: .milliseconds(500), settle: .milliseconds(30), keyGap: .zero,
                          restoreAfterMenu: .milliseconds(300), restoreAfterKey: .milliseconds(600))
        case .chromium:
            // The old fix (06f0510): activate, about 60 ms for focus to leave the closed panel, then Paste. Never
            // require a visible field. Even a menu press hands off asynchronously to Chromium's renderer process, so
            // keep a conservative restore delay.
            PasteStrategy(family: .chromium, command: .menuThenKey, route: .process, activateAlways: true,
                          frontmostTimeout: .milliseconds(700), settle: .milliseconds(60), keyGap: .milliseconds(5),
                          restoreAfterMenu: .milliseconds(1_000), restoreAfterKey: .milliseconds(1_200))
        case .electron:
            PasteStrategy(family: .electron, command: .menuThenKey, route: .process, activateAlways: true,
                          frontmostTimeout: .milliseconds(700), settle: .milliseconds(80), keyGap: .milliseconds(5),
                          restoreAfterMenu: .milliseconds(1_200), restoreAfterKey: .milliseconds(1_500))
        case .java:
            PasteStrategy(family: .java, command: .keyOnly, route: .session, activateAlways: true,
                          frontmostTimeout: .milliseconds(800), settle: .milliseconds(150), keyGap: .milliseconds(15),
                          restoreAfterMenu: .milliseconds(800), restoreAfterKey: .milliseconds(1_000))
        case .terminal:
            PasteStrategy(family: .terminal, command: .menuThenKey, route: .process, activateAlways: true,
                          frontmostTimeout: .milliseconds(500), settle: .milliseconds(40), keyGap: .zero,
                          restoreAfterMenu: .milliseconds(300), restoreAfterKey: .milliseconds(800))
        }
    }

    public func restoreDelay(viaMenu: Bool) -> Duration { viaMenu ? restoreAfterMenu : restoreAfterKey }
}

/// Picks the family for an app: known bundle IDs first, then what its bundle is built on.
public enum PasteStrategySelector {
    public static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "net.imput.helium", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly", "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.operasoftware.OperaGX", "ai.perplexity.comet", "com.sigmaos.sigmaos.macos", "com.naver.Whale",
        "ru.yandex.desktop.yandex-browser",
    ]
    public static let electronApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.hnc.Discord", "notion.id", "md.obsidian",
        "com.anthropic.claudefordesktop", "com.figma.Desktop", "com.linear", "com.github.GitHubClient",
        "com.spotify.client", "com.electron.logseq", "com.bitwarden.desktop", "WhatsApp", "net.whatsapp.WhatsApp",
        "com.microsoft.teams2", "us.zoom.xos.electron",
    ]
    public static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "dev.warp.Warp-Preview", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "co.zeit.hyper",
        "com.github.wez.wezterm", "dev.commandline.waveterm", "org.tabby",
    ]
    public static let javaPrefixes = ["com.jetbrains.", "com.google.android.studio", "org.netbeans.", "com.install4j."]

    public static func family(bundleID: String?, traits: AppTraits) -> AppFamily {
        if let id = bundleID {
            if terminals.contains(id) { return .terminal }
            if chromiumBrowsers.contains(id) { return .chromium }
            if electronApps.contains(id) { return .electron }
            if javaPrefixes.contains(where: { id.hasPrefix($0) }) { return .java }
        }
        if traits.builtOnJava { return .java }
        if traits.builtOnElectron { return .electron }
        if traits.builtOnChromium { return .chromium }
        return .native
    }

    public static func strategy(bundleID: String?, traits: AppTraits) -> PasteStrategy {
        .for(family(bundleID: bundleID, traits: traits))
    }
}
