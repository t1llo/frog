# Key label fonts

`instance_key_font.py` builds the four fonts in `app/src/main/res/font/` from the Google Sans Flex
variable font (google/fonts, `ofl/googlesansflex`, SIL Open Font License 1.1, no Reserved Font
Name; licence in `app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`).

```
pip install fonttools
python3 tools/key_font/instance_key_font.py 'GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf'
```

The source file's SHA-256 is pinned in the script; `--any-source` accepts another release. The
fonts keep the source's `head.modified`, so a rebuild is byte-for-byte identical to the checked-in
files.

| File | Family | Base location (wght / wdth / opsz) | Size | Draws |
| --- | --- | --- | --- | --- |
| `key_label_regular.ttf` | Frog Key Sans | 380 / 86 / 15, per-glyph adjustments | 111,352 bytes | key letters, digits and symbols, key previews and long-press panels |
| `key_label_medium.ttf` | Frog Key Sans Medium | 485 / 100 / 15, per-glyph adjustments | 110,780 bytes | ?123, ABC, =\\<, 12/34, corner hint digits |
| `google_sans_flex_regular.ttf` | Google Sans Flex | 380 / 86 / 15 | 110,640 bytes | suggestion strip, panels, space bar |
| `google_sans_flex_medium.ttf` | Google Sans Flex Medium | 485 / 100 / 15 | 110,568 bytes | the same, medium |

ROND and slnt are 0 everywhere. All four keep 490 characters: Basic Latin, Latin-1, the Latin
Extended-A/B and Vietnamese letters the accent panels use, punctuation, currency,
super/subscripts, fractions and the symbol pages' math signs. The variable font has no π, ✓, ∆ or
★: ★ comes from the system font, π, ✓ and ∆ are drawn as vectors (`KeyGlyphs.Glyph.PI`,
`KeyGlyphs.Glyph.CHECK`, `KeyGlyphs.Glyph.DELTA`). Frog Key Sans is a Modified Version of Google
Sans Flex under the OFL, renamed so it is never mistaken for the original.

## Frog Key Sans: fitted glyph by glyph

Gboard's key labels are not one Google Sans Flex instance: at the same 50 px cap height its
ascenders and i/j dots stand 3 px higher than Flex's, many capitals are 3-4 px wider, and each
symbol has its own size and weight. One location cannot match them all (the former instances left
109 of the 262 labels measured on the letter, symbol and number pages more than 2 px or 5% ink
off), so Frog Key Sans takes every glyph from the base location and moves only those that miss: to
another wght / wdth location, scaled
(x, y), with its ascender raised, or shifted vertically. Accented letters built on a moved glyph
come from the same location, so their accents stay centred.

The tools (Python 3 with fontTools, Pillow and numpy):

- `measure_labels.py GBOARD.png FROG.png` finds every key face on two 1080 px keyboard captures
  (`<scene>__<gboard|frog>__<light|dark>.png`) and prints each label's ink box, ink (summed
  contrast) and centre, Gboard against Frog, flagging more than 2 px or 5% apart.
- `fit_key_font.py search VARIABLE_TTF CAPTURES` renders each glyph over a wght x wdth grid (and
  scales with `--sx` / `--sy`) and prints the adjustment nearest Gboard's box and ink in both
  themes; `--table` prints them as `instance_key_font.py` entries.
- `fit_key_font.py check VARIABLE_TTF CAPTURES` builds the fonts from the tables and predicts every
  measured label; `labels` does the same for the labels fitted to a `KeyLabels.LabelBox`.

The prediction renders glyphs with FreeType at 8x supersampling, box-filtered to 1080 px and
averaged over 16 sub-pixel positions, at the size Frog computes. It puts Frog's own labels within
0.5 px of the capture with their ink a constant 0.96x (light) / 1.02x (dark), so a new font is
predicted from the capture: box = captured box + (new render - old render), ink = captured ink x
new / old. It also applies the label placement constants (`KeyLabels`) the captures predate.

Base: wght 380, wdth 86 (regular) and 485, 100 (medium). Ascender raises and shifts are font units
(2000 per em; 1 px at the 50 px cap is about 29 units); x and y scale about the ink centre (x keeps
the left side bearing). An entry may draw one of Flex's own alternate glyphs in the character's place
(`alt`); it is kept through subsetting. The app draws © at the height of the font's ®, so the ©
entry's scales only set its proportions (fitted by IoU against r04's symbols page 2: unaligned
0.71 -> 0.89, ink 0.99, box exact).

| Regular | wght | wdth | Shape |
| --- | --- | --- | --- |
| b d h | | | ascender +88 |
| f | 400 | 74 | ascender +88 |
| i | | | dot +80 |
| j | 460 | | dot +60, x 0.8 |
| k | 360 | | ascender +88 |
| l | 360 | 90 | ascender +88 |
| r m | | 78 | |
| t | 400 | 70 | |
| y | 420 | | |
| s | | 102 | |
| z | | 94 | |
| x | 360 | 98 | |
| c | 400 | 90 | |
| v | 360 | | |
| W | | 90 | |
| E L | | 102 | |
| T P | 360 | 102 | |
| Y 1 7 | 360 | | |
| U 0 | 360 | 98 | |
| A D K Z X N 5 6 9 | 360 | 94 | |
| S | 400 | 98 | |
| F | 360 | 106 | |
| G | 420 | 82 | |
| J V | | 94 | |
| C | 420 | | |
| B | | 98 | |
| 2 | | 90 | |
| @ $ ¢ | | 98, 102, 98 | y 1.04 |
| # | | 106 | |
| & / | | 102 | |
| - * | | | down 50, 54 |
| + | 340 | | down 79 |
| ( | | 82 | y 1.04 |
| ) | 360 | 94 | y 1.04 |
| " | 340 | 114 | y 0.88 |
| ' | 360 | 74 | y 0.92 |
| : | 340 | 90 | y 1.04 |
| ; | | 94 | y 1.04 |
| ? | 340 | 94 | |
| \` | | 90 | y 1.04, up 46 |
| \| | 360 | | y 0.92, up 93 |
| • | 460 | 78 | y 0.96 |
| √ % | | 94, 98 | |
| ÷ | 340 | | y 1.08, down 76 |
| × | 320 | 98 | y 0.96, down 83 |
| € | 300 | 118 | |
| ^ | 360 | 106 | |
| ° | 360 | 82 | y 0.96 |
| = | | | y 0.96, down 90 |
| } | 360 | 102 | |
| © | 300 (opsz 8) | | Flex's `copyright.alt` (smaller c, rounder ring), x 1.72, y 1.65 |
| ® | 340 | 106 | y 1.04 |
| ™ | 320 | | |
| < | 300 | | y 1.12 |
| > | 320 | 78 | y 1.12 |
| , | 400 | 118 | y 0.92 |
| . | 340 | | |

| Medium | wght | wdth | Shape |
| --- | --- | --- | --- |
| 1 6 | 480 | 98 | |
| 2 3 | 500 | 94 | |
| 5 | 540 | 82 | |
| 8 | 460 | 98 | |
| 9 | 500 | 98 | y 0.95 |
| 0 | 500 | 90 | |
| = \\ < | 580 | | |

The medium digits are the corner hints' (Gboard's are narrower than Flex's at its 22.5 px cap);
=, \\ and < are heavier for the =\\< key, which Gboard draws larger and bolder than ?123.

### Predicted against Gboard

From the round-2 Gboard and Frog captures (1080 x 2412, light and dark), every label they
measure: 321 ink boxes and inks over both themes. Worst error per page, before (the former
Google Sans Flex instances) and after:

| Page | Labels | Width / height, px | Ink |
| --- | --- | --- | --- |
| letters | 52 | 4 / 3 -> 1.1 / 1.2 | 9.0% -> 2.9% |
| capitals | 52 | 4 / 2 -> 1.2 / 1.8 | 9.7% -> 2.8% |
| corner hints (1 px allowed) | 20 | 2 / 2 -> 0.8 / 0.8 | 9.2% -> 4.8% |
| symbols | 52 | 4 / 2 -> 2.0 / 1.4 | 19.5% -> 4.5% |
| symbols page 2 | 52 | 10 / 7 -> 1.8 / 2.0 | 15.3% -> 3.4% |
| email @, URL / | 4 | 4 / 3 -> 1.2 / 1.0 | 9.2% -> 2.8% |
| number pad | 26 | 4 / 2 -> 1.1 / 1.9 | 8.3% -> 3.2% |
| phone pad digits | 24 | 4 / 2 -> 1.0 / 1.9 | 8.3% -> 2.9% |
| phone pad letters and + | 18 | 7 / 2 -> 1.8 / 0.5 | 22.2% -> 3.5% |

None is more than 2 px (hints: 1 px) or 5% ink from Gboard's. Mean ink against Gboard per page and
theme is 0.972-1.014 (was 0.908-1.055).

Labels fitted to Gboard's ink box (`KeyLabels.LabelBox`, `LabelFitter`). The size comes from the
label's bounds at 1000 px; the letter spacing is then corrected at the drawn size
(`LabelFitter.respace`), because hinted glyphs at key size draw narrower than the 1000 px outlines
scaled down ("=\\<" lost 2 px). Measured on Android's renderer (below), light / dark:

| Label | Gboard, px | Frog, px | Ink |
| --- | --- | --- | --- |
| ?123, bottom row | 87 x 34 | 86 / 88 x 34 | 1.002 / 0.998 |
| ?123, symbols page 2 row 3 (0.85 px outline) | 96 x 34 | 95 x 33 | 0.968 / 1.009 |
| ABC (0.2 px outline) | 89 / 90 x 34 | 89 x 34 | 0.973 / 0.966 |
| =\\< | 73 x 37 | 73 x 37 | 0.980 / 1.026 |
| 12 / 34 (1 px outline) | 51 x 69 | 52 x 69 | 0.971 / 1.044 |
| phone pad * # (0.2 px outline) | 75 x 41 | 76 x 40 / 42 | 1.002 / 0.997 |

### Checked on Android's renderer

The predictions above come from FreeType through Pillow, which does not hint, round advances or
apply letter spacing the way Android does. The labels were therefore also drawn by the real
`KeyboardView` under Robolectric's native graphics (`@GraphicsMode(NATIVE)`, SDK 35, 1080 px at
480 dpi), whose Skia / Minikin text stack matches the device: the round-2 build rendered this way
differs from its round-2 emulator captures by 0.03 grey levels on average, and `measure_labels.py`
reads identical tables from both. The rendered keyboard is pasted into the capture at the keyboard's
place (bottom at y 2268) and measured against Gboard's captures. Every label of rest_text, email,
URL, search, password, number, phone, shift, caps lock, symbols and symbols page 2 is then within
2 px (corner hints 1 px) and 5% ink of Gboard's in both themes, and the mean ink per page and theme
is 0.995-1.008. (rest_message differs on purpose: Frog does not capitalise automatically.)

Vector glyphs that stand in for font glyphs (",", "✓", "π", "∆") are outlined a little wider on
dark (`KeyLabels.textGlyphWeight`): Gboard draws them as text, which renders heavier light on dark
than a path does.

## How the base locations were chosen

Measured on Gboard and Frog captures at 1080 px wide (480 dpi, 360 dp), key letters at the same
50 px cap height. "Area" is the outline area from fontTools' `AreaPen` at equal cap height; "ink
width" is the rendered bounding box.

The former bundled regular (wght 400, wdth 100, opsz 12) drew letters 1.14x Gboard's ink. The
regular instance now matches it:

| Glyph | Area, new / old regular |
| --- | --- |
| q | 0.858 |
| m | 0.862 |
| a | 0.853 |
| e | 0.848 |
| ? | 0.875 |
| 1 | 0.873 |
| 2 | 0.841 |
| 3 | 0.854 |
| mean | 0.858 |

The round-2 brief asked for every one of these eight ratios to fall in 0.84-0.86. No location of the
variable font does that while keeping m, w and q within 3% of Gboard's widths: the eight ratios
always spread at least 0.023 (searched wght 346-400, wdth 80-100, opsz 9-24, ROND 0-100), more than
the 0.020 window. The two nearest alternatives both fit Gboard worse than the chosen location:

| Location (wght / wdth / opsz) | Ratios | m width | Letter ink vs Gboard | Letters within 5% |
| --- | --- | --- | --- | --- |
| 380 / 86 / 15 (chosen) | 0.841-0.875 | +1.8% | 0.989 | 22 / 25 |
| 363 / 86 / 14.25 (closest to the window with widths < 3%) | 0.837-0.861 | +2.7% | 0.975 | 19 / 25 |
| 352 / 88 / 13.75 (all inside the window) | 0.840-0.860 | +4.4% | 0.974 | 19 / 25 |

The window was itself derived from Gboard's ink, so the chosen location keeps the measured ink match
(the brief's own goal: weight within 5%) rather than the proxy.

| Ink width (px) | Gboard | New regular | Difference |
| --- | --- | --- | --- |
| m | 49 | 49.9 | +1.8% |
| w | 49 | 49.1 | +0.2% |
| q | 34 | 33.7 | -1.0% |

Over the lower-case letters the mean width error fell from 3.2 px to 1.1 px, and predicted letter
ink against Gboard went from 1.143 to 0.989 (22 of 25 letters within 5%; s 0.91, y 0.92 and j 1.05
are the outliers).

The medium instance draws ?123, ABC and the corner hint digits. At wght 485, wdth 100 its ?123 has
0.93x the area and 0.97x the advance of the former wght 500 instance (Gboard's ?123 was 2 px
narrower than Frog's); the hint digits, at 0.95x Gboard's ink with the former regular, would drop to
0.82x with the new regular, so they use the medium (about 1.04x).

