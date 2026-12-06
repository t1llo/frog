public import CoreGraphics
public import Foundation
public import FrogCore
public import FrogKit
public import FrogSelection

/// Maps rule names to SF Symbols, tints, and two-letter translation badges, faithfully matching the old app's
/// `SelectionBubbleItems` and `RuleIconTile`.
public enum RuleAppearance {
    public static let writingSymbol = "text.cursor"

    public static let curatedSymbols: [String] = [
        "text.cursor",
        "checkmark.circle",
        "text.magnifyingglass",
        "wand.and.stars",
        "scissors",
        "list.bullet",
        "envelope",
        "lightbulb",
        "translate",
        "book.closed",
        "chevron.left.forwardslash.chevron.right",
        "sparkles",
    ]

    private static let translationSymbols: [(words: [String], symbol: String)] = [
        (["english", "englisch", "spanish", "spanisch", "portugu"], "globe.americas"),
        (["german", "deutsch", "french", "französisch", "italian", "italienisch", "dutch", "polish", "swedish", "arabic"],
         "globe.europe.africa"),
        (["japanese", "chinese", "korean", "hindi", "thai", "vietnamese", "indonesian"], "globe.asia.australia"),
    ]

    private static let namedSymbols: [(words: [String], symbol: String)] = [
        (["define", "definition", "dictionary", "meaning"], "book.closed"),
        (["translat", "übersetz"], "translate"),
        (["email", "e-mail", "mail", "reply"], "envelope"),
        (["spelling", "typo"], "text.magnifyingglass"),
        (["proofread", "grammar", "correct", "korrigier"], "checkmark.circle"),
        (["summar", "tl;dr", "key points"], "list.bullet"),
        (["shorten", "shorter", "concise", "trim"], "scissors"),
        (["simplif", "plain language", "eli5"], "lightbulb"),
        (["code", "regex", "sql", "shell"], "chevron.left.forwardslash.chevron.right"),
        (["polish", "improve", "rewrite", "rephrase", "tone", "formal", "friendl"], "wand.and.stars"),
    ]

    private static let symbolTints: [(symbols: Set<String>, tint: FrogTint)] = [
        (["translate", "globe.americas", "globe.europe.africa", "globe.asia.australia"], .blue),
        (["envelope"], .orange),
        (["book.closed"], .teal),
        (["list.bullet"], .purple),
        (["scissors"], .pink),
        (["wand.and.stars", "sparkles"], .indigo),
        (["lightbulb"], .yellow),
        (["chevron.left.forwardslash.chevron.right"], .gray),
        (["checkmark.circle", "text.magnifyingglass"], .green),
    ]

    private static let languages: [(words: [String], code: String)] = [
        (["english", "englisch"], "EN"),
        (["german", "deutsch"], "DE"),
        (["french", "französisch"], "FR"),
        (["spanish", "spanisch"], "ES"),
        (["italian", "italienisch"], "IT"),
        (["portugu"], "PT"),
        (["dutch", "niederländisch"], "NL"),
        (["polish", "polnisch"], "PL"),
        (["swedish", "schwedisch"], "SV"),
        (["arabic", "arabisch"], "AR"),
        (["japanese", "japanisch"], "JA"),
        (["chinese", "chinesisch"], "ZH"),
        (["korean", "koreanisch"], "KO"),
        (["hindi"], "HI"),
        (["thai"], "TH"),
        (["vietnamese"], "VI"),
        (["indonesian"], "ID"),
    ]

    public static func symbol(for name: String, custom: String? = nil) -> String {
        if let custom {
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let lower = name.lowercased()
        if ["translat", "übersetz"].contains(where: lower.contains),
           let target = translationSymbols.first(where: { entry in entry.words.contains { lower.contains($0) } }) {
            return target.symbol
        }
        if let named = namedSymbols.first(where: { entry in entry.words.contains { lower.contains($0) } }) {
            return named.symbol
        }
        return writingSymbol
    }

    public static func tint(for name: String, symbol: String, targetLanguage: String = "", custom: RuleTint? = nil) -> FrogTint {
        if let custom { return custom.frogTint }
        if languageCode(name: name, targetLanguage: targetLanguage, symbol: symbol) != nil { return .blue }
        if let kind = symbolTints.first(where: { $0.symbols.contains(symbol) }) { return kind.tint }
        return .green
    }

    public static func languageCode(name: String, targetLanguage: String = "", symbol: String) -> String? {
        let lower = name.lowercased()
        let isTranslation = ["translat", "übersetz"].contains(where: lower.contains)
            || ["translate", "globe.americas", "globe.europe.africa", "globe.asia.australia"].contains(symbol)
        guard isTranslation else { return nil }
        let markers = [" to ", " into ", " nach ", " ins ", " in "]
        let target = markers.compactMap { lower.range(of: $0, options: .backwards)?.upperBound }.max()
        if let target, let code = firstLanguage(in: String(lower[target...])) {
            return code
        }
        if let code = lastLanguage(in: lower) {
            return code
        }
        let trimmedTarget = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmedTarget.isEmpty, let code = firstLanguage(in: trimmedTarget) {
            return code
        }
        return nil
    }

    private static func firstLanguage(in text: String) -> String? {
        languages.compactMap { entry -> (index: String.Index, code: String)? in
            let found = entry.words.compactMap { text.range(of: $0)?.lowerBound }.min()
            return found.map { ($0, entry.code) }
        }.min { $0.index < $1.index }?.code
    }

    private static func lastLanguage(in text: String) -> String? {
        languages.compactMap { entry -> (index: String.Index, code: String)? in
            let found = entry.words.compactMap { text.range(of: $0, options: .backwards)?.lowerBound }.max()
            return found.map { ($0, entry.code) }
        }.max { $0.index < $1.index }?.code
    }
}

/// One item displayed inside the selection bubble.
public struct BubbleItem: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var symbol: String
    public var tint: FrogTint
    public var languageCode: String?
    public var shortcut: KeyCombo?
    public var output: WritingOutput

    public init(
        id: UUID,
        title: String,
        symbol: String,
        tint: FrogTint,
        languageCode: String? = nil,
        shortcut: KeyCombo? = nil,
        output: WritingOutput = .replace
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.languageCode = languageCode
        self.shortcut = shortcut
        self.output = output
    }
}

/// Pure rules deciding whether and what the selection bubble shows.
public enum BubblePolicy {
    public static let defaultVisibleLimit = 4

    /// Splits eligible rules into visible bar items and overflow ("More") items.
    /// Rules that replace the selection are omitted when the selection is known to be read-only.
    public static func items(
        rules: [WritingRule],
        editable: Bool,
        visibleLimit: Int = defaultVisibleLimit
    ) -> (visible: [BubbleItem], more: [BubbleItem]) {
        let eligible = rules
            .filter { $0.enabled && $0.showsInBubble && ($0.output != .replace || editable) }
            .map { rule in
                BubbleItem(
                    id: rule.id,
                    title: rule.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    symbol: rule.resolvedSymbol,
                    tint: rule.resolvedTint,
                    languageCode: rule.languageBadgeCode,
                    shortcut: rule.shortcut,
                    output: rule.output
                )
            }
            .filter { !$0.title.isEmpty }
        guard eligible.count > visibleLimit else { return (eligible, []) }
        let shown = max(visibleLimit - 1, 0)
        return (Array(eligible.prefix(shown)), Array(eligible.dropFirst(shown)))
    }

    /// Whether a settled selection should present the bubble.
    public static func shouldShow(
        selection: Selection,
        excludedApps: Set<String>,
        dismissed: SelectionFingerprint?,
        rules: [WritingRule]
    ) -> Bool {
        if selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if WatchDecision.isTooShort(selection.text) { return false }
        if let bundleID = selection.app.bundleID, excludedApps.contains(bundleID) { return false }
        if selection.fingerprint == dismissed { return false }
        let editable = selection.editable != .readOnly
        let offered = items(rules: rules, editable: editable)
        return !offered.visible.isEmpty
    }
}

/// Places a floating bubble beside `anchor` (Cocoa screen coordinates, origin bottom-left) inside `screens`.
public enum BubblePlacement {
    public static let gap: CGFloat = 6
    public static let screenMargin: CGFloat = 8

    /// Places `size` below `anchor`, or above it when there is not enough room below, clamped to the display's
    /// visible frame. Falls back to `pointer` when `anchor` is nil.
    public static func frame(
        size: CGSize,
        anchor: CGRect?,
        pointer: CGPoint,
        screens: [CGRect],
        gap: CGFloat = BubblePlacement.gap
    ) -> CGRect {
        let reference = anchor ?? CGRect(origin: pointer, size: .zero)
        let screen = bestScreen(for: reference, in: screens)
        let width = screen.map { min(size.width, max(1, $0.width - 2 * screenMargin)) } ?? size.width
        let height = screen.map { min(size.height, max(1, $0.height - 2 * screenMargin)) } ?? size.height

        var x = reference.minX
        var y = reference.minY - gap - height

        if let screen {
            let minX = screen.minX + screenMargin
            let maxX = screen.maxX - screenMargin - width
            let minY = screen.minY + screenMargin
            let maxY = screen.maxY - screenMargin - height

            if y < minY {
                let aboveY = reference.maxY + gap
                if aboveY + height <= screen.maxY - screenMargin {
                    y = aboveY
                } else {
                    // Pick whichever side has more room, clamped inside the visible frame.
                    let roomBelow = reference.minY - minY
                    let roomAbove = (screen.maxY - screenMargin) - reference.maxY
                    y = roomAbove >= roomBelow ? min(aboveY, maxY) : max(y, minY)
                }
            }
            x = min(max(x, minX), max(minX, maxX))
            y = min(max(y, minY), max(minY, maxY))
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    private static func bestScreen(for rect: CGRect, in screens: [CGRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let probe = CGRect(x: rect.minX, y: rect.minY, width: max(rect.width, 1), height: max(rect.height, 1))
        if let containing = screens.first(where: { $0.intersects(probe) }) {
            return containing
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screens.min { lhs, rhs in
            distanceSquared(center, to: lhs) < distanceSquared(center, to: rhs)
        }
    }

    private static func distanceSquared(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

/// Short, plain messages for the Writing processing indicator pill, matching `native/ProcessingIndicator.swift`.
public enum WritingIndicatorText {
    private static let progressiveVerbs: [String: String] = [
        "proofread": "proofreading", "translate": "translating", "summarize": "summarizing", "summarise": "summarising",
        "polish": "polishing", "shorten": "shortening", "rewrite": "rewriting", "fix": "fixing", "improve": "improving",
        "explain": "explaining", "define": "defining", "simplify": "simplifying", "expand": "expanding",
        "correct": "correcting", "format": "formatting", "reply": "replying", "write": "writing", "make": "making",
        "convert": "converting", "clean": "cleaning", "check": "checking", "tidy": "tidying", "draft": "drafting",
    ]

    /// "Proofreading…" for known leading verbs, otherwise "<rule>…" or "Working…".
    public static func workingText(rule: String?) -> String {
        guard let rule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rule.isEmpty else {
            return "Working…"
        }
        return (progressive(rule) ?? rule) + "…"
    }

    public static func progressive(_ rule: String) -> String? {
        let words = rule.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = words.first, let verb = progressiveVerbs[first.lowercased()] else { return nil }
        let capitalised = first.first?.isUppercase == true
            ? verb.prefix(1).uppercased() + verb.dropFirst()
            : verb
        return words.count > 1 ? "\(capitalised) \(words[1])" : capitalised
    }

    public static func failureSummary(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !line.isEmpty else { return "Failed" }
        return line.hasSuffix(".") && !line.hasSuffix("...") ? String(line.dropLast()) : line
    }

    public static func failureText(_ message: String, rule: String?) -> String {
        let summary = failureSummary(message)
        guard let rule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rule.isEmpty else { return summary }
        let failed = "\(rule) failed"
        return summary == "Failed" ? failed : "\(failed): \(summary)"
    }

    /// Brief word-level summary for the completion pill ("No changes", "3 words changed").
    public static func changeSummary(from original: String, to result: String) -> String? {
        if original == result { return "No changes" }
        guard original.count <= 8_000, result.count <= 8_000 else { return nil }
        let oldWords = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let newWords = result.split(whereSeparator: \.isWhitespace).map(String.init)
        let diff = newWords.difference(from: oldWords)
        let insertions = diff.insertions.count
        let removals = diff.removals.count
        let changed = max(insertions, removals)
        if changed == 0 { return "Formatting updated" }
        return changed == 1 ? "1 word changed" : "\(changed) words changed"
    }
}
