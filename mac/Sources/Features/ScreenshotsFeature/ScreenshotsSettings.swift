public import FrogCore

/// Screenshots' settings. Every field has a default and decodes leniently, so an old, partial or broken file never
/// loses the others.
public struct ScreenshotsSettings: FeatureSettings {
    /// Put the file on the clipboard with the image, so Finder, Mail and chat apps paste a file. Waits for macOS to
    /// save the screenshot (while its thumbnail floats, the file is not in its place yet).
    public var copyFile: Bool = false
    /// Copy screen recordings too, as files.
    public var copyRecordings: Bool = false
    /// A short sound once the screenshot is on the clipboard.
    public var playSound: Bool = false

    public init() {}

    enum CodingKeys: String, CodingKey { case copyFile, copyRecordings, playSound }

    public init(from decoder: any Decoder) throws {
        self.init()
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        copyFile = (try? container.decodeIfPresent(Bool.self, forKey: .copyFile)) ?? copyFile
        copyRecordings = (try? container.decodeIfPresent(Bool.self, forKey: .copyRecordings)) ?? copyRecordings
        playSound = (try? container.decodeIfPresent(Bool.self, forKey: .playSound)) ?? playSound
    }
}
