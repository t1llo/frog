public import Foundation
public import FrogIntelligence
public import FrogStorage

/// One completed question and answer. For a standard Explain run the first turn has an empty question;
/// for an Ask run the first turn holds the custom question that was asked.
public struct AnswerTurn: Codable, Equatable, Sendable {
    public var question: String
    public var answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

/// Errors produced by `AnswerSession` validation.
public struct ExplainValidationError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// What an answer sends: the first message, the conversation, the reply language and the limits.
/// Only the selection, the optional surrounding text, the app name, the reply language and earlier
/// turns leave the Mac. The page address or document path is never part of a message.
public enum AnswerPrompt {
    public static let maximumFollowUps = 10
    /// Characters per follow-up question.
    public static let maximumQuestion = 2_000
    /// Characters across all messages and the instructions.
    public static let maximumConversation = 200_000
    /// Selection limit for on-device and local-server models.
    public static let localSelectionLimit = 12_000
    /// Selection limit for cloud providers.
    public static let cloudSelectionLimit = 100_000

    /// Quick follow-up prompts offered beneath a finished answer.
    public static let quickFollowUps: [(title: String, prompt: String)] = [
        ("Simpler", "Explain that more simply."),
        ("More detail", "Give me more detail."),
        ("Example", "Give a concrete example."),
    ]

    /// Quick starter prompts offered when "Ask about selection" opens waiting for a question.
    public static let quickStarters: [(title: String, prompt: String)] = [
        ("Explain", "Explain this clearly."),
        ("Summarize", "Summarize the key point in one or two sentences."),
        ("Key takeaways", "List the key takeaways."),
        ("Simplify", "Explain this in simple, everyday language."),
    ]

    public static func firstMessage(selection: String, context: String?, application: String?,
                                    replyLanguage: String, question: String? = nil) -> String {
        let selection = selection.trimmingCharacters(in: .newlines)
        let context = sentContext(selection: selection, context: context)
        let fence = fence(for: [selection] + (context.map { [$0] } ?? []))
        var header: [String] = []
        if let application = application?.trimmingCharacters(in: .whitespacesAndNewlines), !application.isEmpty {
            header.append("App: \(application)")
        }
        let language = replyLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !language.isEmpty { header.append("Reply language: \(language)") }
        var sections: [String] = []
        if !header.isEmpty { sections.append(header.joined(separator: "\n")) }
        sections.append("Selected text:\n\(fence)\n\(selection)\n\(fence)")
        if let context { sections.append("Surrounding text:\n\(fence)\n\(context)\n\(fence)") }
        if let question = question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty {
            sections.append("Question:\n\(question)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// The surrounding text as the first message sends it: none when it is blank or only repeats the selection.
    public static func sentContext(selection: String, context: String?) -> String? {
        guard let context = context?.trimmingCharacters(in: .newlines) else { return nil }
        let text = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != selection.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return context
    }

    /// The conversation for the next answer: the first message, then for each later turn the
    /// previous answer and its question, then the pending question after the last answer.
    /// Roles alternate, starting and ending with the user.
    public static func messages(firstMessage: String, turns: [AnswerTurn], pendingQuestion: String?) -> [ChatMessage] {
        var messages = [ChatMessage(role: .user, text: firstMessage)]
        for index in turns.indices.dropFirst() {
            messages.append(ChatMessage(role: .assistant, text: turns[index - 1].answer))
            messages.append(ChatMessage(role: .user, text: turns[index].question))
        }
        if let pendingQuestion, let last = turns.last {
            messages.append(ChatMessage(role: .assistant, text: last.answer))
            messages.append(ChatMessage(role: .user, text: pendingQuestion))
        }
        return messages
    }

    /// The Mac's first preferred language, named in English. `preferred` is `Locale.preferredLanguages`.
    public static func replyLanguage(preferred: [String]) -> String {
        guard let first = preferred.first,
              let code = Locale(identifier: first).language.languageCode?.identifier,
              let name = Locale(identifier: "en").localizedString(forLanguageCode: code),
              !name.isEmpty, name.lowercased() != code.lowercased()
        else { return "English" }
        return name
    }

    /// A Markdown fence one backtick longer than the longest backtick run in any of the texts, at least three.
    public static func fence(for texts: [String]) -> String {
        var longest = 0
        for text in texts {
            var run = 0
            for character in text {
                if character == "`" { run += 1; longest = max(longest, run) } else { run = 0 }
            }
        }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    /// The longest selection an answer accepts. Small local context windows truncate silently, so
    /// Apple Intelligence, on-Mac models and local servers get the lower limit.
    public static func selectionLimit(for ref: LanguageModelRef, providerKind: ProviderKind? = nil) -> Int {
        switch ref {
        case .system, .local:
            return localSelectionLimit
        case .provider:
            switch providerKind {
            case .ollama, .lmStudio, .compatible: return localSelectionLimit
            case .openAI, .anthropic, .gemini, .openRouter, nil: return cloudSelectionLimit
            }
        }
    }

    public static func selectionTooLong(limit: Int) -> String {
        let count = limit.formatted(.number.locale(Locale(identifier: "en")))
        return "Selection too long for this model. Select at most \(count) characters, or choose a model with a larger context in Models."
    }

    /// "Claude Sonnet 5 · Anthropic", "Qwen3.5 2B · On this Mac", or "Apple Intelligence" without repetition.
    public static func modelLabel(name: String, source: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return trimmedSource }
        guard !trimmedSource.isEmpty, trimmedSource.caseInsensitiveCompare(trimmedName) != .orderedSame else {
            return trimmedName
        }
        return "\(trimmedName) · \(trimmedSource)"
    }
}

/// Hides one leading `<think>…</think>` block that some local and compatible models stream before
/// their answer. Tags may be split across chunks. Use one filter per answer turn.
public struct ReasoningFilter: Sendable {
    public static let onlyReasoning = "The model returned only its reasoning. Try again or choose another model."
    private static let open = "<think>"
    private static let close = "</think>"

    private enum State: Sendable { case undecided, thinking, leading, visible }
    private var state = State.undecided
    private var held = ""
    /// True once a reasoning block started; with no visible text, the answer was only reasoning.
    public private(set) var hidReasoning = false

    public init() {}

    public mutating func feed(_ chunk: String) -> (visible: String, thinking: Bool) {
        switch state {
        case .visible:
            return (chunk, false)
        case .leading:
            let text = String(chunk.drop { $0.isWhitespace })
            if !text.isEmpty { state = .visible }
            return (text, false)
        case .undecided:
            held += chunk
            let start = held.drop { $0.isWhitespace }
            if start.isEmpty || Self.open.hasPrefix(start) { return ("", false) }
            guard start.hasPrefix(Self.open) else {
                state = .visible
                defer { held = "" }
                return (held, false)
            }
            state = .thinking
            hidReasoning = true
            let rest = String(start.dropFirst(Self.open.count))
            held = ""
            return feed(rest)
        case .thinking:
            held += chunk
            guard let end = held.range(of: Self.close) else {
                held = String(held.suffix(Self.close.count - 1))
                return ("", true)
            }
            let rest = String(held[end.upperBound...])
            held = ""
            state = .leading
            return feed(rest)
        }
    }

    /// Text still held back at the end. An unclosed reasoning block yields nothing.
    public mutating func finish() -> String {
        defer { held = "" }
        return state == .undecided ? held : ""
    }
}

/// The state of one answer and its follow-ups, independent of windows and models.
public struct AnswerSession: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Waiting for the person to type a custom question about the captured selection.
        case awaitingQuestion
        case loading(String)
        case waiting
        case thinking
        case streaming
        case done(truncated: Bool)
        case stopped
        case failed(String)

        public var isDone: Bool {
            if case .done = self { true } else { false }
        }

        public var isPending: Bool {
            switch self {
            case .loading, .waiting, .thinking: true
            case .awaitingQuestion, .streaming, .done, .stopped, .failed: false
            }
        }

        public var isRunning: Bool { isPending || self == .streaming }
    }

    public static let startNewAnswer = "Start a new answer to ask more"
    public static let waitForAnswer = "Wait for the answer to finish"
    public static let emptyQuestion = "Type a question first."
    public static let longQuestion = "Ask a shorter question (at most 2,000 characters)."
    public static let reachedLimit = "The answer reached the length limit."

    public var id: UUID
    public var title: String
    /// "Claude Sonnet 5", "Apple Intelligence"
    public var modelName: String
    /// "Anthropic", "Apple Intelligence", "On this Mac"
    public var modelSource: String
    /// "Claude Sonnet 5 · Anthropic"
    public var modelLabel: String
    public var selection: String
    public var context: String?
    public var application: String?
    /// The page address or document path. Never sent to a model; local history only.
    public var source: String?
    public var replyLanguage: String
    /// The instructions sent with the conversation, counted towards its limit.
    public var instructions: String
    /// Optional custom question attached to the first turn (used by "Ask about selection").
    public var initialQuestion: String?
    /// Completed turns; `turns[0].question` is empty unless `initialQuestion` was provided.
    public var turns: [AnswerTurn]
    public var pendingQuestion: String?
    public var partial: String
    public var phase: Phase
    public var historyEntryID: UUID?
    /// Set when the conversation had to drop the surrounding text to fit.
    public var contextDropped: Bool
    private var truncated = false

    public init(title: String = "Explain", modelName: String, modelSource: String = "", modelLabel: String,
                selection: String, context: String?, application: String?, source: String?,
                replyLanguage: String, instructions: String, initialQuestion: String? = nil,
                phase: Phase = .waiting, id: UUID = UUID()) {
        self.id = id
        self.title = title
        self.modelName = modelName
        self.modelSource = modelSource
        self.modelLabel = modelLabel
        self.selection = selection
        self.context = context
        self.application = application
        self.source = source
        self.replyLanguage = replyLanguage
        self.instructions = instructions
        let trimmedInitial = initialQuestion?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.initialQuestion = (trimmedInitial?.isEmpty == false) ? trimmedInitial : nil
        turns = []
        pendingQuestion = nil
        partial = ""
        self.phase = phase
        historyEntryID = nil
        contextDropped = false
    }

    public var firstMessage: String {
        AnswerPrompt.firstMessage(selection: selection, context: contextDropped ? nil : context,
                                  application: application, replyLanguage: replyLanguage,
                                  question: initialQuestion)
    }

    public var messages: [ChatMessage] {
        AnswerPrompt.messages(firstMessage: firstMessage, turns: turns, pendingQuestion: pendingQuestion)
    }

    public mutating func apply(_ event: LanguageModelEvent) {
        switch phase {
        case .awaitingQuestion, .done, .stopped, .failed: return
        case .loading, .waiting, .thinking, .streaming: break
        }
        switch event {
        case .loading(let name): phase = .loading(name)
        case .thinking: phase = .thinking
        case .text(let text):
            partial += text
            phase = .streaming
        case .truncated: truncated = true
        }
    }

    /// Starts the first turn from `.awaitingQuestion` with a custom question.
    public mutating func submitInitialQuestion(_ question: String, instructions: String) throws {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ExplainValidationError(Self.emptyQuestion) }
        guard trimmed.count <= AnswerPrompt.maximumQuestion else { throw ExplainValidationError(Self.longQuestion) }
        initialQuestion = trimmed
        self.instructions = instructions
        partial = ""
        truncated = false
        phase = .waiting
    }

    /// Ends the running turn: its text becomes a completed turn.
    @discardableResult
    public mutating func complete() -> AnswerTurn {
        let turnQuestion = turns.isEmpty ? (initialQuestion ?? "") : (pendingQuestion ?? "")
        let turn = AnswerTurn(question: turnQuestion,
                              answer: partial.trimmingCharacters(in: .whitespacesAndNewlines))
        turns.append(turn)
        pendingQuestion = nil
        partial = ""
        phase = .done(truncated: truncated)
        truncated = false
        return turn
    }

    /// Keeps the text streamed so far.
    public mutating func stop() { phase = .stopped }

    public mutating func fail(_ message: String) { phase = .failed(message) }

    /// Discards the running turn's output so the same messages can be sent again.
    public mutating func resetForRetry() {
        partial = ""
        truncated = false
        phase = .waiting
    }

    /// Nil when a follow-up may be asked; otherwise the reason it may not.
    public var followUpBlock: String? {
        switch phase {
        case .done: break
        case .stopped where !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: break
        default: return Self.waitForAnswer
        }
        var next = self
        next.foldStoppedAnswer()
        if next.turns.count - 1 >= AnswerPrompt.maximumFollowUps { return Self.startNewAnswer }
        next.contextDropped = true
        next.pendingQuestion = String(repeating: " ", count: AnswerPrompt.maximumQuestion)
        return next.conversationLength > AnswerPrompt.maximumConversation ? Self.startNewAnswer : nil
    }

    /// Starts the next turn with a question about the answer.
    public mutating func beginFollowUp(_ question: String, instructions: String) throws {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { throw ExplainValidationError(Self.emptyQuestion) }
        guard question.count <= AnswerPrompt.maximumQuestion else { throw ExplainValidationError(Self.longQuestion) }
        switch phase {
        case .done: break
        case .stopped where !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: break
        default: throw ExplainValidationError(Self.waitForAnswer)
        }
        var next = self
        next.foldStoppedAnswer()
        guard next.turns.count - 1 < AnswerPrompt.maximumFollowUps else { throw ExplainValidationError(Self.startNewAnswer) }
        next.instructions = instructions
        next.pendingQuestion = question
        if next.conversationLength > AnswerPrompt.maximumConversation {
            next.contextDropped = true
            if next.conversationLength > AnswerPrompt.maximumConversation { throw ExplainValidationError(Self.startNewAnswer) }
        }
        next.partial = ""
        next.truncated = false
        next.phase = .waiting
        self = next
    }

    public var statusLine: String? {
        switch phase {
        case .awaitingQuestion: return nil
        case .loading(let name): return "Loading \(name)…"
        case .waiting: return modelName.isEmpty ? "Waiting…" : "Waiting for \(modelName)…"
        case .thinking: return "Thinking…"
        case .streaming: return nil
        case .done(let truncated): return truncated ? Self.reachedLimit : nil
        case .stopped: return "Stopped"
        case .failed(let message): return message
        }
    }

    /// The latest answer text available to copy (partial while streaming/stopped, else the last completed turn).
    public var latestCopyableAnswer: String? {
        let trimmedPartial = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPartial.isEmpty { return trimmedPartial }
        if let last = turns.last?.answer, !last.isEmpty { return last }
        return nil
    }

    /// A stopped answer with text counts as the turn it answered once the conversation goes on.
    private mutating func foldStoppedAnswer() {
        guard phase == .stopped, !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        complete()
    }

    private var conversationLength: Int {
        messages.reduce(instructions.count) { $0 + $1.text.count }
    }
}

/// What can close the answer panel.
public enum PanelEvent: Equatable, Sendable {
    /// The close button or ⌘W.
    case closeButton
    /// Escape while the panel is key.
    case escapeInPanel
    /// Escape typed in another app.
    case escapeElsewhere
    /// A click or focus change outside the panel.
    case clickOutside
    /// Another app became active. `isSource`: the app the selection came from.
    case appActivated(isSource: Bool)
}

/// Whether the answer panel closes. A pinned panel closes only when asked to directly.
public enum AnswerPanelDismissal {
    public struct Policy: Equatable, Sendable {
        public var dismissOnClickOutside: Bool
        public var dismissOnAppSwitch: Bool

        public init(dismissOnClickOutside: Bool = true, dismissOnAppSwitch: Bool = true) {
            self.dismissOnClickOutside = dismissOnClickOutside
            self.dismissOnAppSwitch = dismissOnAppSwitch
        }

        public static let standard = Policy()
    }

    public static func shouldClose(_ event: PanelEvent, pinned: Bool, policy: Policy = .standard) -> Bool {
        switch event {
        case .closeButton, .escapeInPanel:
            return true
        case .escapeElsewhere:
            return !pinned
        case .clickOutside:
            return !pinned && policy.dismissOnClickOutside
        case .appActivated(let isSource):
            return !isSource && !pinned && policy.dismissOnAppSwitch
        }
    }
}

/// Extra fields persisted as JSON in `RunRecord.details` for `"explain"` records.
/// `source` (URL or document path) stays on this Mac only and is never sent to a model.
public struct ExplainHistoryDetails: Codable, Equatable, Sendable {
    public var context: String?
    public var application: String?
    public var source: String?
    public var initialQuestion: String?
    public var followUps: [AnswerTurn]
    public var truncated: Bool

    public init(context: String? = nil, application: String? = nil, source: String? = nil,
                initialQuestion: String? = nil, followUps: [AnswerTurn] = [], truncated: Bool = false) {
        self.context = context
        self.application = application
        self.source = source
        self.initialQuestion = initialQuestion
        self.followUps = followUps
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case context, application, source, initialQuestion, followUps, truncated
    }

    public init(from decoder: any Decoder) throws {
        self.init()
        guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        context = try? values.decodeIfPresent(String.self, forKey: .context)
        application = try? values.decodeIfPresent(String.self, forKey: .application)
        source = try? values.decodeIfPresent(String.self, forKey: .source)
        initialQuestion = try? values.decodeIfPresent(String.self, forKey: .initialQuestion)
        followUps = (try? values.decodeIfPresent([AnswerTurn].self, forKey: .followUps)) ?? []
        truncated = (try? values.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
    }
}

/// A past Explain run decoded from `RunHistoryStore` for display on the Explain settings page.
public struct ExplainHistoryItem: Identifiable, Equatable, Sendable {
    public static let category = "explain"

    public var id: UUID
    public var date: Date
    public var action: String
    public var selection: String
    public var answer: String
    public var provider: String
    public var model: String
    public var details: ExplainHistoryDetails

    public init(id: UUID, date: Date, action: String, selection: String, answer: String,
                provider: String, model: String, details: ExplainHistoryDetails) {
        self.id = id
        self.date = date
        self.action = action
        self.selection = selection
        self.answer = answer
        self.provider = provider
        self.model = model
        self.details = details
    }

    public init?(record: RunRecord) {
        guard record.category == Self.category else { return nil }
        let details: ExplainHistoryDetails
        if let data = record.details, let decoded = try? JSONDecoder().decode(ExplainHistoryDetails.self, from: data) {
            details = decoded
        } else {
            details = ExplainHistoryDetails()
        }
        self.init(id: record.id, date: record.date, action: record.action, selection: record.input,
                  answer: record.output, provider: record.provider, model: record.model, details: details)
    }

    public var modelLabel: String {
        AnswerPrompt.modelLabel(name: model, source: provider)
    }

    /// First answer followed by any follow-up Q&As, formatted cleanly for copying.
    public var formattedTranscript: String {
        var parts: [String] = []
        if let q = details.initialQuestion, !q.isEmpty {
            parts.append("Q: \(q)\n\(answer)")
        } else {
            parts.append(answer)
        }
        for turn in details.followUps {
            parts.append("Q: \(turn.question)\n\(turn.answer)")
        }
        return parts.joined(separator: "\n\n")
    }

    public static func makeRecord(from session: AnswerSession, id: UUID, date: Date = Date()) -> RunRecord {
        let isTruncated: Bool
        if case .done(let truncated) = session.phase { isTruncated = truncated } else { isTruncated = false }
        let details = ExplainHistoryDetails(
            context: AnswerPrompt.sentContext(selection: session.selection, context: session.context),
            application: session.application,
            source: session.source,
            initialQuestion: session.initialQuestion,
            followUps: Array(session.turns.dropFirst()),
            truncated: isTruncated
        )
        let data = try? JSONEncoder().encode(details)
        return RunRecord(
            id: id,
            date: date,
            category: Self.category,
            action: session.title,
            input: session.selection,
            output: session.turns.first?.answer ?? "",
            provider: session.modelSource,
            model: session.modelName,
            interruption: isTruncated ? "truncated" : nil,
            details: data
        )
    }
}
