# Round 5: suggestion strip (branch gboard/r5-strip)

Measurements are on 1080 x 2412 captures (3 px per dp), strip top at y 1515.

## R5-02 Clip offer lifecycle

- `ClipChipState.CHIP_MS` is 130 s (Gboard's dark run offered its copy about 2:00 after it and not
  about 2:20 after it). A Mac clip still waits `MAC_CHIP_MS` (5 min) unless a word is committed.
- `onWordCommitted()` ends the offer for good (Mac clip too; a system clip's key goes to `ended`, so a
  new field does not offer it again) and a paste's Undo. A single character (an "é") and cursor moves
  keep the offer (`onInput`).
- Service hooks, only where a separator follows the word: `finishWord(endsOffer)` (defaults to "a
  separator is committed": Space, the emoji strip pick; also Enter and attaching punctuation, which
  pass it explicitly; never the emoji key, a glide after a typed prefix or a chip paste, which only
  finish the word), `settleGlide` (Space, Enter, the next typed text or emoji; not `endGlidedWord`,
  used before the emoji panel and a chip paste), `onPick` (word plus space).
- Fields that never compose words (password, no-suggestion fields; not number or phone):
  `separatorAfterUncomposedWord` ends the offer when Space, attaching punctuation or Enter follows a
  word character (`ClipChipState.separatorCommitsWord`). It reads one character only while a clip is
  on offer and the mirror does not know the text.
- Tests: ClipChipStateTest (129 s shown / 131 s gone, "fine" + Space ends it and a new field or a
  re-read of the same clip does not bring it back, "é" + cursor move keeps it, Mac clip and paste Undo
  end, paste after a glide keeps its Undo, a password-field word ends it at its separator);
  StripModeRulesTest (after the word: toolbar, number row in a
  password field).

## R5-04 No Undo after a held Delete

- `DeleteUndo.record()` no longer sets `bulk` for held repeats that reach or cross a word's start;
  only `swiped()` does (rec_delete_hold: 4 s hold, 71 characters, no Undo). `crossesWordStart` removed.
- The service still passes `held` / `wordGone` (unused now, `@Suppress`), as `onDelete` is not this
  stream's.

## R5-07 Chip scales with controlScale

- Height, radius, glyph box, text size and paddings scale with `controlScale`. The widest chip is
  3.64 key columns in every mode (`CHIP_REF_COLUMN_DP`): docked 389 x 96 at x 345 (unchanged),
  one-handed 341 x 90 ("Call Anna …"), floating 260 x 75 ("Call Ann…").
- Floating needs the floating stream to give the strip its key area's side pad (14.3 px at 743 px)
  and an 80/102 `stripControlScale`; this branch has neither (KeyboardTheme is not ours), so the
  floating numbers are tested on StripGeometry only.

## R5-08 Masked chip

- Round dots, 10.33 px across, 18 px pitch, centred in their pitch, 1.38 px below the chip's middle;
  14 dots give a 372 px chip at x 354. A chip too narrow for all draws as many as fit.
- The chip is drawn at its rounded width, so `maskDotsThatFit` allows half a pixel of slack: a scaled
  chip (one-handed, 8 dots: 135.06 px of room for 135.53) keeps its last dot.

## R5-09 Chip glyph and chip font

- `ChipGlyphs.CLIP` rebuilt from measured parts (`ClipBoardShape`): rendered at 3x it has Gboard's ink
  box (x 366..407, y 1556..1605), no pixel off by more than half its coverage, ink 1063 vs 1046.
- LINK uses the same board and clip; the chain moves down 1.1 units with the taller board. MAC unchanged.
  ClipPanel draws `ChipGlyphs.CLIP` too, so its glyph changes with it.
- Chip label font: Frog Strip Sans Chip (`res/font/strip_chip.ttf`, Google Sans Flex wght 450 /
  wdth 86, OFL), predicted width +0.5 px, ink x0.991 light / x1.005 dark against Gboard.

## R5-10 Suggestion words

- Frog Strip Sans Word (`res/font/strip_word.ttf`, wght 344 / wdth 85): predicted ink x0.991..x1.015
  and width within 1.2 px for th, the, helo, hello (bold), help, both themes (hello light only: Gboard's
  dark typo_helo run did not bold it, a prediction difference outside the strip).
- Slots: equal side slots over 129.5..943.4 px (260 | 293 | 260) and dividers drawn from the slot's
  left edge, 1 dp wide (left pixels 390 and 683): word centres move 2-3 px right onto Gboard's.
- Tops were already within 1 px; no baseline change.

## Verification status

- R5-09 / R5-10 font numbers are FreeType predictions from the instancing tool, not device captures:
  the lead should recapture typing_partial, typo_helo and clip_strip (both themes) and record ink, x
  and tops here before these are counted at the 10 anchor.
- On a device with Google Sans Text (Pixel firmware) the strip uses that system face for chip and
  words, as the keys do; the fitted instances stand in for it elsewhere. Check on such a device
  whether Gboard's chip is heavier than its words there before switching the chip to a medium face.
- After the floatresize merge, build the floating strip's StripGeometry from the floating theme and
  check the chip is 261 +/- 3 x 75 +/- 1: with the docked side pad (6 dp) the key column gives 266 px.

## Merge hotspots

- FrogKeyboardService: `finishWord` (`endsOffer`), `settleGlide` (`endsOffer`), `endGlidedWord`,
  the new `separatorAfterUncomposedWord` and its calls in `onText`, `onSpace`, `onEnter`; `onPick`.
- Strip.kt: chip / suggestion code and the font fields; the class header doc still quotes the old
  48.3 / 52.5 dp suggestion span (header is not ours).
- README.md Google Sans Flex section and `assets/licenses/GoogleSansFlex-OFL.txt`: a new bullet and
  a new paragraph next to the key fonts' text.
- Floating: `theme.metrics.sidePad` and `stripControlScale` must be the floating keyboard's.
