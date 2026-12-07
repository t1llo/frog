// Pieces the popup and the page share: plan windows, accounts, extra usage, the activity figure, chart and notes.
import AppKit
import Charts
import FrogKit
import SwiftUI

enum UsageFont {
    /// The figure under a legend: 20 points in popups, 28 on pages.
    static func legendValue(page: Bool) -> Font { .system(size: page ? 28 : 20, weight: .semibold) }
    /// A figure beside a title: a window's share, a total.
    static let figure = Font.system(size: 15, weight: .semibold)
}

/// When a reading was made: "Just now", "12 min ago", "13:14", "Yesterday".
func usageAge(_ date: Date, now: Date) -> String { readingAge(min(date, now), now: now) }

/// "Account A" for a one-letter label.
func usageAccountTitle(_ label: String) -> String {
    label.count == 1 && label.first?.isLetter == true ? "Account \(label)" : label
}

struct UsagePlanBadge: View {
    let plan: String
    var body: some View { FrogBadge(plan).lineLimit(1) }
}

/// A legend entry: a dot in the series colour, its name beside it, and its value below.
struct UsageLegend<Value: View>: View {
    let title: String
    var spacing: CGFloat = 3
    @ViewBuilder let value: Value
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 5) {
                Circle().fill(FrogStyle.series).frame(width: 7, height: 7)
                Text(title).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
            }
            value
        }.accessibilityElement(children: .combine)
    }
}

// MARK: Plan windows

/// One plan window: its share used as a bar, a tick for the time gone, what is left and when it renews.
struct UsageLimitView: View {
    let window: UsageWindow
    let now: Date
    var compact = false

    private var fraction: Double { window.fraction }
    /// The accent while all is well, on pace or under it; orange ahead of pace; red nearly used whatever the pace.
    private var meterColor: Color {
        if fraction >= 0.95 { return FrogStyle.critical }
        switch window.pace(at: now) {
        case "Ahead of pace": return FrogStyle.warning
        case nil: return FrogStyle.level(fraction, warning: 0.8, critical: 0.95)
        default: return FrogStyle.accent
        }
    }

    private func paceColor(_ pace: String) -> Color {
        switch pace {
        case "Ahead of pace": FrogStyle.warning
        case "Limit reached": FrogStyle.critical
        default: FrogStyle.muted
        }
    }

    var body: some View {
        let elapsed = window.elapsed(at: now)
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title).font(FrogType.bodyMedium)
                Spacer()
                Text(window.usedText).font(UsageFont.figure).monospacedDigit()
            }
            FrogMeter(fraction, tint: meterColor, tick: elapsed)
                .help("The tick marks the time gone in this window.")
            HStack(spacing: 0) {
                Text(window.leftText ?? "No reading since it renewed")
                if let pace = window.pace(at: now) {
                    Text(" · \(pace)").foregroundStyle(paceColor(pace))
                        .help(elapsed.map { "\(Int(fraction * 100))% used with \(Int($0 * 100))% of the window gone" } ?? "")
                }
                Spacer(minLength: 4)
                if let reset = window.resetsAt {
                    Text("Resets in \(Duration.seconds(max(0, reset.timeIntervalSince(now))).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1)))")
                        .help(reset.formatted(date: .abbreviated, time: .shortened))
                }
            }.font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }
}

/// Plan windows two to a row on the page, one to a row in a popup.
struct UsageWindowGrid: View {
    let windows: [UsageWindow]
    let now: Date
    var compact = false
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FrogStyle.space16 * 2, alignment: .leading),
                                 count: compact || windows.count == 1 ? 1 : 2),
                  alignment: .leading, spacing: compact ? 12 : 18) {
            ForEach(windows) { UsageLimitView(window: $0, now: now, compact: compact) }
        }
    }
}

/// "Extra usage": what was spent this month beyond the plan, against the monthly limit when there is one.
struct UsageExtraUsageBlock: View {
    let model: LLMUsageModel
    var body: some View {
        if let extra = model.extraUsage(provider: model.preferences.provider) {
            let tint = extra.fraction.map { FrogStyle.level($0, warning: 0.8, critical: 0.95) } ?? FrogStyle.accent
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Extra usage").font(FrogType.bodyMedium)
                    Spacer()
                    Text(extra.used).font(UsageFont.figure).monospacedDigit()
                }
                if let fraction = extra.fraction { FrogMeter(fraction, tint: tint) }
                HStack(spacing: 4) {
                    Text("This month")
                    Spacer(minLength: 4)
                    if let limit = extra.limit { Text("of \(limit) limit").monospacedDigit() }
                }.font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
            }.accessibilityElement(children: .combine)
        }
    }
}

/// Offers once to show each Claude account Frog found; Not now never asks again.
struct UsageAccountsNotice: View {
    let model: LLMUsageModel
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.accountsNoticeText).font(FrogType.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(model.accountsNoticeAction) { model.showAllAccounts() }.buttonStyle(.frog(.primary))
                Button("Not now") { model.dismissAccountsNotice() }.buttonStyle(.frog())
            }
        }
        .padding(compact ? 8 : 14).frame(maxWidth: .infinity, alignment: .leading)
        .background(FrogStyle.inset, in: RoundedRectangle(cornerRadius: compact ? FrogStyle.controlRadius : FrogStyle.cardRadius))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Several accounts

/// While Frog shows several Claude accounts: each one's limits, or one set of combined limits.
struct UsageAccountsLimits: View {
    let model: LLMUsageModel
    var compact = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let now = UsageClock.now
            let accounts = model.accounts(now: now).filter(\.included)
            VStack(alignment: .leading, spacing: compact ? 10 : 18) {
                if accounts.isEmpty {
                    Text("No account is included").font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                } else if model.preferences.claudeAccountsView == "combined" {
                    combined(accounts, now: now)
                } else if compact {
                    UsageCompactAccounts(accounts: accounts, now: now)
                } else {
                    ForEach(accounts) { UsageAccountLimits(account: $0, now: now) }
                }
            }
        }
    }

    /// One bar per kind of limit with what each account adds to it; no renewal and no pace, because each account
    /// renews on its own clock.
    @ViewBuilder private func combined(_ accounts: [UsageAccountSummary], now: Date) -> some View {
        let windows = model.combinedWindows(now: now)
        Text(accounts.map(\.label).joined(separator: " + "))
            .font(compact ? FrogType.label : FrogType.bodyMedium).foregroundStyle(compact ? FrogStyle.muted : FrogStyle.ink)
            .lineLimit(1).help(windows.first?.basisDescription ?? "")
        if windows.isEmpty {
            Text("No current reading").font(FrogType.bodyMedium)
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FrogStyle.space16 * 2, alignment: .leading),
                                     count: compact || windows.count == 1 ? 1 : 2),
                      alignment: .leading, spacing: compact ? 14 : 18) {
                ForEach(compact ? Array(windows.prefix(4)) : windows) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        UsageLimitView(window: entry.window, now: now, compact: compact)
                        Text(([entry.breakdown] + entry.missing.map { "\($0): no reading" }).filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
                            .help(entry.renewals)
                    }.opacity(entry.missing.isEmpty ? 1 : 0.55)
                }
            }
        }
    }
}

/// Each Claude account's limits in a popup: the "Plan limits" caption, then one block per account.
struct UsageCompactAccounts: View {
    let accounts: [UsageAccountSummary]
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space12) {
            SectionCaption("Plan limits")
            ForEach(accounts.prefix(4)) { UsageAccountRow(account: $0, now: now) }
        }
    }
}

/// One account in the popup: its title, plan and age, then Session and Week on a line each, in columns that line up
/// from account to account.
struct UsageAccountRow: View {
    let account: UsageAccountSummary
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            HStack(spacing: FrogStyle.space6) {
                Text(account.title).font(FrogType.bodyMedium).lineLimit(1)
                if let plan = account.plan { UsagePlanBadge(plan: plan) }
                Spacer(minLength: FrogStyle.space4)
                Text(account.age.map { usageAge($0, now: now) } ?? "No reading yet")
                    .font(FrogType.caption).monospacedDigit().foregroundStyle(FrogStyle.muted).lineLimit(1)
                if account.stale {
                    Image(systemName: "exclamationmark.circle").font(FrogType.caption).foregroundStyle(FrogStyle.warning)
                        .accessibilityLabel("No current reading")
                }
            }
            VStack(alignment: .leading, spacing: FrogStyle.space6) {
                // An Ultra plan has no session; its line is left out rather than shown empty.
                if claudePlanHasSession(account.plan) {
                    UsageAccountWindowLine(title: "Session", window: account.windows.first { $0.id == "five_hour" }, now: now)
                }
                UsageAccountWindowLine(title: "Week", window: account.windows.first { $0.id == "seven_day" }, now: now)
            }.opacity(account.stale ? 0.55 : 1)
        }.contentShape(Rectangle()).help(account.status ?? "").accessibilityElement(children: .combine)
    }
}

/// "Session  ━━━━━━━──────  37%  15:40": a window of one account, one line high.
struct UsageAccountWindowLine: View {
    let title: String
    let window: UsageWindow?
    let now: Date
    /// The columns, so the meters and figures of every account line up.
    static let titleWidth: CGFloat = 52
    static let valueWidth: CGFloat = 34
    static let resetWidth: CGFloat = 48

    var body: some View {
        let known = window.map { $0.percentage.isFinite } ?? false
        let fraction = known ? window?.fraction ?? 0 : 0
        HStack(spacing: FrogStyle.space8) {
            Text(title).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                .frame(width: Self.titleWidth, alignment: .leading)
            FrogMeter(fraction, tint: FrogStyle.level(fraction, warning: 0.8, critical: 0.95), tick: known ? window?.elapsed(at: now) : nil)
            // A window that renewed after the last reading starts again from nothing: 0% until the next reading,
            // in the same columns as every other line.
            Text(known ? window?.usedText ?? "" : "0%").font(FrogType.label).monospacedDigit().lineLimit(1)
                .frame(width: Self.valueWidth, alignment: .trailing)
            Text(known ? window?.resetsAt.map { shortReset($0, now: now) } ?? "" : "Renewed")
                .font(FrogType.caption).monospacedDigit().foregroundStyle(FrogStyle.muted).lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: Self.resetWidth, alignment: .trailing)
                .help(known ? window?.resetsAt.map { "Renews \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
                            : "Renewed since the last reading")
        }
    }
}

/// One account's block on the page: its label, plan and age, then its limits.
struct UsageAccountLimits: View {
    let account: UsageAccountSummary
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(account.title).font(FrogType.bodyMedium)
                if let plan = account.plan { UsagePlanBadge(plan: plan) }
                Spacer()
                if let age = account.age {
                    Text([account.readingSource, usageAge(age, now: now)].compactMap { $0 }.joined(separator: " · "))
                        .font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                        .help(age.formatted(date: .abbreviated, time: .shortened))
                }
                if account.stale, !account.windows.isEmpty {
                    let reason = account.warning ?? account.status ?? "No current reading"
                    Image(systemName: "exclamationmark.circle").font(FrogType.caption).foregroundStyle(FrogStyle.warning)
                        .help(reason).accessibilityLabel(reason)
                }
            }
            if account.windows.isEmpty {
                Text(account.status ?? "No current reading").font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                UsageWindowGrid(windows: account.windows, now: now).opacity(account.stale ? 0.55 : 1).help(account.status ?? "")
            }
        }
    }
}

// MARK: Activity

/// The period's total in the chosen metric; how it is counted on hover.
struct UsageActivityTotal: View {
    let model: LLMUsageModel
    let chart: UsageChart
    var page = false
    var body: some View {
        let settings = model.preferences
        let title = page
            ? "Last \(usageRangeTitle(settings.range))"
            : (settings.metric == TokenMetric.cost.rawValue ? "API estimate" : "\(settings.metric) tokens")
        UsageLegend(title: title, spacing: 5) {
            Text(model.loaded ? chart.total : "…").font(UsageFont.legendValue(page: page)).monospacedDigit()
        }.help(help(settings.provider))
    }

    private func help(_ provider: String) -> String {
        let value = "API value is an estimate, not your subscription bill."
        if provider == Provider.openai.rawValue, model.hasAccountActivity {
            return value + " Account totals by UTC day; local activity fills unreported days. Splits are estimated from \(model.accountEstimateBasis)."
        }
        return value + (provider == Provider.claude.rawValue ? " Reads Claude Code, OpenCode and Pi logs, which can span several accounts."
                        : " Reads Codex, OpenCode and Pi logs on this Mac.")
    }
}

/// The chart, or why there is none yet.
struct UsageActivityChart: View {
    let model: LLMUsageModel
    let chart: UsageChart
    let compact: Bool
    var body: some View {
        let settings = model.preferences
        if !model.loaded {
            FrogLoadingNote("Reading token activity…").frame(maxWidth: .infinity, minHeight: compact ? 64 : 150)
        } else if !chart.hasActivity {
            VStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line").font(.system(size: compact ? 16 : 22))
                Text("No activity in this period").font(compact ? FrogType.small : FrogType.bodyMedium).foregroundStyle(FrogStyle.ink)
            }
            .foregroundStyle(FrogStyle.muted)
            .frame(maxWidth: .infinity, minHeight: compact ? 64 : 150)
        } else {
            let steps = UsageTrend(chart.points.map { ($0.date, $0.value) }).steps
            let timeZone = chart.account ? TimeZone(secondsFromGMT: 0) ?? .gmt : .current
            let format = { (value: Double) in model.format(value, metric: settings.metric) }
            Group {
                if compact {
                    UsageCompactBars(steps: steps, hourly: chart.range == "24h", timeZone: timeZone, format: format)
                } else {
                    UsageBucketChart(steps: steps, hourly: chart.range == "24h", timeZone: timeZone, format: format,
                                     axisFormat: { model.axisLabel($0, metric: settings.metric) })
                }
            }.id("\(settings.provider) \(settings.range) \(settings.metric)")
        }
    }
}

/// Unpriced models, older logs still being read, and a warning that activity may be incomplete.
struct UsageActivityNotes: View {
    let model: LLMUsageModel
    let chart: UsageChart
    let compact: Bool
    var body: some View {
        if !compact, !chart.unpricedModels.isEmpty {
            FrogRowNote("No price for " + chart.unpricedModels.joined(separator: ", "))
        }
        if model.loaded, model.readingOlderActivity {
            HStack(spacing: 6) {
                FrogSpinner()
                Text("Reading older logs…")
            }.font(FrogType.caption).foregroundStyle(FrogStyle.muted).padding(.vertical, compact ? 0 : 6)
                .help("The newest calls are counted first; the rest of the month follows.")
        }
        if let warning = model.activityWarning {
            Label(compact ? "Activity may be incomplete" : warning, systemImage: "clock.arrow.circlepath")
                .font(FrogType.caption).foregroundStyle(FrogStyle.muted).padding(.vertical, compact ? 0 : 6)
                .help(warning)
        }
    }
}

/// "24 hours", "7 days", "30 days".
func usageRangeTitle(_ range: String) -> String {
    switch range { case "24h": "24 hours"; case "30d": "30 days"; default: "7 days" }
}

// MARK: Charts

/// A period drawn as amounts per bucket with the running total, for the chip under the pointer.
struct UsageTrend {
    struct Step: Identifiable {
        let date: Date
        let amount: Double
        let total: Double
        var id: Date { date }
    }
    let steps: [Step]

    init(_ buckets: [(date: Date, amount: Double)]) {
        var total = 0.0
        steps = buckets.map { bucket in
            let amount = bucket.amount.isFinite ? max(0, bucket.amount) : 0
            total += amount
            return Step(date: bucket.date, amount: amount, total: total)
        }
    }
}

/// The chip that names the bar under the pointer.
private struct UsageChartChip: View {
    let text: String
    var body: some View {
        Text(text).font(FrogType.caption).monospacedDigit().foregroundStyle(FrogStyle.ink).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(FrogStyle.surface, in: RoundedRectangle(cornerRadius: FrogStyle.smallRadius))
            .overlay(RoundedRectangle(cornerRadius: FrogStyle.smallRadius).strokeBorder(FrogStyle.hairline))
            .fixedSize()
    }
}

private func chipAlignment(_ position: Double) -> Alignment {
    position < 0.34 ? .topTrailing : position > 0.66 ? .topLeading : .top
}

/// A popup's activity chart: one rounded bar per day (or hour) on one baseline, the first on the card's text edge and
/// the last on its trailing edge; the chip under the pointer gives a bar's amount.
struct UsageCompactBars: View {
    let steps: [UsageTrend.Step]
    let hourly: Bool
    let timeZone: TimeZone
    let format: (Double) -> String
    @State private var hovered: Int?

    static let plotHeight: CGFloat = 56

    var body: some View {
        let peak = steps.map(\.amount).max() ?? 0
        VStack(spacing: FrogStyle.space6) {
            GeometryReader { geometry in
                let count = max(1, steps.count)
                let ratio: CGFloat = count > 14 ? 0.7 : 0.56
                let width = max(2, geometry.size.width * ratio / (CGFloat(count) * ratio + CGFloat(count - 1) * (1 - ratio)))
                let gap = count > 1 ? (geometry.size.width - width * CGFloat(count)) / CGFloat(count - 1) : 0
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(FrogStyle.hairline).frame(height: 1)
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        if step.amount > 0, peak > 0 {
                            let share = max(step.amount / peak, UsageBucketChart.minimumShare * 2)
                            UnevenRoundedRectangle(topLeadingRadius: min(FrogStyle.smallRadius / 2, width / 2),
                                                   topTrailingRadius: min(FrogStyle.smallRadius / 2, width / 2), style: .continuous)
                                .fill(FrogStyle.series.opacity(hovered == nil || hovered == index ? 0.9 : 0.35))
                                .frame(width: width, height: max(2, (geometry.size.height - 1) * share))
                                .offset(x: CGFloat(index) * (width + gap))
                        }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hovered = min(count - 1, max(0, Int(point.x / max(1, width + gap))))
                    case .ended: hovered = nil
                    }
                }
                .overlay(alignment: chipAlignment(hovered.map { Double($0) / Double(max(1, count - 1)) } ?? 0)) {
                    if let hovered, steps.indices.contains(hovered) {
                        let step = steps[hovered]
                        UsageChartChip(text: "\(UsageBucketChart.label(step.date, hourly: hourly, long: true, timeZone: timeZone)) · \(format(step.amount))")
                    }
                }
            }
            .frame(height: Self.plotHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(hourly ? "Activity by hour" : "Activity by day")
            .help(hourly ? "Each bar is one hour’s amount." : "Each bar is one day’s amount.")
            if let first = steps.first, let last = steps.last {
                HStack {
                    Text(UsageBucketChart.label(first.date, hourly: hourly, long: false, timeZone: timeZone))
                    Spacer(minLength: 4)
                    Text(UsageBucketChart.label(last.date, hourly: hourly, long: false, timeZone: timeZone))
                }.font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
            }
        }
    }
}

/// The page's activity chart: one rounded bar per day (or hour) on a scale whose top is a round figure, labelled at
/// 0, half and the top. A day with a little activity keeps a short visible stub; a day with none has no bar.
struct UsageBucketChart: View {
    let steps: [UsageTrend.Step]
    let hourly: Bool
    let timeZone: TimeZone
    let format: (Double) -> String
    let axisFormat: (Double) -> String
    @State private var selectedKey: String?

    static let plotHeight: CGFloat = 150
    /// The share of the scale a bucket with any activity is drawn at least, so it shows as a bar.
    static let minimumShare = 0.025

    var body: some View {
        let top = Self.niceCeiling(steps.map(\.amount).max() ?? 0, floor: Self.smallestTop(axisFormat))
        let zeroLabel = axisFormat(0), topLabel = axisFormat(top)
        let selectedIndex = selectedKey.flatMap(Int.init).flatMap { steps.indices.contains($0) ? $0 : nil }
        let stride = max(1, Int((Double(steps.count) / 7).rounded(.up)))
        Chart {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                BarMark(x: .value("Bucket", String(index)), y: .value("Amount", step.amount > 0 ? max(step.amount, top * Self.minimumShare) : 0),
                        width: .ratio(steps.count > 14 ? 0.7 : 0.56))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: FrogStyle.smallRadius, topTrailingRadius: FrogStyle.smallRadius, style: .continuous))
                    .foregroundStyle(step.amount > 0 ? FrogStyle.series.opacity(selectedIndex == nil || selectedIndex == index ? 0.9 : 0.35) : .clear)
                    .accessibilityLabel(Self.label(step.date, hourly: hourly, long: true, timeZone: timeZone))
                    .accessibilityValue(format(step.amount))
            }
        }
        .chartYScale(domain: 0...max(top, .leastNonzeroMagnitude))
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, top / 2, top]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(FrogStyle.hairline)
                AxisValueLabel {
                    // A middle that reads the same as 0 or the top, or is written another way, is left out.
                    if let amount = value.as(Double.self),
                       amount == 0 || amount == top
                        || (![zeroLabel, topLabel].contains(axisFormat(amount)) && Self.sameForm(axisFormat(amount), topLabel)) {
                        Text(axisFormat(amount)).font(FrogType.small).monospacedDigit().foregroundStyle(FrogStyle.muted)
                    }
                }
            }
        }
        .chartXAxis {
            // A label under every bar for a week, every few for a month or a day, counted back from the newest.
            AxisMarks(values: steps.indices.filter { (steps.count - 1 - $0) % stride == 0 }.map(String.init)) { value in
                AxisValueLabel(centered: true, collisionResolution: .disabled) {
                    if let key = value.as(String.self), let index = Int(key), steps.indices.contains(index) {
                        Text(Self.label(steps[index].date, hourly: hourly, long: false, timeZone: timeZone))
                            .font(FrogType.small).foregroundStyle(FrogStyle.muted).fixedSize()
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartXSelection(value: $selectedKey)
        .frame(height: Self.plotHeight + 20)
        .overlay(alignment: chipAlignment(selectedIndex.map { Double($0) / Double(max(1, steps.count - 1)) } ?? 0)) {
            if let selectedIndex {
                let step = steps[selectedIndex]
                UsageChartChip(text: "\(Self.label(step.date, hourly: hourly, long: true, timeZone: timeZone)) · \(format(step.amount)) · \(format(step.total)) so far")
                    .padding(.leading, 48)
            }
        }
        .help(hourly ? "Each bar is one hour’s amount." : "Each bar is one day’s amount.")
    }

    /// Whether two axis labels are written the same way: both with decimals or both without.
    static func sameForm(_ a: String, _ b: String) -> Bool {
        func decimals(_ text: String) -> Bool { text.range(of: #"\d\.\d"#, options: .regularExpression) != nil }
        return decimals(a) == decimals(b)
    }

    /// The smallest round figure (1, 2, 2.5 or 5 times a power of ten) at or above the busiest bucket.
    static func niceCeiling(_ value: Double, floor minimum: Double = 0) -> Double {
        guard value.isFinite, value > 0 else { return max(1, minimum) }
        guard value > minimum else { return minimum }
        let power = pow(10, Foundation.floor(log10(value)))
        return ([1, 2, 2.5, 5, 10].map { $0 * power }.first { $0 >= value * 0.9999 }) ?? 10 * power
    }

    /// Two cents for an amount in cents ($0.02 over $0.01), none for a count.
    static func smallestTop(_ format: (Double) -> String) -> Double {
        format(0.01) == format(0) ? 0 : 0.02
    }

    static func label(_ date: Date, hourly: Bool, long: Bool, timeZone: TimeZone) -> String {
        var style = hourly ? (long ? Date.FormatStyle(date: .abbreviated, time: .shortened) : .dateTime.hour())
            : .dateTime.month(.abbreviated).day()
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

// MARK: Windows

/// Tells whether the window around a view is on screen. The settings window and the menu bar popup keep their
/// SwiftUI content mounted when they close or are ordered out, so `onAppear` alone would leave reading running.
struct UsageWindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView { VisibilityView(changed: changed) }
    func updateNSView(_ view: VisibilityView, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) { view.stop() }

    final class VisibilityView: NSView {
        var changed: (Bool) -> Void
        private var observers: [any NSObjectProtocol] = []
        private var last: Bool?
        private var checkScheduled = false

        init(changed: @escaping (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { deliver(false); return }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                              NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                                              NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { closing ? self?.deliver(false) : self?.scheduleCheck() }
                })
            }
            scheduleCheck()
        }

        private var isWindowVisible: Bool {
            guard let window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }

        /// Reads the window's state on the next turn of the run loop: a notification can arrive while the window is
        /// still being ordered in or out.
        private func scheduleCheck() {
            guard !checkScheduled else { return }
            checkScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkScheduled = false
                self.deliver(self.isWindowVisible)
            }
        }

        func deliver(_ visible: Bool) {
            guard last != visible else { return }
            last = visible
            // Never during a SwiftUI update: the model it tells publishes.
            let callback = changed
            DispatchQueue.main.async { [weak self] in
                guard visible ? (self?.last == true) : (self == nil || self?.last == false) else { return }
                callback(visible)
            }
        }

        func stop() {
            removeObservers()
            let wasVisible = last == true
            last = false
            guard wasVisible else { return }
            let callback = changed
            DispatchQueue.main.async { callback(false) }
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        isolated deinit { removeObservers() }
    }
}

/// Keeps a borderless popup exactly as large as its content, anchored at its top edge, so a card that appears or
/// goes never leaves the panel the wrong size.
struct UsagePopupSizing: NSViewRepresentable {
    func makeNSView(context: Context) -> SizeView { SizeView() }
    func updateNSView(_ view: SizeView, context: Context) { view.scheduleResize() }

    final class SizeView: NSView {
        private var scheduled = false
        private var resizing = false
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); scheduleResize() }
        override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); resizeNow() }
        override func layout() { super.layout(); resizeNow() }

        func scheduleResize() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.resizeNow()
            }
        }

        private func resizeNow() {
            guard !resizing, let window, window.styleMask == .borderless && window.isVisible, bounds.width > 0, bounds.height > 0 else { return }
            let size = NSSize(width: ceil(bounds.width), height: ceil(bounds.height))
            let current = window.contentRect(forFrameRect: window.frame).size
            guard abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 else { return }
            resizing = true
            defer { resizing = false }
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: false)
            window.invalidateShadow()
        }
    }
}
