import Foundation
import ImageIO
import Testing
@testable import FrogCapture

/// The "fully written" wait, on real temporary files and a fake clock.
@Suite struct WriteSettleTests {
    let folders: Folders
    let settle = WriteSettle(interval: .milliseconds(100), screenshotTimeout: .seconds(1), recordingTimeout: .seconds(2))

    init() throws { folders = try Folders() }

    private func file(_ name: String, kind: CaptureKind = .screenshot) -> CapturedFile {
        let url = folders.desktop.appendingPathComponent(name)
        return CapturedFile(url: url, kind: kind, isTemporary: false, finalURL: url, date: Date())
    }

    @Test func aCompletePNGIsReadyAtOnce() async throws {
        let shot = file("Screenshot A.png")
        try Fixture.png().write(to: shot.url)
        let sleep = FakeSleep()
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function))
        #expect(sleep.slept.isEmpty)
    }

    @Test func aHalfWrittenPNGWaitsForItsEnd() async throws {
        let shot = file("Screenshot B.png")
        let png = Fixture.png()
        try png.prefix(png.count / 2).write(to: shot.url)
        let url = shot.url
        let sleep = FakeSleep { index in
            // The rest arrives during the third wait.
            if index == 3 { try? png.write(to: url) }
        }
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function))
        #expect(sleep.slept == Array(repeating: .milliseconds(100), count: 3))
    }

    @Test func anEmptyFileWaitsForData() async throws {
        let shot = file("Screenshot C.png")
        try Data().write(to: shot.url)
        let url = shot.url
        let sleep = FakeSleep { index in if index == 1 { try? Fixture.png().write(to: url) } }
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function))
        #expect(sleep.slept.count == 1)
    }

    @Test func aFileThatNeverFinishesTimesOut() async throws {
        let shot = file("Screenshot D.png")
        try Fixture.png().prefix(20).write(to: shot.url)
        let sleep = FakeSleep()
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function) == false)
        #expect(sleep.elapsed == .seconds(1))
    }

    @Test func aFileMovedAwayIsGivenUpAtOnce() async throws {
        let shot = file("Screenshot E.png")
        try Fixture.png().prefix(20).write(to: shot.url)
        let url = shot.url
        let sleep = FakeSleep { _ in try? FileManager.default.removeItem(at: url) }
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function) == false)
        #expect(sleep.slept.count == 1)
    }

    @Test func aMissingFileIsNotWaitedFor() async {
        let sleep = FakeSleep()
        #expect(await settle.waitUntilWritten(file("nothing.png"), probe: LiveFileProbe(), sleep: sleep.function) == false)
        #expect(sleep.slept.isEmpty)
    }

    @Test func aRecordingIsReadyOnceItsSizeHoldsStill() async throws {
        let movie = file("Screen Recording.mov", kind: .recording)
        try Data(repeating: 1, count: 100).write(to: movie.url)
        let url = movie.url
        let sleep = FakeSleep { index in
            if index <= 2 { try? Data(repeating: 1, count: 100 + index * 100).write(to: url) }
        }
        #expect(await settle.waitUntilWritten(movie, probe: LiveFileProbe(), sleep: sleep.function))
        // Grew in the first two waits, held still across the third.
        #expect(sleep.slept.count == 3)
    }

    @Test func aTIFFNeedsASteadySizeAndAWholeImage() async throws {
        let shot = file("Screenshot F.tiff")
        let source = CGImageSourceCreateWithData(Fixture.png() as CFData, nil)!
        let tiff = NSMutableData()
        let destination = CGImageDestinationCreateWithData(tiff, "public.tiff" as CFString, 1, nil)!
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        CGImageDestinationFinalize(destination)
        try (tiff as Data).write(to: shot.url)
        let sleep = FakeSleep()
        #expect(await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: sleep.function))
        #expect(sleep.slept.count == 1)
    }

    @Test func cancellingStopsTheWait() async throws {
        let shot = file("Screenshot G.png")
        try Fixture.png().prefix(20).write(to: shot.url)
        let task = Task { await settle.waitUntilWritten(shot, probe: LiveFileProbe(), sleep: { try await Task.sleep(for: $0) }) }
        task.cancel()
        #expect(await task.value == false)
    }
}
