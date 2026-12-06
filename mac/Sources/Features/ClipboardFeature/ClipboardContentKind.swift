import Foundation
import FrogKit
import FrogStorage

/// What a copy looks like, so a list tells a link from code or a sentence at a glance. Worked out once per row,
/// off the main actor, from the row's kind and preview.
enum ClipboardContentKind: Equatable, Sendable {
    case link, email, path, color, number, code, richText, text, image, files

    init(row: ClipboardRow) {
        switch row.kind {
        case .image: self = .image
        case .files: self = .files
        case .link: self = .link
        case .text: self.init(row.preview, formatted: row.isRichText)
        }
    }

    init(_ text: String, formatted: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let single = !trimmed.contains("\n")
        let lower = trimmed.lowercased()
        if single, !trimmed.contains(" "), lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") { self = .link }
        else if single, !trimmed.contains(" "), Self.matches(Self.emailPattern, trimmed) { self = .email }
        else if single, trimmed.hasPrefix("/") || trimmed.hasPrefix("~/"), trimmed.count < 400 { self = .path }
        else if single, Self.matches(Self.colorPattern, trimmed) { self = .color }
        else if single, !trimmed.isEmpty, Self.matches(Self.numberPattern, trimmed) { self = .number }
        else if Self.looksLikeCode(trimmed) { self = .code }
        else { self = formatted ? .richText : .text }
    }

    private static let emailPattern = try! NSRegularExpression(pattern: #"^[^@\s]+@[^@\s]+\.[a-zA-Z]{2,}$"#)
    private static let colorPattern = try! NSRegularExpression(pattern: #"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#)
    private static let numberPattern = try! NSRegularExpression(pattern: #"^[-+]?[0-9][0-9.,\s]*%?$"#)

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Shell commands and source code: punctuation prose rarely has, or a command line's first word.
    private static func looksLikeCode(_ text: String) -> Bool {
        let commands = ["git ", "brew ", "npm ", "cd ", "swift ", "sudo ", "ls ", "curl ", "make ", "python", "pip ", "docker ", "ssh ", "./", "$ "]
        if commands.contains(where: { text.hasPrefix($0) }) { return true }
        let marks = ["{", "}", "();", "=>", "->", "==", "!=", "&&", "||", "</", "/>", "func ", "let ", "const ", "def ", "import ", "return "]
        return marks.filter { text.contains($0) }.count >= 2
    }

    var symbol: String {
        switch self {
        case .link: "link"
        case .email: "envelope"
        case .path: "folder"
        case .color: "paintpalette"
        case .number: "number"
        // Not the angle brackets or bare braces, which are OpenCode's and Codex's marks.
        case .code: "ellipsis.curlybraces"
        case .richText: "doc.richtext"
        case .text: "text.alignleft"
        case .image: "photo"
        case .files: "doc"
        }
    }

    var tint: FrogTint {
        switch self {
        case .link: .blue
        case .email: .teal
        case .path: .indigo
        case .color: .pink
        case .number: .gray
        case .code: .purple
        case .richText: .indigo
        case .text: .orange
        case .image: .green
        case .files: .yellow
        }
    }

    var title: String {
        switch self {
        case .link: "Link"
        case .email: "Email address"
        case .path: "Path"
        case .color: "Colour"
        case .number: "Number"
        case .code: "Code"
        case .richText: "Formatted text"
        case .text: "Text"
        case .image: "Image"
        case .files: "Files"
        }
    }
}

/// When something happened, as lists show it, in one short form that reads down a column as Mail's does: relative
/// while it is recent, then the time today, then the day. "Just now", "12 min ago", "13:14", "Yesterday", "Monday",
/// then "Nov 2" (and the year once it is not this year's).
enum RecentTimestamp {
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                     locale: Locale = .autoupdatingCurrent) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 && seconds > -60 { return "Just now" }
        if seconds >= 0, seconds < 3_600 {
            return Duration.seconds(seconds).formatted(.units(allowed: [.minutes], width: .abbreviated)) + " ago"
        }
        if calendar.isDate(date, inSameDayAs: now) {
            // A 24-hour clock keeps its leading zero ("09:41"), so an early time never reads as a duration.
            if uses24HourClock(locale) {
                return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar)
                    .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar))
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if seconds > 0, seconds < 6 * 86_400 {
            return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).weekday(.wide))
        }
        var day = Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
        return date.formatted(day)
    }

    private static func uses24HourClock(_ locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? ""
        return pattern.contains("H") || pattern.contains("k")
    }

    /// The whole date and time, for a tooltip: "6 Nov 2026 at 19:40".
    static func full(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}
