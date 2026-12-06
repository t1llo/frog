import AppKit
import Foundation
import Synchronization
import Testing
import FrogAccessibility
import FrogCore
import FrogInput
import FrogStorage
import FrogWindows
import ShortcutsFeature
@testable import FrogApp

@MainActor
struct QuitCoordinatorTests {
    @Test func cleanQuitPreparesPowerFinishesStartupStopsFeaturesAndFlushes() async {
        let coordinator = QuitCoordinator()
        var order: [String] = []
        var replied: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                prepareToQuit: { order.append("power"); return (true, nil) },
                confirmQuitAnyway: { _ in order.append("alert"); return false },
                finishStartup: { order.append("finishStartup") },
                stopAll: { order.append("stopAll") },
                flushSettings: { order.append("flush") },
                reply: { allow in
                    replied = allow
                    continuation.resume()
                }
            )
        }
        #expect(order == ["power", "finishStartup", "stopAll", "flush"])
        #expect(replied == true)
    }

    @Test func powerFailureCancelLeavesFeaturesIntactAndAllowsRetry() async {
        let coordinator = QuitCoordinator()
        var order: [String] = []
        var replied: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                prepareToQuit: { order.append("power"); return (false, "pmset failed") },
                confirmQuitAnyway: { detail in
                    #expect(detail == "pmset failed")
                    order.append("cancel")
                    return false
                },
                finishStartup: { order.append("finishStartup") },
                stopAll: { order.append("stopAll") },
                flushSettings: { order.append("flush") },
                reply: { allow in
                    replied = allow
                    continuation.resume()
                }
            )
        }
        // Cancelling after prepareToQuit failure must NOT stop running features, touch startup, or flush.
        #expect(order == ["power", "cancel"])
        #expect(replied == false)

        // A second quit attempt after cancelling is accepted and stops/flushes once confirmed.
        var secondOrder: [String] = []
        var secondReply: Bool?
        await withCheckedContinuation { continuation in
            coordinator.shouldTerminate(
                prepareToQuit: { secondOrder.append("power"); return (false, "pmset failed") },
                confirmQuitAnyway: { _ in secondOrder.append("quitAnyway"); return true },
                finishStartup: { secondOrder.append("finishStartup") },
                stopAll: { secondOrder.append("stopAll") },
                flushSettings: { secondOrder.append("flush") },
                reply: { allow in
                    secondReply = allow
                    continuation.resume()
                }
            )
        }
        #expect(secondOrder == ["power", "quitAnyway", "finishStartup", "stopAll", "flush"])
        #expect(secondReply == true)
    }

    @Test func reentrantTerminationIsIgnoredWhileInFlight() async {
        let coordinator = QuitCoordinator()
        var powerCount = 0
        var stopCount = 0
        var replyCount = 0
        await withCheckedContinuation { continuation in
            let release = Mutex<CheckedContinuation<Void, Never>?>(nil)
            coordinator.shouldTerminate(
                prepareToQuit: {
                    powerCount += 1
                    await withCheckedContinuation { inner in release.withLock { $0 = inner } }
                    return (true, nil)
                },
                confirmQuitAnyway: { _ in true },
                stopAll: { stopCount += 1 },
                flushSettings: {},
                reply: { _ in
                    replyCount += 1
                    continuation.resume()
                }
            )
            // Re-entrant call while the first is suspended.
            coordinator.shouldTerminate(
                prepareToQuit: { powerCount += 1; return (true, nil) },
                confirmQuitAnyway: { _ in true },
                stopAll: { stopCount += 1 },
                flushSettings: {},
                reply: { _ in replyCount += 1 }
            )
            Task { @MainActor in
                while release.withLock({ $0 }) == nil { await Task.yield() }
                release.withLock { $0?.resume() }
            }
        }
        #expect(powerCount == 1)
        #expect(stopCount == 1)
        #expect(replyCount == 1)
    }
}

@MainActor
struct LegacyRunHistoryImportRunnerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frog-history-import-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func marksDoneWithoutOpeningDatabaseWhenHistoryFileIsMissing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let dbOpens = Mutex<Int>(0)
        let storage = StorageProvider {
            dbOpens.withLock { $0 += 1 }
            return try FrogDatabase.inMemory()
        }

        let first = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: storage
        )
        #expect(first == nil)
        #expect(dbOpens.withLock { $0 } == 0)
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.legacyHistoryImportDone)

        let second = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: storage
        )
        #expect(second == nil)
        #expect(dbOpens.withLock { $0 } == 0)
    }

    @Test func importsHistoryOnceAndSkipsOpeningDatabaseOnSubsequentLaunches() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entryID = UUID()
        let historyJSON = """
        [
          {
            "id": "\(entryID.uuidString)",
            "timestamp": 700000000.0,
            "category": "text",
            "ruleName": "Proofread",
            "originalText": "helLo",
            "processedText": "Hello"
          }
        ]
        """
        try Data(historyJSON.utf8).write(to: dir.appendingPathComponent(LegacyImporter.runHistoryFileName))

        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let dbOpens = Mutex<Int>(0)
        let storage = StorageProvider {
            dbOpens.withLock { $0 += 1 }
            return try FrogDatabase.inMemory()
        }

        let first = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: storage
        )
        #expect(first != nil)
        await first?.value
        #expect(dbOpens.withLock { $0 } == 1)
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.legacyHistoryImportDone)

        // Subsequent launch must skip completely without opening SQLite even though history.json still exists.
        let secondStorage = StorageProvider {
            dbOpens.withLock { $0 += 1 }
            return try FrogDatabase.inMemory()
        }
        let second = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: secondStorage
        )
        #expect(second == nil)
        #expect(dbOpens.withLock { $0 } == 1)
    }

    @Test func marksDoneWhenHistoryFileIsCorruptSoItDoesNotLoopForever() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ invalid json !!!".utf8).write(to: dir.appendingPathComponent(LegacyImporter.runHistoryFileName))

        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let task = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: .inMemory()
        )
        #expect(task != nil)
        await task?.value
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.legacyHistoryImportDone)

        let second = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: .inMemory()
        )
        #expect(second == nil)
    }

    @Test func leavesFlagUnsetWhenDatabaseOpenFails() async throws {
        struct FakeOpenError: Error {}
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("[]".utf8).write(to: dir.appendingPathComponent(LegacyImporter.runHistoryFileName))

        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let failingStorage = StorageProvider { throw FakeOpenError() }
        let task = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: settings, legacyDirectory: dir, storage: failingStorage
        )
        #expect(task != nil)
        await task?.value
        #expect(!settings.box(for: FrogAppState.id, FrogAppState.self).value.legacyHistoryImportDone)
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

    @Test func marksDoneOnlyAfterAsyncResetCompletesOffMainActor() async throws {
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let chrome = try makeBundle(chromium: true, vsCode: false)
        defer { try? FileManager.default.removeItem(at: chrome) }

        let entered = Mutex<Bool>(false)
        let wasMainThread = Mutex<Bool?>(nil)
        let release = Mutex<CheckedContinuation<Void, Never>?>(nil)

        let rawTask = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: true,
            isVoiceOverEnabled: false,
            runningApps: { [.init(pid: 42, bundleURL: chrome, bundleID: "com.google.Chrome")] },
            reset: { _ in
                wasMainThread.withLock { $0 = Thread.isMainThread }
                entered.withLock { $0 = true }
                await withCheckedContinuation { cont in
                    release.withLock { $0 = cont }
                }
            }
        )
        let task = try #require(rawTask)

        while !entered.withLock({ $0 }) || release.withLock({ $0 }) == nil {
            await Task.yield()
        }

        // Flag must remain false while the async reset is still in flight.
        #expect(!settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)
        #expect(wasMainThread.withLock { $0 } == false)

        release.withLock { $0?.resume() }
        await task.value
        #expect(settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)
    }

    @Test func doesNotMarkDoneWhenCancelledBeforeResetCompletes() async throws {
        let settings = SettingsStore(persistence: MemorySettingsPersistence())
        let chrome = try makeBundle(chromium: true, vsCode: false)
        defer { try? FileManager.default.removeItem(at: chrome) }

        let release = Mutex<CheckedContinuation<Void, Never>?>(nil)
        let rawTask = ChromiumResetRunner.runIfNeeded(
            settings: settings,
            isTrusted: true,
            isVoiceOverEnabled: false,
            runningApps: { [.init(pid: 42, bundleURL: chrome, bundleID: "com.google.Chrome")] },
            reset: { _ in
                await withCheckedContinuation { cont in
                    release.withLock { $0 = cont }
                }
            }
        )
        let task = try #require(rawTask)

        while release.withLock({ $0 }) == nil { await Task.yield() }
        task.cancel()
        release.withLock { $0?.resume() }
        await task.value
        #expect(!settings.box(for: FrogAppState.id, FrogAppState.self).value.chromiumAccessibilityResetDone)
    }
}

@MainActor
struct AppDelegateLifecycleTests {
    private final class SpyNavigation: AppNavigation {
        var opened: [FeatureID?] = []
        func showSettings(_ feature: FeatureID?) { opened.append(feature) }
    }

    @Test func weakAppNavigationForwardsWithoutRetainingTarget() {
        let env = AppEnvironment(persistence: MemorySettingsPersistence(), catalog: [], registerServices: { _, _ in })
        weak var weakTarget: SpyNavigation?
        do {
            let target = SpyNavigation()
            weakTarget = target
            env.services.register((any AppNavigation).self, WeakAppNavigation(target))
            let nav = env.services.resolveIfPresent((any AppNavigation).self)
            nav?.showSettings(FeatureID(rawValue: "writing"))
            #expect(target.opened == [FeatureID(rawValue: "writing")])
        }
        #expect(weakTarget == nil)
        // Calling after target deallocation is a safe no-op.
        env.services.resolveIfPresent((any AppNavigation).self)?.showSettings(nil)
    }

    @Test func appDelegateAndEnvironmentDoNotFormRetainCycle() {
        weak var weakDelegate: AppDelegate?
        weak var weakEnv: AppEnvironment?
        do {
            let env = AppEnvironment(persistence: MemorySettingsPersistence(), catalog: [], registerServices: { _, _ in })
            let delegate = AppDelegate(environment: env)
            env.services.register((any AppNavigation).self, WeakAppNavigation(delegate))
            weakEnv = env
            weakDelegate = delegate
        }
        #expect(weakDelegate == nil)
        #expect(weakEnv == nil)
    }

    @Test func openFeatureObserverIsRemovedOnWillTerminate() {
        let env = AppEnvironment(persistence: MemorySettingsPersistence(), catalog: [], registerServices: { _, _ in })
        let delegate = AppDelegate(environment: env)
        delegate.installOpenFeatureObserver()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        NotificationCenter.default.post(name: .frogOpenFeaturePage, object: nil, userInfo: ["feature": "writing"])
        #expect(delegate.settingsWindow == nil)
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
