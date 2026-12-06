public import AppKit
import FrogAccessibility

/// One menu bar item of another app, as Accessibility reports it. Only for the page's picture of the bar.
public struct MenuBarEntry: Sendable, Equatable, Identifiable {
    public var id: String
    public var pid: pid_t
    public var bundleID: String?
    public var appName: String
    /// What the item says about itself (its description or title), for the picture's accessibility label.
    public var label: String?
    /// The item's identifier; Apple's own items say which they are ("com.apple.menuextra.clock").
    public var identifier: String?
    /// Only `minX`, `maxX` and `width` count: horizontal positions are the same in every coordinate system macOS uses.
    public var frame: CGRect

    public init(id: String, pid: pid_t, bundleID: String? = nil, appName: String, label: String? = nil,
                identifier: String? = nil, frame: CGRect) {
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.appName = appName; self.label = label
        self.identifier = identifier; self.frame = frame
    }

    public var isClock: Bool { identifier == "com.apple.menuextra.clock" }
}

/// Where an item is: left of the double divider, left of the divider, or in sight.
public enum PreviewSection: String, Sendable, CaseIterable {
    case alwaysHidden, hidden, shown
}

/// One thing drawn in the picture of the bar, left to right.
public enum PreviewElement: Sendable, Equatable {
    case entry(MenuBarEntry, PreviewSection)
    /// One of Frog's own items that isn't a helper (Frog's menu, a meter), drawn from its window.
    case frogItem(index: Int, PreviewSection)
    case doubleDivider
    case divider
    case arrow

    public var section: PreviewSection? {
        switch self {
        case .entry(_, let section), .frogItem(_, let section): section
        default: nil
        }
    }
}

public enum MenuBarArrangement {
    /// Puts the items and Frog's helpers in the order the bar shows them, each item in its section. An item left of
    /// the double divider is always hidden; left of the divider, hidden; anything else is in sight. While the divider is
    /// inflated its mark is at its trailing edge, so that edge is where it stands.
    ///
    /// - Parameters:
    ///   - entries: other apps' items, with their frames.
    ///   - frogItems: frames of Frog's own non-helper items, by index.
    ///   - arrow, divider, permanent: the helpers' window frames; nil when they're not in the bar.
    public static func elements(entries: [MenuBarEntry], frogItems: [CGRect] = [], arrow: CGRect?, divider: CGRect?,
                                permanent: CGRect?) -> [PreviewElement] {
        func section(_ frame: CGRect) -> PreviewSection {
            let x = frame.midX
            if let permanent, x < marker(permanent) { return .alwaysHidden }
            if let divider, x < marker(divider) { return .hidden }
            return .shown
        }
        // An inflated spacer draws its mark at its trailing edge.
        func marker(_ frame: CGRect) -> CGFloat { frame.width > 100 ? frame.maxX - 10 : frame.midX }
        var placed: [(x: CGFloat, element: PreviewElement)] = []
        for entry in entries where entry.frame.width > 0 {
            placed.append((entry.frame.midX, .entry(entry, section(entry.frame))))
        }
        for (index, frame) in frogItems.enumerated() where frame.width > 0 {
            placed.append((frame.midX, .frogItem(index: index, section(frame))))
        }
        if let permanent { placed.append((marker(permanent), .doubleDivider)) }
        if let divider { placed.append((marker(divider), .divider)) }
        if let arrow { placed.append((arrow.midX, .arrow)) }
        // A stable order for items reported at one place (all hidden items may sit at one off-screen spot).
        return placed.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map(\.element.element)
    }

    /// A picture for when Accessibility can't read the bar: the old page's sample icons in their sections.
    public static func sample(alwaysHidden: Bool) -> [PreviewElement] {
        func entry(_ name: String, _ section: PreviewSection) -> PreviewElement {
            .entry(MenuBarEntry(id: "sample.\(name)", pid: 0, appName: name, identifier: "sample.\(name)", frame: .zero), section)
        }
        var elements: [PreviewElement] = []
        if alwaysHidden { elements += [entry("ellipsis", .alwaysHidden), .doubleDivider] }
        elements += [entry("cloud", .hidden), entry("externaldrive", .hidden), entry("headphones", .hidden), .divider,
                     entry("frog", .shown), .arrow, entry("wifi", .shown), entry("battery.100percent", .shown),
                     .entry(MenuBarEntry(id: "sample.clock", pid: 0, appName: "Clock", identifier: "com.apple.menuextra.clock",
                                         frame: .zero), .shown)]
        return elements
    }
}

/// Packs the picture's items against the trailing edge, as the menu bar packs its own: the last item ends at the right
/// edge, each one sits `spacing` left of the next, and what would run into the leading reserve (the Apple menu) is left
/// out, as the bar leaves out what the app's menus cover.
public enum PreviewLayout {
    public struct Placement: Equatable, Sendable {
        /// Leading x of each item that fits, nil for one left out.
        public var origins: [CGFloat?]
        public var omitted: Int { origins.filter { $0 == nil }.count }
    }

    public static func pack(widths: [CGFloat], available: CGFloat, spacing: CGFloat, leadingReserve: CGFloat) -> Placement {
        var origins = [CGFloat?](repeating: nil, count: widths.count)
        var trailing = available
        var full = false
        for index in widths.indices.reversed() {
            let width = max(0, widths[index])
            let origin = trailing - width
            if full || origin < leadingReserve { full = true; continue }
            origins[index] = origin
            trailing = origin - spacing
        }
        return Placement(origins: origins)
    }

    /// The centre of each section's run of items that fit, for the names under them.
    public static func sectionCentres(sections: [PreviewSection?], widths: [CGFloat], placement: Placement)
        -> [PreviewSection: CGFloat] {
        var spans: [PreviewSection: (CGFloat, CGFloat)] = [:]
        for index in sections.indices {
            guard let section = sections[index], let origin = placement.origins[index] else { continue }
            let end = origin + widths[index]
            let span = spans[section].map { (min($0.0, origin), max($0.1, end)) } ?? (origin, end)
            spans[section] = span
        }
        return spans.mapValues { ($0.0 + $0.1) / 2 }
    }
}

/// Reads other apps' menu bar items through Accessibility, off the main actor and bounded by the service's timeouts.
/// An app that doesn't answer is left out; the scan never waits on it for long.
struct MenuBarScanner: Sendable {
    let accessibility: any AccessibilityService

    struct App: Sendable {
        var pid: pid_t
        var bundleID: String?
        var name: String
    }

    func scan(_ apps: [App], deadline: Duration = .seconds(2)) async -> [MenuBarEntry] {
        guard accessibility.isTrusted else { return [] }
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: deadline)
        var entries: [MenuBarEntry] = []
        // Answering apps first; one that timed out lately is skipped by the service anyway.
        for app in apps.sorted(by: { !accessibility.isUnresponsive($0.pid) && accessibility.isUnresponsive($1.pid) }) {
            guard !Task.isCancelled, clock.now < end else { break }
            entries += await items(of: app)
        }
        return entries
    }

    private func items(of app: App) async -> [MenuBarEntry] {
        let ax = accessibility
        do throws(AccessibilityError) {
            guard let bar = try await ax.value(.element("AXExtrasMenuBar"), of: ax.application(app.pid)),
                  let children = try await ax.value(.children, of: bar) else { return [] }
            var result: [MenuBarEntry] = []
            for (index, child) in children.enumerated() {
                guard let position = try await ax.value(.position, of: child),
                      let size = try await ax.value(.size, of: child), size.width > 0 else { continue }
                let identifier = try? await ax.value(.identifier, of: child)
                let description = try? await ax.value(.string(kAXDescriptionAttribute), of: child)
                let title = try? await ax.value(.title, of: child)
                let label = [description, title].compactMap { $0 ?? nil }.first { !$0.isEmpty }
                result.append(MenuBarEntry(id: "\(app.pid).\(index)", pid: app.pid,
                                           bundleID: app.bundleID, appName: app.name, label: label,
                                           identifier: identifier ?? nil,
                                           frame: CGRect(origin: position, size: size)))
            }
            return result
        } catch {
            return []
        }
    }
}
