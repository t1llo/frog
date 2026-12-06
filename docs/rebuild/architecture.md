# Frog, rebuilt: architecture

This is the blueprint for rebuilding Frog from scratch now that we know what it should be. It replaces the
plugin platform with a small, fast utility that does fifteen things well.

## What Frog is

A menu bar app for one person's Mac. It has:

| Group | Features |
| --- | --- |
| Text | Writing, Explain, Dictation |
| Keyboard | Command bar, Shortcuts, Clipboard history |
| Windows | Window switcher (switching windows instead of apps, and a searchable window list), Window management |
| Status | System monitor, LLM usage, Stay awake, Hidden bar |
| Tools | Screenshots, App cleaner |
| Shared | Model management (speech and language models, cloud providers), Settings |

Gone: the plugin platform and its permissions, the community directory and plugin web pages, the `frog` CLI and
agent socket, Phone, Notes, Scripts, Documents and Onboarding as a separate flow.

## Why the current app is slow and buggy

These come from the code, not from Swift:

1. **One god object.** `AppModel` is 1,720 lines, an `ObservableObject` with 17 `@Published` properties that 51
   files depend on. Any change, such as `status` or `isProcessing`, re-evaluates every SwiftUI view that observes it.
   Every feature reaches into it, so a change in one feature breaks another.
2. **A platform nobody uses.** Plugin runtime, capability checks, permission manifests, a web host, an agent
   server and a CLI sit between every feature and the system. All of them start, observe and get tested.
3. **Many separate input hooks.** Eight files install their own global or local event monitors, and the window
   switcher has its own event tap. They compete, run on the main thread, and when one is slow, macOS disables
   the tap ("the switcher stopped working").
4. **Accessibility calls on the main thread.** Asking a hung or busy app (Chrome, Electron) for its windows or
   selection blocks for up to the system timeout. A timeout is set in only some places.
5. **Panels built on demand.** The command bar, switcher and clipboard panels build SwiftUI hierarchies when the
   shortcut fires, so the first frame comes late.
6. **Heavy models in the app process.** WhisperKit, FluidAudio and MLX live in the main process: hundreds of MB
   resident, long loads, and a model crash takes Frog down with it.

The rebuild fixes each of these by design (see "Rules" below).

## Language and UI framework

**Swift 6.2 (strict concurrency), AppKit shell, SwiftUI content.** Minimum macOS 26.

| Option | Verdict |
| --- | --- |
| **Swift + AppKit + SwiftUI** | **Chosen.** Every system API Frog needs (Accessibility, event taps, ScreenCaptureKit, IOKit, IOPM, NSStatusItem, Speech, Foundation Models) is first class. The fastest local speech and language runtimes (SpeechAnalyzer, FluidAudio on the Neural Engine, MLX) are Swift. Liquid Glass and system controls come free. |
| Rune (Rust, GPU UI) | Not now. Six weeks old, pre-release, pinned `dev` revisions with nine patched crates, no outside PRs. It covers the shell (tray, global shortcuts, non-activating panels, login item) but none of the macOS internals that are most of Frog's code, and none of the Apple ML stack. Worth it only if Frog needs Windows or Linux. |
| Tauri / Electron | No. A web view per panel is exactly the latency we're removing. |
| Rust core + Swift UI | No. Two languages and an FFI boundary for a single-platform app, and the hard parts (AX, ML) would stay in Swift anyway. |

Why macOS 26 as the minimum: it brings the `SpeechAnalyzer` speech API and the Foundation Models framework, which
together replace most of the downloaded models, and lets us drop every macOS 14 and 15 workaround. macOS 27 adds
image input and cloud models to Foundation Models; use those behind `if #available`.

## Project layout

One Swift package in `mac/`, split into small modules, and a build script that assembles the signed app bundle
with the XPC service inside (as the old app's `scripts/build-app.sh` does). No Xcode project: `swift build` and
`swift test` are the whole loop, for people and agents alike. Lower modules never import higher ones; features
never import each other.

```
mac/
  Package.swift
  scripts/build-app.sh         Frog Next.app: Info.plist, entitlements, FrogInference.xpc, signing
  Sources/
    FrogCore/                  Feature, FeatureHost, ActionRegistry, SettingsStore, Services, Log, Perf
    FrogKit/                   design tokens, surfaces, controls, prebuilt floating panels
    FrogStorage/               GRDB database: clipboard history, usage, run history
    System/                    one module per system service, each behind a protocol
      FrogInput                the only event tap + Carbon hotkeys
      FrogAccessibility        AX on a background executor with timeouts
      FrogWindows              warm window list, focus, move/resize, layouts, spaces
      FrogPasteboard           change watcher, typed reads, paste with per-app strategies
      FrogSelection            read/replace selected text
      FrogCapture              ScreenCaptureKit
      FrogPower                IOPM assertions, lid, battery
      FrogSensors              CPU, memory, disk, network, GPU, temperature
      FrogMenuBar              status items, Hidden bar separator
      FrogApps                 installed apps, bundle leftovers, trash
    FrogIntelligence/          model catalog and management, LLM and speech clients (XPC proxies)
    Features/                  WritingFeature, ExplainFeature, DictationFeature, CommandBarFeature,
                               ShortcutsFeature, ClipboardFeature, WindowSwitcherFeature,
                               WindowManagementFeature, SystemMonitorFeature, LLMUsageFeature,
                               StayAwakeFeature, HiddenBarFeature, ScreenshotsFeature, AppCleanerFeature
    FrogApp/                   composition root: builds services, registers features, settings window
    FrogInference/             XPC service: loads and runs speech and language models
  Tests/                       a test target per module, plus FrogPerfTests for the budgets
```

## The core contracts

### Feature

Every feature is one module that exposes one type:

```swift
@MainActor
protocol Feature: AnyObject {
    static var id: FeatureID { get }
    static var info: FeatureInfo { get }          // name, symbol, group, one-line description
    associatedtype Settings: FeatureSettings      // Codable, Sendable, has defaults
    init(context: FeatureContext)                 // services it needs, its settings, the action registry
    func start() async                            // register actions/hotkeys, begin observing
    func stop() async                             // undo all of it; nothing keeps running
    var settingsView: AnyView { get }             // its page in the settings window
}
```

`FeatureContext` hands out only the services the feature lists, as protocols, so a test builds a feature with fakes
in one line. A switched-off feature is never constructed.

### Actions

Features publish what they can do as `Action`s (`id`, title, keywords, symbol, `run(input) async throws`). The
`ActionRegistry` feeds the command bar and Shortcuts. That's how features cooperate without importing each other:
the command bar lists "Explain selection" without knowing Explain exists.

### Settings

One `Codable` struct per feature, stored together in `~/Library/Application Support/Frog/settings.json` with a
schema version and per-feature migrations. `SettingsStore` is `@Observable`, writes debounced and atomically, and
each feature observes only its own slice. Secrets (API keys) go in the Keychain. No TOML parser, no
`UserDefaults` scattered through the code.

### State

`@Observable` (Observation framework) everywhere, never `ObservableObject` or Combine. Each feature owns its own
small model. Views read only the properties they show, so a ticking CPU meter re-renders the meter and nothing else.

## Rules that keep it fast and stable

1. **The main thread only draws.** System calls, AX queries, file and database work, and model calls run in actors
   or on background executors. The main actor gets finished values.
2. **One input pipeline.** `InputService` owns the single `CGEventTap` on its own thread with its own run loop.
   Plain shortcuts use Carbon `RegisterEventHotKey` (no Input Monitoring permission, never disabled by the
   system). The tap handles only what needs it: ⌘-Tab-style holds, modifier taps for dictation, Escape to cancel.
   The tap callback only matches and enqueues; it never does work, so macOS never times it out. The service
   watches for `tapDisabledByTimeout` and re-enables, and logs it.
3. **Every AX call has a timeout.** `AccessibilityService` sets `AXUIElementSetMessagingTimeout` (250 ms) on every
   element, runs on its own executor, and caches per-app results with invalidation from AX observers. A hung app
   can make one answer late, never Frog.
4. **Panels exist before you ask.** The command bar, switcher and clipboard panels are created once at launch
   (hidden `NSPanel`s, non-activating, with their SwiftUI content mounted). A shortcut only fills in data that is
   already prepared (window list kept warm by AX observers, clipboard rows from memory) and orders the panel front.
5. **Models live outside the app.** `FrogInference` is an XPC service that loads and runs speech and language
   models. The app stays small, a model crash restarts the service instead of Frog, and unloading a model really
   frees its memory. Apple's own models (SpeechAnalyzer, Foundation Models) need no service: the OS hosts them.
6. **Nothing polls when nothing is shown.** Sensors sample only while the System monitor's menu bar item or page is
   visible, at the rate it shows. Clipboard history uses `NSPasteboard.changeCount` on a 0.5 s background timer
   that pauses on sleep and screen lock. LLM usage refreshes on a schedule and when its popup opens.
7. **Budgets, measured.** `os_signpost` around launch, shortcut→panel, dictation stop→text, and command bar
   keystroke→results. A perf test target fails CI when a budget breaks:

   | Path | Budget |
   | --- | --- |
   | Launch to menu bar item | < 300 ms |
   | Shortcut to panel visible | < 50 ms |
   | Command bar keystroke to results | < 16 ms |
   | Dictation stop to text pasted (10 s of speech) | < 500 ms |
   | Memory at idle, no model loaded | < 80 MB |
   | CPU at idle, panels closed | ~0 % |

## Libraries

Few, current, each earning its place.

| Need | Choice | Notes |
| --- | --- | --- |
| Updates | [Sparkle 2](https://github.com/sparkle-project/Sparkle) | As today: Developer ID, notarized, EdDSA-signed appcast. |
| Shortcut recorder | [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) | Recorder UI and Carbon registration; `InputService` wraps it. |
| Database | [GRDB](https://github.com/groue/GRDB.swift) | SQLite + FTS5 for clipboard history, usage logs, run history. Fast search, real migrations. |
| Speech, default | Apple `SpeechAnalyzer` / `SpeechTranscriber` | Built in, no download, streams. On English it beats Whisper Small for both speed and accuracy. |
| Speech, best quality | [FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet TDT v3) | Runs on the Neural Engine; 25 languages. In `FrogInference`. |
| Speech, other languages | WhisperKit, optional | Only if a language neither of the above covers is needed. Otherwise drop it. |
| Language model, default | Apple Foundation Models | On-device, no download, structured output. Enough for rewrite, fix grammar, short explanations. |
| Language model, larger local | [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) | Qwen-class models in `FrogInference`, for when the system model isn't good enough. |
| Language model, cloud | Plain `URLSession` clients for Anthropic, OpenAI, Gemini, OpenRouter | Streaming, one small protocol. No SDK dependency. |
| Collections | swift-collections | `OrderedDictionary`, `Deque` for history. |

Not used: Combine, TCA, swift-dependencies (constructor injection is enough), a TOML parser, web views.

## Features on the architecture

| Feature | Services | Notes |
| --- | --- | --- |
| Writing | Selection, Intelligence, Input | Rule → model → replace selection; result bubble panel prebuilt. |
| Explain | Selection, Intelligence | Answer panel streams tokens. |
| Dictation | Input, Intelligence, Pasteboard | Hold-to-talk or toggle; mic stays closed until the key is pressed; text delivered through Pasteboard's paste strategies. |
| Command bar | ActionRegistry, Apps | Fuzzy search over actions, apps and settings in memory. |
| Shortcuts | Input, ActionRegistry | Any action on any key. |
| Clipboard history | Pasteboard, Storage | FTS search; secrets (password managers' concealed types) never stored. |
| Window switcher / management | Window, Accessibility, Input | One warm window list shared through `WindowService`. |
| System monitor | Sensor, MenuBar | Samples only while visible. |
| LLM usage | Storage, network | Reads Claude/Codex/etc. usage; renders menu bar meter. |
| Stay awake | Power, MenuBar | |
| Hidden bar | MenuBar | |
| Screenshots | Capture, Pasteboard | |
| App cleaner | Apps | Moves to Trash only, never deletes. |

## How the rebuild runs

A new tree next to the old one, so the current app keeps working until the new one replaces it.

1. **Skeleton.** The package, `FrogCore` contracts, `FrogKit` tokens ported from today's design
   system, settings window, menu bar item, perf signposts and the perf test target, CI.
2. **System services.** `InputService`, `AccessibilityService`, `PasteboardService`, `WindowService` with tests and
   fakes. Port the hard-won knowledge from today's code (Chromium accessibility reset, Electron paste,
   secure input), not the code structure.
3. **Keyboard features.** Command bar, Shortcuts, Clipboard history. Check the budgets.
4. **Windows.** Window switcher, window management.
5. **Intelligence.** `FrogInference` XPC, model catalog and management page, providers; then Writing, Explain,
   Dictation.
6. **Status and tools.** System monitor, LLM usage, Stay awake, Hidden bar, Screenshots, App cleaner.
7. **Switch over.** Migrate settings and clipboard history from the old app on first launch, ship through the same
   Sparkle feed, delete the old tree.

Each step ends with the app running on the MacBook, its budgets measured, and its tests green.
