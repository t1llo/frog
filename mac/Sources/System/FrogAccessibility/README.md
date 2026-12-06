# FrogAccessibility

Every Accessibility (AX) call Frog makes on other apps, off the main thread and bounded in time
(architecture.md, rule 3).

## What it guarantees

- **Own thread.** `LiveAccessibilityService` is an actor whose executor is one dedicated thread with a run loop
  (`AXRunLoopExecutor`). Every call and every observer callback runs there. `await` it from anywhere.
- **Timeout on every element.** Each `AXElement` it hands out has `AXUIElementSetMessagingTimeout` set
  (`Configuration.timeout`, 250 ms by default), including elements inside values (windows, focused element)
  and in notifications.
- **Circuit breaker per app.** An app that times out is skipped by reads for 2 s, doubling on each timeout in a
  row up to 30 s (`ResponsivenessBreaker`); a read then throws `.unresponsive(pid:)` at once. After the cooldown one
  call goes through as a probe. Writes and actions (move, raise) are what the person asked for and always go
  through. `isUnresponsive(pid)` lets callers put such apps last.
- **Swift errors.** Every method throws only `AccessibilityError` (`notTrusted`, `timedOut`, `unresponsive`,
  `invalidElement`, `unsupported`, `noValue`, `typeMismatch`, `failed`). `isAbsent` and `isUnresponsive` group them.

## Using it

Register one instance in the composition root and hand features the protocol:

```swift
let ax = LiveAccessibilityService()
services.register((any AccessibilityService).self, ax)
```

Typed reads and writes:

```swift
let ax: any AccessibilityService = context.service()
guard let window = try await ax.focusedWindow(of: pid) else { return }
let title = try await ax.value(.title, of: window)          // nil when absent
let frame = try await ax.frame(of: window)                  // position + size, one round trip
try await ax.setFrame(frame.offsetBy(dx: 10, dy: 0), of: window, resize: false)
try await ax.perform(.raise, on: window)
let field = try await ax.read(.focusedUIElement, of: ax.application(pid))
let text = try await ax.read(.stringForRange, CFRange(location: 0, length: 200), of: field)
```

Attributes without a static member: `AXAttribute.string("AXPlaceholderValue")`, `.bool(...)`, `.element(...)`,
`.opaque(...)` (text markers), and parameterized ones with `AXParameterizedAttribute.marker(...)`.

Notifications arrive as an `AsyncStream`:

```swift
let observation = try await ax.observe(pid: pid)
try await ax.watch(ax.application(pid), for: [.windowCreated, .focusedWindowChanged], in: observation)
for await event in observation.events { ... }   // cancel with ax.cancel(observation) or by dropping the stream
```

Permission: `AccessibilityPermission.isTrusted`, `.requestWithPrompt()`, `.settingsURL`, `.changes()`.

## Chromium and Electron

See `ChromiumAccessibility`. Frog never switches an app's full accessibility mode on (it slows the app for as long
as it runs). `resetAccessibilityMode(pid:)` switches it off, for the one-time reset of apps Frog 1.0.31–1.0.33
switched on. `setFrame` switches `AXEnhancedUserInterface` off for the move and back on after. Chromium accepts
`AXSelectedText` writes without editing: replace text by pasting.

## Tests

`Tests/FrogAccessibilityTests`: the breaker, error mapping, the executor (runs off the main thread, in order),
value conversion, Chromium detection. Code that uses AX is tested against fakes of its own narrow protocol (see
FrogWindows' `WindowSource` and `WindowFrameAccess`), never against real apps.
