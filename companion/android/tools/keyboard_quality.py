#!/usr/bin/env python3
"""Objective typing-quality eval: same scripted taps/glides on Gboard and Frog, compare what lands in the field.
usage: quality.py OUT.json [--ime gboard,frog] [--sets autocorrect,glide,predict]"""
import json, re, sys, time, argparse, subprocess
import keyboard_capture as C

AUTOCORRECT = [  # typed (tapped exactly), expected
    ('teh', 'the'), ('helo', 'hello'), ('recieve', 'receive'), ('becuase', 'because'), ('definately', 'definitely'),
    ('wierd', 'weird'), ('tommorow', 'tomorrow'), ('occured', 'occurred'), ('seperate', 'separate'), ('untill', 'until'),
    ('thier', 'their'), ('freind', 'friend'), ('beleive', 'believe'), ('jsut', 'just'), ('taht', 'that'),
    ('waht', 'what'), ('knwo', 'know'), ('yuo', 'you'), ('hte', 'the'), ('adn', 'and'),
    ('dont', "don't"), ('im', "I'm"), ('i', 'I'), ('cant', "can't"), ('wont', "won't"),
    ('thnaks', 'thanks'), ('tgis', 'this'), ('wprld', 'world'), ('peopel', 'people'), ('realy', 'really'),
    ('goign', 'going'), ('abuot', 'about'), ('meetign', 'meeting'), ('tomorow', 'tomorrow'), ('woudl', 'would'),
    # valid words: must stay
    ('the', 'the'), ('cat', 'cat'), ('quaint', 'quaint'), ('zephyr', 'zephyr'), ('its', 'its'),
]
GLIDE = ['hello', 'world', 'the', 'keyboard', 'quick', 'brown', 'typing', 'gesture', 'android', 'phone', 'message',
         'tomorrow', 'meeting', 'thanks', 'great', 'sounds', 'good', 'love', 'you', 'because', 'people', 'really',
         'think', 'about', 'little', 'before', 'should', 'coffee', 'weekend', 'dinner']
GLIDE_HARD = ['hello', 'world', 'thanks', 'tomorrow', 'meeting', 'because', 'people', 'really', 'little', 'coffee',
              'weekend', 'dinner', 'awesome', 'probably', 'actually', 'something', 'everything', 'beautiful', 'question',
              'important', 'yesterday', 'together', 'remember', 'different', 'birthday', 'morning', 'tonight', 'later',
              'pretty', 'sorry']


def noisy_glide(d, word, seed):
    import random
    rnd = random.Random(seed)
    pts = [C.KEYS[c] for c in word]
    pts = [(x + rnd.uniform(-35, 35), y + rnd.uniform(-30, 30)) for x, y in pts]
    seq = []
    # quadratic corner cutting: chaikin-smoothed polyline, sampled densely
    poly = pts
    for _ in range(2):
        nxt = [poly[0]]
        for (x0, y0), (x1, y1) in zip(poly, poly[1:]):
            nxt += [(0.75 * x0 + 0.25 * x1, 0.75 * y0 + 0.25 * y1), (0.25 * x0 + 0.75 * x1, 0.25 * y0 + 0.75 * y1)]
        nxt.append(poly[-1]); poly = nxt
    for (x0, y0), (x1, y1) in zip(poly, poly[1:]):
        for k in range(3):
            t = k / 3
            seq.append((int(x0 + (x1 - x0) * t), int(y0 + (y1 - y0) * t)))
    seq.append((int(poly[-1][0]), int(poly[-1][1])))
    cmds = [f'input motionevent DOWN {seq[0][0]} {seq[0][1]}'] + [f'input motionevent MOVE {x} {y}' for x, y in seq[1:]] + [f'input motionevent UP {seq[-1][0]} {seq[-1][1]}']
    d.sh('; '.join(cmds))


PREDICT = [('how are ', 'you'), ('thank ', 'you'), ('see you ', 'tomorrow'), ('i am ', 'going'), ('what are you ', 'doing'),
           ('good ', 'morning'), ('let me ', 'know'), ('i will ', 'be'), ('on my ', 'way'), ('happy ', 'birthday'), ('are you ', 'free'), ('i love ', 'you'), ('talk to you ', 'later'), ('have a ', 'good'), ('do you ', 'want'),
           ('i do not ', 'know'), ('call me ', 'when'), ('where are ', 'you'), ('can you ', 'send'), ('sounds ', 'good')]


def field_text(d):
    d.sh('uiautomator dump /sdcard/u.xml >/dev/null 2>&1')
    x = d.sh('cat /sdcard/u.xml')
    m = re.search(r'resource-id="android:id/edit"[^>]*?', x)
    for node in re.findall(r'<node [^>]*class="android.widget.EditText"[^>]*/?>', x):
        t = re.search(r' text="([^"]*)"', node)
        if t:
            v = t.group(1).replace('&apos;', "'").replace('&quot;', '"').replace('&amp;', '&')
            return '' if v == 'Type here' else v
    return None


def strip_shot(d, path):
    d.shot(path)


def run(ime, sets, out):
    d = C.Dev('emulator-5554')
    d.sh(f'ime enable {C.IMES[ime]}; ime set {C.IMES[ime]}')
    time.sleep(1)
    res = {}
    if 'autocorrect' in sets:
        rows = []
        for typed, exp in AUTOCORRECT:
            C.open_field(d, 'text', 1.5)
            C.type_word(d, typed + ' ')
            time.sleep(.5)
            got = (field_text(d) or '').strip()
            rows.append({'typed': typed, 'expected': exp, 'got': got, 'ok': got == exp})
        res['autocorrect'] = rows
    if 'glide' in sets:
        rows = []
        for w in GLIDE:
            C.open_field(d, 'text', 1.5)
            C.glide_path(d, w, steps=6, dur_ms=150 * len(w))
            time.sleep(.8)
            got = (field_text(d) or '').strip()
            rows.append({'word': w, 'got': got, 'ok': got.lower() == w})
        res['glide'] = rows
    if 'glide_hard' in sets:
        rows = []
        for i, w in enumerate(GLIDE_HARD):
            C.open_field(d, 'text', 1.5)
            noisy_glide(d, w, seed=1000 + i)
            time.sleep(.8)
            got = (field_text(d) or '').strip()
            rows.append({'word': w, 'got': got, 'ok': got.lower() == w})
        res['glide_hard'] = rows
    if 'predict' in sets:
        rows = []
        for ctx, exp in PREDICT:
            C.open_field(d, 'text', 1.5)
            C.type_word(d, ctx)
            time.sleep(.8)
            # tap the centre suggestion slot
            d.taps([(540, C.STRIP_Y)])
            time.sleep(.5)
            got = (field_text(d) or '').strip()
            last = got.split()[-1] if got.split() else ''
            rows.append({'context': ctx, 'expected': exp, 'got': got, 'ok': last.lower().strip('.,') == exp})
        res['predict'] = rows
    return res


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--ime', default='gboard,frog')
    ap.add_argument('--sets', default='autocorrect,glide,glide_hard,predict')
    a = ap.parse_args()
    C.reset_learning(C.Dev('emulator-5554'))
    allres = {}
    for ime in a.ime.split(','):
        allres[ime] = run(ime, a.sets.split(','), a.out)
        for k, rows in allres[ime].items():
            print(ime, k, sum(r['ok'] for r in rows), '/', len(rows), flush=True)
    json.dump(allres, open(a.out, 'w'), indent=1, ensure_ascii=False)
