#!/usr/bin/env python3
"""Generates Frog Keyboard's emoji assets (app/src/main/assets/emoji/).

usage: gen_emoji.py [--cache DIR]

Sources (all fetched over HTTPS, pinned to exact versions so the output is reproducible):
- Unicode emoji-test.txt 18.0 (Unicode License v3): the full set of RGI emoji, their names, groups,
  and every skin-tone and gender sequence. This is the authority for what exists.
- AndroidX emoji2-emojipicker category lists (Apache-2.0), pinned commit: the order inside each
  category, the category an emoji sits in, and how variants are grouped behind one cell (person,
  woman and man times six tones). This is the ordering Android's own emoji pickers use.
- Unicode CLDR 49 annotations and derived annotations (Unicode License v3) for en, de, fr, es, it,
  pt, nl: the spoken name and search keywords of every emoji in each language.
- tools/emoji_aliases.tsv: Frog's own hand-written colloquial aliases (lol, herz, ...).
- tools/emoji_related.tsv: Frog's own hand-written related picks for common searches (cat: yarn, ...).

Outputs:
- emoji.txt   One line per grid cell, grouped under "@<category>" lines. A line is the cell's emoji,
              optionally followed by its variants (space separated, the base first).
- kw_<lang>.txt  emoji<TAB>name<TAB>keyword|keyword|... for every emoji without a skin tone.
- aliases.txt  emoji<TAB>words, from tools/emoji_aliases.tsv.
- related.txt  query<TAB>emoji first<TAB>emoji last, from tools/emoji_related.tsv.
- NOTICE.txt  Licences and attribution for the bundled data.

The keyboard filters out, at runtime, every emoji the phone's font cannot draw (Paint.hasGlyph),
so shipping the newest Unicode version never shows empty boxes on older phones.
"""
import argparse
import json
import os
import re
import sys
import tempfile
import urllib.request

EMOJI_VERSION = "18.0"
CLDR_VERSION = "49.0.0"
EMOJI2_COMMIT = "b008eda1e641fde75b0dbed672062b0a440621b5"

EMOJI_TEST_URL = f"https://www.unicode.org/Public/{EMOJI_VERSION}.0/emoji/emoji-test.txt"
UNICODE_LICENSE_URL = "https://www.unicode.org/license.txt"
APACHE_LICENSE_URL = "https://www.apache.org/licenses/LICENSE-2.0.txt"
EMOJI2_RAW = ("https://raw.githubusercontent.com/androidx/androidx/" + EMOJI2_COMMIT +
              "/emoji2/emoji2-emojipicker/src/main/res/raw/emoji_category_{}.csv")
CLDR_ANN = "https://cdn.jsdelivr.net/npm/cldr-annotations-full@" + CLDR_VERSION + "/annotations/{}/annotations.json"
CLDR_DER = ("https://cdn.jsdelivr.net/npm/cldr-annotations-derived-full@" + CLDR_VERSION +
            "/annotationsDerived/{}/annotations.json")

LANGS = ["en", "de", "fr", "es", "it", "pt", "nl"]

# (asset id, emoji2 file) in the order the panel shows them.
CATEGORIES = [
    ("smileys", "emotions"),
    ("people", "people_gender_inclusive"),
    ("animals", "animals_nature"),
    ("food", "food_drink"),
    ("travel", "travel_places"),
    ("activities", "activity"),
    ("objects", "objects"),
    ("symbols", "symbols"),
    ("flags", "flags"),
]

TONES = set(range(0x1F3FB, 0x1F400))

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "app", "src", "main", "assets", "emoji")


def fetch(url, cache):
    name = re.sub(r"[^A-Za-z0-9._-]", "_", url.split("://", 1)[1])
    path = os.path.join(cache, name)
    if not os.path.exists(path):
        print("fetch", url, file=sys.stderr)
        with urllib.request.urlopen(url, timeout=60) as r:
            data = r.read()
        with open(path, "wb") as f:
            f.write(data)
    with open(path, "rb") as f:
        return f.read().decode("utf-8")


def key(s):
    """Lookup key that ignores emoji presentation selectors, which sources place inconsistently."""
    return s.replace("️", "")


def has_tone(s):
    return any(ord(c) in TONES for c in s)


def strip_tones(s):
    return "".join(c for c in s if ord(c) not in TONES)


def parse_emoji_test(text):
    """Returns the fully-qualified emoji in file order as (emoji, group, name)."""
    out = []
    group = None
    for line in text.splitlines():
        if line.startswith("# group:"):
            group = line.split(":", 1)[1].strip()
            continue
        if not line.strip() or line.startswith("#"):
            continue
        cps, rest = line.split(";", 1)
        status, comment = rest.split("#", 1)
        if status.strip() != "fully-qualified":
            continue
        emoji = "".join(chr(int(c, 16)) for c in cps.split())
        m = re.match(r"\s*\S+\s+E\d+\.\d+\s+(.*)", comment)
        out.append((emoji, group, m.group(1).strip() if m else ""))
    return out


def two_person_grids(tests):
    """Toneless two-person emoji with mixed skin tones -> the variant list the long-press popup shows
    as a 5 x 5 grid: the plain emoji, then row = first person's tone, column = second (the same-tone
    forms, such as 🤼🏻, on the diagonal). Members are found by their emoji-test name ("people
    wrestling: light skin tone, dark skin tone" belongs to "people wrestling"). Names shared by
    several sets (kiss: woman, man, ...) are ambiguous and left alone."""
    by_name = {n: e for e, _, n in tests}
    grids, ambiguous = {}, set()
    for e, _, n in tests:
        tones = [ord(c) - min(TONES) + 1 for c in e if ord(c) in TONES]
        owner = by_name.get(n.split(":", 1)[0]) if tones and ":" in n else None
        if owner is None or has_tone(owner):
            continue
        g = grids.setdefault(owner, {})
        k = (tones[0], tones[-1])
        if k in g:
            ambiguous.add(owner)
        g[k] = e
    return {o: [o] + [g[(a, b)] for a in range(1, 6) for b in range(1, 6)]
            for o, g in grids.items()
            if o not in ambiguous and len(g) == 25 and any(a != b for a, b in g)}


def apply_two_person_grids(cats, grids):
    """Gives every two-person emoji its full 5 x 5 tone grid. Some emoji2 commits list a newer
    two-person emoji (the Emoji 17 wrestlers and bunny ears) without its tones and fold its gender
    forms into the neutral cell (🤼,🤼,🤼‍♀️,🤼‍♂️). That cell stays one cell, as in the picker: each
    form in its variant list is followed by that form's grid, so the popup offers 🤼 and its grid,
    then 🤼‍♀️ and hers, then 🤼‍♂️ and his, in emoji2's order. Grids emoji2 already lists in full keep
    emoji2's order."""
    where = {}
    for ci, (_, cells) in enumerate(cats):
        for idx, (cell, variants) in enumerate(cells):
            for e in [cell] + variants:
                where.setdefault(e, (ci, idx))
    todo = {}
    for owner, want in grids.items():
        host = where.get(owner)
        if host is None:
            continue
        cell, variants = cats[host[0]][1][host[1]]
        if set(want) <= set([cell] + variants):
            continue
        # Leave it alone if emoji2 already put any of its tones in some other cell.
        if any(where.get(e, host) != host for e in want):
            continue
        todo[owner] = want
    for _, cells in cats:
        for c in cells:
            forms = c[1] or [c[0]]
            if not any(f in todo for f in forms):
                continue
            out = []
            for f in forms:
                for e in todo.get(f, [f]):
                    if e not in out:
                        out.append(e)
            c[1] = out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", default=os.path.join(tempfile.gettempdir(), "frog-emoji-cache"))
    args = ap.parse_args()
    os.makedirs(args.cache, exist_ok=True)
    os.makedirs(OUT, exist_ok=True)

    tests = parse_emoji_test(fetch(EMOJI_TEST_URL, args.cache))
    tests = [t for t in tests if t[1] != "Component"]
    canonical = {key(e): e for e, _, _ in tests}
    names = {e: n for e, _, n in tests}

    # 1. Cells and variant groups from emoji2's lists, normalised to the fully-qualified forms.
    cats = []
    placed = {}  # emoji -> (category index, cell index)
    for ci, (cid, src) in enumerate(CATEGORIES):
        cells = []
        for line in fetch(EMOJI2_RAW.format(src), args.cache).splitlines():
            items = [x for x in line.strip().split(",") if x]
            if not items:
                continue
            fq = []
            for x in items:
                e = canonical.get(key(x))
                if e is None:
                    sys.exit(f"emoji2 lists {x!r} which emoji-test {EMOJI_VERSION} does not have")
                fq.append(e)
            cell, variants = fq[0], fq[1:]
            if cell in placed:
                continue
            # Keep the variant list only when it offers a real choice.
            variants = list(dict.fromkeys(variants))
            if len(variants) <= 1:
                variants = []
            elif variants[0] != cell:
                variants = [cell] + [v for v in variants if v != cell]
            cells.append([cell, variants])
            for e in [cell] + variants:
                placed.setdefault(e, (ci, len(cells) - 1))
        cats.append((cid, cells))

    apply_two_person_grids(cats, two_person_grids(tests))
    placed = {}
    for ci, (_, cells) in enumerate(cats):
        for idx, (cell, variants) in enumerate(cells):
            for e in [cell] + variants:
                placed.setdefault(e, (ci, idx))

    # 2. Anything else in emoji-test that emoji2 leaves out (the gendered family set) goes right after
    #    the emoji it follows in Unicode order, or behind its toneless base as a variant.
    last = None
    for emoji, _, _ in tests:
        if emoji in placed:
            last = placed[emoji]
            continue
        base = strip_tones(emoji)
        if has_tone(emoji) and base in placed:
            ci, idx = placed[base]
            cell = cats[ci][1][idx]
            if not cell[1]:
                cell[1] = [cell[0]]
            cell[1].append(emoji)
            placed[emoji] = (ci, idx)
            continue
        if has_tone(emoji):
            # A toned emoji is only ever a long-press variant, never a grid cell of its own.
            sys.exit(f"cannot find the cell for {emoji!r} ({names[emoji]})")
        if last is None:
            sys.exit(f"cannot place {emoji!r}")
        ci, idx = last
        cats[ci][1].insert(idx + 1, [emoji, []])
        # Re-index the category after the insertion.
        for j, c in enumerate(cats[ci][1]):
            for e in [c[0]] + c[1]:
                placed[e] = (ci, j)
        last = placed[emoji]

    missing = [e for e, _, _ in tests if e not in placed]
    if missing:
        sys.exit(f"unplaced: {missing[:10]}")

    total_cells = sum(len(c) for _, c in cats)
    with open(os.path.join(OUT, "emoji.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write(f"# Frog Keyboard emoji, generated by tools/gen_emoji.py: Unicode emoji {EMOJI_VERSION}, "
                f"ordered like androidx emoji2-emojipicker ({EMOJI2_COMMIT[:12]}). Do not edit.\n")
        for cid, cells in cats:
            f.write(f"@{cid}\n")
            for cell, variants in cells:
                f.write(" ".join([cell] + variants) + "\n")
    print(f"emoji.txt: {total_cells} cells, {len(placed)} emoji", file=sys.stderr)

    # 3. Search keywords. Every emoji without a skin tone gets a line (cells and gender forms).
    searchable = [e for e, _, _ in tests if not has_tone(e)]
    for lang in LANGS:
        table = {}
        for url, root in ((CLDR_ANN, "annotations"), (CLDR_DER, "annotationsDerived")):
            data = json.loads(fetch(url.format(lang), args.cache))[root]["annotations"]
            for k, v in data.items():
                table.setdefault(key(k), v)
        lines = 0
        with open(os.path.join(OUT, f"kw_{lang}.txt"), "w", encoding="utf-8", newline="\n") as f:
            for e in searchable:
                a = table.get(key(e))
                name = (a or {}).get("tts", [""])[0] if a else ""
                if not name and lang == "en":
                    name = names[e]
                keywords = [] if not a else [k for k in a.get("default", []) if k.lower() != name.lower()]
                if not name and not keywords:
                    continue
                clean = lambda s: s.replace("\t", " ").replace("|", " ").strip()
                f.write(f"{e}\t{clean(name)}\t{'|'.join(clean(k) for k in keywords)}\n")
                lines += 1
        print(f"kw_{lang}.txt: {lines} emoji", file=sys.stderr)

    # 4. Frog's own aliases.
    with open(os.path.join(HERE, "emoji_aliases.tsv"), encoding="utf-8") as src, \
            open(os.path.join(OUT, "aliases.txt"), "w", encoding="utf-8", newline="\n") as f:
        for line in src:
            if line.startswith("#") or not line.strip():
                continue
            e, words = line.rstrip("\n").split("\t", 1)
            e = canonical.get(key(e), e)
            f.write(f"{e}\t{words.strip()}\n")

    # 4b. Frog's own related picks.
    with open(os.path.join(HERE, "emoji_related.tsv"), encoding="utf-8") as src, \
            open(os.path.join(OUT, "related.txt"), "w", encoding="utf-8", newline="\n") as f:
        for line in src:
            if line.startswith("#") or not line.strip():
                continue
            query, *lists = line.rstrip("\n").split("\t")
            out = []
            for emojis in lists:
                fq = []
                for e in emojis.split():
                    if key(e) not in canonical:
                        sys.exit(f"emoji_related.tsv: {e!r} is not an emoji in emoji-test {EMOJI_VERSION}")
                    fq.append(canonical[key(e)])
                out.append(" ".join(fq))
            f.write("\t".join([query.strip()] + out) + "\n")

    # 5. Licences.
    with open(os.path.join(OUT, "NOTICE.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write(
            "Frog Keyboard emoji data\n"
            "========================\n\n"
            "The files in this folder are generated by tools/gen_emoji.py from:\n\n"
            f"- Unicode emoji-test.txt, version {EMOJI_VERSION} ({EMOJI_TEST_URL})\n"
            f"- Unicode CLDR {CLDR_VERSION.rsplit('.', 1)[0]} annotations and derived annotations for "
            f"{', '.join(LANGS)} (cldr-json)\n"
            "  Both are Copyright (c) Unicode, Inc. and used under the Unicode License v3, reproduced below.\n"
            "  Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the United States\n"
            "  and other countries.\n\n"
            "- AndroidX emoji2-emojipicker category lists (emoji order and variant grouping),\n"
            f"  commit {EMOJI2_COMMIT}, Copyright The Android Open Source Project,\n"
            "  licensed under the Apache License, Version 2.0, reproduced below.\n\n"
            "- aliases.txt and related.txt are Frog's own work (MIT, like the rest of Frog), typed by hand.\n"
            "  The related picks for \"cat\" were written to match the order Gboard shows on screen (a parity\n"
            "  target); no Gboard file or data was used.\n\n"
            "No emoji images or fonts are bundled: emoji are drawn by the phone's own emoji font.\n\n"
            "----------------------------------------------------------------------------------------\n\n"
        )
        f.write(fetch(UNICODE_LICENSE_URL, args.cache).strip() + "\n\n")
        f.write("----------------------------------------------------------------------------------------\n\n")
        f.write(fetch(APACHE_LICENSE_URL, args.cache).strip() + "\n")


if __name__ == "__main__":
    main()
