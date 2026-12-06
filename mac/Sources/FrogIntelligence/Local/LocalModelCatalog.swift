public import Foundation

/// A model Frog can download and run in FrogInference: Parakeet speech models (FluidAudio, Core ML) and MLX
/// language models.
public struct LocalModel: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case language, speech }
    public enum Runtime: String, Codable, Sendable { case mlx, parakeet }

    public let id: String
    public let name: String
    public let kind: Kind
    public let runtime: Runtime
    /// The Hugging Face repository the files come from.
    public let repository: String
    /// The Parakeet version ("v2", "v3", "ultra"); nil for MLX.
    public let variant: String?
    /// What the download fetches, checked against the Hugging Face file list on 2026-10-30.
    public let downloadBytes: Int64
    /// "25 European languages · automatic".
    public let languages: String
    /// One line about what it is for.
    public let summary: String
    public let license: String
    public let originalRepository: String

    public var isRecommended: Bool { id == Self.recommendedSpeechID || id == Self.recommendedLanguageID }
    public var sourceURL: URL { URL(string: "https://huggingface.co/\(repository)")! }
    public var englishOnly: Bool { runtime == .parakeet && variant == "v2" }
    public var runtimeName: String { runtime == .mlx ? "MLX on the GPU" : "FluidAudio on Core ML" }

    /// The files of the repository Frog downloads, as globs on their paths.
    public var filePatterns: [String] {
        switch runtime {
        case .mlx: ["*.json", "*.safetensors", "*.jinja", "*.txt", "*.model"]
        case .parakeet: parakeetComponents.map { "\($0).mlmodelc/*" } + ["parakeet_vocab.json"]
        }
    }

    /// The files a runtime cannot load without, relative to the model folder.
    public var requiredFiles: [String] {
        switch runtime {
        case .mlx: ["config.json", "tokenizer.json", "tokenizer_config.json"]
        case .parakeet: parakeetComponents.map { "\($0).mlmodelc/coremldata.bin" } + ["parakeet_vocab.json"]
        }
    }

    /// The Core ML components of a Parakeet conversion, each a `.mlmodelc` folder. Ultra ships only the joint with
    /// top-K outputs.
    public var parakeetComponents: [String] {
        ["Preprocessor", "Encoder", "Decoder", variant == "ultra" ? "JointDecisionv3" : "JointDecision"]
    }

    public var downloadSize: String { Self.byteCount(downloadBytes) }

    /// Bytes as Frog shows them, in English whatever the region.
    public static func byteCount(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en")))
    }

    // MARK: Catalog

    /// One recommended model of each kind, and one alternative where it covers what the recommended one does not.
    /// Entries are never removed, only hidden, so saved choices and downloads keep resolving. Whisper (WhisperKit) is
    /// gone: Apple's SpeechAnalyzer and Parakeet cover its languages, and a provider covers the rest.
    public static let catalog: [LocalModel] = [
        LocalModel(id: "parakeet-ultra", name: "Parakeet Ultra", kind: .speech, runtime: .parakeet,
                   repository: "FluidInference/parakeet-ultra-coreml", variant: "ultra", downloadBytes: 632_162_964,
                   languages: "25 European languages · automatic", summary: "Fast, accurate dictation · 25 European languages",
                   license: "CC-BY-4.0", originalRepository: "moondream/parakeet-ultra"),
        LocalModel(id: "qwen3.5-2b", name: "Qwen3.5 2B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Qwen3.5-2B-4bit", variant: nil, downloadBytes: 1_749_079_691,
                   languages: "201 languages", summary: "Fast corrections and short rewrites · 201 languages",
                   license: "Apache-2.0", originalRepository: "Qwen/Qwen3.5-2B"),
        LocalModel(id: "qwen3.5-0.8b", name: "Qwen3.5 0.8B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Qwen3.5-0.8B-4bit", variant: nil, downloadBytes: 652_027_143,
                   languages: "201 languages", summary: "Smallest and fastest, for spelling and punctuation",
                   license: "Apache-2.0", originalRepository: "Qwen/Qwen3.5-0.8B"),
        // Hidden unless downloaded or chosen: Parakeet Ultra supersedes v3, Qwen3.5 the Qwen3 models.
        LocalModel(id: "parakeet-v3", name: "NVIDIA Parakeet TDT v3", kind: .speech, runtime: .parakeet,
                   repository: "FluidInference/parakeet-tdt-0.6b-v3-coreml", variant: "v3", downloadBytes: 483_103_089,
                   languages: "25 European languages · automatic", summary: "The earlier multilingual Parakeet",
                   license: "CC-BY-4.0", originalRepository: "nvidia/parakeet-tdt-0.6b-v3"),
        LocalModel(id: "parakeet-v2", name: "NVIDIA Parakeet TDT v2 · English", kind: .speech, runtime: .parakeet,
                   repository: "FluidInference/parakeet-tdt-0.6b-v2-coreml", variant: "v2", downloadBytes: 464_413_247,
                   languages: "English only", summary: "English only",
                   license: "CC-BY-4.0", originalRepository: "nvidia/parakeet-tdt-0.6b-v2"),
        LocalModel(id: "qwen-0.6b", name: "Qwen3 0.6B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Qwen3-0.6B-4bit", variant: nil, downloadBytes: 351_383_618,
                   languages: "119 languages", summary: "The earlier small Qwen", license: "Apache-2.0", originalRepository: "Qwen/Qwen3-0.6B"),
        LocalModel(id: "qwen-1.7b", name: "Qwen3 1.7B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Qwen3-1.7B-4bit", variant: nil, downloadBytes: 984_013_244,
                   languages: "119 languages", summary: "The earlier Qwen", license: "Apache-2.0", originalRepository: "Qwen/Qwen3-1.7B"),
        LocalModel(id: "qwen-4b", name: "Qwen3 4B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Qwen3-4B-4bit", variant: nil, downloadBytes: 2_278_969_756,
                   languages: "119 languages", summary: "Larger, for longer rewrites", license: "Apache-2.0", originalRepository: "Qwen/Qwen3-4B"),
        LocalModel(id: "llama-1b", name: "Llama 3.2 1B Instruct · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Llama-3.2-1B-Instruct-4bit", variant: nil, downloadBytes: 712_575_975,
                   languages: "8 languages", summary: "Meta's small model", license: "Llama 3.2 Community License",
                   originalRepository: "meta-llama/Llama-3.2-1B-Instruct"),
        LocalModel(id: "llama-3b", name: "Llama 3.2 3B Instruct · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/Llama-3.2-3B-Instruct-4bit", variant: nil, downloadBytes: 1_824_807_894,
                   languages: "8 languages", summary: "Meta's mid-size model", license: "Llama 3.2 Community License",
                   originalRepository: "meta-llama/Llama-3.2-3B-Instruct"),
        LocalModel(id: "gemma-1b", name: "Gemma 3 1B · 4-bit", kind: .language, runtime: .mlx,
                   repository: "mlx-community/gemma-3-1b-it-4bit", variant: nil, downloadBytes: 771_860_852,
                   languages: "140 languages", summary: "Google's small model", license: "Gemma Terms",
                   originalRepository: "google/gemma-3-1b-it"),
    ]

    public static let recommendedSpeechID = "parakeet-ultra"
    public static let recommendedLanguageID = "qwen3.5-2b"
    /// What a fresh Models page lists. Others appear once downloaded or chosen.
    public static let shownIDs: Set<String> = ["parakeet-ultra", "qwen3.5-2b", "qwen3.5-0.8b"]

    public static func find(_ id: String) -> LocalModel? { catalog.first { $0.id == id } }
}
