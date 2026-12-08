# Round 5: emoji panel, search and skin tones

Measured on the r04 captures (1080 x 2412 px, density 3: 3 px = 1 dp), both themes.

## 1. Section header width

"SMILEYS AND EMOTIONS": Gboard's ink spans x 37-529 (493 px) and Frog's spanned 38-540 (503 px) at
0.102 em of tracking. The label has 20 characters, so the first and last glyph are 19 tracking steps
apart. 10 px less over 19 steps at 36 px is 0.0146 em, so the tracking is now 0.0874 em. Android puts
half a step before the first glyph, so the drawing x went from 36.9 to 36.17 px to move the first ink
from 38 to 37. Size, weight and baseline are unchanged. Every section label (the grid's and the sticky
one, emoji and emoticons) uses the same paint.

The labels and the corner marks now use Material's outline tone on Dynamic Color (system_neutral2_500
light, _400 dark). Gboard draws both in #75777F / #8F9099; Frog's labels were #76777E / #93949C. The
captures only cover Dynamic Color, so the other theme styles keep their old, lighter mark blend.

## 2. Row positions: no change needed

The plain faces' ink tops are at the same place in both, in both themes: y 1373, 1508, 1643, 1778, 1913
and 2048. That is a whole 135 px pitch, which Frog already uses, so a 135.67 px float pitch would
break it. The rows that looked 1-3 px off are single glyphs that Gboard's bundled emoji font draws
differently from the system font Frog uses: rolling on the floor (1368 vs 1371), loudly crying, smiling
face with hearts, melting face, and the tongue faces of row 4 (1775 vs 1778, same height). Cell by
cell, every other emoji has the same bbox. Matching those few would mean shipping Gboard's emoji font
version, so I skipped them. `EmojiPanelLayoutTest.rowsKeepGboardsWholePixelPitch` pins the row tops.

Accepted residual for check 10: those few glyphs (row 4 columns 5-8 and a few cells of rows 1-3) stay
3 px off. A per-codepoint offset table was considered and rejected: the offsets depend on the
device's system emoji font version, so a table tuned to one capture device would misplace the same
glyphs on every other font version.

## 3. Scroll thumb

Gboard's thumb is on screen in every emoji capture, taken 1.2 s after opening (x 1077, y 1276-1301).
It is gone from every skin_tone capture, taken about 2 s after a tab jump with the popup open. So it
shows on opening and fades like a platform scroll bar. Frog's had fading turned off, so it stayed.

Fading is back on. The grid's ScrollView (`GridScroll`) does three things:
- It holds the thumb for `OPEN_THUMB_MS` (1.7 s) after `open()`, so it is still there at Gboard's
  1.2 s capture and gone by 2 s.
- It ignores the wake-ups from tab jumps and the opening scroll (`EmojiPanelLayout.ThumbGate`). A
  jump wakes it twice: `scrollTo` at once, and the zero-velocity fling (which stops a running one) on
  the next frame, when `ScrollView.computeScroll` finds the scroller running. The gate stays quiet
  until the first `computeScroll` after the jump has run, or until a finger goes down.
- A finger scroll gets the platform's own delay and fade.

The skin-tone popup never wakes it.

## 4. Skin-tone corner marks

The brief said Frog's mark sits 3-4 px right of and below Gboard's. On skin_tone, Gboard's is lower:
- Gboard's mark is a right triangle with 12.5 px legs. Its right edges are at 129.75, 246.75 and 362.75
  for the first three columns, and its bottom is at 1485.75 for the row starting at 1352. It is
  drawn in the outline tone.
- Frog's was 13.5 px, with its bottom at 1476.5 (9 px too high), in a lighter grey (#AAABAF against
  #75777F).

The mark is now 12.5 px. Its right edge is 56.42 px right of the cell's centre (all three columns
within 0.35 px) and its bottom is 66.25 px under the row's centre. `skinToneMarkSitsInGboardsCorner`
pins this. The smileys in the emoji capture have no variants, so they have no marks.

## 5. People tab icon

The new icon is my own vector on the tabs' 24-unit grid: a person standing upright, with one arm
raised in a hook, the other angled down and two straight legs.
- It is built from simple shapes (circle, rectangles and two stroked arms with square ends), fitted by
  least squares to the coverage of Gboard's rendered tab.
- In the fit at 54 px it lands on Gboard's bbox exactly (x 973-1009, y 1186-1231) with ink 99% of
  Gboard's.
- The old icon was 27 x 47 px against Gboard's 37 x 46 px.
- The other tabs are unchanged.

## 6. Search field

The query starts in the same place in both ('c' ink from x 145). Gboard's caret covers x 210-215 and
Frog's covered 213-218, because Frog added a 1 dp gap after the text's advance. The caret now starts
at `floor(textX + advance)` (`EmojiSearchLayout.caretX`), which is x 210. The header's "Search emoji"
title already starts at x 158 in both. The field shows no hint in these captures, so there was nothing
else to move.

Left alone: Gboard's 'a' and 't' in the query are 2-3 px wider than Frog's. That is a font difference
in the query field, not an offset.

## Delete

The bar's Delete calls the service's `onDelete(repeat)`, which the touch stream owns. With
`TouchRules.deletesWord` always false, every repeat takes the `Graphemes.lastLength` path, so a held
Delete removes one whole emoji at a time. Its timing follows `TouchConfig.REPEAT_START_MS` and
`REPEAT_INTERVAL_MS`.
