public import Foundation
public import FrogCore
public import FrogIntelligence
public import FrogKit
public import FrogSelection

/// Where a Writing rule's result goes: over the selection or onto the clipboard.
public enum WritingOutput: String, Codable, CaseIterable, Hashable, Sendable {
    case replace
    case copy

    public var title: String {
        switch self {
        case .replace: "Replace"
        case .copy: "Copy"
        }
    }

    public var caption: String {
        switch self {
        case .replace: "Replaces the selection"
        case .copy: "Copies the result"
        }
    }
}

/// Optional colour override for a rule's icon tile. Codable mirror of `FrogTint`.
public enum RuleTint: String, Codable, CaseIterable, Hashable, Sendable {
    case green, teal, blue, indigo, purple, pink, red, orange, yellow, gray

    public var frogTint: FrogTint {
        switch self {
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .gray: .gray
        }
    }

    public var title: String { rawValue.capitalized }
}

/// Errors produced by Writing rule validation or execution before reaching system services.
public enum WritingError: Error, Equatable, Sendable, LocalizedError {
    case ruleNotFound
    case ruleDisabled(String)
    case busy
    case emptyInstructions
    case missingTargetLanguage
    case emptySelection
    case emptyResult

    public var errorDescription: String? {
        switch self {
        case .ruleNotFound:
            "That writing rule no longer exists."
        case .ruleDisabled(let name):
            "“\(name)” is turned off. Turn it on in Writing settings first."
        case .busy:
            "A writing rule is already running. Wait or press Escape to cancel it."
        case .emptyInstructions:
            "Add instructions for this rule before running it."
        case .missingTargetLanguage:
            "Choose a target language for this rule."
        case .emptySelection:
            "Select some text first, then try again."
        case .emptyResult:
            "The model returned no text. Nothing was replaced."
        }
    }
}

/// One Writing rule: instructions, optional shortcut, optional model override, icon/tint, and triggers.
public struct WritingRule: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var instructions: String
    public var targetLanguage: String
    public var output: WritingOutput
    public var symbol: String?
    public var tint: RuleTint?
    public var shortcut: KeyCombo?
    public var model: LanguageModelRef?
    public var enabled: Bool
    public var showsInBubble: Bool
    public var showsInCommandBar: Bool
    public var preset: Bool

    public init(
        id: UUID = UUID(),
        name: String = "New writing rule",
        instructions: String = "Improve the following text. Return only the revised text.",
        targetLanguage: String = "",
        output: WritingOutput = .replace,
        symbol: String? = nil,
        tint: RuleTint? = nil,
        shortcut: KeyCombo? = nil,
        model: LanguageModelRef? = nil,
        enabled: Bool = true,
        showsInBubble: Bool = true,
        showsInCommandBar: Bool = true,
        preset: Bool = false
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.targetLanguage = targetLanguage
        self.output = output
        self.symbol = symbol
        self.tint = tint
        self.shortcut = shortcut
        self.model = model
        self.enabled = enabled
        self.showsInBubble = showsInBubble
        self.showsInCommandBar = showsInCommandBar
        self.preset = preset
    }

    /// Stable action identifier for `ActionRegistry` and `InputService`.
    public var actionID: ActionID {
        ActionID(rawValue: "writing.rule.\(id.uuidString.lowercased())")
    }

    /// Resolved SF Symbol for the rule's tile and actions.
    public var resolvedSymbol: String {
        RuleAppearance.symbol(for: name, custom: symbol)
    }

    /// Resolved colour tint for the rule's tile.
    public var resolvedTint: FrogTint {
        RuleAppearance.tint(for: name, symbol: resolvedSymbol, targetLanguage: targetLanguage, custom: tint)
    }

    /// Two-letter language badge (e.g. `"EN"`, `"DE"`) for translation rules, or nil.
    public var languageBadgeCode: String? {
        RuleAppearance.languageCode(name: name, targetLanguage: targetLanguage, symbol: resolvedSymbol)
    }

    /// Instructions with `{{language}}` expanded from `targetLanguage`.
    public func expandedInstructions() throws(WritingError) -> String {
        var text = instructions
        if text.contains("{{language}}") {
            let language = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !language.isEmpty, language.utf8.count <= 256 else {
                throw .missingTargetLanguage
            }
            text = text.replacingOccurrences(of: "{{language}}", with: language)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyInstructions }
        return trimmed
    }

    /// Creates an independent copy without the original's shortcut or preset flag.
    public func copy() -> WritingRule {
        var duplicate = self
        duplicate.id = UUID()
        duplicate.name = name.trimmingCharacters(in: .whitespacesAndNewlines) + " copy"
        duplicate.shortcut = nil
        duplicate.preset = false
        return duplicate
    }

    // MARK: Built-in starter rules

    /// Deterministic UUIDs for built-in starter rules, matching `native/FrogCore/Models.swift` presets.
    public static let proofreadID = UUID(uuidString: "9b1a82d1-6f3c-4f2d-9b34-1c5e7a000001")!
    public static let spellingID = UUID(uuidString: "9b1a82d1-6f3c-4f2d-9b34-1c5e7a000002")!
    public static let polishEmailID = UUID(uuidString: "9b1a82d1-6f3c-4f2d-9b34-1c5e7a000003")!
    public static let translateEnglishID = UUID(uuidString: "9b1a82d1-6f3c-4f2d-9b34-1c5e7a000004")!
    public static let translateGermanID = UUID(uuidString: "9b1a82d1-6f3c-4f2d-9b34-1c5e7a000005")!

    /// Built-in starter rules matching the original Frog app's `Rule.presets`.
    public static var defaults: [WritingRule] {
        let mods: KeyCombo.Modifiers = [.control, .shift]
        return [
            WritingRule(
                id: proofreadID,
                name: "Proofread",
                instructions: "Fix grammar, punctuation, and spelling while preserving meaning, tone, and formatting. Return only the corrected text.",
                shortcut: KeyCombo(keyCode: 0x08, modifiers: mods),
                preset: true
            ),
            WritingRule(
                id: spellingID,
                name: "Spelling only",
                instructions: "Correct spelling mistakes only. Preserve wording, grammar, tone, and formatting otherwise. Return only the corrected text.",
                shortcut: KeyCombo(keyCode: 0x01, modifiers: mods),
                preset: true
            ),
            WritingRule(
                id: polishEmailID,
                name: "Polish email",
                instructions: "Polish this email for clarity and a professional, friendly tone. Preserve facts and intent. Return only the revised email.",
                shortcut: KeyCombo(keyCode: 0x0E, modifiers: mods),
                preset: true
            ),
            WritingRule(
                id: translateEnglishID,
                name: "Translate to English",
                instructions: "Translate into English, preserving meaning, tone, and formatting. Return only the translation.",
                targetLanguage: "English",
                shortcut: KeyCombo(keyCode: 0x11, modifiers: mods),
                preset: true
            ),
            WritingRule(
                id: translateGermanID,
                name: "Translate to German",
                instructions: "Translate into German, preserving meaning, tone, and formatting. Return only the translation.",
                targetLanguage: "German",
                shortcut: KeyCombo(keyCode: 0x05, modifiers: mods),
                preset: true
            ),
        ]
    }

    /// Optional starter templates offered when creating a new rule.
    public static var templates: [WritingRule] {
        [
            WritingRule(
                name: "Make shorter",
                instructions: "Shorten this text so it is clear and concise while keeping the key meaning and tone. Return only the shortened text."
            ),
            WritingRule(
                name: "Rewrite",
                instructions: "Rewrite this text to read smoothly and clearly while preserving its meaning. Return only the rewritten text."
            ),
            WritingRule(
                name: "Summarize",
                instructions: "Summarize the key points concisely. Return only the summary.",
                output: .copy
            ),
            WritingRule(
                name: "Translate",
                instructions: "Translate into {{language}}, preserving meaning, tone, and formatting. Return only the translation.",
                targetLanguage: "English"
            ),
        ]
    }

    // MARK: Lenient decoding

    enum CodingKeys: String, CodingKey {
        case id, name, instructions, targetLanguage, output, symbol, tint, shortcut, model
        case enabled, showsInBubble, showsInCommandBar, preset
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try? container.decode(String.self, forKey: .name)
        let decodedInstructions = try? container.decode(String.self, forKey: .instructions)
        // Require at least a name or instructions so completely unrelated/empty objects are rejected.
        guard decodedName != nil || decodedInstructions != nil else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "WritingRule requires name or instructions")
            )
        }
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        name = decodedName ?? "Untitled rule"
        instructions = decodedInstructions ?? "Improve the following text. Return only the revised text."
        targetLanguage = (try? container.decode(String.self, forKey: .targetLanguage)) ?? ""
        output = (try? container.decode(WritingOutput.self, forKey: .output)) ?? .replace
        if let rawSymbol = try? container.decodeIfPresent(String.self, forKey: .symbol),
           !rawSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            symbol = rawSymbol
        } else {
            symbol = nil
        }
        tint = try? container.decodeIfPresent(RuleTint.self, forKey: .tint)
        shortcut = try? container.decodeIfPresent(KeyCombo.self, forKey: .shortcut)
        model = try? container.decodeIfPresent(LanguageModelRef.self, forKey: .model)
        enabled = (try? container.decode(Bool.self, forKey: .enabled)) ?? true
        showsInBubble = (try? container.decode(Bool.self, forKey: .showsInBubble)) ?? true
        showsInCommandBar = (try? container.decode(Bool.self, forKey: .showsInCommandBar)) ?? true
        preset = (try? container.decode(Bool.self, forKey: .preset)) ?? false
    }
}

/// Settings for the floating selection bubble that offers quick Writing rules beside selected text.
public struct BubbleSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var maxCharacters: Int = 4_000
    public var excludedApps: [String] = SelectionWatcher.Options.defaultExcludedApps.sorted()

    public init(
        enabled: Bool = false,
        maxCharacters: Int = 4_000,
        excludedApps: [String] = SelectionWatcher.Options.defaultExcludedApps.sorted()
    ) {
        self.enabled = enabled
        self.maxCharacters = Self.clamp(maxCharacters)
        self.excludedApps = Self.sanitize(excludedApps)
    }

    public static let characterChoices = [500, 1_000, 2_000, 4_000, 8_000, 12_000, 20_000]

    public var watcherOptions: SelectionWatcher.Options {
        SelectionWatcher.Options(
            maxCharacters: Self.clamp(maxCharacters),
            excludedBundleIDs: Set(excludedApps)
        )
    }

    public static func clamp(_ count: Int) -> Int {
        let range = SelectionWatcher.Options.characterRange
        return min(max(count, range.lowerBound), range.upperBound)
    }

    public static func sanitize(_ bundleIDs: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in bundleIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.contains("."), seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result.sorted()
    }

    enum CodingKeys: String, CodingKey {
        case enabled, maxCharacters, excludedApps
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(Bool.self, forKey: .enabled) { enabled = value }
        if let value = try? container.decode(Int.self, forKey: .maxCharacters) { maxCharacters = Self.clamp(value) }
        if var list = try? container.nestedUnkeyedContainer(forKey: .excludedApps) {
            var ids: [String] = []
            while !list.isAtEnd {
                if let id = try? list.decode(String.self) {
                    ids.append(id)
                } else if (try? list.decode(JSONValue.self)) == nil {
                    break
                }
            }
            excludedApps = Self.sanitize(ids)
        }
    }
}

/// Everything the Writing feature persists in `settings.json` under `"writing"`.
/// Every field decodes leniently on its own so partial, older, or damaged JSON never resets unrelated fields.
public struct WritingSettings: FeatureSettings {
    public var rules: [WritingRule] = WritingRule.defaults
    public var bubble: BubbleSettings = BubbleSettings()
    public var showIndicator: Bool = true
    public var recordHistory: Bool = true

    public init() {}

    public init(
        rules: [WritingRule] = WritingRule.defaults,
        bubble: BubbleSettings = BubbleSettings(),
        showIndicator: Bool = true,
        recordHistory: Bool = true
    ) {
        self.rules = rules
        self.bubble = bubble
        self.showIndicator = showIndicator
        self.recordHistory = recordHistory
    }

    enum CodingKeys: String, CodingKey {
        case rules, bubble, showIndicator, recordHistory
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if var list = try? container.nestedUnkeyedContainer(forKey: .rules) {
            var decoded: [WritingRule] = []
            var seenIDs = Set<UUID>()
            while !list.isAtEnd {
                if let rule = try? list.decode(WritingRule.self), seenIDs.insert(rule.id).inserted {
                    decoded.append(rule)
                } else if (try? list.decode(JSONValue.self)) == nil {
                    break
                }
            }
            rules = decoded
        }
        if let value = try? container.decode(BubbleSettings.self, forKey: .bubble) { bubble = value }
        if let value = try? container.decode(Bool.self, forKey: .showIndicator) { showIndicator = value }
        if let value = try? container.decode(Bool.self, forKey: .recordHistory) { recordHistory = value }
    }
}
