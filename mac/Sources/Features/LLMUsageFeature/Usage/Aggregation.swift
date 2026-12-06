// Token records summed into the charts' buckets, by model and by source, for every metric at once.
import Foundation

enum TokenMetric: String, CaseIterable, Identifiable, Sendable {
    case cost = "API cost", input = "Input", output = "Output", cacheWrite = "Cache write", cacheRead = "Cache read"
    var label: String { self == .input ? "Uncached input" : rawValue }
    var id: String { rawValue }
    static let tokenKinds: [TokenMetric] = [.input, .output, .cacheWrite, .cacheRead]

    func value(_ r: TokenRecord) -> Double {
        switch self {
        case .cost: return r.cost ?? 0
        case .input: return Double(r.input)
        case .output: return Double(r.output)
        case .cacheWrite: return Double(r.cacheWrite)
        case .cacheRead: return Double(r.cacheRead)
        }
    }

    /// "$1,234", "$12.34" for cost; "4.56M" for tokens.
    func format(_ v: Double) -> String {
        guard self == .cost else { return compact(v) }
        if v >= 1000 { return "$" + v.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US"))) }
        return String(format: "$%.2f", v)
    }
}

enum TokenRange: String, CaseIterable, Identifiable, Sendable {
    case day = "24h", week = "7d", month = "30d"
    var id: String { rawValue }
    var unit: Calendar.Component { self == .day ? .hour : .day }
    var count: Int { self == .day ? 24 : self == .week ? 7 : 30 }
}

struct TokenBucket: Identifiable, Sendable {
    let start: Date
    let value: Double
    var id: Date { start }
}

struct TokenSummary: Sendable {
    var buckets: [TokenBucket] = []
    var totals: [TokenMetric: Double] = [:]
    /// Selected metric per model, largest first.
    var byModel: [(name: String, value: Double)] = []
    /// Tool/source totals in the same provider, period and metric as the chart.
    var bySource: [(name: String, value: Double)] = []
    /// Models in range that have no API price, so their tokens are missing from the cost.
    var unpriced: Set<String> = []
    /// All token kinds, not just new input. Cache reads often dominate Claude totals.
    var totalTokens: Double { TokenMetric.tokenKinds.reduce(0) { $0 + (totals[$1] ?? 0) } }
}

/// Share filtering, model names and bucket lookup across all five chart metrics.
func summarizeMetrics(_ records: [TokenRecord], provider: Provider, range: TokenRange,
                      now: Date = UsageClock.now, calendar cal: Calendar = .current) -> [TokenMetric: TokenSummary] {
    guard let last = cal.dateInterval(of: range.unit, for: now)?.start else { return [:] }
    let starts = (0..<range.count).compactMap { cal.date(byAdding: range.unit, value: $0 - range.count + 1, to: last) }
    guard starts.count == range.count else { return [:] }
    let inRange = records.filter { $0.provider == provider && $0.date >= starts[0] && $0.date <= now }
    let tagged = Set(inRange.map(\.source)).count > 1
    let metrics = TokenMetric.allCases
    var totals: [TokenMetric: Double] = [:]
    var buckets = Array(repeating: Array(repeating: 0.0, count: starts.count), count: metrics.count)
    var models = Array(repeating: [String: Double](), count: metrics.count)
    var sources = Array(repeating: [String: Double](), count: metrics.count)
    var names: [String: String] = [:]
    var unpriced: Set<String> = []
    for r in inRange {
        if Task.isCancelled { return [:] }
        let name = names[r.model] ?? modelName(r.model)
        names[r.model] = name
        if r.cost == nil { unpriced.insert(name) }
        let label = name + (tagged ? " · \(r.source.rawValue)" : "")
        let bucket = bucketIndex(r.date, in: starts)
        for (index, metric) in metrics.enumerated() {
            let value = metric.value(r)
            totals[metric, default: 0] += value
            buckets[index][bucket] += value
            models[index][label, default: 0] += value
            sources[index][r.source.rawValue, default: 0] += value
        }
    }
    var result: [TokenMetric: TokenSummary] = [:]
    for (index, metric) in metrics.enumerated() {
        result[metric] = TokenSummary(
            buckets: starts.enumerated().map { TokenBucket(start: $0.element, value: buckets[index][$0.offset]) },
            totals: totals,
            byModel: models[index].filter { $0.value > 0 }.sorted { $0.value > $1.value }.map { ($0.key, $0.value) },
            bySource: sources[index].sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }.map { ($0.key, $0.value) },
            unpriced: unpriced)
    }
    return result
}

/// The last bucket start at or before `date`, by binary search: far cheaper per record than
/// asking the calendar, and exact across DST changes because `starts` came from the calendar.
private func bucketIndex(_ date: Date, in starts: [Date]) -> Int {
    var lo = 0, hi = starts.count - 1
    while lo < hi {
        let mid = (lo + hi + 1) / 2
        if starts[mid] <= date { lo = mid } else { hi = mid - 1 }
    }
    return lo
}

