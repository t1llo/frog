public import Foundation

/// How long a Stay awake session lasts.
public enum StayAwakeLength: Equatable, Sendable {
    case untilOff
    case minutes(Int)
    /// The next time the clock shows this, today or tomorrow.
    case until(hour: Int, minute: Int)

    /// The longest session with an end: a week.
    public static let maxMinutes = 7 * 24 * 60

    /// "60", "90m", "1h", "1h30m", "1h 30m", "until 17:30", "17:30", "off" or "until-off".
    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces).lowercased()
        if ["", "off", "until-off", "until off", "forever"].contains(text) { self = .untilOff; return }
        let requiresClock: Bool
        if text.hasPrefix("until") {
            let rest = text.dropFirst(5)
            guard let first = rest.first, first.isWhitespace else { return nil }
            text = rest.trimmingCharacters(in: .whitespaces)
            requiresClock = true
        } else {
            requiresClock = false
        }
        let clock = text.split(separator: ":", omittingEmptySubsequences: false)
        if clock.count == 2 {
            guard clock.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isASCIIDigit) }),
                  let hour = Int(clock[0]), let minute = Int(clock[1]), (0..<24).contains(hour), (0..<60).contains(minute)
            else { return nil }
            self = .until(hour: hour, minute: minute)
            return
        }
        guard !requiresClock else { return nil }
        // At most a week; every part is checked against that before it is added, so a huge number cannot overflow.
        let cap = Self.maxMinutes
        var minutes = 0
        var number = ""
        func add(_ value: Int, times unit: Int) -> Bool {
            guard value <= cap / unit else { return false }
            minutes += value * unit
            return minutes <= cap
        }
        var lastUnit: Character?
        for character in text {
            if character.isASCIIDigit { number.append(character); continue }
            if character == " " {
                // Spaces only between a unit and the next number ("1h 30m").
                guard number.isEmpty, lastUnit != nil else { return nil }
                continue
            }
            // A digit run longer than any week in minutes is out of range, and Int() would overflow on it.
            guard number.count <= 6, let value = Int(number) else { return nil }
            switch character {
            case "h": guard lastUnit == nil, add(value, times: 60) else { return nil }
            case "m": guard lastUnit != "m", add(value, times: 1) else { return nil }
            default: return nil
            }
            lastUnit = character
            number = ""
        }
        // A bare number, or what follows "1h", is minutes.
        if !number.isEmpty {
            guard lastUnit != "m", number.count <= 6, let value = Int(number), add(value, times: 1) else { return nil }
        }
        guard minutes > 0 else { return nil }
        self = .minutes(minutes)
    }

    /// When a session of this length that starts at `now` ends; nil for one that runs until turned off.
    public func deadline(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .untilOff: nil
        case .minutes(let minutes): now.addingTimeInterval(TimeInterval(minutes * 60))
        case .until(let hour, let minute):
            calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                              matchingPolicy: .nextTime)
        }
    }

    /// "45 minutes", "2 hours", "1 h 30 min".
    public static func title(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        if rest == 0 { return hours == 1 ? "1 hour" : "\(hours) hours" }
        return "\(hours) h \(rest) min"
    }

    /// What the custom field holds, in hours or minutes: a whole number from 1 up to a week, or nil.
    public static func customMinutes(_ text: String, hours: Bool) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 6, trimmed.allSatisfy(\.isASCIIDigit),
              let value = Int(trimmed), value > 0 else { return nil }
        let unit = hours ? 60 : 1
        guard value <= maxMinutes / unit else { return nil }
        return value * unit
    }

    /// "17:30" for a clock time this parser accepts, or nil.
    public static func clockTime(_ text: String) -> (hour: Int, minute: Int)? {
        guard case .until(let hour, let minute) = StayAwakeLength("until \(text)") else { return nil }
        return (hour, minute)
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
