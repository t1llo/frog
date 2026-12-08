# Round 5: Resize and the floating keyboard (stream `floatresize`)

Branch `gboard/r5-floatresize`, from `gboard/r4-merge`. Ledger items R5-05 (Resize as Gboard's live
overlay) and R5-06 (the floating card as Gboard's). Reference captures: Gboard 15.1 on a 1080 x 2412 px,
480 dpi phone (360 dp), `panel_resize` and `panel_floating`, light and dark.

## R5-05: Resize is an overlay on the live keyboard

**Before:** a separate Resize page replaced the keys, and the keyboard was rebuilt on Done.

**Now:** `ResizePanel` is a View that `KeyboardFrame` lays over the live keyboard (`resizeOverlay`).

- **Docked:** it covers the bar's top down to the keyboard's bottom, above the navigation band.
- **Floating:** it covers the whole card. It sits 2 dp above the card's elevation and the key overlay.
- The keys stay drawn under a scrim and get no touches: the overlay consumes every touch, and
  `openResize` cancels any key in flight.

### Pure model (`ResizeState.kt`, JVM-tested in `ResizeStateTest`)

`ResizeState` holds what is being edited: the scale, the lift in dp and, when floating, the width fraction.

| Drag | What it changes |
|---|---|
| Top tab | `heightScale`, through `KeyboardResize.scaleForDrag` (0.8–1.3, snaps to 1.0 within 0.03) |
| Bottom tab (docked) | The bottom follows the finger and the top stays put: the rows lose what the new `resizeLiftDp` gains, both clamped. If the lift runs out of room, the rows give up only what it could take. |
| Move (docked) | The lift, with the height kept |
| Move (floating) | The card itself, through `FloatingCard.Host` |
| Side tabs (floating) | The width, through `FloatingState.widthForDrag` |

- **Reset** goes back to scale 1 and lift 0, applied at once. Floating, it also puts the card back as a new one: Gboard's width, right-flush at the default lift (`FloatingState.resetPlacement`, through `onResizeFloatingReset`), wherever it had been dragged.
- **`save(store)`** writes the height and lift to `ToolbarPrefs`, which implements `ResizeState.Store`. The lift is a new pref, `resize_lift_dp`, clamped to 0–120 dp.
- **The floating card has its own height**, as Gboard keeps a floating size apart from the docked one: `floating_height_scale`, next to the docked `height_scale`. `Store.scale(floating)` picks one; `buildTheme`, `appearanceKey` and `openResize` read the one for the current mode, and `save` writes only that one.
- **`ResizeLayout`** holds the geometry and hit testing: buttons first (8 px slop), then edge zones 54 px deep.
- **`ResizeColors`** holds the colours, with Gboard's baseline values as the fallback.

### Live changes, at most one theme rebuild per frame

- `KeyboardTheme.metrics` is now a `var`.
- `applyResize(scale, liftDp)` builds a new `KeyboardMetrics` only when the scale changed. A lift change touches only `extraBottomPx`, which is now a getter.
- The overlay posts one `postOnAnimation` per frame while dragging. The service then calls `keys.requestLayout()` (KeyboardView measures from `theme.metrics` each time) and `requestApplyInsets()`, which re-pads the docked keyboard above the navigation band with the new lift.
- Nothing is recreated while dragging. Recreating would detach the overlay and cancel the gesture.

### Saving and exiting

- Each finished drag (finger up) and each Reset saves.
- `endResize()` runs on Done and from `onWindowShown`, which catches a hide or back press that left the overlay up. A new field also closes it: `onStartInputView` → `closePanel` → `hideSubPanels`.
- `endResize()` rebuilds the keyboard once, only if the appearance key changed. The key now includes the lift and the floating flag. This resizes the views sized once at build time (the bar and the panels).
- Resize no longer sets `Strip.ActivePanel.RESIZE`. A panel that was open is closed first, and the bar stays as it is under the scrim.

### Look (measured on `panel_resize`, frame x 0–1079, y 1515–2266)

- **Scrim:** #FAF8FF at 0xCC (80%) light; #38393F at 0xCF (81%) dark.
  - Dynamic theme on Android 14+: the system's `surface_bright`.
  - Dynamic theme on Android 12–13: a neutral blend.
  - Other themes: derived from their own colours.
- **Frame:**
  - 6 px stroke in primary at 0xCC: #475D92 light, #B0C6FF dark
  - outer corners 45 px
  - the straight top and bottom runs between x 96 and 984 are drawn a second time, because Gboard's read darker there
- **Tabs:** half-discs, radius 36, centred 4.5 px inside the edge, solid primary. The overlay clips them itself, because `KeyboardFrame` draws its children unclipped.
- **Buttons:** on the frame's vertical middle, 222 px apart.
  - Reset and Done: 156 px squares with 60 px corners, in primary container (#D9E2FF / #2F4578) with on-primary-container glyphs.
  - Move: a 144 px disc (#E2E2E9 / #1E1F25) with an on-surface glyph.
  - On a narrow floating card the spacing shrinks, so Reset and Done clear the side tabs.
- **Glyphs:** Frog's own vector paths (`ResizePanel.Glyphs`), drawn to Gboard's ink sizes. No Gboard assets are used.
- **Feedback:** a keyboard-tap haptic on press, and a clock tick when the height snaps to normal. Both happen only when vibration is on (it is off by default).

### Floating Resize (unverified)

The same overlay goes on the card, with the side tabs for the width, the top tab for the height, and Move for the card. There was no Gboard capture of floating Resize to compare against, so this part is **unverified** against Gboard:

- The tab positions, the 222 px spacing and the frame corner are assumptions. The corner follows the card's.
- Move in floating Resize only moves the card. A card dropped on the bottom edge does not dock, because the drag ends as cancelled. That is my choice, not something measured.

## R5-06: the floating card as Gboard's

Measured on `panel_floating`: the card spans x 337–1080 and y 1446–2148. Everything is in reference px (Gboard's px at 1080 px wide, 360 dp). `FloatingGeometry.unit()` converts them for any screen, like the docked keyboard's 360 dp reference.

### Width and first placement

| | Value |
|---|---|
| Default width | 743/1080 = 0.688 of the window (`DEFAULT_WIDTH`) |
| First placement | Flush with the right edge |
| Card bottom | `DEFAULT_LIFT_DP` = 40 dp above the usable bottom: 144 + 120 = 264 px above the screen bottom on the reference phone |

Saved placements are still clamped as before. A card never placed stays right-flush when Resize narrows it.

### Inside the card

- The bar and the key area are inset 13 px from the card's sides (`INSET_REF`).
- The key area has its own `KeyAreaSpec`:
  - side pad 1.28 px, half gap 5.72 px
  - key faces 88.15 px at a 110.67 px pitch
  - no taller bottom row
  - key corners 9 px

  The result: keys 60 px wide at a 71.44 px pitch, q from x 357, p to 1059, rows from y 1587. `FloatingGeometryTest` checks every letter key's rect against Gboard within 1 px, as well as the 433 px grid and the 702 px card.
- **Bar:** 141 px tall, row centred 74.5 px down, round buttons at 80/102 of docked (`stripControlScale`, `BAR_CONTROL_SCALE`).
- **Labels:** drawn at density × 0.7 (`LABEL_SCALE`). Gboard's letters measure 0.71 of docked and its keys 0.73 as tall, so labels follow key height (tested). The window-height cap stays in px.
- **Bottom band** (128 px, replaces the old top handle):
  - a ⌄ chevron centred 101.5 px from the left and 73.5 px above the bottom; tapping it calls `requestHideSelf(0)` through `FloatingListener.onFloatingHide`
  - a 216 x 12 px handle pill, centred 72.5 px above the bottom, in the ink blended over the background: #A6A5AA light, #8F8F92 dark
  - dragging anywhere else in the band moves the card; a press on the chevron that moves past touch slop becomes a drag
- Touches in the 13 px side margins are moved onto the edge keys, as `OneHandedFrame` does.
- **Corners and shadow:** corners 20 dp, elevation 3 dp (see the deviations below).

### IME navigation buttons hidden while floating (`applyImeNavButtons`)

Gboard draws no IME back or switcher buttons under the app while floating. `applyImeNavButtons` runs from `applyFloatingWindow` and `onWindowShown`, and uses the first option that applies:

1. **API 36 and above:** the system reports the IME navigation bar as the IME window's caption bar, so the service calls `window.insetsController.hide(WindowInsets.Type.captionBar())`. Docking shows it again, only if Frog hid it.
2. **Every API level** (also on 36+, in case the caption-bar hide leaves the buttons drawn): the framework's `input_method_nav_buttons` view (found by id with `getIdentifier`, marked `@SuppressLint("DiscouragedApi")`) is set to GONE. Frog keeps a reference and makes it VISIBLE again only if it hid that view.
3. **Neither works** (an OEM ROM without that view, or 3-button navigation, where no IME bar is drawn): the system's buttons stay, as before.

None of this was checked on a device: this stream had no adb or emulator.

## Deviations from the brief, and why

| Brief | Done | Why |
|---|---|---|
| Card corner 16 dp | 20 dp | Gboard's corners fit a 60 px radius at 480 dpi. |
| Elevation about 8 dp | 3 dp | Gboard's shadow reaches about 15 px to the side and 28 px below the card, which is what Android draws for about 3 dp there. 6 dp drew 33 and 54 px. |
| Labels scale with key height | One scale (0.7) for every label and glyph | Gboard has letters 0.71, ?123 0.75 and icons 0.60. Separate icon and label sizes belong to the KeyboardView label functions, which are not this stream's. |

Other differences:

- Gboard's floating ?123 and Enter keys are pill-shaped: a radius of about 44 px on 88 px faces. Frog draws every key with 9 px corners. Key drawing belongs to the keys stream.
- Strip chips, StripGeometry, FeaturesMenu and ToolbarIcons were not touched. The bar's height, row centre and control scale come from `KeyboardTheme`, which those files already read.

## Tests

- `ResizeStateTest` (new):
  - top, bottom and Move drags; clamping; snapping
  - floating side tabs; Reset; saving, including that nothing is written when nothing changed
  - `ResizeLayout` geometry and hits, docked and on narrow cards
  - `ResizeColors` fallbacks and alphas
- `FloatingGeometryTest` (new):
  - every letters-page key rect against Gboard's within 1 px
  - grid and card heights, face and pitch, label scale against key height
  - Resize scaling, other screens
- `FloatingStateTest` (updated): width 0.688 (743 px), right-flush first placement 264 px above the screen bottom, clamping (including full width and a zero-width window), resizing an unplaced card.
- `KeyboardLiftTest`, `OneHandedTest` and `KeyboardGeometryTest` (docked) are unchanged and pass. One-handed metrics and `STRIP_CONTROL_SCALE` are as before.

## Merge hotspots

- **`KeyboardGeometry.kt`:** `KeyboardMetrics` gained a trailing `keyArea: KeyAreaSpec? = null` parameter, which changes `sidePad`, `halfGap`, `halfGapDense`, `keyRows.gap` and `keyRows.bottomExtra`. Docked values are unchanged.
- **`KeyboardTheme.kt`** (the constructor and the geometry block):
  - `heightScale` is no longer a constructor `val`; it is now a `var` with a private setter.
  - New parameters `resizeLiftDp` and `floating`.
  - `metrics` is a `var`.
  - `rowHeight`, `stripHeight`, `stripRowCenter`, `extraBottomPx` and `radius` are getters.
  - New members: `referenceUnit` and `applyResize`.
- **`FrogKeyboardService.kt`:**
  - `buildTheme` and `appearanceKey` (the key gained `|lift|floating`)
  - `onCreateInputView`: the Resize panel is no longer added to the body; it is assigned to `KeyboardFrame.resizeOverlay`
  - `onWindowShown`, `floatingCallbacks` (`onFloatingHide`), `applyFloatingWindow` and the new `applyImeNavButtons`
  - `openResize`, plus the new `onResizeChange`, `resizeRowsPx`, `onResizeDone()` (now without arguments) and `endResize`
  - `ResizePanel.Listener` changed shape
- **`KeyboardFrame.kt`:** `FloatingListener.onFloatingHide()` is new, so any other implementer must add it. New `resizeOverlay` member, with measure and layout hooks.
- **`FloatingFrame.kt`:** `FloatingCard` was rewritten. `Host.onCardHide()` has a default.
- **`KeyboardGeometry.kt`:** `KeyboardMetrics` gained trailing `keyArea` and `landscape` parameters (`landscape` defaults to `widthDp > heightDp`, as before). `FloatingGeometry.metrics` passes the real screen's orientation, because its `heightDp` is scaled by 1/0.7 and would read a near-square landscape tablet as portrait.
- **`ToolbarPrefs.kt` / `ResizeState.Store`:** new `floatingHeightScale` (pref `floating_height_scale`).
- **`FloatingState.kt`:** removed `DEFAULT_LIFT_FRACTION` and the `HANDLE_*` constants. `defaultLift` now takes the density. New `KeyAreaSpec` and `FloatingGeometry`.
