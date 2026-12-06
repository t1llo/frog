import Foundation
public import FrogWindows

/// Search over the window list as the old switcher ranked it: the query's letters in order (spaces ignored), case
/// and accents ignored, over "app name title". Letters next to each other score 8, a letter starting a word 5 more,
/// and every letter skipped costs 1. Equal scores keep the list's order.
public enum WindowSearch {
    public static func score(_ query: String, in text: String) -> Int? {
        let query = Array(fold(query).filter { !$0.isWhitespace })
        guard !query.isEmpty else { return 0 }
        let text = Array(fold(text))
        var cursor = 0, previous = -2, score = 0
        for letter in query {
            var found: Int?
            var index = cursor
            while index < text.count {
                if text[index] == letter { found = index; break }
                index += 1
            }
            guard let index = found else { return nil }
            score += index == previous + 1 ? 8 : 1
            if index == 0 || text[index - 1].isWhitespace { score += 5 }
            score -= index - cursor
            cursor = index + 1
            previous = index
        }
        return score
    }

    /// The windows matching `query`, best first; all of them, in order, for an empty query.
    public static func filter(_ windows: [WindowInfo], query: String) -> [WindowInfo] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return windows }
        return windows.enumerated().compactMap { index, window -> (score: Int, index: Int, window: WindowInfo)? in
            guard let score = score(query, in: searchText(window)) else { return nil }
            return (score, index, window)
        }
        .sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        .map(\.window)
    }

    static func searchText(_ window: WindowInfo) -> String { window.appName + " " + window.title }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
