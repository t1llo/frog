# Building a Frog feature

How every feature of the rebuilt Frog is made. Read [architecture.md](architecture.md) first; this is the
practical part. The package is `mac/`.

## The shape

A feature is one module in `mac/Sources/Features/<Name>Feature/` exposing one `@MainActor final class
<Name>Feature: Feature` (the placeholder already declares its `FeatureInfo`; keep its id, which is also the
settings key). Its tests live in `mac/Tests/<Name>FeatureTests/`.

```swift
@MainActor
public final class ClipboardFeature: Feature {
    public static let info = FeatureInfo(id: "clipboard", …)
    private let context: FeatureContext
    private let settings: SettingsBox<ClipboardSettings>
    private var subscriptions: [InputSubscription] = []

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(ClipboardSettings.self)
    }

    public func start() async {            // quick: heavy work goes to a Task
        let input = context.service((any InputService).self)
        context.actions.register([…], owner: Self.info.id)
        …
    }

    public func stop() async { subscriptions.forEach { $0.cancel() }; subscriptions = [] … }

    public func settingsView() -> AnyView { AnyView(ClipboardPage(model: model)) }
}
```

- **`init` must be cheap.** `start()` must return fast: no disk scans, no model loads, no AX walks on the main actor.
- **`stop()` undoes everything:** shortcuts, gesture subscriptions, menu bar items, panels, timers, tasks, observers.
  After `stop()` the feature holds nothing and nothing of it runs. Features can be switched on and off repeatedly.
- **Never import another feature.** Offer work to others through `Action`s in the `ActionRegistry`; the command
  bar and Shortcuts find them there.

## What you get

| Need | Use |
| --- | --- |
| Settings | A `FeatureSettings` struct (every field has a default; decode leniently) via `context.settings(T.self)` → `SettingsBox<T>`, `@Observable`, saved automatically on change. |
| Global shortcut for the feature's main action | Store a `KeyCombo?` in your settings; in `start()` call `input.register(combo, for: actionID, onPress:onRelease:)`; show `ShortcutRecorder` (FrogInput) on your page; re-register when it changes. Conflicts come back as `ShortcutError` with a sentence to show. |
| Holds, double taps, ⌘-Tab-style sessions, Escape | `input.subscribe(.hold / .doubleTap / .switcher / .nextEscape, handler:)` (FrogInput README). |
| Panels opened by a shortcut | FrogKit `PrebuiltPanel`: build it in `start()`, `show()`/`hide()` later. Never build SwiftUI hierarchies on the shortcut path. |
| A menu bar item with a popup | FrogMenuBar `MenuBarItem(id:label:popup:)`, `isVisible = true` in `start()`, `false` in `stop()`. |
| Pages | FrogKit `FrogPage { FrogSection("…") { FrogRow("…", caption: "…") { control } } }`, `FrogSwitch`, dropdowns, `ShortcutBadge`, `FrogMeter`, `FrogEmptyState`. The window toolbar already shows your name, summary and on/off switch. |
| Services | `context.service((any InputService).self)`, `(any PasteboardService)`, `(any AccessibilityService)`, `(any WindowService)`, `(any AppsService)`, `StorageProvider` (actor; `try await provider.clipboard()` etc.). Each service folder's README says how to use it. |
| Logging and timing | `context.log`, `Perf.measure("…")` around budgeted paths (shortcut to panel < 50 ms). |

## Rules

1. The main actor only draws. Reads of the system, files, the database and other apps happen off it.
2. Port behaviour from the old app (`native/`) faithfully, including its hard-won fixes and its look; drop only
   what existed for the plugin platform, agents, Phone, Notes or Scripts.
3. Everything user-visible is tested where it can be without a screen: models, parsing, search, ranking, state
   machines, settings decoding (including old/partial/garbage JSON), start/stop/start cycles leaving nothing behind.
   Use the services' fakes (`FakeInputService`, `InMemoryPasteboard`, `StorageProvider.inMemory()`, fake
   window sources). No test may post real events, touch the real pasteboard, move real windows or show windows on
   screen.
4. No warnings. Swift 6 strict concurrency, `ExistentialAny`, internal imports by default.
5. Write copy in the old app's voice: short, plain, sentence case, no trailing full stop on summaries.

## Working alongside other agents

Several agents work in one checkout at once. Edit only the paths you were given. Never edit `mac/Package.swift`,
`mac/Sources/FrogCore`, `mac/Sources/FrogKit` or another module; put what you need in your final report.
Build with your own scratch path (`--scratch-path`) and `--target`; if another module is mid-edit and breaks
`swift test`, run your tests in a throwaway package in the scratchpad that symlinks the modules you need, or retry.
Don't launch Frog Next, don't commit.
