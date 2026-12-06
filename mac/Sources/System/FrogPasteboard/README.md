# FrogPasteboard

The pasteboard service: new copies as they happen, typed reads, Frog's own writes, and pasting into other apps
with a strategy per app family. Features get it from their context as `PasteboardService` and never touch
`NSPasteboard` or `CGEvent` themselves.

```swift
let pasteboard: any PasteboardService = context.service()
```

The composition root builds one `LivePasteboardService()` and registers it under `PasteboardService.self`.

## Clipboard history

```swift
for await copy in pasteboard.changes() {          // watching runs only while this loop runs
    guard copy.isStorable else { continue }       // secrets arrive with kind == .redacted and no content
    store(copy)                                   // text, rtf/html, png/tiff, fileURLs, urls, source app, flags
}
```

- The watch checks `changeCount` every 0.5 s on a background task, and stops when the last stream ends, the Mac
  sleeps, the screen locks or another user's session is in front. Content is read off the main actor, only when
  the count moved.
- Concealed, transient and generated copies (`org.nspasteboard.*`, 1Password 7 and other vendor marks), copies made
  in a password manager, and text that reads like a key or password (`SecretText`) are never read into a snapshot.
- Frog's own writes are not reported, so pasting from history doesn't add the item again. To have history keep
  something Frog produced, write it with `WriteOptions(history: .record)`; it arrives with `.fromFrog`.
- Pasting an item: capture the target **before** the panel opens, then paste and keep the item on the clipboard.

```swift
let target = await pasteboard.captureTarget()     // before showing the panel
// … person picks an entry …
try await pasteboard.paste(entry.content, into: target, options: .keep)
```

## Dictation and Writing

Paste the result, then give the person their clipboard back:

```swift
do {
    try await pasteboard.paste(.text(transcript), into: target, options: .transient)
} catch {
    show(error.localizedDescription)              // the text is still on the clipboard and the message says so
}
```

The previous contents come back after the target has read the paste (shorter after a menu Paste, longer after a
posted ⌘V, longest for Electron), and only if nothing else was copied meanwhile. A concealed original is never put
back. Two pastes in quick succession restore the person's clipboard, not the first result. Restores are not
reported as copies.

Writing's selection fallback (copy the selection when Accessibility can't read it) can send ⌘C the same way:
`try await pasteboard.sendCommand("c", to: target)`.

## Screenshots

```swift
try await pasteboard.write(.image(png: png, tiff: nil), options: WriteOptions(history: .record))
```

## How a paste works

`Paster` runs on its own actor, never on the main one:

1. Accessibility trust; the target is not Frog.
2. Wait until the person lets go of modifier keys (else ⌘V becomes ⌥⌘V).
3. Activate the target, always (a closing non-activating panel can keep keyboard focus), wait until it is frontmost,
   then wait the family's settle time.
4. Refuse if another window came forward, Secure Input is on, or the focused field is a password field. A field
   that Accessibility doesn't show is **not** a reason to refuse: Chrome, Helium, Arc and Electron apps hide their
   fields, and requiring one is what broke pasting there before (commit 06f0510).
5. Press the app's own Edit ▸ Paste through Accessibility, or post ⌘ + the layout's V key.

| Family | Examples | Command | Key route | Settle |
| --- | --- | --- | --- | --- |
| native | TextEdit, Notes, Mail | menu, then ⌘V | to the process | 30 ms |
| chromium | Chrome, Helium, Arc, Brave, Edge | menu, then ⌘V | to the process | 60 ms |
| electron | Slack, VS Code, Cursor, Claude, Notion | menu, then ⌘V | to the process | 80 ms |
| java | JetBrains IDEs, Android Studio | ⌘V only | HID session tap | 150 ms |
| terminal | Terminal, iTerm, Ghostty, Warp | menu, then ⌘V | to the process | 40 ms |

Known bundle IDs choose the family first. For anything else the app's bundle decides: an Electron framework, a framework
with Chromium helpers, or a bundled Java runtime. Every posted event carries `KeyStroke.frogMarker` in
`eventSourceUserData`, so Frog's own event tap can let it through.

## Testing

Tests never touch the general pasteboard or post real events. Use `InMemoryPasteboard` (or
`SystemPasteboard(name:)` for a private named pasteboard), a fake `PasteSystem`, a recording `KeyEventPoster` and
an injected `sleep`. See `Tests/FrogPasteboardTests`.
