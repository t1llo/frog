import Foundation
import Synchronization
import Testing
import FrogAccessibility
import FrogCore
import FrogInput
import FrogWindows
import ShortcutsFeature
@testable import FrogApp

@MainActor
struct QuitCoordinatorTests {
    @Test func cleanQuitStopsFeaturesFlushesAndPreparesPower() async {
        let coordinator = QuitCoordinator()
        var order: [String] = []
        var replied: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                stopAll: { order.append("stopAll") },
                restartEnabled: { order.append("restart") },
                flushSettings: { order.append("flush") },
                prepareToQuit: { order.append("power"); return (true, nil) },
                confirmQuitAnyway: { _ in order.append("alert"); return false },
                reply: { allow in
                    replied = allow
                    continuation.resume()
                }
            )
        }
        #expect(order == ["stopAll", "flush", "power"])
        #expect(replied == true)
    }

    @Test func powerFailureCancelRestartsFeaturesAndAllowsRetry() async {
        let coordinator = QuitCoordinator()
        var order: [String] = []
        var replied: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                stopAll: { order.append("stopAll") },
                restartEnabled: { order.append("restart") },
                flushSettings: { order.append("flush") },
                prepareToQuit: { order.append("power"); return (false, "pmset failed") },
                confirmQuitAnyway: { detail in
                    #expect(detail == "pmset failed")
                    order.append("cancel")
                    return false
                },
                reply: { allow in
                    replied = allow
                    continuation.resume()
                }
            )
        }
        #expect(order == ["stopAll", "flush", "power", "cancel", "restart"])
        #expect(replied == false)

        // A second quit attempt after cancelling is accepted.
        var secondReply: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                stopAll: {},
                restartEnabled: {},
                flushSettings: {},
                prepareToQuit: { (false, nil) },
                confirmQuitAnyway: { _ in true },
                reply: { allow in
                    secondReply = allow
                    continuation.resume()
                }
            )
        }
        #expect(secondReply == true)
    }

    @Test func reentrantTerminationIsIgnoredWhileInFlight() async {
        let coordinator = QuitCoordinator()
        var stopCount = 0
        var replyCount = 0
        await withCheckedContinuation { continuation in
            let release = Mutex<CheckedContinuation<Void, Never>?>(nil)
            coordinator.shouldTerminate(
                stopAll: {
                    stopCount += 1
                    await withCheckedContinuation { inner in release.withLock { $0 = inner } }
                },
                restartEnabled: {},
                flushSettings: {},
                prepareToQuit: { (true, nil) },
                confirmQuitAnyway: { _ in true },
                reply: { _ in
                    replyCount += 1
                    continuation.resume()
                }
            )
            // Re-entrant call while the first is suspended.
            coordinator.shouldTerminate(
                stopAll: { stopCount += 1 },
                restartEnabled: {},
                flushSettings: {},
                prepareToQuit: { (true, nil) },
                confirmQuitAnyway: { _ in true },
                reply: { _ in replyCount += 1 }
            )
            Task { @MainActor in
                while release.withLock({ $0 }) == nil { await Task.yield() }
                release.withLock { $0?.resume() }
            }
        }
        #expect(stopCount == 1)
        #expect(replyCount == 1)
    }
}

@MainActor
struct ChromiumResetRunnerTests {
    private func makeBundle(chromium: Bool, vsCode: Bool) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frog-chromium-test-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if chromium {
            let helpers = dir.appendingPathComponent("Contents/Frameworks/Chromium.framework/Versions/Current/Helpers", isDirectory: true)
            try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        }
        if vsCode {
            let product = dir.appendingPathComponent("Contents/Resources/app/product.json")
            try FileManager.default.createDirectory(at: product.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: product)
        }
        return dir
    }

    @Test func skipsWithoutSettingFlagWhenNotTrusted() throws {
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let chrome = try makeBundle(chromium: true, vsCode: false)
        defer { try? FileManager.default.removeItem(at: chrome) }
        let task = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: false,
            isVoiceOverEnabled: false,
            runningApps: { [.init(pid: 100, bundleURL: chrome, bundleID: "com.google.Chrome")] },
            reset: { _ in Issue.record("Should not reset when untrusted") }
        )
        #expect(task == nil)
        #expect(!settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)
    }

    @Test func marksDoneAndSkipsResetWhenVoiceOverIsEnabled() throws {
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let chrome = try makeBundle(chromium: true, vsCode: false)
        defer { try? FileManager.default.removeItem(at: chrome) }
        let task = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: true,
            isVoiceOverEnabled: true,
            runningApps: { [.init(pid: 100, bundleURL: chrome, bundleID: "com.google.Chrome")] },
            reset: { _ in Issue.record("Should not reset when VoiceOver is active") }
        )
        #expect(task == nil)
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)
    }

    @Test func resetsOnlyNonVSCodeChromiumAppsOnce() async throws {
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let chrome = try makeBundle(chromium: true, vsCode: false)
        let vscode = try makeBundle(chromium: true, vsCode: true)
        let native = try makeBundle(chromium: false, vsCode: false)
        defer {
            try? FileManager.default.removeItem(at: chrome)
            try? FileManager.default.removeItem(at: vscode)
            try? FileManager.default.removeItem(at: native)
        }
        let resetPIDs = Mutex<[pid_t]>([])
        let task = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: true,
            isVoiceOverEnabled: false,
            runningApps: {
                [
                    .init(pid: 10, bundleURL: chrome, bundleID: "com.google.Chrome"),
                    .init(pid: 20, bundleURL: vscode, bundleID: "com.microsoft.VSCode"),
                    .init(pid: 30, bundleURL: native, bundleID: "com.apple.Safari"),
                ]
            },
            reset: { pid in resetPIDs.withLock { $0.append(pid) } }
        )
        await task?.value
        #expect(resetPIDs.withLock { $0 } == [10])
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)

        // Running a second time is a no-op.
        let second = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: true,
            isVoiceOverEnabled: false,
            runningApps: { [.init(pid: 10, bundleURL: chrome, bundleID: "com.google.Chrome")] },
            reset: { _ in Issue.record("Should not run twice") }
        )
        #expect(second == nil)
    }
}

@MainActor
struct WindowsIntegrationWiringTests {
    @Test func registerWindowsWiresCyclingAndShortcutDirectory() throws {
        let input = FakeInputService()
        let env = AppEnvironment(persistence: MemorySettingsPersistence(), registerServices: { services, _ in
            services.register((any InputService).self, input)
            services.register((any WindowService).self, LiveWindowService(accessibility: LiveAccessibilityService()))
            AppEnvironment.registerWindows(services)
        })
        env.connectShortcutDirectory()
        #expect(env.services.resolveIfPresent((any AppWindowCycling).self) != nil)
        let directory = try #require(env.services.resolveIfPresent((any ShortcutDirectory).self))
        let combo = KeyCombo(keyCode: 0, modifiers: [.command, .option])
        let token = try input.register(combo, for: ActionID("window-switcher.switch")) {}
        defer { token.cancel() }
        let entries = directory.registeredShortcuts()
        #expect(entries.contains { $0.combo == combo && $0.action == ActionID("window-switcher.switch") })
        #expect(directory.featureInfo(FeatureID(rawValue: "window-switcher"))?.name == "Window switcher")
    }
}
