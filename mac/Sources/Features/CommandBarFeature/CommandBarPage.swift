import FrogCore
import FrogInput
import FrogKit
import Observation
import SwiftUI

/// What the page shows that is not a setting.
@MainActor
@Observable
final class CommandBarPageState {
    /// Why the shortcut could not be registered, as a sentence.
    var shortcutProblem: String?
}

/// The command bar's page: its shortcut, which rows it lists, and what it learned.
struct CommandBarPage: View {
    let settings: SettingsBox<CommandBarSettings>
    let state: CommandBarPageState
    let input: any InputService
    let setShortcut: (KeyCombo?) -> Void
    let setLearning: (Bool) -> Void
    let resetRanking: () -> Void

    var body: some View {
        FrogPage {
            FrogSection("Shortcut") {
                FrogRow("Open the command bar", caption: state.shortcutProblem) {
                    ShortcutRecorder(Binding(get: { settings.value.shortcut }, set: { setShortcut($0) }),
                                     for: CommandBarFeature.openAction, input: input)
                }
            }
            FrogSection("Show", footer: "Commands are what your other features offer, such as Explain or the window layouts.") {
                source("Applications", caption: "Installed apps", \.applications)
                source("Commands", caption: "Actions of your Frog features", \.commands)
                source("System Settings", caption: "Every settings pane and permission", \.systemSettings)
                source("Mac commands", caption: "Lock, sleep, restart and the Finder folders", \.system)
                source("Files", caption: "Spotlight results and recent documents", \.files)
                source("Calculator", caption: "Arithmetic and unit conversions, such as 12 mi to km", \.calculator)
                source("Emoji", caption: "A few common emoji to copy", \.emoji)
            }
            FrogSection("Ranking") {
                FrogRow("Learn from your choices", caption: "Rows you pick for what you type move up. Kept on this Mac") {
                    Toggle("", isOn: Binding(get: { settings.value.learnChoices }, set: { setLearning($0) }))
                        .labelsHidden().toggleStyle(.frogSwitch)
                }
                FrogRow("Reset ranking", caption: learnedCaption) {
                    Button("Reset") { resetRanking() }
                        .buttonStyle(.frog())
                        .disabled(settings.value.choices.count == 0)
                }
            }
        }
    }

    private var learnedCaption: String {
        switch settings.value.choices.count {
        case 0: "Nothing learned yet"
        case 1: "Frog remembers 1 choice"
        case let count: "Frog remembers \(count) choices"
        }
    }

    private func source(_ title: String, caption: String, _ path: WritableKeyPath<CommandBarSettings.Sources, Bool>) -> some View {
        FrogRow(title, caption: caption) {
            Toggle(title, isOn: Binding(get: { settings.value.sources[keyPath: path] },
                                        set: { settings.value.sources[keyPath: path] = $0 }))
                .labelsHidden().toggleStyle(.frogSwitch)
        }
    }
}
