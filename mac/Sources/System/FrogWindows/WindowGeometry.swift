public import CoreGraphics
import Foundation

/// Layout math. Pure: every rectangle is in Accessibility's global coordinates (origin top left of the primary
/// display), and displays are their visible frames in `DisplayInfo.ordered` order.
public enum WindowGeometry {
    /// The display that holds most of the window, else the nearest one.
    public static func displayIndex(for window: CGRect, displays: [CGRect]) -> Int? {
        displays.indices.max { left, right in
            func score(_ index: Int) -> Double {
                let overlap = window.intersection(displays[index])
                if !overlap.isNull { return Double(overlap.width * overlap.height) }
                return -hypot(Double(window.midX - displays[index].midX), Double(window.midY - displays[index].midY))
            }
            return score(left) < score(right)
        }
    }

    /// The frame an action gives a window, inside the usable area of the display that holds most of it. `step` picks
    /// the size of a cycled half from `WindowSizeCycle.fractions`. Nil for actions that are not a frame (minimize,
    /// restore, full screen) or when there is no display.
    public static func target(_ action: WindowAction, window: CGRect, displays: [CGRect],
                              options: WindowLayoutOptions = .plain, step: Int = 0) -> CGRect? {
        guard let index = displayIndex(for: window, displays: displays) else { return nil }
        let area = options.usableArea(displays[index])
        let halfWidth = area.width / 2, halfHeight = area.height / 2
        let share = WindowSizeCycle.fractions[min(max(0, step), WindowSizeCycle.fractions.count - 1)]
        let tile: CGRect
        switch action {
        case .leftHalf: tile = CGRect(x: area.minX, y: area.minY, width: area.width * share, height: area.height)
        case .rightHalf: tile = CGRect(x: area.minX + area.width * (1 - share), y: area.minY, width: area.width * share, height: area.height)
        case .topHalf: tile = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height * share)
        case .bottomHalf: tile = CGRect(x: area.minX, y: area.minY + area.height * (1 - share), width: area.width, height: area.height * share)
        case .topLeft: tile = CGRect(x: area.minX, y: area.minY, width: halfWidth, height: halfHeight)
        case .topRight: tile = CGRect(x: area.midX, y: area.minY, width: halfWidth, height: halfHeight)
        case .bottomLeft: tile = CGRect(x: area.minX, y: area.midY, width: halfWidth, height: halfHeight)
        case .bottomRight: tile = CGRect(x: area.midX, y: area.midY, width: halfWidth, height: halfHeight)
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds:
            let offset: CGFloat = action == .rightThird ? 2 : (action == .centerThird || action == .rightTwoThirds ? 1 : 0)
            let span: CGFloat = (action == .leftTwoThirds || action == .rightTwoThirds) ? 2 : 1
            // On a display taller than wide, left becomes top and right becomes bottom.
            if options.portraitThirds && area.height > area.width {
                let third = area.height / 3
                tile = CGRect(x: area.minX, y: area.minY + offset * third, width: area.width, height: third * span)
            } else {
                let third = area.width / 3
                tile = CGRect(x: area.minX + offset * third, y: area.minY, width: third * span, height: area.height)
            }
        case .centeredSmall, .centeredMedium, .centeredLarge:
            let fraction: CGFloat = action == .centeredSmall ? 0.5 : (action == .centeredMedium ? 0.7 : 0.9)
            let width = area.width * fraction, height = area.height * fraction
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        case .maximize: tile = area
        case .center:
            let size = CGSize(width: min(window.width, area.width), height: min(window.height, area.height))
            return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        case .nextDisplay, .previousDisplay:
            guard displays.count > 1 else { return window }
            let next = options.usableArea(displays[(index + (action == .nextDisplay ? 1 : displays.count - 1)) % displays.count])
            // Keeps the window's relative place, shrunk to fit.
            let width = min(window.width, next.width), height = min(window.height, next.height)
            let x = max(0, min(1, (window.minX - area.minX) / max(1, area.width - window.width)))
            let y = max(0, min(1, (window.minY - area.minY) / max(1, area.height - window.height)))
            return CGRect(x: next.minX + x * (next.width - width), y: next.minY + y * (next.height - height), width: width, height: height)
        case .minimize, .restore, .toggleFullScreen: return nil
        }
        return options.spaced(tile, in: area)
    }

    /// Where an action asked a window to go and where its app put it. Targets such as a third of a display are
    /// fractions of a point, and apps round sizes or keep to a minimum, a maximum or a character grid, so the two
    /// differ.
    public struct Move: Equatable, Sendable {
        public var target: CGRect
        public var applied: CGRect
        public init(target: CGRect, applied: CGRect) { self.target = target; self.applied = applied }

        /// The same place is asked for again while the window still sits where it was put, as when a shortcut is
        /// pressed twice. That is the same move, not a new one.
        public func isRepeated(by target: CGRect, from current: CGRect) -> Bool {
            WindowGeometry.close(target, self.target) && WindowGeometry.close(current, applied)
        }
    }

    /// Within one point on every edge.
    public static func close(_ left: CGRect, _ right: CGRect) -> Bool {
        abs(left.minX - right.minX) <= 1 && abs(left.minY - right.minY) <= 1
            && abs(left.width - right.width) <= 1 && abs(left.height - right.height) <= 1
    }

    /// A Cocoa rectangle (origin bottom left of the primary display) in Accessibility coordinates, given the top
    /// edge (`maxY`) of the primary display's Cocoa frame. The same formula converts back.
    public static func accessibilityRect(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Where recently moved windows were before Frog moved them, for Restore. In memory only and bounded, most recently
/// moved last. Keyed by `WindowID`, so a window keeps its history when its title changes.
public struct WindowFrameHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let window: WindowID
        /// The frame Restore returns to.
        public let frame: CGRect
        /// The move that left `frame` behind.
        public let move: WindowGeometry.Move
        /// The action that made that move, nil when it is not known (a drag, a `setFrame`).
        public var action: WindowAction?
        /// The size a cycled half reached, an index into `WindowSizeCycle.fractions`.
        public var step = 0
    }

    public let limit: Int
    public private(set) var entries: [Entry] = []

    public init(limit: Int = 50) { self.limit = limit }

    public func entry(for window: WindowID) -> Entry? { entries.last { $0.window == window } }

    /// Replaces what was kept for the window and makes it the most recent.
    public mutating func record(_ window: WindowID, before frame: CGRect, move: WindowGeometry.Move,
                                action: WindowAction? = nil, step: Int = 0) {
        remove(window)
        entries.append(Entry(window: window, frame: frame, move: move, action: action, step: step))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    public mutating func remove(_ window: WindowID) { entries.removeAll { $0.window == window } }
}

/// What a layout does to a window, decided from where it is and what Frog did to it last. Pure, so the rules for
/// Restore and cycling halves are tested without windows.
public enum WindowLayoutPlan {
    public struct Plan: Equatable, Sendable {
        /// Where the window goes.
        public var target: CGRect
        /// What Restore returns to once this move is made.
        public var before: CGRect
        /// The size a cycled half reaches.
        public var step: Int
    }

    /// The plan for `action` on a window at `current`, or nil when it stays where it is.
    /// `start`, for a snap, is where the window was when the drag began: Restore returns there.
    public static func plan(_ action: WindowAction, current: CGRect, start: CGRect? = nil, displays: [CGRect],
                            options: WindowLayoutOptions, saved: WindowFrameHistory.Entry?) throws(WindowError) -> Plan? {
        guard !displays.isEmpty else { throw .noFrame }
        let start = start ?? current
        var before = start
        var step = 0
        let target: CGRect
        if action == .restore {
            guard let saved else { throw .noPreviousFrame }
            // Keep a restored window reachable after a display was disconnected.
            if displays.contains(where: { $0.intersects(saved.frame) }) { target = saved.frame }
            else { target = WindowGeometry.target(.center, window: saved.frame, displays: displays, options: options) ?? current }
            // After Restore the window is back at that frame, so the next layout leaves it behind.
            before = current
        } else {
            // A window still where Frog last put it keeps what Restore returns to, so after Left half then Right
            // half, or the same shortcut twice, Restore returns to the frame from before the first.
            if let saved, saved.action != .restore, WindowGeometry.close(start, saved.move.applied) { before = saved.frame }
            // A half pressed again on a window still where the last press put it takes the next size.
            if options.cycleSizes, WindowSizeCycle.cycles(action), let saved, saved.action == action,
               let last = WindowGeometry.target(action, window: current, displays: displays, options: options, step: saved.step),
               saved.move.isRepeated(by: last, from: current) {
                step = WindowSizeCycle.next(after: saved.step)
            }
            guard let proposed = WindowGeometry.target(action, window: current, displays: displays, options: options, step: step)
            else { return nil }
            target = proposed
        }
        guard target != current else { return nil }
        return Plan(target: target, before: before, step: step)
    }
}
