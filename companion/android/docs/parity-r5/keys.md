# Parity r5: keys

Branch `gboard/r5-keys` (from `gboard/r4-merge`). Ledger items R5-13 (glyph shapes), R5-14 (letter
ink, key edges, pad background) and R5-15 (dark pressed function keys).

All measurements are against the r04 Gboard 15.1 captures (1080 x 2412, 480 dpi; 3 px = 1 dp),
both themes, with Frog rendered by Robolectric's native renderer at the reference metrics and pasted
into the r04 Frog captures. "IoU" is the judge's unaligned IoU of the ink (contrast > 25 against
the key face) unless it says aligned.

## Key edges (R5-14)

Gboard's docked key cells are whole pixels, shared out like a weighted `LinearLayout`: each key
takes the floor of its share of what is left and the leftovers go to the keys on the right; an
indented row's span is rounded inwards (60..1020 on the letters' second row). Frog now lays out
docked rows the same way (`KeyboardGeometry.cellEdges`), so every face edge falls on Gboard's pixel
column in the render: letters (text, email, URL), password bottom row, both symbols pages and the
pads. `KeyboardGeometryTest.dockedFacesFallOnGboardsPixelColumnsExactly` pins the columns at the
reference metrics (360 dp). One-handed mode keeps its own rounding.

## Top shadow and pad background (R5-14)

Gboard's shadow over the keyboard is a stepped ramp, not a smooth gradient: 11 rows on the letters
pages, 9 on the pads. Frog draws the same per-row alphas (`TopShadow`, one 1-px rect per row, no
shader), so the composite over the background matches row for row in both themes (light
237..229, dark 30/29). `KeyPaletteTest.topShadowMatchesGboardsRowsOverTheBackground` pins both
profiles and their resampling at other densities.

## Letter ink (R5-14)

Gboard's letters differ from the key font in shape, so their ink centres sit off the ink-box
centre by up to 2.5 px ("G"), 1.5 px ("r", "k"). `KeyLabels.letterGlyphDx` moves each letter by the
measured amount (labels draw at whole pixels, so each shift lands the centre within half a pixel).
Rendered against rest_text and shift, every letter's ink x is within 0.6 px of Gboard's (a, s, f,
j, k included). The remaining vertical offsets of "y" and "j" (about 1.3 px) are their tails' and
hooks' shapes, not their placement.

## Glyph shapes (R5-13)

| Glyph | Approach | Before | After (light / dark) |
| --- | --- | --- | --- |
| ";" (symbols) | vector: round dot over a straight tapered wedge at Gboard's slant, fitted to coverage | 0.70 | 0.97 / 0.94, ink 1.00 / 0.98, box exact |
| ✓ | vector refit (points and stroke) | 0.76 | 0.96 / 0.96 |
| © | Flex's own `copyright.alt` at wght 300, opsz 8, proportions fitted by IoU; drawn at ®'s height | 0.71 | 0.89 / 0.88, ink 0.99, box exact |
| ® | placement (a pixel right, 2 px lower) | 0.59 | 0.79 / 0.83 |
| =\< | label box placed a pixel right, 2 px up | 0.61 | 0.77 / 0.78 |
| smiley (rest_text) | none needed: the whole-pixel key cells removed its 1 px offset | 0.82 | 0.97 |
| pad 1 / 3 / 4 | pad digits a pixel left (`KeyLabels.padGlyphDx`) | 0.81 / 0.76 / 0.74 | 0.95 / 0.89 / 0.86 |
| symbols ' ! # @ ~ | whole-pixel moves (`symbolsGlyphDx`, `glyphDy`) | 0.68 / 0.79 / 0.84 / 0.79 / 0.71 | 0.95 / 0.89 / 0.90 / 0.85 / 0.87 |
| symbols 2 / 6 / 7 / 9 | vectors (`VectorDigits`): ring or arc or bar plus a quadratic stem, fitted to coverage | 0.78 / 0.67 / 0.62 / 0.67 | 0.93 / 0.93 / 0.90 / 0.94 (dark 0.93 / 0.93 / 0.95 / 0.93), boxes within 1 px |
| number pad 2 / 6 / 7 / 9 | the same, fitted on the pad (1.3x) | 0.79 / 0.68 / 0.65 / 0.66 | 0.93 / 0.94 / 0.96 / 0.95 (dark 0.91 / 0.93 / 0.94 / 0.95) |
| phone pad 2 / 6 / 7 / 9 (digit only) | the pad vectors at the phone pad's digit position | 0.79 / 0.66 / 0.66 / 0.66 | 0.91 / 0.90 / 0.93 / 0.90 (dark 0.89 / 0.90 / 0.92 / 0.90) |

Pad "2" before and after its whole-pixel move: aligned IoU 0.79 / 0.77 both times (its box moved from
2 px right of Gboard's to 1 px); the shape, not the place, held it back, and the vector now fixes
that.

The vectors are built from primitives (circle, ellipse, arc, polygon, stroked polyline, quadratic)
fitted by coordinate descent to the captures' coverage, as for ✓ and ";"; no Gboard or Google Sans
outline is traced. © uses a glyph that ships in the OFL Google Sans Flex (see
`tools/key_font/README.md`).

All of these corrections (the shift tables, the vector ";" and the vector digits) were measured
with the bundled Frog Key Sans, so they apply only when the keys draw with it
(`KeyboardTheme.keyLabelsFitted`). On a device that has Google Sans Text, Gboard's own face, the
keys draw its glyphs untouched. The letter table applies on the letters page only, the symbols table
on the two symbols pages only; the letters page's number row was never measured and keeps its digits
ink-centred.

Not done, and why:

- ?123 on symbols page 2 (0.70): the difference is the medium face's digit shapes ("1"'s flag, "2");
  widening or moving the label box made it worse (0.67), so the box stays as it was.
- ® (0.81 / 0.78 aligned): Flex has no alternate ®, and the gap is the R's shape inside the ring.
- =\< (0.79 / 0.79 aligned): the font's backslash is a pixel shorter against its = and < than
  Gboard's, so no box size or position fixes both the shape and the box (tried 73 x 38 at dy 0 and
  73 x 37 at dy -1: 0.79-0.81 aligned, ink up to 1.08). The box stays as it was.
- €, "=" on page 2 (0.63-0.68): shape and size of Flex's glyphs; left for a font-table pass.
- 1234 key on the symbols page (0.75): not re-fitted this round.

## Dark pressed function keys (R5-15)

`KeyboardTheme.DARK_PRESSED_FUNCTION = android.R.color.system_neutral2_400` (Material 3's outline
tone), the colour of Gboard's held Delete in dark; the Clean palette falls back to `#8F9099`
(`CLEAN_DARK_PRESSED_FUNCTION`). **Video-derived**: read off the r04b screen recording of a held
key, not a still capture, so it carries the recording's colour handling. Light stays `#C5CEE8`.
Pinned in `KeyPaletteTest`.

## Unchanged guards

Enter #B0C6FF / #001945, ?123 #C0C6DC / #151B2C, pad delete #FDD7FA / #2A122C and dark function keys
#44464F / #E2E2E9 are untouched; hint digit placement is unchanged.
