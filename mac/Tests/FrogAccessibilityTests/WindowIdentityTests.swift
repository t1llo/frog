import CoreGraphics
import Testing
@testable import FrogWindows

@Suite struct WindowIdentityTests {
    let now = ContinuousClock.now

    @Test func theSameHandleOrNumberIsTheSameWindow() {
        var identities = WindowIdentities<String>()
        let id = identities.resolve(handle: "a", pid: 1, number: 10)
        #expect(identities.resolve(handle: "a", pid: 1, number: 10) == id)
        #expect(identities.resolve(handle: "a2", pid: 1, number: 10) == id, "A replaced element keeps the id by number")
        #expect(identities.handle(id) == "a2")
        #expect(identities.resolve(handle: "a2", pid: 1, number: nil) == id, "By handle without a number")
        #expect(identities.resolve(handle: "b", pid: 1, number: 11) != id)
        #expect(identities.resolve(handle: "c", pid: 2, number: 10) != id, "Same number, other app")
    }

    @Test func aWindowWithoutAHandleGetsOneWhenFound() {
        var identities = WindowIdentities<String>()
        let parked = identities.resolve(handle: nil, pid: 1, number: 20)
        #expect(identities.handle(parked) == nil)
        #expect(identities.resolve(handle: "found", pid: 1, number: 20) == parked)
        #expect(identities.handle(parked) == "found")
    }

    @Test func aRetiredWindowComesBackWithItsId() {
        var identities = WindowIdentities<String>()
        let id = identities.resolve(handle: "a", pid: 1, number: 10)
        identities.retire(id, at: now)
        #expect(identities.entry(id) == nil)
        #expect(identities.isRetired(id))
        #expect(identities.resolve(handle: "new", pid: 1, number: 10) == id)
        #expect(!identities.isRetired(id))
    }

    @Test func retiredIdsExpireAndDieWithTheirApp() {
        var identities = WindowIdentities<String>()
        let old = identities.resolve(handle: "a", pid: 1, number: 10)
        identities.retire(old, at: now)
        identities.pruneRetired(at: now.advanced(by: .seconds(301)))
        #expect(identities.resolve(handle: "a", pid: 1, number: 10) != old)

        let other = identities.resolve(handle: "b", pid: 2, number: 30)
        identities.retire(other, at: now)
        identities.removeApp(2)
        #expect(identities.resolve(handle: "b", pid: 2, number: 30) != other)
    }

    @Test func aRemovedWindowNeverComesBack() {
        var identities = WindowIdentities<String>()
        let id = identities.resolve(handle: "a", pid: 1, number: 10)
        identities.remove(id)
        #expect(identities.resolve(handle: "a", pid: 1, number: 10) != id)
    }
}

@Suite struct WindowRecencyTests {
    func window(_ raw: UInt64, number: UInt32? = nil) -> WindowInfo {
        WindowInfo(id: WindowID(rawValue: raw), pid: 1, number: number, appName: "App")
    }

    @Test func mostRecentFirstThenStackThenGivenOrder() {
        var recency = WindowRecency()
        recency.noteFocused(WindowID(rawValue: 3))
        recency.noteFocused(WindowID(rawValue: 1))
        let windows = [window(1), window(2, number: 200), window(3), window(4, number: 100), window(5)]
        let sorted = recency.sorted(windows, stack: [100, 200])
        #expect(sorted.map(\.id.rawValue) == [1, 3, 4, 2, 5])
    }

    @Test func focusingMovesToTheFrontAndSeedingGoesBehind() {
        var recency = WindowRecency()
        recency.noteFocused(WindowID(rawValue: 1))
        recency.seed(frontToBack: [WindowID(rawValue: 2), WindowID(rawValue: 1), WindowID(rawValue: 3)])
        #expect(recency.order.map(\.rawValue) == [1, 2, 3])
        recency.noteFocused(WindowID(rawValue: 3))
        #expect(recency.order.map(\.rawValue) == [3, 1, 2])
        recency.remove(WindowID(rawValue: 1))
        #expect(recency.order.map(\.rawValue) == [3, 2])
    }

    @Test func isBounded() {
        var recency = WindowRecency()
        for raw in 0..<300 { recency.noteFocused(WindowID(rawValue: UInt64(raw))) }
        #expect(recency.order.count == WindowRecency.limit)
        #expect(recency.order.first?.rawValue == 299)
    }
}
