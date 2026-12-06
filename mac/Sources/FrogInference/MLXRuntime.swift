import Foundation
import FrogCore
import FrogIntelligence
import MLX
import MLXLLM
import MLXLMCommon

/// Language models on MLX. One model at a time; unloading drops it and empties MLX's buffer cache, so its memory goes
/// back to macOS (and the service exits once nothing is loaded).
actor MLXRuntime: LanguageRuntime {
    private var container: ModelContainer?
    private var id: String?
    private let log = Log(category: "inference-mlx")

    /// MLX keeps freed buffers for reuse, by default up to its whole memory limit: a cache that grows through a long
    /// generation and holds on to the weights of a replaced model. MLX suggests 20 MB of cache for a language model.
    static let bufferCache = 20 * 1024 * 1024

    var loadedID: String? { id }

    func load(_ spec: ModelSpec) async throws {
        guard id != spec.id else { return }
        await unload()
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let loaded: ModelContainer
        do {
            loaded = try await LLMModelFactory.shared.loadContainer(configuration: ModelConfiguration(directory: URL(fileURLWithPath: spec.path)))
        } catch is CancellationError {
            MLX.Memory.clearCache()
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                MLX.Memory.clearCache()
                throw CancellationError()
            }
            throw IntelligenceError(Self.loadFailure(error, name: spec.name))
        }
        if Task.isCancelled {
            MLX.Memory.clearCache()
            throw CancellationError()
        }
        await Self.warmUp(loaded)
        if Task.isCancelled {
            MLX.Memory.clearCache()
            throw CancellationError()
        }
        container = loaded
        id = spec.id
        log.info("Loaded \(spec.id) in \(Int((ContinuousClock.now - started).milliseconds)) ms")
    }

    func generate(_ request: GenerationRequest, onPiece: @escaping @Sendable (String) -> Void) async throws -> GenerationPieces.End {
        guard let container else { throw IntelligenceError("The local model is not loaded. Try again.", transient: true) }
        var chat: [Chat.Message] = []
        if !request.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chat.append(.system(request.instructions))
        }
        chat += request.messages.map { $0.role == .user ? .user($0.text) : .assistant($0.text) }
        let input = try await container.prepare(input: UserInput(prompt: .chat(chat), additionalContext: ["enable_thinking": false]))
        try Task.checkCancellation()
        let parameters = GenerateParameters(maxTokens: request.options.maxTokens, temperature: Float(request.options.temperature))
        let stream = try await container.generate(input: input, parameters: parameters)
        var stop: GenerateStopReason?
        for await generation in stream {
            if Task.isCancelled { break }
            switch generation {
            case .chunk(let text): onPiece(text)
            case .info(let info): stop = info.stopReason
            case .toolCall: break
            }
        }
        MLX.Memory.clearCache()
        try Task.checkCancellation()
        switch stop {
        case .stop, nil: return .stop
        case .length: return .length
        case .cancelled: throw CancellationError()
        }
    }

    func unload() async {
        guard container != nil || id != nil else { return }
        container = nil
        id = nil
        MLX.Memory.cacheLimit = Self.bufferCache
        MLX.Memory.clearCache()
        log.info("Unloaded the language model")
    }

    /// Generates one token through the chat template, so the Metal kernels are compiled and the template parsed before
    /// the first request instead of during it. A failure here is left for the request to report.
    static func warmUp(_ container: ModelContainer) async {
        guard !Task.isCancelled else { return }
        MLX.Memory.cacheLimit = bufferCache
        guard let input = try? await container.prepare(input: UserInput(prompt: .chat([.system("Reply with OK."), .user("OK")]),
                                                                        additionalContext: ["enable_thinking": false])),
              !Task.isCancelled,
              let stream = try? await container.generate(input: input, parameters: GenerateParameters(maxTokens: 1, temperature: 0)) else { return }
        for await _ in stream {
            if Task.isCancelled { break }
        }
        MLX.Memory.clearCache()
    }

    /// A model that downloaded completely and does not load may have damaged files. The library's own text stays.
    static func loadFailure(_ error: any Error, name: String) -> String {
        var original = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = original.last, !".!?".contains(last) { original += "." }
        return "Could not load \(name): \(original) Its files may be damaged: in Models, choose Check files in its menu."
    }
}
