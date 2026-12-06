import Foundation
import FrogCore
import Synchronization

/// Recognises one recording: fed while it records, asked for the transcript once it stops. A failed `transcript` may
/// be asked again with the same audio.
protocol StreamingTranscriber: AnyObject, Sendable {
    /// New samples, from the capture queue. Must return at once.
    func append(_ samples: [Float])
    /// Text recognised so far, when the backend shows it while recording.
    var partials: AsyncStream<String> { get }
    /// Whether transcription is currently waiting on a cold model load.
    var isModelLoading: Bool { get }
    /// Reports cold model-loading transitions until finished or cancelled.
    var modelLoadingUpdates: AsyncStream<Bool> { get }
    /// The transcript of `audio`, every sample of the recording.
    func transcript(of audio: [Float]) async throws -> String
    func cancel() async
}

extension StreamingTranscriber {
    var isModelLoading: Bool { false }
    var modelLoadingUpdates: AsyncStream<Bool> { AsyncStream { $0.finish() } }
}

/// One recording, from the microphone opening to its transcript.
///
/// States: recording → stopped → (transcribing → done | failed, retryable) or cancelled. The audio is kept until a
/// transcript came back or the recording was cancelled, so a transient failure can be retried with the same words.
final class LiveRecordingSession: RecordingSession, @unchecked Sendable {
    enum State: Equatable, Sendable { case recording, stopped, transcribing, done, cancelled }

    /// Less than this (0.2 s) is a key tapped by mistake.
    static let minimumSamples = 3_200

    let updates: AsyncStream<RecordingUpdate>
    let modelLoadingUpdates: AsyncStream<Bool>
    private let continuation: AsyncStream<RecordingUpdate>.Continuation
    private let modelLoadingContinuation: AsyncStream<Bool>.Continuation
    private let engine: any AudioCaptureEngine
    private let muting: (any OutputMuting)?
    private let transcriber: any StreamingTranscriber
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recordedSamples = 0
    private var stateValue = State.recording
    private var lastLevel: TimeInterval = 0
    private var partialsTask: Task<Void, Never>?
    private var loadingTask: Task<Void, Never>?
    private var stopTask: Task<Double, Never>?
    private let log = Log(category: "recording")

    var state: State { lock.withLock { stateValue } }
    var isModelLoading: Bool { transcriber.isModelLoading }

    /// Opens the microphone off `@MainActor`. Throws when it can't, with nothing left open.
    init(engine: any AudioCaptureEngine, muting: (any OutputMuting)?, transcriber: any StreamingTranscriber,
         microphoneUID: String?) async throws {
        self.engine = engine
        self.muting = muting
        self.transcriber = transcriber
        (updates, continuation) = AsyncStream.makeStream(of: RecordingUpdate.self, bufferingPolicy: .bufferingNewest(32))
        (modelLoadingUpdates, modelLoadingContinuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(4))
        if let muting {
            do { try muting.mute() } catch { log.info("Muting failed: \(error)") }
        }
        do {
            try await engine.start(deviceUID: microphoneUID) { [weak self] chunk in self?.receive(chunk) }
        } catch {
            muting?.restore()
            continuation.finish()
            modelLoadingContinuation.finish()
            throw error
        }
        if Task.isCancelled {
            await engine.stop()
            muting?.restore()
            continuation.finish()
            modelLoadingContinuation.finish()
            throw CancellationError()
        }
        let partials = transcriber.partials
        let updatesCont = continuation
        partialsTask = Task {
            for await text in partials { updatesCont.yield(.partial(text)) }
        }
        let loadingStream = transcriber.modelLoadingUpdates
        let loadingCont = modelLoadingContinuation
        if transcriber.isModelLoading {
            updatesCont.yield(.modelLoading(true))
            loadingCont.yield(true)
        }
        loadingTask = Task {
            for await loading in loadingStream {
                updatesCont.yield(.modelLoading(loading))
                loadingCont.yield(loading)
            }
            loadingCont.finish()
        }
    }

    private func receive(_ chunk: [Float]) {
        let now = ProcessInfo.processInfo.systemUptime
        let (recording, showLevel) = lock.withLock { () -> (Bool, Bool) in
            guard stateValue == .recording else { return (false, false) }
            samples.append(contentsOf: chunk)
            guard now - lastLevel >= 0.05 else { return (true, false) }
            lastLevel = now
            return (true, true)
        }
        guard recording else { return }
        transcriber.append(chunk)
        if showLevel { continuation.yield(.level(Self.level(chunk))) }
    }

    /// The loudness of a buffer for a meter: RMS in dB, from −50 dB (0) to 0 dB (1).
    static func level(_ chunk: [Float]) -> Float {
        guard !chunk.isEmpty else { return 0 }
        let power = chunk.reduce(Float(0)) { $0 + $1 * $1 } / Float(chunk.count)
        let decibels = 10 * log10(max(power, 1e-10))
        return max(0, min(1, (decibels + 50) / 50))
    }

    @discardableResult
    func stop() async -> Double {
        let task: Task<Double, Never>? = lock.withLock {
            if let existing = stopTask { return existing }
            guard stateValue == .recording else { return nil }
            let created = Task {
                // The last buffers arrive while the engine drains; the state changes only after them.
                await engine.stop()
                muting?.restore()
                let count = lock.withLock { () -> Int in
                    if stateValue == .recording {
                        recordedSamples = samples.count
                        stateValue = .stopped
                    }
                    stopTask = nil
                    return max(samples.count, recordedSamples)
                }
                continuation.finish()
                return Double(count) / 16_000
            }
            stopTask = created
            return created
        }
        if let task {
            return await task.value
        }
        return Double(lock.withLock { max(samples.count, recordedSamples) }) / 16_000
    }

    func transcribe() async throws -> String {
        await stop()
        let audio = try lock.withLock { () throws -> [Float] in
            switch stateValue {
            case .cancelled: throw CancellationError()
            case .transcribing: throw IntelligenceError("This recording is being transcribed already.")
            case .done: throw IntelligenceError("This recording was transcribed already.")
            case .recording, .stopped:
                stateValue = .transcribing
                return samples
            }
        }
        guard audio.count >= Self.minimumSamples else {
            finish(.done)
            throw IntelligenceError("No speech recorded. Hold the shortcut longer, or use toggle mode.")
        }
        do {
            let text = try await Perf.measure("dictation.transcribe") {
                try await transcriber.transcript(of: audio)
            }
            guard state != .cancelled else { throw CancellationError() }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                finish(.done)
                throw IntelligenceError("No speech detected.")
            }
            finish(.done)
            return trimmed
        } catch {
            // The audio stays for another try unless the recording was cancelled meanwhile.
            lock.withLock { if stateValue == .transcribing { stateValue = .stopped } }
            throw error
        }
    }

    private func finish(_ state: State) {
        lock.withLock {
            stateValue = state
            samples = []
        }
        partialsTask?.cancel()
        loadingTask?.cancel()
        modelLoadingContinuation.finish()
    }

    func cancel() async {
        let (wasRecording, pendingStop) = lock.withLock { () -> (Bool, Task<Double, Never>?) in
            let pending = stopTask
            let recording = stateValue == .recording && pending == nil
            stateValue = .cancelled
            samples = []
            return (recording, pending)
        }
        if let pendingStop {
            _ = await pendingStop.value
        } else if wasRecording {
            await engine.stop()
            muting?.restore()
        }
        continuation.finish()
        modelLoadingContinuation.finish()
        partialsTask?.cancel()
        loadingTask?.cancel()
        await transcriber.cancel()
    }

    deinit {
        muting?.restore()
        partialsTask?.cancel()
        loadingTask?.cancel()
        continuation.finish()
        modelLoadingContinuation.finish()
    }
}

/// Joins recognised pieces with a space, except where both sides are in a script written without spaces (Chinese,
/// Japanese, Thai).
enum TranscriptJoin {
    static func join(_ pieces: [String]) -> String {
        var text = ""
        for piece in pieces.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !piece.isEmpty {
            if let last = text.unicodeScalars.last, let first = piece.unicodeScalars.first,
               !(writtenWithoutSpaces(last) && writtenWithoutSpaces(first)) { text += " " }
            text += piece
        }
        return text
    }

    private static func writtenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: true // Thai, Lao, Myanmar, Khmer
        case 0x3000...0x312F, 0x31F0...0x31FF: true // CJK punctuation, kana, Bopomofo
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true // Han
        case 0xFF00...0xFF9F: true // Full-width punctuation and half-width kana
        default: false
        }
    }
}

/// Parakeet in FrogInference, transcribed incrementally while recording: once at least `minChunkSamples` (8 s) are
/// buffered, natural speech pauses (`>= 0.35 s` below −38 dB RMS) trigger a clean split at the silence midpoint so live
/// partial text appears early and stopping leaves only the final phrase. Continuous speech without pauses still falls
/// back to the 30-second hard cap (with a 1-second tail margin) so memory and final latency stay bounded.
///
/// Audio is buffered from millisecond 0 even while a cold local model loads in the background: if a chunk triggers
/// during the load, its background task awaits the in-flight load seamlessly and emits partials as soon as the model is
/// ready. Exact `committed` sample accounting guarantees `transcript(of: audio)` always covers `audio[committed...]`
/// with zero dropped or duplicated words.
final class WindowedTranscriber: StreamingTranscriber, @unchecked Sendable {
    typealias Transcribe = @Sendable ([Float]) async throws -> String

    static let window = 30 * 16_000
    static let defaultTailMargin = 16_000
    static let samplesCompletingWindow = window + defaultTailMargin
    /// Minimum buffered speech before looking for a natural pause (8 s at 16 kHz).
    static let defaultMinChunkSamples = 8 * 16_000
    /// Minimum contiguous quiet duration that marks a natural pause (0.35 s at 16 kHz).
    static let defaultSilenceSamples = 5_600
    /// RMS energy below −38 dB (`10^(-38 / 20) ≈ 0.01259`).
    static let defaultSilenceThreshold: Float = 0.0126
    /// RMS analysis frame size (10 ms at 16 kHz; evenly divides 5,600 samples).
    static let defaultFrameSamples = 160

    let partials: AsyncStream<String>
    let modelLoadingUpdates: AsyncStream<Bool>
    private let partialsContinuation: AsyncStream<String>.Continuation
    private let modelLoadingContinuation: AsyncStream<Bool>.Continuation
    private let transcribe: Transcribe
    private let windowSize: Int
    private let samplesToComplete: Int
    private let minChunkSamples: Int
    private let silenceSamples: Int
    private let silenceThreshold: Float
    private let frameSamples: Int
    private let lock = NSLock()
    /// Transcripts of finished windows, in order, and how many samples they cover.
    private var completed: [String] = []
    private var committed = 0
    private var windowTask: Task<Void, Never>?
    private var loadWatcher: Task<Void, Never>?
    private var modelLoading: Bool
    private var cancelled = false
    private var windowFailed = false
    /// The samples after the committed windows.
    private var buffer: [Float] = []
    /// Incremental silence-scan state over `buffer` so `append(_:)` stays O(1) amortized.
    private var scannedOffset = 0
    private var quietRunStart: Int?
    private var lastValidSplit: Int?

    var isModelLoading: Bool { lock.withLock { modelLoading } }

    init(
        windowSize: Int = WindowedTranscriber.window,
        tailMargin: Int = WindowedTranscriber.defaultTailMargin,
        minChunkSamples: Int = WindowedTranscriber.defaultMinChunkSamples,
        silenceSamples: Int = WindowedTranscriber.defaultSilenceSamples,
        silenceThreshold: Float = WindowedTranscriber.defaultSilenceThreshold,
        frameSamples: Int = WindowedTranscriber.defaultFrameSamples,
        isInitiallyLoading: Bool = false,
        waitForLoad: (@Sendable () async -> Void)? = nil,
        transcribe: @escaping Transcribe
    ) {
        self.windowSize = windowSize
        samplesToComplete = windowSize + tailMargin
        self.minChunkSamples = minChunkSamples
        self.silenceSamples = silenceSamples
        self.silenceThreshold = silenceThreshold
        self.frameSamples = max(1, frameSamples)
        self.modelLoading = isInitiallyLoading
        self.transcribe = transcribe
        (partials, partialsContinuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        (modelLoadingUpdates, modelLoadingContinuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(4))
        if isInitiallyLoading, let waitForLoad {
            modelLoadingContinuation.yield(true)
            loadWatcher = Task { [weak self] in
                await waitForLoad()
                self?.setModelLoading(false)
            }
        } else {
            modelLoadingContinuation.finish()
        }
    }

    func append(_ samples: [Float]) {
        lock.withLock {
            guard !cancelled else { return }
            buffer.append(contentsOf: samples)
            // One chunk at a time; the next starts when it is done.
            guard windowTask == nil, !windowFailed else { return }
            guard let chunkCount = nextChunkSizeLocked() else { return }
            startWindowLocked(Array(buffer[0..<chunkCount]))
        }
    }

    private func nextChunkSizeLocked() -> Int? {
        if silenceSamples > 0, minChunkSamples > 0, minChunkSamples <= windowSize,
           let split = scanSilenceSplitLocked() {
            return split
        }
        if buffer.count >= samplesToComplete {
            return windowSize
        }
        return nil
    }

    private func scanSilenceSplitLocked() -> Int? {
        let step = max(1, min(frameSamples, silenceSamples >= 4 ? silenceSamples / 4 : silenceSamples))
        let thresholdSq = silenceThreshold * silenceThreshold

        while scannedOffset + step <= buffer.count {
            let frameStart = scannedOffset
            let frameEnd = frameStart + step
            if Self.rmsSquared(buffer, from: frameStart, to: frameEnd) < thresholdSq {
                if quietRunStart == nil {
                    // Refine the leading edge inside the preceding loud frame so pauses aren't clipped by frame alignment.
                    var refinedStart = frameStart
                    let minStart = max(0, frameStart - step)
                    while refinedStart > minStart, abs(buffer[refinedStart - 1]) < silenceThreshold {
                        refinedStart -= 1
                    }
                    quietRunStart = refinedStart
                }
                let start = quietRunStart!
                let length = frameEnd - start
                if length >= silenceSamples {
                    let midpoint = start + length / 2
                    if midpoint >= minChunkSamples && midpoint <= windowSize {
                        lastValidSplit = midpoint
                    }
                }
            } else {
                if let start = quietRunStart {
                    // Refine the trailing edge inside this loud frame before closing the quiet run.
                    var refinedEnd = frameStart
                    while refinedEnd < frameEnd, abs(buffer[refinedEnd]) < silenceThreshold {
                        refinedEnd += 1
                    }
                    let length = refinedEnd - start
                    if length >= silenceSamples {
                        let midpoint = start + length / 2
                        if midpoint >= minChunkSamples && midpoint <= windowSize {
                            lastValidSplit = midpoint
                        }
                    }
                    quietRunStart = nil
                }
            }
            scannedOffset = frameEnd
        }

        // Check a trailing partial frame without advancing `scannedOffset` so exact boundaries split immediately.
        var split = lastValidSplit
        if let start = quietRunStart, scannedOffset < buffer.count {
            let length = buffer.count - start
            if length >= silenceSamples,
               Self.rmsSquared(buffer, from: scannedOffset, to: buffer.count) < thresholdSq {
                let midpoint = start + length / 2
                if midpoint >= minChunkSamples && midpoint <= windowSize {
                    split = midpoint
                }
            }
        }
        return split
    }

    private static func rmsSquared(_ samples: [Float], from start: Int, to end: Int) -> Float {
        let count = end - start
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in start..<end {
            let value = samples[index]
            sum += value * value
        }
        return sum / Float(count)
    }

    private func startWindowLocked(_ window: [Float]) {
        windowTask = Task { [weak self, transcribe] in
            let text = try? await transcribe(window)
            self?.windowDone(text, count: window.count)
        }
    }

    private func windowDone(_ text: String?, count: Int) {
        let (partial, clearedLoading): (String?, Bool) = lock.withLock {
            windowTask = nil
            // A window that failed is read again with the ending, once the recording stops.
            guard let text, !cancelled else { windowFailed = true; return (nil, false) }
            let wasLoading = modelLoading
            modelLoading = false
            completed.append(text)
            committed += count
            // The buffer holds only what no window covers yet, so long dictations stay small.
            buffer.removeFirst(min(count, buffer.count))
            scannedOffset = 0
            quietRunStart = nil
            lastValidSplit = nil
            let partial = TranscriptJoin.join(completed)
            if let nextCount = nextChunkSizeLocked() {
                startWindowLocked(Array(buffer[0..<nextCount]))
            }
            return (partial.isEmpty ? nil : partial, wasLoading)
        }
        if clearedLoading { modelLoadingContinuation.yield(false) }
        if let partial { partialsContinuation.yield(partial) }
    }

    private func setModelLoading(_ loading: Bool) {
        let changed = lock.withLock { () -> Bool in
            guard modelLoading != loading else { return false }
            modelLoading = loading
            return true
        }
        if changed { modelLoadingContinuation.yield(loading) }
    }

    func transcript(of audio: [Float]) async throws -> String {
        partialsContinuation.finish()
        // A window still being read finishes first; its text counts.
        while let task = lock.withLock({ windowTask }) {
            await task.value
            try Task.checkCancellation()
        }
        let (done, offset) = lock.withLock { (completed, committed) }
        // The recorded audio is the truth: the windows covered its first `offset` samples.
        let ending = offset < audio.count ? Array(audio[offset...]) : []
        let tail = ending.isEmpty ? "" : try await transcribe(ending)
        setModelLoading(false)
        return TranscriptJoin.join(done + [tail])
    }

    func cancel() async {
        let (task, watcher) = lock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?) in
            cancelled = true
            modelLoading = false
            let snapshot = (windowTask, loadWatcher)
            loadWatcher = nil
            return snapshot
        }
        task?.cancel()
        watcher?.cancel()
        partialsContinuation.finish()
        modelLoadingContinuation.finish()
    }

    deinit {
        loadWatcher?.cancel()
        partialsContinuation.finish()
        modelLoadingContinuation.finish()
    }
}

/// A provider's transcription: the whole recording in one request once it stops.
final class WholeTranscriber: StreamingTranscriber {
    typealias Transcribe = @Sendable ([Float]) async throws -> String
    let partials: AsyncStream<String>
    private let transcribe: Transcribe

    init(transcribe: @escaping Transcribe) {
        self.transcribe = transcribe
        partials = AsyncStream { $0.finish() }
    }

    func append(_ samples: [Float]) {}

    func transcript(of audio: [Float]) async throws -> String {
        guard audio.count <= CloudSpeechClient.sampleLimit else {
            throw IntelligenceError("Recordings to a provider are limited to ten minutes.")
        }
        return try await transcribe(audio)
    }

    func cancel() async {}
}
