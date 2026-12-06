# FrogCapture

Screenshots and screen recordings as macOS's own screenshot tool makes them (⇧⌘3, ⇧⌘4, ⇧⌘5), and ScreenCaptureKit
images of windows and displays. Features get it from their context as `CaptureService` and never touch FSEvents,
`com.apple.screencapture` or ScreenCaptureKit themselves.

```swift
let capture: any CaptureService = context.service()
```

The composition root builds one `LiveCaptureService()` and registers it under `CaptureService.self`. Building it
starts nothing.

## New screenshots

```swift
watch = Task {
    for await file in capture.captures() {        // watching runs only while this loop runs
        guard file.kind == .screenshot else { continue }
        copy(file.url)                            // fully written by now
    }
}
// stop(): watch?.cancel()                         // the last stream to end stops the watch
```

- **Where.** The save folder is read from `com.apple.screencapture location` (Screenshot ▸ Options ▸ Save to; the
  Desktop when unset or gone). The preferences plist is watched with a vnode source, so a new folder is followed
  at once; it is also read again whenever a screenshot appears in the temporary folder, since `cfprefsd` can write
  its file late. `location()` also says where macOS sends screenshots (`screenshotTarget`: `file`, `clipboard`,
  `preview`…); Frog sees only those saved as files.
- **Twice.** macOS writes a screenshot first to `$TMPDIR/TemporaryItems/NSIRD_screencaptureui_…/` while its
  thumbnail floats, then to the save folder when the thumbnail goes away (at once when the thumbnail is off). Each
  copy is reported once, with `isTemporary` and the same `name` and `finalURL`; a consumer that wants the screenshot
  once keys on `finalURL`. The temporary file disappears when macOS moves it, so never hand its URL to another app.
- **What counts.** An image in screencaptureui's temporary folder; in the save folder a file with the
  `kMDItemIsScreenCapture` mark macOS puts on every screenshot and recording (or, until the mark is written, a name
  macOS gives: "Screenshot 2026-…", "Bildschirmfoto 2026-…", or the `name` preference). Hidden files (macOS writes
  `.Screenshot …` and renames it), other images and files older than a minute never count. Recordings count only in
  the save folder, where macOS moves them when finished. Rules: `CaptureRules`, all pure.
- **Fully written.** A file's first event can come while it is still being written. A PNG or JPEG is ready as soon as
  its closing marker is there; other formats once their size holds still between two looks 100 ms apart (and ImageIO
  reads the image whole). A screenshot gets 5 s, a recording 30 s; a file that is moved away is given up at once and
  tried again on its next event.
- **Idle cost.** FSEvents on two folders and one vnode source, on background queues; nothing polls. Only
  `TemporaryItems` is watched, not all of `$TMPDIR`, so other apps' temporary files don't wake Frog.

`latestScreenshot()` is the newest marked screenshot in the save folder, for "Copy the latest screenshot".

## Window and display images

```swift
let image = try await capture.captureWindow(windowID, options: ImageCaptureOptions(maxPixelSize: CGSize(width: 640, height: 400)))
let previews = try await capture.captureWindows(ids, options: options)   // one shareable-content fetch for all
```

Screen Recording is asked for only on the first capture (`CaptureError.permissionDenied` after that, with a sentence
saying where to allow it). `hasScreenRecordingPermission` checks without asking.

## Testing

Tests never take real screenshots or captures. Build a `CaptureWatcher` (or `LiveCaptureService`) with a
`CaptureEnvironment` of fakes: a `FileEventSource` fired by hand, a `CaptureLocationSource` changed by hand, the real
`LiveFileProbe` on temporary folders, and a `sleep` that takes no time. See `Tests/FrogCaptureTests`. A feature can
fake the whole `CaptureService`.
