import Foundation

/// One searchable row, with its text folded and prepared once, so a keystroke only compares.
struct SearchRecord: Identifiable, Equatable, Sendable {
    /// `.command` rows (System Settings panes) are found by what is asked of them ("change wallpaper"): the words
    /// that only frame the request are dropped from the query first.
    enum QueryStyle: Sendable { case literal, command }
    let id: String
    let title: String
    let subtitle: String
    let keywords: String
    let symbol: String
    fileprivate let searchTitle: String
    fileprivate let searchText: String
    fileprivate let aliases: [String]
    fileprivate let fuzzyTitle: FuzzyMatch.Text
    fileprivate let fuzzyAliases: [FuzzyMatch.Text]
    fileprivate let queryStyle: QueryStyle
    /// Applications: what a search is usually for, so a title match ranks one tier higher. Their subtitle names the
    /// kind they all share and is not searched, or two of its letters would list every one of them.
    fileprivate let prominent: Bool

    init(id: String, title: String, subtitle: String = "", keywords: String = "", symbol: String = "command",
         aliases: [String] = [], queryStyle: QueryStyle = .literal, prominent: Bool = false) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.keywords = keywords; self.symbol = symbol
        self.prominent = prominent
        self.aliases = aliases.map {
            let normalized = CommandSearch.searchKey($0)
            return queryStyle == .command ? CommandSearch.commandSubject(normalized).joined(separator: " ") : normalized
        }.filter { !$0.isEmpty }
        self.queryStyle = queryStyle
        searchTitle = CommandSearch.searchKey(title)
        fuzzyTitle = FuzzyMatch.Text(folded: searchTitle, original: title.trimmingCharacters(in: .whitespacesAndNewlines))
        fuzzyAliases = self.aliases.map { FuzzyMatch.Text(folded: $0) }
        searchText = searchTitle + " " + CommandSearch.searchKey((prominent ? "" : subtitle + " ") + keywords)
            + (self.aliases.isEmpty ? "" : " " + self.aliases.joined(separator: " "))
    }

    /// The same row with another subtitle, such as the text a confirmation asks for.
    func with(subtitle: String) -> SearchRecord {
        var copy = self
        copy.subtitleOverride = subtitle
        return copy
    }

    /// Shown in place of `subtitle` without changing what is searched.
    private(set) var subtitleOverride: String? = nil
    var shownSubtitle: String { subtitleOverride ?? subtitle }

    static func == (lhs: SearchRecord, rhs: SearchRecord) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.shownSubtitle == rhs.shownSubtitle && lhs.symbol == rhs.symbol
            && lhs.keywords == rhs.keywords && lhs.aliases == rhs.aliases
    }
}

/// The command bar's ranking: pure, so it is tested without a screen, and fast enough for every keystroke.
enum CommandSearch {
    /// How the parts of a row's score add up. Each tier of title match is worth more than any fuzzy difference within
    /// one, and frecency moves a row at most a tier and a half. An application ranks a tier higher and then leads that
    /// tier by `lead`, as a recent row leads its own: more than a word-start match gains over a mid-word one.
    enum Weights {
        static let tier: [Double] = [0, 100, 200, 300]
        static let lead = 40.0
        static let application = 100.0 + lead
        static let leading = lead
        static let trailing = 15.0
        static let frecency = 15.0
        static let frecencyCap = 150.0
        /// A word found only in a row's keywords, subtitle or aliases' text, per character.
        static let keyword: Int32 = 8
    }

    static let defaultLimit = 80

    /// Rows that match every typed word, best first. A word matches a title or alias fuzzily (fzf v2 scoring) or the
    /// rest of the row's text as written. Within the score, `preferred` rows win ties and are never `trailing`,
    /// `trailing` rows lose them, and `boosts` (frecency, in learned strength) add up to `Weights.frecencyCap`.
    /// A `latched` record that matches leads every other; one that does not match is not listed.
    /// Without text, `preferred` rows lead in their order, then the catalogue.
    static func results(_ records: [SearchRecord], query: String, limit: Int = defaultLimit, preferred: [SearchRecord] = [],
                        trailing: [SearchRecord] = [], latched: String? = nil, boosts: [String: Double] = [:]) -> [SearchRecord] {
        let query = searchKey(query)
        guard limit > 0 else { return [] }
        var preferredIDs = Set<String>()
        let preferred = preferred.filter { preferredIDs.insert($0.id).inserted }
        if query.isEmpty {
            var result = Array(preferred.prefix(limit))
            for record in records {
                if result.count == limit { break }
                if !preferredIDs.contains(record.id) { result.append(record) }
            }
            return result
        }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let subject = commandSubject(query)
        let canMatchCommand = !subject.isEmpty || words.contains { ["settings", "preferences", "system", "macos"].contains($0) }
        let commandWords = subject.isEmpty && canMatchCommand ? ["settings"] : subject
        let commandQuery = commandWords.joined(separator: " ")
        // "open safari" asks for Safari. Alone, such a word is looked for in the names.
        let named = words.filter { !applicationContext.contains($0) }
        let applicationWords = named.isEmpty ? words : named
        let applicationQuery = applicationWords.joined(separator: " ")
        let patterns = Dictionary((words + commandWords + applicationWords).map { ($0, FuzzyMatch.scalars($0)) },
                                  uniquingKeysWith: { first, _ in first })
        let scratch = FuzzyMatch.Scratch()
        var scored: [(record: SearchRecord, score: Double)] = []
        scored.reserveCapacity(64)
        var listed = Set<String>()
        func consider(_ record: SearchRecord, leading: Bool = false, trailing: Bool = false) {
            guard listed.insert(record.id).inserted else { return }
            if record.queryStyle == .command && !canMatchCommand { return }
            let words = record.queryStyle == .command ? commandWords : record.prominent ? applicationWords : words
            let effectiveQuery = record.queryStyle == .command ? commandQuery : record.prominent ? applicationQuery : query
            var fuzzy: Int32 = 0
            for word in words {
                guard let found = match(word, patterns[word] ?? FuzzyMatch.scalars(word), in: record, scratch: scratch) else { return }
                fuzzy += found
            }
            let title = record.searchTitle
            let tier = title == query || title == effectiveQuery || record.aliases.contains(effectiveQuery) ? 3
                : title.hasPrefix(effectiveQuery) || record.aliases.contains(where: { $0.hasPrefix(effectiveQuery) }) ? 2
                : title.contains(effectiveQuery) ? 1 : 0
            var score = Double(fuzzy) + Weights.tier[tier]
            // An app leads equal letters elsewhere; a scattered match earns it half the lift.
            if record.prominent { score += tier > 0 ? Weights.application : Weights.application / 2 }
            if leading { score += Weights.leading } else if trailing { score -= Weights.trailing }
            if let boost = boosts[record.id] { score += min(boost * Weights.frecency, Weights.frecencyCap) }
            if record.id == latched { score = .infinity }
            scored.append((record, score))
        }
        for record in preferred { consider(record, leading: true) }
        for record in records { consider(record) }
        for record in trailing { consider(record, trailing: true) }
        // A stable sort: equal scores keep the order the rows were offered in.
        let order = scored.indices.sorted { scored[$0].score != scored[$1].score ? scored[$0].score > scored[$1].score : $0 < $1 }
        return order.prefix(limit).map { scored[$0].record }
    }

    /// The best score of one typed word in a row: fuzzily in its title or aliases, else as written in the rest. A title
    /// match whose letters are neither one run nor word starts ("w…i…n" in "Writing") ranks below the word as written
    /// anywhere in the row: "win" asks for the rows that say "window" before those that happen to hold its letters.
    private static func match(_ word: String, _ pattern: [UInt32], in record: SearchRecord, scratch: FuzzyMatch.Scratch) -> Int32? {
        var best = FuzzyMatch.score(pattern, in: record.fuzzyTitle, scratch: scratch)
        for alias in record.fuzzyAliases {
            if let score = FuzzyMatch.score(pattern, in: alias, scratch: scratch), score > (best ?? 0) { best = score }
        }
        let written = Int32(pattern.count) * Weights.keyword
        // Scattered letters in a long title are noise: each character must earn most of a plain match.
        if let found = best, found >= Int32(pattern.count) * (FuzzyMatch.scoreMatch - 4) {
            // No array is built here: this runs for every row on every keystroke.
            if record.searchTitle.contains(word) || record.aliases.contains(where: { $0.contains(word) })
                || FuzzyMatch.matchesAtWordStarts(pattern, in: record.fuzzyTitle)
                || record.fuzzyAliases.contains(where: { FuzzyMatch.matchesAtWordStarts(pattern, in: $0) }) { return found }
            return record.searchText.contains(word) ? written : written - Int32(pattern.count)
        }
        return record.searchText.contains(word) ? written : nil
    }

    private static let applicationContext: Set<String> = ["open", "launch", "app"]
    private static let commandContext: Set<String> = [
        "change", "set", "adjust", "configure", "open", "show", "find", "enable", "disable", "turn", "on", "off", "my",
        "the", "a", "an", "please", "how", "do", "i", "to", "me", "mac", "macos", "system", "settings", "preferences",
        "and", "can", "where", "is", "are", "all",
    ]

    fileprivate static func commandSubject(_ query: String) -> [String] {
        query.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !commandContext.contains($0) }
    }

    /// The text the bar compares: case and diacritics folded, outer whitespace trimmed.
    static func searchKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The letters of a title the typed words matched, for drawing them in bold: only where a typed word starts a word
/// of the title. A word found only inside another word, or letter by letter, is not marked, so the bold never
/// scatters across a title.
enum CommandMatch {
    static func ranges(in title: String, query: String) -> [Range<String.Index>] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var found: [Range<String.Index>] = []
        for word in words {
            var candidates: [Range<String.Index>] = []
            var start = title.startIndex
            while start < title.endIndex, let range = title.range(of: word, options: options, range: start..<title.endIndex) {
                candidates.append(range)
                start = title.index(after: range.lowerBound)
            }
            let free = candidates.filter { candidate in !found.contains { $0.overlaps(candidate) } }
            if let atWord = free.first(where: { $0.lowerBound == title.startIndex || !title[title.index(before: $0.lowerBound)].isLetter }) {
                found.append(atWord)
            }
        }
        return found
    }

    static func highlighted(_ title: String, query: String) -> AttributedString {
        var text = AttributedString(title)
        for range in ranges(in: title, query: query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: text),
                  let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}
