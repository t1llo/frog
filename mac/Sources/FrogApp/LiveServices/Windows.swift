import Foundation
import FrogCore
import FrogInput
import FrogWindows
import ShortcutsFeature

extension AppEnvironment {
    /// Registers the window-cycling and shortcut-directory services that bridge FrogWindows and FrogInput into
    /// ShortcutsFeature. Building them starts nothing: `LiveAppWindowCycling` acquires a `WindowService` lease
    /// lazily on first use and releases it after five minutes idle.
    static func registerWindows(_ services: Services) {
        let windows = services.resolve((any WindowService).self)
        let input = services.resolve((any InputService).self)
        services.register((any AppWindowCycling).self, LiveAppWindowCycling(windows: windows))
        let catalog = Dictionary(uniqueKeysWithValues: FeatureCatalog.all.map { ($0.info.id, $0.info) })
        let directory = InputShortcutDirectory(input: input, infoLookup: { catalog[$0] })
        services.register((any ShortcutDirectory).self, directory)
        services.register(InputShortcutDirectory.self, directory)
    }

    /// Connects the registered shortcut directory's `infoLookup` to this environment's feature catalog.
    func connectShortcutDirectory() {
        guard let directory = services.resolveIfPresent(InputShortcutDirectory.self) else { return }
        let byID = Dictionary(uniqueKeysWithValues: features.catalog.map { ($0.info.id, $0.info) })
        directory.infoLookup = { byID[$0] }
    }
}

/// Cycles a frontmost app's windows when its shortcut is pressed again. Lazily acquires a `WindowLease` on the
/// shared `WindowService` and releases it after ~5 minutes of inactivity so `WindowService` does not stay running
/// when no window feature is enabled.
@MainActor
final class LiveAppWindowCycling: AppWindowCycling {
    private let windows: any WindowService
    private let lease: IdleWindowLease

    init(windows: any WindowService, idleTimeout: Duration = .seconds(300)) {
        self.windows = windows
        self.lease = IdleWindowLease(windows: windows, idleTimeout: idleTimeout)
    }

    func focusNextWindow(of pid: pid_t) async -> Bool {
        let windows = windows
        return await lease.withLease {
            let snapshot = windows.snapshot
            guard snapshot.isReady else { return false }
            let candidates = snapshot.windows.filter { $0.pid == pid && !$0.isMinimized }.map(\.id)
            guard let next = AppWindowCycle.next(in: candidates, focused: snapshot.focused) else { return false }
            return await windows.focus(next)
        }
    }
}
