public import Foundation

/// The messages between the app and the FrogInference XPC service (docs/rebuild/architecture.md, rule 5).
///
/// The wire format is the XPC framework's Codable encoding (`XPCSession` / `XPCListener`, macOS 14+, Sendable on
/// macOS 26). Plain Codable structs instead of an `@objc` `NSXPCConnection` protocol: no `NSSecureCoding` classes,
/// no Objective-C proxies that are not Sendable, and every message is a value Swift 6 can check. New calls add a
/// `Command` case and, when they need them, optional fields, so an older service and a newer app still talk.
///
/// Tokens stream back by long polling: `generate` starts a generation and returns at once, then each `poll` returns
/// the pieces written since the last one, waiting up to `InferenceService.pollWait` for the next. Every message stays a
/// plain request and reply with its own timeout, so a crashed or hung service is noticed within one poll, and a reply
/// carries all pieces that piled up while it travelled (no per-token round trip).
public struct InferenceRequest: Codable, Sendable, Equatable {
    public enum Command: String, Codable, Sendable {
        /// Answers at once; proves the service is up.
        case ping
        /// What the service is and holds.
        case status
        /// Loads `model` (and unloads another model of its kind first).
        case load
        /// Unloads the models of `kinds`, or every model when it is nil, and gives their memory back.
        case unload
        /// Starts `generation` with `model`. Answers once it has started; the text comes through `poll`.
        case generate
        /// The pieces of generation `session` after the first `after`.
        case poll
        /// Stops generation `session`.
        case cancel
        /// Transcribes `audio` with `model`.
        case transcribe
    }

    public var command: Command
    public var model: ModelSpec?
    public var generation: GenerationRequest?
    public var session: UUID?
    /// For `poll`: how many pieces the app already has.
    public var after: Int?
    public var audio: AudioRequest?
    public var kinds: [ModelSpec.Kind]?

    public init(_ command: Command, model: ModelSpec? = nil, generation: GenerationRequest? = nil, session: UUID? = nil,
                after: Int? = nil, audio: AudioRequest? = nil, kinds: [ModelSpec.Kind]? = nil) {
        self.command = command
        self.model = model
        self.generation = generation
        self.session = session
        self.after = after
        self.audio = audio
        self.kinds = kinds
    }

    public static let ping = InferenceRequest(.ping)
    public static let status = InferenceRequest(.status)
}

/// A downloaded model as the service needs it: where its files are and which runtime reads them.
public struct ModelSpec: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case language, speech }
    public enum Runtime: String, Codable, Sendable { case mlx, parakeet }

    public var id: String
    public var name: String
    public var kind: Kind
    public var runtime: Runtime
    /// The model's folder, absolute.
    public var path: String
    /// The Parakeet version ("v2", "v3", "ultra").
    public var variant: String?

    public init(id: String, name: String, kind: Kind, runtime: Runtime, path: String, variant: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.runtime = runtime
        self.path = path
        self.variant = variant
    }
}

public struct GenerationRequest: Codable, Sendable, Equatable {
    /// Chosen by the app, so a repeated `generate` (after a reconnect) starts nothing twice.
    public var session: UUID
    public var messages: [ChatMessage]
    public var instructions: String
    public var options: GenerationOptions

    public init(session: UUID = UUID(), messages: [ChatMessage], instructions: String, options: GenerationOptions) {
        self.session = session
        self.messages = messages
        self.instructions = instructions
        self.options = options
    }
}

public struct AudioRequest: Codable, Sendable, Equatable {
    /// 16 kHz mono Float32 samples, little endian, as one blob: XPC copies it in one piece.
    public var samples: Data
    /// A language code, or nil for automatic.
    public var language: String?

    public init(samples: Data, language: String? = nil) {
        self.samples = samples
        self.language = language
    }

    public init(samples: [Float], language: String? = nil) {
        self.samples = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        self.language = language
    }

    public var floats: [Float] {
        let count = samples.count / MemoryLayout<Float>.size
        var floats = [Float](repeating: 0, count: count)
        _ = floats.withUnsafeMutableBytes { samples.copyBytes(to: $0, count: count * MemoryLayout<Float>.size) }
        return floats
    }
}

public struct InferenceReply: Codable, Sendable, Equatable {
    /// Set when the service could not do what was asked.
    public var error: String?
    /// Whether doing it again can succeed (the model was busy, memory was short).
    public var transient: Bool?
    /// The answer to `status`.
    public var status: InferenceStatus?
    /// The answer to `poll`.
    public var pieces: GenerationPieces?
    /// The answer to `transcribe`.
    public var transcript: String?
    /// The ids of the models loaded after `load` or `unload`.
    public var loaded: [String]?

    public init(error: String? = nil, transient: Bool? = nil, status: InferenceStatus? = nil, pieces: GenerationPieces? = nil,
                transcript: String? = nil, loaded: [String]? = nil) {
        self.error = error
        self.transient = transient
        self.status = status
        self.pieces = pieces
        self.transcript = transcript
        self.loaded = loaded
    }
}

/// What a generation wrote since the last poll.
public struct GenerationPieces: Codable, Sendable, Equatable {
    public enum End: String, Codable, Sendable {
        /// The model finished its answer.
        case stop
        /// The model reached its token limit.
        case length
        /// The generation was cancelled.
        case cancelled
        /// It failed; `GenerationPieces.error` says why.
        case failed
    }

    /// Text pieces, in order. Index of the first one is the poll's `after`.
    public var texts: [String]
    /// The model is loading first (shown as "Loading …").
    public var loading: Bool
    /// The model is reasoning (shown as thinking, never as text).
    public var thinking: Bool
    /// Set once the generation is over and every piece was delivered.
    public var end: End?
    public var error: String?

    public init(texts: [String] = [], loading: Bool = false, thinking: Bool = false, end: End? = nil, error: String? = nil) {
        self.texts = texts
        self.loading = loading
        self.thinking = thinking
        self.end = end
        self.error = error
    }
}

/// What the service reports about itself.
public struct InferenceStatus: Codable, Sendable, Equatable {
    public var processID: Int32
    /// Seconds since the service process started.
    public var uptime: Double
    /// Physical memory footprint of the service, in bytes.
    public var memoryFootprint: UInt64
    /// The ids of the models loaded right now.
    public var loadedModels: [String]
    /// The service's `CFBundleVersion`, so the app can tell when it talks to a stale service.
    public var version: String

    public init(processID: Int32, uptime: Double, memoryFootprint: UInt64, loadedModels: [String], version: String) {
        self.processID = processID
        self.uptime = uptime
        self.memoryFootprint = memoryFootprint
        self.loadedModels = loadedModels
        self.version = version
    }
}

/// Names shared by the app and the service.
public enum InferenceService {
    /// The XPC service's bundle identifier, which is also the name the app connects to: the app's own identifier plus
    /// `.inference` (scripts/build-app.sh builds it that way), so a side-by-side build talks to its own service.
    public static func serviceName(appBundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
        (appBundleIdentifier ?? "xyz.beffa.frog") + ".inference"
    }

    /// The longest a `poll` waits for a new piece before answering with none.
    public static let pollWait: Duration = .seconds(2)
}
