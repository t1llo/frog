#!/usr/bin/env python3
"""Measures key labels on two keyboard captures (Gboard and Frog) and prints them side by side.

usage: measure_labels.py GBOARD_PNG FROG_PNG [--scene NAME] [--thr 60] [--json OUT]
       measure_labels.py --dump PNG [--scene NAME] [--json OUT]

Captures are 1080 px wide (360 dp at 480 dpi, 3 px = 1 dp), as the capture tools write them. Key
faces are found as the regions that differ from the keyboard background between y 1650 and 2265;
each face's fill is its most common colour and a pixel is ink when its grey level differs from the
fill by more than 20. Ink components are grouped per face into the main label, the corner hint
digit (centred right of and above the face centre) and, on phone pads, the letter caption right of
the digit. For each part the script prints the ink box (pixels differing by more than --thr, as the
judges' inkbox.py counts them), the box centre relative to the face centre, and the ink: the summed
grey difference / 255 over the part's pixels.

The scene name (the capture's file name prefix, e.g. rest_text or symbols2) names the keys; without
it keys are named by row and column. Ratios are Frog / Gboard.

Only Pillow and numpy are needed.
"""
import argparse
import json
import os
import re
import sys

import numpy as np
from PIL import Image

Y0, Y1 = 1650, 2265
INK_MIN = 20

# Key names per scene, row by row (faces left to right). '_' is a key without a label to measure.
LETTERS = ['q w e r t y u i o p', 'a s d f g h j k l', 'shift z x c v b n m del']
CAPS = ['Q W E R T Y U I O P', 'A S D F G H J K L', 'shift Z X C V B N M del']
SCENES = {
    'rest_text': LETTERS + ['?123 , emoji _ . enter'],
    'rest_message': CAPS + ['?123 , emoji _ . enter'],
    'rest_email': LETTERS + ['?123 @ emoji _ . enter'],
    'rest_url': LETTERS + ['?123 / emoji _ . enter'],
    'rest_search': LETTERS + ['?123 , emoji _ . enter'],
    'rest_password': LETTERS + ['?123 , _ . enter'],
    'shift': CAPS + ['?123 , emoji _ . enter'],
    'capslock': CAPS + ['?123 , emoji _ . enter'],
    'symbols': ['1 2 3 4 5 6 7 8 9 0', '@ # $ _ & - + ( ) /', '=\\< * " \' : ; ! ? del', 'ABC , 12|34 _ . enter'],
    'symbols2': ['~ ` | • √ π ÷ × § Δ', '£ ¢ € ¥ ^ ° = { } \\', '?123 % © ® ™ ✓ [ ] del', 'ABC < 12|34 _ > enter'],
    'rest_number': ['1 2 3 -', '4 5 6 space', '7 8 9 del', ', 0 . enter'],
    'rest_phone': ['1 2|ABC 3|DEF -', '4|GHI 5|JKL 6|MNO space', '7|PQRS 8|TUV 9|WXYZ del', '*# 0|+ . enter'],
}


def find_faces(rgb):
    """Key faces as (x0, y0, x1, y1) inclusive boxes, row by row."""
    bg = rgb[Y0 + 3, 3].astype(int)
    band = rgb[Y0:Y1].astype(int)
    mask = np.abs(band - bg).max(axis=2) > 6
    rows = []
    prof = mask.sum(axis=1)
    y = 0
    while y < len(prof):
        if prof[y] > 200:
            start = y
            while y < len(prof) and prof[y] > 200:
                y += 1
            if y - start > 60:
                rows.append((start, y - 1))
        y += 1
    faces = []
    for a, b in rows:
        cols = mask[a:b + 1].any(axis=0)
        row = []
        x = 0
        while x < len(cols):
            if cols[x]:
                s = x
                while x < len(cols) and cols[x]:
                    x += 1
                if x - s > 40:
                    row.append((s, Y0 + a, x - 1, Y0 + b))
            x += 1
        faces.append(row)
    return faces


def components(mask):
    """4-connected components of a boolean array: list of (ys, xs) index arrays."""
    h, w = mask.shape
    seen = np.zeros_like(mask, dtype=bool)
    out = []
    ys, xs = np.nonzero(mask)
    for y0, x0 in zip(ys, xs):
        if seen[y0, x0]:
            continue
        stack = [(y0, x0)]
        seen[y0, x0] = True
        py, px = [], []
        while stack:
            y, x = stack.pop()
            py.append(y)
            px.append(x)
            for ny, nx in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
                if 0 <= ny < h and 0 <= nx < w and mask[ny, nx] and not seen[ny, nx]:
                    seen[ny, nx] = True
                    stack.append((ny, nx))
        out.append((np.array(py), np.array(px)))
    return out


def measure_face(grey, face, thr, pad):
    x0, y0, x1, y1 = face
    crop = grey[y0:y1 + 1, x0:x1 + 1]
    vals, counts = np.unique(crop, return_counts=True)
    fill = int(vals[counts.argmax()])
    d = np.abs(crop.astype(int) - fill)
    cx = (x1 - x0) / 2.0
    cy = (y1 - y0) / 2.0
    h, w = d.shape
    parts = {'glyph': [], 'hint': [], 'caption': []}
    for py, px in components(d > INK_MIN):
        # The face's own rounded corners (background colour) touch the crop edge; labels never do.
        if py.min() == 0 or px.min() == 0 or py.max() == h - 1 or px.max() == w - 1:
            continue
        mx, my = px.mean(), py.mean()
        if pad and mx > cx + 20:
            parts['caption'].append((py, px))
        elif not pad and mx > cx + 20 and my < cy - 22:
            parts['hint'].append((py, px))
        else:
            parts['glyph'].append((py, px))
    out = {}
    for name, comps in parts.items():
        if not comps:
            continue
        py = np.concatenate([c[0] for c in comps])
        px = np.concatenate([c[1] for c in comps])
        out[name] = box(d, py, px, thr, cx, cy)
    if 'caption' in out and 'glyph' in out:
        py = np.concatenate([c[0] for c in parts['glyph'] + parts['caption']])
        px = np.concatenate([c[1] for c in parts['glyph'] + parts['caption']])
        out['group'] = box(d, py, px, thr, cx, cy)
    return out


def box(d, py, px, thr, cx, cy):
    v = d[py, px]
    strong = v > thr
    ink = float(v.sum()) / 255.0
    if not strong.any():
        return dict(w=0, h=0, ink=round(ink, 1), dx=0, dy=0)
    sy, sx = py[strong], px[strong]
    l, r, t, b = int(sx.min()), int(sx.max()), int(sy.min()), int(sy.max())
    return dict(w=r - l + 1, h=b - t + 1, ink=round(ink, 1),
                dx=round((l + r) / 2.0 - cx, 1), dy=round((t + b) / 2.0 - cy, 1),
                left=round(l - cx, 1), top=round(t - cy, 1), right=round(r - cx, 1), bottom=round(b - cy, 1))


def scene_of(path):
    base = os.path.basename(path)
    m = re.match(r'(.+?)__', base)
    return m.group(1) if m else None


def names_for(scene, faces):
    rows = SCENES.get(scene)
    out = []
    for r, row in enumerate(faces):
        names = rows[r].split(' ') if rows and r < len(rows) else []
        out.append([names[i] if i < len(names) else f'r{r}c{i}' for i in range(len(row))])
    return out


def measure(path, scene, thr):
    rgb = np.asarray(Image.open(path).convert('RGB'))
    grey = np.asarray(Image.open(path).convert('L'))
    faces = find_faces(rgb)
    pad = scene == 'rest_phone'
    names = names_for(scene, faces)
    res = []
    for r, row in enumerate(faces):
        for i, face in enumerate(row):
            if names[r][i] == '_':
                continue
            # Only number keys with letters ("2|ABC", "0|+") have a caption; the "* #" key's # is part
            # of its label, however far right of centre it sits.
            caption = pad and ('|' in names[r][i] if scene in SCENES else i < 3)
            res.append(dict(key=names[r][i], row=r, col=i, face=list(face),
                            parts=measure_face(grey, face, thr, caption)))
    return res


def ratio(a, b):
    return a / b if b else float('nan')


def compare(g, f):
    fk = {(k['row'], k['col']): k for k in f}
    lines = []
    sums = {}
    for k in g:
        o = fk.get((k['row'], k['col']))
        if o is None:
            continue
        for part, gm in k['parts'].items():
            fm = o['parts'].get(part)
            if fm is None:
                lines.append(f"{k['key']:>6} {part:<7} gboard {gm['w']}x{gm['h']} ink {gm['ink']}  frog: missing")
                continue
            r = ratio(fm['ink'], gm['ink'])
            s = sums.setdefault(part, [0.0, 0.0])
            s[0] += gm['ink']
            s[1] += fm['ink']
            flag = ''
            if abs(fm['w'] - gm['w']) > 2 or abs(fm['h'] - gm['h']) > 2:
                flag += ' SIZE'
            if abs(r - 1) > 0.05:
                flag += ' INK'
            if abs(fm['dx'] - gm['dx']) > 2 or abs(fm['dy'] - gm['dy']) > 2:
                flag += ' POS'
            lines.append(
                f"{k['key']:>6} {part:<7} {gm['w']:>3}x{gm['h']:<3} {fm['w']:>3}x{fm['h']:<3} "
                f"{fm['w'] - gm['w']:+3d} {fm['h'] - gm['h']:+3d}  "
                f"ctr {fm['dx'] - gm['dx']:+5.1f} {fm['dy'] - gm['dy']:+5.1f}  "
                f"ink {gm['ink']:7.1f} {fm['ink']:7.1f} {r:5.3f}{flag}")
    return lines, sums


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('images', nargs='+')
    ap.add_argument('--scene')
    ap.add_argument('--thr', type=int, default=60)
    ap.add_argument('--json')
    ap.add_argument('--dump', action='store_true', help='measure one capture and print its JSON')
    a = ap.parse_args()
    scene = a.scene or scene_of(a.images[0])
    if a.dump:
        res = measure(a.images[0], scene, a.thr)
        s = json.dumps(res, ensure_ascii=False)
        if a.json:
            open(a.json, 'w').write(s)
        else:
            print(s)
        return
    if len(a.images) != 2:
        sys.exit('need GBOARD_PNG FROG_PNG')
    g = measure(a.images[0], scene, a.thr)
    f = measure(a.images[1], scene, a.thr)
    print(f'# {scene}: {os.path.basename(a.images[0])} vs {os.path.basename(a.images[1])}')
    print(f"{'key':>6} {'part':<7} {'gboard':<7} {'frog':<7} {'dw':>3} {'dh':>3}  ctr dx    dy   ink gboard  frog  ratio")
    lines, sums = compare(g, f)
    print('\n'.join(lines))
    for part, (gs, fs) in sums.items():
        print(f'# total {part} ink: gboard {gs:.0f}, frog {fs:.0f}, ratio {ratio(fs, gs):.3f}')
    if a.json:
        json.dump(dict(scene=scene, gboard=g, frog=f), open(a.json, 'w'), ensure_ascii=False)


if __name__ == '__main__':
    main()
