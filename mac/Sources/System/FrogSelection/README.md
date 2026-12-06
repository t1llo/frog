# FrogSelection

Reads and replaces the selected text in any app, for Writing and Explain. Features get it from their context and never
touch another app's selection, the clipboard or Accessibility themselves.

```swift
let selection: any SelectionService = context.service()
```

The composition root registers one `LiveSelectionService(accessibility:pasteboard:)` under `(any SelectionService)`,
over the registered Accessibility and pasteboard services (`FrogApp/LiveServices/Selection.swift`). Building it is
cheap: nothing observes or polls until a feature captures or watches.

## Capture

Call it right after the shortcut fired, before showing a panel (a panel that takes focus would change what is
selected):

```swift
do {
    let selection = try await selection.capture(CaptureOptions(includeContext: true))   // Explain
    show(panelAt: selection.bounds)            // Cocoa coordinates; nil: open at the pointer
} catch {
    show(error.localizedDescription)           // SelectionError: a sentence to show as it is
}
```

What happens, in order:

1. Accessibility trust; an app in front that is not Frog.
2. Wait up to 2 s for the shortcut's modifier keys to be let go (a Carbon hot key fires while ⌘ may still be down).
3. **Accessibility.** The focused element's selected text and range (`.accessibility`), else a web view's selected
   text markers, looked for up to eight parents up (`.textMarkers`: Safari, Mail, WebKit views). A password field is
   refused (`.secureField`) and never copied either. A caret in a text field is `.noSelection` and is not copied (VS
   Code and others would copy the whole line). `maxCharacters` is checked before any text is fetched.
4. An app whose selected text and selected range disagree (Notes with attachments, Word) is treated as not showing
   its selection: copying is safer than a wrong range.
5. **Copy** (`.copy`, when `allowCopy`): ⌘C or the app's Edit ▸ Copy through FrogPasteboard (it activates, waits for
   modifiers and refuses password fields and Secure Input), then the clipboard is put back at once:
   - only a fresh change counts; apps that clear first and write later get 1.2 s;
   - the original is put back only if the clipboard still shows the copy (anything copied meanwhile wins);
   - a paste restore still waiting (Writing pasted a moment ago) is taken over, so the person's own clipboard comes
     back, not the last result;
   - a late answer (a busy app answering after Frog gave up) is undone for 5 s, unless the person typed, clicked or
     switched apps since;
   - copied text marked concealed or transient is refused, and VS Code's "whole line" copy is `.noSelection`.

A `Selection` carries the text, the app (pid, bundle id, name, `AppFamily`), the method, the element and range or
marker range, `bounds` and `endBounds` (Cocoa coordinates, checked against the displays; the last character when the
selection is taller than half its screen), `bubbleAnchor`, `editable` (`.editable`, `.readOnly`, `.unknown`), the
context and document address when asked, the paste target (app and front window) and a `fingerprint` that tells two
reads of the same selection apart without keeping the text.

`read(maxCharacters:)` reads through Accessibility only (no clipboard, no waiting) for looking without being asked.

## Replace

```swift
do {
    try await selection.replace(captured, with: result)
} catch {
    show(error.localizedDescription)   // notEditable, selectionChanged, replaceUnverified: the result is on the clipboard
}
```

1. Refuses read-only text (`.notEditable`; a terminal's selection is its scrollback).
2. Checks the selection is the one that was read: same focused element, same range, same text; a marker selection's
   text and start; a copied selection is **copied again and compared** right before the paste (window identity
   alone does not prove the selection). Otherwise `.selectionChanged`.
3. **Accessibility write** (`AXSelectedText`) only for a native app's own text field, text area or combo box, outside
   web content, whose selected text is settable, and not Office, LibreOffice or iWork (`ReplacePlan`). The result is
   read back (`ReplaceVerification`): the new text in place and the character count as expected. If the app changed
   nothing, it is pasted instead; if it changed something else, or did not answer in time, Frog stops
   (`.replaceUnverified`) rather than risk inserting the text twice.
4. **Paste** with FrogPasteboard's family strategy (Chromium, Electron, Java, terminals, native), with the clipboard put
   back once the app has read it. A selection whose editability is `.unknown` (Chromium and Electron hide their fields)
   is pasted only when the focused element takes typing or the app's Edit ▸ Paste is enabled.

Why not always Accessibility: Chromium and Electron report `AXSelectedText` writes as done without editing; web pages
that track their fields (React) put the old text back; Java apps and Office don't edit what you see.

## Watching (a selection bubble)

```swift
for await change in selection.changes(SelectionWatcher.Options(maxCharacters: 4_000)) {
    switch change {
    case .selected(let selection): showBubble(at: selection.bubbleAnchor)   // Cocoa coordinates
    case .cleared: hideBubble()
    }
}
```

- Observes only while a stream is iterated: an Accessibility observation of the app in front (`AXSelectedTextChanged`,
  `AXFocusedUIElementChanged`), moved with app activations. Frog itself is never observed.
- Debounced: reads 300 ms after the last change, and only once the left mouse button and Shift are up (a drag or a
  Shift-arrow selection still in progress). Reads through Accessibility only, never copies, never sees typed keys.
- Reports each selection once (by fingerprint); `.cleared` when it is deselected, the app changes, Secure Input comes
  on, or the app is excluded (password managers by default).
- Chromium and Electron apps hide their selection, so nothing is offered there.
- `WatchDecision.isTooShort` is the old bubble's "one character or only punctuation" rule.

## Tests

`Tests/FrogSelectionTests` run against fakes only (`FakeAX`, `FakeClipboard`, `FakeSystem`, `FakeEvents`, a manual
sleeper): the read paths, bounds conversion, capture's fallback order, clipboard restore and takeover, late answers,
secret refusal, replace routes and read-back verdicts, and the watcher's debounce and subscription. Features use
`FakeSelectionService` (set what `capture` and `replace` answer, read `replacements`, `send` changes).

## Clipboard history

The ⌘C fallback wraps its copy and restore in `PasteboardWatcher.beginOwnChanges()`/`endOwnChanges()` (through
`LiveSelectionClipboard.pauseHistory()`/`resumeHistory()`), so the selection Frog copies never reaches clipboard
history.
