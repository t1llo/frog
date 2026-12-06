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
    /// The transcript of `audio`, every sample of the recording.
    func transcript(of audio: [Float]) async throws -> String
    func cancel() async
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
    private let continuation: AsyncStream<RecordingUpdate>.Continuation
    private let engine: any AudioCaptureEngine
    private let muting: (any OutputMuting)?
    private let transcriber: any StreamingTranscriber
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recordedSamples = 0
    private var stateValue = State.recording
    private var lastLevel: TimeInterval = 0
    private var partialsTask: Task<Void, Never>?
    private var stopTask: Task<Double, Never>?
    private let log = Log(category: "recording")

    var state: State { lock.withLock { stateValue } }

    /// Opens the microphone. Throws when it can't, with nothing left open.
    init(engine: any AudioCaptureEngine, muting: (any OutputMuting)?, transcriber: any StreamingTranscriber,
         microphoneUID: String?) throws {
        self.engine = engine
        self.muting = muting
        self.transcriber = transcriber
        (updates, continuation) = AsyncStream.makeStream(of: RecordingUpdate.self, bufferingPolicy: .bufferingNewest(32))
        if let muting {
            do { try muting.mute() } catch { log.info("Muting failed: \(error)") }
        }
        do {
            try engine.start(deviceUID: microphoneUID) { [weak self] chunk in self?.receive(chunk) }
        } catch {
            muting?.restore()
            continuation.finish()
            throw error
        }
        let partials = transcriber.partials
        let continuation = continuation
        partialsTask = Task {
            for await text in partials { continuation.yield(.partial(text)) }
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
        partialsTask?.cancel()
        await transcriber.cancel()
    }

    deinit {
        muting?.restore()
        partialsTask?.cancel()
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

/// Parakeet in FrogInference, read in windows of 30 seconds while recording: each window is transcribed once a second
/// more has been recorded after it (a shorter ending would lose its last words), so stopping leaves at most 31 seconds
/// to read. Ten seconds of speech is one request of 640 KB of samples over XPC (one memory copy) and about a tenth of a
/// second of Neural Engine/GPU time with the model warm, well inside the 500 ms budget; a file would only add disk I/O.
final class WindowedTranscriber: StreamingTranscriber, @unchecked Sendable {
    typealias Transcribe = @Sendable ([Float]) async throws -> String

    static let window = 30 * 16_000
    static let samplesCompletingWindow = window + 16_000

    let partials: AsyncStream<String>
    private let partialsContinuation: AsyncStream<String>.Continuation
    private let transcribe: Transcribe
    private let windowSize: Int
    private let samplesToComplete: Int
    private let lock = NSLock()
    /// Transcripts of finished windows, in order, and how many samples they cover.
    private var completed: [String] = []
    private var committed = 0
    private var windowTask: Task<Void, Never>?
    private var cancelled = false
    private var windowFailed = false
    /// The samples after the committed windows.
    private var buffer: [Float] = []

    init(windowSize: Int = WindowedTranscriber.window, tailMargin: Int = 16_000, transcribe: @escaping Transcribe) {
        self.windowSize = windowSize
        samplesToComplete = windowSize + tailMargin
        self.transcribe = transcribe
        (partials, partialsContinuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
    }

    func append(_ samples: [Float]) {
        lock.withLock {
            buffer.append(contentsOf: samples)
            // One window at a time; the next starts when it is done.
            guard windowTask == nil, !cancelled, !windowFailed, buffer.count >= samplesToComplete else { return }
            startWindowLocked(Array(buffer[0..<windowSize]))
        }
    }

    private func startWindowLocked(_ window: [Float]) {
        windowTask = Task { [weak self, transcribe] in
            let text = try? await transcribe(window)
            self?.windowDone(text, count: window.count)
        }
    }

    private func windowDone(_ text: String?, count: Int) {
        let partial: String? = lock.withLock {
            windowTask = nil
            // A window that failed is read again with the ending, once the recording stops.
            guard let text, !cancelled else { windowFailed = true; return nil }
            completed.append(text)
            committed += count
            // The buffer holds only what no window covers yet, so long dictations stay small.
            buffer.removeFirst(min(count, buffer.count))
            let partial = TranscriptJoin.join(completed)
            if buffer.count >= samplesToComplete {
                startWindowLocked(Array(buffer[0..<windowSize]))
            }
            return partial
        }
        if let partial { partialsContinuation.yield(partial) }
    }

    func transcript(of audio: [Float]) async throws -> String {
        partialsContinuation.finish()
        // A window still being read finishes first; its text counts.
        while let task = lock.withLock({ windowTask }) { await task.value }
        let (done, offset) = lock.withLock { (completed, committed) }
        // The recorded audio is the truth: the windows covered its first `offset` samples.
        let ending = offset < audio.count ? Array(audio[offset...]) : []
        let tail = ending.isEmpty ? "" : try await transcribe(ending)
        return TranscriptJoin.join(done + [tail])
    }

    func cancel() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            cancelled = true
            return windowTask
        }
        task?.cancel()
        partialsContinuation.finish()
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
