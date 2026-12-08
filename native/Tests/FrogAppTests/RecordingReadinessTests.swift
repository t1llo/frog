import XCTest
import FrogTestSupport
import AppKit
import FrogCore
@testable import FrogApp

@MainActor
final class RecordingReadinessTests: XCTestCase {
    func testMicrophoneOpensWhileColdSpeechModelLoads() async throws {
        try await checkReadiness(pausing: "whisper-base", cleanup: false)
    }

    func testMicrophoneOpensWhileColdCleanupModelLoads() async throws {
        try await checkReadiness(pausing: "qwen-0.6b", cleanup: true)
    }

    func testCleanupModelLoadFailureKeepsRecordingAndStillDelivers() async throws {
        try await checkReadiness(pausing: "qwen-0.6b", cleanup: true, fail: true)
    }

    func testSpeechModelLoadFailureKeepsRecordingForRetryAndReportsOnce() async throws {
        try await checkReadiness(pausing: "whisper-base", cleanup: false, fail: true)
    }

    /// Speech recorded while the model loaded is read as soon as it is ready, not at the next preview tick.
    func testRecordingMadeWhileLoadingIsTranscribedOnceTheModelIsReady() async throws {
        let fixture = try await ReadinessFixture(pausing: "whisper-base")
        defer { fixture.remove() }
        fixture.controller.start(rule: fixture.rule(cleanup: false), preferences: WorkflowPreferences(), models: fixture.models)
        await fixture.controller.waitForWork()
        await fulfillment(of: [fixture.loading], timeout: 2)
        // A whole preview window of speech arrives before the model is ready.
        for _ in 0..<(DictationTranscript.samplesCompletingWindow / 1600) { fixture.recorder.emit(rms: 0.03) }
        XCTAssertEqual(fixture.controller.liveText, "")
        await fixture.engine.resume()
        await fixture.controller.waitForModelLoading()
        XCTAssertEqual(fixture.controller.phase, .recording)
        XCTAssertEqual(fixture.controller.liveText, "Transcript")
        XCTAssertNil(fixture.controller.loadingMessage)
        fixture.controller.cancel(); await fixture.models.waitForIdleUnload()
    }

    /// Stop while the speech model still loads: the final pass waits for it and delivers the recording.
    func testStoppingWhileTheSpeechModelLoadsDeliversOnceItIsReady() async throws {
        let fixture = try await ReadinessFixture(pausing: "whisper-base")
        defer { fixture.remove() }
        fixture.controller.start(rule: fixture.rule(cleanup: false), preferences: WorkflowPreferences(), models: fixture.models)
        await fixture.controller.waitForWork()
        await fulfillment(of: [fixture.loading], timeout: 2)
        for _ in 0..<20 { fixture.recorder.emit(rms: 0.03) }
        fixture.controller.requestStop()
        XCTAssertEqual(fixture.controller.phase, .transcribing)
        XCTAssertEqual(fixture.copied, [])
        await fixture.engine.resume()
        await fixture.controller.waitForWork()
        XCTAssertEqual(fixture.copied, ["Transcript"])
        XCTAssertEqual(fixture.controller.phase, .idle)
        XCTAssertTrue(fixture.issues.isEmpty)
        await fixture.models.waitForIdleUnload()
    }

    /// Stop while macOS still asks for microphone access ends the session before the microphone opens.
    func testStoppingWhileAskingForMicrophoneAccessCancelsBeforeTheMicrophoneStarts() async throws {
        let gate = PermissionGate()
        let fixture = try await ReadinessFixture(pausing: "whisper-base", authorize: { await gate.ask() })
        defer { fixture.remove() }
        fixture.controller.start(rule: fixture.rule(cleanup: false), preferences: WorkflowPreferences(), models: fixture.models)
        await fulfillment(of: [gate.asked, fixture.loading], timeout: 2)
        XCTAssertEqual(fixture.controller.phase, .preparing)
        fixture.controller.requestStop()
        XCTAssertEqual(fixture.controller.phase, .idle)
        gate.answer(true)
        await fixture.engine.resume()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fixture.recorder.starts, 0)
        XCTAssertEqual(fixture.controller.phase, .idle)
        XCTAssertTrue(fixture.issues.isEmpty)
        await fixture.models.waitForIdleUnload()
    }

    func testNativePopupTransitionsFromLoadingThroughSpeechAndCleanup() async throws {
        try requireOnScreen()
        try await checkNativePopup(includePreview: true)
    }

    func testNativePopupWithoutPreviewReturnsToCompactTranscribingFeedback() async throws {
        try requireOnScreen()
        try await checkNativePopup(includePreview: false)
    }

    private func checkNativePopup(includePreview: Bool) async throws {
        _ = NSApplication.shared
        let prefix = includePreview ? "" : "no-preview-"
        var expectedTranscript = "Transcript"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ready = expectation(description: "Speech model loading")
        ready.assertForOverFulfill = false
        let microphone = expectation(description: "Microphone started")
        // A capture without input for two seconds is restarted, which starts the recorder again.
        microphone.assertForOverFulfill = false
        let transcribing = expectation(description: "Transcribing captured fixture")
        let engine = ReadinessInference(pausing: "whisper-base", checkpoint: ready, fail: false, transcriptionCheckpoint: transcribing)
        let models = LocalModels(directory: directory, runtime: engine, downloader: { _, base, _ in
            let folder = base.appendingPathComponent("fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }, freeSpace: LocalModels.unlimitedFreeSpace)
        models.download(try XCTUnwrap(LocalModelDescriptor.find("whisper-base")))
        await models.waitForDownload("whisper-base")
        let recorder = ReadinessRecorder(checkpoint: microphone)
        var copied = ""
        let controller = DictationController(makeRecorder: { recorder }, authorize: { true }, copy: { copied = $0 }, monitorKeys: false, previewInterval: .seconds(3600), inputDevices: { [] })
        defer { controller.cancel() }
        let correcting = expectation(description: "Cleaning transcript")
        var finishCleanup: CheckedContinuation<Void, Never>?
        controller.cleanup = { text, _ in
            await withCheckedContinuation { finishCleanup = $0; correcting.fulfill() }
            return text
        }
        var rule = Rule.dictationPreset
        rule.action?.audioModelID = "whisper-base"; rule.action?.showRecordingPopup = true
        rule.action?.cleanup = true; rule.action?.localTextModelID = nil; rule.action?.output = .copy
        controller.start(rule: rule, preferences: WorkflowPreferences(), models: models)
        await controller.waitForWork()
        await fulfillment(of: [ready, microphone], timeout: 2)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "Dictation" })
        XCTAssertFalse(panel.isKeyWindow)
        // The microphone is open while the speech model still loads.
        XCTAssertEqual(recorder.starts, 1)
        XCTAssertEqual(controller.phase, .recording)
        recorder.emit(rms: 0.03); controller.refreshRecordingFeedback(elapsed: 0)
        XCTAssertEqual(controller.statusText, "Listening · loading speech model…")
        try await Task.sleep(for: .milliseconds(300))
        let anchor = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
        XCTAssertEqual(panel.frame.size, NSSize(width: 360, height: DictationPopupLayout.recordingHeight))
        try await capture(panel, name: prefix + "loading")
        await engine.resume(); await controller.waitForModelLoading()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertEqual(controller.statusText, "Listening…")
        XCTAssertEqual(panel.frame.size, NSSize(width: 360, height: DictationPopupLayout.recordingHeight))
        XCTAssertEqual(panel.frame.midX, anchor.x, accuracy: 1)
        XCTAssertEqual(panel.frame.minY, anchor.y, accuracy: 1)
        for index in 0..<40 {
            let syllable = max(0, sin(Double(index) * 0.6))
            recorder.emit(rms: 0.03 * syllable)
            controller.refreshRecordingFeedback(elapsed: 0)
        }
        try await capture(panel, name: prefix + "recording", settle: false)
        if includePreview {
            controller.updatePreview("Let's review the proposal tomorrow morning.")
            try await capture(panel, name: "short-transcript")
            let shortHeight = panel.frame.height
            controller.updatePreview(String(repeating: "We can review the proposal tomorrow morning and share our notes with the team. ", count: 12))
            try await capture(panel, name: "long-transcript")
            XCTAssertGreaterThan(panel.frame.height, shortHeight)
            XCTAssertLessThanOrEqual(panel.frame.height, 220)
            expectedTranscript = (0..<2000).map { "Line \($0): 日本語 café e\u{301} 👩🏽‍💻 مرحبا — complete spoken words." }.joined(separator: "\n")
            controller.updatePreview(expectedTranscript)
            try await capture(panel, name: "huge-transcript")
            let maximumHeight = panel.frame.height
            expectedTranscript += "\nThe latest spoken words: 最新👩🏽‍💻e\u{301}"
            controller.updatePreview(expectedTranscript)
            try await capture(panel, name: "newest-unicode-transcript")
            XCTAssertEqual(panel.frame.height, maximumHeight)
            XCTAssertLessThanOrEqual(panel.frame.height, 220)
            let viewport = try XCTUnwrap(descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? DictationTranscriptViewport }.first)
            XCTAssertLessThanOrEqual(viewport.frame.height, 104)
            XCTAssertTrue(expectedTranscript.hasSuffix(viewport.transcriptView.string))
            XCTAssertLessThanOrEqual(viewport.transcriptView.string.count, 2048, "Only the presentation is bounded; native glyph layout must not grow with the full transcript")
            try assertNewestVisible(in: viewport, suffix: "最新👩🏽‍💻e\u{301}")
            XCTAssertEqual(controller.liveText, expectedTranscript, "The bounded presentation never trims the delivery transcript")
            await engine.setTranscript(expectedTranscript)
        }
        controller.requestStop()
        await fulfillment(of: [transcribing], timeout: 2)
        try await capture(panel, name: prefix + "transcribing")
        XCTAssertEqual(controller.phase, .transcribing)
        XCTAssertEqual(panel.frame.size, NSSize(width: 300, height: 50), "Finished recording must collapse to clear processing feedback")
        await engine.resume()
        await fulfillment(of: [correcting], timeout: 2)
        try await capture(panel, name: prefix + "correcting")
        XCTAssertEqual(controller.phase, .correcting)
        XCTAssertEqual(panel.frame.size, NSSize(width: 300, height: 50))
        finishCleanup?.resume()
        await controller.waitForWork()
        XCTAssertEqual(copied, expectedTranscript)
        XCTAssertFalse(panel.isVisible)
        await models.unload()
    }

    func testTranscriptTailRemainsVisibleInSmallScreenViewport() throws {
        _ = NSApplication.shared
        let viewport = DictationTranscriptViewport()
        viewport.frame = NSRect(x: 0, y: 0, width: 230, height: 32)
        let text = String(repeating: "Older words 日本語 👩🏽‍💻\n", count: 2000) + "Newest: 最新👩🏽‍💻e\u{301}"
        viewport.setTranscript(text)
        viewport.layoutSubtreeIfNeeded()
        try assertNewestVisible(in: viewport, suffix: "最新👩🏽‍💻e\u{301}")
        viewport.setFrameSize(NSSize(width: 180, height: 22))
        viewport.layoutSubtreeIfNeeded()
        try assertNewestVisible(in: viewport, suffix: "最新👩🏽‍💻e\u{301}")
        XCTAssertTrue(text.hasSuffix(viewport.transcriptView.string))
        XCTAssertLessThanOrEqual(viewport.transcriptView.string.count, 2048)
        let screen = NSRect(x: -300, y: -200, width: 250, height: 180)
        let panel = DictationPopupLayout.frame(phase: .recording, text: text, visibleFrame: screen)
        XCTAssertTrue(screen.contains(panel))
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func assertNewestVisible(in viewport: DictationTranscriptViewport, suffix: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let text = viewport.transcriptView
        let manager = try XCTUnwrap(text.layoutManager), container = try XCTUnwrap(text.textContainer)
        let range = (text.string as NSString).range(of: suffix, options: .backwards)
        XCTAssertNotEqual(range.location, NSNotFound, file: file, line: line)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let bounds = manager.boundingRect(forGlyphRange: glyphs, in: container)
        XCTAssertTrue(viewport.documentVisibleRect.intersects(bounds), "The newest Unicode glyphs must actually be in the viewport", file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxY, viewport.documentVisibleRect.maxY + 1, file: file, line: line)
    }

    private func capture(_ panel: NSWindow, name: String, settle: Bool = true) async throws {
        try await Task.sleep(for: .milliseconds(settle ? 300 : 30))
        guard let path = ProcessInfo.processInfo.environment["FROG_TEST_DICTATION_SNAPSHOTS"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let view = try XCTUnwrap(panel.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(name).png"))
    }

    private func checkReadiness(pausing id: String, cleanup: Bool, fail: Bool = false) async throws {
        let fixture = try await ReadinessFixture(pausing: id, fail: fail)
        defer { fixture.remove() }
        let ids = cleanup ? ["whisper-base", "qwen-0.6b"] : ["whisper-base"]
        let controller = fixture.controller, models = fixture.models
        controller.start(rule: fixture.rule(cleanup: cleanup), preferences: WorkflowPreferences(), models: models)
        await controller.waitForWork()
        await fulfillment(of: [fixture.loading], timeout: 2)
        XCTAssertEqual(fixture.recorder.starts, 1, "The microphone must not wait for a model that is still loading")
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertEqual(controller.loadingMessage, id == "whisper-base" ? "loading speech model" : nil)
        fixture.recorder.emit(rms: 0.03); controller.refreshRecordingFeedback(elapsed: 0)
        XCTAssertEqual(controller.statusText, id == "whisper-base" ? "Listening · loading speech model…" : "Listening…")
        await fixture.engine.resume()
        await controller.waitForModelLoading()
        XCTAssertNil(controller.loadingMessage)
        XCTAssertEqual(controller.statusText, "Listening…")
        XCTAssertEqual(fixture.recorder.starts, 1)
        XCTAssertEqual(controller.phase, .recording, "Neither a load nor its failure ends the recording")
        XCTAssertTrue(fixture.issues.isEmpty, "A failed load is reported once, by the pass that needs the model, not while recording")
        if fail {
            for _ in 0..<20 { fixture.recorder.emit(rms: 0.03) }
            controller.requestStop()
            await controller.waitForWork()
            if id == "whisper-base" {
                XCTAssertEqual(controller.phase, .failed, "The recording is kept for Retry")
                XCTAssertEqual(fixture.issues.count, 1)
            } else {
                XCTAssertEqual(fixture.copied, ["Transcript"], "Without its cleanup model the transcript is still delivered")
            }
        } else {
            await models.unload()
            await models.waitForIdleUnload()
            XCTAssertEqual(models.loaded, Set(ids), "Only required models should be prepared, and remain resident during recording")
            XCTAssertTrue(fixture.issues.isEmpty)
        }
        controller.cancel(); await models.waitForIdleUnload()
        XCTAssertTrue(models.loaded.isEmpty, "Idle unloading resumes after the session ends")
    }
}

/// Models whose load of `pausing` waits for `engine.resume()`, and a controller recording into a fake microphone.
@MainActor
private final class ReadinessFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let loading = XCTestExpectation(description: "Model load started")
    let engine: ReadinessInference
    let models: LocalModels
    let recorder: ReadinessRecorder
    let controller: DictationController
    var issues: [Error] = []
    var copied: [String] = []

    init(pausing id: String, fail: Bool = false, authorize: @escaping @MainActor () async -> Bool = { true }) async throws {
        loading.assertForOverFulfill = false
        engine = ReadinessInference(pausing: id, checkpoint: loading, fail: fail)
        models = LocalModels(directory: directory, runtime: engine, downloader: { _, base, _ in
            let folder = base.appendingPathComponent("fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }, freeSpace: LocalModels.unlimitedFreeSpace)
        for id in ["whisper-base", "qwen-0.6b"] {
            models.download(try XCTUnwrap(LocalModelDescriptor.find(id)))
            await models.waitForDownload(id)
        }
        models.idleSeconds = 0
        let started = XCTestExpectation(description: "Microphone started"); started.assertForOverFulfill = false
        let recorder = ReadinessRecorder(checkpoint: started)
        self.recorder = recorder
        controller = DictationController(makeRecorder: { recorder }, authorize: authorize, copy: { _ in }, monitorKeys: false,
                                         previewInterval: .seconds(3600), inputDevices: { [] }, paste: {}, presentsPopup: false)
        controller.onError = { [weak self] in self?.issues.append($0) }
        controller.onCopy = { [weak self] in self?.copied.append($0) }
    }

    func rule(cleanup: Bool) -> Rule {
        var rule = Rule.dictationPreset
        rule.action?.audioModelID = "whisper-base"; rule.action?.showRecordingPopup = false
        rule.action?.cleanup = cleanup; rule.action?.localTextModelID = "qwen-0.6b"
        rule.action?.recordingMode = .hold; rule.action?.output = .copy
        return rule
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// A microphone permission prompt that stays open until the test answers it.
@MainActor
private final class PermissionGate {
    let asked = XCTestExpectation(description: "Asked for microphone access")
    private var pending: CheckedContinuation<Bool, Never>?
    func ask() async -> Bool { await withCheckedContinuation { pending = $0; asked.fulfill() } }
    func answer(_ granted: Bool) { pending?.resume(returning: granted); pending = nil }
}

@MainActor
private final class ReadinessRecorder: DictationRecording {
    private let checkpoint: XCTestExpectation
    private var receive: (@Sendable ([Float]) -> Void)?
    var starts = 0
    init(checkpoint: XCTestExpectation) { self.checkpoint = checkpoint }
    func start(deviceUID: String?, samples: @escaping @Sendable ([Float]) -> Void) throws {
        starts += 1; receive = samples; checkpoint.fulfill()
    }
    func stop() { receive = nil }
    func emit(rms: Double) {
        receive?((0..<1600).map { Float(sqrt(2) * rms * sin(2 * .pi * 200 * Double($0) / 16000)) })
    }
}

private actor ReadinessInference: LocalInferenceEngine {
    var loadedIDs = Set<String>()
    private let pausing: String
    private let checkpoint: XCTestExpectation
    private let fail: Bool
    private let transcriptionCheckpoint: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?
    private var transcript = "Transcript"
    init(pausing: String, checkpoint: XCTestExpectation, fail: Bool, transcriptionCheckpoint: XCTestExpectation? = nil) {
        self.pausing = pausing; self.checkpoint = checkpoint; self.fail = fail
        self.transcriptionCheckpoint = transcriptionCheckpoint
    }
    func prepare(model: LocalModelDescriptor, url: URL, residency: @Sendable (Set<String>) async -> Void) async throws {
        if model.id == pausing { await withCheckedContinuation { continuation = $0; checkpoint.fulfill() } }
        try Task.checkCancellation()
        if fail && model.id == pausing { throw FrogError.message("Fixture model could not load") }
        loadedIDs.insert(model.id); await residency(loadedIDs)
    }
    func resume() { continuation?.resume(); continuation = nil }
    func setTranscript(_ text: String) { transcript = text }
    func transcribe(_ samples: [Float], model: LocalModelDescriptor, url: URL, language: String?, residency: @Sendable (Set<String>) async -> Void) async throws -> String {
        if let transcriptionCheckpoint { await withCheckedContinuation { continuation = $0; transcriptionCheckpoint.fulfill() } }
        if fail && model.id == pausing && !loadedIDs.contains(model.id) { throw FrogError.message("Fixture model could not load") }
        return transcript
    }
    func complete(_ text: String, instructions: String, id: String, url: URL, residency: @Sendable (Set<String>) async -> Void) async throws -> String { text }
    func unload(keepingMetadata: Bool) { loadedIDs = [] }
}
