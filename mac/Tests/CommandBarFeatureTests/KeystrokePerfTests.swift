import Foundation
import FrogApps
import FrogCore
import Testing
@testable import CommandBarFeature

/// Keystroke to results over the in-memory sources, at a realistic size and then some: 600 apps, 300 commands,
/// every System Settings pane, the Mac commands and emoji, with learned choices. Budget: 16 ms
/// (`Perf.Budget.commandBarKeystroke`), 5x in a debug build as the perf target allows.
@MainActor
@Suite(.serialized) struct KeystrokePerfTests {
    @Test func keystrokeToResultsIsWithinTheBudget() async {
        let words = ["Safari", "Studio", "Notes", "Calendar", "Terminal", "Photo", "Music", "Code", "Budget", "Mail", "Pixel", "Zoom"]
        let apps = (0..<600).map { index in
            CatalogApp(path: "/Applications/App \(index).app", bundleID: "com.example.app\(index)",
                       name: "\(words[index % words.count]) \(words[(index / words.count) % words.count]) \(index)",
                       alternativeNames: index % 5 == 0 ? ["Alt \(index)"] : [])
        }
        let bar = Harness(apps: apps)
        for owner in 0..<10 {
            let actions = (0..<30).map { index in
                Action(id: ActionID(rawValue: "feature\(owner).action\(index)"), title: "\(words[(owner + index) % words.count]) action \(index)",
                       subtitle: "Does something useful", keywords: ["frog", "k\(index)"], symbol: "circle") { _ in }
            }
            bar.registry.register(actions, owner: FeatureID(rawValue: "feature\(owner)"))
        }
        for index in 0..<200 {
            bar.settings.value.choices.record(typed: "s\(index % 7)", id: "app:/Applications/App \(index).app",
                                              now: Date(timeIntervalSinceReferenceDate: 800_000_000))
        }
        await bar.open()
        let keystrokes = ["s", "sa", "saf", "safa", "safar", "safari", "safari s", "safari st", "c", "co", "cod", "code",
                          "12*3", "wall", "dark mode", "x", ""]
        let clock = ContinuousClock()
        // Each keystroke's best of three rounds, so a busy machine's scheduling pauses are not counted as search time.
        var best = [Double](repeating: .infinity, count: keystrokes.count)
        for _ in 0..<3 {
            for (index, text) in keystrokes.enumerated() {
                let start = clock.now
                bar.model.query = text
                best[index] = min(best[index], (clock.now - start).milliseconds)
            }
        }
        let durations = best.sorted()
        let median = durations[durations.count / 2], slowest = durations.last ?? 0
        #if DEBUG
        let scale = 5.0
        #else
        let scale = 1.0
        #endif
        print(String(format: "perf: command bar keystroke: median %.3f ms, max %.3f ms, budget %.1f ms", median, slowest,
                     Perf.Budget.commandBarKeystroke * scale))
        #expect(median < Perf.Budget.commandBarKeystroke * scale)
        #expect(slowest < Perf.Budget.commandBarKeystroke * scale * 2)
        bar.model.close()
    }
}
