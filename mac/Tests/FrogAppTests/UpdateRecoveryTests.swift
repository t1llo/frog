import AppKit
import Foundation
import Testing
@testable import FrogApp

@MainActor
struct UpdateRecoveryTests {
    private static func offlineError(nestedDepth: Int = 2) -> NSError {
        var error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        for depth in 0..<nestedDepth {
            error = NSError(domain: "SparkleTest", code: depth + 1, userInfo: [NSUnderlyingErrorKey: error])
        }
        return error
    }

    @Test func detectsConnectionErrorsThroughNestedUnderlyingErrors() {
        #expect(UpdateConnectivityRecovery.isConnectionError(Self.offlineError(nestedDepth: 0)))
        #expect(UpdateConnectivityRecovery.isConnectionError(Self.offlineError(nestedDepth: 3)))
        let dns = NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed)
        #expect(UpdateConnectivityRecovery.isConnectionError(dns))
        let nonNetwork = NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)
        #expect(!UpdateConnectivityRecovery.isConnectionError(nonNetwork))
        #expect(!UpdateConnectivityRecovery.isConnectionError(nil))
    }

    @Test func retriesOnceAfterConnectivityReturnsAndStopsMonitoring() async {
        var notify: (@MainActor (Bool) -> Void)?
        var stopCalls = 0
        var retryCalls = 0
        let recovery = UpdateConnectivityRecovery(retryDelay: .milliseconds(10)) { changed in
            notify = changed
            return { stopCalls += 1 }
        }

        recovery.updateCycleFinished(error: Self.offlineError(), isAutomaticCheck: true) {
            retryCalls += 1
            return true
        }
        #expect(notify != nil)

        // Still offline -> no retry.
        notify?(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(retryCalls == 0)

        // Online -> retries once after delay and tears down monitor.
        notify?(true)
        for _ in 0..<40 where retryCalls == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(retryCalls == 1)
        #expect(stopCalls == 1)

        // A failure from the recovery attempt itself must not start another monitor.
        notify = nil
        recovery.updateCycleFinished(error: Self.offlineError(), isAutomaticCheck: true) {
            retryCalls += 1
            return true
        }
        #expect(notify == nil)
        #expect(retryCalls == 1)
    }

    @Test func ignoresManualChecksAndNonConnectionErrors() {
        var monitorStarted = false
        let recovery = UpdateConnectivityRecovery(retryDelay: .milliseconds(5)) { _ in
            monitorStarted = true
            return {}
        }

        recovery.updateCycleFinished(error: Self.offlineError(), isAutomaticCheck: false) { true }
        #expect(!monitorStarted)

        let otherError = NSError(domain: "SparkleError", code: 999)
        recovery.updateCycleFinished(error: otherError, isAutomaticCheck: true) { true }
        #expect(!monitorStarted)
    }

    @Test func cancelPreventsPendingRetry() async {
        var notify: (@MainActor (Bool) -> Void)?
        var stopCalls = 0
        var retryCalls = 0
        let recovery = UpdateConnectivityRecovery(retryDelay: .milliseconds(50)) { changed in
            notify = changed
            return { stopCalls += 1 }
        }

        recovery.updateCycleFinished(error: Self.offlineError(), isAutomaticCheck: true) {
            retryCalls += 1
            return true
        }
        notify?(true)
        recovery.cancel()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(retryCalls == 0)
        #expect(stopCalls == 1)
    }

    @Test func statusMenuShowsReadyUpdateRowOnlyWhenVersionIsReady() {
        let status = StatusMenu()
        status.rebuild()
        #expect(!status.menu.items.contains { $0.title.contains("Update to") })

        var installed = false
        status.readyUpdateVersion = { "2.1.0" }
        status.installReadyUpdate = { installed = true }
        status.rebuild()

        let updateItem = status.menu.items.first
        #expect(updateItem?.title == "Update to 2.1.0 is ready…")
        if let action = updateItem?.action, let target = updateItem?.target as? NSObject {
            target.perform(action, with: updateItem)
        }
        #expect(installed)

        status.readyUpdateVersion = { "" }
        status.rebuild()
        #expect(!status.menu.items.contains { $0.title.contains("Update to") })
    }

    @Test func mainMenuIncludesCheckForUpdatesItem() {
        let delegate = AppDelegate()
        let mainMenu = MainMenu.build(target: delegate)
        let appSubmenu = mainMenu.items.first?.submenu
        let checkItem = appSubmenu?.items.first { $0.title == "Check for Updates…" }
        #expect(checkItem != nil)
        #expect(checkItem?.action == #selector(AppDelegate.checkForUpdatesAction(_:)))
        #expect(checkItem?.target === delegate)
    }
}
