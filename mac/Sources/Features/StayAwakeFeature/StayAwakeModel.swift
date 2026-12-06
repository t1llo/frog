public import Foundation
import FrogCore
public import FrogPower
public import Observation

/// The time a session reads and waits on. Tests pass a manual clock.
public struct StayAwakeClock: Sendable {
    public var now: @Sendable () -> Date
    /// Waits this long. The live one uses the continuous clock, which keeps counting while the Mac sleeps, so a
    /// session never outlives its time.
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static let live = StayAwakeClock(now: { Date() }, sleep: { try await Task.sleep(for: $0) })
}

/// A Stay awake session: a power hold that keeps the Mac, and by default its screen, awake until it is turned off
/// or its time is up. Nothing to set up. `lidClosed` adds the separate "with the lid closed" mode, which changes a
/// system setting and needs a one-time setup.
@MainActor
@Observable
public final class StayAwakeModel {
    public private(set) var isEnabled = false
    public private(set) var startedAt: Date?
    public private(set) var deadline: Date?
    public private(set) var notice: String?
    public private(set) var keepScreenOn = true
    public private(set) var lidClosed = false
    /// The session was resumed after Frog quit unexpectedly. It keeps the Mac awake but does not turn the lid-closed
    /// setting on again by itself; switching the session off and on does.
    public private(set) var resumed = false

    public let lid: LidClosedSleep
    @ObservationIgnored private let power: any PowerService
    @ObservationIgnored private let clock: StayAwakeClock
    @ObservationIgnored private let store: any SessionRecordStore
    @ObservationIgnored private var hold: AwakeHold?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lidTask: Task<Void, Never>?
    @ObservationIgnored private var observations: Set<PowerObservation> = []
    @ObservationIgnored private var observingPowerSources = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var lastAccessState: LidClosedSleep.AccessState
    @ObservationIgnored private let log = Log(category: "stay-awake")
    /// Called after a session starts or ends, so the menu bar item can follow.
    @ObservationIgnored public var onSessionChange: (() -> Void)?

    static let reason = "Frog's Stay awake is on"
    static let lidNeedsSetup = "Lid closed needs setup"
    static let assertionRefused = "macOS did not let Frog keep this Mac awake. Try again."

    public init(power: any PowerService, clock: StayAwakeClock = .live, store: any SessionRecordStore) {
        self.power = power
        self.clock = clock
        self.store = store
        lid = power.lidClosedSleep
        lastAccessState = lid.accessState
    }

    // MARK: Sessions

    /// From settings: whether the screen stays on too, and whether a session also keeps the Mac awake with the lid
    /// closed.
    public func configure(keepScreenOn: Bool, lidClosed: Bool) {
        if self.keepScreenOn != keepScreenOn {
            self.keepScreenOn = keepScreenOn
            if isEnabled { takeHold() }
        }
        guard self.lidClosed != lidClosed else { return }
        self.lidClosed = lidClosed
        lid.configureFeature(enabled: lidClosed)
        if isEnabled { syncLid(); updateObservations() }
    }

    public func turnOn(_ length: StayAwakeLength) {
        let start = clock.now()
        begin(startedAt: start, deadline: length.deadline(from: start), resumed: false)
    }

    public func turnOff() {
        revision += 1
        timer?.cancel(); timer = nil
        let wasOn = isEnabled
        isEnabled = false
        startedAt = nil
        deadline = nil
        resumed = false
        if notice == Self.lidNeedsSetup || notice == Self.assertionRefused { notice = nil }
        hold?.release()
        hold = nil
        store.save(nil)
        updateObservations()
        if wasOn || lid.ownsSession { syncLid() }
        if wasOn { log.info("Stay awake off") }
        onSessionChange?()
    }

    /// Ends a session whose time is up. The timer calls it; so do waking and opening the popup, in case the timer
    /// ran late.
    public func expireIfDue() {
        guard isEnabled, let deadline, deadline <= clock.now() else { return }
        turnOff()
    }

    /// Picks up a session an earlier run of Frog did not end, if it was on this boot and its time is not up.
    public func resumeInterruptedSession(boot: Int64? = ProcessIdentity.bootTime, current: ProcessIdentity = .current) async {
        let token = revision
        let record = await store.load()
        // Someone started or ended a session while the record was read: theirs wins.
        guard token == revision, !isEnabled else { return }
        guard let record else { return }
        switch record.verdict(now: clock.now(), boot: boot, current: current) {
        case .foreign: return
        case .discard: store.save(nil)
        case .resume:
            log.info("Resuming a Stay awake session that Frog did not end")
            begin(startedAt: record.startedAt, deadline: record.deadline, resumed: true)
        }
    }

    private func begin(startedAt: Date, deadline: Date?, resumed: Bool) {
        revision += 1
        if notice != Self.assertionRefused { notice = nil }
        self.startedAt = startedAt
        self.deadline = deadline
        self.resumed = resumed
        isEnabled = true
        takeHold()
        store.save(SessionRecord(startedAt: startedAt, deadline: deadline, owner: .current, boot: ProcessIdentity.bootTime))
        scheduleEnd()
        updateObservations()
        syncLid()
        log.info("Stay awake on until \(deadline.map { "\($0)" } ?? "turned off")")
        onSessionChange?()
    }

    /// A new hold before the old one goes, so the Mac never has a moment without one.
    private func takeHold() {
        if let hold, hold.screen == keepScreenOn, hold.isHolding { return }
        let new = power.holdAwake(screen: keepScreenOn, reason: Self.reason)
        hold?.release()
        hold = new
        if !new.isHolding {
            log.error("A power assertion was refused")
            notice = Self.assertionRefused
        } else if notice == Self.assertionRefused {
            notice = nil
        }
    }

    private func scheduleEnd() {
        timer?.cancel(); timer = nil
        guard let deadline else { return }
        let wait = max(0, deadline.timeIntervalSince(clock.now()))
        let token = revision
        timer = Task { [weak self, clock] in
            do { try await clock.sleep(.milliseconds(Int64((wait * 1000).rounded(.up)))) } catch { return }
            guard let self, self.revision == token else { return }
            self.timer = nil
            if self.isEnabled, let deadline = self.deadline, deadline <= self.clock.now() {
                self.turnOff()
            } else if self.isEnabled {
                // The wall clock moved (time zone, clock change): wait for what is left.
                self.scheduleEnd()
            }
        }
    }

    /// Waking may come long after the deadline while the timer has not fired yet; the lid-closed state may have
    /// changed meanwhile.
    private func didWake() {
        expireIfDue()
        if isEnabled { scheduleEnd() }
        if lidClosed || lid.ownsSession { Task { await lid.refresh() } }
    }

    /// Sleep and wake are watched while a session runs, power sources while a lid-closed session may need ending on
    /// low battery. Nothing is watched otherwise.
    private func updateObservations() {
        guard isEnabled else { observations.removeAll(); return }
        if !observations.isEmpty, observingPowerSources == lidClosed { return }
        observations.removeAll()
        observingPowerSources = lidClosed
        power.observeSleepWake { [weak self] event in
            if event == .didWake { self?.didWake() }
        }.store(in: &observations)
        if lidClosed {
            power.observePowerSources { [weak self] _ in
                guard let self, self.lid.ownsSession else { return }
                Task { await self.lid.refresh() }
            }.store(in: &observations)
        }
    }

    /// The lid-closed setting is on exactly while a session runs in lid-closed mode, except a resumed one.
    private func syncLid() {
        let wanted = isEnabled && lidClosed && !resumed
        let previous = lidTask
        lidTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.lid.waitForOperation()
            if wanted {
                if !self.lid.hasReadState { await self.lid.refresh() }
                await self.lid.refreshAccessUnlessReady()
                self.lastAccessState = self.lid.accessState
                guard self.isEnabled, self.lidClosed, !self.resumed else { return }
                if self.lid.accessState != .ready { self.notice = Self.lidNeedsSetup; return }
                if self.notice == Self.lidNeedsSetup { self.notice = nil }
                if !self.lid.isEnabled {
                    self.lid.setEnabled(true)
                    await self.lid.waitForOperation()
                    self.lastAccessState = self.lid.accessState
                }
            } else if self.lid.ownsSession {
                await self.lid.restoreOwnSession()
            }
        }
    }

    /// Setup finished in Terminal while a session runs: the session now also covers a closed lid.
    /// Does not re-enable lid-closed sleep after an automatic low-battery restore.
    public func accessMayHaveChanged() {
        let current = lid.accessState
        let becameReady = lastAccessState != .ready && current == .ready
        lastAccessState = current
        guard isEnabled, lidClosed, !resumed, current == .ready, !lid.ownsSession else { return }
        guard notice == Self.lidNeedsSetup || (becameReady && lid.notice == nil) else { return }
        if notice == Self.lidNeedsSetup { notice = nil }
        syncLid()
    }

    /// Waits for the lid-closed setting to follow the session.
    public func waitForLid() async {
        await lidTask?.value
        await lid.waitForOperation()
    }

    /// When the popup or the page opens.
    public func refresh() async {
        expireIfDue()
        if lidClosed || lid.ownsSession { await lid.refresh() }
        if lidClosed { await lid.refreshAccessUnlessReady() }
        accessMayHaveChanged()
    }

    /// Frog quits in order: a session Frog ends is never resumed, so its record goes now, while queued work would
    /// no longer run. Sleep itself needs nothing: macOS drops the assertions with the process.
    public func applicationWillTerminate() {
        guard isEnabled else { return }
        timer?.cancel(); timer = nil
        store.removeNow()
    }

    /// Ends everything: the session, its hold, its record and the lid-closed setting. For `stop()`.
    public func shutdown() async {
        turnOff()
        lid.configureFeature(enabled: false)
        lidClosed = false
        await waitForLid()
        observations.removeAll()
        onSessionChange = nil
    }

    // MARK: What the views say

    public var lidCovered: Bool { isEnabled && lid.ownsSession && lid.isEnabled }

    /// "Awake until 17:30", "Awake until turned off", "Sleeps as usual".
    public var title: String {
        guard isEnabled else { return "Sleeps as usual" }
        guard let deadline else { return "Awake until turned off" }
        return "Awake until \(Self.time(deadline, now: clock.now()))"
    }

    /// What the session means, under its title.
    public func caption(at now: Date) -> String {
        guard isEnabled else { return "Your Mac sleeps when idle. Turn this on to keep it awake." }
        let screen = keepScreenOn ? "The screen stays on." : "The screen can sleep."
        guard let deadline else { return screen }
        let left = Duration.seconds(max(60, deadline.timeIntervalSince(now)))
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, fractionalPart: .hide))
        return "\(left) left. \(screen)"
    }

    /// The menu bar item's tooltip and accessibility label.
    public func description(at now: Date) -> String {
        guard isEnabled else { return "Stay awake is off" }
        guard let deadline else { return "Stay awake is on until turned off" }
        return "Stay awake is on until \(Self.time(deadline, now: now))"
            + (StayAwakeFace.left(until: deadline, now: now).map { " · \($0) left" } ?? "")
    }

    /// "17:30", or "Tue 17:30" for a deadline after today.
    public static func time(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    public var now: Date { clock.now() }

    isolated deinit {
        timer?.cancel()
        lidTask?.cancel()
        hold?.release()
    }
}
