import Foundation
import Testing
@testable import FrogCapture

/// The real FSEvents stream and vnode watch, on temporary folders.
@Suite struct LiveWatchTests {
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _paths: [String] = []
        private var _calls = 0
        var paths: [String] { lock.withLock { _paths } }
        var calls: Int { lock.withLock { _calls } }
        func add(_ paths: [String]) { lock.withLock { _paths += paths; _calls += 1 } }
    }

    @Test func fsEventsReportANewFileAndNothingAfterCancel() async throws {
        let folders = try Folders()
        let seen = Seen()
        let watch = FSEventSource().watch([folders.desktop]) { seen.add($0) }
        try await Task.sleep(for: .milliseconds(200))
        let url = folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.00.png")
        try Fixture.png().write(to: url)
        #expect(await eventually { seen.paths.contains(url.path) })
        watch.cancel()
        watch.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let before = seen.calls
        try Fixture.png().write(to: folders.desktop.appendingPathComponent("later.png"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(seen.calls == before)
    }

    @Test func aFileReplacedAtomicallyStaysWatched() async throws {
        let folders = try Folders()
        let file = folders.root.realPath.appendingPathComponent("com.apple.screencapture.plist")
        let seen = Seen()
        let watch = FileWatch(file: file) { seen.add([]) }
        defer { watch.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        // Missing at first: the folder is watched until it appears.
        try Data("one".utf8).write(to: file, options: .atomic)
        #expect(await eventually { seen.calls >= 1 })
        try await Task.sleep(for: .milliseconds(100))
        let afterFirst = seen.calls
        try Data("two".utf8).write(to: file, options: .atomic)
        #expect(await eventually { seen.calls > afterFirst })
        try await Task.sleep(for: .milliseconds(100))
        let afterSecond = seen.calls
        try Data("three".utf8).write(to: file, options: .atomic)
        #expect(await eventually { seen.calls > afterSecond })
    }

    @Test func theLiveServiceReportsARealScreenshot() async throws {
        let folders = try Folders()
        let service = LiveCaptureService(environment: CaptureEnvironment(
            location: FakeLocation(CaptureLocation(folder: folders.desktop)), temporaryRoot: folders.temporaryRoot))
        let collector = Collector(service.captures())
        #expect(await eventually { await service.watcher.isRunning })
        try await Task.sleep(for: .milliseconds(200))
        let url = folders.desktop.appendingPathComponent("Screenshot 2026-11-07 at 10.00.09.png")
        try Fixture.write(Fixture.png(), to: url, marked: true)
        #expect(await eventually { collector.files.count == 1 })
        #expect(collector.files.first?.url.path == url.path)
        collector.cancel()
        #expect(await eventually { await !service.watcher.isRunning })
    }
}
