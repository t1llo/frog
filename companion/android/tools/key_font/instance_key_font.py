#!/usr/bin/env python3
"""Builds Frog Keyboard's bundled key-label fonts from the Google Sans Flex variable font.

usage: instance_key_font.py VARIABLE_TTF [--out app/src/main/res/font] [--any-source]

VARIABLE_TTF is GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf from google/fonts (ofl/googlesansflex),
SIL Open Font License 1.1, no Reserved Font Name. Its SHA-256 is pinned below so a rebuild is
byte-for-byte reproducible; pass --any-source to accept another release.

Four fonts are written, each subset to the characters the keyboard draws (Latin, Latin-1, Latin
Extended-A accents, punctuation, currency and the symbol pages):

  key_label_regular.ttf         Frog Key Sans: wght 380, wdth 86, opsz 15 with per-glyph adjustments
                                (REGULAR_GLYPHS); key letters, digits and symbols
  key_label_medium.ttf          Frog Key Sans Medium: wght 485, wdth 100, opsz 15 with MEDIUM_GLYPHS;
                                ?123, ABC, =\\<, 12/34 and the corner hint digits
  google_sans_flex_regular.ttf  static wght 380, wdth 86, opsz 15; strip and panels
  google_sans_flex_medium.ttf   static wght 485, wdth 100, opsz 15

The base locations were fitted to Gboard's key labels measured on 1080 px captures (see README.md
next to this script): at the same cap height the outline area of q m a e ? 1 2 3 is 0.86x
(0.84-0.88) the former wght 400 / opsz 12 instance, and the ink widths of m, w and q are within 2%
of Gboard's. The per-glyph adjustments come from fit_key_font.py, which predicts each glyph against
Gboard's ink box and ink; the README lists them and the predicted results.

Requires fontTools (pip install fonttools).
"""
import argparse
import copy
import hashlib
import os
import sys

from fontTools.misc.roundTools import otRound
from fontTools.pens.basePen import BasePen
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

PINNED_SHA256 = 'a9ac770798857d5e8ac593ced42b22e40a7c08cec98319f92b0eccc2783a77ba'

INSTANCES = [
    # file name, style name, OS/2 weight class, axis location
    ('google_sans_flex_regular.ttf', 'Regular', 400, dict(wght=380, wdth=86, opsz=15, ROND=0, slnt=0)),
    ('google_sans_flex_medium.ttf', 'Medium', 500, dict(wght=485, wdth=100, opsz=15, ROND=0, slnt=0)),
]

# Points above this height (font units; the x-height is 1036) belong to ascenders and i/j dots.
LIFT_FROM = 1150

# The key-label fonts: a base location plus per-character adjustments fitted to Gboard's key labels
# by fit_key_font.py (README.md lists the measurements). See build_key_label for the fields.
REGULAR_GLYPHS = {
    # Lower case: Gboard's ascenders and i/j dots stand 3 px (at a 50 px cap) above Flex's.
    'b': {'lift': 88},
    'd': {'lift': 88},
    'f': {'lift': 88, 'loc': {'wght': 400, 'wdth': 74}},
    'h': {'lift': 88},
    'i': {'lift': 80},
    'j': {'lift': 60, 'loc': {'wght': 460}, 'sx': 0.8},
    'k': {'lift': 88, 'loc': {'wght': 360}},
    'l': {'lift': 88, 'loc': {'wght': 360, 'wdth': 90}},
    'r': {'loc': {'wdth': 78}},
    't': {'loc': {'wght': 400, 'wdth': 70}},
    'y': {'loc': {'wght': 420}},
    's': {'loc': {'wdth': 102}},
    'z': {'loc': {'wdth': 94}},
    'x': {'loc': {'wght': 360, 'wdth': 98}},
    'c': {'loc': {'wght': 400, 'wdth': 90}},
    'v': {'loc': {'wght': 360}},
    'm': {'loc': {'wdth': 78}},
    # Capitals.
    'W': {'loc': {'wdth': 90}},
    'E': {'loc': {'wdth': 102}},
    'T': {'loc': {'wght': 360, 'wdth': 102}},
    'Y': {'loc': {'wght': 360}},
    'U': {'loc': {'wght': 360, 'wdth': 98}},
    'P': {'loc': {'wght': 360, 'wdth': 102}},
    'A': {'loc': {'wght': 360, 'wdth': 94}},
    'S': {'loc': {'wght': 400, 'wdth': 98}},
    'D': {'loc': {'wght': 360, 'wdth': 94}},
    'F': {'loc': {'wght': 360, 'wdth': 106}},
    'G': {'loc': {'wght': 420, 'wdth': 82}},
    'J': {'loc': {'wdth': 94}},
    'K': {'loc': {'wght': 360, 'wdth': 94}},
    'L': {'loc': {'wdth': 102}},
    'Z': {'loc': {'wght': 360, 'wdth': 94}},
    'X': {'loc': {'wght': 360, 'wdth': 94}},
    'C': {'loc': {'wght': 420}},
    'V': {'loc': {'wdth': 94}},
    'B': {'loc': {'wdth': 98}},
    'N': {'loc': {'wght': 360, 'wdth': 94}},
    # Digits.
    '1': {'loc': {'wght': 360}},
    '2': {'loc': {'wdth': 90}},
    '5': {'loc': {'wght': 360, 'wdth': 94}},
    '6': {'loc': {'wght': 360, 'wdth': 94}},
    '7': {'loc': {'wght': 360}},
    '9': {'loc': {'wght': 360, 'wdth': 94}},
    '0': {'loc': {'wght': 360, 'wdth': 98}},
    # Symbols.
    '@': {'loc': {'wdth': 98}, 'sy': 1.04},
    '#': {'loc': {'wdth': 106}},
    '$': {'loc': {'wdth': 102}, 'sy': 1.04},
    '&': {'loc': {'wdth': 102}},
    '-': {'dy': -50},
    '+': {'loc': {'wght': 340}, 'dy': -79},
    '*': {'dy': -54},
    '(': {'loc': {'wdth': 82}, 'sy': 1.04},
    ')': {'loc': {'wght': 360, 'wdth': 94}, 'sy': 1.04},
    '/': {'loc': {'wdth': 102}},
    '"': {'loc': {'wght': 340, 'wdth': 114}, 'sy': 0.88},
    "'": {'loc': {'wght': 360, 'wdth': 74}, 'sy': 0.92},
    ':': {'loc': {'wght': 340, 'wdth': 90}, 'sy': 1.04},
    ';': {'loc': {'wdth': 94}, 'sy': 1.04},
    '?': {'loc': {'wght': 340, 'wdth': 94}},
    '`': {'loc': {'wdth': 90}, 'sy': 1.04, 'dy': 46},
    '|': {'loc': {'wght': 360}, 'sy': 0.92, 'dy': 93},
    '•': {'loc': {'wght': 460, 'wdth': 78}, 'sy': 0.96},
    '√': {'loc': {'wdth': 94}},
    '÷': {'loc': {'wght': 340}, 'sy': 1.08, 'dy': -76},
    '×': {'loc': {'wght': 320, 'wdth': 98}, 'sy': 0.96, 'dy': -83},
    '¢': {'loc': {'wdth': 98}, 'sy': 1.04},
    '€': {'loc': {'wght': 300, 'wdth': 118}},
    '^': {'loc': {'wght': 360, 'wdth': 106}},
    '°': {'loc': {'wght': 360, 'wdth': 82}, 'sy': 0.96},
    '=': {'sy': 0.96, 'dy': -90},
    '}': {'loc': {'wght': 360, 'wdth': 102}},
    '%': {'loc': {'wdth': 98}},
    # Gboard's © has a smaller c in a rounder ring than Flex's default: its copyright.alt (the app
    # sizes it to ®'s height, so sx/sy only set its proportions and the scale it is drawn from).
    '©': {'alt': 'copyright.alt', 'loc': {'wght': 300, 'opsz': 8}, 'sx': 1.72, 'sy': 1.65},
    '®': {'loc': {'wght': 340, 'wdth': 106}, 'sy': 1.04},
    '™': {'loc': {'wght': 320}},
    '<': {'loc': {'wght': 300}, 'sy': 1.12},
    '>': {'loc': {'wght': 320, 'wdth': 78}, 'sy': 1.12},
    ',': {'loc': {'wght': 400, 'wdth': 118}, 'sy': 0.92},
    '.': {'loc': {'wght': 340}},
}
MEDIUM_GLYPHS = {
    # Corner hint digits (22.5 px caps): Gboard's are narrower.
    '1': {'loc': {'wght': 480, 'wdth': 98}},
    '2': {'loc': {'wght': 500, 'wdth': 94}},
    '3': {'loc': {'wght': 500, 'wdth': 94}},
    '5': {'loc': {'wght': 540, 'wdth': 82}},
    '6': {'loc': {'wght': 480, 'wdth': 98}},
    '8': {'loc': {'wght': 460, 'wdth': 98}},
    '9': {'sy': 0.95, 'loc': {'wght': 500, 'wdth': 98}},
    '0': {'loc': {'wght': 500, 'wdth': 90}},
    # =\< is drawn larger and heavier than the other page keys.
    '=': {'loc': {'wght': 580}},
    '\\': {'loc': {'wght': 580}},
    '<': {'loc': {'wght': 580}},
}

KEY_LABEL_FONTS = [
    # file name, style name, OS/2 weight class, family, base location, per-character adjustments
    ('key_label_regular.ttf', 'Regular', 400, 'Frog Key Sans', dict(wght=380, wdth=86, opsz=15, ROND=0, slnt=0), REGULAR_GLYPHS),
    ('key_label_medium.ttf', 'Medium', 500, 'Frog Key Sans', dict(wght=485, wdth=100, opsz=15, ROND=0, slnt=0), MEDIUM_GLYPHS),
]

# Unicode ranges kept in the subset (inclusive). Characters the variable font lacks (π, ✓, ∆, ★, …)
# fall back to the system font or are drawn as vectors (KeyGlyphs).
RANGES = [
    (0x20, 0x7E), (0xA0, 0x17F), (0x181, 0x181), (0x18A, 0x18A), (0x18F, 0x18F), (0x198, 0x199),
    (0x1A0, 0x1A1), (0x1AF, 0x1B0), (0x1B3, 0x1B4), (0x1CD, 0x1CE), (0x218, 0x21B), (0x237, 0x237),
    (0x300, 0x337), (0x1E44, 0x1E45), (0x1E62, 0x1E63), (0x1E80, 0x1E85), (0x1E9E, 0x1E9E),
    (0x1EA0, 0x1EF9), (0x2002, 0x200B), (0x2013, 0x2014), (0x2018, 0x201E), (0x2020, 0x2022),
    (0x2026, 0x2026), (0x202F, 0x202F), (0x2039, 0x203A), (0x2044, 0x2044), (0x2070, 0x209F),
    (0x20A0, 0x20C0), (0x2122, 0x2122), (0x2150, 0x215F), (0x21E6, 0x21E9), (0x2205, 0x2206),
    (0x2212, 0x2212), (0x221A, 0x221A), (0x2248, 0x2248), (0x2260, 0x2260), (0x2264, 0x2265),
    (0x2605, 0x2605), (0x03C0, 0x03C0),
]

MAX_BYTES = 120 * 1024


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def unicodes():
    out = set()
    for a, b in RANGES:
        out.update(range(a, b + 1))
    return sorted(out)


def set_names(font, style, weight_class, family='Google Sans Flex'):
    full = f'{family} {style}'
    ps = f"{family.replace(' ', '')}-{style}"
    name = font['name']
    # Plain family/style names (1/2) so Android picks the face by file, and no typographic names (16/17)
    # left over from the variable font.
    for nid in (16, 17, 25):
        name.removeNames(nameID=nid)
    if style == 'Regular':
        name.setName(family, 1, 3, 1, 0x409)
        name.setName('Regular', 2, 3, 1, 0x409)
    else:
        name.setName(f'{family} {style}', 1, 3, 1, 0x409)
        name.setName('Regular', 2, 3, 1, 0x409)
        name.setName(family, 16, 3, 1, 0x409)
        name.setName(style, 17, 3, 1, 0x409)
    name.setName(full, 4, 3, 1, 0x409)
    name.setName(ps, 6, 3, 1, 0x409)
    name.setName(f'{ps}; static instance for Frog Keyboard', 3, 3, 1, 0x409)
    font['OS/2'].usWeightClass = weight_class
    font['OS/2'].usWidthClass = 5


def subset_options():
    opts = Options()
    opts.layout_features = ['kern', 'liga', 'calt', 'ccmp', 'locl', 'mark', 'mkmk', 'case', 'frac', 'sups', 'tnum']
    opts.name_IDs = ['*']
    opts.name_languages = ['*']
    opts.notdef_outline = True
    opts.glyph_names = False
    opts.hinting = False
    opts.desubroutinize = True
    return opts


class _MapPen(BasePen):
    """Replays an outline into [out] with every point mapped through [fn]."""

    def __init__(self, out, fn):
        super().__init__(None)
        self.out = out
        self.fn = fn

    def moveTo(self, pt):
        self.out.moveTo(self.fn(pt))

    def lineTo(self, pt):
        self.out.lineTo(self.fn(pt))

    def qCurveTo(self, *points):
        self.out.qCurveTo(*[None if p is None else self.fn(p) for p in points])

    def curveTo(self, *points):
        self.out.curveTo(*[self.fn(p) for p in points])

    def closePath(self):
        self.out.closePath()

    def endPath(self):
        self.out.endPath()


def adjusted_glyph(source, name, spec):
    """[name] from [source] (or its [spec] 'alt' glyph), decomposed and adjusted by [spec] (lift, sx,
    sy, dy): (glyph, advance, lsb)."""
    name = spec.get('alt', name)
    gs = source.getGlyphSet()
    rec = DecomposingRecordingPen(gs)
    gs[name].draw(rec)
    bp = BoundsPen(None)
    rec.replay(bp)
    advance = source['hmtx'][name][0]
    if bp.bounds is None:
        pen = TTGlyphPen(None)
        rec.replay(pen)
        return pen.glyph(), advance, 0
    x0, y0, x1, y1 = bp.bounds
    lift = spec.get('lift', 0)
    sx = spec.get('sx', 1.0)
    sy = spec.get('sy', 1.0)
    dy = spec.get('dy', 0)
    # Vertical scale about the ink centre unless the spec anchors it at the top or the baseline.
    anchor = {'top': y1, 'base': 0}.get(spec.get('sy_about'), (y0 + y1) / 2.0)

    def fn(pt):
        x, y = pt
        if lift and y > LIFT_FROM:
            y += lift
        # Horizontal scale keeps the left side bearing: the advance grows by the extra ink width.
        x = x0 + (x - x0) * sx
        y = anchor + (y - anchor) * sy + dy
        return (otRound(x), otRound(y))

    pen = TTGlyphPen(None)
    rec.replay(_MapPen(pen, fn))
    glyph = pen.glyph()
    advance = otRound(advance + (sx - 1.0) * (x1 - x0))
    return glyph, advance, otRound(x0)


def alternates(glyphs):
    """The alternate glyphs a per-character table draws ('alt'), kept through subsetting."""
    return sorted({spec['alt'] for spec in glyphs.values() if 'alt' in spec})


def build_key_label(src, base_loc, glyphs, keep=None, vf_small=None):
    """A static key-label font: [base_loc] for every glyph, [glyphs] overriding single characters.

    [glyphs] maps a character to its fitted adjustments: 'loc' (axis values that differ from the
    base), 'alt' (a Flex alternate glyph drawn in its place), 'lift' (font units added above
    LIFT_FROM), 'sx' and 'sy' (scale; 'sy_about' 'top' or
    'base' anchors it, otherwise the ink centre) and 'dy' (vertical shift). Composites built on an
    overridden glyph (its accented forms) come from the same location, so their accents stay centred.
    """
    keep = keep or unicodes()
    if vf_small is None:
        vf_small = TTFont(src)
        sub = Subsetter(subset_options())
        sub.populate(unicodes=keep, glyphs=alternates(glyphs))
        sub.subset(vf_small)
    instances = {}

    def at(loc):
        key = tuple(sorted(loc.items()))
        f = instances.get(key)
        if f is None:
            f = instancer.instantiateVariableFont(vf_small, loc, updateFontNames=False)
            for tag in ('STAT', 'MVAR', 'HVAR', 'avar', 'fvar', 'gvar', 'cvar'):
                if tag in f:
                    del f[tag]
            instances[key] = f
        return f

    base = copy.deepcopy(at(dict(base_loc)))
    cmap = base.getBestCmap()
    glyf = base['glyf']
    hmtx = base['hmtx']
    users = {}
    for gname in base.getGlyphOrder():
        g = glyf[gname]
        if g.isComposite():
            for c in g.components:
                users.setdefault(c.glyphName, []).append(gname)
    for ch, spec in glyphs.items():
        name = cmap.get(ord(ch))
        if name is None:
            continue
        source = at(dict(base_loc, **spec['loc'])) if spec.get('loc') else base
        glyph, advance, lsb = adjusted_glyph(source, name, spec)
        glyf[name] = glyph
        glyph.recalcBounds(glyf)
        hmtx[name] = (advance, getattr(glyph, 'xMin', 0) if glyph.numberOfContours else lsb)
        if source is not base:
            for user in users.get(name, ()):
                if cmap.get(ord(ch)) == user:
                    continue
                g = copy.deepcopy(source['glyf'][user])
                glyf[user] = g
                hmtx[user] = source['hmtx'][user]
    return base


def build(src, out_dir):
    os.makedirs(out_dir, exist_ok=True)
    keep = unicodes()
    vf_small = None
    for file_name, style, weight_class, family, loc, glyphs in KEY_LABEL_FONTS:
        if vf_small is None:
            vf_small = TTFont(src)
            sub = Subsetter(subset_options())
            sub.populate(unicodes=keep, glyphs=[a for f in KEY_LABEL_FONTS for a in alternates(f[5])])
            sub.subset(vf_small)
        font = build_key_label(src, loc, glyphs, keep, vf_small)
        set_names(font, style, weight_class, family)
        save(font, out_dir, file_name)
    for file_name, style, weight_class, loc in INSTANCES:
        vf = TTFont(src)
        static = instancer.instantiateVariableFont(vf, loc, updateFontNames=False)
        for tag in ('STAT', 'MVAR', 'HVAR', 'avar', 'fvar', 'gvar', 'cvar'):
            if tag in static:
                del static[tag]
        sub = Subsetter(subset_options())
        sub.populate(unicodes=keep)
        sub.subset(static)
        set_names(static, style, weight_class)
        save(static, out_dir, file_name)


def save(font, out_dir, file_name):
    path = os.path.join(out_dir, file_name)
    # Keep the source's head.modified so a rebuild is byte-for-byte identical.
    font.recalcTimestamp = False
    font.save(path)
    size = os.path.getsize(path)
    print(f'{path}: {size} bytes, {len(font.getBestCmap())} characters')
    if size > MAX_BYTES:
        sys.exit(f'{file_name} is {size} bytes, over the {MAX_BYTES} byte budget')


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('variable_ttf')
    ap.add_argument('--out', default=os.path.normpath(os.path.join(here, '..', '..', 'app', 'src', 'main', 'res', 'font')))
    ap.add_argument('--any-source', action='store_true', help='skip the SHA-256 pin of the variable font')
    args = ap.parse_args()
    digest = sha256(args.variable_ttf)
    if digest != PINNED_SHA256 and not args.any_source:
        sys.exit(f'{args.variable_ttf}: SHA-256 {digest} is not the pinned release {PINNED_SHA256} (use --any-source)')
    build(args.variable_ttf, args.out)


if __name__ == '__main__':
    main()
