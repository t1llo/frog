# FrogInput

The only keyboard input pipeline in Frog. Features never call `NSEvent.addGlobalMonitorForEvents`,
`addLocalMonitorForEvents`, `CGEvent.tapCreate` or `RegisterEventHotKey` themselves: they ask `InputService`.

- **Plain shortcuts** (`register`) go through Carbon `RegisterEventHotKey`. They need no permission, and macOS never
  disables them.
- **Gestures** (`subscribe`) need the single `CGEventTap`. It runs on its own thread ("Frog keyboard input") with
  its own run loop, and exists only while at least one gesture subscription does. The callback compares each event
  with an immutable snapshot of the subscriptions (`GestureRecognizer`), decides whether to swallow it, and queues any
  match on an `AsyncStream`. Your handler runs on the main actor after the callback has returned.

Everything returns an `InputSubscription`. A dropped token cancels at once, so keep it for as long as you want the input. Call `cancel()` or let it go
to stop. Release them all in `stop()`.

## Getting the service

```swift
// Composition root (FrogApp)
services.register((any InputService).self, LiveInputService())

// A feature
let input: any InputService = context.service()
// A feature test
let input = FakeInputService()
```

## Shortcuts

```swift
var tokens = Set<InputSubscription>()

do {
    try input.register(settings.shortcut, for: "clipboard.open") { [weak self] in self?.open() }
        .store(in: &tokens)
} catch {
    // ShortcutError: .reservedBySystem, .takenByFrog(id), .takenByAnotherApp, .needsModifier, ...
    model.shortcutProblem = error.description   // a sentence for the settings page
}

// Press and release, e.g. to dictate while a regular shortcut is held
try input.register(combo, for: "dictation.toggle",
                   onPress: { [weak self] in self?.startRecording() },
                   onRelease: { [weak self] in self?.stopRecording() })
    .store(in: &tokens)
```

Rules: Command, Option or Control is required, except for F-keys. ⌘C, ⌘V, ⌘X, ⌘Z and ⌘A are refused. So is Fn (use
a gesture for it), and so is any shortcut that System Settings › Keyboard Shortcuts has turned on. A combo another
Frog action holds throws `.takenByFrog`. `validate(_:for:)` checks all of this without registering, and
`owner(of:)` tells who holds a combo.

Settings pages use the recorder. It is a thin wrapper around KeyboardShortcuts' recorder. While it records, it
suspends Frog's shortcuts so the keys reach it, and it refuses combos that `validate` rejects:

```swift
ShortcutRecorder($settings.shortcut, for: "clipboard.open", input: input)
```

## Gestures

```swift
// Hold-to-talk on Fn (or .rightOption, .command = either Command key, ...)
input.subscribe(.hold(.function)) { [weak self] event in
    switch event {
    case .holdBegan: self?.startRecording()
    case .holdEnded(let duration): duration < .milliseconds(200) ? self?.discard() : self?.finish()
    case .holdCancelled: self?.discard()   // another key joined (Option-E for é), or the tap was reset
    default: break
    }
}.store(in: &tokens)

// Double-tap Right Command
input.subscribe(.doubleTap(.rightCommand, interval: .milliseconds(300))) { _ in toggle() }
    .store(in: &tokens)

// ⌘-Tab-style window switcher (here ⌥Tab)
input.subscribe(.switcher(keyCode: 48, modifiers: .option)) { [weak self] event in
    guard case .switcher(let step) = event else { return }
    switch step {
    case .began(let backwards): self?.show(backwards: backwards)
    case .step(let backwards): self?.select(next: !backwards)   // Tab again, held Tab repeats, Shift reverses
    case .move(let arrow): self?.move(arrow)
    case .key(let code): self?.handle(code)                     // Q, W ... during the session
    case .commit: self?.activateSelection()                     // modifier released or Return
    case .cancel: self?.hide()                                  // Escape, or the tap was reset
    }
}.store(in: &tokens)

// Close a panel on the next Escape (one-shot; the newest subscriber gets it)
escapeToken = input.subscribe(.nextEscape) { [weak self] _ in self?.close() }
```

Behaviour worth knowing:

- Modifier events are never swallowed, because holding one back leaves it stuck in other apps. Holds and double taps
  only watch. A switcher session swallows every key pressed during the session, plus their repeats and releases.
  `.nextEscape` swallows the Escape it takes.
- Missed releases are expected: the tap can be disabled, another app can take the keyboard, and Secure Input hides
  keys. Every event's flags are checked against the modifiers Frog believes are down. A modifier that is no longer
  in them counts as released (`.holdEnded`, or `.commit` for a session).
- If macOS disables the tap (`tapDisabledByTimeout` / `ByUserInput`), it is re-enabled in the callback. Open holds
  and sessions end as `.holdCancelled` / `.cancel`, the event is logged, and `status.tapDisabledCount` goes up.
- Frog's own synthetic keys pass untouched and never match: events posted by this process, and events whose
  `eventSourceUserData` is `0x46524F47` ("FROG", `TapContext.frogEventMarker`, the same value as FrogPasteboard's
  `KeyStroke.frogMarker`).
- Without Accessibility permission the tap can't exist. `.nextEscape` still works through a registered Escape key,
  and the other gestures stay silent until permission arrives (the service checks every 2 s, only in that state).

## Status

`input.status` is `@Observable`:

| Property | Meaning |
| --- | --- |
| `permission` | `.unknown` (no gesture asked yet), `.granted`, `.missing`; `input.requestPermission()` prompts |
| `tap` | `.off` (no gestures), `.running`, `.unavailable` |
| `secureInput` | `SecureInputState?`: who holds Secure Keyboard Entry (a password field); gestures hear nothing meanwhile |
| `gesturesWork` | `tap == .running && secureInput == nil` |

Secure Input is checked when the tap starts, when the frontmost app changes, and after the tap was disabled. Nothing
polls. `SecureInputState.isEnabled` gives a fresh answer at any time.

## Tests

`GestureRecognizer` is pure: tests feed it `KeyEvent` literals (see `Tests/FrogInputTests`). `LiveInputService` is
tested with a fake Carbon backend and a fake tap, and its tap context is fed events directly. No test posts a key or
installs a tap.
