#!/usr/bin/env python3
"""Builds Frog Keyboard's bundled key-label fonts from the Google Sans Flex variable font.

usage: instance_key_font.py VARIABLE_TTF [--out app/src/main/res/font] [--any-source]

VARIABLE_TTF is GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf from google/fonts (ofl/googlesansflex),
SIL Open Font License 1.1, no Reserved Font Name. Its SHA-256 is pinned below so a rebuild is
byte-for-byte reproducible; pass --any-source to accept another release.

Two static instances are written, each subset to the characters the keyboard draws (Latin, Latin-1,
Latin Extended-A accents, punctuation, currency and the symbol pages):

  google_sans_flex_regular.ttf  wght 380, wdth 86, opsz 15  letters, digits, symbols, hints
  google_sans_flex_medium.ttf   wght 485, wdth 100, opsz 15 ?123 / ABC and medium captions

The locations were fitted to Gboard's key labels measured on 1080 px captures (see README.md next to
this script): at the same cap height the outline area of q m a e ? 1 2 3 is 0.86x (0.84-0.88) the
former wght 400 / opsz 12 instance, and the ink widths of m, w and q are within 2% of Gboard's. No
location puts all eight ratios in 0.84-0.86 with those widths; the README compares the nearest ones.

Requires fontTools (pip install fonttools).
"""
import argparse
import hashlib
import os
import sys

from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

PINNED_SHA256 = 'a9ac770798857d5e8ac593ced42b22e40a7c08cec98319f92b0eccc2783a77ba'

INSTANCES = [
    # file name, style name, OS/2 weight class, axis location
    ('google_sans_flex_regular.ttf', 'Regular', 400, dict(wght=380, wdth=86, opsz=15, ROND=0, slnt=0)),
    ('google_sans_flex_medium.ttf', 'Medium', 500, dict(wght=485, wdth=100, opsz=15, ROND=0, slnt=0)),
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


def set_names(font, style, weight_class):
    family = 'Google Sans Flex'
    full = f'{family} {style}'
    ps = f'GoogleSansFlex-{style}'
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


def build(src, out_dir):
    os.makedirs(out_dir, exist_ok=True)
    keep = unicodes()
    for file_name, style, weight_class, loc in INSTANCES:
        vf = TTFont(src)
        static = instancer.instantiateVariableFont(vf, loc, updateFontNames=False)
        for tag in ('STAT', 'MVAR', 'HVAR', 'avar', 'fvar', 'gvar', 'cvar'):
            if tag in static:
                del static[tag]
        opts = Options()
        opts.layout_features = ['kern', 'liga', 'calt', 'ccmp', 'locl', 'mark', 'mkmk', 'case', 'frac', 'sups', 'tnum']
        opts.name_IDs = ['*']
        opts.name_languages = ['*']
        opts.notdef_outline = True
        opts.glyph_names = False
        opts.hinting = False
        opts.desubroutinize = True
        sub = Subsetter(opts)
        sub.populate(unicodes=keep)
        sub.subset(static)
        set_names(static, style, weight_class)
        path = os.path.join(out_dir, file_name)
        # Keep the source's head.modified so a rebuild is byte-for-byte identical.
        static.recalcTimestamp = False
        static.save(path)
        size = os.path.getsize(path)
        print(f'{path}: {size} bytes, {len(static.getBestCmap())} characters')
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
