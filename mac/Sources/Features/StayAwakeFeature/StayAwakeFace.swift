public import Foundation
import SwiftUI

/// What the menu bar cup shows: a steaming cup alone, inside a ring that drains as a timed session runs out, or
/// beside the time left; the plain outline cup while no session runs.
public struct StayAwakeFace: Equatable, Sendable {
    public let style: MenuBarStyle
    public let on: Bool
    /// What is left of a timed session, 0 to 1 in steps of 2%; 1 for one without an end.
    public let remaining: Double
    /// "3h 42m", "42m"; nil for a session without an end or a style without text.
    public let text: String?

    public init(style: MenuBarStyle, on: Bool, startedAt: Date?, deadline: Date?, now: Date) {
        self.style = style
        self.on = on
        if on, let deadline {
            let left = max(0, deadline.timeIntervalSince(now))
            let duration = startedAt.map { deadline.timeIntervalSince($0) } ?? left
            let total = max(duration, left, 1)
            remaining = (left / total * 50).rounded(.up) / 50
        } else {
            remaining = 1
        }
        text = on && style == .time ? deadline.flatMap { Self.left(until: $0, now: now) } : nil
    }

    /// "3h 42m" or "42m" until `deadline`, at least "1m"; nil once it has passed.
    public static func left(until deadline: Date, now: Date) -> String? {
        let minutes = Int((deadline.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    /// How often the face can change: every 20 s while a timed session runs, otherwise never by itself.
    public var refreshInterval: TimeInterval? { on && style != .icon ? 20 : nil }
}

/// The cup drawn for the menu bar, in the menu bar's own colour.
struct StayAwakeIcon: View {
    let face: StayAwakeFace

    var body: some View {
        HStack(spacing: 3) {
            symbol
            if let text = face.text {
                Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit()).fixedSize()
            }
        }
        .frame(height: 22)
    }

    @ViewBuilder private var symbol: some View {
        if !face.on {
            Image(systemName: "cup.and.saucer")
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 18, height: 22)
        } else if face.style == .ring {
            ZStack {
                Circle().stroke(.primary.opacity(0.20), lineWidth: 1.4)
                // Clockwise from twelve o'clock; what has run out is the gap behind it.
                Circle().trim(from: 0, to: face.remaining)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(face.remaining > 0 ? 1 : 0)
                // Inside the ring the steam would blur into the cup at this size, so the ring holds the plain cup.
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 7.75, weight: .semibold))
                    .offset(y: 0.5)
            }
            .frame(width: 19.5, height: 19.5)
            .frame(width: 21, height: 22)
        } else {
            Image(systemName: "cup.and.heat.waves.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 18, height: 22)
        }
    }
}

/// The menu bar item's label: the face for now, redrawn only as often as it can change.
struct StayAwakeMenuBarLabel: View {
    let model: StayAwakeModel
    let style: MenuBarStyle

    var body: some View {
        let probe = StayAwakeFace(style: style, on: model.isEnabled, startedAt: model.startedAt, deadline: model.deadline,
                                  now: model.now)
        Group {
            if let interval = probe.refreshInterval, model.deadline != nil {
                TimelineView(.periodic(from: .now, by: interval)) { _ in
                    face(StayAwakeFace(style: style, on: model.isEnabled, startedAt: model.startedAt,
                                       deadline: model.deadline, now: model.now))
                }
            } else {
                face(probe)
            }
        }
    }

    private func face(_ face: StayAwakeFace) -> some View {
        let description = model.description(at: model.now)
        return StayAwakeIcon(face: face)
            .foregroundStyle(.primary)
            .help(description)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(description)
    }
}
