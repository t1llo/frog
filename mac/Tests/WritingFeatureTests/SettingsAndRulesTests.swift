import CoreGraphics
import Foundation
import FrogCore
import FrogIntelligence
import FrogKit
import FrogSelection
import Testing
@testable import WritingFeature

@MainActor
@Suite("Writing settings, rules, and formatting")
struct SettingsAndRulesTests {
    @Test func featureInfoMatchesContract() {
        #expect(WritingFeature.info.id == "writing")
        #expect(WritingFeature.info.name == "Writing")
        #expect(WritingFeature.info.symbol == "text.cursor")
        #expect(WritingFeature.info.group == .text)
        #expect(WritingFeature.info.summary == "Rewrite selected text with your rules")
    }

    @Test func defaultStarterRulesMatchNativePresets() {
        let defaults = WritingRule.defaults
        #expect(defaults.count == 5)
        #expect(defaults.map(\.name) == [
            "Proofread",
            "Spelling only",
            "Polish email",
            "Translate to English",
            "Translate to German",
        ])
        #expect(Set(defaults.map(\.id)).count == defaults.count)
        #expect(Set(defaults.compactMap(\.shortcut)).count == defaults.count)
        for rule in defaults {
            #expect(rule.enabled)
            #expect(rule.preset)
            #expect(rule.showsInBubble)
            #expect(rule.showsInCommandBar)
            #expect((try? rule.expandedInstructions())?.isEmpty == false)
        }
    }

    @Test func promptExpansionHandlesPlaceholdersAndValidation() throws {
        let plain = WritingRule(name: "Fix", instructions: "  Fix grammar.  ")
        #expect(try plain.expandedInstructions() == "Fix grammar.")

        let translate = WritingRule(
            name: "Translate",
            instructions: "Translate into {{language}}. Keep formatting.",
            targetLanguage: "  Japanese  "
        )
        #expect(try translate.expandedInstructions() == "Translate into Japanese. Keep formatting.")

        let missingLang = WritingRule(
            name: "Translate",
            instructions: "Translate into {{language}}.",
            targetLanguage: "   "
        )
        #expect(throws: WritingError.missingTargetLanguage) {
            _ = try missingLang.expandedInstructions()
        }

        let tooLongLang = WritingRule(
            name: "Translate",
            instructions: "Translate into {{language}}.",
            targetLanguage: String(repeating: "a", count: 300)
        )
        #expect(throws: WritingError.missingTargetLanguage) {
            _ = try tooLongLang.expandedInstructions()
        }

        let emptyInstructions = WritingRule(name: "Empty", instructions: "   \n  ")
        #expect(throws: WritingError.emptyInstructions) {
            _ = try emptyInstructions.expandedInstructions()
        }
    }

    @Test func ruleCRUDAndCopy() {
        let harness = WritingHarness()
        let model = harness.feature.model
        let initialCount = model.rules.count

        var custom = WritingRule(
            name: "Make shorter",
            instructions: "Shorten cleanly.",
            output: .copy,
            shortcut: KeyCombo(keyCode: 0x03, modifiers: [.control, .shift]),
            model: .local(id: "qwen-test")
        )
        model.saveRule(custom)
        #expect(model.rules.count == initialCount + 1)
        #expect(model.rule(id: custom.id)?.name == "Make shorter")

        custom.name = "Trim text"
        model.saveRule(custom)
        #expect(model.rules.count == initialCount + 1)
        #expect(model.rule(id: custom.id)?.name == "Trim text")

        let copy = model.duplicateRule(id: custom.id)
        #expect(copy != nil)
        #expect(copy?.id != custom.id)
        #expect(copy?.name == "Trim text copy")
        #expect(copy?.shortcut == nil)
        #expect(copy?.preset == false)

        model.setRuleEnabled(false, id: custom.id)
        #expect(model.rule(id: custom.id)?.enabled == false)

        model.setRuleShortcut(nil, id: custom.id)
        #expect(model.rule(id: custom.id)?.shortcut == nil)

        model.deleteRule(id: custom.id)
        #expect(model.rule(id: custom.id) == nil)

        model.resetDefaultRules()
        #expect(model.rules == WritingRule.defaults)
    }

    @Test func lenientSettingsDecodingSurvivesEmptyPartialAndGarbageJSON() throws {
        let decoder = JSONDecoder()

        // Empty object -> full defaults.
        let empty = try decoder.decode(WritingSettings.self, from: Data("{}".utf8))
        #expect(empty == WritingSettings())

        // Partial settings & partial rule.
        let partialJSON = """
        {
          "showIndicator": false,
          "bubble": { "enabled": true, "maxCharacters": 999999, "excludedApps": ["com.a.b", "bad", "com.a.b", ""] },
          "rules": [
            { "name": "Quick rewrite" },
            {},
            42,
            "garbage"
          ]
        }
        """
        let partial = try decoder.decode(WritingSettings.self, from: Data(partialJSON.utf8))
        #expect(partial.showIndicator == false)
        #expect(partial.recordHistory == true)
        #expect(partial.bubble.enabled == true)
        #expect(partial.bubble.maxCharacters == SelectionWatcher.Options.characterRange.upperBound)
        #expect(partial.bubble.excludedApps == ["com.a.b"])
        #expect(partial.rules.count == 1)
        #expect(partial.rules[0].name == "Quick rewrite")
        #expect(partial.rules[0].enabled == true)
        #expect(partial.rules[0].output == .replace)

        // Explicit empty rules array stays empty.
        let emptyRules = try decoder.decode(WritingSettings.self, from: Data(#"{"rules": []}"#.utf8))
        #expect(emptyRules.rules.isEmpty)

        // Garbage field types fall back to defaults cleanly.
        let garbageJSON = """
        {
          "rules": "not-an-array",
          "bubble": 123,
          "showIndicator": "yes",
          "recordHistory": [1, 2, 3]
        }
        """
        let garbage = try decoder.decode(WritingSettings.self, from: Data(garbageJSON.utf8))
        #expect(garbage == WritingSettings())
    }

    @Test func settingsRoundTripPreservesAllFields() throws {
        let providerID = UUID()
        let original = WritingSettings(
            rules: [
                WritingRule(
                    id: UUID(),
                    name: "Custom rule",
                    instructions: "Translate into {{language}}.",
                    targetLanguage: "French",
                    output: .copy,
                    symbol: "sparkles",
                    tint: .purple,
                    shortcut: KeyCombo(keyCode: 0x0B, modifiers: [.command, .option]),
                    model: .provider(id: providerID, model: "claude-sonnet"),
                    enabled: false,
                    showsInBubble: false,
                    showsInCommandBar: true,
                    preset: false
                ),
            ],
            bubble: BubbleSettings(enabled: true, maxCharacters: 2_000, excludedApps: ["com.example.secret"]),
            showIndicator: false,
            recordHistory: false
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WritingSettings.self, from: data)
        #expect(decoded == original)
    }

    @Test func ruleAppearanceInferenceAndOverrides() {
        #expect(RuleAppearance.symbol(for: "Proofread") == "checkmark.circle")
        #expect(RuleAppearance.symbol(for: "Spelling only") == "text.magnifyingglass")
        #expect(RuleAppearance.symbol(for: "Polish email") == "envelope")
        #expect(RuleAppearance.symbol(for: "Make shorter") == "scissors")
        #expect(RuleAppearance.symbol(for: "Summarize key points") == "list.bullet")
        #expect(RuleAppearance.symbol(for: "Translate to German") == "globe.europe.africa")
        #expect(RuleAppearance.symbol(for: "Translate to English") == "globe.americas")
        #expect(RuleAppearance.symbol(for: "Anything else") == "text.cursor")
        #expect(RuleAppearance.symbol(for: "Proofread", custom: "star") == "star")

        #expect(RuleAppearance.languageCode(name: "Translate to German", symbol: "globe.europe.africa") == "DE")
        #expect(RuleAppearance.languageCode(name: "Translate English to French", symbol: "translate") == "FR")
        #expect(RuleAppearance.languageCode(name: "Translate", targetLanguage: "Japanese", symbol: "translate") == "JA")
        #expect(RuleAppearance.languageCode(name: "Proofread", symbol: "checkmark.circle") == nil)

        #expect(RuleAppearance.tint(for: "Translate to German", symbol: "globe.europe.africa") == .blue)
        #expect(RuleAppearance.tint(for: "Polish email", symbol: "envelope") == .orange)
        #expect(RuleAppearance.tint(for: "Proofread", symbol: "checkmark.circle", custom: .pink) == .pink)
    }

    @Test func indicatorFormattingAndWordSummaries() {
        #expect(WritingIndicatorText.workingText(rule: "Proofread") == "Proofreading…")
        #expect(WritingIndicatorText.workingText(rule: "Translate to German") == "Translating to German…")
        #expect(WritingIndicatorText.workingText(rule: "Spelling only") == "Spelling only…")
        #expect(WritingIndicatorText.workingText(rule: nil) == "Working…")

        #expect(WritingIndicatorText.failureSummary("Line one.\nLine two.") == "Line one")
        #expect(WritingIndicatorText.failureText("No model.", rule: "Proofread") == "Proofread failed: No model")

        #expect(WritingIndicatorText.changeSummary(from: "hello world", to: "hello world") == "No changes")
        #expect(WritingIndicatorText.changeSummary(from: "hello world", to: "hello there") == "1 word changed")
        #expect(WritingIndicatorText.changeSummary(from: "one two", to: "three four five") == "3 words changed")
    }

    @Test func bubblePlacementStaysInsideVisibleScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Room below anchor -> places below.
        let anchor = CGRect(x: 400, y: 500, width: 0, height: 20)
        let below = BubblePlacement.frame(size: CGSize(width: 240, height: 36), anchor: anchor, pointer: .zero, screens: [screen])
        #expect(below.maxY <= anchor.minY)
        #expect(screen.contains(below))

        // Near bottom of screen -> flips above anchor.
        let lowAnchor = CGRect(x: 400, y: 12, width: 0, height: 20)
        let above = BubblePlacement.frame(size: CGSize(width: 240, height: 36), anchor: lowAnchor, pointer: .zero, screens: [screen])
        #expect(above.minY >= lowAnchor.maxY)
        #expect(screen.contains(above))

        // Near right edge -> clamped horizontally.
        let rightAnchor = CGRect(x: 1400, y: 500, width: 0, height: 20)
        let clamped = BubblePlacement.frame(size: CGSize(width: 240, height: 36), anchor: rightAnchor, pointer: .zero, screens: [screen])
        #expect(clamped.maxX <= screen.maxX - BubblePlacement.screenMargin)
        #expect(screen.contains(clamped))
    }
}
