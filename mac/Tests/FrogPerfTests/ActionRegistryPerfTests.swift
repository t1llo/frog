import Foundation
import FrogCore
import Testing

// The action registry at the scale the command bar searches on every keystroke (budget: 16 ms from keystroke to
// results, docs/rebuild/architecture.md). A few hundred actions is realistic; these use 2,000 so a slip into
// quadratic work shows.

@MainActor
func sampleActions(owners: Int = 20, perOwner: Int = 100) -> [(FeatureID, [Action])] {
    let words = ["window", "clipboard", "explain", "rewrite", "dictate", "screenshot", "awake", "monitor", "clean",
                 "switch", "paste", "translate", "summarize", "left", "right", "maximize", "center", "history"]
    return (0..<owners).map { owner in
        let id = FeatureID(rawValue: "feature.\(owner)")
        let actions = (0..<perOwner).map { index in
            let word = words[(owner * perOwner + index) % words.count]
            return Action(id: ActionID(rawValue: "\(id.rawValue).action.\(index)"),
                          title: "\(word.capitalized) \(index) of feature \(owner)", subtitle: "Does \(word)",
                          keywords: [word, "frog", "k\(index)"], symbol: "circle") { _ in }
        }
        return (id, actions)
    }
}

@MainActor
@Suite(.serialized)
struct ActionRegistryPerfTests {
    @Test func registeringAndRemovingEveryFeaturesActions() {
        let sample = sampleActions()
        let durations = Budget.durations(iterations: 10) {
            let registry = ActionRegistry()
            for (owner, actions) in sample { registry.register(actions, owner: owner) }
            precondition(registry.actions.count == 2000)
            for (owner, _) in sample { registry.removeAll(owner: owner) }
            precondition(registry.actions.isEmpty)
        }
        Budget.expect("register + remove 2,000 actions in 20 features", durations, under: 30)
    }

    @Test func listingTheCommandBarsActions() {
        let registry = ActionRegistry()
        for (owner, actions) in sampleActions() { registry.register(actions, owner: owner) }
        let durations = Budget.durations(iterations: 50) {
            precondition(registry.actions(on: .commandBar).count == 2000)
        }
        Budget.expect("actions(on: .commandBar) of 2,000", durations, under: 2)
    }

    @Test func aKeystrokesWorthOfSearch() {
        // A plain case-insensitive match over title, subtitle and keywords: the floor any command bar search builds on.
        let registry = ActionRegistry()
        for (owner, actions) in sampleActions() { registry.register(actions, owner: owner) }
        let queries = ["w", "wi", "win", "wind", "windo", "window", "window 4", "cl", "clip", "frog"]
        let durations = Budget.durations(iterations: 20) {
            for query in queries {
                let needle = query.lowercased()
                let hits = registry.actions(on: .commandBar).filter { action in
                    action.title.localizedStandardContains(needle)
                        || (action.subtitle?.localizedStandardContains(needle) ?? false)
                        || action.keywords.contains { $0.hasPrefix(needle) }
                }
                precondition(!hits.isEmpty)
            }
        }
        // Ten keystrokes per iteration, each under the 16 ms keystroke budget with room for ranking and drawing.
        Budget.expect("10 keystrokes of search over 2,000 actions", durations, under: 10 * 8)
    }

    @Test func lookingUpActionsByID() {
        let registry = ActionRegistry()
        let sample = sampleActions()
        for (owner, actions) in sample { registry.register(actions, owner: owner) }
        let ids = sample.flatMap { $0.1.map(\.id) }.shuffled()
        let durations = Budget.durations(iterations: 5) {
            for id in ids.prefix(500) { precondition(registry.action(id) != nil) }
        }
        // A shortcut firing looks its action up once; 500 lookups is far more than a burst of shortcuts. The registry
        // searches linearly today (about 35 µs per lookup among 2,000 on an M-series Mac); an index would make it O(1).
        Budget.expect("500 action lookups among 2,000", durations, under: 50)
    }
}
