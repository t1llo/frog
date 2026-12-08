# Suggestion strip fonts

`instance_strip_font.py` builds the two strip fonts in `app/src/main/res/font/` from the same
pinned Google Sans Flex variable font as the key fonts (google/fonts, `ofl/googlesansflex`, SIL Open
Font License 1.1, no Reserved Font Name; licence in
`app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`).

```
pip install fonttools pillow numpy
python3 tools/strip_font/instance_strip_font.py build 'GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf'
```

A rebuild is byte-for-byte identical to the checked-in files.

| File | Family | Location (wght / wdth / opsz) | Size | Draws |
| --- | --- | --- | --- | --- |
| `strip_chip.ttf` | Frog Strip Sans Chip | 450 / 86 / 15 | 110,612 bytes | the clip chip's label ("Call Anna b…") |
| `strip_word.ttf` | Frog Strip Sans Word | 344 / 85 / 15 | 110,616 bytes | the three suggestion words (Android fakes the bold of the word Space commits) |

Plain instances, no per-glyph changes, subset to the key fonts' 490 characters, with the key face's
vertical metrics so the strip's baselines do not move. Gboard draws the chip's label heavier and
the suggestion words lighter than the key face (wght 380) the strip used before. A device with
Google Sans Text uses that instead (`Strip.stripFace`).

`fit` measures the chip label and five suggestion words on 1080 px captures of Gboard and Frog
(`<scene>__<gboard|frog>__<light|dark>.png`) and predicts each candidate location from a FreeType
render at 8x, 16 sub-pixel phases, scaled from the captured Frog text. Predicted against Gboard:

- chip "Call Anna b…": width +0.5 px, ink x0.991 (light) and x1.005 (dark);
- words th, the, helo, hello (bold, light only), help: ink x0.991 to x1.015, width -1.2 to +1.2 px.

```
python3 tools/strip_font/instance_strip_font.py fit GSF.ttf CAPTURES --target chip --wght 430 470 5
python3 tools/strip_font/instance_strip_font.py fit GSF.ttf CAPTURES --target words --static app/src/main/res/font/strip_word.ttf
```

Both are Modified Versions of Google Sans Flex under the OFL, renamed so they are never mistaken for
the original.
