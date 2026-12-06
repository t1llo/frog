public import FrogCore

/// The choices the page and the popup offer for how long a session lasts.
public enum DurationChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case untilOff = "until-off", hour = "1h", threeHours = "3h", untilTime = "until-time"
    /// A length typed in, in minutes: `customMinutes`.
    case custom

    public var id: Self { self }

    public var title: String {
        switch self {
        case .untilOff: "No limit"
        case .hour: "1 hour"
        case .threeHours: "3 hours"
        case .untilTime: "Until a time"
        case .custom: "Custom"
        }
    }

    /// The fixed choices a list shows; a custom length is typed in under them.
    public static let presets: [Self] = [.untilOff, .hour, .threeHours, .untilTime]
}

/// How the menu bar cup looks while a session runs.
public enum MenuBarStyle: String, CaseIterable, Codable, Sendable {
    /// The steaming cup alone.
    case icon
    /// A ring around the cup that drains as a timed session runs out.
    case ring
    /// The cup and the time that is left.
    case time

    public var title: String {
        switch self {
        case .icon: "Cup"
        case .ring: "Ring"
        case .time: "Time left"
        }
    }
}

public struct StayAwakeSettings: FeatureSettings {
    public var duration: DurationChoice = .untilOff
    /// When `.untilTime` ends, as "HH:MM".
    public var until = "18:00"
    /// How long `.custom` lasts.
    public var customMinutes = 90
    /// Keep the display on too, so the screen does not lock.
    public var keepScreenOn = true
    /// Also stay awake with the lid closed; needs a one-time setup.
    public var lidClosed = false
    /// A cup in the menu bar.
    public var menuBarItem = true
    /// The cup stays in the menu bar while no session runs, so a session can be started from it. Off: it appears
    /// only while the Mac is kept awake, as in the old app.
    public var menuBarWhileOff = true
    public var menuBarStyle: MenuBarStyle = .ring
    /// Turns a session on or off.
    public var shortcut: KeyCombo?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case duration, until, customMinutes, keepScreenOn, lidClosed, menuBarItem, menuBarWhileOff, menuBarStyle, shortcut
    }

    /// Every field is read on its own, so one unreadable value keeps its default instead of losing the rest.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? container.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let defaults = Self()
        duration = read(.duration, defaults.duration)
        until = read(.until, defaults.until)
        customMinutes = read(.customMinutes, defaults.customMinutes)
        keepScreenOn = read(.keepScreenOn, defaults.keepScreenOn)
        lidClosed = read(.lidClosed, defaults.lidClosed)
        menuBarItem = read(.menuBarItem, defaults.menuBarItem)
        menuBarWhileOff = read(.menuBarWhileOff, defaults.menuBarWhileOff)
        menuBarStyle = read(.menuBarStyle, defaults.menuBarStyle)
        shortcut = read(.shortcut, defaults.shortcut)
        self = normalized
    }

    /// Values a hand-edited file may hold, brought back into range.
    public var normalized: Self {
        var value = self
        if StayAwakeLength.clockTime(until) == nil { value.until = "18:00" }
        value.customMinutes = min(max(customMinutes, 1), StayAwakeLength.maxMinutes)
        return value
    }

    /// What `duration`, `until` and `customMinutes` choose.
    public var chosenLength: StayAwakeLength {
        switch duration {
        case .untilOff: .untilOff
        case .hour: .minutes(60)
        case .threeHours: .minutes(180)
        case .untilTime: StayAwakeLength("until \(until)") ?? .untilOff
        case .custom: .minutes(customMinutes)
        }
    }
}
