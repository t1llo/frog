import Foundation
import ImageIO
import FrogCapture
import FrogCore
import FrogPasteboard
import Testing
import UniformTypeIdentifiers
@testable import ScreenshotsFeature

@MainActor
@Suite struct ScreenshotsFeatureTests {
    let folder: Folder
    let capture: FakeCapture
    let pasteboard = RecordingPasteboard()
    let actions = ActionRegistry()
    let store = SettingsStore(persistence: MemorySettingsPersistence())
    let sounds = Counter()
    let feature: ScreenshotsFeature

    final class Counter { var count = 0 }

    init() throws {
        folder = try Folder()
        capture = FakeCapture(folder: folder.url)
        let services = Services()
        services.register((any CaptureService).self, capture)
        services.register((any PasteboardService).self, pasteboard)
        let context = FeatureContext(id: ScreenshotsFeature.info.id, services: services, actions: actions, settingsStore: store)
        let sounds = sounds
        feature = ScreenshotsFeature(context: context, now: { Date() }, playSound: { sounds.count += 1 })
    }

    private func items(_ index: Int = 0) -> [PasteboardItem] {
        pasteboard.writes[index].content.contents.items
    }

    @Test func startListensAndOffersTheAction_stopUndoesBoth() async {
        await feature.start()
        #expect(capture.listeners == 1)
        #expect(actions.action(ScreenshotsFeature.copyLatestID) != nil)
        #expect(feature.model.isWatching)
        await feature.stop()
        #expect(await eventually { capture.listeners == 0 })
        #expect(actions.action(ScreenshotsFeature.copyLatestID) == nil)
        #expect(!feature.model.isWatching)
    }

    @Test func startStopStartKeepsOneListener() async {
        for _ in 0..<3 {
            await feature.start()
            await feature.start()
            #expect(capture.listeners == 1)
            await feature.stop()
            #expect(await eventually { capture.listeners == 0 })
        }
    }

    @Test func aScreenshotFromTheServiceLandsOnTheClipboardForHistory() async throws {
        await feature.start()
        let shot = try Fixture.capture("Screenshot 1.png", in: folder.url)
        capture.send(shot)
        #expect(await eventually { feature.model.lastCopied != nil })
        #expect(pasteboard.writes.count == 1)
        let item = try #require(items().first)
        #expect(item.types == [PasteboardType.png, PasteboardType.tiff])
        #expect(item.data[PasteboardType.png] == (try Data(contentsOf: shot.url)))
        #expect(pasteboard.writes[0].options.history == .record)
        #expect(!pasteboard.writes[0].options.concealed)
        #expect(feature.model.lastCopied?.name == "Screenshot 1")
        await feature.stop()
    }

    @Test func theTemporaryAndTheSavedCopyAreCopiedOnce() async throws {
        let temporary = try Fixture.capture("Screenshot 2.png", in: folder.url, temporary: true)
        let saved = try Fixture.capture("Screenshot 2.png", in: folder.url)
        await feature.received(temporary)
        await feature.received(saved)
        #expect(pasteboard.writes.count == 1)
        #expect(items().first?.data[PasteboardType.fileURL] == nil)
    }

    @Test func withTheFileItWaitsForTheSavedCopy() async throws {
        feature.settings.value.copyFile = true
        let temporary = try Fixture.capture("Screenshot 3.png", in: folder.url, temporary: true)
        let saved = try Fixture.capture("Screenshot 3.png", in: folder.url)
        await feature.received(temporary)
        #expect(pasteboard.writes.isEmpty)
        await feature.received(saved)
        #expect(pasteboard.writes.count == 1)
        let item = try #require(items().first)
        #expect(item.types == [PasteboardType.png, PasteboardType.tiff, PasteboardType.fileURL])
        #expect(item.data[PasteboardType.fileURL] == Data(saved.finalURL.absoluteString.utf8))
    }

    @Test func aTemporaryCopyThatFailsLeavesTheSavedOneToTry() async throws {
        let broken = try Fixture.capture("Screenshot 4.png", in: folder.url, data: Data("not an image".utf8), temporary: true)
        await feature.received(broken)
        #expect(pasteboard.writes.isEmpty)
        await feature.received(try Fixture.capture("Screenshot 4.png", in: folder.url))
        #expect(pasteboard.writes.count == 1)
    }

    @Test func recordingsAreCopiedAsFilesOnlyWhenAsked() async throws {
        let movie = try Fixture.capture("Screen Recording 1.mov", in: folder.url, data: Data(repeating: 1, count: 10), kind: .recording)
        await feature.received(movie)
        #expect(pasteboard.writes.isEmpty)
        feature.settings.value.copyRecordings = true
        await feature.received(movie)
        #expect(pasteboard.writes.first?.content == .files([movie.finalURL]))
        #expect(feature.model.lastCopied?.name == "Screen Recording 1")
    }

    @Test func theSoundPlaysOnlyWhenOn() async throws {
        await feature.received(try Fixture.capture("Screenshot 5.png", in: folder.url))
        #expect(sounds.count == 0)
        feature.settings.value.playSound = true
        await feature.received(try Fixture.capture("Screenshot 6.png", in: folder.url))
        #expect(sounds.count == 1)
    }

    @Test func copyLatestCopiesTheNewestAgain() async throws {
        await #expect(throws: ScreenshotError.self) { try await feature.copyLatest() }
        let shot = try Fixture.capture("Screenshot 7.png", in: folder.url)
        capture.latest = shot
        await feature.received(shot)
        try await feature.copyLatest()
        #expect(pasteboard.writes.count == 2, "Copying again is not held back by the once-per-screenshot rule")
    }

    @Test func theActionRunsCopyLatest() async throws {
        await feature.start()
        capture.latest = try Fixture.capture("Screenshot 8.png", in: folder.url)
        try await actions.run(ScreenshotsFeature.copyLatestID, ActionInput(source: .test))
        #expect(pasteboard.writes.count == 1)
        await feature.stop()
    }

    @Test func theLocationIsShownOnStart() async {
        capture.currentLocation = CaptureLocation(folder: folder.url, screenshotTarget: "clipboard")
        await feature.start()
        #expect(await eventually { feature.model.location?.screenshotTarget == "clipboard" })
        await feature.stop()
    }
}

@Suite struct ScreenshotClipTests {
    let folder: Folder
    init() throws { folder = try Folder() }

    @Test func aJPEGKeepsItsOwnDataAndGainsPNGAndTIFF() throws {
        let jpeg = Fixture.image(.jpeg)
        let shot = try Fixture.capture("Screenshot.jpg", in: folder.url, data: jpeg)
        let item = try #require(ScreenshotClip.content(for: shot, includeFile: false).contents.items.first)
        #expect(item.types == [PasteboardType.jpeg, PasteboardType.png, PasteboardType.tiff])
        #expect(item.data[PasteboardType.jpeg] == jpeg)
        for type in [PasteboardType.png, PasteboardType.tiff] {
            let source = try #require(CGImageSourceCreateWithData(item.data[type]! as CFData, nil))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            #expect(properties?[kCGImagePropertyPixelWidth] as? Int == 8)
        }
    }

    @Test func aTIFFIsNotEncodedTwice() throws {
        let tiff = Fixture.image(.tiff)
        let shot = try Fixture.capture("Screenshot.tiff", in: folder.url, data: tiff)
        let item = try #require(ScreenshotClip.content(for: shot, includeFile: false).contents.items.first)
        #expect(item.types == [PasteboardType.png, PasteboardType.tiff])
        #expect(item.data[PasteboardType.tiff] == tiff)
    }

    @Test func anUnreadableFileThrows() throws {
        let shot = try Fixture.capture("Screenshot.png", in: folder.url, data: Data())
        #expect(throws: ScreenshotError.unreadable("Screenshot")) { try ScreenshotClip.content(for: shot, includeFile: false) }
    }
}

@Suite struct CopyPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A reference to the policy, so `#expect` can call its mutating method.
    final class Policy {
        var policy = CopyPolicy()
        func copy(_ file: CapturedFile, settings: ScreenshotsSettings, now: Date) -> Bool {
            policy.shouldCopy(file, settings: settings, now: now)
        }
        func forget(_ file: CapturedFile) { policy.forget(file) }
    }

    private func file(_ name: String, temporary: Bool = false, kind: CaptureKind = .screenshot) -> CapturedFile {
        let final = URL(fileURLWithPath: "/Desktop/\(name)")
        let url = temporary ? URL(fileURLWithPath: "/T/NSIRD_screencaptureui_x/\(name)") : final
        return CapturedFile(url: url, kind: kind, isTemporary: temporary, finalURL: final, date: now)
    }

    @Test func eachScreenshotOnce() {
        let policy = Policy()
        let settings = ScreenshotsSettings()
        #expect(policy.copy(file("A.png", temporary: true), settings: settings, now: now))
        #expect(!policy.copy(file("A.png"), settings: settings, now: now.addingTimeInterval(5)))
        #expect(policy.copy(file("B.png"), settings: settings, now: now))
    }

    @Test func theSameNameLaterIsANewScreenshot() {
        let policy = Policy()
        #expect(policy.copy(file("A.png"), settings: ScreenshotsSettings(), now: now))
        #expect(policy.copy(file("A.png"), settings: ScreenshotsSettings(), now: now.addingTimeInterval(CopyPolicy.memory + 1)))
    }

    @Test func forgettingLetsItTryAgain() {
        let policy = Policy()
        let shot = file("A.png", temporary: true)
        #expect(policy.copy(shot, settings: ScreenshotsSettings(), now: now))
        policy.forget(shot)
        #expect(policy.copy(file("A.png"), settings: ScreenshotsSettings(), now: now))
    }

    @Test func recordings() {
        let policy = Policy()
        var settings = ScreenshotsSettings()
        #expect(!policy.copy(file("R.mov", kind: .recording), settings: settings, now: now))
        settings.copyRecordings = true
        #expect(!policy.copy(file("R.mov", temporary: true, kind: .recording), settings: settings, now: now))
        #expect(policy.copy(file("R.mov", kind: .recording), settings: settings, now: now))
    }
}

@Suite struct ScreenshotsSettingsTests {
    private func decode(_ json: String) throws -> ScreenshotsSettings {
        try JSONDecoder().decode(ScreenshotsSettings.self, from: Data(json.utf8))
    }

    @Test func defaultsAreTheOldAppsBehaviour() {
        let settings = ScreenshotsSettings()
        #expect(!settings.copyFile && !settings.copyRecordings && !settings.playSound)
    }

    @Test func oldPartialAndBrokenFilesKeepWhatTheyCan() throws {
        #expect(try decode("{}") == ScreenshotsSettings())
        #expect(try decode(#"{"copyFile": true}"#).copyFile)
        let mixed = try decode(#"{"copyFile": "yes", "playSound": true, "unknown": [1]}"#)
        #expect(!mixed.copyFile && mixed.playSound)
        #expect(try decode("[]") == ScreenshotsSettings())
        #expect(try decode("null") == ScreenshotsSettings())
    }

    @Test func roundTrips() throws {
        var settings = ScreenshotsSettings()
        settings.copyRecordings = true
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ScreenshotsSettings.self, from: data) == settings)
    }
}
