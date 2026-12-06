public import FrogCore

/// Settings for the Phone feature, stored under `"phone"` in `settings.json`.
public struct PhoneSettings: FeatureSettings {
    /// Sends text and images you copy on this Mac to connected phones automatically.
    public var autoSend: Bool = true

    public init() {}

    public init(autoSend: Bool) {
        self.autoSend = autoSend
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoSend = (try? container.decodeIfPresent(Bool.self, forKey: .autoSend)) ?? true
    }
}
