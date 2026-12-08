#!/usr/bin/env python3
"""Fits Frog Keyboard's key-label fonts to Gboard's key labels, glyph by glyph.

usage: fit_key_font.py search VARIABLE_TTF CAPTURES [--font regular|medium] [--chars CHARS]
                              [--wght F T S] [--wdth F T S] [--sy F T S] [--sx F T S] [--table]
       fit_key_font.py check VARIABLE_TTF CAPTURES [--fonts DIR] [--themes light,dark]
       fit_key_font.py labels VARIABLE_TTF CAPTURES [--fonts DIR]

CAPTURES holds <scene>__<gboard|frog>__<light|dark>.png keyboard captures at 1080 px (3 px = 1 dp),
the Frog ones drawn with the former fonts (google_sans_flex_*.ttf in app/src/main/res/font). Labels
are measured with measure_labels.py.

Prediction. Glyphs are rendered with FreeType (Pillow) at 8x and box-filtered to 1080 px, at the
text size Frog computes (the label's cap height divided by the face's 'H' height ratio), averaged
over 16 sub-pixel positions. This model puts Frog's own labels within 0.5 px of the capture and its
ink at a constant 0.96x (light) / 1.02x (dark), so a candidate is predicted differentially from
Frog's capture: ink box = captured box + (candidate render - former render), ink = captured ink x
candidate / former.

search: for each character, builds it the way instance_key_font.build_key_label does (the table's
'lift', 'sx', 'sy' and 'dy' kept) over a wght x wdth grid (opsz stays at the base), optionally also
scaling it ('--sx'; '--sy' for symbols), and prints the adjustment whose prediction is nearest
Gboard's in both themes: max(|width error| / 2 px, |ink ratio - 1| / 0.05, and for symbols the
height error / 2 px; 1 px for hint digits) plus a small pull towards the base location. Letters'
and digits' heights do not change with these axes; their 'lift' is set from the printed dh.

check: builds the key-label fonts with instance_key_font.py's tables (or reads them from --fonts)
and prints every measured label's predicted box and ink against Gboard, flagging misses of more
than 2 px or 5% ink (1 px for hint digits).

labels: the labels Frog fits to a KeyLabels.LabelBox (?123, ABC, =\\<, 12/34, the phone pad's
"* #"): the box LabelFitter reaches and the ink the new fonts draw in it.

Requires fontTools, Pillow and numpy.
"""
import argparse
import io
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import instance_key_font as ikf  # noqa: E402
import measure_labels as ml  # noqa: E402

FONT_DIR = os.path.normpath(os.path.join(HERE, '..', '..', 'app', 'src', 'main', 'res', 'font'))
OLD = {'regular': 'google_sans_flex_regular.ttf', 'medium': 'google_sans_flex_medium.ttf'}
NEW = {'regular': 'key_label_regular.ttf', 'medium': 'key_label_medium.ttf'}

SS = 8
PHASES16 = [(x / 4.0, y / 4.0) for x in range(4) for y in range(4)]
PHASES4 = [(x / 2.0 + 0.25, y / 2.0 + 0.25) for x in range(2) for y in range(2)]

# Ink contrast (grey levels) of label ink on its key face, measured on the captures.
CONTRAST = {('light', 'key'): 228, ('dark', 'key'): 175, ('light', 'special'): 157, ('dark', 'special'): 157,
            ('light', 'hint'): 185, ('dark', 'hint'): 147}

GEOMETRY_KT = os.path.normpath(os.path.join(
    HERE, '..', '..', 'app', 'src', 'main', 'java', 'xyz', 'beffa', 'frog', 'companion', 'keyboard', 'KeyboardGeometry.kt'))


def kt_const(name, default=None):
    """A Float constant of KeyboardGeometry.kt ('const val NAME = 23f'). A missing one is an error
    unless the caller names its [default] (a constant the app dropped on purpose)."""
    import re
    m = re.search(r'const val ' + name + r' = (-?[0-9.]+)f', open(GEOMETRY_KT).read())
    if m:
        return float(m.group(1))
    if default is None:
        raise KeyError(f'const val {name} not found in {GEOMETRY_KT}')
    return default


# Cap heights (reference px at 1080 px) Frog draws each label kind at (computeTextMetrics), and the
# KeyLabels constants the labels are placed with, now and when the captures were taken.
LETTER_CAP = 50.0
MOD_CAP = 33.0
PAD_CAP = 65.0
NOW = {k: kt_const(k) for k in ('HINT_CAP', 'BOTTOM_SYMBOL_SCALE', 'BOTTOM_AT_SCALE', 'CAP_DY', 'CENT_DY',
                                'PAD_CAPTION_CAP', 'PAD_CAPTION_SPACING', 'PAD_CAPTION_DY', 'PAD_PLUS_HEIGHT')}
# The pad dash is a vector glyph now; the app dropped its offset.
NOW['PAD_DASH_DY'] = kt_const('PAD_DASH_DY', default=0.0)
CAPTURED = dict(HINT_CAP=23.0, BOTTOM_SYMBOL_SCALE=0.8, BOTTOM_AT_SCALE=0.8, CAP_DY=0.0, CENT_DY=-1.5,
                PAD_CAPTION_CAP=28.0, PAD_CAPTION_SPACING=0.0, PAD_CAPTION_DY=0.0, PAD_PLUS_HEIGHT=24.0,
                PAD_DASH_DY=0.0)

VECTOR = set('π✓∆Δ')
# Keys whose label differs from their measured name.
TEXT = {('rest_number', '-'): '–', ('rest_phone', '-'): '–'}


def cap_size(cap):
    return lambda src: cap / cap_ratio(src)


def ink_size(ch, height):
    """The size that makes [ch]'s outline [height] px tall (the phone pad's +)."""
    return lambda src: height / glyph_box(src, ch)[3]


def copyright_size(src):
    """© at the height of the font's ®, as computeTextMetrics sizes it."""
    reg = glyph_box(src, '®')[3]
    cop = max(glyph_box(src, '©')[3], 1e-3)
    return LETTER_CAP / cap_ratio(src) * min(max(reg / cop, 0.5), 1.0)


def ctx(font, scene, row, key, part, text, size, old_size, kind, old_kind=None, ls=0.0, old_ls=0.0,
        align='ink', old_align='advance', dy=0.0, ink_y=False):
    """A label to predict: how Frog draws it now ([size] px from the font, letter spacing [ls] em,
    contrast [kind], horizontal [align]ment 'ink', 'advance' or 'right', baseline moved [dy] px from
    the capture's, or with [ink_y] placed by its ink box) and how the capture drew it ([old_size],
    [old_ls], [old_kind], [old_align])."""
    return dict(font=font, scene=scene, row=row, key=key, part=part, text=text, size=size, old_size=old_size,
                kind=kind, old_kind=old_kind or kind, ls=ls, old_ls=old_ls, align=align, old_align=old_align, dy=dy,
                ink_y=ink_y)


def letter_dy(text):
    """Code-side baseline change of a letter-page glyph since the capture ([KeyLabels.CAP_DY], ¢)."""
    if len(text) == 1 and text.islower():
        return 0.0
    dy = NOW['CAP_DY'] - CAPTURED['CAP_DY']
    if text == '¢':
        dy += NOW['CENT_DY'] - CAPTURED['CENT_DY']
    return dy


def contexts():
    """Every single-font label the captures measure, as ctx() dicts."""
    out = []
    letter = cap_size(LETTER_CAP)
    for scene in ('rest_text', 'shift', 'symbols', 'symbols2'):
        for r, row in enumerate(ml.SCENES[scene][:3]):
            for k in row.split(' '):
                if len(k) != 1 or k in VECTOR:
                    continue
                if k == '©':
                    out.append(ctx('regular', scene, r, k, 'glyph', k, copyright_size, copyright_size,
                                   'key', align='advance'))
                else:
                    out.append(ctx('regular', scene, r, k, 'glyph', k, letter, letter, 'key', dy=letter_dy(k)))
    for i, k in enumerate(ml.SCENES['rest_text'][0].split(' ')):
        out.append(ctx('medium', 'rest_text', 0, k, 'hint', '1234567890'[i], cap_size(NOW['HINT_CAP']),
                       cap_size(CAPTURED['HINT_CAP']), 'hint', align='right', old_align='right',
                       dy=NOW['HINT_CAP'] - CAPTURED['HINT_CAP']))
    for scene, k in (('symbols2', '<'), ('symbols2', '>'), ('rest_email', '@'), ('rest_url', '/')):
        name = 'BOTTOM_AT_SCALE' if k == '@' else 'BOTTOM_SYMBOL_SCALE'
        out.append(ctx('regular', scene, 3, k, 'glyph', k, cap_size(LETTER_CAP * NOW[name]),
                       cap_size(LETTER_CAP * CAPTURED[name]), 'special', align='advance',
                       dy=LETTER_CAP / 2.0 * (NOW[name] - CAPTURED[name])))
    pad = cap_size(PAD_CAP)
    for scene in ('rest_number', 'rest_phone'):
        for r, row in enumerate(ml.SCENES[scene]):
            for k in row.split(' '):
                digit, _, sub = k.partition('|')
                text = TEXT.get((scene, digit), digit)
                if len(text) != 1:
                    continue
                dy = NOW['PAD_DASH_DY'] - CAPTURED['PAD_DASH_DY'] if text == '–' else 0.0
                out.append(ctx('regular', scene, r, k, 'glyph', text, pad, pad, 'key', old_align='ink', dy=dy))
                if sub == '+':
                    out.append(ctx('regular', scene, r, k, 'caption', '+', ink_size('+', NOW['PAD_PLUS_HEIGHT']),
                                   ink_size('+', CAPTURED['PAD_PLUS_HEIGHT']), 'key', old_kind='hint',
                                   align='advance', ink_y=True))
                elif sub:
                    out.append(ctx('regular', scene, r, k, 'caption', sub, cap_size(NOW['PAD_CAPTION_CAP']),
                                   cap_size(CAPTURED['PAD_CAPTION_CAP']), 'hint', ls=NOW['PAD_CAPTION_SPACING'],
                                   old_ls=CAPTURED['PAD_CAPTION_SPACING'], align='advance',
                                   dy=NOW['PAD_CAPTION_DY'] - CAPTURED['PAD_CAPTION_DY']))
    return out


_boxes = {}


def glyph_box(src, ch):
    """[ch]'s outline (left, top, right, height) per em as getTextBounds rounds it at 1000 px."""
    key = (src if isinstance(src, str) else id(src), ch)
    if key not in _boxes:
        from fontTools.pens.boundsPen import BoundsPen
        from fontTools.ttLib import TTFont
        font = TTFont(io.BytesIO(src) if isinstance(src, bytes) else src)
        gs = font.getGlyphSet()
        bp = BoundsPen(gs)
        gs[font.getBestCmap()[ord(ch)]].draw(bp)
        upm = font['head'].unitsPerEm
        x0, y0, x1, y1 = bp.bounds
        top = np.floor(-y1 * 1000.0 / upm)
        bottom = np.ceil(-y0 * 1000.0 / upm)
        _boxes[key] = (np.floor(x0 * 1000.0 / upm) / 1000.0, top / 1000.0, np.ceil(x1 * 1000.0 / upm) / 1000.0,
                       (bottom - top) / 1000.0)
    return _boxes[key]


class Fonts:
    """FreeType faces at 8x, cached by (font bytes id, size, axes)."""

    def __init__(self):
        self.cache = {}
        self.data = {}

    def face(self, src, size, axes=None):
        key = (src, round(size, 4), tuple(axes) if axes else None)
        f = self.cache.get(key)
        if f is None:
            data = self.data.get(src)
            if data is None:
                data = open(src, 'rb').read() if isinstance(src, str) else src
            f = ImageFont.truetype(io.BytesIO(data), size=size * SS, layout_engine=ImageFont.Layout.BASIC)
            if axes is not None:
                f.set_variation_by_axes(list(axes))
            self.cache[key] = f
        return f


def coverage(f, s, phase, spacing_px=0.0):
    """Coverage of [s] at 1080 px, [spacing_px] added after each character, and the pixel position
    of the centre of its advance on the baseline (x, y)."""
    pad = 24
    adv = f.getlength(s) / SS + spacing_px * len(s)
    W = int(adv + 2 * pad) + 2
    H = int(f.size / SS * 1.7 + 2 * pad)
    im = Image.new('L', (W * SS, H * SS), 0)
    d = ImageDraw.Draw(im)
    x = (pad + phase[0]) * SS
    y = (int(H * 0.66) + phase[1]) * SS
    origin = (pad + phase[0] + adv / 2.0 - 0.5, int(H * 0.66) + phase[1] - 0.5)
    if not spacing_px:
        d.text((x, y), s, font=f, fill=255, anchor='ls')
    else:
        for ch in s:
            d.text((x, y), ch, font=f, fill=255, anchor='ls')
            x += f.getlength(ch) + spacing_px * SS
    return np.asarray(im, dtype=np.float32).reshape(H, SS, W, SS).mean(axis=(1, 3)) / 255.0, origin


_measured = {}


def measure(f, s, contrast, phases, spacing_px=0.0):
    key = (id(f), s, contrast, tuple(phases), spacing_px)
    if key not in _measured:
        _measured[key] = _measure(f, s, contrast, phases, spacing_px)
    return _measured[key]


def _measure(f, s, contrast, phases, spacing_px):
    """(width, height, ink, x, y): the ink box, its summed ink, and its centre from the centre of the
    advance on the baseline (y down)."""
    ws, hs, inks, cxs, cys = [], [], [], [], []
    for ph in phases:
        cov, (ox, oy) = coverage(f, s, ph, spacing_px)
        d = cov * contrast
        ink = float(d[d > ml.INK_MIN].sum()) / 255.0
        ys, xs = np.nonzero(d > 60)
        if not len(xs):
            ws.append(0), hs.append(0), inks.append(ink), cxs.append(0), cys.append(0)
            continue
        ws.append(xs.max() - xs.min() + 1)
        hs.append(ys.max() - ys.min() + 1)
        cxs.append((xs.min() + xs.max()) / 2.0 - ox)
        cys.append((ys.min() + ys.max()) / 2.0 - oy)
        inks.append(ink)
    return tuple(float(np.mean(v)) for v in (ws, hs, inks, cxs, cys))


def cap_ratio(src):
    """'H' height / em, as KeyboardView.capRatio gets it from getTextBounds at 1000 px."""
    return glyph_box(src, 'H')[3]


def captured(captures, themes):
    """{(scene, theme, who): {(row, key): parts}}"""
    out = {}
    scenes = sorted({c['scene'] for c in contexts()})
    for scene in scenes:
        for theme in themes:
            for who in ('gboard', 'frog'):
                path = os.path.join(captures, f'{scene}__{who}__{theme}.png')
                if not os.path.exists(path):
                    continue
                out[(scene, theme, who)] = {(k['row'], k['key']): k['parts'] for k in ml.measure(path, scene, 60)}
    return out


def predict(c, theme, caps, fonts, old_src, new_src, phases=PHASES16, size_src=None):
    """Frog's label [c] (a ctx()) drawn with [new_src] instead of the captured [old_src]: its ink box,
    ink, and ink centre from the face centre, from the capture plus the model's difference.
    [size_src] sizes the new label when [new_src] lacks the glyphs that set its size (the search's
    one-glyph fonts; the cap height does not change with the axes)."""
    g = caps.get((c['scene'], theme, 'gboard'), {}).get((c['row'], c['key']), {}).get(c['part'])
    f = caps.get((c['scene'], theme, 'frog'), {}).get((c['row'], c['key']), {}).get(c['part'])
    if g is None or f is None:
        return None
    text = c['text']
    old_size = c['old_size'](old_src)
    new_size = c['size'](size_src or new_src)
    ow, oh, oi, ox, oy = measure(fonts.face(old_src, old_size), text, CONTRAST[(theme, c['old_kind'])], phases,
                                 c['old_ls'] * old_size)
    nw, nh, ni, nx, ny = measure(fonts.face(new_src, new_size), text, CONTRAST[(theme, c['kind'])], phases,
                                 c['ls'] * new_size)

    def offset(align, w, x):
        # Ink centre from the anchor: advance-centred, ink-centred, or right-aligned by the ink.
        return {'advance': x, 'ink': 0.0, 'right': -w / 2.0}[align]

    dx = offset(c['align'], nw, nx) - offset(c['old_align'], ow, ox)
    # Labels placed by their ink box vertically (the pad's +) only move by the code's change.
    dy = c['dy'] + (0.0 if c['ink_y'] else ny - oy)
    tol = 1.0 if c['part'] == 'hint' else 2.0
    return dict(g=g, f=f, w=f['w'] + nw - ow, h=f['h'] + nh - oh, ink=f['ink'] * ni / oi, tol=tol,
                dx=f['dx'] + dx, dy=f['dy'] + dy)


def score(p, height=True):
    e = max(abs(p['w'] - p['g']['w']) / p['tol'], abs(p['ink'] / p['g']['ink'] - 1) / 0.05)
    if height:
        e = max(e, abs(p['h'] - p['g']['h']) / p['tol'])
    return e


class GlyphFonts:
    """Small fonts holding one character at a location, adjusted the way build_key_label does it."""

    def __init__(self, vf, chars, base):
        from fontTools.subset import Subsetter
        from fontTools.ttLib import TTFont
        self.base = base
        self.vf_small = TTFont(vf)
        sub = Subsetter(ikf.subset_options())
        sub.populate(unicodes=[ord(c) for c in set(chars) | {'H'}],
                     glyphs=ikf.alternates(ikf.REGULAR_GLYPHS) + ikf.alternates(ikf.MEDIUM_GLYPHS))
        sub.subset(self.vf_small)
        self.instances = {}
        self.built = {}

    def instance(self, loc):
        from fontTools.varLib import instancer
        key = tuple(sorted(loc.items()))
        f = self.instances.get(key)
        if f is None:
            f = instancer.instantiateVariableFont(self.vf_small, dict(loc), updateFontNames=False)
            for tag in ('STAT', 'MVAR', 'HVAR', 'avar', 'fvar', 'gvar', 'cvar'):
                if tag in f:
                    del f[tag]
            self.instances[key] = f
        return f

    def font(self, ch, spec):
        """Font bytes with [ch] at the base location plus [spec] (instance_key_font's fields)."""
        key = (ch, repr(sorted((k, sorted(v.items()) if isinstance(v, dict) else v) for k, v in spec.items())))
        data = self.built.get(key)
        if data is None:
            import copy
            source = self.instance(dict(self.base, **spec.get('loc', {})))
            font = copy.deepcopy(source)
            name = font.getBestCmap()[ord(ch)]
            glyph, advance, lsb = ikf.adjusted_glyph(source, name, spec)
            font['glyf'][name] = glyph
            glyph.recalcBounds(font['glyf'])
            font['hmtx'][name] = (advance, getattr(glyph, 'xMin', 0) if glyph.numberOfContours else lsb)
            buf = io.BytesIO()
            font.save(buf)
            data = self.built[key] = buf.getvalue()
        return data


def table_of(font):
    return ikf.REGULAR_GLYPHS if font == 'regular' else ikf.MEDIUM_GLYPHS


def cmd_search(a):
    themes = a.themes.split(',')
    caps = captured(a.captures, themes)
    fonts = Fonts()
    base = dict(ikf.KEY_LABEL_FONTS[0 if a.font == 'regular' else 1][4])
    old_src = os.path.join(FONT_DIR, OLD[a.font])
    table = table_of(a.font)
    ctxs = [c for c in contexts() if c['font'] == a.font and len(c['text']) == 1 and (not a.chars or c['text'] in a.chars)]
    by_char = {}
    for c in ctxs:
        by_char.setdefault(c['text'], []).append(c)
    builder = GlyphFonts(a.vf, by_char.keys(), base)
    wghts = list(range(a.wght[0], a.wght[1] + 1, a.wght[2]))
    wdths = [float(w) for w in np.arange(a.wdth[0], a.wdth[1] + 0.01, a.wdth[2])]
    sys_ = [round(float(v), 4) for v in np.arange(a.sy[0], a.sy[1] + 1e-6, a.sy[2])]
    sxs = [round(float(v), 4) for v in np.arange(a.sx[0], a.sx[1] + 1e-6, a.sx[2])]
    out = []

    def spec_at(ch, wg, wd, sy, sx=1.0):
        # The table's shape adjustments (lift, sx, sy, dy) stay; the search moves the location and
        # scales the table's 'sy' (symbols only) and 'sx'.
        spec = {k: v for k, v in table.get(ch, {}).items() if k != 'loc'}
        loc = {k: v for k, v in (('wght', wg), ('wdth', wd)) if v != base[k]}
        if loc:
            spec['loc'] = {k: (int(v) if float(v).is_integer() else v) for k, v in loc.items()}
        for k, v in (('sy', sy), ('sx', sx)):
            if v != 1.0:
                spec[k] = round(spec.get(k, 1.0) * v, 3)
                if spec[k] == 1.0:
                    del spec[k]
        return spec

    def evaluate(ch, cs, spec, height):
        src = builder.font(ch, spec)
        errs, ps = [], []
        for c in cs:
            for t in themes:
                # The one-glyph font cannot size labels sized by other glyphs (© by ®): the former font does.
                p = predict(c, t, caps, fonts, old_src, src, PHASES4, size_src=old_src)
                if p:
                    errs.append(score(p, height))
                    ps.append(p)
        return (max(errs), ps) if errs else (None, ps)

    for ch, cs in by_char.items():
        # Letters and digits keep their height (ascenders get 'lift' instead); symbols may scale.
        height = a.height or not ch.isalnum()
        loc0 = table.get(ch, {}).get('loc', {})
        wg0, wd0 = loc0.get('wght', base['wght']), float(loc0.get('wdth', base['wdth']))
        e0, ps0 = evaluate(ch, cs, spec_at(ch, wg0, wd0, 1.0), height)
        if e0 is None:
            continue
        best = (e0, wg0, wd0, 1.0, 1.0, ps0)
        if e0 > a.keep:
            for wg in wghts:
                for wd in wdths:
                    for sy in (sys_ if height and not ch.isalnum() else [1.0]):
                        for sx in sxs:
                            e, ps = evaluate(ch, cs, spec_at(ch, wg, wd, sy, sx), height)
                            if e is None:
                                continue
                            e += (abs(wg - base['wght']) / 400.0 + abs(wd - base['wdth']) / 80.0
                                  + abs(sy - 1) / 2.0 + abs(sx - 1) / 2.0)
                            if e < best[0]:
                                best = (e, wg, wd, sy, sx, ps)
        e, wg, wd, sy, sx, ps = best
        dh = np.mean([p['h'] - p['g']['h'] for p in ps])
        dw = np.mean([p['w'] - p['g']['w'] for p in ps])
        ink = np.mean([p['ink'] / p['g']['ink'] for p in ps])
        spec = spec_at(ch, wg, wd, sy, sx)
        print(f"{ch!r}: start err {e0:.2f} -> wght {wg} wdth {wd:g} sy {sy:g} sx {sx:g}  err {e:.2f}"
              f"  dw {dw:+.1f} dh {dh:+.1f}"
              f" ink {ink:.3f}  {spec!r}", flush=True)
        if spec:
            out.append((ch, spec))
    if a.table:
        print('# per-character adjustments for instance_key_font.py')
        for ch, spec in out:
            print(f'    {ch!r}: {spec!r},')


def label_boxes():
    """KeyLabels' LabelBox constants from KeyboardGeometry.kt: {name: (width, height, stroke)}."""
    import re
    out = {}
    src = open(GEOMETRY_KT).read()
    for name, args in re.findall(r'val (\w+) = LabelBox\(([^)]*)\)', src):
        vals = [v.strip() for v in args.split(',')]
        pos = [float(v.rstrip('f')) for v in vals if '=' not in v]
        kw = {k.strip(): float(v.strip().rstrip('f')) for k, v in (x.split('=') for x in vals if '=' in x)}
        out[name] = (pos[0], pos[1], kw.get('stroke', 0.0))
    return out


# Labels Frog fits to a LabelBox (KeyboardView.computeLabelFits): scene, row, key, kind, then per line
# (font, text, box name); and how the capture drew them (font file, cap, letter spacing), None when
# the model cannot redraw it (12/34 was a synthetic bold).
FITTED = [
    ('rest_text', 3, '?123', 'special', [('medium', '?123', 'SYMBOLS_KEY')], ('medium', MOD_CAP, -0.02)),
    ('symbols2', 2, '?123', 'special', [('medium', '?123', 'SYMBOLS_KEY_ROW3')], ('medium', MOD_CAP, 0.0)),
    ('symbols', 3, 'ABC', 'special', [('medium', 'ABC', 'LETTERS_KEY')], ('medium', MOD_CAP, 0.0)),
    ('symbols2', 3, 'ABC', 'special', [('medium', 'ABC', 'LETTERS_KEY')], ('medium', MOD_CAP, 0.0)),
    ('symbols', 2, '=\\<', 'special', [('medium', '=\\<', 'MORE_SYMBOLS_KEY')], ('medium', MOD_CAP, 0.0)),
    ('symbols', 3, '12|34', 'key', [('medium', '12', 'NUM_KEY_TOP'), ('medium', '34', 'NUM_KEY_BOTTOM')], None),
    ('symbols2', 3, '12|34', 'key', [('medium', '12', 'NUM_KEY_TOP'), ('medium', '34', 'NUM_KEY_BOTTOM')], None),
    ('rest_phone', 3, '*#', 'key', [('regular', '* #', 'PAD_SYMBOLS_KEY')], ('regular', 41.0, 0.0)),
]


def outline_bounds(src, text):
    """(left, top, right, bottom, advance) of [text]'s outlines per em, y down, as getTextBounds sees it."""
    from fontTools.pens.boundsPen import BoundsPen
    from fontTools.ttLib import TTFont
    font = TTFont(io.BytesIO(src) if isinstance(src, bytes) else src)
    gs = font.getGlyphSet()
    cmap = font.getBestCmap()
    upm = float(font['head'].unitsPerEm)
    x = 0.0
    box = None
    for ch in text:
        name = cmap[ord(ch)]
        bp = BoundsPen(gs)
        gs[name].draw(bp)
        if bp.bounds:
            l, b, r, t = bp.bounds
            g = (x + l, -t, x + r, -b)
            box = g if box is None else (min(box[0], g[0]), min(box[1], g[1]), max(box[2], g[2]), max(box[3], g[3]))
        x += font['hmtx'][name][0]
    return tuple(v / upm for v in box) + (x / upm,)


def fitted_draw(src, text, box):
    """(text size, letter spacing px) LabelFitter.fit picks for [box] (width, height, stroke), 1 px = 1 unit."""
    l, t, r, b, adv = outline_bounds(src, text)
    w, h, stroke = box
    size = (h - stroke) / (b - t)
    gaps = len(text) - 1
    spacing = ((w - stroke) - (r - l) * size) / gaps if gaps else 0.0
    return size, spacing


def stroked_measure(fonts, src, text, size, spacing_px, stroke, contrast, phases):
    """Like measure(), with Android's FILL_AND_STROKE outline [stroke] px wide."""
    f = fonts.face(src, size)
    ws, hs, inks = [], [], []
    sw = int(round(stroke / 2.0 * SS))
    for ph in phases:
        pad = 24
        W = int(f.getlength(text) / SS + spacing_px * len(text) + 2 * pad) + 2
        H = int(size * 1.7 + 2 * pad)
        im = Image.new('L', (W * SS, H * SS), 0)
        d = ImageDraw.Draw(im)
        x = (pad + ph[0]) * SS
        y = (int(H * 0.66) + ph[1]) * SS
        for ch in text:
            d.text((x, y), ch, font=f, fill=255, anchor='ls', stroke_width=sw, stroke_fill=255)
            x += f.getlength(ch) + spacing_px * SS
        cov = np.asarray(im, dtype=np.float32).reshape(H, SS, W, SS).mean(axis=(1, 3)) / 255.0 * contrast
        inks.append(float(cov[cov > ml.INK_MIN].sum()) / 255.0)
        ys, xs = np.nonzero(cov > 60)
        ws.append(xs.max() - xs.min() + 1)
        hs.append(ys.max() - ys.min() + 1)
    return float(np.mean(ws)), float(np.mean(hs)), float(np.mean(inks))


def cmd_labels(a):
    """Fitted labels: the ink box LabelFitter reaches and the ink the new fonts draw there."""
    themes = a.themes.split(',')
    fonts = Fonts()
    new = built_fonts(a)
    boxes = label_boxes()
    for scene, row, key, kind, lines, old in FITTED:
        for t in themes:
            gpath = os.path.join(a.captures, f'{scene}__gboard__{t}.png')
            fpath = os.path.join(a.captures, f'{scene}__frog__{t}.png')
            if not (os.path.exists(gpath) and os.path.exists(fpath)):
                continue
            g = {(k['row'], k['key']): k['parts'] for k in ml.measure(gpath, scene, 60)}.get((row, key), {}).get('glyph')
            f = {(k['row'], k['key']): k['parts'] for k in ml.measure(fpath, scene, 60)}.get((row, key), {}).get('glyph')
            if g is None or f is None:
                continue
            contrast = CONTRAST[(t, kind)]
            ink = 0.0
            dims = []
            for font, text, box_name in lines:
                box = boxes[box_name]
                size, spacing = fitted_draw(new[font], text, box)
                w, h, i = stroked_measure(fonts, new[font], text, size, spacing, box[2], contrast, PHASES16)
                ink += i
                dims.append(f'{text} {w:.1f}x{h:.1f} (box {box[0]:g}x{box[1]:g}) size {size:.1f} ls {spacing / size:+.3f}')
            if old is not None:
                ofont, ocap, ols = old
                osrc = os.path.join(FONT_DIR, OLD[ofont])
                osize = ocap / cap_ratio(osrc)
                oi = measure(fonts.face(osrc, osize), lines[0][1], contrast, PHASES16, ols * osize)[2]
                est = f['ink'] * ink / oi
                how = 'from capture'
            else:
                est = ink * CALIBRATION[t]
                how = 'calibrated'
            r = est / g['ink']
            flag = ' INK' if abs(r - 1) > 0.05 else ''
            print(f"{scene:<10} {t:<5} {key:>5} gboard {g['w']}x{g['h']} ink {g['ink']:.0f}; new {'; '.join(dims)};"
                  f" ink {r:.3f} {how} (was {f['ink'] / g['ink']:.3f}, {f['w']}x{f['h']}){flag}")


# Frog's captured ink / this model's, for labels the model cannot redraw from the capture.
CALIBRATION = {'light': 0.958, 'dark': 1.02}


def built_fonts(a):
    if a.fonts:
        return {k: os.path.join(a.fonts, v) for k, v in NEW.items()}
    out = {}
    for file_name, style, weight_class, family, loc, glyphs in ikf.KEY_LABEL_FONTS:
        font = ikf.build_key_label(a.vf, loc, glyphs)
        buf = io.BytesIO()
        font.save(buf)
        out['regular' if style == 'Regular' else 'medium'] = buf.getvalue()
    return out


def cmd_check(a):
    themes = a.themes.split(',')
    caps = captured(a.captures, themes)
    fonts = Fonts()
    new = built_fonts(a)
    sums = {}
    misses = 0
    off = 0
    for c in contexts():
        font, scene, key, part = c['font'], c['scene'], c['key'], c['part']
        for t in themes:
            p = predict(c, t, caps, fonts, os.path.join(FONT_DIR, OLD[font]), new[font])
            if p is None:
                continue
            g = p['g']
            tol = p['tol']
            r = p['ink'] / g['ink']
            flag = ''
            if abs(p['w'] - g['w']) > tol or abs(p['h'] - g['h']) > tol:
                flag += ' SIZE'
            if abs(r - 1) > 0.05:
                flag += ' INK'
            misses += bool(flag)
            ddx, ddy = p['dx'] - g['dx'], p['dy'] - g['dy']
            if max(abs(ddx), abs(ddy)) > tol:
                flag += ' POS'
                off += 1
            s = sums.setdefault((scene, part, t), [0.0, 0.0, 0.0])
            s[0] += g['ink']
            s[1] += p['ink']
            s[2] += p['f']['ink']
            print(f"{scene:<11} {t:<5} {key:>5} {part:<5} gboard {g['w']:>3}x{g['h']:<3} new {p['w']:5.1f}x{p['h']:<5.1f}"
                  f" was {p['f']['w']:>3}x{p['f']['h']:<3} ink {r:5.3f} (was {p['f']['ink'] / g['ink']:5.3f})"
                  f" centre {ddx:+.1f},{ddy:+.1f} (was {p['f']['dx'] - g['dx']:+.1f},{p['f']['dy'] - g['dy']:+.1f}){flag}")
    for (scene, part, t), (gs, ns, fs) in sorted(sums.items()):
        print(f'# {scene} {part} {t}: ink new/gboard {ns / gs:.3f} (was {fs / gs:.3f})')
    print(f'# {misses} size or ink misses; {off} labels off centre by more than the tolerance')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('command', choices=['search', 'check', 'labels'])
    ap.add_argument('vf')
    ap.add_argument('captures')
    ap.add_argument('--font', default='regular', choices=['regular', 'medium'])
    ap.add_argument('--chars', default='')
    ap.add_argument('--themes', default='light,dark')
    ap.add_argument('--fonts', help='read the key-label fonts from this directory instead of building them')
    ap.add_argument('--wght', type=int, nargs=3, default=[300, 560, 20], metavar=('FROM', 'TO', 'STEP'))
    ap.add_argument('--wdth', type=float, nargs=3, default=[70, 118, 4], metavar=('FROM', 'TO', 'STEP'))
    ap.add_argument('--sy', type=float, nargs=3, default=[1, 1, 1], metavar=('FROM', 'TO', 'STEP'),
                    help="vertical scales (times the table's 'sy') tried for symbols")
    ap.add_argument('--sx', type=float, nargs=3, default=[1, 1, 1], metavar=('FROM', 'TO', 'STEP'),
                    help="horizontal scales (times the table's 'sx') tried")
    ap.add_argument('--height', action='store_true', help='score letters and digits on their height too')
    ap.add_argument('--keep', type=float, default=0.75, help='characters scoring at most this at the base stay there')
    ap.add_argument('--table', action='store_true', help='print the adjustments as instance_key_font.py entries')
    a = ap.parse_args()
    {'search': cmd_search, 'check': cmd_check, 'labels': cmd_labels}[a.command](a)


if __name__ == '__main__':
    main()
