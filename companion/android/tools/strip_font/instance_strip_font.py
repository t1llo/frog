#!/usr/bin/env python3
"""Builds Frog Keyboard's suggestion-strip fonts from the Google Sans Flex variable font, and fits them.

usage: instance_strip_font.py build VARIABLE_TTF [--out app/src/main/res/font] [--any-source]
       instance_strip_font.py fit VARIABLE_TTF CAPTURES [--wght F T S] [--wdth F T S]

VARIABLE_TTF is GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf from google/fonts (ofl/googlesansflex),
SIL Open Font License 1.1, no Reserved Font Name, pinned to the same release as the key fonts
(../key_font/instance_key_font.py). Two static instances are written, subset like the key fonts:

  strip_chip.ttf  Frog Strip Sans Chip: the clip chip's label ("Call Anna b…")
  strip_word.ttf  Frog Strip Sans Word: the suggestion words (fake-bolded by Android for the word
                  Space commits)

Both are plain instances (no per-glyph changes) at the locations in INSTANCES. They replace the key
face (google_sans_flex_regular.ttf, wght 380 / wdth 86) only where Gboard's strip text is heavier
(the chip) or lighter (the words) than that face draws it; a device with Google Sans Text uses that.

fit: measures the chip label and the five suggestion words on CAPTURES
(<scene>__<gboard|frog>__<light|dark>.png at 1080 px, the Frog ones drawn with
google_sans_flex_regular.ttf) and predicts each candidate location the way
../key_font/fit_key_font.py does: render at 8x with FreeType (Pillow), box-filter to 1080 px, average
16 sub-pixel phases, and scale the captured Frog ink and width by candidate / former render. It prints
the grid nearest Gboard (chip: ink and ink width; words: ink of th, the, helo, hello (bold), help).

Requires fontTools, Pillow and numpy.
"""
import argparse
import io
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'key_font'))
import instance_key_font as ikf  # noqa: E402

FONT_DIR = os.path.normpath(os.path.join(HERE, '..', '..', 'app', 'src', 'main', 'res', 'font'))
FORMER = os.path.join(FONT_DIR, 'google_sans_flex_regular.ttf')
FORMER_LOC = dict(wght=380, wdth=86, opsz=15, ROND=0, slnt=0)

INSTANCES = [
    # file name, family, style, OS/2 weight class, axis location
    ('strip_chip.ttf', 'Frog Strip Sans', 'Chip', 400, dict(wght=450, wdth=86, opsz=15, ROND=0, slnt=0)),
    ('strip_word.ttf', 'Frog Strip Sans', 'Word', 400, dict(wght=344, wdth=85, opsz=15, ROND=0, slnt=0)),
]

# How Frog draws them at 1080 px (3 px per dp, 360 dp): StripGeometry.CHIP_TEXT_SP and
# CHIP_LETTER_SPACING; SUGGESTION_TEXT_DP x widthScale (360 / 411).
CHIP_SIZE = 14.9 * 3
CHIP_SPACING = 0.0125
WORD_SIZE = 21.6 * 360.0 / 411.0 * 3

SS = 8
PHASES = [(x / 4.0, y / 4.0) for x in range(4) for y in range(4)]
INK_THR = 40

# Captured text: (scene, crop x0, y0, x1, y1, text, bold, themes). The chip label sits right of the
# chip glyph; each word in its suggestion slot.
CHIP = ('clip_strip', 420, 1545, 705, 1615, 'Call Anna b…', False, ('light', 'dark'))
WORDS = [
    ('typing_partial', 130, 1545, 380, 1620, 'th', False, ('light', 'dark')),
    ('typing_partial', 398, 1545, 676, 1620, 'the', False, ('light', 'dark')),
    ('typo_helo', 130, 1545, 380, 1620, 'helo', False, ('light', 'dark')),
    # Gboard bolds the word Space commits in the light run only.
    ('typo_helo', 398, 1545, 676, 1620, 'hello', True, ('light',)),
    ('typo_helo', 694, 1545, 950, 1620, 'help', False, ('light', 'dark')),
]


def measure_capture(path, box):
    """Ink box width and ink (summed grey difference / 255 from the most common grey) in [box]."""
    x0, y0, x1, y1 = box
    g = np.asarray(Image.open(path).convert('L'), dtype=np.float32)[y0:y1, x0:x1]
    vals, counts = np.unique(g, return_counts=True)
    d = np.abs(g - vals[counts.argmax()])
    ys, xs = np.nonzero(d > INK_THR)
    return dict(w=float(xs.max() - xs.min() + 1), x0=float(xs.min() + x0), ink=float(d.sum() / 255.0))


AXIS_NAMES = {'Optical Size': 'opsz', 'Width': 'wdth', 'Weight': 'wght', 'Roundness': 'ROND', 'Slant': 'slnt'}


class Faces:
    """FreeType faces at SS x the size, by (source, size, location of a variable source)."""

    def __init__(self):
        self.cache = {}
        self.data = {}

    def face(self, src, size, loc=None):
        key = (src, round(size, 4), tuple(sorted(loc.items())) if loc else None)
        f = self.cache.get(key)
        if f is None:
            data = self.data.get(src)
            if data is None:
                data = self.data[src] = open(src, 'rb').read()
            f = ImageFont.truetype(io.BytesIO(data), size=size * SS, layout_engine=ImageFont.Layout.BASIC)
            if loc:
                # Pillow names the axes by their long names.
                values = []
                for axis in f.get_variation_axes():
                    name = axis['name'].decode() if isinstance(axis['name'], bytes) else axis['name']
                    values.append(loc.get(AXIS_NAMES.get(name, name), axis['default']))
                f.set_variation_by_axes(values)
            self.cache[key] = f
        return f


def render(f, text, size, spacing_em, bold, phase):
    """Coverage (0..1) of [text] at 1080 px. Letter spacing adds spacing_em x size per character, as
    Android's does; [bold] grows the outline by size / 24 in all, as Skia's FreeType backend fakes
    bold (FT_Outline_Embolden with ppem / 24)."""
    pad = 24
    spacing = spacing_em * size
    adv = f.getlength(text) / SS + spacing * len(text)
    w = int(adv + 2 * pad) + 2
    h = int(size * 1.8 + 2 * pad)
    im = Image.new('L', (w * SS, h * SS), 0)
    d = ImageDraw.Draw(im)
    stroke = size / 48.0 * SS if bold else 0
    x = (pad + phase[0]) * SS
    y = (int(h * 0.66) + phase[1]) * SS
    for ch in (text if spacing else [text]):
        d.text((x, y), ch, font=f, fill=255, anchor='ls', stroke_width=stroke, stroke_fill=255)
        x += f.getlength(ch) + spacing * SS
    return np.asarray(im, dtype=np.float32).reshape(h, SS, w, SS).mean(axis=(1, 3)) / 255.0


def model(f, text, size, spacing_em=0.0, bold=False):
    """(ink width, ink) averaged over the phases, at full contrast."""
    ws, inks = [], []
    for ph in PHASES:
        c = render(f, text, size, spacing_em, bold, ph) * 255.0
        ys, xs = np.nonzero(c > INK_THR)
        ws.append(xs.max() - xs.min() + 1)
        inks.append(c.sum() / 255.0)
    return float(np.mean(ws)), float(np.mean(inks))


def captured(captures, items):
    out = []
    for scene, x0, y0, x1, y1, text, bold, themes in items:
        for theme in themes:
            g = measure_capture(os.path.join(captures, f'{scene}__gboard__{theme}.png'), (x0, y0, x1, y1))
            f = measure_capture(os.path.join(captures, f'{scene}__frog__{theme}.png'), (x0, y0, x1, y1))
            out.append(dict(scene=scene, theme=theme, text=text, bold=bold, g=g, f=f))
    return out


def predict(faces, src, loc, item, size, spacing_em):
    """The captured Frog text redrawn with [src] (at [loc] when it is the variable font): width and ink
    from the capture plus the model's change."""
    old = model(faces.face(FORMER, size), item['text'], size, spacing_em, item['bold'])
    new = model(faces.face(src, size, loc), item['text'], size, spacing_em, item['bold'])
    return item['f']['w'] + new[0] - old[0], item['f']['ink'] * new[1] / old[1]


def frange(a, b, s):
    v = a
    while v <= b + 1e-9:
        yield round(v, 3)
        v += s


def errors(faces, src, loc, target, chips, words):
    """Each captured item's predicted width error (px) and ink ratio against Gboard, and the score:
    chip: max(|width error| / 1 px, |ink ratio - 1| / 0.02); words: max(|ink ratio - 1| / 0.02,
    |width error| / 2 px)."""
    items, size, spacing, wtol = (chips, CHIP_SIZE, CHIP_SPACING, 1.0) if target == 'chip' else (words, WORD_SIZE, 0.0, 2.0)
    errs = []
    for it in items:
        w, ink = predict(faces, src, loc, it, size, spacing)
        errs.append((w - it['g']['w'], ink / it['g']['ink']))
    score = max(max(abs(e[0]) for e in errs) / wtol, max(abs(e[1] - 1) for e in errs) / 0.02)
    return score, errs


def cmd_fit(a):
    faces = Faces()
    chips = captured(a.captures, [CHIP])
    words = captured(a.captures, WORDS)
    print('captured (Gboard | Frog former):')
    for it in chips + words:
        print(f"  {it['scene']:15s} {it['theme']:5s} {it['text']:14s} w {it['g']['w']:.0f} | {it['f']['w']:.0f}"
              f"  ink {it['g']['ink']:.0f} | {it['f']['ink']:.0f}  ratio {it['f']['ink'] / it['g']['ink']:.3f}")
    if a.static:
        # Check a built font: the predictions for the font file itself.
        score, errs = errors(faces, a.static, None, a.target, chips, words)
        items = chips if a.target == 'chip' else words
        for it, (dw, r) in zip(items, errs):
            print(f"  {os.path.basename(a.static)}: {it['scene']} {it['theme']} {it['text']}: width {dw:+.1f} px, ink x{r:.3f}")
        print(f'  score {score:.2f}')
        return
    results = []
    for wght in frange(*a.wght):
        for wdth in frange(*a.wdth):
            loc = dict(wght=wght, wdth=wdth, opsz=15, ROND=0, slnt=0)
            score, errs = errors(faces, a.variable_ttf, loc, a.target, chips, words)
            results.append((score, wght, wdth, errs))
    results.sort(key=lambda r: r[0])
    for score, wght, wdth, errs in results[:a.top]:
        cells = ' '.join(f'{dw:+.1f}px/{r:.3f}' for dw, r in errs)
        print(f'wght {wght:6.1f} wdth {wdth:5.1f}  score {score:.2f}  {cells}')


def build_instance(src, loc):
    from fontTools.ttLib import TTFont
    from fontTools.varLib import instancer
    from fontTools.subset import Subsetter
    vf = TTFont(src)
    static = instancer.instantiateVariableFont(vf, loc, updateFontNames=False)
    for tag in ('STAT', 'MVAR', 'HVAR', 'avar', 'fvar', 'gvar', 'cvar'):
        if tag in static:
            del static[tag]
    sub = Subsetter(ikf.subset_options())
    sub.populate(unicodes=ikf.unicodes())
    sub.subset(static)
    return static


def cmd_build(a):
    digest = ikf.sha256(a.variable_ttf)
    if digest != ikf.PINNED_SHA256 and not a.any_source:
        sys.exit(f'{a.variable_ttf}: SHA-256 {digest} is not the pinned release {ikf.PINNED_SHA256} (use --any-source)')
    os.makedirs(a.out, exist_ok=True)
    from fontTools.ttLib import TTFont
    former = TTFont(FORMER)
    for file_name, family, style, weight_class, loc in INSTANCES:
        font = build_instance(a.variable_ttf, loc)
        # The key face's vertical metrics, so the strip places these baselines exactly where it did.
        for tag, fields in (('hhea', ('ascent', 'descent', 'lineGap')),
                            ('OS/2', ('sTypoAscender', 'sTypoDescender', 'sTypoLineGap', 'usWinAscent', 'usWinDescent'))):
            for field in fields:
                setattr(font[tag], field, getattr(former[tag], field))
        ikf.set_names(font, style, weight_class, family)
        ikf.save(font, a.out, file_name)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    b = sub.add_parser('build')
    b.add_argument('variable_ttf')
    b.add_argument('--out', default=FONT_DIR)
    b.add_argument('--any-source', action='store_true', help='skip the SHA-256 pin of the variable font')
    f = sub.add_parser('fit')
    f.add_argument('variable_ttf')
    f.add_argument('captures')
    f.add_argument('--target', choices=('chip', 'words'), default='chip')
    f.add_argument('--wght', nargs=3, type=float, default=(380, 480, 10))
    f.add_argument('--wdth', nargs=3, type=float, default=(86, 86, 2))
    f.add_argument('--top', type=int, default=8)
    f.add_argument('--static', help='predict this built font instead of searching the variable font')
    a = ap.parse_args()
    {'build': cmd_build, 'fit': cmd_fit}[a.cmd](a)


if __name__ == '__main__':
    main()
