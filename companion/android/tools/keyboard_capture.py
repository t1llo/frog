#!/usr/bin/env python3
"""Side-by-side keyboard captures: Gboard vs Frog Keyboard under identical conditions.

usage: capture.py OUTDIR [--ime gboard,frog] [--theme light,dark] [--scenes a,b] [--serial emulator-5554]
Coordinates are for a 1080x2412 @480dpi (360dp) screen with the keyboard's default height.
Writes OUTDIR/<scene>__<ime>__<theme>.png and a side-by-side OUTDIR/pairs/<scene>__<theme>.png.
"""
import os, subprocess, sys, time, argparse
from PIL import Image, ImageDraw

ADB = os.path.expanduser('~/Library/Android/sdk/platform-tools/adb')
IMES = {
    'gboard': 'com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME',
    'frog': 'com.tillo.frogcompanion/xyz.beffa.frog.companion.keyboard.FrogKeyboardService',
}
PLAY = 'com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity'

R1, R2, R3, R4 = 1726, 1877, 2033, 2188
KEYS = {}
for i, c in enumerate('qwertyuiop'):
    KEYS[c] = (58 + i * 107, R1)
for i, c in enumerate('asdfghjkl'):
    KEYS[c] = (112 + i * 107, R2)
for i, c in enumerate('zxcvbnm'):
    KEYS[c] = (218 + i * 107, R3)
KEYS.update({'shift': (84, R3), 'del': (993, R3), 'sym': (84, R4), 'comma': (218, R4), 'emoji': (325, R4),
             'space': (592, R4), 'period': (859, R4), 'enter': (993, R4),
             # symbols page: "=\<" key sits where shift is
             'page2': (84, R3)})
STRIP_Y = 1579
# toolbar items per keyboard (x on the strip row)
TOOLBAR = {
    'gboard': {'menu': 69, 'clipboard': 539, 'settings': 696, 'theme': 853},
    'frog': {'menu': 68, 'onehanded': 225, 'textedit': 382, 'clipboard': 539, 'settings': 695, 'theme': 853, 'mac': 1010},
}


class Dev:
    def __init__(self, serial):
        self.serial = serial

    def sh(self, cmd):
        return subprocess.run([ADB, '-s', self.serial, 'shell', cmd], capture_output=True, text=True).stdout

    def shot(self, path):
        with open(path, 'wb') as f:
            subprocess.run([ADB, '-s', self.serial, 'exec-out', 'screencap', '-p'], stdout=f)

    def taps(self, pts, gap=0.0):
        cmds = []
        for x, y in pts:
            cmds.append(f'input tap {x} {y}')
            if gap:
                cmds.append(f'sleep {gap}')
        self.sh('; '.join(cmds))

    def down(self, x, y):
        self.sh(f'input motionevent DOWN {x} {y}')

    def up(self, x, y):
        self.sh(f'input motionevent UP {x} {y}')


def type_word(d, word):
    pts = []
    for ch in word:
        if ch == ' ':
            pts.append(KEYS['space'])
        elif ch == '.':
            pts.append(KEYS['period'])
        elif ch == ',':
            pts.append(KEYS['comma'])
        else:
            pts.append(KEYS[ch.lower()])
    d.taps(pts)


def reset_learning(d):
    """Forget learned words in both keyboards so evals start clean (Gboard's clipboard is switched back on)."""
    d.sh('pm clear com.google.android.inputmethod.latin')
    d.sh('am force-stop com.tillo.frogcompanion; run-as com.tillo.frogcompanion rm -f shared_prefs/keyboard.xml')
    for ime in IMES.values():
        d.sh(f'ime enable {ime}')
    d.sh(f"ime set {IMES['gboard']}"); time.sleep(2)
    open_field(d, 'text', 3)
    d.taps([(TOOLBAR['gboard']['clipboard'], STRIP_Y)]); time.sleep(1.5)
    d.taps([(780, 2044)]); time.sleep(1)
    d.sh('input keyevent KEYCODE_BACK')


def open_field(d, field='text', settle=2.0):
    d.sh('input keyevent KEYCODE_HOME')
    d.sh(f'am start -W --activity-clear-task -n {PLAY} --es field {field}')
    time.sleep(settle)


# Each scene: (name, field, actions) where actions is a function(d, ime, shot) that calls shot() at the right moment.
def s_rest(d, ime, shot): shot()
def s_shift(d, ime, shot): d.taps([KEYS['shift']]); time.sleep(.6); shot()
def s_caps(d, ime, shot): d.taps([KEYS['shift'], KEYS['shift']]); time.sleep(.6); shot()
def s_sym(d, ime, shot): d.taps([KEYS['sym']]); time.sleep(.6); shot()
def s_sym2(d, ime, shot): d.taps([KEYS['sym']]); time.sleep(.4); d.taps([KEYS['page2']]); time.sleep(.6); shot()
def s_preview(d, ime, shot):
    x, y = KEYS['g']; d.down(x, y); time.sleep(.12); shot(); d.up(x, y)
def s_preview_q(d, ime, shot):
    x, y = KEYS['q']; d.down(x, y); time.sleep(.12); shot(); d.up(x, y)
def s_accent_e(d, ime, shot):
    x, y = KEYS['e']; d.down(x, y); time.sleep(1.0); shot(); d.up(x, y)
def s_accent_period(d, ime, shot):
    x, y = KEYS['period']; d.down(x, y); time.sleep(1.0); shot(); d.up(x, y)
def s_space_hold(d, ime, shot):
    x, y = KEYS['space']; d.down(x, y); time.sleep(1.2); shot(); d.up(x, y); time.sleep(.5); d.sh('input keyevent KEYCODE_BACK')
def s_typo(d, ime, shot): type_word(d, 'helo'); time.sleep(.8); shot()
def s_typing_partial(d, ime, shot): type_word(d, 'th'); time.sleep(.8); shot()
def s_nextword(d, ime, shot): type_word(d, 'how are '); time.sleep(.8); shot()
def s_autocorrected(d, ime, shot): type_word(d, 'teh '); time.sleep(.8); shot()
def s_sentence(d, ime, shot): type_word(d, 'i think its fine. '); time.sleep(.8); shot()
def s_emoji_suggest(d, ime, shot): type_word(d, 'i love pizza'); time.sleep(.8); shot()
def s_emoji(d, ime, shot): d.taps([KEYS['emoji']]); time.sleep(1.2); shot()
def s_emoji_search(d, ime, shot):
    d.taps([KEYS['emoji']]); time.sleep(1.2)
    # search field sits at the top of the emoji panel's strip row
    d.taps([(300, STRIP_Y)]); time.sleep(1.0); shot()
def s_menu(d, ime, shot): d.taps([(TOOLBAR[ime]['menu'], STRIP_Y)]); time.sleep(1.2); shot()
def seed_clips(d):
    for t in ['Meeting at 5pm in room 4', 'https://example.com/docs', 'Call Anna back']:
        d.sh(f"input text '{t.replace(' ', '%s')}'; input keycombination KEYCODE_CTRL_LEFT KEYCODE_A; input keyevent KEYCODE_COPY; input keyevent KEYCODE_DEL")
        time.sleep(.6)
def s_clipboard(d, ime, shot):
    # open the panel first (a clip chip would cover the toolbar), then copy into it
    d.taps([(TOOLBAR[ime]['clipboard'], STRIP_Y)]); time.sleep(1.2); seed_clips(d); time.sleep(1.0); shot()
def s_clip_strip(d, ime, shot): seed_clips(d); time.sleep(.8); shot()
def s_theme_panel(d, ime, shot): d.taps([(TOOLBAR[ime]['theme'], STRIP_Y)]); time.sleep(1.2); shot()


def glide_path(d, word, steps=6, dur_ms=600):
    pts = [KEYS[c] for c in word]
    seq = []
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        for k in range(steps):
            t = k / steps
            seq.append((int(x0 + (x1 - x0) * t), int(y0 + (y1 - y0) * t)))
    seq.append(pts[-1])
    dt = dur_ms / 1000 / max(1, len(seq))
    cmds = [f'input motionevent DOWN {seq[0][0]} {seq[0][1]}']
    for x, y in seq[1:]:
        cmds.append(f'input motionevent MOVE {x} {y}')
    cmds.append(f'input motionevent UP {seq[-1][0]} {seq[-1][1]}')
    d.sh('; '.join(cmds))


def record(d, path, secs, action):
    import threading
    t = threading.Thread(target=lambda: d.sh(f'screenrecord --time-limit {secs} --bit-rate 8000000 /sdcard/kbrec.mp4'))
    t.start(); time.sleep(.8); action(); t.join()
    subprocess.run([ADB, '-s', d.serial, 'pull', '/sdcard/kbrec.mp4', path.replace('.png', '.mp4')], capture_output=True)


def s_glide(d, ime, shot):
    glide_path(d, 'hello'); time.sleep(.6); glide_path(d, 'world'); time.sleep(.8); shot()
def r_typing(d, ime, shot):
    def act():
        for w in ['hello ', 'how ', 'are ', 'you ', 'teh ', 'helo']:
            type_word(d, w); time.sleep(.25)
        time.sleep(.6)
        # delete only the uncommitted word (never revert an autocorrection: that teaches the keyboard the typo)
        d.taps([KEYS['del']] * 4, gap=.12); time.sleep(.4)
        type_word(d, 'world')
    record(d, shot_path[0], 9, act); shot()
def r_accent(d, ime, shot):
    def act():
        x, y = KEYS['e']; d.down(x, y); time.sleep(.9)
        d.sh(f'input motionevent MOVE {x+100} {y-150}'); time.sleep(.5); d.up(x + 100, y - 150); time.sleep(.6)
        x, y = KEYS['space']; d.down(x, y); time.sleep(.3)
        for k in range(1, 8): d.sh(f'input motionevent MOVE {x - 40*k} {y}'); time.sleep(.08)
        d.up(x - 280, y)
    record(d, shot_path[0], 6, act); shot()
def r_glide(d, ime, shot):
    def act():
        glide_path(d, 'hello', dur_ms=700); time.sleep(.7); glide_path(d, 'world', dur_ms=700); time.sleep(1)
    record(d, shot_path[0], 5, act); shot()


shot_path = ['']
SCENES = [
    ('rest_text', 'text', s_rest),
    ('rest_message', 'message', s_rest),
    ('rest_email', 'email', s_rest),
    ('rest_url', 'url', s_rest),
    ('rest_search', 'search', s_rest),
    ('rest_number', 'number', s_rest),
    ('rest_phone', 'phone', s_rest),
    ('rest_password', 'password', s_rest),
    ('shift', 'text', s_shift),
    ('capslock', 'text', s_caps),
    ('symbols', 'text', s_sym),
    ('symbols2', 'text', s_sym2),
    ('preview_g', 'text', s_preview),
    ('preview_q', 'text', s_preview_q),
    ('accent_e', 'text', s_accent_e),
    ('accent_period', 'text', s_accent_period),
    ('space_hold', 'text', s_space_hold),
    ('typing_partial', 'text', s_typing_partial),
    ('typo_helo', 'text', s_typo),
    ('autocorrect_teh', 'text', s_autocorrected),
    ('nextword', 'text', s_nextword),
    ('sentence', 'message', s_sentence),
    ('emoji_suggest', 'text', s_emoji_suggest),
    ('emoji', 'text', s_emoji),
    ('emoji_search', 'text', s_emoji_search),
    ('menu', 'text', s_menu),
    ('clip_strip', 'text', s_clip_strip),
    ('clipboard', 'text', s_clipboard),
    ('theme_panel', 'text', s_theme_panel),
    ('glide_hello_world', 'text', s_glide),
    ('rec_typing', 'text', r_typing),
    ('rec_accent_cursor', 'text', r_accent),
    ('rec_glide', 'text', r_glide),
]


def pair(outdir, scene, theme, imes):
    ims = []
    for ime in imes:
        p = os.path.join(outdir, f'{scene}__{ime}__{theme}.png')
        if os.path.exists(p):
            ims.append((ime, Image.open(p).convert('RGB')))
    if len(ims) < 2:
        return
    # keep the bottom 50% (keyboard area) side by side, labelled
    w, h = ims[0][1].size
    top = int(h * 0.48)
    canvas = Image.new('RGB', (w * len(ims) + 20 * (len(ims) - 1), h - top + 60), 'white')
    dr = ImageDraw.Draw(canvas)
    for i, (ime, im) in enumerate(ims):
        canvas.paste(im.crop((0, top, w, h)), (i * (w + 20), 60))
        dr.text((i * (w + 20) + 20, 15), f'{"A" if i == 0 else "B"}', fill='black')
    os.makedirs(os.path.join(outdir, 'pairs'), exist_ok=True)
    canvas.resize((canvas.width // 2, canvas.height // 2)).save(os.path.join(outdir, 'pairs', f'{scene}__{theme}.png'))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('outdir')
    ap.add_argument('--ime', default='gboard,frog')
    ap.add_argument('--theme', default='light,dark')
    ap.add_argument('--scenes', default='')
    ap.add_argument('--serial', default='emulator-5554')
    a = ap.parse_args()
    d = Dev(a.serial)
    os.makedirs(a.outdir, exist_ok=True)
    want = set(filter(None, a.scenes.split(',')))
    scenes = [s for s in SCENES if not want or s[0] in want]
    imes = a.ime.split(',')
    for theme in a.theme.split(','):
        d.sh('cmd uimode night ' + ('yes' if theme == 'dark' else 'no'))
        time.sleep(1)
        for ime in imes:
            d.sh(f'ime enable {IMES[ime]}; ime set {IMES[ime]}')
            time.sleep(1)
            for name, field, fn in scenes:
                open_field(d, field)
                path = os.path.join(a.outdir, f'{name}__{ime}__{theme}.png')
                shot_path[0] = path
                fn(d, ime, lambda: d.shot(path))
                d.sh('input keyevent KEYCODE_ESCAPE')
                print(path, flush=True)
        for name, _, _ in scenes:
            pair(a.outdir, name, theme, imes)


if __name__ == '__main__':
    main()
