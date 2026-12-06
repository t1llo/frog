public import FrogCore

/// The command bar's settings, under `command-bar` in settings.json. Every field has a default and is read on its
/// own, so an old, partial or broken file loses only the fields it got wrong.
public struct CommandBarSettings: FeatureSettings {
    /// ⌃⌥Space, as in the old app.
    public static let defaultShortcut = KeyCombo(keyCode: 49, modifiers: [.control, .option])

    /// Opens and closes the bar. Nil when the shortcut was cleared.
    public var shortcut: KeyCombo? = CommandBarSettings.defaultShortcut
    public var sources = Sources()
    /// Rows picked for typed text move up for that text, and the most picked lead the opening list.
    public var learnChoices = true
    /// What was learned while `learnChoices` was on. Kept on this Mac only, like every setting.
    var choices = CommandChoices()
    /// The old app's learned choices were read once.
    var importedLegacyChoices = false

    /// Which kinds of rows the bar lists.
    public struct Sources: Codable, Sendable, Equatable {
        public var applications = true
        /// Every feature's commands.
        public var commands = true
        public var systemSettings = true
        /// Lock, sleep, restart and the Finder folders.
        public var system = true
        public var files = true
        /// Arithmetic and unit conversions.
        public var calculator = true
        public var emoji = true

        public init() {}

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func read(_ key: CodingKeys, _ fallback: Bool) -> Bool { (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? fallback }
            let defaults = Sources()
            applications = read(.applications, defaults.applications)
            commands = read(.commands, defaults.commands)
            systemSettings = read(.systemSettings, defaults.systemSettings)
            system = read(.system, defaults.system)
            files = read(.files, defaults.files)
            calculator = read(.calculator, defaults.calculator)
            emoji = read(.emoji, defaults.emoji)
        }
    }

    public init() {}

    enum CodingKeys: String, CodingKey {
        case shortcut, sources, learnChoices, choices, importedLegacyChoices
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CommandBarSettings()
        // A missing shortcut is the default; a null one was cleared on purpose.
        if container.contains(.shortcut) {
            if (try? container.decodeNil(forKey: .shortcut)) == true {
                shortcut = nil
            } else {
                shortcut = (try? container.decode(KeyCombo.self, forKey: .shortcut)) ?? defaults.shortcut
            }
        }
        sources = (try? container.decodeIfPresent(Sources.self, forKey: .sources)) ?? defaults.sources
        learnChoices = (try? container.decodeIfPresent(Bool.self, forKey: .learnChoices)) ?? defaults.learnChoices
        choices = (try? container.decodeIfPresent(CommandChoices.self, forKey: .choices)) ?? CommandChoices()
        if choices.version != CommandChoices.currentVersion { choices = CommandChoices() }
        importedLegacyChoices = (try? container.decodeIfPresent(Bool.self, forKey: .importedLegacyChoices)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(sources, forKey: .sources)
        try container.encode(learnChoices, forKey: .learnChoices)
        try container.encode(choices, forKey: .choices)
        try container.encode(importedLegacyChoices, forKey: .importedLegacyChoices)
    }
}
