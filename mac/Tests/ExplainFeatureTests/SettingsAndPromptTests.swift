import Foundation
import FrogCore
import FrogIntelligence
import Testing
@testable import ExplainFeature

struct ExplainSettingsTests {
    private func decode(_ json: String) throws -> ExplainSettings {
        try JSONDecoder().decode(ExplainSettings.self, from: Data(json.utf8))
    }

    @Test func defaultsMatchNativeBehaviour() {
        let settings = ExplainSettings()
        #expect(settings.shortcut == nil)
        #expect(settings.includeContext == true)
        #expect(settings.style == .concise)
        #expect(settings.customInstructions == "")
        #expect(settings.model == nil)
        #expect(settings.pinPanelByDefault == false)
        #expect(settings.dismissOnClickOutside == true)
        #expect(settings.dismissOnAppSwitch == true)
        #expect(settings.saveHistory == true)
        #expect(settings.historyLimit == 50)
        #expect(settings.effectiveInstructions == ExplainStyle.conciseInstructions)
    }

    @Test func lenientDecodingHandlesEmptyPartialGarbageAndClearedShortcut() throws {
        // Empty JSON object
        #expect(try decode("{}") == ExplainSettings())

        // Top-level garbage falls back cleanly to defaults
        #expect(try decode("\"not an object\"") == ExplainSettings())
        #expect(try decode("[1, 2, 3]") == ExplainSettings())

        // Partial JSON preserves defaults for omitted fields
        let partial = try decode(#"{"includeContext": false, "style": "detailed", "pinPanelByDefault": true}"#)
        #expect(partial.includeContext == false)
        #expect(partial.style == .detailed)
        #expect(partial.pinPanelByDefault == true)
        #expect(partial.dismissOnClickOutside == true)
        #expect(partial.historyLimit == 50)

        // Cleared shortcut explicitly null
        let cleared = try decode(#"{"shortcut": null}"#)
        #expect(cleared.shortcut == nil)

        // Bad field types are ignored per-field without dropping valid sibling fields
        let mixed = try decode("""
        {
            "shortcut": "bad-combo",
            "includeContext": "yes",
            "style": "unknown-style",
            "customInstructions": "Be brief.",
            "model": 42,
            "dismissOnAppSwitch": false,
            "historyLimit": 9999,
            "extraUnknownField": true
        }
        """)
        #expect(mixed.shortcut == nil)
        #expect(mixed.includeContext == true)
        #expect(mixed.style == .concise)
        #expect(mixed.customInstructions == "Be brief.")
        #expect(mixed.model == nil)
        #expect(mixed.dismissOnAppSwitch == false)
        #expect(mixed.historyLimit == 500) // clamped to upper bound
    }

    @Test func historyLimitClampsToValidRange() throws {
        #expect(try decode(#"{"historyLimit": 1}"#).historyLimit == 10)
        #expect(try decode(#"{"historyLimit": 120}"#).historyLimit == 120)
        #expect(try decode(#"{"historyLimit": 900}"#).historyLimit == 500)
    }

    @Test func customInstructionsFallbackWhenBlank() {
        var settings = ExplainSettings()
        settings.style = .custom
        settings.customInstructions = "   \n  "
        #expect(settings.effectiveInstructions == ExplainStyle.conciseInstructions)

        settings.customInstructions = "Reply in haiku."
        #expect(settings.effectiveInstructions == "Reply in haiku.")
    }

    @Test func roundTripEncodesAndDecodesAllFields() throws {
        var original = ExplainSettings()
        original.shortcut = KeyCombo(keyCode: 14, modifiers: [.command, .option])
        original.includeContext = false
        original.style = .technical
        original.customInstructions = "Custom prompt"
        original.model = .local(id: "qwen3.5-2b")
        original.pinPanelByDefault = true
        original.dismissOnClickOutside = false
        original.dismissOnAppSwitch = false
        original.saveHistory = false
        original.historyLimit = 125

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ExplainSettings.self, from: data)
        #expect(decoded == original)
    }
}

struct AnswerPromptAndSessionTests {
    @Test func firstMessageIncludesContextAppLanguageAndSafeFence() {
        let selection = "Use ```swift\nlet x = 1\n``` here"
        let context = "In code blocks: Use ```swift\nlet x = 1\n``` here to declare x."
        let message = AnswerPrompt.firstMessage(
            selection: selection,
            context: context,
            application: "Xcode",
            replyLanguage: "English"
        )
        #expect(message.contains("App: Xcode"))
        #expect(message.contains("Reply language: English"))
        #expect(message.contains("Selected text:\n````\n\(selection)\n````"))
        #expect(message.contains("Surrounding text:\n````\n\(context)\n````"))
    }

    @Test func firstMessageOmitsDuplicateOrBlankContext() {
        let same = AnswerPrompt.firstMessage(
            selection: "hello world",
            context: "  hello world \n",
            application: nil,
            replyLanguage: "English"
        )
        #expect(!same.contains("Surrounding text:"))

        let blank = AnswerPrompt.firstMessage(
            selection: "hello world",
            context: "   ",
            application: "Notes",
            replyLanguage: "German"
        )
        #expect(!blank.contains("Surrounding text:"))
        #expect(blank.contains("App: Notes"))
        #expect(blank.contains("Reply language: German"))
    }

    @Test func firstMessageAppendsCustomQuestionWhenProvided() {
        let message = AnswerPrompt.firstMessage(
            selection: "O(n log n)",
            context: nil,
            application: nil,
            replyLanguage: "English",
            question: "Is this faster than O(n^2)?"
        )
        #expect(message.contains("Question:\nIs this faster than O(n^2)?"))
    }

    @Test func messagesAlternateRolesAcrossFollowUps() {
        let turns = [
            AnswerTurn(question: "", answer: "First answer."),
            AnswerTurn(question: "Why?", answer: "Second answer."),
        ]
        let messages = AnswerPrompt.messages(firstMessage: "FIRST", turns: turns, pendingQuestion: "Example?")
        #expect(messages == [
            .user("FIRST"),
            .assistant("First answer."),
            .user("Why?"),
            .assistant("Second answer."),
            .user("Example?"),
        ])
    }

    @Test func replyLanguageResolvesPreferredLocaleOrDefaultsToEnglish() {
        #expect(AnswerPrompt.replyLanguage(preferred: ["de-DE", "en-US"]) == "German")
        #expect(AnswerPrompt.replyLanguage(preferred: ["fr-FR"]) == "French")
        #expect(AnswerPrompt.replyLanguage(preferred: []) == "English")
    }

    @Test func selectionLimitsMatchModelContextSizes() {
        #expect(AnswerPrompt.selectionLimit(for: .system) == 12_000)
        #expect(AnswerPrompt.selectionLimit(for: .local(id: "qwen")) == 12_000)
        let id = UUID()
        #expect(AnswerPrompt.selectionLimit(for: .provider(id: id, model: "llama3"), providerKind: .ollama) == 12_000)
        #expect(AnswerPrompt.selectionLimit(for: .provider(id: id, model: "claude"), providerKind: .anthropic) == 100_000)
        #expect(AnswerPrompt.selectionLimit(for: .provider(id: id, model: "gpt"), providerKind: .openAI) == 100_000)
    }

    @Test func modelLabelAvoidsDuplicateAppleIntelligenceName() {
        #expect(AnswerPrompt.modelLabel(name: "Apple Intelligence", source: "Apple Intelligence") == "Apple Intelligence")
        #expect(AnswerPrompt.modelLabel(name: "Claude Sonnet 5", source: "Anthropic") == "Claude Sonnet 5 · Anthropic")
        #expect(AnswerPrompt.modelLabel(name: "Qwen3.5 2B", source: "On this Mac") == "Qwen3.5 2B · On this Mac")
    }

    @Test func reasoningFilterHidesSplitThinkTags() {
        var filter = ReasoningFilter()
        let c1 = filter.feed("<thi")
        #expect(c1.visible == "" && !c1.thinking)
        let c2 = filter.feed("nk>internal reasoning")
        #expect(c2.visible == "" && c2.thinking)
        let c3 = filter.feed(" still thinking</thi")
        #expect(c3.visible == "" && c3.thinking)
        let c4 = filter.feed("nk>\n\nActual answer")
        #expect(c4.visible == "Actual answer" && !c4.thinking)
        #expect(filter.hidReasoning)
        #expect(filter.finish() == "")
    }

    @Test func reasoningFilterOnlyReasoningYieldsEmptyVisibleText() {
        var filter = ReasoningFilter()
        _ = filter.feed("<think>just thoughts</think>   ")
        #expect(filter.hidReasoning)
        #expect(filter.finish() == "")
    }

    @Test func sessionFollowUpValidationAndStoppedFolding() throws {
        var session = AnswerSession(
            modelName: "Model",
            modelLabel: "Model",
            selection: "term",
            context: "Some surrounding context",
            application: "Safari",
            source: "https://example.com",
            replyLanguage: "English",
            instructions: "Explain"
        )
        #expect(session.followUpBlock == AnswerSession.waitForAnswer)

        session.apply(.text("Partial explanation"))
        session.stop()
        #expect(session.followUpBlock == nil)

        // Empty question fails
        #expect(throws: ExplainValidationError.self) {
            try session.beginFollowUp("   ", instructions: "Explain")
        }
        // Over-long question fails
        #expect(throws: ExplainValidationError.self) {
            try session.beginFollowUp(String(repeating: "a", count: AnswerPrompt.maximumQuestion + 1), instructions: "Explain")
        }

        // Valid follow-up folds the stopped answer into turn 0
        try session.beginFollowUp("Tell me more", instructions: "Explain")
        #expect(session.turns == [AnswerTurn(question: "", answer: "Partial explanation")])
        #expect(session.pendingQuestion == "Tell me more")
        #expect(session.phase == .waiting)

        // Hit maximum follow-up cap (10 follow-ups)
        for index in 1...AnswerPrompt.maximumFollowUps {
            session.apply(.text("Answer \(index)"))
            session.complete()
            if index < AnswerPrompt.maximumFollowUps {
                try session.beginFollowUp("Q\(index + 1)", instructions: "Explain")
            }
        }
        #expect(session.followUpBlock == AnswerSession.startNewAnswer)
        #expect(throws: ExplainValidationError.self) {
            try session.beginFollowUp("One too many", instructions: "Explain")
        }
    }

    @Test func markdownParserHandlesBlocksAndSoftBreaks() {
        let md = """
        # Title

        First line
        Second line

        - One
        - Two

        > Quoted line

        ```
        let x = 1
        ```
        """
        let blocks = AnswerMarkdownParser.blocks(md)
        #expect(blocks.contains { $0.kind == .heading(level: 1) })
        #expect(blocks.contains { $0.listDepth == 1 && $0.marker == "•" })
        #expect(blocks.contains { $0.quoted })
        #expect(blocks.contains { $0.kind == .code })
        // Soft line break preserved inside paragraph
        let paragraph = blocks.first { $0.kind == .paragraph && !$0.quoted && $0.listDepth == 0 }
        let paragraphText = paragraph.map { String($0.text.characters) } ?? ""
        #expect(paragraphText.contains("\n"))
    }
}
