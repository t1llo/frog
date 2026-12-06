public import Foundation
public import FrogCore

/// Everything the Models page sets, stored in settings.json under "models". Keys are in the Keychain.
/// Every field decodes on its own, so one bad value (or a field from a newer Frog) never resets the others.
public struct ModelsSettings: FeatureSettings {
    public static let id: FeatureID = "models"

    /// The model each use runs. nil follows the default: Apple's model when it is available.
    public var writing: LanguageModelRef?
    public var explain: LanguageModelRef?
    public var dictation: SpeechModelRef?
    public var providers: [ProviderConfiguration] = []
    /// Seconds a local language model stays loaded after its last use. 0 unloads at once; `keepLoaded` never on a
    /// timer (only by hand, under memory pressure or at quit).
    public var unloadDelay: Int = 120
    /// The same for the speech model. nil follows `unloadDelay`.
    public var speechUnloadDelay: Int?

    public static let keepLoaded = -1
    /// The delays offered, from unloading at once to keeping the model loaded (up to 8 hours or kept).
    public static let unloadDelayChoices = [0, 120, 300, 900, 1800, 3600, 7200, 14400, 28800, keepLoaded]

    public init() {}

    public var effectiveSpeechUnloadDelay: Int { speechUnloadDelay ?? unloadDelay }

    public func choice(for use: ModelUse) -> LanguageModelRef? {
        switch use {
        case .writing: writing
        case .explain: explain
        case .dictation: nil
        }
    }

    public mutating func setChoice(_ ref: LanguageModelRef?, for use: ModelUse) {
        switch use {
        case .writing: writing = ref
        case .explain: explain = ref
        case .dictation: break
        }
    }

    public func provider(_ id: UUID) -> ProviderConfiguration? { providers.first { $0.id == id } }

    /// "Unload after 2 min", for the delay menu.
    public static func delayTitle(_ seconds: Int) -> String {
        switch seconds {
        case keepLoaded: "Keep loaded"
        case ...0: "Unload at once"
        case 1..<60: "After \(seconds) s"
        case ..<3600: "After \(seconds / 60) min"
        default: seconds == 3600 ? "After 1 hour" : "After \(seconds / 3600) hours"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case writing, explain, dictation, providers, unloadDelay, speechUnloadDelay
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        writing = try? values.decodeIfPresent(LanguageModelRef.self, forKey: .writing)
        explain = try? values.decodeIfPresent(LanguageModelRef.self, forKey: .explain)
        dictation = try? values.decodeIfPresent(SpeechModelRef.self, forKey: .dictation)
        // One provider that no longer decodes is dropped, not the whole list.
        if let list = try? values.decodeIfPresent([Lenient<ProviderConfiguration>].self, forKey: .providers) {
            providers = list.compactMap(\.value)
        }
        if let delay = try? values.decodeIfPresent(Int.self, forKey: .unloadDelay) { unloadDelay = Self.clamp(delay) }
        speechUnloadDelay = (try? values.decodeIfPresent(Int.self, forKey: .speechUnloadDelay)).flatMap { $0 }.map(Self.clamp)
    }

    /// Up to 8 hours, or kept loaded.
    static func clamp(_ seconds: Int) -> Int {
        seconds < 0 ? keepLoaded : min(seconds, 28_800)
    }
}

/// Decodes a value or nothing, so one bad element doesn't fail its array.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}
