# FrogWindows

One warm window list shared by Window switching, the Window switcher and Window management, plus focus, layouts
and Restore. Built on FrogAccessibility: no AX call here runs on the main thread or without a timeout.

## Using it

The composition root registers one `LiveWindowService`; features ask for the protocol:

```swift
services.register((any WindowService).self, LiveWindowService(accessibility: ax))

let windows: any WindowService = context.service()
await windows.start()                         // first feature that needs it; scanning is idempotent
```

- **Reading the list is instant.** `windows.snapshot` is a finished `WindowListSnapshot` in memory: most recently
  used first, then front-to-back. `updates()` streams new ones. The switcher reads `snapshot` when its shortcut
  fires and may call `refresh(ifOlderThan: .seconds(5))` in the background.
- **Identity.** `WindowID` survives title changes, moves, an app replacing its AX element, a window parked on
  another Desktop, and a scan that misses it for a moment (kept by WindowServer number for 5 minutes).
- **Focus.** `focus(id, isCurrent:)` selects the window's Desktop, activates its app, unminimizes and raises the
  window, and stops as soon as `isCurrent()` is false (another key pressed). The hard-won order is in
  `WindowActivation.perform` and `WindowRaise.run`; `FrontRequests` helps a switcher that is opened again before
  macOS reports the last app in front.
- **Layouts.** `perform(.leftHalf, on: nil, options:)` acts on the front app's focused window (Frog excluded);
  pass an id for a specific window. Halves, thirds, quarters, maximize, center, centered 50/70/90 %,
  next/previous display, minimize, full screen and Restore. `WindowLayoutOptions` adds gaps, Stage Manager's inset
  (`MacWindowManagerSettings.read().stageManager`), portrait thirds and cycling half sizes. `place(id) { frame in }`
  moves to any frame with history (snap, drag). `preview` says where a layout would go without moving.
- **Displays and icons.** `displays()` (Accessibility coordinates, ordered), `AppIconCache` (main actor, small
  rasterized icons, bounded).

All geometry is in Accessibility coordinates: origin at the top left of the primary display.
`WindowGeometry.accessibilityRect` converts from Cocoa.

## How it stays warm

`WindowInventory` scans every app once (front app first, unresponsive apps last), then follows events instead of
polling: AX observers per app (window created, focused/main window changed, hidden/shown) and per window
(destroyed, moved, resized, retitled, minimized, restored), NSWorkspace (launch, quit, activate, hide, Space change,
wake) and WindowServer's list for stacking order and windows on other Desktops. Move/resize bursts are read once
per 60 ms. An app that stops answering keeps its last-read windows for 30 s and the snapshot says `isComplete:
false`. Nothing runs when nothing changes.

## Testing a feature

`WindowInventory`, `WindowMover` and the activation steps are generic over small protocols (`WindowSource`,
`WindowFrameAccess`) or closures. `Tests/FrogAccessibilityTests/Fakes.swift` has a `FakeSource` and a
`FakeFrameAccess`; a feature test can build `WindowInventory(source: FakeSource())` or write its own fake of
`WindowService`. Pure parts (`WindowGeometry`, `WindowLayoutPlan`, `WindowFrameHistory`, `WindowIdentities`,
`WindowRecency`) are tested directly.

## Not here

Snap zones while dragging and the zone overlay (old `WindowDragMonitor`, `SnapZoneOverlay`) belong to the Window
management feature: it needs the mouse from FrogInput and an overlay panel from FrogKit, then calls
`place`/`perform` here. Window search scoring belongs to the switcher feature.
