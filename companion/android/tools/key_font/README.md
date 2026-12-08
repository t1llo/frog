# Key label fonts

`instance_key_font.py` builds the two fonts in `app/src/main/res/font/` from the Google Sans Flex
variable font (google/fonts, `ofl/googlesansflex`, SIL Open Font License 1.1, no Reserved Font
Name; licence in `app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`).

```
pip install fonttools
python3 tools/key_font/instance_key_font.py 'GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf'
```

The source file's SHA-256 is pinned in the script; `--any-source` accepts another release. The
fonts keep the source's `head.modified`, so a rebuild is byte-for-byte identical to the checked-in
files.

| File | wght | wdth | opsz | ROND | slnt | Size |
| --- | --- | --- | --- | --- | --- | --- |
| `google_sans_flex_regular.ttf` | 380 | 86 | 15 | 0 | 0 | 110,640 bytes |
| `google_sans_flex_medium.ttf` | 485 | 100 | 15 | 0 | 0 | 110,568 bytes |

Both keep 490 characters: Basic Latin, Latin-1, the Latin Extended-A/B and Vietnamese letters the
accent panels use, punctuation, currency, super/subscripts, fractions and the symbol pages' math
signs. The variable font has no π, ✓, ∆ or ★: ∆ and ★ come from the system font, π and ✓ are drawn
as vectors (`KeyGlyphs.Glyph.PI`, `KeyGlyphs.Glyph.CHECK`).

## How the locations were chosen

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

## Symbols page 2 against Gboard

Predicted from the fonts and `KeyGlyphs` paths rendered at 1080 px (FreeType at 8x supersampling;
the same renderer put the former font within 1.5 px and 3-10% heavier than Frog's own capture), as
ink (summed coverage) and ink box relative to the key centre (left, top, right, bottom, px):

| Glyph | Gboard ink | Frog ink | Gboard box | Frog box |
| --- | --- | --- | --- | --- |
| ¢ (raised 1.5 px) | 595.5 | 568.4 (0.95) | -16, -26, 16, 24 | -14, -25, 16, 23 |
| √ | 608.7 | 608.8 (1.00) | -22.5, -32.5, 24.5, 28.5 | -21, -32, 23, 29 |
| π (vector) | 606.6 | 609.0 (1.00) | -21.5, -17.5, 22.5, 20.5 | -21.5, -17.5, 22.5, 20.5 |
| § | 873.6 | 886.6 (1.01) | -14.5, -26.5, 16.5, 40.5 | -15, -27, 15, 41 |
| © (as ®) | 399.5 | 394.5 (0.99) | -16, -27, 17, 7 | -15, -26, 15, 6 |
| ® | 423.1 | 409.3 (0.97) | -16.5, -27, 16.5, 7 | -15, -26, 15, 6 |
| ✓ (vector) | 412.5 | 410.0 (0.99) | -30.5, -26, 33.5, 25 | -29.5, -25, 33.5, 25 |

Every glyph is within 10% of Gboard's ink and 2 px of its box.
