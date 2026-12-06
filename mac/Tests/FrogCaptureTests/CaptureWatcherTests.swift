import Foundation
import Testing
@testable import FrogCapture

/// The watcher with fake file events and preferences, on real temporary files.
@Suite struct CaptureWatcherTests {
    let folders: Folders
    let events = FakeEvents()
    let location: FakeLocation
    let watcher: CaptureWatcher

    init() throws {
        folders = try Folders()
        location = FakeLocation(CaptureLocation(folder: folders.desktop))
        watcher = CaptureWatcher(environment: CaptureEnvironment(location: location, events: events, probe: LiveFileProbe(),
                                                                 temporaryRoot: folders.temporaryRoot,
                                                                 settle: WriteSettle(), sleep: FakeSleep().function))
    }

    private func running() async -> Bool { await eventually { await watcher.isRunning } }

    /// Hands `urls` to the watcher as one event and waits until what they started is done.
    private func deliver(_ urls: [URL], to watcher: CaptureWatcher? = nil) async {
        let watcher = watcher ?? self.watcher
        await watcher.handle(urls.map(\.path))
        await watcher.settled()
    }

    @Test func nothingIsWatchedUntilSomeoneListens() async throws {
        try await Task.sleep(for: .milliseconds(20))
        #expect(await watcher.isRunning == false)
        #expect(events.count == 0)
        #expect(location.activeWatches == 0)
    }

    @Test func listeningWatchesBothFoldersAndEndingStopsEverything() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        #expect(events.active == [[folders.temporaryRoot.path, folders.desktop.path]])
        #expect(location.activeWatches == 1)
        collector.cancel()
        #expect(await eventually { await !watcher.isRunning })
        #expect(events.active.isEmpty)
        #expect(location.activeWatches == 0)
        #expect(await watcher.subscriberCount == 0)
    }

    @Test func startStopStartLeavesOneWatch() async throws {
        for _ in 0..<3 {
            let collector = Collector(watcher.captures())
            #expect(await running())
            collector.cancel()
            #expect(await eventually { await !watcher.isRunning })
        }
        let collector = Collector(watcher.captures())
        #expect(await running())
        #expect(events.active.count == 1)
        #expect(location.activeWatches == 1)
        collector.cancel()
    }

    @Test func twoListenersShareOneWatchUntilTheLastLeaves() async throws {
        let first = Collector(watcher.captures())
        let second = Collector(watcher.captures())
        #expect(await eventually { await watcher.subscriberCount == 2 })
        #expect(events.active.count == 1)
        first.cancel()
        #expect(await eventually { await watcher.subscriberCount == 1 })
        #expect(await watcher.isRunning)
        second.cancel()
        #expect(await eventually { await !watcher.isRunning })
    }

    @Test func aNewScreenshotIsReportedOnce() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        let shot = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.00.png"),
                                     marked: true)
        events.fire([shot])
        events.fire([shot]) // the xattr and a modification come as more events
        await watcher.settled()
        #expect(await eventually { collector.files.count == 1 })
        try await Task.sleep(for: .milliseconds(30))
        #expect(collector.files.count == 1)
        #expect(collector.files.first?.url == shot)
        #expect(collector.files.first?.kind == .screenshot)
        collector.cancel()
    }

    @Test func theTemporaryAndTheSavedCopyAreEachReported() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        let name = "Screenshot 2026-11-07 at 10.00.01.png"
        let temporary = try Fixture.write(Fixture.png(), to: folders.screencaptureui.appendingPathComponent(name), marked: false)
        await deliver([temporary])
        let saved = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent(name), marked: true)
        await deliver([saved])
        #expect(await eventually { collector.files.count == 2 })
        #expect(collector.files.map(\.isTemporary) == [true, false])
        #expect(Set(collector.files.map(\.finalURL)) == [saved])
        collector.cancel()
    }

    @Test func otherFilesAreIgnored() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        let photo = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("holiday.png"), marked: false)
        let notes = try Fixture.write(Data("hi".utf8), to: folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 1.txt"), marked: true)
        let hidden = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent(".Screenshot 2026-11-07 at 10.00.02.png"), marked: true)
        await deliver([photo, notes, hidden])
        try await Task.sleep(for: .milliseconds(30))
        #expect(collector.files.isEmpty)
        collector.cancel()
    }

    @Test func aScreenshotThatIsNotFinishedIsReportedOnceItIs() async throws {
        let png = Fixture.png()
        let url = folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.03.png")
        let watcher = CaptureWatcher(environment: CaptureEnvironment(
            location: location, events: events, probe: LiveFileProbe(), temporaryRoot: folders.temporaryRoot,
            settle: WriteSettle(), sleep: FakeSleep { index in if index == 2 { try? png.write(to: url) } }.function))
        let collector = Collector(watcher.captures())
        #expect(await eventually { await watcher.isRunning })
        try Fixture.write(png.prefix(40), to: url, marked: true)
        await deliver([url], to: watcher)
        #expect(await eventually { collector.files.count == 1 })
        collector.cancel()
    }

    @Test func aScreenshotThatNeverFinishesIsTriedAgainOnItsNextEvent() async throws {
        let png = Fixture.png()
        let url = folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.04.png")
        let watcher = CaptureWatcher(environment: CaptureEnvironment(
            location: location, events: events, probe: LiveFileProbe(), temporaryRoot: folders.temporaryRoot,
            settle: WriteSettle(interval: .milliseconds(100), screenshotTimeout: .milliseconds(300)), sleep: FakeSleep().function))
        let collector = Collector(watcher.captures())
        #expect(await eventually { await watcher.isRunning })
        try Fixture.write(png.prefix(40), to: url, marked: true)
        await deliver([url], to: watcher)
        #expect(collector.files.isEmpty)
        try png.write(to: url)
        await deliver([url], to: watcher)
        #expect(await eventually { collector.files.count == 1 })
        collector.cancel()
    }

    @Test func aNewSaveFolderIsFollowed() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        let pictures = folders.root.realPath.appendingPathComponent("Pictures")
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        location.change(to: CaptureLocation(folder: pictures))
        #expect(await eventually { events.active == [[folders.temporaryRoot.path, pictures.path]] })
        #expect(await watcher.location().folder.path == pictures.path)

        // A late event from the old stream changes nothing; the new folder's screenshots count.
        let old = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.05.png"), marked: true)
        events.fire([old], includingCancelled: true)
        let new = try Fixture.write(Fixture.png(), to: pictures.appendingPathComponent("Screenshot 2026-11-07 at 10.00.06.png"), marked: true)
        events.fire([new])
        await watcher.settled()
        #expect(await eventually { collector.files.count == 1 })
        try await Task.sleep(for: .milliseconds(30))
        #expect(collector.files.map(\.url) == [new])
        collector.cancel()
    }

    @Test func aChangeOfAnotherPreferenceKeepsTheWatch() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        location.change(to: CaptureLocation(folder: folders.desktop, screenshotTarget: "clipboard"))
        #expect(await eventually { await watcher.location().screenshotTarget == "clipboard" })
        #expect(events.count == 1)
        collector.cancel()
    }

    @Test func aTemporaryScreenshotRereadsTheSaveFolder() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        let pictures = folders.root.realPath.appendingPathComponent("Pictures")
        // The preference changed, but its file was not written yet, so no word came.
        location.changeSilently(to: CaptureLocation(folder: pictures))
        let temporary = try Fixture.write(Fixture.png(), to: folders.screencaptureui.appendingPathComponent("Screenshot 2026-11-07 at 10.00.07.png"),
                                          marked: false)
        await deliver([temporary])
        #expect(await eventually { collector.files.count == 1 })
        #expect(collector.files.first?.finalURL == pictures.appendingPathComponent("Screenshot 2026-11-07 at 10.00.07.png"))
        #expect(events.active == [[folders.temporaryRoot.path, pictures.path]])
        collector.cancel()
    }

    @Test func eventsAfterStopAreIgnored() async throws {
        let collector = Collector(watcher.captures())
        #expect(await running())
        collector.cancel()
        #expect(await eventually { await !watcher.isRunning })
        let shot = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.08.png"), marked: true)
        events.fire([shot], includingCancelled: true)
        await watcher.handle([shot.path])
        #expect(await watcher.isRunning == false)
    }

    @Test func theLatestScreenshotIsTheNewestMarkedOne() async throws {
        let older = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("Screenshot A.png"), marked: true)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: older.path)
        let newer = try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("Screenshot B.png"), marked: true)
        try Fixture.write(Fixture.png(), to: folders.desktop.appendingPathComponent("not a screenshot.png"), marked: false)
        #expect(await watcher.latestScreenshot()?.url.path == newer.path)
    }

    @Test func noScreenshotNoLatest() async {
        #expect(await watcher.latestScreenshot() == nil)
    }

    @Test func fileWatchCancelsSourceAndDeallocatesWithoutExplicitCancel() async throws {
        let plist = folders.root.appendingPathComponent("prefs.plist")
        try Data("v1".utf8).write(to: plist)
        weak var weakWatch: FileWatch?
        do {
            let watch = FileWatch(file: plist, onChange: {})
            weakWatch = watch
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await eventually { weakWatch == nil })
    }

    @Test func captureWatcherStopsActiveWatchesOnDeinit() async throws {
        let events = FakeEvents()
        let location = FakeLocation(CaptureLocation(folder: folders.desktop))
        weak var weakWatcher: CaptureWatcher?
        do {
            let local = CaptureWatcher(environment: CaptureEnvironment(location: location, events: events,
                                                                       probe: LiveFileProbe(),
                                                                       temporaryRoot: folders.temporaryRoot,
                                                                       settle: WriteSettle(),
                                                                       sleep: FakeSleep().function))
            weakWatcher = local
            let stream = local.captures()
            #expect(await eventually { await local.isRunning })
            #expect(events.active.count == 1)
            #expect(location.activeWatches == 1)
            _ = stream
        }
        #expect(await eventually { weakWatcher == nil })
        #expect(await eventually { events.active.isEmpty && location.activeWatches == 0 })
    }
}
