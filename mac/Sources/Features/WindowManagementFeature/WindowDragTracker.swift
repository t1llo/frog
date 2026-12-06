public import CoreGraphics
public import Foundation
public import FrogWindows

/// A window someone may be dragging, as WindowServer names it: its app and its window number.
public struct DragWindow: Hashable, Sendable {
    public var pid: pid_t
    public var number: UInt32
    public init(pid: pid_t, number: UInt32) { self.pid = pid; self.number = number }
}

/// What a `WindowDragTracker` asks of the system. Every closure runs on the main actor; the lookups hop off it
/// themselves. Tests pass fakes.
public struct WindowDragEnvironment {
    /// The window under a point and its frame, skipping Frog's own and full-screen windows.
    public var probe: @MainActor (CGPoint) async -> (DragWindow, CGRect)?
    /// One frame read.
    public var frame: @MainActor (DragWindow) async -> CGRect?
    /// Snaps the window on the display; the frame is where the window was when the drag began, which Restore
    /// returns to.
    public var apply: @MainActor (WindowAction, DragWindow, DisplayInfo, CGRect) async -> Void
    /// Gives the window its earlier size back, under the pointer.
    public var setFrame: @MainActor (CGRect, DragWindow) async -> Void
    /// A drag gave the window its earlier size back and snapped nowhere: Restore has nothing to return to.
    public var forget: @MainActor (DragWindow) async -> Void
    /// Shows where the window would go, or hides that.
    public var preview: @MainActor (CGRect?) -> Void
    public var displays: @MainActor () -> [DisplayInfo]
    /// Layout options for a snap: gaps and Stage Manager's room, without cycling.
    public var options: @MainActor () -> WindowLayoutOptions
    public var macOS: @MainActor () -> MacWindowManagerSettings
    /// Where Frog last put the window, and the size a drag away gives back, if any.
    public var lastMove: @MainActor (DragWindow) async -> (CGRect, CGSize?)?
    public var shouldIgnore: @MainActor (DragWindow) -> Bool
    public var restoreOnDrag: @MainActor () -> Bool
    public var dragToSnap: @MainActor () -> Bool
    /// The overlay's zones while the overlay is on; nil while it is off.
    public var zoneGrid: @MainActor () -> ZoneGrid?
    /// Whether Shift and Option are held now.
    public var modifiers: @MainActor () -> (shift: Bool, option: Bool)
    public var showZones: @MainActor (SnapZoneLayout?) -> Void
    public var now: @MainActor () -> TimeInterval

    public init(probe: @escaping @MainActor (CGPoint) async -> (DragWindow, CGRect)?,
                frame: @escaping @MainActor (DragWindow) async -> CGRect?,
                apply: @escaping @MainActor (WindowAction, DragWindow, DisplayInfo, CGRect) async -> Void,
                setFrame: @escaping @MainActor (CGRect, DragWindow) async -> Void,
                forget: @escaping @MainActor (DragWindow) async -> Void = { _ in },
                preview: @escaping @MainActor (CGRect?) -> Void = { _ in },
                displays: @escaping @MainActor () -> [DisplayInfo],
                options: @escaping @MainActor () -> WindowLayoutOptions = { .plain },
                macOS: @escaping @MainActor () -> MacWindowManagerSettings = { MacWindowManagerSettings(edgeTiling: false, topEdgeTiling: false) },
                lastMove: @escaping @MainActor (DragWindow) async -> (CGRect, CGSize?)? = { _ in nil },
                shouldIgnore: @escaping @MainActor (DragWindow) -> Bool = { _ in false },
                restoreOnDrag: @escaping @MainActor () -> Bool = { true },
                dragToSnap: @escaping @MainActor () -> Bool = { true },
                zoneGrid: @escaping @MainActor () -> ZoneGrid? = { nil },
                modifiers: @escaping @MainActor () -> (shift: Bool, option: Bool) = { (false, false) },
                showZones: @escaping @MainActor (SnapZoneLayout?) -> Void = { _ in },
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.probe = probe; self.frame = frame; self.apply = apply; self.setFrame = setFrame; self.forget = forget
        self.preview = preview; self.displays = displays; self.options = options; self.macOS = macOS
        self.lastMove = lastMove; self.shouldIgnore = shouldIgnore; self.restoreOnDrag = restoreOnDrag
        self.dragToSnap = dragToSnap; self.zoneGrid = zoneGrid; self.modifiers = modifiers; self.showZones = showZones
        self.now = now
    }
}

/// What the zone overlay shows on one display, in Accessibility's top-left-origin coordinates.
public struct SnapZoneLayout: Equatable, Sendable {
    public struct Zone: Equatable, Identifiable, Sendable {
        public var action: WindowAction
        public var frame: CGRect
        public var id: WindowAction { action }
    }

    /// The display the overlay covers.
    public var displayID: String
    /// Its visible frame.
    public var frame: CGRect
    public var zones: [Zone]
    public var highlight: WindowAction?

    /// The zones of `grid` over a display's usable area, the way a release there would use them.
    public init(display: DisplayInfo, grid: ZoneGrid, options: WindowLayoutOptions, highlight: WindowAction? = nil) {
        let area = options.usableArea(display.visibleFrame)
        displayID = display.id
        frame = display.visibleFrame
        zones = grid.rects(in: area, portrait: options.portraitThirds && area.height > area.width)
            .map { Zone(action: $0.0, frame: $0.1) }
        self.highlight = highlight
    }
}

/// Follows one mouse drag at a time and snaps the window it moves. Every click on the Mac reaches it, so a
/// mouse-down only records where and when. Once the pointer has moved 4 pt it looks up the window under the pointer
/// once, then reads its frame again, one read at a time and at most 10 times, until the window is seen moving with
/// the pointer. A drag that never moves a window (a text selection, a slider, a resize) is dropped. After that, drag
/// events only test the pointer against the zones. While the zone overlay is on, holding Shift during the drag shows
/// Frog's zones instead of the edges.
@MainActor
public final class WindowDragTracker {
    public static let dragThreshold: CGFloat = 4
    public static let readLimit = 10

    private let env: WindowDragEnvironment

    /// The release and Escape are wanted or no longer wanted; the monitor follows.
    public var onChange: (() -> Void)?

    public enum Phase: Sendable { case idle, pressed, probing, reading, confirmed, abandoned }
    public private(set) var phase = Phase.idle
    private var down: (point: CGPoint, time: TimeInterval)?
    private var latest: (point: CGPoint, time: TimeInterval) = (.zero, 0)
    /// Advanced by every press and release, so a late answer about an earlier drag is dropped.
    private var generation = 0
    public private(set) var window: DragWindow?
    /// The pointer positions while the window is looked up; its frame is read at one of them.
    private var probePath: [CGPoint] = []
    private var session: SnapDragSession?
    private var dragDisplays: [DisplayInfo] = []
    private var dragOptions = WindowLayoutOptions.plain
    private var reads = 0
    private var readInFlight = false
    private var previewShown = false
    private var dwell: (deadline: TimeInterval, task: Task<Void, Never>)?
    private var probeTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    /// The modifiers last given to the session, and the zones it shows.
    private var held = (shift: false, option: false)
    private var dragGrid: ZoneGrid?
    private var zoneLayout: SnapZoneLayout?

    public init(environment: WindowDragEnvironment) { env = environment }

    /// A drag is under way: its release decides what happens.
    public var wantsRelease: Bool { [.probing, .reading, .confirmed].contains(phase) }

    /// A window is being dragged and Escape would cancel its snap.
    public var wantsEscape: Bool { phase == .confirmed && session?.finished == false }

    /// Only records the point and time: no lookup.
    public func mouseDown(at point: CGPoint, time: TimeInterval) {
        if phase != .idle { reset() }
        generation += 1
        down = (point, time)
        phase = .pressed
    }

    public func dragged(to point: CGPoint, time: TimeInterval) {
        guard let down else { return }
        latest = (point, time)
        switch phase {
        case .pressed:
            let travel = hypot(point.x - down.point.x, point.y - down.point.y)
            guard travel > Self.dragThreshold else { return }
            phase = .probing
            startProbe(pointer: point, time: time, travel: travel)
            onChange?()
        case .probing:
            probePath.append(point)
            if probePath.count > 64 { probePath.removeFirst(probePath.count - 64) }
        case .reading:
            feed(frame: nil)
            if !readInFlight, reads < Self.readLimit, phase == .reading { startRead() }
        case .confirmed:
            feed(frame: nil)
        case .idle, .abandoned:
            break
        }
    }

    public func mouseUp(at point: CGPoint, time: TimeInterval) {
        guard down != nil else { return }
        if phase == .confirmed, let session, let window {
            if let candidate = session.end(at: point, time: time, displays: dragDisplays),
               let display = dragDisplays.first(where: { $0.id == candidate.displayID }) {
                let start = session.frameBeforeDrag
                enqueue { [env] in await env.apply(candidate.action, window, display, start) }
            } else if session.restored {
                enqueue { [env] in await env.forget(window) }
            }
        } else if phase == .reading, let session, let window {
            // Released before a read showed the window following, as after a quick throw to an edge: one read where
            // the window came to rest decides.
            let displays = dragDisplays
            enqueue { [env] in
                var session = session
                guard let read = await env.frame(window) else { return }
                switch session.release(at: point, time: time, windowFrame: read, displays: displays) {
                case .snap(let candidate)?:
                    guard let display = displays.first(where: { $0.id == candidate.displayID }) else { return }
                    await env.apply(candidate.action, window, display, session.frameBeforeDrag)
                case .restoreSize(let frame)?:
                    await env.setFrame(frame, window)
                    await env.forget(window)
                case nil:
                    break
                }
            }
        }
        reset()
    }

    /// Shift or Option went down or up. While the overlay is on and a window is being dragged, Shift shows its
    /// zones; macOS's tiling settings are read again each time they show.
    public func modifiersChanged(shift: Bool, option: Bool) {
        guard [.reading, .confirmed].contains(phase), var session, let grid = dragGrid,
              shift != held.shift || (shift && option != held.option) else { return }
        held = (shift, option)
        // Only the overlay reads macOS's settings, and it shows only while Shift is down.
        let macOS = shift ? env.macOS() : MacWindowManagerSettings(edgeTiling: false, topEdgeTiling: false, optionAccelerator: false)
        let effects = session.shiftChanged(shift, pointer: latest.point, time: latest.time, displays: dragDisplays, grid: grid,
                                           options: dragOptions, macOS: macOS, optionDown: option)
        self.session = session
        handle(effects)
        scheduleDwell()
    }

    /// Escape during a window drag: no snap at the release. The drag itself goes on.
    public func escape() {
        guard phase == .confirmed, var session else { return }
        handle(session.cancel())
        self.session = session
        cancelDwell()
        onChange?()
    }

    /// Forgets the drag in progress and hides its preview. Queued moves still run.
    public func reset() {
        let wanted = wantsRelease || wantsEscape
        generation += 1
        phase = .idle
        down = nil
        window = nil
        probePath = []
        session = nil
        reads = 0
        readInFlight = false
        held = (false, false)
        dragGrid = nil
        probeTask?.cancel(); probeTask = nil
        readTask?.cancel(); readTask = nil
        cancelDwell()
        if previewShown { previewShown = false; env.preview(nil) }
        if zoneLayout != nil { zoneLayout = nil; env.showZones(nil) }
        if wanted { onChange?() }
    }

    /// Waits until no lookup, read or write of this tracker runs. For tests.
    public func settle() async {
        var finished: [Task<Void, Never>] = []
        while true {
            let running = [probeTask, readTask, writeTask, dwell?.task].compactMap { $0 }.filter { !finished.contains($0) }
            if running.isEmpty { return }
            for task in running { await task.value }
            finished += running
        }
    }

    // MARK: Steps

    /// Looks up the window under the pointer: a dragged window moves with the pointer, so the point it was grabbed at
    /// stays under it while the mouse-down point is left behind. Where no window is, it looks where the button went
    /// down: a window at the top of the screen, held near its top and dragged up, stays below the menu bar while the
    /// pointer goes on into it.
    private func startProbe(pointer: CGPoint, time: TimeInterval, travel: CGFloat) {
        let generation = generation
        let pressed = down?.point
        probePath = []
        probeTask = Task { [weak self, env] in
            var result = await env.probe(pointer)
            var pinned = false
            if result == nil, let pressed {
                result = await env.probe(pressed)
                pinned = result != nil
            }
            guard let self, self.generation == generation, self.phase == .probing else { return }
            guard let (window, frame) = result, !env.shouldIgnore(window) else { self.abandon(); return }
            // Where Frog last put the window: Restore returns from a snap to the frame before that, and a drag away
            // gives the size back.
            let move = await env.lastMove(window)
            guard self.generation == generation, self.phase == .probing, let down = self.down?.point else { return }
            // The window was read at one of the positions the pointer passed meanwhile; found at the mouse-down
            // point, it may still sit where the press left it.
            let readAt = self.probePath + (pinned ? [down] : [])
            let farthest = readAt.map { hypot($0.x - down.x, $0.y - down.y) }.max() ?? 0
            self.window = window
            self.dragDisplays = env.displays()
            self.dragOptions = env.options()
            self.dragGrid = env.zoneGrid()
            // macOS tiles at the edges, or fills the screen from the menu bar, by itself.
            let macOS = env.macOS()
            self.session = SnapDragSession(window: frame, pointer: pointer, time: time, lastMove: move?.0, sizeBeforeMove: move?.1,
                                           restoreOnDrag: env.restoreOnDrag(),
                                           edgesPaused: !env.dragToSnap() || macOS.edgeTiling,
                                           topEdgePaused: macOS.topEdgeTiling, travel: max(travel, farthest), readAt: readAt,
                                           mouseDown: down)
            self.phase = .reading
            self.probeTask = nil
            // Shift held from before the drag shows the zones once the window follows.
            let held = env.modifiers()
            self.modifiersChanged(shift: held.shift, option: held.option)
        }
    }

    private func startRead() {
        guard let window else { return }
        reads += 1
        readInFlight = true
        let generation = generation
        readTask = Task { [weak self, env] in
            let read = await env.frame(window)
            guard let self, self.generation == generation else { return }
            self.readInFlight = false
            self.readTask = nil
            guard self.phase == .reading else { return }
            self.feed(frame: read)
            if self.phase == .reading, self.reads >= Self.readLimit { self.abandon() }
        }
    }

    /// Hands the latest pointer, and a frame when one was read, to the session.
    private func feed(frame: CGRect?) {
        guard var session else { return }
        let effects = session.move(to: latest.point, time: latest.time, windowFrame: frame, displays: dragDisplays)
        self.session = session
        if session.finished, !session.confirmed { abandon(); return }
        handle(effects)
        scheduleDwell()
    }

    private func handle(_ effects: [SnapDragSession.Effect]) {
        for effect in effects {
            switch effect {
            case .confirmDrag:
                phase = .confirmed
                onChange?()
            case .showPreview(let candidate):
                guard let session, let display = dragDisplays.first(where: { $0.id == candidate.displayID }),
                      let target = WindowGeometry.target(candidate.action, window: session.startFrame, displays: [display.visibleFrame],
                                                         options: dragOptions) else { continue }
                previewShown = true
                env.preview(target)
            case .hidePreview:
                previewShown = false
                env.preview(nil)
            case .restoreSize(let frame):
                guard let window else { continue }
                enqueue { [env] in await env.setFrame(frame, window) }
            case .showOverlay(let displayID):
                guard let grid = dragGrid, let display = dragDisplays.first(where: { $0.id == displayID }) else { continue }
                zoneLayout = SnapZoneLayout(display: display, grid: grid, options: dragOptions)
                env.showZones(zoneLayout)
            case .highlight(let action):
                guard var layout = zoneLayout else { continue }
                layout.highlight = action
                zoneLayout = layout
                env.showZones(layout)
            case .hideOverlay:
                zoneLayout = nil
                env.showZones(nil)
            }
        }
    }

    /// Runs `work` after the writes queued before it, so the window takes its frames in order.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = writeTask
        writeTask = Task {
            await previous?.value
            await work()
        }
    }

    /// A pointer resting on a shared edge sends no events, so the preview shows after the wait.
    private func scheduleDwell() {
        guard let deadline = session?.dwellDeadline else { cancelDwell(); return }
        guard dwell?.deadline != deadline else { return }
        cancelDwell()
        let generation = generation
        let wait = max(0, deadline - env.now())
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait) + .milliseconds(1))
            guard let self, !Task.isCancelled, self.generation == generation, self.phase == .confirmed else { return }
            self.dwell = nil
            self.latest.time = max(self.latest.time, self.env.now())
            self.feed(frame: nil)
        }
        dwell = (deadline, task)
    }

    private func cancelDwell() {
        dwell?.task.cancel()
        dwell = nil
    }

    private func abandon() {
        phase = .abandoned
        cancelDwell()
        if previewShown { previewShown = false; env.preview(nil) }
        if zoneLayout != nil { zoneLayout = nil; env.showZones(nil) }
        onChange?()
    }
}
