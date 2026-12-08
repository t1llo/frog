# Round 5, touch stream

Branch `gboard/r5-touch`, from `gboard/r4-merge`. Captures are 1080 x 2412 px at 480 dpi
(3 px = 1 dp), from `cap/r04` and `cap/r04b`. Nothing here was checked on a device: the
emulator belongs to the lead. Every "after" below comes from the code and the JVM tests, and
the last column says what the lead's re-capture should show.

## R5-01: nothing dimmed behind a long-press panel (popups 8, touch_feel 10)

**Before (r04).** Frog laid a 60% scrim (`SCRIM_ALPHA` 153, the keyboard background) over
every key and the strip:

- in `accent_e` and `accent_period`, both themes;
- in `rec_accent_cursor` from 1.08 to 2.30 s.

In dark, the enter key went from (176,198,255) to (88,98,124). Gboard draws only the panel
and its shadow, and fades the held key's label.

**Change.**

- `OverlayStyle.DIM_BEHIND` is now `false`, and `SCRIM_ALPHA` is gone.
- `KeyOverlay` no longer has a scrim colour, and `drawChoices` draws only the panel, its
  two-layer shadow and its cells.
- These are unchanged:
  - the shadow (N19);
  - the held key's label fade (`PreviewTiming.labelAlpha`, drawn by `KeyboardView`);
  - full-strength labels during the space-bar drag.
- `KeyOverlay.scrimTop` and `scrimRadius` are now plain properties. `KeyboardFrame`, which
  isn't in this stream, still sets them, but nothing reads them. The two setter lines in
  `KeyboardFrame` (around lines 141 and 204) can go when that file is next edited.

**Test.** `OverlayStyleTest.nothingBehindALongPressPanelIsDimmed`.

**Device check (lead).** With a long-press panel open, every pixel outside the panel, its
shadow and the held key should equal the rest frame within 2 per channel, in both themes.

## R5-03: Delete on Gboard's timeline (touch_feel 9)

**Gboard (`rec_delete_hold`, r04b, re-measured with `plan5/dh.py`).** Light theme:

- Pressed at 1.297 s.
- First character gone at 1.734 s.
- After that, one character about every 50 ms, with no word jump: 71 characters in all by
  5.279 s, ending at "The quick brown " (87 − 16).

**Frog before.**

- One character deleted on the press frame (1.311 light, 1.286 dark).
- The pressed look stayed for the whole hold.
- Whole words from about 3.69 s, every 180-190 ms.
- The text ended at "The", where Gboard's ended at "The quick brown ".

**Change.**

- `KeyTouchMachine`:
  - Delete's touch-down only arms the repeat at +400 ms.
  - A tap (up before 400 ms) emits `delete(0)` on release, then `deleteRelease`.
  - The first repeat at 400 ms clears the key's pressed visual at once (`press(false)`, with
    no fade) and emits `delete(1)`. After that there is one delete every 50 ms
    (`REPEAT_INTERVAL_MS`). Lifting after repeats deletes nothing more.
  - Rollover: a key landing on a Delete that hasn't repeated yet deletes first, then the new
    key acts. This happens in `settleForNewKey` for letters and a second Delete, and in
    `releaseAll` for modifiers. A Delete that is already repeating just stops.
  - Delete going down rolls over like a letter (review fix): older held letters are only
    settled (their long-press is cancelled) and type on their own release. If they are still
    down when Delete first acts, they type just before it: before a tap's `delete(0)` (in
    `up`), before the first repeat (`fireRepeat`), and before a swipe starts (`moveDelete`),
    so the order stays the order the fingers landed in.
  - A swipe left past 18 dp before 400 ms starts the existing delete-swipe with nothing
    deleted.
  - A cancelled tap deletes nothing.
- `TouchRules`:
  - `deletesWord()` always returns `false`. The symbol stays because `EmojiPanel` calls it.
  - `DELETE_WORDS_AFTER_REPEATS` is gone.
  - `REPEAT_WORD_INTERVAL_MS` stays because `EmojiPanel` reads it, but nothing reaches it
    now.
  - New `isFirstOfPress(repeat)`: true for a tap's 0 or a hold's first repeat, 1.
- `FrogKeyboardService`:
  - The word-delete branches are gone, for the field and for emoji search. So are
    `tapDeleteRestore`, `tapDeleteAnchor`, `rememberTapDelete` and the restore code that
    started a swipe.
  - A swipe anchors at the cursor where the keyboard's own edits leave it (the mirror's
    expected end), then `tapDeleteCursor`, then the reported selection. This also fixes
    Gemini's case, where a swipe that started on a one-letter word deleted an extra word.
  - Three things happen on a press's first delete (`isFirstOfPress`), including a hold's
    first repeat, as LatinIME's first backspace does:
    - undoing an autocorrection;
    - undoing a double-space period;
    - taking a glided word whole.
  - `recordDelete(held = repeat > 0)` and `pendingRecomposeAfterDelete` are unchanged.
- The emoji panel's own Delete (`EmojiPanel`, not in this stream) still deletes on
  touch-down, then repeats per grapheme at 400/50. It no longer speeds up to words.

**Tests.**

- `KeyTouchMachineTest`:
  - `aHeldDeleteFollowsGboardsTimeline`: nothing in 0-399 ms; exactly one delete at 400 with
    the pressed state cleared; one each at 450, 500 and on to 4000 ms (73 deletes, all single
    characters); nothing on release.
  - `touchDownDeletesNothingAndATapDeletesOnRelease`.
  - `aLetterLandingOnAPendingDeleteTapDeletesFirst`: delete, then 'a'.
  - `aModifierLandingOnAPendingDeleteTapDeletesFirst`.
  - `swipeLeftFromDeleteSelectsWordsAndDeletesNothingUntilItEnds`.
  - `aCancelledDeleteTapDeletesNothing`.
  - `aReleaseJustBeforeTheFirstRepeatIsATap`.
- `TouchRulesTest`: `aHeldDeleteNeverSpeedsUpToWords` and
  `onlyAPresssFirstDeleteUndoesAnAutocorrection`. The guessed threshold is no longer
  encoded.

**Device check (lead).** Re-capture `rec_delete_hold`. It should show:

- the first delete 400 ms after the down, within one frame;
- 50 ± 2 ms per character;
- the pressed colour gone from the first repeat;
- the same end text after the same hold ("The quick brown ").

## R5-11: unbuffered touch dispatch (glide 10, touch_feel 10)

**Before.** The same 26-event `adb shell input motionevent` stroke took these times (light):

| Word | Frog | Gboard |
|---|---|---|
| world | 1.15-1.19 s | 0.69-0.78 s |
| hello | 1.08 s | 0.81 s |

That is about one vsync per MOVE: the injector waits for each event, and the batched MOVEs
were only consumed on the next frame.

**Change.** `KeyboardView.onTouchEvent` calls `requestUnbufferedDispatch(event)` on
`ACTION_DOWN`.

- The framework honours it only for `ACTION_DOWN` or `ACTION_MOVE`. A call on
  `ACTION_POINTER_DOWN` is ignored, and the request made on `ACTION_DOWN` already covers
  every finger until the gesture ends.
- Historical samples are still replayed for the machine.
- The glide stream checks that `GlideInput` handles both batched and unbatched input.

**Device check (lead).** Replay the `rec_glide` strokes. Measured with `trail.py` from the
first trail pixel to the lift, they should finish in at most 0.80 s for "world" and at most
0.85 s for "hello". Tap and preview timing should be unchanged.

## R5-12: popups 10 residue

### (a) The variant commit and the panel's close (L56)

No code change was needed. In r04 (after r4-motion's 40 ms `CLOSE_LINGER_MS`), both
keyboards commit é while the panel is still up. Times are from `rec_accent_cursor`, with
frame times from ffmpeg `showinfo`.

| Run | é shown, panel up | Strip updated | Panel gone |
|---|---|---|---|
| Gboard light | 2.319 s, old strip | 2.348 s, panel still up | 2.372 s (+53 ms) |
| Gboard dark | 2.250 s, old strip | 2.314 s, same frame the panel goes | 2.314 s (+64 ms) |
| Frog light | 2.266 s | 2.266 s, same frame as é | 2.318 s (+52 ms) |
| Frog dark | 2.265 s | 2.265 s, same frame as é | 2.315 s (+50 ms) |

- In the touch machine, the commit already precedes the close in the same up event:
  `release()` does `press(false)`, then `commitChoice`, then `closeMoreKeysAfterChoice`.
  `KeyTouchMachineTest.aChoiceIsTypedInTheSameEventThatClosesThePanel` pins this.
- The service's `onText` asks for the strip rebuild through the frame coalescer, which runs
  in the next frame, the first one that draws the commit.

### (b) Preview bubble geometry

Measured on `preview_q` and `preview_g` in both themes:

- The circle was fitted to sub-pixel edges where the bubble meets the strip: the right side
  and top for 'q', the top arc for 'g'.
- The glyph was located by a sub-pixel SSD fit of Frog's glyph onto Gboard's.
- In `rec_typing`, the r, t, e and w bubbles were measured the same way, relative to each
  bubble's centre. These are video frames, so they are noisier.

| | Gboard | Frog r04 (rise 160 px) |
|---|---|---|
| q centre, light | (81.00, 1571.96), d 161.5 | (80.99, 1571.30), d 161.9 |
| q centre, dark | (81.02, 1571.98), d 161.8 | (81.01, 1571.45), d 162.2 |
| g centre, light | (538.50, 1723.13) | (539.50, 1722.33) |
| top edge, Frog minus Gboard | | q -0.86 / -0.73, g -0.83 / -0.71 px |
| bottom edge (q, x = 125) | 50% at 1639.63 | 1639.30 |
| q dots | y 1631.21; x 69.15, 81.15, 92.16 | y 1631.00; x 69.5, 81.0, 92.5 |

Glyph shift that maps Frog onto Gboard, relative to the bubble centre, compared with what
ink-centring predicts:

| Glyph | Measured | Ink-centring predicts |
|---|---|---|
| q | +0.79 px (both themes) | +1.14 |
| g | +0.75 | +1.14 |
| r | -2.35 | -2.12 |
| t | +0.60 | +0.33 |
| e | -0.30 | +0.04 |
| w | -0.55 | 0.00 |

Vertically, the glyph sat where Gboard's does relative to the bubble centre (q: -0.01 / +0.12).

So Gboard's bubble is the same size: Frog's fit is 0.3 px wider, which is under the 0.5 px
tolerance, so the size was left alone. It sits about 0.6 px lower, and its glyph's ink is
centred.

The "165 vs 167 px" from the first look is not the diameter. The fill diameter matches
within 0.4 px on both axes. A vertical extent that includes the shadowed bottom edge would
give numbers like those.

**Change.**

- Preview geometry moved to `OverlayStyle`:
  - `PREVIEW_RISE_DP` is now 159.4/3 dp, so the centre is 0.6 px lower.
  - `PREVIEW_DOT_DY_DP` is now 59.25/3 dp, so the dots stay where Gboard's are.
  - The diameter (54 dp) and the dot step (11.5/3 dp) are unchanged.
- One-glyph previews are now drawn `OverlayStyle.previewGlyphDx` to the right: the key
  label's own ink offset (`KeyboardView.inkDxOf`, measured at 1000 px), times 1.167. Their
  ink, not their advance, is now centred in the bubble.

| Error (Frog minus Gboard) | Before | Expected after |
|---|---|---|
| Edges | 0.7-0.9 px | ≤ 0.25 px |
| Glyph x | up to 2.35 px ('r') | ≤ 0.4 px (w 0.55, from 3 video frames) |
| Dots y | 0.2 px | 0.15 px |

**Tests.** `OverlayStyleTest.previewBubblesSitWhereGboardsDo` and
`previewGlyphsAreCentredByTheirInkLikeGboards`.

**Left for the keys stream.** In `rest_text`, Frog's 'e', 'r', 't' and 'g' key faces are
1 px right of Gboard's: 'g' [493,586) against [492,585), 'r' [333,426) against [332,425).
The bubble follows its key, so 'g''s bubble is also 1 px right. This is a key layout
question, not a bubble one.

**Device check (lead).** Re-capture `preview_q`, `preview_g` and `rec_typing`. Bubble edges
and glyph position should be within 0.5 px of Gboard's.

## Merge hotspots

- `KeyboardView.kt`:
  - `showPreviewFor` now calls `inkDxOf`, which belongs to the keys stream. If they rename
    or rescale `labelInkDx`, keep the preview at `labelInkDx * PREVIEW_SCALE`.
  - The `onTouchEvent` `ACTION_DOWN` branch.
  - `KeyOverlay`: the scrim is gone; `showPreview` and `drawPreview` use the
    `OverlayStyle.PREVIEW_*` constants.
- `FrogKeyboardService.kt`:
  - The field block near `pendingRecomposeAfterDelete`.
  - `onDelete`, `rememberTapDelete` (removed), `onDeleteSwipeUpdate`.
  - `tapDeleteCursor` is still read in `onUpdateSelection`, which was not touched.
- `TouchRules.kt` / `EmojiPanel.kt`: `deletesWord` and `REPEAT_WORD_INTERVAL_MS` stay
  until the emoji stream drops its word branch.
- `ClipChipState.kt` (`DeleteUndo.unrecordLast`): no longer called by the service; it
  belongs to the strip stream.
