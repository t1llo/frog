// The menu bar item's live readout: "5h 37%  7d 81%" with tiny tracks, the period's API estimate without a plan
// reading, or "A 37%  B 81%" while each Claude account is shown.
import AppKit
import FrogKit
import SwiftUI

/// Everything the readout draws. Two equal faces draw the same image.
struct UsageReadoutFace: Equatable, Sendable {
    let provider: String
    let labels: [String]
    let values: [String]
    /// How full each plan window's track is, 0 to 1; none for the estimate. A window without a reading has a NaN
    /// percentage, which never equals itself, so it is kept as 0 here.
    let fractions: [Double]
    let dimmed: Bool
    /// One per entry while each Claude account is shown: a stale account recedes on its own.
    let dimmedEntries: [Bool]
    var style: UsageMenuBarStyle = .numbers
    var palette: UsageMenuBarPalette = .clean
    /// Whether the menu bar is dark; only a coloured design depends on it.
    var dark = false

    static let maximumAccounts = 3

    /// The limits as a shared meter, for every design but numbers. Without a plan reading (a name or an estimate)
    /// the readout stays text.
    var meter: UsageMenuBarMeterFace? {
        guard style != .numbers, !fractions.isEmpty else { return nil }
        let rows = labels.indices.map { index in
            UsageMenuBarMeterRow(label: labels[index], fraction: values[index] == "—" ? nil : fractions[index],
                                 value: values[index], dimmed: dimmedEntries.indices.contains(index) && dimmedEntries[index])
        }
        return UsageMenuBarMeterFace(rows: rows, style: style, palette: palette, dimmed: dimmed, dark: dark)
    }

    init(provider: String, windows: [UsageWindow], estimate: (range: String, value: String)? = nil, dimmed: Bool = false) {
        let windows = Array(windows.prefix(2))
        self.provider = provider
        labels = windows.isEmpty ? [estimate?.range].compactMap { $0 } : windows.map(\.shortTitle)
        values = windows.isEmpty ? [estimate?.value].compactMap { $0 } : windows.map(\.usedText)
        fractions = windows.map(\.fraction)
        self.dimmed = dimmed
        dimmedEntries = []
    }

    /// `A 37%  B 81%`: one entry per included account, for its session or its week (`window` is "session" or
    /// "week"); at most three. An Ultra account has no session, so it shows its week.
    init(accounts: [UsageAccountSummary], window: String) {
        let accounts = Array(accounts.filter(\.included).prefix(Self.maximumAccounts))
        let id = Self.windowID(window)
        let windows = accounts.map { account in
            let shown = claudePlanHasSession(account.plan) ? id : Self.windowID("week")
            return account.windows.first { $0.id == shown }
        }
        provider = Provider.claude.rawValue
        labels = accounts.map(\.shortLabel)
        values = windows.map { $0?.usedText ?? "—" }
        fractions = windows.map { $0?.fraction ?? 0 }
        dimmed = false
        dimmedEntries = accounts.map(\.stale)
    }

    /// The account window the menu bar shows: "session" or "week".
    static func windowID(_ choice: String) -> String { choice == "week" ? "seven_day" : "five_hour" }
}

enum UsageReadout {
    /// Each Claude account side by side or combined when Frog shows several; otherwise the one account or provider.
    @MainActor static func readout(_ model: LLMUsageModel, dark: Bool = false, now: Date = UsageClock.now) -> (face: UsageReadoutFace, description: String) {
        var (face, description) = rawReadout(model, now: now)
        face.style = UsageMenuBarStyle(choice: model.preferences.menuBarStyle)
        face.palette = UsageMenuBarPalette(choice: model.preferences.menuBarPalette)
        // A clean design is a template, which macOS tints; only colours depend on the menu bar.
        face.dark = face.palette != .clean && dark
        return (face, description)
    }

    @MainActor private static func rawReadout(_ model: LLMUsageModel, now: Date) -> (face: UsageReadoutFace, description: String) {
        let provider = model.preferences.provider
        let accounts = model.shownAccounts(now: now)
        if !accounts.isEmpty {
            let preferences = model.preferences
            guard preferences.claudeAccountsView == "combined" else {
                return (UsageReadoutFace(accounts: accounts, window: preferences.claudeAccountsMenuBar), description(accounts: accounts, now: now))
            }
            let combined = model.combinedWindows(now: now)
            let counted = combined.prefix(2)
            return (UsageReadoutFace(provider: provider, windows: counted.map(\.window), dimmed: counted.contains { !$0.missing.isEmpty }),
                    description(accounts: accounts, combined: combined, now: now))
        }
        let windows = model.windows(provider: provider, now: now)
        // Without a plan reading the item still says something: the period's API estimate.
        let estimate = windows.isEmpty ? model.estimate(provider: provider) : nil
        let face = UsageReadoutFace(provider: provider, windows: windows, estimate: estimate, dimmed: model.planWarning(provider: provider) != nil)
        let description = [description(provider: provider, windows: windows, estimate: estimate, now: now),
                           model.planName(provider: provider).map { "\($0) plan" },
                           model.status(provider: provider)].compactMap { $0 }.joined(separator: "\n")
        return (face, description)
    }

    static func description(provider: String, windows: [UsageWindow], estimate: (range: String, value: String)?, now: Date) -> String {
        (["LLM usage · \(provider)"] + windows.map {
            !$0.percentage.isFinite ? "\($0.title): no reading since it renewed"
                : "\($0.title): \($0.usedText) used" + ($0.resetText(now: now).map { " · resets \($0)" } ?? "")
        } + (windows.isEmpty ? [estimate.map { "API estimate, last \($0.range): \($0.value)" }].compactMap { $0 } : [])).joined(separator: "\n")
    }

    /// One line per account and window, such as "B · Session 81% used · resets 17:10 · Claude app, 2 min ago".
    /// Combined values come first. Never an e-mail address: the summaries carry none.
    static func description(accounts: [UsageAccountSummary], combined: [ClaudeAccountsCombination.Combined]? = nil, now: Date) -> String {
        let accounts = accounts.filter(\.included)
        var lines: [String]
        if let combined {
            lines = [accounts.map(\.label).joined(separator: " + ") + " combined"]
            lines += combined.map { entry in
                let window = entry.window
                guard window.percentage.isFinite else { return "\(window.title): no current reading" }
                return "\(window.title): \(window.usedText) used" + (entry.breakdown.isEmpty ? "" : " · \(entry.breakdown)")
                    + (entry.missing.isEmpty ? "" : " · \(entry.missing.joined(separator: ", ")): no current reading")
            }
            if let basis = combined.first?.basisDescription { lines.append(basis) }
        } else {
            lines = ["LLM usage · Claude"]
        }
        for account in accounts {
            let origin = [account.readingSource, account.age.map { usageAge($0, now: now) }].compactMap { $0 }.joined(separator: ", ")
            let suffix = origin.isEmpty ? "" : " · \(origin)"
            guard !account.windows.isEmpty else { lines.append("\(account.label) · no current reading"); continue }
            for window in account.windows {
                let reading = window.percentage.isFinite
                    ? "\(window.title) \(window.usedText) used" + (window.resetText(now: now).map { " · resets \($0)" } ?? "")
                    : "\(window.title): no reading since it renewed"
                lines.append("\(account.label) · \(reading)\(suffix)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Drawing

    static let height: CGFloat = 22

    /// A template image when clean, or tinted for the menu bar's appearance when coloured.
    static func image(_ face: UsageReadoutFace) -> NSImage {
        if let meter = face.meter { return UsageMenuBarMeter.image(meter) }
        let ink = UsageMenuBarMeter.Ink(palette: face.palette, dark: face.dark)
        let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let (labels, values, fractions) = (face.labels, face.values, face.fractions)
        let widths = zip(labels, values).map { width($0, font: labelFont) + 4 + width($1, font: valueFont) }
        let total = ceil(widths.isEmpty ? width(face.provider, font: valueFont) : widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * 10)
        // A reading that could not be refreshed stays readable but recedes.
        let strength = face.dimmed ? 0.55 : 1
        let image = NSImage(size: NSSize(width: max(1, total), height: height), flipped: false) { _ in
            if widths.isEmpty {
                draw(face.provider, at: NSPoint(x: 0, y: 4), font: valueFont, color: ink.text(1))
                return true
            }
            var x: CGFloat = 0
            for index in widths.indices {
                let strength = face.dimmedEntries.indices.contains(index) && face.dimmedEntries[index] ? strength * 0.55 : strength
                draw(labels[index], at: NSPoint(x: x, y: fractions.isEmpty ? 6 : 7), font: labelFont, color: ink.text(0.7 * strength))
                draw(values[index], at: NSPoint(x: x + width(labels[index], font: labelFont) + 4, y: fractions.isEmpty ? 4 : 5),
                     font: valueFont, color: ink.text(strength))
                if fractions.indices.contains(index) {
                    ink.track(face.palette == .clean ? 1 : strength).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: 2, width: widths[index], height: 2), xRadius: 1, yRadius: 1).fill()
                    let fraction = fractions[index]
                    if fraction > 0 {
                        ink.fill(fraction: fraction, position: fraction, strength: face.palette == .clean ? 0.85 / 0.88 * strength : strength).setFill()
                        NSBezierPath(roundedRect: NSRect(x: x, y: 2, width: max(2, widths[index] * fraction), height: 2), xRadius: 1, yRadius: 1).fill()
                    }
                }
                x += widths[index] + 10
            }
            return true
        }
        image.isTemplate = face.palette == .clean
        return image
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
    private static func draw(_ text: String, at point: NSPoint, font: NSFont, color: NSColor) {
        (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }
}

/// The label in the menu bar. It reads the model, so it redraws when a reading changes, and every 15 seconds so a
/// window that renewed without a new reading leaves the readout.
struct UsageMenuBarLabel: View {
    let model: LLMUsageModel
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            let readout = UsageReadout.readout(model, dark: colorScheme == .dark)
            UsageReadoutImage(face: readout.face)
                .help(readout.description)
                .accessibilityLabel(readout.description.replacingOccurrences(of: "\n", with: ", "))
        }
    }
}

/// Draws a face; equal faces leave the image alone.
private struct UsageReadoutImage: View, Equatable {
    let face: UsageReadoutFace
    var body: some View {
        let image = UsageReadout.image(face)
        Image(nsImage: image).renderingMode(image.isTemplate ? .template : .original).foregroundStyle(.primary)
            .frame(width: image.size.width, height: UsageReadout.height)
    }
}
