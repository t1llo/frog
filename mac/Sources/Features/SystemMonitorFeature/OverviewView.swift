import Charts
import FrogKit
import FrogSensors
import SwiftUI

/// The overview wherever it shows; it says when it is on screen, so sampling runs only then.
struct MonitorOverview: View {
    let model: SystemMonitorModel
    let presenter: MonitorPresenter
    var wide = false
    var openPage: (() -> Void)? = nil

    var body: some View {
        OverviewContent(snapshot: model.snapshot, history: model.history, wide: wide, openPage: openPage)
            .background(WindowVisibility { model.setPresented($0, for: presenter) })
    }
}

/// Value-only content, so tests and previews are independent of the Mac's own load and power.
struct OverviewContent: View {
    let snapshot: SensorSnapshot
    var history: [HistorySample] = []
    /// The page's layout: a taller graph and larger figures.
    var wide = false
    /// Whether this Mac has a battery, read once: the battery card's place is held while its first reading comes.
    var expectsBattery = OverviewContent.hasInternalBattery
    /// Optional open-page shortcut shown quietly in Card 1's top-right corner when embedded in Frog's menu tab.
    var openPage: (() -> Void)? = nil
    /// Seconds from the newest sample to the moment under the pointer.
    @State private var inspected: Double?

    nonisolated static let hasInternalBattery: Bool = LiveSensorReader.readPowerSources()?.batteryPercent != nil

    private var inspectedSample: HistorySample? {
        guard let inspected, let end = history.last?.time else { return nil }
        return history.min { abs($0.time.timeIntervalSince(end) - inspected) < abs($1.time.timeIntervalSince(end) - inspected) }
    }

    /// No reading has arrived yet: every figure waits as a skeleton.
    private var measuring: Bool { !snapshot.kinds.contains(.power) }

    var body: some View {
        let sample = inspectedSample
        // Cards a popup's card gap apart in a popup; on the page, where cards stand alone, 16.
        VStack(spacing: wide ? FrogStyle.space16 : FrogStyle.panelCardGap) {
            load(sample).modifier(OverviewCard())
            section(wide ? "Memory and storage" : nil) {
                // Side by side on the page; one above the other in the narrow popup, where each needs the width.
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: columnGap))
                                  : AnyLayout(VStackLayout(alignment: .leading, spacing: FrogStyle.space12))
                layout {
                    memory(sample)
                    storage
                }.modifier(OverviewCard())
            }
            if let power = snapshot.power, power.batteryPercent != nil || power.systemWatts != nil || !MonitorFormat.powerNotes(power).isEmpty {
                section(wide ? "Power" : nil) { powerCard(power).modifier(OverviewCard()) }
            } else if measuring && expectsBattery {
                // The battery card's place, drawn like the card, until the first reading fills it.
                section(wide ? "Power" : nil) { batterySkeleton.modifier(OverviewCard()) }
            }
            if wide {
                section("Network") { network.modifier(OverviewCard()) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("System overview")
    }

    /// The gap between two columns inside a card. One gap and equal columns, so every card's second column starts on
    /// the same edge.
    private var columnGap: CGFloat { wide ? FrogStyle.space16 * 2 : FrogStyle.space16 }

    /// On the page, a card under a heading of its own; in a popup, the card alone.
    @ViewBuilder private func section<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        if let title {
            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                FrogSectionHeader(title)
                content()
            }.padding(.top, FrogStyle.sectionSpacing - FrogStyle.space16)
        } else {
            content()
        }
    }

    // MARK: CPU and GPU

    /// One legend entry per line in the graph, each with its dot, then the graph and its time axis.
    private func load(_ sample: HistorySample?) -> some View {
        VStack(alignment: .leading, spacing: wide ? 8 : 6) {
            HStack(alignment: .top, spacing: columnGap) {
                legend("CPU", color: FrogStyle.series, recorded: sample.map(\.cpu), now: snapshot.cpu)
                    .help(cpuHelp)
                legend("GPU", color: FrogStyle.seriesSecondary, recorded: sample.map(\.gpu), now: snapshot.gpu)
                    .help("The busiest GPU, when its driver reports it.")
            }
            .overlay(alignment: .topTrailing) {
                if let openPage {
                    IconAction("Open System monitor", symbol: "arrow.up.forward.app", bordered: false, action: openPage)
                        .offset(x: 4, y: -4)
                }
            }
            HStack(spacing: 0) {
                if wide {
                    ChartScaleGutter(height: 150)
                } else {
                    CompactChartScaleGutter(height: 60)
                }
                if history.count < 2 {
                    // The graph's place is held, so the card does not grow when the first readings arrive.
                    ChartPlaceholder(height: wide ? 150 : 60) {
                        SkeletonLine().stroke(FrogStyle.skeleton, style: MonitorChart.line)
                    }
                    .accessibilityLabel("Measuring")
                } else {
                    HistoryGraph(history: history, inspected: $inspected, sample: sample, wide: wide).equatable()
                        .frame(height: wide ? 150 : 60)
                }
            }
            // On the page the scale's 100% label stands clear of the meters above it.
            .padding(.top, wide ? FrogStyle.space16 : 0)
            GraphAxis(leading: MonitorFormat.ago(HistoryGraph.span), trailing: "Now")
                .padding(.leading, wide ? MonitorChart.scaleGutter : MonitorChart.compactScaleGutter)
        }
    }

    private var cpuHelp: String {
        guard !snapshot.cores.isEmpty else { return "Busy time across all CPU cores." }
        let busiest = snapshot.cores.max() ?? 0
        return "Busy time across all \(snapshot.cores.count) CPU cores. The busiest core: \(MonitorFormat.percent(.value(busiest)))."
    }

    /// CPU or GPU: the dot of its line, the figure now or at the moment under the pointer, and a meter.
    private func legend(_ title: String, color: Color, recorded: Double??, now: SensorMetric) -> some View {
        let fraction: Double? = recorded.map { $0 } ?? now.value
        let text = recorded.map { MonitorFormat.percent($0) } ?? MonitorFormat.percent(now)
        return GraphLegend(color: color, title: title) {
            if recorded == nil, now == .measuring {
                MeasuringValue(wide: wide)
            } else {
                Text(text).font(text.hasSuffix("%") ? GraphStyle.legendValue(page: wide) : FrogType.small)
                    .monospacedDigit().frame(height: wide ? 34 : 24, alignment: .leading)
                // Coloured like its line until it runs high, then by its level, so GPU never reads as switched off.
                if let fraction {
                    FrogMeter(fraction, tint: fraction >= 0.8 ? FrogStyle.level(fraction, warning: 0.8, critical: 0.95) : color)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Memory and storage

    /// Memory in use now, or as recorded at the moment under the pointer.
    private func memory(_ sample: HistorySample?) -> some View {
        let total = snapshot.memory?.total
        let fraction = sample != nil ? sample?.memory : snapshot.memory?.fraction
        return usage(title: "Memory", symbol: "memorychip",
                     used: fraction.flatMap { fraction in total.map { Int64(Double($0) * fraction) } }, total: total,
                     fraction: fraction, level: { FrogStyle.level($0, warning: 0.8, critical: 0.92) },
                     format: MonitorFormat.bytes, recordedWithout: sample != nil && fraction == nil)
            .help(snapshot.memory.map(MonitorFormat.memoryDetail)
                  ?? "Memory in use as Activity Monitor counts it: app memory, wired and compressed.")
    }

    /// Space used on the startup disk, aligned with its used-space meter (matching Memory directly above), plus free
    /// space and how free space changed since yesterday once available.
    private var storage: some View {
        let storage = snapshot.storage
        return VStack(alignment: .leading, spacing: 6) {
            CardTitle("Storage", symbol: "internaldrive")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let storage {
                    let used = max(0, storage.total - storage.available)
                    Text(MonitorFormat.diskBytes(used)).font(GraphStyle.figure).monospacedDigit()
                    Text("of \(MonitorFormat.diskBytes(storage.total)) · \(MonitorFormat.diskBytes(storage.available)) free")
                        .font(FrogType.small).foregroundStyle(FrogStyle.muted).monospacedDigit().lineLimit(1)
                } else {
                    SkeletonText(font: GraphStyle.figure, width: 64, height: 12)
                }
            }
            // Fills with the used share (matching Memory above), turning warning at 85% used and critical at 95%.
            FrogMeter(storage?.usedFraction ?? 0,
                      tint: storage.map { FrogStyle.level($0.usedFraction, warning: 0.85, critical: 0.95) } ?? FrogStyle.accent)
            if let storage {
                if let change = storage.changeSinceDayAgo {
                    Text(MonitorFormat.storageChange(change))
                        .font(FrogType.small).foregroundStyle(FrogStyle.muted).monospacedDigit().lineLimit(1)
                }
            } else {
                SkeletonText(font: FrogType.small, width: 120, height: 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
        .help(storage.map { "\(MonitorFormat.diskBytes($0.available)) free, counting what macOS can clear." } ?? "")
    }

    /// One block of the memory and storage card: its title, what is used and a meter of it.
    private func usage(title: String, symbol: String, used: Int64?, total: Int64?, fraction: Double?,
                       level: (Double) -> Color, format: (Int64) -> String, recordedWithout: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(title, symbol: symbol)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let used, let total {
                    Text(format(used)).font(GraphStyle.figure).monospacedDigit()
                    Text("of \(format(total))").font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                } else if recordedWithout {
                    Text("—").font(GraphStyle.figure)
                } else {
                    SkeletonText(font: GraphStyle.figure, width: 64, height: 12)
                }
            }
            FrogMeter(fraction ?? 0, tint: fraction.map(level) ?? FrogStyle.accent)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    // MARK: Power

    private struct PowerStat {
        let title: String
        let value: String
        var detail: String?
        var tint: Color?
        let help: String
    }

    /// The battery's charge and state, what the Mac draws, the battery's temperature, and the thermal state or Low
    /// Power Mode only while they say something.
    private func powerCard(_ power: PowerReading) -> some View {
        let stats = powerStats(power)
        let state = ([MonitorFormat.batteryState(power)].compactMap { $0 } + MonitorFormat.powerNotes(power)).joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    CardTitle(power.batteryPercent != nil ? "Battery" : "Power",
                              symbol: power.charging ? "battery.100.bolt" : power.batteryPercent != nil ? "battery.75" : "powerplug")
                    Spacer(minLength: 4)
                    Text(state).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                }
                if let percent = power.batteryPercent {
                    Text("\(percent)%").font(GraphStyle.figure).monospacedDigit()
                    FrogMeter(Double(percent) / 100, tint: power.charging ? FrogStyle.good
                              : percent <= 10 ? FrogStyle.critical : percent <= 20 ? FrogStyle.warning : FrogStyle.accent)
                }
            }
            .help(MonitorFormat.batteryDetail(power) ?? "")
            if !stats.isEmpty {
                HStack(alignment: .top, spacing: columnGap) {
                    ForEach(stats, id: \.title) { stat in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stat.title).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(stat.value).font(FrogType.bodyMedium).monospacedDigit().lineLimit(1)
                                if let detail = stat.detail {
                                    Text(detail).font(FrogType.small).foregroundStyle(stat.tint ?? FrogStyle.muted).lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine).help(stat.help)
                    }
                }
            }
        }
    }

    /// What the Mac draws, power into or out of the battery when it adds something, and its temperature.
    private func powerStats(_ power: PowerReading) -> [PowerStat] {
        var stats: [PowerStat] = []
        if let watts = power.systemWatts {
            stats.append(.init(title: "Mac draws", value: MonitorFormat.watts(watts),
                               help: "What the whole Mac uses right now, from the adapter or the battery."))
        }
        switch power.flow {
        case .charging(let watts):
            stats.append(.init(title: "Into battery", value: MonitorFormat.watts(watts), help: "Power going into the battery."))
        case .drawing(let watts) where power.systemWatts == nil || power.source != .battery:
            stats.append(.init(title: "From battery", value: MonitorFormat.watts(watts), help: "Power coming out of the battery."))
        default: break
        }
        if let celsius = power.batteryCelsius {
            let state = MonitorFormat.temperatureState(celsius)
            stats.append(.init(title: "Temperature", value: "\(Int(celsius.rounded())) °C", detail: state,
                               tint: state == "Hot" ? FrogStyle.critical : state == "Warm" ? FrogStyle.warning : nil,
                               help: "The battery's own temperature. Batteries age faster when they stay warm."))
        }
        return stats
    }

    /// The battery card before its first reading, each line as tall as the loaded card's.
    private var batterySkeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                CardTitle("Battery", symbol: "battery.75")
                SkeletonText(font: GraphStyle.figure, width: 40, height: 12)
                FrogMeter(0, tint: FrogStyle.accent)
            }
            HStack(alignment: .top, spacing: columnGap) {
                ForEach(["Mac draws", "Temperature"], id: \.self) { title in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                        SkeletonText(font: FrogType.bodyMedium, width: 48, height: 12)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement().accessibilityLabel("Measuring")
    }

    // MARK: Network

    /// Bytes per second in and out, on the page only.
    private var network: some View {
        HStack(alignment: .top, spacing: columnGap) {
            ForEach([("Received", "arrow.down", snapshot.network?.received), ("Sent", "arrow.up", snapshot.network?.sent)],
                    id: \.0) { title, symbol, rate in
                VStack(alignment: .leading, spacing: 6) {
                    CardTitle(title, symbol: symbol)
                    if let rate {
                        Text(MonitorFormat.rate(rate)).font(GraphStyle.figure).monospacedDigit()
                    } else {
                        SkeletonText(font: GraphStyle.figure, width: 64, height: 12)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
        .help("Traffic over Wi-Fi, Ethernet and cellular, not counting VPN tunnels twice.")
    }
}

// MARK: Pieces

/// The text around the graphs: a legend of small dots and a time axis that names only its two ends.
enum GraphStyle {
    /// The figure under a graph's legend: 20 points in popups, 28 on pages.
    static func legendValue(page: Bool) -> Font { .system(size: page ? 28 : 20, weight: .semibold) }
    /// A figure in a block beside the graph: free disk space, the battery's charge.
    static let figure = Font.system(size: 15, weight: .semibold)
}

/// A legend entry: a dot in the line's colour, its name beside it and its value below.
struct GraphLegend<Value: View>: View {
    let color: Color?
    let title: String
    var spacing: CGFloat = 3
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 5) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                Text(title).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
            }
            value
        }.accessibilityElement(children: .combine)
    }
}

/// The time labels under a graph, at its start and end.
struct GraphAxis: View {
    let leading: String
    let trailing: String

    var body: some View {
        HStack {
            Text(leading)
            Spacer(minLength: 4)
            Text(trailing)
        }.font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
    }
}

/// The title of the memory, storage and battery blocks, in the legend's style: a small muted symbol where the
/// legend has its dot, and a small muted name.
struct CardTitle: View {
    let title: String
    let symbol: String
    init(_ title: String, symbol: String) { self.title = title; self.symbol = symbol }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(FrogType.small).accessibilityHidden(true)
            Text(title).font(FrogType.small).lineLimit(1)
        }.foregroundStyle(FrogStyle.muted).fixedSize()
    }
}

/// A skeleton bar on a line exactly as tall as one line of `font`, so the text that replaces it takes the same height.
private struct SkeletonText: View {
    let font: Font
    let width: CGFloat
    let height: CGFloat
    var body: some View {
        Text(verbatim: "0").font(font).hidden().frame(width: width, alignment: .leading)
            .overlay(alignment: .leading) { FrogSkeleton(width: width, height: height) }
    }
}

/// A figure with no reading yet: a quiet bar the width of a number over its meter's empty track.
private struct MeasuringValue: View {
    let wide: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            FrogSkeleton(width: wide ? 72 : 48, height: wide ? 22 : 16)
                .frame(height: wide ? 34 : 24, alignment: .leading)
            FrogMeter(0, tint: FrogStyle.accent)
        }
        .accessibilityElement().accessibilityLabel("Measuring")
    }
}

/// The graph's stand-in before two readings: a gentle wave through the lower half, the shape of a quiet CPU line.
private struct SkeletonLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            let steps = 48
            for step in 0...steps {
                let x = rect.minX + rect.width * CGFloat(step) / CGFloat(steps)
                let phase = Double(step) / Double(steps) * .pi * 3
                let y = rect.minY + rect.height * (0.68 - 0.12 * CGFloat(sin(phase)) - 0.05 * CGFloat(sin(phase * 2.3)))
                step == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
            }
        }
    }
}

/// A block of the overview: the same card on the page and in the popup.
private struct OverviewCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(FrogStyle.cardPadding).frame(maxWidth: .infinity, alignment: .topLeading).frogCardSurface()
    }
}
