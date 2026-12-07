import Charts
import FrogKit
import SwiftUI

/// One look for the graph: a smooth 2-point line over a fading fill, faint dashed grid lines, a live dot with a halo
/// at the newest value, and a rounded chip on hover.
enum MonitorChart {
    static let line = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    /// A second series sits quieter than the main one.
    static let secondaryLine = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
    static let gridLine = StrokeStyle(lineWidth: 0.75, lineCap: .round, dash: [2, 4])

    /// The series colour fading to clear, top to bottom.
    static func areaFill(_ color: Color) -> LinearGradient {
        LinearGradient(stops: [.init(color: color.opacity(0.35), location: 0), .init(color: color.opacity(0.08), location: 0.7),
                               .init(color: color.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
    }

    /// The plot's corner: nested in the card around it, and gentler in the small popup graph.
    static func plotRadius(compact: Bool) -> CGFloat { compact ? FrogStyle.smallRadius : FrogStyle.controlRadius }
    /// Room the plot keeps at its ends so the live dot and its halo are never cut off.
    static let endInset: CGFloat = 8
    /// The column left of the page's chart for its scale, so no label sits on the plot.
    static let scaleGutter: CGFloat = 42
    /// The compact leading gutter beside the popup sparkline for its 100%, 50% and 0% bounds.
    static let compactScaleGutter: CGFloat = 34
    /// Which corner the chip takes: away from the pointer, so it never covers what it names.
    static func chipAlignment(pointerAt fraction: Double) -> Alignment { fraction > 0.5 ? .topLeading : .topTrailing }
}

/// CPU and GPU over the recorded stretch: CPU as the smooth line over a fading fill with a live dot at its end, GPU
/// as a quieter second line, and a rule, dots and a chip under the pointer. Equatable on what it draws, so a sample
/// that changes only the cards beside it leaves it alone, and bounded to `maxPoints` per series.
struct HistoryGraph: View, Equatable {
    static let maxPoints = 90
    /// Always the whole history window, so the page, the popup and their axis say the same 10 minutes. A fresh start
    /// draws from the right edge and fills in, as Activity Monitor's graphs do.
    static let span = HistoryBuffer.window

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.wide == b.wide && a.history.count == b.history.count && a.history.last == b.history.last
            && a.history.first?.time == b.history.first?.time && a.sample?.time == b.sample?.time
    }

    let history: [HistorySample]
    @Binding var inspected: Double?
    let sample: HistorySample?
    let wide: Bool

    var body: some View {
        let cpu = HistoryRun.thinned(HistoryRun.runs(history, value: \.cpu), maxPoints: Self.maxPoints)
        let gpu = HistoryRun.thinned(HistoryRun.runs(history, value: \.gpu), maxPoints: Self.maxPoints)
        let window = Self.span
        Chart {
            ForEach([0.0, 0.5, 1.0], id: \.self) { value in
                RuleMark(y: .value("Grid", value)).lineStyle(MonitorChart.gridLine).foregroundStyle(FrogStyle.hairline)
                    .accessibilityHidden(true)
            }
            ForEach(cpu) { run in
                ForEach(run.points) { point in
                    AreaMark(x: .value("Seconds", point.offset), y: .value("CPU", point.value),
                             series: .value("Run", "CPU area \(run.id)"), stacking: .unstacked)
                        .interpolationMethod(.monotone).foregroundStyle(MonitorChart.areaFill(FrogStyle.series))
                    LineMark(x: .value("Seconds", point.offset), y: .value("CPU", point.value), series: .value("Run", "CPU \(run.id)"))
                        .interpolationMethod(.monotone).lineStyle(MonitorChart.line).foregroundStyle(FrogStyle.series)
                }
            }
            ForEach(gpu) { run in
                ForEach(run.points) { point in
                    LineMark(x: .value("Seconds", point.offset), y: .value("GPU", point.value), series: .value("Run", "GPU \(run.id)"))
                        .interpolationMethod(.monotone).lineStyle(MonitorChart.secondaryLine).foregroundStyle(FrogStyle.seriesSecondary)
                }
            }
            if let point = cpu.last?.points.last, point.time == history.last?.time {
                ChartDot(x: point.offset, y: point.value, color: FrogStyle.series)
            }
            if let sample, let end = history.last?.time {
                let offset = sample.time.timeIntervalSince(end)
                RuleMark(x: .value("Seconds", offset)).lineStyle(StrokeStyle(lineWidth: 1, lineCap: .round))
                    .foregroundStyle(FrogStyle.muted.opacity(0.4)).accessibilityHidden(true)
                if let value = sample.cpu { ChartDot(x: offset, y: value, color: FrogStyle.series) }
                if let value = sample.gpu { ChartDot(x: offset, y: value, color: FrogStyle.seriesSecondary) }
            }
        }
        .chartXScale(domain: -window...0, range: .plotDimension(startPadding: 0, endPadding: MonitorChart.endInset))
        .chartYScale(domain: 0...1, range: .plotDimension(startPadding: 6, endPadding: 6))
        .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
        .chartXSelection(value: $inspected)
        .chartPlotStyle {
            $0.clipShape(RoundedRectangle(cornerRadius: MonitorChart.plotRadius(compact: !wide), style: .continuous))
        }
        .overlay(alignment: MonitorChart.chipAlignment(pointerAt: pointer(window))) {
            if let sample, let end = history.last?.time { chip(sample, end: end) }
        }
        .accessibilityElement().accessibilityLabel("CPU and GPU history")
        .accessibilityValue(history.last.map { "CPU \(MonitorFormat.percent($0.cpu)), GPU \(MonitorFormat.percent($0.gpu))" } ?? "")
    }

    /// Where the inspected moment lies across the graph, 0 at its left edge and 1 at its right.
    private func pointer(_ window: TimeInterval) -> Double {
        guard let sample, let end = history.last?.time else { return 0 }
        return 1 + sample.time.timeIntervalSince(end) / window
    }

    private func chip(_ sample: HistorySample, end: Date) -> some View {
        HStack(spacing: 8) {
            Text("CPU \(MonitorFormat.percent(sample.cpu))").foregroundStyle(FrogStyle.series)
            Text("GPU \(MonitorFormat.percent(sample.gpu))")
            Text(MonitorFormat.ago(end.timeIntervalSince(sample.time))).foregroundStyle(FrogStyle.muted)
        }
        .font(FrogType.caption).monospacedDigit().lineLimit(1)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(FrogStyle.surface, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous).strokeBorder(FrogStyle.hairline))
        .padding(4).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A point on a line: a filled dot with a soft halo. At the newest value it marks "now"; under the pointer it marks
/// the value read.
private struct ChartDot: ChartContent {
    let x: Double
    let y: Double
    let color: Color
    var body: some ChartContent {
        PointMark(x: .value("Seconds", x), y: .value("Value", y)).symbolSize(170).foregroundStyle(color.opacity(0.2))
            .accessibilityHidden(true)
        PointMark(x: .value("Seconds", x), y: .value("Value", y)).symbolSize(34).foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// The 100%, 50% and 0% of the page's chart in a column to its left, each centred on its gridline.
struct ChartScaleGutter: View {
    let height: CGFloat
    /// The plot's padding above 100% and below 0%, as the chart's y range sets it.
    var inset: CGFloat = 6

    var body: some View {
        let top = inset, bottom = height - inset
        ZStack(alignment: .topLeading) {
            label("100%").position(x: MonitorChart.scaleGutter / 2 - 4, y: top)
            label("50%").position(x: MonitorChart.scaleGutter / 2 - 4, y: (top + bottom) / 2)
            label("0%").position(x: MonitorChart.scaleGutter / 2 - 4, y: bottom)
        }
        .frame(width: MonitorChart.scaleGutter, height: height)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(FrogType.caption).monospacedDigit().foregroundStyle(FrogStyle.muted)
            .fixedSize().frame(width: MonitorChart.scaleGutter - 8, alignment: .trailing)
    }
}

/// The 100%, 50% and 0% bounds in the leading gutter of the compact sparkline, aligned with its dashed gridlines.
struct CompactChartScaleGutter: View {
    let height: CGFloat
    var inset: CGFloat = 6

    var body: some View {
        let top = inset, bottom = height - inset
        let labelWidth = MonitorChart.compactScaleGutter - 4
        ZStack(alignment: .topLeading) {
            label("100%", width: labelWidth).position(x: labelWidth / 2, y: top)
            label("50%", width: labelWidth).position(x: labelWidth / 2, y: (top + bottom) / 2)
            label("0%", width: labelWidth).position(x: labelWidth / 2, y: bottom)
        }
        .frame(width: MonitorChart.compactScaleGutter, height: height)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func label(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(FrogType.caption)
            .monospacedDigit()
            .foregroundStyle(FrogStyle.muted)
            .fixedSize()
            .frame(width: width, alignment: .trailing)
    }
}

/// What the chart shows before it has a line: a dashed baseline and a calm stand-in, at the chart's own height so
/// nothing around it moves when the first readings arrive.
struct ChartPlaceholder<Label: View>: View {
    let height: CGFloat
    @ViewBuilder let label: Label
    var body: some View {
        ZStack {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 10_000, y: 0))
            }
            .stroke(style: MonitorChart.gridLine).foregroundStyle(FrogStyle.hairline).frame(height: 1).offset(y: height / 4).clipped()
            label.foregroundStyle(FrogStyle.muted)
        }
        .frame(maxWidth: .infinity).frame(height: height).accessibilityElement(children: .combine)
    }
}
