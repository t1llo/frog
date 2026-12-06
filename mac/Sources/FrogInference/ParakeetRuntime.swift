@preconcurrency import CoreML
import FluidAudio
import Foundation
import FrogCore
import FrogIntelligence

/// Parakeet speech models on FluidAudio, from Frog's own model folder. Only the app's explicit download contacts the
/// network; loading bypasses FluidAudio's convenience loaders and their automatic download.
actor ParakeetRuntime: SpeechRuntime {
    private var manager: AsrManager?
    private var id: String?
    private var version: AsrModelVersion = .v3
    private let log = Log(category: "inference-parakeet")

    /// A little over the second Parakeet needs at least, at 16 kHz.
    static let warmUpSamples = 17_600

    var loadedID: String? { id }

    static func version(_ variant: String?) -> AsrModelVersion {
        switch variant {
        case "v2": .v2
        case "ultra": .ultra
        default: .v3
        }
    }

    func load(_ spec: ModelSpec) async throws {
        guard id != spec.id else { return }
        await unload()
        let directory = URL(fileURLWithPath: spec.path, isDirectory: true)
        let version = Self.version(spec.variant)
        let names = ["Preprocessor", "Encoder", "Decoder", spec.variant == "ultra" ? "JointDecisionv3" : "JointDecision"]
        let started = ContinuousClock.now
        @Sendable func component(_ name: String, cpuOnly: Bool = false) async throws -> MLModel {
            try Task.checkCancellation()
            let config = MLModelConfiguration()
            // FluidAudio's Neural Engine default also serves iOS background work. On the Mac the GPU avoids the
            // encoder's long cold Neural Engine specialization and still runs fast. The front end stays on the CPU.
            config.computeUnits = cpuOnly ? .cpuOnly : .cpuAndGPU
            return try await MLModel.load(contentsOf: directory.appendingPathComponent(name + ".mlmodelc"), configuration: config)
        }
        do {
            // The four components are independent: loading them side by side takes about as long as the encoder.
            async let preprocessor = component(names[0], cpuOnly: true)
            async let encoder = component(names[1])
            async let decoder = component(names[2])
            async let joint = component(names[3])
            let raw = try JSONDecoder().decode([String: String].self,
                                               from: Data(contentsOf: directory.appendingPathComponent("parakeet_vocab.json")))
            let vocabulary = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in Int(key).map { ($0, value) } })
            guard !vocabulary.isEmpty else { throw IntelligenceError("The Parakeet vocabulary is empty. Delete and download the model again.") }
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndGPU
            let models = AsrModels(encoder: try await encoder, preprocessor: try await preprocessor, decoder: try await decoder,
                                   joint: try await joint, configuration: config, vocabulary: vocabulary, version: version)
            let engine = AsrManager(models: models)
            try Task.checkCancellation()
            manager = engine
            self.version = version
            id = spec.id
        } catch let error as IntelligenceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw IntelligenceError(MLXRuntime.loadFailure(error, name: spec.name))
        }
        // The first prediction of each component is slow while Core ML prepares it for the GPU. Paying that here, on
        // silence, keeps it out of the first dictation.
        _ = try? await transcribe([Float](repeating: 0, count: Self.warmUpSamples), language: nil)
        if Task.isCancelled {
            await unload()
            throw CancellationError()
        }
        log.info("Loaded \(spec.id) in \(Int((ContinuousClock.now - started).milliseconds)) ms")
    }

    /// Each transcription starts from a fresh decoder state, so one never hands the end of its utterance to the next.
    func transcribe(_ samples: [Float], language: String?) async throws -> String {
        guard let manager else { throw IntelligenceError("The Parakeet model is not loaded. Try again.", transient: true) }
        // Parakeet reads at least a second; a shorter ending is padded with silence instead of failing.
        var samples = samples
        if samples.count < 16_000 { samples += [Float](repeating: 0, count: 16_000 - samples.count) }
        var state = try TdtDecoderState(decoderLayers: version.decoderLayers)
        let hint = language.flatMap { Language(rawValue: $0) }
        let result = try await manager.transcribe(samples, decoderState: &state, language: hint)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func unload() async {
        guard manager != nil || id != nil else { return }
        await manager?.cleanup()
        manager = nil
        id = nil
        log.info("Unloaded the speech model")
    }
}
