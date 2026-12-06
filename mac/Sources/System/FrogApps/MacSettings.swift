public import Foundation
import IOKit.ps
import UniformTypeIdentifiers

/// A System Settings pane (or one anchor inside one) to search and open. Opening only navigates: it never changes a
/// setting.
public struct SystemSetting: Hashable, Sendable, Identifiable {
    /// `mac-setting:<pane>[?anchor]`, as the old command bar named them, so learned choices carry over.
    public var id: String { "mac-setting:\(paneID)" + (anchor.map { "?" + $0 } ?? "") }
    public let paneID: String
    public let anchor: String?
    public let title: String
    /// Search words beyond the title: the built-in ones, then the pane's own search terms on this Mac.
    public private(set) var keywords: String
    /// Other names the pane is found under as a whole, such as "dark mode" for Appearance.
    public private(set) var aliases: [String]
    /// An SF Symbol, drawn until the pane's own icon is known.
    public let symbol: String
    /// The URLs to try, in order: the anchor, the pane, its legacy pane, then System Settings itself.
    public let destinations: [URL]
    /// The pane's own icon on this Mac; nil draws the System Settings icon.
    public private(set) var icon: SystemSettingIcon?

    public init(paneID: String, title: String, keywords: String = "", aliases: [String] = [], symbol: String = "gearshape",
                anchor: String? = nil, legacyPaneID: String? = nil) {
        self.paneID = paneID
        self.anchor = anchor
        self.title = title
        self.keywords = "mac macos system settings preferences " + keywords
        self.aliases = aliases
        self.symbol = symbol
        let suffix = anchor.map { "?" + $0 } ?? ""
        // The legacy security pane owns the stable Privacy_* anchors.
        let route = anchor == nil ? paneID : legacyPaneID ?? paneID
        var paths = [route + suffix]
        if route != paneID || anchor != nil { paths.append(paneID) } else if let legacyPaneID { paths.append(legacyPaneID) }
        paths.append("")
        destinations = paths.compactMap { URL(string: "x-apple.systempreferences:" + $0) }
    }

    /// The pane as this Mac describes it: its own search terms and its localised name as another alias.
    public func includingSearchTerms(_ words: String, localizedTitle: String) -> SystemSetting {
        var enriched = self
        if !words.isEmpty { enriched.keywords += " " + words }
        if !localizedTitle.isEmpty, localizedTitle != title, !aliases.contains(localizedTitle) { enriched.aliases.append(localizedTitle) }
        return enriched
    }

    public func withIcon(_ icon: SystemSettingIcon?) -> SystemSetting {
        var drawn = self
        drawn.icon = icon
        return drawn
    }
}

/// Where System Settings takes a pane's sidebar icon from.
public enum SystemSettingIcon: Hashable, Sendable {
    /// The extension's own icon, which Finder draws from its `CFBundleIcons` or icon file.
    case bundle(path: String)
    /// A system icon type, for panes whose icon depends on the Mac, such as Battery.
    case type(identifier: String)

    private static let typePrefix = "uttype:"

    /// One string per icon, for an icon cache. A bundle path is absolute, so it never begins with the type prefix.
    public var key: String {
        switch self {
        case .bundle(let path): path
        case .type(let identifier): Self.typePrefix + identifier
        }
    }

    /// The icon type a key names, or nil for a file path.
    public static func typeIdentifier(fromKey key: String) -> String? {
        key.hasPrefix(typePrefix) ? String(key.dropFirst(typePrefix.count)) : nil
    }

    /// Reads a settings extension's Info.plist. `facts` answers the conditions a pane's alternative icons depend on,
    /// such as `powersource.battery`; `hasType` whether this Mac declares the icon type an alternative names (one it
    /// does not would draw as a blank document). Nil when the extension carries only the shared placeholder named
    /// `icon`, which Finder draws as a generic plug-in brick.
    public static func resolve(info: [String: Any], bundlePath: String, facts: [String: Bool],
                               hasType: (String) -> Bool) -> SystemSettingIcon? {
        let attributes = (info["EXAppExtensionAttributes"] as? [String: Any])?["SettingsExtensionAttributes"] as? [String: Any]
        for representation in attributes?["representations"] as? [[String: Any]] ?? [] {
            guard let identifier = representation["sidebar-iconUTTypeIdentifier"] as? String, !identifier.isEmpty,
                  let predicate = representation["predicate"] as? String, holds(predicate, facts: facts) == true,
                  hasType(identifier) else { continue }
            return .type(identifier: identifier)
        }
        if info["CFBundleIcons"] != nil || (info["CFBundleIconName"] as? String)?.isEmpty == false { return .bundle(path: bundlePath) }
        if let file = info["CFBundleIconFile"] as? String, !file.isEmpty, file != "icon" { return .bundle(path: bundlePath) }
        return nil
    }

    /// Only the `name == YES` and `name != YES` forms Apple uses; nil for anything else or an unknown name.
    static func holds(_ predicate: String, facts: [String: Bool]) -> Bool? {
        let parts = predicate.split(separator: " ").map(String.init)
        guard parts.count == 3, let fact = facts[parts[0]], ["YES", "NO"].contains(parts[2]) else { return nil }
        let expected = parts[2] == "YES"
        switch parts[1] {
        case "==": return fact == expected
        case "!=": return fact != expected
        default: return nil
        }
    }
}

public enum SystemSettingsCatalog {
    /// What a pane without an icon of its own shows.
    public static let fallbackIconPath = "/System/Applications/System Settings.app"

    /// Ready without disk access. The panes this Mac has enrich it later (`MacSettingsDiscovery`).
    public static let defaults: [SystemSetting] = {
        func pane(_ id: String, _ title: String, _ words: String, _ aliases: [String] = [], _ symbol: String = "gearshape",
                  legacy: String? = nil) -> SystemSetting {
            SystemSetting(paneID: id, title: title, keywords: words, aliases: aliases, symbol: symbol, legacyPaneID: legacy)
        }
        let privacy = "com.apple.settings.PrivacySecurity.extension"
        func permission(_ anchor: String, _ title: String, _ words: String, _ aliases: [String]) -> SystemSetting {
            SystemSetting(paneID: privacy, title: title, keywords: "privacy security permission access allow apps " + words,
                          aliases: aliases, symbol: "hand.raised", anchor: anchor, legacyPaneID: "com.apple.preference.security")
        }
        return [
            pane("com.apple.Wallpaper-Settings.extension", "Wallpaper", "desktop picture image photo background screensaver", ["desktop background", "desktop wallpaper", "desktop picture", "background"], "photo", legacy: "com.apple.preference.desktopscreeneffect"),
            pane("com.apple.Desktop-Settings.extension", "Desktop & Dock", "mission control spaces stage manager widgets icons hide size position minimize windows", ["desktop", "dock", "mission control", "stage manager", "desktop icons"], "dock.rectangle", legacy: "com.apple.preference.dock"),
            pane("com.apple.wifi-settings-extension", "Wi-Fi", "network internet wireless router hotspot ssid password connect connection", ["wifi", "wi fi", "wireless", "wireless network"], "wifi", legacy: "com.apple.preference.network"),
            pane("com.apple.Sound-Settings.extension", "Sound", "audio volume output input microphone speakers headphones alert effects mute", ["audio", "volume", "audio output", "audio input", "microphone input", "sound output", "sound input"], "speaker.wave.2", legacy: "com.apple.preference.sound"),
            pane(privacy, "Privacy & Security", "permissions access gatekeeper filevault firewall encryption apps location", ["privacy", "security", "app permissions"], "hand.raised", legacy: "com.apple.preference.security"),
            permission("Privacy_Accessibility", "Accessibility Permissions", "control computer assistive keyboard automation", ["accessibility permission", "accessibility permissions", "control my computer"]),
            permission("Privacy_ScreenCapture", "Screen Recording Permissions", "screen capture share sharing display recording audio", ["screen recording", "screen capture permission", "screen sharing permission"]),
            permission("Privacy_Microphone", "Microphone Permissions", "microphone mic recording audio input", ["microphone permission", "microphone permissions", "mic permission", "privacy microphone"]),
            permission("Privacy_Camera", "Camera Permissions", "camera webcam video facetime", ["camera", "webcam", "camera permission", "privacy camera"]),
            permission("Privacy_AllFiles", "Full Disk Access", "disk files folders drive filesystem", ["full disk access", "disk permission", "all files"]),
            permission("Privacy_FilesAndFolders", "Files & Folders Permissions", "documents downloads desktop files folders", ["files and folders", "file permissions", "folder permissions"]),
            permission("Privacy_LocationServices", "Location Services", "location gps maps find tracking", ["location", "location services", "location permission"]),
            permission("Privacy_Automation", "Automation Permissions", "apple events applescript control other apps", ["automation", "automation permission", "apple events"]),
            permission("Privacy_ListenEvent", "Input Monitoring", "keyboard mouse input monitoring listen event", ["input monitoring", "keyboard monitoring"]),
            permission("Privacy_Contacts", "Contacts Permissions", "contacts address book people", ["contacts permission", "contacts access"]),
            permission("Privacy_Calendars", "Calendars Permissions", "calendar events appointments", ["calendar permission", "calendar access"]),
            pane("com.apple.Displays-Settings.extension", "Displays", "monitor resolution brightness scaling refresh rate retina hdr night shift true tone color colour arrangement mirroring airplay", ["display", "screen brightness", "screen resolution", "night shift", "external monitor"], "display", legacy: "com.apple.preference.displays"),
            pane("com.apple.Appearance-Settings.extension", "Appearance", "dark light mode automatic accent highlight color colour theme sidebar icon size", ["dark mode", "light mode", "theme", "accent color"], "circle.lefthalf.filled", legacy: "com.apple.preference.general"),
            pane("com.apple.BluetoothSettings", "Bluetooth", "pair device connect wireless headphones keyboard mouse airpods", ["bluetooth devices", "pair headphones", "pair airpods"], "antenna.radiowaves.left.and.right", legacy: "com.apple.preferences.Bluetooth"),
            pane("com.apple.HeadphoneSettings", "Headphones", "airpods beats noise cancellation transparency spatial audio ear tips", ["airpods", "airpods settings", "headphone settings"], "headphones"),
            pane("com.apple.Network-Settings.extension", "Network", "internet ethernet connection ip address dns proxy proxies tcp dhcp firewall", ["internet", "ethernet", "dns", "ip address", "network connection"], "network", legacy: "com.apple.preference.network"),
            pane("com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension", "VPN", "virtual private network tunnel configuration connection", ["vpn connection", "virtual private network"], "network"),
            pane("com.apple.Notifications-Settings.extension", "Notifications", "notification alerts banners badges sounds preview permission", ["notification", "notification sounds", "notification previews"], "bell", legacy: "com.apple.preference.notifications"),
            pane("com.apple.Focus-Settings.extension", "Focus", "do not disturb dnd quiet sleep work notifications schedule", ["do not disturb", "dnd", "focus mode"], "moon"),
            pane("com.apple.Keyboard-Settings.extension", "Keyboard", "shortcuts key repeat delay function fn dictation input sources language text replacement backlight", ["keyboard shortcuts", "key repeat", "dictation", "keyboard language", "text replacement"], "keyboard", legacy: "com.apple.preference.keyboard"),
            pane("com.apple.Mouse-Settings.extension", "Mouse", "pointer cursor tracking speed acceleration scroll scrolling direction secondary right click", ["mouse speed", "mouse acceleration", "scroll direction", "right click"], "computermouse", legacy: "com.apple.preference.mouse"),
            pane("com.apple.Trackpad-Settings.extension", "Trackpad", "gestures tap click force touch tracking speed scroll scrolling direction swipe pinch", ["trackpad gestures", "tap to click", "three finger drag"], "hand.draw", legacy: "com.apple.preference.trackpad"),
            pane("com.apple.Accessibility-Settings.extension", "Accessibility", "vision voiceover zoom display contrast reduce motion spoken content hearing captions motor pointer control switch voice control", ["voiceover", "reduce motion", "increase contrast", "voice control"], "accessibility", legacy: "com.apple.preference.universalaccess"),
            pane("com.apple.ControlCenter-Settings.extension", "Control Center", "menu bar menubar icons clock battery percentage controls", ["control centre", "menu bar", "menu bar icons", "battery percentage"], "switch.2"),
            pane("com.apple.Lock-Screen-Settings.extension", "Lock Screen", "screensaver screen saver display sleep timeout password require idle inactivity", ["screen saver", "screensaver", "screen timeout", "lock screen password"], "lock"),
            pane("com.apple.Battery-Settings.extension", "Battery", "power energy low power mode charging health optimization sleep adapter", ["battery health", "low power mode", "energy saver", "charging"], "battery.75", legacy: "com.apple.preference.energysaver"),
            pane("com.apple.LoginItems-Settings.extension", "Login Items & Extensions", "startup background launch login open automatically extensions", ["login items", "startup apps", "background apps", "launch at login", "extensions"], "list.bullet", legacy: "com.apple.preferences.users"),
            pane("com.apple.Software-Update-Settings.extension", "Software Update", "macos update upgrade automatic beta security download install", ["updates", "macos update", "system update", "automatic updates"], "arrow.triangle.2.circlepath", legacy: "com.apple.preferences.softwareupdate"),
            pane("com.apple.settings.Storage", "Storage", "disk space free available drive capacity applications documents cleanup", ["disk space", "free space", "storage space", "disk usage"], "internaldrive"),
            pane("com.apple.Time-Machine-Settings.extension", "Time Machine", "backup backups restore disk automatic history", ["backup", "backups", "time machine backup"], "clock.arrow.circlepath", legacy: "com.apple.prefs.backup"),
            pane("com.apple.Sharing-Settings.extension", "Sharing", "file screen remote login ssh management printer internet computer name hostname", ["file sharing", "screen sharing", "remote login", "ssh", "computer name"], "square.and.arrow.up", legacy: "com.apple.preferences.sharing"),
            pane("com.apple.AirDrop-Handoff-Settings.extension", "AirDrop & Handoff", "continuity universal clipboard nearby iphone ipad receiving", ["airdrop", "handoff", "universal clipboard", "continuity"], "airplayaudio"),
            pane("com.apple.Date-Time-Settings.extension", "Date & Time", "clock timezone time zone automatic calendar format", ["date", "time zone", "timezone", "clock"], "clock", legacy: "com.apple.preference.datetime"),
            pane("com.apple.Localization-Settings.extension", "Language & Region", "language region locale translation temperature measurement units date format number format", ["language", "region", "language and region", "date format"], "globe", legacy: "com.apple.Localization"),
            pane("com.apple.SystemProfiler.AboutExtension", "About This Mac", "macos version serial model chip processor memory ram warranty", ["about", "mac version", "serial number", "memory", "processor"], "info.circle"),
            pane("com.apple.Startup-Disk-Settings.extension", "Startup Disk", "boot volume operating system disk", ["boot disk", "startup disk"], "internaldrive"),
            pane("com.apple.Transfer-Reset-Settings.extension", "Transfer or Reset", "migration assistant migrate transfer erase reset factory content", ["migration assistant", "factory reset", "erase mac"], "arrow.triangle.2.circlepath"),
            pane("com.apple.Users-Groups-Settings.extension", "Users & Groups", "account user administrator guest login password groups", ["users", "user accounts", "guest account", "login password"], "person.2", legacy: "com.apple.preferences.users"),
            pane("com.apple.Touch-ID-Settings.extension", "Touch ID & Password", "fingerprint biometric login unlock password watch", ["touch id", "fingerprint", "unlock with watch"], "touchid"),
            pane("com.apple.Internet-Accounts-Settings.extension", "Internet Accounts", "mail email contacts calendar google exchange icloud account", ["email accounts", "mail accounts", "internet accounts"], "at", legacy: "com.apple.preferences.internetaccounts"),
            pane("com.apple.systempreferences.AppleIDSettings", "Apple Account", "apple id icloud account sign in password subscriptions storage family", ["apple id", "icloud", "apple account"], "person.crop.circle"),
            pane("com.apple.Family-Settings.extension", "Family", "family sharing parental children child purchases", ["family sharing", "parental controls"], "person.2"),
            pane("com.apple.Screen-Time-Settings.extension", "Screen Time", "app limits downtime content privacy restrictions usage children", ["app limits", "downtime", "screen time limits"], "hourglass"),
            pane("com.apple.Siri-Settings.extension", "Siri & Apple Intelligence", "siri apple intelligence assistant voice ai writing tools", ["siri", "apple intelligence", "writing tools"], "sparkles"),
            pane("com.apple.Spotlight-Settings.extension", "Spotlight", "search indexing results privacy siri suggestions keyboard shortcut", ["spotlight search", "search indexing", "spotlight privacy"], "magnifyingglass", legacy: "com.apple.preference.spotlight"),
            pane("com.apple.Print-Scan-Settings.extension", "Printers & Scanners", "print scan printer scanner queue paper default airprint", ["printer", "scanner", "print queue", "add printer"], "printer", legacy: "com.apple.preference.printfax"),
            pane("com.apple.Profiles-Settings.extension", "Device Management", "profiles configuration mdm enterprise managed organization", ["profiles", "configuration profiles", "mdm"], "person.badge.shield.checkmark"),
            pane("com.apple.Game-Controller-Settings.extension", "Game Controllers", "gamepad controller joystick buttons games", ["game controller", "gamepad", "controller"], "gamecontroller"),
            pane("com.apple.Game-Center-Settings.extension", "Game Center", "games friends achievements multiplayer account", ["game center"], "gamecontroller"),
            pane("com.apple.WalletSettingsExtension", "Wallet & Apple Pay", "wallet payment card credit debit billing", ["apple pay", "wallet", "payment cards"], "creditcard"),
            pane("com.apple.Coverage-Settings.extension", "AppleCare & Warranty", "coverage warranty applecare support repairs service", ["applecare", "warranty", "coverage"], "checkmark.shield"),
        ]
    }()

    /// The title for a pane whose bundle carries only its internal name, such as "GameControllerSettingsExtension":
    /// "Game Controller". Any other name is kept as it is.
    public static func readableTitle(_ name: String) -> String {
        guard !name.contains(" "), name.range(of: "extension", options: .caseInsensitive) != nil else { return name }
        var base = name
        for suffix in ["Extension", "extension", "Settings", "settings"] {
            while base.hasSuffix(suffix) && base.count > suffix.count { base.removeLast(suffix.count) }
            while let last = base.last, "-_.".contains(last) { base.removeLast() }
        }
        var title = ""
        var previous: Character?
        for character in base {
            if "-_.".contains(character) {
                title += " "
            } else {
                if character.isUppercase, let previous, previous.isLowercase { title += " " }
                title.append(character)
            }
            previous = character
        }
        return title.isEmpty ? name : title
    }
}

/// Reads the settings extensions this Mac has, so every pane is listed under its own name, search terms and icon.
/// Disk work: call it off the main actor (`MacSettingsIndex` does).
public enum MacSettingsDiscovery {
    public static func scan(root: URL = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions"),
                            legacyRoot: URL = URL(fileURLWithPath: "/System/Library/PreferencePanes"),
                            languages: [String] = Locale.preferredLanguages,
                            facts: [String: Bool] = deviceFacts()) -> [SystemSetting] {
        var destinations = SystemSettingsCatalog.defaults
        var positions: [String: Int] = [:]
        for (index, entry) in destinations.enumerated() where entry.anchor == nil { positions[entry.paneID] = index }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let bundles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for url in bundles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "appex" {
            guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
                  let attributes = (info["EXAppExtensionAttributes"] as? [String: Any])?["SettingsExtensionAttributes"] as? [String: Any],
                  attributes["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true,
                  let identifier = bundle.bundleIdentifier, identifier.hasPrefix("com.apple."),
                  identifier.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { continue }
            let title = SystemSettingsCatalog.readableTitle((bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent)
            var terms = searchTerms(bundle: bundle, languages: languages)
            if let legacy = attributes["legacyPrefPaneBundleName"] as? String,
               legacy == (legacy as NSString).lastPathComponent,
               let legacyBundle = Bundle(url: legacyRoot.appendingPathComponent(legacy)) {
                terms += " " + searchTerms(bundle: legacyBundle, languages: languages)
            }
            let icon = SystemSettingIcon.resolve(info: info, bundlePath: url.path, facts: facts, hasType: { UTType($0) != nil })
            if let index = positions[identifier] {
                destinations[index] = destinations[index].includingSearchTerms(terms, localizedTitle: title)
            } else {
                positions[identifier] = destinations.count
                destinations.append(SystemSetting(paneID: identifier, title: title, keywords: terms))
            }
            // Permission rows share their pane's icon, as the privacy list in System Settings does.
            for index in destinations.indices where destinations[index].paneID == identifier {
                destinations[index] = destinations[index].withIcon(icon)
            }
        }
        return destinations
    }

    /// What System Settings checks before it picks one of a pane's alternative icons.
    public static func deviceFacts() -> [String: Bool] {
        ["powersource.battery": hasInternalBattery()]
    }

    private static func hasInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    private static func searchTerms(bundle: Bundle, languages: [String]) -> String {
        guard let resources = bundle.resourceURL else { return "" }
        let preferred = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: languages)
        var visited = Set<String>(), words: [String] = []
        for language in preferred + ["en"] where visited.insert(language).inserted {
            let directory = resources.appendingPathComponent(language + ".lproj")
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "searchTerms" {
                guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max <= 512_000,
                      let data = try? Data(contentsOf: file),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { continue }
                words.append(contentsOf: searchWords(plist))
                if words.count >= 256 { return words.prefix(256).joined(separator: " ") }
            }
        }
        return words.prefix(256).joined(separator: " ")
    }

    /// Apple ships nested search-term groups; only their user-facing titles and index words are read, and only so
    /// many, so a huge or hostile file costs little.
    public static func searchWords(_ plist: Any) -> [String] {
        var words: [String] = [], seen = Set<String>(), remaining = 4096
        func visit(_ value: Any, depth: Int) {
            guard remaining > 0, depth < 12, words.count < 256 else { return }
            remaining -= 1
            if let dictionary = value as? [String: Any] {
                // Titles come before their index words, then the rest in a stable order.
                for key in dictionary.keys.sorted(by: { ($0 == "title" ? 0 : 1, $0) < ($1 == "title" ? 0 : 1, $1) }) {
                    if ["title", "index"].contains(key), let text = dictionary[key] as? String {
                        for word in text.split(separator: ",") {
                            let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty, clean.count <= 96, words.count < 256, seen.insert(clean.lowercased()).inserted { words.append(clean) }
                        }
                    } else if let child = dictionary[key] {
                        visit(child, depth: depth + 1)
                    }
                }
            } else if let array = value as? [Any] {
                for child in array { visit(child, depth: depth + 1) }
            }
        }
        visit(plist, depth: 0)
        return words
    }
}

/// One discovery per index, shared by every caller and kept for the life of the index.
public actor MacSettingsIndex {
    private let discover: @Sendable () -> [SystemSetting]
    private var pending: Task<[SystemSetting], Never>?

    public init(discover: @escaping @Sendable () -> [SystemSetting] = { MacSettingsDiscovery.scan() }) {
        self.discover = discover
    }

    public func load() async -> [SystemSetting] {
        if let pending { return await pending.value }
        let discover = discover
        let task = Task.detached(priority: .utility) { discover() }
        pending = task
        return await task.value
    }
}

public enum MacSettingsNavigation {
    /// Opens the first destination macOS accepts, else System Settings itself. False when nothing opened.
    @MainActor
    public static func open(_ setting: SystemSetting, using open: (URL) -> Bool) -> Bool {
        for url in setting.destinations where open(url) { return true }
        return open(URL(fileURLWithPath: SystemSettingsCatalog.fallbackIconPath))
    }
}
