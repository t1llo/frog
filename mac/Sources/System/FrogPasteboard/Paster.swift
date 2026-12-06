import Foundation

/// How a paste went through.
public struct PasteReport: Sendable, Equatable {
    public enum Delivery: Sendable, Equatable {
        /// The app's own Edit ▸ Paste was pressed: it has read the pasteboard when the press returns.
        case menu
        /// ⌘V was posted: the app reads the pasteboard whenever it handles the event.
        case key(KeyRoute)
    }
    public var target: PasteTarget
    public var family: AppFamily
    public var delivery: Delivery
    /// When the person's clipboard can be put back.
    public var restoreDelay: Duration
}

/// Sends a menu command (Paste, Copy) into a target app the way its family needs. Runs on its own actor, so the
/// Accessibility questions and waits never touch the main actor.
///
/// The order, for every family:
/// 1. Accessibility trust, and a target that is not Frog.
/// 2. Wait for the person to let go of the shortcut's modifiers (⌘V would become ⌥⌘V).
/// 3. Activate the target (always: a closing non-activating panel may hold keyboard focus) and wait until it is
///    frontmost, then let focus settle for the family's time.
/// 4. Refuse if another window came forward, Secure Input is on, or the focused field is a password field. A field
///    Accessibility does not show is *not* a reason to refuse: Chromium and Electron hide theirs (06f0510).
/// 5. Press the menu item, or post ⌘ plus the layout's key on the family's route.
public actor Paster {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let system: any PasteSystem
    private let poster: any KeyEventPoster
    private let sleep: Sleep
    private let poll: Duration
    private let modifierTimeout: Duration
    private let strategyFor: @Sendable (PasteTarget, AppTraits) -> PasteStrategy
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    public init(system: any PasteSystem, poster: any KeyEventPoster,
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
                poll: Duration = .milliseconds(10), modifierTimeout: Duration = .seconds(2),
                strategy: @escaping @Sendable (PasteTarget, AppTraits) -> PasteStrategy = {
                    PasteStrategySelector.strategy(bundleID: $0.bundleID, traits: $1)
                }) {
        self.system = system
        self.poster = poster
        self.sleep = sleep
        self.poll = poll
        self.modifierTimeout = modifierTimeout
        self.strategyFor = strategy
    }

    /// The app in front now, to pass to `send` later (capture it before a Frog panel opens).
    public func captureTarget() async -> PasteTarget? {
        guard let app = await system.frontmostApp(), app.pid != system.ownPID else { return nil }
        return app
    }

    public func strategy(for target: PasteTarget) -> PasteStrategy {
        strategyFor(target, system.traits(of: target))
    }

    /// Sends ⌘ plus `letter` ("v" Paste, "c" Copy) to `target`, or to the app in front.
    public func send(_ letter: Character = "v", to target: PasteTarget?) async throws -> PasteReport {
        try await beginExclusive()
        defer { endExclusive() }
        guard system.isTrusted() else { throw PasteError.notTrusted }
        var resolved = target
        if resolved == nil { resolved = await system.frontmostApp() }
        guard let target = resolved, target.pid != system.ownPID else { throw PasteError.noTarget }
        let strategy = strategy(for: target)

        try await waitForModifiers()
        try await bringForward(target, strategy)
        try await sleep(strategy.settle)
        try Task.checkCancellation()
        try await check(target)

        if strategy.command == .menuThenKey, await system.pressMenuCommand(letter, pid: target.pid) {
            return PasteReport(target: target, family: strategy.family, delivery: .menu,
                               restoreDelay: strategy.restoreDelay(viaMenu: true))
        }
        let fallback = letter == "c" ? CommandKey.qwertyC : CommandKey.qwertyV
        let code = await system.keyCode(for: letter, fallback: fallback)
        // The session route types into whatever is frontmost, so look once more right before.
        if strategy.route == .session { try await check(target) }
        try poster.post(KeyStroke(keyCode: code, keyDown: true), route: strategy.route, pid: target.pid)
        if strategy.keyGap > .zero { try? await sleep(strategy.keyGap) }
        // Key up goes out even if cancelled meanwhile, so the app never sees ⌘ stuck down.
        try poster.post(KeyStroke(keyCode: code, keyDown: false), route: strategy.route, pid: target.pid)
        return PasteReport(target: target, family: strategy.family, delivery: .key(strategy.route),
                           restoreDelay: strategy.restoreDelay(viaMenu: false))
    }

    private func beginExclusive() async throws {
        try Task.checkCancellation()
        if !busy {
            busy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func endExclusive() {
        if !waiters.isEmpty {
            waiters.removeFirst().continuation.resume()
        } else {
            busy = false
        }
    }

    private func waitForModifiers() async throws {
        var waited = Duration.zero
        while system.modifiersHeld() {
            guard waited < modifierTimeout else { throw PasteError.modifiersHeld }
            try await sleep(poll)
            waited += poll
        }
    }

    private func bringForward(_ target: PasteTarget, _ strategy: PasteStrategy) async throws {
        let isFront = await system.frontmostPID() == target.pid
        guard strategy.activateAlways || !isFront else { return }
        await system.activate(pid: target.pid)
        var waited = Duration.zero
        while await system.frontmostPID() != target.pid {
            guard waited < strategy.frontmostTimeout else { throw PasteError.activationFailed }
            try await sleep(poll)
            waited += poll
        }
    }

    private func check(_ target: PasteTarget) async throws {
        guard system.isTrusted() else { throw PasteError.notTrusted }
        guard await system.frontmostPID() == target.pid else { throw PasteError.targetChanged }
        if let window = target.windowID, let current = system.frontWindowID(pid: target.pid), current != window {
            throw PasteError.targetChanged
        }
        guard !system.isSecureInputEnabled() else { throw PasteError.secureInput }
        if system.focusedFieldIsSecure(pid: target.pid) == true { throw PasteError.passwordField }
    }
}
