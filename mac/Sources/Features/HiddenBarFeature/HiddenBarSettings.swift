public import FrogCore

/// Hidden bar's settings, stored under `hidden-bar`. Every field has a default and decodes leniently, so an old, partial
/// or damaged file never stops the feature.
public struct HiddenBarSettings: FeatureSettings {
    /// Hide the icons again after a while.
    public var autoHide = true
    /// How long they stay shown, 1 to 3600 seconds.
    public var autoHideSeconds: Double = 10
    /// Hide the icons when Frog starts.
    public var startHidden = false
    /// Show them while the pointer rests on the menu bar.
    public var showOnHover = false
    /// A second divider; icons left of it stay hidden until you arrange.
    public var alwaysHiddenSection = false
    /// Shows or hides the icons. None by default: no global combination is taken unasked.
    public var shortcut: KeyCombo?

    public init() {}

    /// The delays the page offers; a stored value outside them is offered too.
    public static let delayChoices: [Double] = [5, 10, 15, 30, 60]

    /// The validated copy: a delay within 1...3600 seconds (10 when it is not a number).
    public var normalized: Self {
        var value = self
        value.autoHideSeconds = Self.clampDelay(autoHideSeconds)
        return value
    }

    static func clampDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(3600, max(1, seconds)) : 10
    }

    private enum CodingKeys: String, CodingKey {
        case autoHide, autoHideSeconds, startHidden, showOnHover, alwaysHiddenSection, shortcut
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        autoHide = field(.autoHide, true)
        autoHideSeconds = Self.clampDelay(field(.autoHideSeconds, 10))
        startHidden = field(.startHidden, false)
        showOnHover = field(.showOnHover, false)
        alwaysHiddenSection = field(.alwaysHiddenSection, false)
        shortcut = (try? values.decodeIfPresent(KeyCombo.self, forKey: .shortcut)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(autoHide, forKey: .autoHide)
        try values.encode(autoHideSeconds, forKey: .autoHideSeconds)
        try values.encode(startHidden, forKey: .startHidden)
        try values.encode(showOnHover, forKey: .showOnHover)
        try values.encode(alwaysHiddenSection, forKey: .alwaysHiddenSection)
        try values.encodeIfPresent(shortcut, forKey: .shortcut)
    }
}
