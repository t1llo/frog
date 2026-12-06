public import Foundation

/// The part of a long text read to find the sentence or paragraph around a selection.
public enum ContextWindow {
    /// The UTF-16 range to read around a selection, clamped to the text.
    public static func range(selection: SelectionRange, count: Int, margin: Int) -> SelectionRange {
        let count = max(0, count), margin = max(0, margin)
        let start = min(max(0, selection.location), count)
        let end = min(max(start, start + max(0, selection.length)), count)
        let location = max(0, start - margin)
        return SelectionRange(location: location, length: min(count, end + margin) - location)
    }
}

/// The document or page a selection came from. Never sent to a model.
public enum SourceAddress {
    /// The address without the parts that can carry credentials or tokens (user, password, query and fragment), for
    /// web pages and files only.
    public static func clean(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        if scheme != "file", (components.host ?? "").isEmpty { return nil }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string
    }
}

/// Text around a selection that helps a model read it: the enclosing paragraph, line or sentences.
public enum SurroundingText {
    /// - Parameters:
    ///   - selection: The selected range in UTF-16 units of `window`, as Accessibility reports it.
    ///   - window: Text read around the selection.
    ///   - limit: The most characters returned, not counting the ellipses that mark dropped text.
    public static func around(selection: NSRange, in window: String, limit: Int = 1_000) -> String? {
        guard !window.isEmpty, selection.location != NSNotFound,
              let range = Range(selection, in: window) else { return nil }
        let selected = window[range].trimmingCharacters(in: .whitespacesAndNewlines)
        guard window[range].count < limit else { return nil }

        let lines = lineRanges(in: window)
        guard !lines.isEmpty else { return nil }
        let last = range.isEmpty ? range.lowerBound : window.index(before: range.upperBound)
        let firstLine = lineIndex(of: range.lowerBound, in: lines)
        let lastLine = max(firstLine, lineIndex(of: last, in: lines))

        var result: String
        var start = firstLine, end = lastLine
        while start > 0, !isBlank(window[lines[start - 1]]) { start -= 1 }
        while end < lines.count - 1, !isBlank(window[lines[end + 1]]) { end += 1 }
        result = trimmed(window[lines[start].lowerBound..<lines[end].upperBound])
        if result.count > limit {
            let scope = lines[firstLine].lowerBound..<lines[lastLine].upperBound
            result = trimmed(window[scope])
            if result.count > limit { result = sentences(around: range, in: window, scope: scope, limit: limit) }
        }
        guard !result.isEmpty, result != selected else { return nil }
        return result
    }

    /// The sentences touching the selection, widened alternately before and after while within the limit.
    private static func sentences(around range: Range<String.Index>, in text: String, scope: Range<String.Index>,
                                  limit: Int) -> String {
        var sentences: [Range<String.Index>] = []
        text.enumerateSubstrings(in: scope, options: [.bySentences, .substringNotRequired]) { _, sentence, _, _ in
            sentences.append(sentence)
        }
        let touching = sentences.indices.filter { index in
            let sentence = sentences[index]
            return range.isEmpty ? sentence.contains(range.lowerBound) || sentence.upperBound == range.lowerBound
                : sentence.overlaps(range)
        }
        guard let first = touching.first, let lastTouching = touching.last else {
            return clipped(around: range, in: text, scope: scope, limit: limit)
        }
        var low = first, high = lastTouching
        func length(_ low: Int, _ high: Int) -> Int {
            trimmed(text[sentences[low].lowerBound..<sentences[high].upperBound]).count
        }
        guard length(low, high) <= limit else { return clipped(around: range, in: text, scope: scope, limit: limit) }
        while true {
            var widened = false
            if low > 0, length(low - 1, high) <= limit { low -= 1; widened = true }
            if high < sentences.count - 1, length(low, high + 1) <= limit { high += 1; widened = true }
            if !widened { break }
        }
        return marked(text, sentences[low].lowerBound..<sentences[high].upperBound, scope: scope)
    }

    /// A single sentence longer than the limit: characters centred on the selection.
    private static func clipped(around range: Range<String.Index>, in text: String, scope: Range<String.Index>,
                                limit: Int) -> String {
        let spare = max(0, limit - text[range].count)
        let lower = text.index(range.lowerBound, offsetBy: -(spare / 2), limitedBy: scope.lowerBound) ?? scope.lowerBound
        let upper = text.index(lower, offsetBy: limit, limitedBy: scope.upperBound) ?? scope.upperBound
        return marked(text, lower..<upper, scope: scope)
    }

    private static func marked(_ text: String, _ range: Range<String.Index>, scope: Range<String.Index>) -> String {
        let before = !trimmed(text[scope.lowerBound..<range.lowerBound]).isEmpty
        let after = !trimmed(text[range.upperBound..<scope.upperBound]).isEmpty
        return (before ? "…" : "") + trimmed(text[range]) + (after ? "…" : "")
    }

    /// Each line's content, without its terminator.
    private static func lineRanges(in text: String) -> [Range<String.Index>] {
        var lines: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            lines.append(line)
        }
        return lines
    }

    /// The line holding an index; an index on a terminator or past the end belongs to the line before.
    private static func lineIndex(of index: String.Index, in lines: [Range<String.Index>]) -> Int {
        guard let position = lines.firstIndex(where: { index < $0.upperBound }) else { return lines.count - 1 }
        return position > 0 && index < lines[position].lowerBound ? position - 1 : position
    }

    private static func isBlank(_ line: Substring) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func trimmed(_ text: Substring) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
