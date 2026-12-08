# Round 5: panels

Branch `gboard/r5-panels`, from `gboard/r4-merge`. Measurements come from the r4 captures: 1080 x 2412 px at 480 dpi, so 3 px = 1 dp. "Ink" is how much of the glyph is drawn: the sum of each pixel's darkness against the background.

## R5-21: features menu, icons and titles

There was no device this round, so the results below come from the models and the glyph rasteriser, not from new captures. They still need checking on the lead's next capture pass (see "Still to verify on device" at the end).

| | What changed | Result |
|---|---|---|
| (a) Hint caption | `hintPaint.letterSpacing = -0.0178 em` (`FeaturesMenuLayout.HINT_LETTER_SPACING`). The size stays 12 sp, so the cap height doesn't change. | Narrows by 25 x 0.0178 x 36 = 16 px, from 301–779 to about 309–771, which is Gboard's. `FeaturesMenuLayoutTest.hintTrackingClosesTheCaptionToGboardsWidth` |
| (b) Floating | Redrawn as one fill path: a rounded frame, 8 keys, a space bar and the dock bar. New `FLOATING_OFF` kind: the same glyph with a 1.5-unit gap and a round-capped 45° slash. `ToolbarIcons.forTool(tool, floatingOn)` picks it, and the menu's `floatingOn` is set from `floating.enabled` in `openMenu`. | Bounding box matches. Ink 1098 vs 1073 (light) and 839 vs 824 (dark) |
| (c) One-handed | Refit: the frame with a cut for the hand, a stand, and the hand drawn as one path. Used by both the toolbar and the menu. | Ink 1145 vs 1117 and 875 vs 858. Bounding box matches |
| (d) Panel titles | `titlePaint.wordSpacing = textSize x 8/61` (`TITLE_WORD_SPACING_EM`). | "Text editing" spans 157–480. "Clipboard" has no space, so it doesn't change |
| (e) Theme captions | With the bundled Flex fallback, the captions are set at 11 sp with +0.018 em tracking (`ThemeCardSpec.FLEX_LABEL_*`), not 12 sp with -0.03 em. | Widths 216 / 184.5 / 182.4 / 104.8 px against Gboard's 217 / 184 / 183 / 104. The cap height is 23.6 px against 23.55. `ThemeCatalogTest.flexCaptionsTakeGboardsSizeAndTracking` |
| (f) Tip slot | Won't fix, as the brief says. | |

The Google Sans path, used on phones that have the font, keeps its sizes. The captures show only the Flex fallback.

## R5-20: theme picker scrollbar

`ThemeScrollbar` in `ui/ThemeCatalog.kt` holds the model. `ThemeScreen` draws it with `drawWithContent`, placed before `verticalScroll`, so the thumb is drawn in the viewport's own coordinates.

- **Size and colour.** The thumb is 4 dp wide and flush with the right edge, with no track. Its colour blends the page's background toward its label tone: 0.52 of the way in light, 0.235 in dark. With the fallback tones that gives #96969E and #45464D. With Material You it follows the wallpaper's tones.
- **Track.** It starts 88 dp below the top of the scrolling area (y 588) and ends at the bottom of the area.
- **At open.** The thumb spans y 588 to 1532 and x 1068 to 1079.
- **At the end of the page.** The thumb's bottom sits on the area's bottom edge.
- **Timing.** It follows Android's scrollbars. The thumb shows for 1.2 s at open, which is 4 x the 300 ms fade delay. It shows again while the page moves, and fades out over 250 ms once the page has been still for 300 ms. `ThemeScrollbar.Fade` is the timing as a pure state machine (open, scroll reports, alpha at a time, what to wait for), unit-tested in `ThemeCatalogTest`. The screen feeds it frame times from `snapshotFlow { value to isScrollInProgress }.collectLatest` and draws its alpha; it sleeps through the holds and asks for frames only during the 250 ms fade.
- **Deviation.** The thumb's length is the page's share of the track, capped at Gboard's at-open share of 944/1824. Gboard's page is longer because it has more sections, so an uncapped thumb on Frog's page would be 1168 px, not 944. With the cap, the open screen matches Gboard and the thumb still covers the whole track. A page longer than about 4030 px, such as one with many of My themes, gets a thumb sized by the page alone.

## R5-22: clipboard tip icon

Tip 2 draws `ToolbarIcons.CLIP_PLAIN` in a 14 dp box, the same size as tip 1's toggle. The glyph was refit: ink 252 vs 255, and the bounding box matches.

## R5-23: Mac page

The Mac page is now a `ClipPanel` in its Mac form (`showMac`), hosted by `QuickPanel`, so it uses the clipboard's labels, tiles, two-column grid and tips. `MacPageModel` in `QuickPanel.kt` decides the sections, labels, tips and where each tap goes, and `MacPageModelTest` tests it.

**Header (Strip).**
- Back.
- The title: `macTitle`, which is the Mac's name, or "Mac".
- The send-copies switch and settings, on key-coloured circles. These were already there.

**Paired.**
- **Status label.** "NAME · CONNECTED" or "· NOT CONNECTED". It uses the clipboard's first label baseline, and the next label sits 65 px below it.
- **SEND TO MAC.** One tile holding the current clip, at most two lines, ellipsised. Text the app marked sensitive is masked unless it is a one-time code, and a clip without text shows "Image" or "File". A tap sends the clip. With nothing to send, the tile is disabled: its ink is at 38%, with no ripple and no tap.
- **FROM YOUR MAC.** Clips received from the Mac, newest first, at the clipboard's cap of 40 (`ClipPanelModel.MAX_CLIPS`). A tap pastes through `onPickClip`, the same path a clipboard tile uses. These tiles have no Mac badge, since every clip here comes from the Mac, and no touch-and-hold menu.
- **TIPS.** One tip about the switch, worded for its current state, and one about where Mac clips come from. Both use Frog's own glyphs.

**Unpaired.** A tonal "Pair a Mac" pill (34 dp, 14 sp medium, which opens Frog) and one tip with the `MAC_ADD` glyph.

The page refreshes when the link status or the clip history changes, through the existing collector in `onCreate`, and on every clipboard change while it is open (its own `OnPrimaryClipChangedListener`, which also catches clips `ClipSync` skips), so the send tile always shows what a tap would send. The send preview is cached by the clip description's timestamp (`MacPageModel.PreviewCache`), so refreshes read only the description on the main thread, and a refresh that changes nothing keeps the tiles. `MacPageModel.layout` is the page as labels, the pill and grids of tiles; `ClipPanel.renderMac` only turns it into views, and `MacPageModelTest` checks it.

## Skipped

- **The crossed-out Floating icon in the toolbar strip.** Done in the review fixes: `Strip.floatingOn`, set where the strip is created (every floating change rebuilds the input view), so a pinned Floating tool shows the crossed-out glyph too.
- **The Mac header gear.** It still calls `listener.onSettings()`, which opens Frog's settings. I didn't change that routing.
- **R5-24, language switching.** Blocked: `LanguagePopup.kt` is not to be changed.
- **The send tile while the Mac page is open.** Done in the review fixes (see R5-23).

## Still to verify on device

The rules for this round leave the device to the lead, so none of these numbers comes from a Frog capture yet. On the next capture pass, measure with `plan5/ink.py` and `runs.py` against the Gboard captures, and adjust the constants if any is out of tolerance:

- theme_panel at about 1 s after open: thumb x 1068-1079, y 588-1531, #96969F / #45474D (2 px, 4 per channel); captions "Dynamic Color", "System Auto", "Default Dark" widths within 2 px (the Flex fallback's real kerning at 11 sp is the likeliest miss);
- menu with Floating off and on: caption x 309-771; Floating and One-handed bbox and ink (1 px, 5%);
- panel_textedit: "Text editing" x 157-480; clipboard: tip 2's plain clipboard;
- extras_mac_page beside clipboard: header circles, label style and tile radius identical.
