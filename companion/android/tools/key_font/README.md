# Key label fonts

`instance_key_font.py` builds the two fonts in `app/src/main/res/font/` from the Google Sans Flex
variable font (google/fonts, `ofl/googlesansflex`, SIL Open Font License 1.1, no Reserved Font
Name; licence in `app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`).

```
pip install fonttools
python3 tools/key_font/instance_key_font.py 'GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf'
```

The source file's SHA-256 is pinned in the script; `--any-source` accepts another release.

| File | wght | wdth | opsz | ROND | slnt | Size |
| --- | --- | --- | --- | --- | --- | --- |
| `google_sans_flex_regular.ttf` | 380 | 86 | 15 | 0 | 0 | 110,640 bytes |
| `google_sans_flex_medium.ttf` | 485 | 100 | 15 | 0 | 0 | 110,568 bytes |

Both keep 490 characters: Basic Latin, Latin-1, the Latin Extended-A/B and Vietnamese letters the
accent panels use, punctuation, currency, super/subscripts, fractions and the symbol pages' math
signs. The variable font has no π, ✓, ∆ or ★: π, ∆ and ★ come from the system font, ✓ is drawn as
a vector (`KeyGlyphs.Glyph.CHECK`).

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
