@preconcurrency import AVFoundation
import Foundation
import FrogCore
import Speech
import Synchronization

/// Apple's SpeechAnalyzer and SpeechTranscriber, in process. The OS keeps the language assets; Frog asks for them
/// once per language. Audio goes to the analyzer while recording, so stopping only finalises the last words.
enum AppleSpeech {
    /// The locale for a language code ("de"), or the system's when it is nil or "auto". nil when SpeechTranscriber
    /// doesn't support it.
    static func locale(for language: String?) async -> Locale? {
        let wanted = language.flatMap { $0 == "auto" || $0.isEmpty ? nil : Locale(identifier: $0) } ?? Locale.current
        return await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
    }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func availability(language: String?) async -> ModelAvailability {
        guard SpeechTranscriber.isAvailable else {
            return .unavailable("Apple's speech recognition isn't available on this Mac. Download Parakeet or connect a provider.")
        }
        guard let locale = await locale(for: language) else {
            return .unavailable("Apple's speech recognition doesn't support this language. Choose Parakeet or a provider for dictation.")
        }
        switch await AssetInventory.status(forModules: [transcriber(locale)]) {
        case .installed: return .available
        case .downloading: return .needsPreparation("macOS is downloading the speech model for \(name(locale)).")
        case .supported: return .needsPreparation("macOS downloads the speech model for \(name(locale)) the first time you dictate.")
        case .unsupported: return .unavailable("Apple's speech recognition doesn't support \(name(locale)). Choose Parakeet or a provider.")
        @unknown default: return .unavailable("Apple's speech recognition isn't available right now.")
        }
    }

    static func name(_ locale: Locale) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Installs the language's assets when macOS doesn't have them yet.
    static func installAssets(_ locale: Locale) async throws {
        let module = transcriber(locale)
        guard await AssetInventory.status(forModules: [module]) != .installed else { return }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw IntelligenceError("macOS could not download the speech model for \(name(locale)). Check your connection and try again.",
                                    transient: true)
        }
    }
}

/// One recording through SpeechAnalyzer. The analyzer starts once its assets are in; samples recorded before that
/// wait in the recording and are fed first, so nothing said while macOS installs the language is lost.
final class AppleTranscriber: StreamingTranscriber, @unchecked Sendable {
    let partials: AsyncStream<String>
    private let partialsContinuation: AsyncStream<String>.Continuation
    private let language: String?
    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var pending: [[Float]] = []
    private var converter: Converter?
    private var analyzer: SpeechAnalyzer?
    private var results: Task<String, any Error>?
    private var setup: Task<Void, any Error>?
    private var failed = false
    private var cancelled = false
    private let log = Log(category: "apple-speech")

    init(language: String?) {
        self.language = language
        (partials, partialsContinuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        setup = Task { try await self.start() }
    }

    private func start() async throws {
        guard let locale = await AppleSpeech.locale(for: language) else {
            throw IntelligenceError("Apple's speech recognition doesn't support this language. Choose Parakeet or a provider for dictation.")
        }
        try await AppleSpeech.installAssets(locale)
        try Task.checkCancellation()
        let module = AppleSpeech.transcriber(locale)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let converter = try Converter(target: format)
        let partials = partialsContinuation
        let results = Task {
            var finished = ""
            for try await result in module.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    finished = TranscriptJoin.join([finished, text])
                    partials.yield(finished)
                } else {
                    partials.yield(TranscriptJoin.join([finished, text]))
                }
            }
            return finished
        }
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            continuation.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let stored = lock.withLock { () -> Bool in
            guard !cancelled, !Task.isCancelled else {
                pending = []
                return false
            }
            self.analyzer = analyzer
            self.results = results
            self.converter = converter
            self.input = continuation
            // What was recorded meanwhile goes first, before any later sample can.
            for samples in pending { if let buffer = converter.buffer(samples) { continuation.yield(AnalyzerInput(buffer: buffer)) } }
            pending = []
            return true
        }
        if !stored {
            continuation.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
    }

    func append(_ samples: [Float]) {
        let target = lock.withLock { () -> (AsyncStream<AnalyzerInput>.Continuation, Converter)? in
            guard !cancelled else { return nil }
            guard let input, let converter else {
                pending.append(samples)
                return nil
            }
            return (input, converter)
        }
        guard let (input, converter) = target, let buffer = converter.buffer(samples) else { return }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    func transcript(of audio: [Float]) async throws -> String {
        partialsContinuation.finish()
        let streamed = lock.withLock { failed ? nil : setup }
        if let streamed {
            do {
                try await streamed.value
                let (input, analyzer, results) = lock.withLock { (self.input, self.analyzer, self.results) }
                if let input, let analyzer, let results {
                    input.finish()
                    do {
                        try await analyzer.finalizeAndFinishThroughEndOfInput()
                        return try await results.value
                    } catch {
                        results.cancel()
                        await analyzer.cancelAndFinishNow()
                        throw error
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as IntelligenceError where !error.isTransient {
                throw error
            } catch {
                log.info("Streaming recognition failed, reading the recording again: \(error)")
            }
            lock.withLock { failed = true }
        }
        // Another try (or a failed stream): read the whole recording in one pass.
        return try await Self.transcribeOnce(audio, language: language)
    }

    static func transcribeOnce(_ audio: [Float], language: String?) async throws -> String {
        guard let locale = await AppleSpeech.locale(for: language) else {
            throw IntelligenceError("Apple's speech recognition doesn't support this language. Choose Parakeet or a provider for dictation.")
        }
        try await AppleSpeech.installAssets(locale)
        try Task.checkCancellation()
        let module = AppleSpeech.transcriber(locale)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        let converter = try Converter(target: format)
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let results = Task {
            var text = ""
            for try await result in module.results where result.isFinal {
                text = TranscriptJoin.join([text, String(result.text.characters)])
            }
            return text
        }
        do {
            try await analyzer.start(inputSequence: stream)
            var offset = 0
            while offset < audio.count {
                try Task.checkCancellation()
                let end = min(audio.count, offset + 16_000)
                if let buffer = converter.buffer(Array(audio[offset..<end])) { continuation.yield(AnalyzerInput(buffer: buffer)) }
                offset = end
            }
            continuation.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await results.value
        } catch is CancellationError {
            continuation.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        } catch {
            continuation.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw IntelligenceError("Apple's speech recognition failed. Try again.", transient: true)
        }
    }

    func cancel() async {
        let (setup, input, analyzer, results) = lock.withLock {
            self.cancelled = true
            self.pending = []
            let snapshot = (self.setup, self.input, self.analyzer, self.results)
            self.input = nil
            self.analyzer = nil
            self.results = nil
            return snapshot
        }
        setup?.cancel()
        input?.finish()
        results?.cancel()
        await analyzer?.cancelAndFinishNow()
        _ = try? await setup?.value
        partialsContinuation.finish()
    }
}

/// Turns the microphone's 16 kHz mono Float32 samples into the analyzer's format.
final class Converter: @unchecked Sendable {
    private let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let target: AVAudioFormat
    private let converter: AVAudioConverter?
    private let lock = NSLock()

    init(target: AVAudioFormat?) throws {
        self.target = target ?? source
        if self.target == source {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: source, to: self.target) else {
                throw IntelligenceError("Frog can't convert the microphone's audio for Apple's speech recognition.")
            }
            self.converter = converter
        }
    }

    func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        guard let converter else { return input }
        let ratio = target.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount((Double(samples.count) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        return lock.withLock {
            nonisolated(unsafe) var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied {
                    state.pointee = .noDataNow
                    return nil
                }
                supplied = true
                state.pointee = .haveData
                return input
            }
            return status == .error ? nil : output
        }
    }
}
