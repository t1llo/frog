# Frog Keyboard vs Gboard: parity inventory

Every Gboard surface and behaviour against Frog Keyboard, with status **missing**, **different** or **same**. Frog keeps on purpose: no auto-capitals by default, key vibration off by default, and its Mac-sync extras (copies go to the paired Mac, Mac clips above the keys, password-manager logins in the strip, green Mac icon when connected).

Baseline: Frog 1.2.7 against Gboard on an Android 16 emulator at 360 dp (1080×2412 @ 480 dpi), light and dark, same text field. Updated each round; the **Round** column says when a row was closed. A row is closed on a device capture, not on a render.

Priorities: P0 typing feel / daily use, P1 frequent, P2 occasional, P3 rare. Effort: S/M/L/XL.

### Capturing the Mac extras on an emulator (debug builds only)

An emulator has no paired Mac and no password manager, so the debug build can pretend both. Neither demo is in release builds.

- A connected Mac (green Mac button, "Connected" on the Mac page) and a clip from it waiting in the strip:
  `adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity --es field text --es mac_demo connected --es mac_clip 'Dinner at 8?'`.
  `mac_demo` also takes `bluetooth`, `searching`, `offline` and `unpaired`; `--es mac_demo off` ends the demo, and it ends by itself an hour after the playground last set it. Each `mac_clip` is offered once.
- Password-manager chips: `adb shell settings put secure autofill_service com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.DemoAutofillService`, then open the playground with `--es field password`. `adb shell settings delete secure autofill_service` turns it off.

## Glide

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C1 | Glide typing exists at all (master capability) | missing | P1 | Need the whole pipeline: gesture start detection, point capture, trail rendering, a decoder, a lexicon big enough to glide over, service-side commit rules (phantom space, whole-word delete, capitalisation), strip … | |
| C2 | Gesture start / activation threshold (tap vs slide vs glide) | missing | P1 | Add GestureStartDetector with the AOSP numbers. Track the last letter-tap up time to drive the 'after fast typing' decay. Allow a start only when layout.name == "letters" and the key is a letter (not the bottom-row ',' … | |
| C3 | Hook point in KeyboardView touch handling | missing | P1 | Capture historical points. Add a gesture branch before the CHAR slide branch. Exclude gesturing touches from rollover and chording. Finish the gesture in up() and cancelAll(). | |
| C4 | Slide-to-neighbour vs glide conflict | different | P1 | Once glide is enabled, a slide that passes the threshold must become a gesture instead of re-targeting. Keep the current behaviour only when glide is off in prefs or not allowed for the field. | |
| C5 | Long-press accent vs glide precedence | different | P1 | Cancel t.longPress when the gesture starts. When onLongPress fires, null out t.gesture so the move() branch at :499 keeps priority. | |
| C6 | Glide trail rendering (colour, width, fade) | missing | P1 | Add a trail renderer. Points are stored in overlay coordinates with timestamps. Each frame draws quads between consecutive points with width and alpha falling off with age. | r4: translucent ribbon in the enter key colour, which is accent1_200 #B0C6FF in both themes only with the r4 keys palette (merge gboard/r4-keys first; alone, dark draws accent2_700 and light accent2_100); width by age refit on Gboard's light rec_glide (39 px head, newest 150 ms 33-39 px where the brief said 26-32: Gboard measured 34-36; a 16 px floor held for as long as the finger is down, however long the glide; head ≤1.1x the newest segment); fingertip dot ahead of the ribbon by one sample, as Gboard; lift fade retuned for the pale colour (ink left at +200/400/650 ms: light 34/6/1%, dark 54/22/7%, against Gboard 39/10/2% and 54/22/5%). Not yet verified on a recording of this build in either theme |
| C7 | Key previews and press highlights during glide | missing | P1 | Hide the preview without linger (hidePreview(id, linger=false)) and unpress the start key when the gesture starts. Skip both while gesturing. | |
| C8 | Decoder: SHARK2-style shape + location matching | missing | P1 | Build an in-house SHARK2 decoder (Zhai & Kristensson 2004) with pruning, plus a frequency and context prior. | r4: OPEN. q_r03 clean meeting→mewing not reproduced on the JVM (same scores and priors as r2, robust to 40 px shifts and to 20-300 ms per event); debug builds log each glide with its keys, points, languages, next-word context and learned words when `setprop log.tag.FrogGlideStroke DEBUG` is set, for glide/device_strokes.txt (GlideDeviceStrokeTest replays them); the device capture, bisect and fix are still to do |
| C9 | Lexicon source and size for glide | different | P1 | Ship about 60k words with frequency per language (more for de because of compounds). Fold learned words in with a boost. | |
| C10 | Decode performance budget | missing | P1 | Hit <30 ms p95 final decode on a mid phone (e.g. Pixel 6a / Galaxy A54) for 2 active languages, and never block the UI thread. | |
| C11 | Auto-space between glided words (phantom space) | missing | P1 | Add a phantomSpace flag set by gesture commit. It gets consumed in onGestureEnd (insert ' ' if needed), in onText for word chars (insert ' ' first), and in onText for attaching punctuation (drop it). It is cleared by … | |
| C12 | One backspace deletes the whole glided word | missing | P1 | Add a branch: repeat==0 && glidedWord && composing not empty → clear composing via setComposingText(""), glidedWord=false, phantomSpace=false. | |
| C13 | Capitalisation of glided words (Shift / Caps lock / auto-cap) | missing | P1 | Snapshot the shift state at gesture start and pass it with onGestureEnd. Apply case to the decoded word. Reset ON→OFF afterwards unless shiftHeld. | |
| C14 | Where glide is disabled (password, number, phone, symbols) | missing | P1 | glideAllowed = prefs.glideTyping && field !in {PASSWORD, NUMBER, PHONE} && layout.name == "letters" && lexiconLoaded && !emojiSearchActive (emoji search is P3, below). It must not reuse suggestionsOff, or URL/email … | |
| C15 | Unit tests for the glide engine | missing | P1 | Add pure-JVM tests with synthetic traces. | |
| C16 | Suggestion strip during a gesture | missing | P2 | Add a glide mode to refreshStrip with no literal slot: left = #2, centre = #1 (bold, autoIndex=1), right = #3. Hide the recent-clip chip and autofill chips while gliding. | |
| C17 | Suggestion strip after a gesture and picking an alternative | missing | P2 | When the composing word came from a glide, onPick must replace it with setComposingText(word) and keep the phantom-space state. Learn the word that was picked. | |
| C18 | Glide settings | missing | P2 | Add the prefs glide_typing=true and glide_trail=true (optionally gesture_delete and gesture_cursor) and the UI switches. | |
| C19 | Context (previous-word) reranking of glide candidates | different | P2 | Pass the previous word into the decoder and give a bonus when the candidate appears in that word's bigram list or the user's learned bigrams. A real n-gram model is out of scope (P2/P3). | |
| C20 | Learning from glide | missing | P2 | Call learn(word) when a glided word is finalised (the next glide, space or punctuation) and not deleted. Feed LearnedWords into the glide lexicon with a prior boost. | |
| C21 | Multi-word glide through the space bar | missing | P3 | Split the stroke into segments where it dwells on the SPACE key hit rect for at least 1 resampled point (or about 40 ms), and decode each segment separately. | |
| C22 | Glide in the emoji search bar | missing | P3 | In onGestureEnd, when emojiSearchActive, append the word (with a space if the query is not empty) to emojiQuery and refresh. | |
| C23 | Haptics/sound during glide | same | P3 | None. Make sure the new gesture branch does not call tickHaptic. | |
| C24 | Interplay with space-bar cursor control and delete swipe | same | P3 | No behaviour change needed. Optionally add Gboard's two toggles ('gesture cursor control', 'gesture delete') to prefs. That is a separate feature, P3. | |

## Emoji & expressive

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C25 | Backspace deletes a whole emoji (grapheme cluster), in the emoji panel and on the main … | different | P0 | Delete by extended grapheme cluster (UAX #29 with emoji ZWJ, keycap, flag and modifier rules). | |
| C26 | Panel chrome layout: search at top, ABC / categories / delete at the bottom, no back … | different | P1 | The layout is inverted: categories sit at the top in a strip that has to scroll, there is an extra back arrow and title, search appears twice, and the centre emoji pill is fake. | |
| C27 | Emoji data coverage (Unicode version, ZWJ, gender, professions, flags) | different | P1 | Coverage is about 72% of base emoji and about 33% of flags. The data is hand-maintained, has no version tracking, and README.md:22 is out of date (it says search is still missing). | |
| C28 | Skin tone and gender variants (long-press popup, sticky choice, indicator) | same | P1 | Popup above the cell, sticky choice, default tone and corner indicator are in. Round 4: the gendered wrestlers and bunny-ear dancers are variants of one cell, as in the picker (People rows 4-6 now match cell for cell); their popup puts the three forms in its top row over one 5 x 5 tone grid that follows the form under the finger (a tap on another form only switches the grid), so it keeps the 6-row, full-size popup of other two-person emoji; forms the font cannot tone share a row. Sticky choices saved for the old gender cells move to the merged cell. | r4 |
| C29 | Emoji search keywords, languages and ranking (data source and licence) | same | P1 | CLDR 49 names and keywords in seven languages plus Frog's aliases. Round 4: tiered ranking (Frog's own related picks, tools/emoji_related.tsv; exact name; whole words; word starts such as cat -> caterpillar; picks marked last), ties by use then code point, and the strip reads best first along its rows (EmojiSearch.gridOrder). Word starts in a keyboard language after the first rank below the first language's (so 'cat' with Spanish on still ends on caterpillar, not Qatar), and the row order pages by the columns the strip really shows. 'cat' shows Gboard's 16 cells in Gboard's places with every language on. Decision: its line in emoji_related.tsv is hand-typed to match the order Gboard shows on screen, because no rule over the CLDR words gives it (noted in the file and NOTICE); no Gboard file or data is read. Other queries rank by Frog's own picks and rules. | r4 |
| C30 | Emoji suggestions in the strip while typing | different | P1 | Gboard 15's rule, see C210: the emoji moments match; the right-hand word still differs for some words. | r4 |
| C31 | Category order and the emoji order inside each category | different | P2 | Reorder to CLDR groups and order. | |
| C32 | Grid density: columns, cell and glyph size at 360dp | different | P2 | Glyphs are about 15% smaller than Gboard's. Rows are slightly shorter. | |
| C33 | Scrolling and category navigation | different | P2 | Tab taps animate instead of jumping. No stretch overscroll. A scrollbar is shown. | |
| C34 | Recently used section (order, size, first run) | different | P2 | Frequency weighting means a just-tapped emoji may not move to the front. The starter padding is not something Gboard does. | |
| C35 | Tapping an emoji: commit timing, press highlight, feedback | different | P2 | Feedback fires on release instead of on press. | |
| C36 | Default skin tone setting | missing | P2 | No default tone option, and no per-emoji memory either. | |
| C37 | Emoji search entry and the screen while searching | different | P2 | Mostly matches. The caret does not blink and there are two entry points. | |
| C38 | Emoticons / kaomoji tab | missing | P2 | The tab and the data are missing. | |
| C39 | Emoji switch key on the main keyboard (position, firing, and the globe-key case) | different | P2 | The globe and emoji keys should not both appear. Comma long-press should give emoji. | |
| C40 | Emoji panel delete key (repeat timing) | different | P2 | The repeat slows down instead of holding or speeding up, and the start delay is 60ms shorter than AOSP. | |
| C41 | Accessibility (TalkBack) in the emoji grid and search | missing | P2 | No virtual accessibility nodes. | |
| C42 | Category section headers (text, style, pinning) | different | P3 | The label text differs from Gboard (RECENT, PEOPLE AND BODY, ACTIVITIES). Style and scrolling match. | |
| C43 | Keys while searching (letters, space, delete, enter, shift) | different | P3 | Enter behaves differently, and long-hold delete wipes the whole query. | |
| C44 | Stickers and GIF tabs | missing | P3 | Frog has no API key or backend. Tenor v2 needs a Google Cloud API key, network access, attribution and Tenor's terms, and stickers are Google content. | |
| C45 | Emoji Kitchen (emoji mashups) | missing | P3 | Out of scope: Google-served artwork, needs network, and it is Google's IP. | |
| C46 | Opening the panel: what happens to the composing word, animation, scroll position | different | P3 | Only the fade animation might differ. | |
| C47 | Panel surface colours | different | P3 | A white elevated grid stands out against the keyboard background, which Gboard does not do. | |
| C48 | Panel frame: replaces toolbar and keys at the same height | same | P0 | None. | |
| C49 | Emoji font and rendering | same | P3 | None that matters. Optional: read the EmojiCompat metadata extra from EditorInfo to show newer emoji to apps that support them. | |

## Toolbar & panels

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C50 | Frog toolbar inventory (current) | different | P1 | GRID and GLOBE do the same thing (one is wasted). GRID should open a features-menu grid, not the language panel. The toolbar set is fixed and can't be customised. There is no mic or voice slot. | |
| C51 | Leading ⊞ button while typing (toolbar collapses into suggestions) | different | P1 | Remove the toolbarForced reveal mode. Tapping ⊞ while typing should open the menu panel, and the icon should stay a grid. | |
| C52 | Expanded features menu grid (⊞) | same | P1 | Grid: One-handed, Text editing, Floating, Resize, Emoji (Gboard's Translate is left out). Round 4: no Undo tile, as on Gboard; a bar that pinned Undo keeps it until a tile replaces it. | r4 |
| C53 | Inline autofill (password managers) alongside the strip | same | P1 | Round 4: chips keep the size the service drew them at, in a row one chip tall centred on the strip's content row (Gboard's slot, y 1533-1628 at 1080 px) and centred across, scrolling only when they overflow; key-colour fill from the theme (tinted), 14.9 sp ink title in the clip chip's system face (Google Sans Text, else sans-serif). | r4 |
| C54 | Clear recent | different | P1 | Bug: clearing should also hide unpinned Mac history items in the keyboard view. | |
| C55 | Text editing panel | missing | P1 | Build a TextEditPanel. | |
| C56 | One-handed mode | missing | P1 | Add a one-handed width factor and side, plus a control column. | |
| C57 | Language switching: globe key tap | different | P1 | Pair each language with its layout so the globe switches layout too (Deutsch→QWERTZ). When the globe shows, drop the emoji key from the bottom row (emoji goes to the comma long-press and the toolbar). | |
| C58 | Space bar long-press | different | P1 | Call FrogKeyboard.showPicker directly on space long-press, matching Gboard, and use 300ms. Note: the README says 'Long-press the space bar to switch keyboards', so the code doesn't match the README. | |
| C59 | Toolbar ↔ suggestions transition | different | P2 | Add a roughly 120ms crossfade between modes. | |
| C60 | Hold-and-drag to customise the toolbar | missing | P2 | Add drag-to-pin between FeaturesMenu and Strip, saved in prefs. | |
| C61 | Voice typing (mic) | missing | P2 | Add voice input. Gboard's own engine isn't available, so use the AOSP LatinIME approach (switch to the shortcut voice IME) first, with an in-keyboard SpeechRecognizer as fallback or option. | |
| C62 | Right clipboard pill + green Mac link indicator (Frog extra) | different | P2 | Map Link.SEARCHING to WAITING (amber dot) so the dot isn't dead code. Decide whether turning sendCopies off should hide the green tint while still connected (currently it does). With the clipboard panel open, tapping … | |
| C63 | Mac clips in strip (Frog extra) | different | P2 | Show where the clip came from (small Mac/laptop glyph or a green 'Mac' label) so the extra is visible. Also offer image clips from the Mac. | |
| C64 | Panel header (strip while a panel is open) | different | P2 | Header actions should depend on the panel: clipboard gets toggle + edit, menu gets none, text editing gets none. | |
| C65 | Clipboard history retention (1-hour expiry) | different | P2 | Add expiry. A 1-hour Gboard default is privacy-friendly, but Mac history is a Frog feature, so make it an option (1h / 1 day / never) with Gboard's 1h as the default for local unpinned clips. | |
| C66 | Clipboard edit mode / long-press menu | different | P2 | Swap for a Gboard-style long-press PopupMenu (Pin, Delete, plus Frog's 'Send to Mac'), and a header pencil for multi-select with batch delete/pin. | |
| C67 | Clipboard on/off toggle | missing | P2 | Add a pref for local clipboard history (separate from Send copies to Mac) and the header switch. | |
| C68 | Resize mode / keyboard height | different | P2 | Add 7 presets or a continuous scale (0.8-1.3), plus an in-keyboard Resize overlay with a top-edge drag handle. Fix KeyboardLift.LOW being the same as NORMAL. | |
| C69 | Globe long-press | different | P2 | The inline panel is acceptable, but timing should be 300ms, and the panel should list languages as a single-choice switch list first (current primary), with layout and multilingual settings below. | |
| C70 | Language label on space bar | different | P2 | Use full display names (the primary language's label, e.g. 'English' or 'Deutsch'), or 'English · Deutsch' when multilingual. About 13sp. | |
| C71 | Languages settings model | different | P2 | Per-language layout pairing (see globe row). Frog's multilingual mode works like Gboard's multilingual typing and can stay. | |
| C72 | =\< page contents (en-US) | different | P2 | Use '<' and '>' in the bottom row, fix the currency order, and add the popups. | |
| C73 | Phone pad (TYPE_CLASS_PHONE) | different | P2 | Add the ABC/DEF subtitles (drawn as hints under the digit), a '+' popup on 0, and a '*#' page with ( ) , ; N / Pause Wait. | |
| C74 | Password field layout | different | P2 | Force the number row in password fields (Gboard behaviour; saves a layer switch for most passwords). | |
| C75 | Enter key icons per IME action | different | P2 | Add EnterLook.PREVIOUS (← icon, performEditorAction(7)). Make the newline decision depend on the action, not only the look. | |
| C76 | Undo / Redo | missing | P2 | Add an edit-history stack in the IME (commit, delete span, paste) with an Undo toolbar/menu item. | |
| C77 | Comma key long-press shortcuts | different | P2 | Turn the comma popup into icon shortcuts (emoji, one-handed, settings), with ',' typed on tap. | |
| C78 | Settings: Preferences page | different | P2 | Add the missing switches and sliders. Set the long-press default to 300ms (Gboard) rather than 280. | |
| C79 | Panel open/close animation | different | P3 | Timing and curve: use about 150ms fade-through with the outgoing view fading over 50ms. | |
| C80 | Clipboard tips / onboarding cards | same | P3 | Frog's own tips in Gboard's order of subjects. Round 4: tip 1 (what is kept) under the on/off switch glyph, tip 2 (tap to paste) under the clipboard glyph, then pin, select and the Mac tip. | r4 |
| C81 | Recent screenshots in clipboard | missing | P3 | Optional: observe MediaStore screenshots (needs READ_MEDIA_IMAGES) and add them as image ClipEntries. | |
| C82 | Floating keyboard | missing | P3 | Implement floating: full-window input view with a transparent background, override onComputeInsets (contentTopInsets = visibleTopInsets = window bottom; touchableInsets = TOUCHABLE_INSETS_REGION limited to the floating … | |
| C83 | Theme: key borders on/off | missing | P3 | Add a keyBorders pref. When off, KeyboardView skips the key-face fill for letter keys (keep a pressed state layer). | |
| C84 | Theme picker UI | different | P3 | Show visual thumbnails (mini keyboard previews) instead of text chips, add a borders toggle, and optionally a custom image. Keep the inline panel (handy), but render the swatches as previews. r4: System Auto's card is split light / dark on both pages, and Dynamic Color's card draws its bar in the ?123 key's accent2 200 (light) with the new Enter dot, as Gboard's picker. | |
| C85 | ?123 long-press popups | different | P3 | Add the missing popups and align the order. | |
| C86 | Return to letters after symbol + space/enter | different | P3 | Add the SYMBOL_BEGIN state so space before any symbol doesn't leave the page. | |
| C87 | Email field layout | different | P3 | Add .edu .gov and the locale TLD (from Locale.getDefault().country). Gboard does show suggestions in email fields (from contacts and learned words); Frog shows none. That's a minor difference. | |
| C88 | URL field layout | different | P3 | Same TLD gap as email. Otherwise the same. | |
| C89 | Date/time fields | different | P3 | Add a datetime variant: date gets '/' '-', time gets ':'. | |
| C90 | Share (Share Gboard) | missing | P3 | Optional 'Share Frog' tile. The more useful Frog equivalent is a 'Send clipboard to Mac' tile. | |
| C91 | Translate | missing | P3 | Not feasible without a cloud API. Possible with ML Kit on-device translation (about 30MB per language). | |
| C92 | Scan text | missing | P3 | Possible with CameraX plus ML Kit text recognition, but the IME needs camera permission granted in-app. | |
| C93 | Frog inline quick panels (Languages & layout, Theme & size) | different | P3 | Keep these as Frog conveniences but reach them from the features menu (Theme, Languages tiles) rather than GRID/GLOBE. Move typing toggles (auto-correct, auto-caps) to Settings like Gboard. | |
| C94 | Settings: Text correction page | different | P3 | Add Show suggestion strip, Next-word suggestions, and Auto-space after punctuation toggles. Keep auto-caps off by default. | |
| C95 | Settings: Glide typing page | missing | P3 | Expose gesture delete and cursor control switches now. Glide typing itself is a separate large item (keyboard area). | |
| C96 | Settings entry points | different | P3 | Point settingsActivity to a dedicated keyboard-settings activity or alias, or have MainActivity default to settings when started from the IME settings intent. | |
| C97 | Clipboard panel layout | same | P2 | Gboard keeps the panel open after a paste (so you can paste more); Frog closes it. Gboard has no ABC footer (it closes from the header/⊞). Neither needs a big change, but keeping the panel open after paste matches … | |
| C98 | Theme: Material You dynamic default | same | P2 | Check that the Enter key colour matches Gboard (Gboard's dynamic Enter is a primary-tinted pill, stronger than the function keys). Otherwise the same. | |
| C99 | Paste chip for the newest clip (suggested paste) | same | P3 | Add an image-thumbnail chip for image copies (Gboard does). Otherwise it matches: like Gboard, a copy made while another keyboard was in use is offered when a field opens, from when it was copied (ClipDescription timestamp, 5 min), once per copy (pasted, expired, deleted or pushed-out copies are not offered again), masked in password fields. The strip state machine, highest first: panel header, autofill, suggestions (typing, then next-word), chip (clip or Undo), number row, toolbar. Undo after deleting comes only after a swipe across Delete or a held Delete that reached a word start, never after taps, and shows once the key is up; unused, it goes after 8 s and the clip on offer comes back. The first letter typed over a chip, Undo or the toolbar waits up to 12 ms for its words so the strip never flashes the old state. A space-bar cursor drag keeps the strip as it was until the lift, then it switches to the new state in one frame (it never shows an empty strip; words still being computed are waited for up to 150 ms). | r4 |
| C100 | Pinned clips | same | P3 | Mostly the same. Image pinning is missing (Gboard can pin screenshots/images). | |
| C101 | Sensitive clips | same | P3 | None material. Clips an app marks sensitive (EXTRA_IS_SENSITIVE) never sync to the Mac or enter the history, and the strip offers them masked, one dot per character, as Gboard does; one-time codes stay readable. | r4 |
| C102 | Theme: light/dark following the system | same | P3 | None. | |
| C103 | Number row option | same | P3 | None. It lives under the 'Theme & size' panel's 'Typing' section, which Gboard doesn't do, but that's fine. | |
| C104 | ?123 symbols page contents (en-US) | same | P3 | None in key set. | |
| C105 | Number pad (TYPE_CLASS_NUMBER) | same | P3 | None material. The ?123→1234 path adds an ABC key bottom-left (Layouts.kt:328), which matches Gboard's numpad-from-symbols. | |
| C106 | Emoji key vs toolbar emoji | same | P3 | Only the globe-present case differs (see globe row). | |
| C107 | Toolbar tap haptics | same | P3 | None. Note that ClipPanel.IconButton always vibrates, ignoring the pref (ClipPanel.kt:333-335), which is a small inconsistency. | |

## Visual geometry & theming

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C108 | Keyboard height cap relative to screen height (split-screen, short displays) | missing | P1 | Cap total height (strip + rows + nav) at about 46-50% of screenHeightDp, and shrink rowHeight proportionally when the cap applies. | |
| C109 | Landscape geometry | different | P1 | Landscape needs its own row height: about 0.7x portrait, based on screen height rather than width. The strip should be about 40dp, and labels and icons should scale down with face height (they already follow face … | |
| C110 | Key press visual: colour and animation | different | P1 | Add the M3E press morph: animate the corner radius from 7dp*s toward height/2 (or about 1.5x) on down, and back on release with a spring (stiffness about 1500, damping 0.8), with the colour fade on the same timeline. … | |
| C111 | Key label font family, licence and consistency | different | P1 | Bundle Google Sans Flex (OFL) as res/font, or a subset (Latin plus the accents in Layouts.kt, about 60-90KB). Use weight 400 for letters and 500 for modifiers, the strip and panels, through Typeface.Builder with … | |
| C112 | Enter key colour (accent) | different | P1 | Done in code in r4 and measured on Robolectric renders composited into the r03 frames; open until the r04 device capture confirms it (pal.py at every Enter centre, both themes). Enter is accent1 200 with accent1 900 ink in both themes (r03: #B0C6FF / #001945; Clean carries the same numbers); pressed 12% toward the ink. Other streams' strip grid disc, long-press selection and glide trail follow it. | |
| C113 | Keyboard height setting steps | different | P2 | Expand to 7 steps (for example factors 0.85, 0.90, 0.95, 1.0, 1.05, 1.10, 1.15) and scale gapY with the preset factor so the face/gap ratio stays constant. | |
| C114 | Key icons (shift, backspace, enter, emoji, globe) | different | P2 | Done in code in r4 and measured on Robolectric renders composited into the r03 frames; open until the r04 device capture confirms it (ink.py on light, sbs.py on dark). Enter (57x36, square ends), Done (53x40), Search (52x52) and Delete (76x60, 3 px lower) redrawn to Gboard's r03 ink, each within 2% of its ink and 1 px of its box in both themes; the pads' space (67x18, filled) and comma wedge too. Own vectors, nothing copied. | |
| C115 | Special-tone assignment of bottom-row keys (comma, emoji, period, globe) | different | P2 | Draw the emoji and globe keys (and 12/34) in the special tone with onSpecialKey glyphs, if on-device sampling confirms Gboard does. | |
| C116 | Theme refresh on wallpaper or dynamic-colour change | different | P2 | Include a palette fingerprint in appearanceKey, for example the ARGB of system_accent1_600, accent2_100 and neutral1_50 on API 31+. | |
| C117 | Number row height | different | P2 | Support per-row height factors (number row about 0.78x) in layout and hit-testing. | |
| C118 | Key preview bubble geometry, colour and timing | different | P2 | Use dp*s for the label (about 28dp*s) and height (56dp*s). Use a key-surface colour (theme.key, lifted) with ink text instead of the secondary tone if sampling confirms. Timing (65+45 vs about 70+53) is close enough. | |
| C119 | Mixed sp/dp and linear font scaling inside the keyboard | different | P2 | Use dp for everything in the key area and previews. For the strip and panels, use non-linear scaling capped at about 1.3x, through TypedValue.applyDimension(COMPLEX_UNIT_SP) or FontScaleConverter, then coerce. | |
| C120 | Strip icon sizes, spacing and pressed state | different | P2 | Icon silhouettes should be Material Symbols (see the icons row). Pressed feedback should be an animated circular ripple, radius 0 to 20dp*s over about 200ms with alpha fading on release, not a static disc. Keep the … | |
| C121 | Suggestion text style and dividers | different | P2 | Use dp (about 17dp*s) with a capped scale. Check the tonal 'auto' pill against Gboard; if Gboard shows no container, drop it or keep it as an explicit Frog choice. Divider width about 1dp. | |
| C122 | Top-row digit hint labels | same | P3 | None. Hints are flush right on their ink, measured at 1000 px, with Gboard's own offsets for its "1", "2" and "5": all ten within 1 px of r03 (centroids within 0.75 px), shift and caps-lock too. | r4 |
| C123 | Non-dynamic fallback palette (Android 8-11 or user-chosen) | different | P3 | Make the below-API-31 default match Gboard's grey Light/Dark, with a blue Enter. | |
| C124 | Space bar label | different | P3 | Use dp (about 13dp*s) instead of sp, and consider the full language name when only one other language is active. | |
| C125 | Space-bar trackpad glyph dimming | different | P3 | Fade to about 0-15% alpha over about 120ms and back, rather than a hard step to 35%. | |
| C126 | Long-press accent popup panel geometry | different | P3 | Width-scale cellH (46dp*s, matching the face height) and use dp text instead of sp. Panel radius 16dp. The row-wrapping rule should be confirmed against device behaviour (owned by the long-press audit). | |
| C127 | Light-mode top shadow on the strip | different | P3 | Remove the gradient, or make it an option, to match Gboard's flat edge. | |
| C128 | Key borders on/off toggle | missing | P3 | Add a key-borders preference. When off, skip drawRoundRect for rest-state keys but keep the pressed highlight and the Enter/pill accents. | |
| C129 | Theme gallery | different | P3 | Optional: add a few solid-colour Gboard-like presets. Frog's own styles can stay. Image themes are low value. | |
| C130 | One-handed and floating keyboard geometry | different | P3 | One-handed matches Gboard at 360 dp: keys 81.5 px wide at a 93.6 px pitch (full-width side margin, gaps shrunk like the rows), edges rounded rather than floored, so every key edge at y 2040 and 2200 is within 1 px in both themes. The side margin is the full keyboard's on every width, outside the 320-440 dp clamp too. The bar's content row drops like its round buttons, 61.5 px below the bar top as Gboard's (it sat 1.5 px high), and the features menu header and autofill chips follow it. | r4 |
| C131 | Tablet / foldable / wide-screen geometry | different | P3 | When screenWidthDp is 600 or more, add horizontal side padding so the key area is at most about 700dp, or offer split mode. | |
| C132 | Key row pitch (row height) at default height, portrait phone | same | P0 | None in portrait. The scaling is based on width only and is an empirical fit, so it holds only while width and height scale together (see the screen-height and landscape rows). | |
| C133 | Letter label size, weight and centring | same | P0 | None. | |
| C134 | Vertical gap and key face height | same | P1 | None beyond the preset scaling noted above. | |
| C135 | Dynamic (Material You) light palette | same | P1 | Letter keys are pure white (neutral1_0). If samples show Gboard keys tinted slightly (surfaceBright, about N1-10), switch to system_surface_bright_light on API 34+. Otherwise it matches. | |
| C136 | Dynamic (Material You) dark palette | different | P1 | Done in code in r4 and measured on Robolectric renders composited into the r03 frames; open until the r04 device capture confirms it (pal.py at every key centre of every rest_* scene, symbols, symbols2, shift and caps lock). Function keys are neutral2 700 with neutral1 100 ink (#44464F / #E2E2E9), the bottom row's ?123 / ABC accent2 200 / 900, the pads' Delete accent3 100 / 900, Enter as its row. Every rest_* key fill within 4 per channel of r03 on the renders. The panels' tonal fills (Select when on, the clipboard card's pill, the Mac and language pages' chips, resize's Reset) keep accent2 700 / 100 (panelTonal), as judged in r3. | |
| C137 | Strip (toolbar) height and vertical placement | same | P1 | None in portrait. Landscape should use about 40dp (see the landscape row). | |
| C138 | Horizontal gap, side padding and edge hit areas | same | P2 | Small: the 11-column override (dp(2.0f)) should be width-scaled like the rest (2.0*s). | |
| C139 | Letter key corner radius | same | P2 | None measurable from code. Re-check against a current M3 Expressive build; if Gboard moved to a larger radius (about 8-10dp), change only this token. | |
| C140 | Pill (stadium) keys: Enter, ?123, ABC | same | P2 | None. | |
| C141 | Modifier labels (?123, ABC, =\<, 12/34) | different | P2 | Done in code in r4 and measured on Robolectric renders composited into the r03 frames; open until the r04 device capture confirms it (ink.py on light). r4: refitted on the #C0C6DC key. ?123 86x33 on light and 90x34 on dark (Gboard draws it larger there; only Clean and Dynamic Color, whose dark ?123 has that #C0C6DC key, take the larger box), ABC 88x34: exact boxes, ink within 3.2%. Only the font fallback remains (see the font row): on non-Pixel devices this is Roboto Medium. | |
| C142 | Shift state visuals | same | P2 | Only the glyph silhouette (see the icons row). | |
| C143 | Dark/light switching | same | P2 | None. | |
| C144 | Bottom navigation-bar area under the keys (gesture and 3-button navigation) | same | P3 | Mostly the same. The 48dp floor is an OEM heuristic (OxygenOS). On ROMs where the system really reserves only 16-24dp and draws no IME buttons (for example Samsung with the hide-keyboard button off), Frog leaves about … | |
| C145 | Pixel snapping and anti-aliasing of key faces | same | P3 | None. | |

## Touch & typing feel

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C146 | Spatial touch model / touch-position-aware decoding | missing | P1 | No neighbour or proximity weighting. 'tgis'->'this' scores the same as any edit-distance-1 word, and no touch coordinates are kept. | |
| C147 | Sliding between letter keys (no glide typing) | different | P1 | The hysteresis is 6 dp against about 8 dp. Glide typing is absent, so Gboard muscle memory (swiping words) does nothing. | |
| C148 | Long-press delay (accents/digits) | different | P1 | Char long-press is 20 ms early (more accidental accent popups on slow taps), space is 80 ms late, and there is no user setting. | |
| C149 | Shift: double-tap caps lock timing | different | P1 | The effective window is about 60-80 ms tighter, so relaxed double-taps often give ON then OFF instead of caps lock. lastShiftTap is also set on a shift used as a chord, so a quick shift-chord followed by a shift tap can … | |
| C150 | Keyboard height constant across letters/symbols (number row on) | different | P1 | With the number row on, ?123 shrinks the keyboard by one row (about 59 dp) and ABC grows it back. The app window relayouts on every switch and the symbol keys shift vertically under a sliding thumb. | |
| C151 | Delete: tap timing (down vs up) and interaction with swipe | different | P1 | A swipe-delete removes one extra character beyond the highlighted words. If onUpdateSelection has not yet arrived, the anchor is off by one and the selection includes the char after the cursor. | |
| C152 | Delete: hold-to-repeat timings and acceleration | different | P1 | Repeat starts about 60 ms too early, so a slow tap can delete 2 chars. Word mode starts at about 1.1 s, earlier than Gboard, so users overshoot. Haptics keep buzzing at the start of the field. | |
| C153 | UI-thread work per keystroke (suggestions / spell checker) | different | P1 | Dictionaries are small (en 1312 words), so the cost is about 0.5-2 ms now, but it is O(dict) on the UI thread, runs 2-3 times per keystroke and grows linearly as the word lists grow. A GC burst from the allocations can … | |
| C154 | Synchronous InputConnection IPC on the key path | different | P1 | Each sync call takes about 1-5 ms on a healthy app and up to the 2 s timeout on a busy one (e.g. heavy WebView or Compose apps), so space and delete can stall while letters never do. Gboard never stalls this way. | |
| C155 | Palm rejection / cancelled pointers (MotionEvent.FLAG_CANCELED, Android 13+) | different | P2 | A rejected palm or edge touch still types a character. | |
| C156 | Key preview popup: show/dismiss animation and linger | different | P2 | No 17 ms show scale, a 5 ms shorter linger, an 8 ms shorter dismiss, no 94% scale-down, and a linear rather than accelerate curve. The release feels slightly 'flatter' and snappier than Gboard. | |
| C157 | Undo autocorrect with backspace | different | P2 | Frog removes the separator space and leaves the word composing, where LatinIME keeps 'teh ' with the space. Users who then press space get a different result. Because the undo fires on DOWN, combining it with a … | |
| C158 | Space bar cursor trackpad | different | P2 | The feel is close. Differences: labels are dimmed to 35% rather than hidden, and each step does a blocking IPC (getTextAfterCursor), so a fast drag in a slow app can stutter. Only the latest MOVE sample is used (no … | |
| C159 | Space bar long-press | different | P2 | It fires 80 ms later than Gboard and opens a different surface (Frog panel rather than the system IME picker). | |
| C160 | Double-space period | different | P2 | The window is 100 ms longer, the undo gives 1 space instead of 2, and there is no period after a pick plus space. | |
| C161 | Haptic feedback per key | different | P2 | No strength slider. Turning the pref on does nothing when the system haptics setting is off. Default off is kept deliberately. | |
| C162 | Drawing performance: allocations in onDraw | different | P2 | Allocation churn on every animation frame (the press fade and preview fade run for about 5-13 frames per keystroke at 60-120 Hz) leads to periodic GC pauses during fast typing. | |
| C163 | Drawing performance: invalidation scope | different | P2 | Each keystroke rebuilds the full keyboard display list for about 5-13 frames (about 33 roundRects plus text each). That is fine on flagships but adds jank risk on low-end devices and during two-thumb bursts. | |
| C164 | Multi-touch rollover / fast two-thumb typing (pending commit when a 2nd finger lands) | different | P3 | Frog commits the older key at the newer key's DOWN, not at its UP, about 50-90 ms earlier than LatinIME. Order is still correct, but the older finger can no longer be corrected by sliding. Text appears slightly earlier, … | |
| C165 | Popup-on-keypress setting | missing | P3 | No toggle. | |
| C166 | Accent / long-press popup: layout and default highlight | different | P3 | Close. No about 100 ms fade/scale-in. Text scales with font size. The period popup set ('! ? , \' " - : ; …', Layouts.kt:204) is smaller than Gboard's. | |
| C167 | Accent popup: selection by sliding and commit | different | P3 | The 10 dp dead zone measures from DOWN, not from where the finger was when the popup opened, so a finger that drifted 10 dp before the long-press fired starts tracking immediately. A finger still inside the dead zone … | |
| C168 | Top-row number hints and long-press symbol hints | different | P3 | The 'Long press for symbols' option is missing. Number hints match. | |
| C169 | Character commit timing (letter/symbol keys) | same | P0 | None for single taps. (Delete differs; see its own row.) | |
| C170 | Hit-testing / key proximity (no dead zones) | same | P0 | None in geometry. (Gboard's statistical touch model is in a separate row.) | |
| C171 | Shift: single tap and auto-release (one-shot) | same | P0 | None. | |
| C172 | Space bar: commit timing and rollover | same | P0 | None. | |
| C173 | ?123 chord / slide-to-symbol-and-back | same | P1 | Behaviour matches, but see the next row: with the number row on, the keyboard height changes during the switch. | |
| C174 | Shift: hold as chord and slide from Shift onto a letter | same | P2 | None functionally. A slid-onto letter never starts the long-press timer, which is minor. | |
| C175 | Delete: swipe-left word selection with highlight | same | P2 | The look and feel match. Limits: words are found only in the 160 chars before the cursor (FrogKeyboardService.kt:632), so a long swipe stops early, and the extra-char bug is covered in the delete-timing row. | |
| C176 | Key preview popup: geometry | same | P3 | Geometry matches. The preview glyph uses theme.sp(30) (KeyboardView.kt:931), so it grows with the system font scale while key labels are dp. Gboard's preview does not scale. | |
| C177 | Key pressed-state highlight | same | P3 | Feels equivalent. | |
| C178 | Key sounds per key type | same | P3 | No volume slider, and repeats are silent (LatinIME plays thinned repeat feedback). Minor. | |
| N16 | Fast typing keeps the word being typed whole (late selection reports) | same | P0 | Fixed: the editor's late report of the keyboard's own edit ("love " reported after "p" started "pizza") no longer ends the word. Every own edit queues where it leaves the cursor, text known or not (ExpectedSelections, after LatinIME's expected selection); a report is current, belated (skipped: no finishing the word, no dropping the pick's space, the predictions or a delete's Undo) or foreign. Only a foreign one, such as a tap elsewhere, ends the word. A report that shows a composing region must show the edit's own, so a tap inside the word never passes for an own edit; once typing has paused for a second only the latest edit counts, so editors that merge their reports (Compose, WebView) cannot leave stale positions a later tap would match. A panel, a language switch or the editor's Undo that finishes the word tells the mirror. Delete uses the expected cursor too, and a double-space period's Backspace undo now outlives the period's own report. Still open: after Enter or a cursor drag, the next report counts as foreign, so a word typed faster than that report can still split. | r4 |
| N17 | No underline under the word being typed | same | P1 | Fixed: setComposingText gets the word as a Spannable with no spans (composingText), so BaseInputConnection adds no default underline, in the app's process and in Frog's own playground. Compose and WebView fields draw their own composition underline either way. | r4 |

## Suggestions, autocorrect, next-word prediction, learning

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C179 | Strip slot arrangement: what sits in the centre | different | P0 | Put the commit-on-space word in the centre. If there is no autocorrection and the typed word is valid or learned, the centre shows the typed word and the completions go to the sides. If there is an autocorrection, the … | |
| C180 | When the strip shows suggestions vs the toolbar | different | P0 | Needs real next-word data (see the bigram row) plus a fallback. When no bigram exists, show unigram top words ('the', 'I', 'a') or sentence starters rather than the toolbar. | |
| C181 | Autocorrect aggressiveness and confidence model | different | P0 | Replace the rank/edit-distance heuristic with a scored model: P(word/context) x P(typed/word), where the error model uses key proximity, insertion, deletion and transposition costs. Add a threshold and a whitelist. … | |
| C182 | Next-word prediction coverage (data) | different | P0 | Ship real bigram (ideally trigram) data for each language, roughly 50-200k bigrams per language, plus a backoff to unigrams. | |
| C183 | Next-word slot order | different | P0 | Reorder to [2nd, best, 3rd]. | |
| C184 | Dictionary size and quality | different | P0 | Replace with real frequency wordlists (about 50-150k entries per language after trimming), with the original casing and flags. | |
| C185 | Bigram data source | missing | P0 | Checked with curl, not stored in the repo. AOSP main/dictionaries is fetchable via gitiles '?format=TEXT' (base64; HTTP 200, no Content-Length on HEAD). en_US_wordlist.combined.gz is 883,015 B, en 914,050 B, de … | |
| C186 | Contractions without apostrophes | different | P0 | Add a whitelist (typed -> forced correction) checked before fuzzy matching. Give apostrophe insertion a near-zero edit cost. r4: "its" becomes "it's" right after think, guess, hope, believe, suppose, bet, sure, know or said ("I think its fine." in the sentence scene, as Gboard); alone, at a sentence start or as a possessive ("wagged its tail") it stays (WordPredictor.contractionInContext). After know or said only with a pronoun subject ("I know its", not "the company said its"), never after "make sure"; someone who undoes it there keeps "its" after that word only. | |
| C187 | Capitalising the pronoun 'i' | missing | P0 | Make 'i' and the i-contractions whitelist corrections for English. | |
| C188 | Predictor data structure and performance at real dictionary size | different | P0 | Use a compact trie or DAWG (or a sorted array with binary-searched prefix ranges) loaded only for active languages, and do bounded-distance trie traversal (Levenshtein automaton). Compute on a background thread with the … | |
| C189 | Literal typed word shown in quotes | missing | P1 | Add a flag on the typed-word slot and draw “…” around it when it is not valid. The flag is display-only: onPick must still commit the raw typed text without quotes. | |
| C190 | Autocorrect indicator styling | different | P1 | Remove the tonal pill. Draw the auto word in bold or medium weight in theme.ink. Keep the separators consistent on both sides. | |
| C191 | No autocorrect for ALL-CAPS / mostly-caps words | different | P1 | Skip auto when 2 or more uppercase letters are typed. Keep the suggestions. | |
| C192 | No autocorrect on resumed (recomposed) words | different | P1 | Track `resumed=true` for recomposed words and suppress auto in finishWord and refreshStrip. | |
| C193 | URLs, emails and domain tokens typed in normal text fields | different | P1 | Detect URL or email context (text before the cursor contains '@', or the token matches www/https?/\w+\.\w*) and suppress autocorrect. Add common domain tokens to the dictionary. | |
| C194 | Undo autocorrect with Backspace | different | P1 | Restore typed+separator as committed text (not composing). Add one learn signal, not a permanent block. Optionally keep a per-position 'rejected' marker. | |
| C195 | Personalised next-word learning | missing | P1 | Record (prev, word) counts when words are committed and feed the top ones into nextWords. | |
| C196 | Personalised word learning quality | different | P1 | Store the display form. Weight explicit accepts (tap typed word, revert) higher than passive commits. Include learned words in fuzzy candidates. Add time decay. | |
| C197 | Incognito / no-personalised-learning fields | missing | P1 | Skip learning (words, pairs, emoji usage) when the flag is set. | |
| C198 | Proper nouns and capitalised dictionary entries | different | P1 | Track whether the typed casing is allowed. If the dictionary has only a capitalised form, auto-correct to it. | |
| C199 | German umlaut / ß restoration | different | P1 | When the user typed ae/oe/ue, prefer candidates that have the umlaut at that position, and map 'ss' to 'ß' as an equal-cost variant. | |
| C200 | Punctuation after a manually typed space ('word .' -> 'word. ') | different | P1 | Set autoSpace=true when Space ended a composing word (finishWord with separator ' '). Clear it on any other key or cursor move. | |
| C201 | Multilingual typing (2-3 languages at once) | different | P1 | Add per-language context weighting: track a running language score from the last N committed words and scale penalties by it. Use real dictionaries. | |
| C202 | Spatial (touch-coordinate) error model | missing | P1 | Record per-character touch points or at least the key-neighbour set, and weight substitutions by key distance. | |
| C203 | Fitting long words into a slot | different | P2 | Condense to textScaleX 0.7 before ellipsizing. | |
| C204 | Prefix auto-completion on Space | different | P2 | Allow a completion to become autoCorrection when the typed string is not a word, is 4 or more letters, and the completion's probability is at least 3x the next candidate's. | |
| C205 | Long-press a suggestion to remove it | missing | P2 | Add the long-press gesture, the drop-target UI, and a 'blocked' set that also filters dictionary words. | |
| C206 | Sentence-start and on-focus predictions | missing | P2 | Use a sentence-start context token (LatinIME uses a BOS marker) and read getTextBeforeCursor on start. | |
| C207 | Personal dictionary (user words and shortcuts) | missing | P2 | Read android.provider.UserDictionary.Words (word, shortcut, locale), treat entries as valid, and show the shortcut expansion as a centre suggestion. | |
| C208 | Offensive-word filter | missing | P2 | Carry the possibly_offensive flag and exclude those words from completions and predictions. | |
| C209 | Title-case backfill of non-words | different | P2 | Backfill only when the typed word is valid or learned. | |
| C210 | Emoji suggestions while typing | different | P2 | Gboard 15 (r03 captures): one emoji in the centre slot, [typed \| emoji \| best other word], for a word typed right with nothing to correct ("pizza \| 🍕 \| Pizza", "world \| 🌍 \| worlds", "cat \| 😺 \| catch" in the emoji search strip). None for a typo or a pending correction ("helo \| **hello** \| help") and never after a committed word ("hello " -> my \| I \| how). After a glide: [alt \| emoji \| alt] ("helo \| 🤗 \| help"), or the word between its alternatives when it has no emoji. Which emoji: of the dictionary's emoji for the word and its smiley faces (faces whose CLDR name is one word before it: "grinning cat"), the one the phone can draw that Google's picker lists first (StripEmoji); none until the catalog has loaded. Not CLDR keyword matches: they give 🍄‍🟫 for pizza, 🦴 for dog, 😗 for you. The faces (StripEmoji.Faces, from kw_en.txt) load with the catalog, so "cat" is 😺 from the first strip on; the strip is rebuilt when the catalog arrives. Right slot (WordPredictor.besideEmoji): the best word that is not the typed word in another case ("catch"), unless the capitalised word leads it clearly ("Pizza" leads "pizzas" by 1.7, "World" leads by 1.2, threshold 1.4). Left: "world" shows world's where Gboard shows worlds, and "hello" shows Hello where Gboard shows a "hell…" completion (our "help" is ranked down as a non-completion, so the capital leads it by 4.8). | r4 |
| C211 | System spell checker merge and suggestion stability | different | P2 | Once the local dictionary is real, demote the speller to a fallback for unknown words, or drop it, to keep the strip stable and identical across devices. | |
| C212 | Recompose a word when the cursor is moved into it | missing | P2 | On a selection change with an empty selection inside or at the edge of a word, set the composing region around the whole word (before and after the cursor) and show suggestions, marked as resumed so they are not … | |
| C213 | Double-space period | different | P3 | Change the timeout to 1100ms and restore two spaces on undo. | |
| C214 | Text-correction settings set | different | P3 | Add the missing switches as each feature lands, especially 'Delete learned words', which today has no UI at all. | |
| C215 | Reveal toolbar while typing (grid / back icon) | same | P3 | None in this area (icon look is covered by the strip-layout audit). | |
| C216 | Autocorrect trigger characters (space and punctuation) | same | P3 | Hyphen and '"' end the word without correcting, which is acceptable. Main issue: '.' inside URLs triggers correction (see the URL row). | |
| C217 | Words containing digits are not autocorrected | same | P3 | None. | |
| C218 | Fields that disable suggestions | same | P3 | None. Note that Gboard still offers contact or email-address completions in email fields, which is out of scope. | |
| C219 | Tap the typed word to keep and learn it | same | P3 | Behaviour matches. Only the case-preservation of learned words differs (see the learning row). | |
| C220 | Auto-space after picking a suggestion | same | P3 | None. | |
| C221 | Punctuation after a picked suggestion (space swap) | same | P3 | None for picked suggestions. | |
| C222 | Case of suggestions follows typed case | same | P3 | None (but see the ALL-CAPS no-autocorrect row). | |
| N11 | Next-word predictions after deleting the typed word back | same | P1 | Fixed: when Delete takes the word being typed back to nothing after a space, the strip predicts the word after the text before it again ('hello how are you helo' and four Deletes: doing, feeling, today after 'you'; Gboard I, doing, in). The context comes from the mirror's text, or else the word's own context. After '. ' the toolbar shows, and mid-token ('me@') nothing. A delete's Undo chip still hides the predictions (the strip-state stream). | r4 |

## Completeness critic: Gboard behaviours no auditor row covers, plus corrections to existing rows

| # | Feature | Status | Pri | Gap | Round |
|---|---|---|---|---|---|
| C223 | Backspace in an empty field or a field that hides its text (OTP digit boxes, PIN boxes, … | different | P0 | Backspace does nothing in empty split OTP/PIN fields (a common banking and 2FA pattern) and in apps that do not hand their text to the IME. | |
| C224 | Numeric password fields (TYPE_NUMBER_VARIATION_PASSWORD, app PINs) | different | P0 | Users get a letter keyboard where a PIN pad is expected, so every PIN entry needs an extra ?123 tap. | |
| C225 | Lock-screen (keyguard) restrictions | missing | P0 | This is a privacy leak: anyone holding the locked phone can read synced Mac and phone clipboard history through the keyboard on the keyguard password field. | |
| C226 | Digits sent as key events (LatinIME backward-compat) | different | P1 | Apps that listen only for key events (custom OTP widgets, some Flutter or React Native PIN pads, terminal emulators) never see digits. | |
| C227 | TalkBack / accessibility for the key area and strip | missing | P1 | The keyboard cannot be used with TalkBack or Switch Access, which is a hard accessibility blocker and a Play policy risk for an IME. | |
| C228 | onStartInputView with restarting=true (same field re-started by the app) | different | P1 | Sending a message in apps that restart input kicks the user out of the emoji panel or symbols page and drops caps lock. | |
| C229 | Hardware (physical) keyboard support | missing | P2 | There are no suggestions and no Frog clipboard or Mac-clip strip on a phone or tablet with a keyboard attached (DeX, foldables with a BT keyboard). | |
| C230 | Shift with selected text: recapitalisation cycle | missing | P2 | Selecting a word and tapping Shift to change its case does nothing. | |
| C231 | Suggestions in URL fields (browser address bar / omnibox) | different | P2 | There are no word suggestions when typing a search into a browser address bar. | |
| C232 | SuggestionSpan on autocorrected commits (app-side revert and underline) | missing | P2 | Once the immediate backspace undo has passed, the user cannot tap an autocorrected word to get the original back. | |
| C233 | Auto-space when the text after the cursor already starts with a space or punctuation | different | P2 | Editing inside existing text with a picked suggestion leaves double spaces ('word next'). | |
| C234 | Language, script and layout coverage | different | P2 | Users of any other language cannot switch to Frog. Note that defaultAccents covers some of these characters through long-press only. | |
| C235 | Direct boot (typing before the first unlock after reboot) | missing | P3 | After a reboot the system falls back to another direct-boot-aware IME (or the default one) for the device password, and Frog is not available until unlock. | |
| C236 | Field hint locales and IME_FLAG_FORCE_ASCII | missing | P3 | Apps that request a language per field (translators, multilingual chat) get the wrong dictionary and layout. | |
| C237 | Field caps modes (TYPE_TEXT_FLAG_CAP_CHARACTERS / CAP_WORDS) when auto-caps is on | different | P3 | With auto-caps enabled, CAP_CHARACTERS fields do not stay upper case. | |
| C238 | Spell checker service (system spell checker provided by the keyboard) | missing | P3 | Frog depends on another vendor's spell checker. Without Gboard installed, both suggestion quality and the app-wide red underline disappear. | |
| C239 | Handwriting layout and stylus handwriting | missing | P3 | There is no handwriting input. | |
| C240 | Smart Compose, Proofread and Writing tools (on-device AI) | missing | P3 | These are AI features and only partly cloneable. | |
| C241 | App-provided completions (onDisplayCompletions / AutoCompleteTextView) | missing | P3 | This is minor because onEvaluateFullscreenMode returns false (:292). It matters only for older apps. | |
| C242 | Learned-dictionary backup and sync across devices | missing | P3 | Learned words are lost on a new phone, and the last few are lost on a crash. Frog could sync them through the paired Mac instead of Google. | |
| C243 | Shift long-press caps lock (LatinIME long-press shift lock) | missing | P3 | Possibly missing. Verify on a device before implementing. | |
| C244 | Keyboard show/hide window animation | same | P3 | None. | |

## Visual differences (measured on screenshots)

| # | Scene / element | Severity | Fix | Round |
|---|---|---|---|---|
| V1 | emoji / Panel height / keyboard top | major | Make the emoji panel taller than the letter keyboard to match Gboard: top at y=1143 (panel ~1269 px incl. nav row, i.e. ~423dp). Header 132 px (44dp), grid ~859 px (~286dp) above the bottom bar. | |
| V2 | emoji / Initial content / recents behaviour | major | Do not seed recents. With empty history, hide the recents section and open on Smileys with that tab selected. Show the real recently used emoji only, labelled 'RECENTLY USED', and follow it directly with the next category in one continuous … | |
| V3 | emoji / Emoji glyph size and row pitch | major | Render emoji at 96 px (32dp) with a row pitch of 136 px (~45dp), keeping the 9-column 116.7 px pitch. | |
| V4 | emoji / Grid background colour | major | In dark mode set the emoji grid surface to #0c0e13. | |
| V5 | emoji / Bottom bar item set | major | Add the missing tabs (sticker search, emoji kitchen, stickers, GIF, emoticons) and lay out eight slots of about 128 px each so Emoji sits at cx 345, the 3rd slot. | |
| V6 | emoji / Bottom bar selected Emoji tab | major | Selected tab is a 115x108 px (38x36dp) pill in #475d92 / #b0c6ff with a filled smiley 92 px (~31dp) in #ffffff / #152e60. | |
| V7 | emoji_search / Search entry point / scripted tap result | major | This follows from the panel-height and header-position difference: with Gboard's geometry the search pill is at y 1158-1259. After the panel-height fix, aim the scripted tap at the pill centre (~x540, y1208) on both keyboards and recapture … | |
| V8 | all (rest_text, rest_message, rest_search, … / Keyboard top edge / overall height | major | Raise the keyboard top to y=1515 (12 px / 4 dp taller strip). Draw the shadow above the top edge (outside the keyboard) as an 11 px gradient from transparent to about #e5e4eb in light, and to about #1d1e23 (very faint) in dark. Remove the … | |
| V9 | all, light+dark / Strip/toolbar height and icon row y-centre | major | Make the strip 156 px (52 dp) high with the icon row centred at y=1580.5, and start the key area at y=1671. | |
| V10 | all, light+dark / Letter label font size | major | Increase the letter label text size by about 22-25%. The x-height should be about 37 px and the ascender about 55 px (roughly 23-24 sp instead of about 19 sp). Keep the glyph centred about 1 px below the key centre, so the baseline is … | |
| V11 | rest_text, rest_message, rest_search (light) / Toolbar strip contents | major | Match Gboard's toolbar: grid, sticker, GIF, clipboard, settings gear (with hole), palette and mic. Space them about 157 px apart, with the first centre at x=68.5. Icons should be 56 px (about 18.7 dp), drawn in #1a1b20, with unavailable … | |
| V12 | rest_text, rest_message, rest_search (dark) / Strip content: recent clipboard chip | major | When the clipboard holds a recent item, replace the middle toolbar icons with a centred chip: about 389x96 px, r 18 px (6 dp), fill = key colour, a 46 px clipboard icon, then a 1-line ellipsised preview at about 34 px cap height. Keep the … | |
| V13 | rest_message (light+dark) / Auto-capitalisation at field start | major | Honour TYPE_TEXT_FLAG_CAP_SENTENCES and the cursor caps mode on startInput: enter one-shot shift, render uppercase labels and show the filled shift arrow. | |
| V14 | rest_password (light) / Strip: number row | major | For password inputs, swap the toolbar for a tappable 10-digit row. Each digit sits centred over its key column, with about 50 px glyphs in label colour at y=1580.5. | |
| V15 | rest_password (dark) / Strip: masked clipboard chip | major | In password fields with a recent clip, show only the clip chip with its content masked as dots. Otherwise show the number row. Hide the grid icon and the mic. | |
| V16 | rest_password (light+dark) / Hint digits on top letter row | major | Hide the number hints on the top row when the input type is a password, or whenever the number row or clip chip is shown. | |
| V17 | rest_email, rest_url / Suggestion/tool strip height and icon row | major | Make the strip 156px (52dp) tall with icons centred 65px below the keyboard top. Lay out 7 slots at a pitch of about 157px, with the first centre at x=68 and the last at x=1010. | |
| V18 | rest_email, rest_url / Strip tool icon set (light; rest_url dark too) | major | Use Gboard's order: grid, sticker, GIF, clipboard, settings, palette, mic. Remove the emoji and globe icons from the strip. Draw the gear with its centre hole (the current glyph renders as a solid blob). Use an outlined clipboard glyph. … | |
| V19 | rest_email / Strip: disabled sticker/GIF/mic in an email field | major | Add a mic as the rightmost strip item. In email fields, draw sticker, GIF and mic in the disabled colour #9e9ea4 (light) / #68686f (dark), with no circle background. | |
| V20 | rest_url / Strip: right-end highlighted item | major | Put the mic in the highlighted right-end circle, not the clipboard. Make the circle 102px (34dp) in diameter, centred at x=1010, y=keyboard top+65. | |
| V21 | rest_email, rest_url (dark captures) / Clipboard suggestion chip in strip | major | When the clipboard has recent text, show a centred chip about 389x96px (130x32dp), corner radius about 8dp, fill #33343a dark / white light. Put a clipboard icon and the text truncated with an ellipsis in it. Keep the grid at the left and … | |
| V22 | rest_email, rest_url / Letter label font size | major | Increase the letter label text size by about 1.22x (if Frog uses about 22sp, use about 27sp). Match the Google Sans-style letterforms if possible. | |
| V23 | rest_email, rest_url / Shift / backspace / enter / emoji icon sizes | major | Scale the function icons up by about 1.25x: shift about 68px, backspace about 77x62, check about 58x42, emoji about 60px. Centre them on the key's vertical centre. | |
| V24 | rest_number, rest_phone / Strip presence and keyboard top | major | Hide the strip for number and phone input types. Start the keyboard 24px (8dp) above the first key row. | |
| V25 | rest_number, rest_phone / Numpad key shape and vertical geometry | major | Make numpad keys full pills (radius = height/2). Use a key height of 131px (about 43.7dp) with an 18-19px (6dp) row gap. Row 1 starts 24px below the keyboard top. | |
| V26 | rest_number, rest_phone / Digit label size | major | Increase the digit text size by about 1.55x (about 22dp cap height, roughly 32sp). Use Google Sans or a similar face and centre the digits exactly. | |
| V27 | rest_number / Right column keys (numpad) | major | Use the function key colour for the '–' and space keys. Draw a wide dash glyph about 40x7. Draw the '␣' space icon (about 48x18). Scale backspace and enter up by about 1.25x. r4: dash a 39x6.25 bar (exact box, ink +0.3%), space glyph filled 67x18 (ink +0.1%), Delete 76x60 in accent3 100 / 900, check 53x40 on the accent1 200 Enter. | r4 |
| V28 | rest_number / Bottom row ',' and '.' keys | major | Use the normal key fill for ',' and '.', and draw the glyphs at the digit text size (comma about 16x22, period about 12x12). r4: comma is a slanted wedge 16x22 (ink -0.9%, heavier on dark), period within 1 px. | r4 |
| V29 | rest_phone / Phone digit keys letter hints | major | Add the letter hints to the right of each digit (about 9-10sp, #44464f / #c5c6d0). Shift the digit plus letters left so the digit centre is about 23px left of the key centre. | |
| V30 | rest_phone / Phone right column keys | major | Put '–' in the top right key and '␣' space in the second, both with the function key fill. Move '+' to a long-press of '0'. | |
| V31 | rest_phone / Phone bottom row | major | Make the bottom row '*#' (combined), '0 +' (with a small '+' hint to the right), '.', enter. | |
| V32 | all (keyboard frame) / Keyboard top edge / overall height | major | Raise Frog keyboard top by 12 px: strip height 156 px (52 dp) and first key row starting 156 px below keyboard top, keeping bottom (nav row) where it is | |
| V33 | clip_strip (keyboard) / Letter label font size | major | Increase Frog letter label font ~18-20% (x-height 39 px, ascender 54 px, roughly 26-27sp instead of ~22sp), keep vertical centre around key centre +3 px | |
| V34 | clip_strip / Strip layout with clip suggestion | major | Centre the clip chip horizontally in the strip (centre x 540) | |
| V35 | clip_strip / Clip chip shape/size | major | Make chip a rounded rect, height 96 px, radius ~22 px (8dp), fixed max width ~391 px, top at keyboard_top+18 | |
| V36 | clip_strip / Right strip button | major | Use a 102 px mic circle at (1011,1581) like Gboard; drop the badge dot (or move clipboard into the toolbar/menu as Gboard does) | |
| V37 | menu / Panel opened by the grid (menu) button | major | Make the grid button open a Gboard-style feature menu (tile grid of features, including entries for languages/layout, theme, clipboard, settings) instead of going straight to the Languages & layout page | |
| V38 | menu / Menu top row (strip while menu open) | major | When the menu is open, show the back circle at (69,1580) d=102 and the row of 139x96 rounded tiles (sticker, GIF, clipboard, settings, theme) plus mic, as Gboard | |
| V39 | menu / Feature grid tiles | major | Implement the 4x? feature tile grid with header text; move language chips into a sub-page reached from a tile | |
| V40 | clipboard / Scene result | major | Fix capture script: for Gboard open the clipboard via menu (grid -> clipboard tile) so the panels are comparable. Behaviour gap in Frog: tapping the clip chip should paste and replace the chip with an 'Undo' chip (verify Frog does this) | |
| V41 | theme_panel / Theme button / result | major | Dismiss the clip suggestion chip once the clipboard panel was opened / after it is stale (Gboard shows it only briefly and once), so the toolbar with the palette returns; and make the palette open a theme picker (Gboard opens the … | |
| V42 | theme_panel / Clip chip persistence | major | Expire the recent-clip chip after first use / panel open and after a timeout (Gboard ~ about a minute), and do not re-show it on a new input session | |
| V43 | all / Toolbar strip height and vertical position | major | Make the strip about 6 dp taller (top padding included) so the icon centre lands at y=1580 and row 1 starts at y=1672 | |
| V44 | all (light; dark when no clip chip) / Toolbar strip items | major | Use Gboard's set and order: grid, sticker, GIF, clipboard, settings, palette, then mic in the circle on the right. Space them about 157 px apart (52 dp), with the first centre at x=68. Show sticker and GIF disabled (#9e9ea4) when the field … | |
| V45 | all / Strip right-hand circle button | major | Put mic in the circle instead of clipboard. Use a 34 dp diameter centred at x=1010, y=1580 | |
| V46 | all (dark captures) / Clipboard suggestion chip in strip | major | When the clipboard holds a recent clip, show a clipboard-paste chip between the grid and the mic (rounded rect about 6 dp radius, key-fill colour, ellipsised text) in place of the toolbar icons | |
| V47 | shift / capslock / Letter label font size and face | major | Raise the letter text size about 19% (about 23.5 sp instead of about 19.8 sp) so caps reach 50 px. Use Google Sans or Product Sans (or a close geometric sans such as Google Sans Text) | |
| V48 | capslock / Caps-lock shift key styling | major | Keep the normal function-key fill and ink for caps lock. Show the state only with the filled arrow plus an 8 px bar 8 px below it, the whole icon 64x73 px | |
| V49 | symbols / Digit row labels | major | Use the same larger Google Sans-style face for symbols (cap height about 50 px), so the zero is round and '1' is optically centred | |
| V50 | symbols2 / Row 1 key 9 character | major | Change row-1 key 9 of the second symbols page to '§' | |
| V51 | symbols2 / Row 2 currency order | major | Put '¢' at key 2 and '¥' at key 4. Use a font whose ¢ has a vertical stroke through the C | |
| V52 | symbols2 / Row 3 '?123' key shape | major | Draw the row-3 '?123' on page 2 with the normal 12 px key radius instead of the pill shape used for the bottom-row ?123. Make the label medium weight at about 34 px | |
| V53 | symbols2 / Bottom row keys either side of space | major | On symbols page 2, replace the comma key with '<' and the period key with '>' | |
| V54 | all 6 scenes (light+dark) / Keyboard top edge / top shadow | major | Move the keyboard top up 12 px (strip height, see next row). Draw the elevation shadow above the keyboard edge (about 4 dp, darkest next to the edge, about #e5e4eb in light), not as an inner gradient. Add the faint dark-theme shadow. | |
| V55 | all 6 scenes / Suggestion strip height and vertical centre | major | Make the strip 52 dp tall and centre its content about 21.7 dp from the strip top (65 px), leaving about 30 dp between the item centre and the row-1 key top. | |
| V56 | all 6 scenes / Letter key label font size | major | Raise the letter label text size about 1.22x. If Frog is about 20 sp now, use about 24.5 sp; tune until the 'l' ascender measures 54 px and the 'a' x-height 39 px at 480 dpi. Keep the label vertically centred (Gboard's x-height centre is … | |
| V57 | all 6 scenes / Strip right button | major | Make the circle 102 px (34 dp) and centre it at x=1010. Show the mic glyph (about 14x19 dp) as Gboard does, or keep clipboard but match its size and position. | |
| V58 | typing_partial / Suggestion content | major | While the user is composing, rank only completions that share the typed prefix (or very close corrections) above unrelated words. 'thanks' and 'that' should come before 'to'. | |
| V59 | typing_partial / Middle suggestion emphasis | major | Remove the pill and bold style when the middle suggestion is only a completion (not an autocorrect). Gboard shows plain text with dividers here. Emphasise only by making the autocorrect candidate bold, with no pill. | |
| V60 | typo_helo / Suggestion content (emoji slots, autocorrect bold) | major | Show the autocorrect target ('hello') in bold in the middle slot when a correction will be applied. r4: Gboard 15 shows no emoji for a typo ('helo \| **hello** \| help'), and neither does Frog (C210). | r4 |
| V61 | autocorrect_teh / Strip after 'teh ' (predictions vs toolbar) | major | After an autocorrect plus space, run next-word prediction on the corrected word ('the') and show three predictions, as the nextword scene already does. Show the toolbar only when there is no prediction. | |
| V62 | sentence / Auto-capitalisation after '. ' (message field) | major | Use auto-capitalise from EditorInfo/getCursorCapsMode (TYPE_TEXT_FLAG_CAP_SENTENCES) after '. ' and at the field start. Switch the layout to uppercase labels and draw the filled shift icon. | |
| V63 | sentence / Strip toolbar contents | major | Match Gboard's toolbar set and order (sticker, GIF, clipboard, settings, palette) at a 157 px pitch starting at x=224. Grey out (#9e9ea4) anything Frog does not support. Fix the settings glyph so it has a centre hole. Show a recent-clip … | |
| V64 | emoji_suggest / Emoji suggestion for 'pizza' | major | r4: Gboard 15 shows 'pizza \| 🍕 \| Pizza', one emoji in the centre slot with both dividers at the 3-slot positions, 48 px glyph; Frog matches (C210). | r4 |
| V65 | all (measured on preview_g) / Keyboard top edge | major | Make the IME view 12 px (4 dp) taller: grow the toolbar band so the keyboard top lands at y=1515 | |
| V66 | all (preview_g) / Toolbar band height and icon centre y | major | Set the toolbar height to 156 px (52 dp) and centre the icons 65 px below the keyboard top | |
| V67 | all (preview_g, light) / Toolbar items and slots | major | Use Gboard's 7-slot order and pitch (156 px, first centre at x=69). Put the mic in the right circle and move clipboard to slot 4 | |
| V68 | all (preview_g) / Settings icon shape | major | Use the Material 'settings' gear glyph with the centre cut-out | |
| V69 | all (preview_g) / Letter label font size | major | Raise the letter label text size by about 23% (about 24.5 sp) and keep it vertically centred | |
| V70 | all (preview_g) / Function key glyph sizes | major | Scale the shift, backspace and emoji icons about 1.24x (shift 66 px, backspace 76 px, emoji 60 px) and enlarge the punctuation labels slightly | |
| V71 | preview_g / Key preview popup shape and colour | major | Draw the preview as a 162 px circle in the key-surface colour (#ffffff / #33343a) with an elevation shadow | |
| V72 | preview_g / preview_q / Pressed key under the preview | major | While the preview shows, hide the key fill and draw the label at about 30% contrast (#aeadb4 / #595a60) | |
| V73 | preview_q / Top-row preview placement | major | Render the preview in a PopupWindow or overlay that can extend above the IME bounds, keeping a 160 px offset. Clamp only horizontally | |
| V74 | preview_g, preview_q, accent_e, accent_period, … / Clipboard suggestion chip in the toolbar | major | When fresh clipboard content exists, show a recent-clip chip in the centre of the toolbar and hide the middle icons | |
| V75 | accent_e / accent_period / Keyboard dimming behind the long-press panel | major | Draw a scrim (keyboard background at about 60% alpha) over the keys and toolbar while the more-keys panel is open | |
| V76 | accent_e / Accent panel placement and size | major | Anchor the panel so its bottom edge is about 19 px above the key top. Allow it to extend above the IME, centred on the key | |
| V77 | accent_e / Accent panel fill and corner radius | major | Use the key-surface colour (#ffffff / #33343a) and a radius of about 80 px (27 dp) | |
| V78 | accent_e / Accent set, order and grid | major | Use Gboard's English e alternatives (3 è é ē ê ë). Arrange them in a 3-column grid with the default item centred over the key | |
| V79 | accent_e / Selected-item highlight | major | Draw the highlight as a 120 px circle, use dark-theme text #152e60, and draw the selected glyph about 1.25x larger | |
| V80 | accent_period / Period more-keys content | major | Use Gboard's 16 punctuation items in 8 columns with ',' as the default, centred over the period key | |
| V81 | accent_period / Period panel geometry | major | Use 102 px square cells, an 80 px radius, a white / #33343a fill, and set the panel bottom at key top - 19 px | |
| V82 | space_hold / Long-press space behaviour | major | On long-press of space, show only the pressed state (or the system IME picker as Gboard does). Do not open the languages panel | |
| V83 | emoji / Top-edge shadow above panel | minor | Draw the same 17 px (~6dp) top elevation shadow above the emoji panel as Gboard does, with light #edecf3 to #e3e2e9 and darkest at the panel edge. | |
| V84 | emoji / Back button (header) | minor | Back circle 102 px (34dp) diameter with a 30 px (10dp) left margin. Arrow icon 48 px (16dp) box. | |
| V85 | emoji / Title 'Emoji' | minor | Increase the title font about 1.42x (to roughly 24sp, matching the 145 px advance width) and start it at x=167 (36 px after the back circle). | |
| V86 | emoji / Header search pill | minor | Pill 330x102 px (110x34dp) starting at x=376. Icon 52 px (~17dp) in #44464f / #c5c6d0. Placeholder text about 1.3x larger in #44464f / #c5c6d0. | |
| V87 | emoji / Category tabs (header) | minor | Use filled category icons 46 px (~15dp) in #44464f / #c5c6d0, a 102 px tab pitch and a 102 px selected circle. Start the tab row at cx 786 once the bigger title and search pill push it right. Round 4: the row scrolls only when the selected tab's circle is not wholly in view, so People leaves it unscrolled like Gboard. | r4 |
| V88 | emoji / Selected category pill colours | minor | Use the Gboard tokens: light pill #d9e2ff with icon #2f4578, dark pill #2f4578 with icon #d9e2ff. | |
| V89 | emoji / Section label | minor | Label cap height 28 px (~13sp medium) with letter-spacing ~0.1em, top inset 25 px. Colour #757780 / #8f9099. Use 'RECENTLY USED' as the recents label text. | |
| V90 | emoji / Bottom bar ABC label | minor | ABC at x 30, cap height 34 px, regular/medium weight, colour #44464f / #c5c6d0. | |
| V91 | emoji / Bottom bar backspace and icon colour | minor | Backspace icon 78x64 px at cx 1001. Use #44464f / #c5c6d0 for every bottom-bar icon. | |
| V92 | emoji_search / Search mode layout (Frog only, no Gboard counterpart … | minor | Recapture Gboard in emoji search mode, then match the field, results strip and key geometry. Meanwhile, make the back-button style consistent with the emoji header (#ffffff / #33343a circle). | |
| V93 | emoji_search / Underlying emoji panel (Gboard reference state) | minor | Apply the emoji-scene fixes. All emoji-scene differences also apply to this scene's reference state. | |
| V94 | all, light+dark / Key row vertical geometry | minor | Match Gboard's row tops at 1671/1822/1973/2125 and bottoms at 1791/1942/2094/2249. Use a 30 px gap and key heights of 121/121/122/125 (about 40.3 dp, with a slightly taller bottom row). The bottom row should end at y=2249, 3 px higher than … | |
| V95 | rest_text, rest_message, rest_search (light+dark) / Number hint glyphs on top row | minor | Place hints 11 px (about 3.7 dp) below the key top, right-aligned at about 6-7 px from the key's right edge, using the glyph's own bounds (proportional figures), so that '1' sits flush right. Grow them by about 1 px, to a cap height of …. r4: all ten hints within 1 px of r03, "1" included. | r4 |
| V96 | all, light+dark / Shift icon (unshifted) | minor | Scale the shift glyph to about 68x65 px (about 22.7x21.7 dp), matching Gboard's wide-shouldered outlined arrow. | |
| V97 | all, light+dark / Backspace icon | minor | Enlarge the backspace glyph to about 77x63 px, with an inner x of about 28 px, centred at (990, 2033). r4: 76x60 at y 2007-2066, ink +1.5%, IoU 0.96. | r4 |
| V98 | rest_text, rest_message (light+dark) / Enter/return icon | minor | Widen the enter glyph to about 65 px, with a longer horizontal arm. Centre the horizontal stroke on the key centre. r4: Gboard's r03 arrow is 57x36 with square ends; drawn so (ink -1.9%, IoU 0.94). | r4 |
| V99 | all except rest_password, light+dark / Emoji key icon | minor | Enlarge the emoji key glyph to 60x60 px (20 dp) with round 9 px eyes. | |
| V100 | rest_search (light+dark) / Search action key icon | minor | Enlarge the search glyph to about 65 px (about 22 dp) and centre it on the key. r4: Gboard's r03 search is 52x52; drawn so (ink -0.2%, IoU 0.95). | r4 |
| V101 | rest_email, rest_url / Keyboard top edge and shadow | minor | Move the keyboard top up 12px (4dp) by trimming the strip height. Replace the inner top gradient with an outer shadow of about 12px (4dp) that fades upward above the keyboard (light #e5e4eb to the background; dark about #1d1e23). | |
| V102 | rest_email, rest_url / Letter row vertical geometry | minor | Use key heights of 121px with 30px gaps for rows 1-3 and 125px for the bottom row. Start row 1 at keyboard top+156. Bottom row: y=2125-2249. | |
| V103 | rest_email, rest_url / Number hint glyphs on top row | minor | Make the hints about 10% larger and move them about 3px up and 5px right, to roughly 4dp from the top and 2-3dp from the right edge. r4: same hint code as rest_text, within 1 px. | r4 |
| V104 | rest_email / '@' and '?123' and '.' labels | minor | Match the '@' glyph metrics (font and baseline). Raise '@' and '?123' so they sit about 2-3px above the key centre, as Gboard's do. r4: @ within 1 px (it sat 2 px right), ?123 exact (86x33). | r4 |
| V105 | all (keyboard frame) / Top-edge shadow | minor | Draw the top elevation shadow above the keyboard bounds (about 10 px, ending at #e5e4eb at the edge in light, #1d1e23 in dark) and remove the inner darker band | |
| V106 | clip_strip / clipboard / theme_panel (keyboard) / Key row geometry (y) | minor | Use key body height 117 px (39 dp) for letter rows and 121 for bottom row, row pitch 151 px, row1 top at keyboard_top+156 | |
| V107 | clip_strip (keyboard) / Number hint glyphs | minor | Move hint glyph 5 px right (7 px inset from right) and 2 px up (11 px from top), size 23 px tall | |
| V108 | clip_strip (keyboard) / Shift icon | minor | Scale shift glyph up ~25% to 68x65 px | |
| V109 | clip_strip (keyboard) / Backspace icon | minor | Scale backspace glyph to 78x64 px | |
| V110 | clip_strip (keyboard) / Emoji key icon | minor | Scale emoji glyph to 60x60 px centred on key | |
| V111 | clip_strip (keyboard) / Enter icon | minor | Widen enter arrow to 65 px (longer horizontal arm) at same height | |
| V112 | clip_strip / Clip chip text | minor | Cap chip width and ellipsize text at ~253 px; start text 22 px after icon (x 431 relative to chip x 345) | |
| V113 | clip_strip / Clip chip icon | minor | Use outline clipboard glyph 46x51 px in on-surface colour (#1a1b20/#e2e2e9), and a link variant for URLs | |
| V114 | clip_strip / clipboard / Grid (menu) icon in strip | minor | Done: in every bar state except a password field's number row (Gboard draws no side buttons there either, checked against rest_password) the ⊞ sits on Gboard's 102 px accent disc (Enter colour, x 18-119, 96 px one-handed), drawn as four outlined squares in the on-accent colour, 48 px, centre (68.5, 1580.5). Pressed, the disc blends 12% toward the ink. Panel headers keep the key-coloured back circle there. | r4 |
| V115 | clip_strip / Strip vertical centre | minor | Centre strip contents 66 px below the keyboard top (after fixing top at 1515 -> y 1581) | |
| V116 | menu / Scrollbar | minor | Show a thin scrollbar on the scrollable menu content | |
| V117 | menu / Bottom action bar | minor | Remove the ABC/Switch keyboard bar from the menu (Gboard returns via the back circle) | |
| V118 | menu / Settings gear glyph | minor | Done: a six-tooth cog with its centre hole, 48x50 px like Gboard's. The Mac page header draws it on a key-coloured circle like the clipboard header's pencil. The Resize tile is Frog's own rounded frame with L marks in two opposite corners, in the toolbar stroke weight: 60x50 px (Gboard 60-62 x 50). | r4 |
| V119 | clipboard / Clipboard panel (Frog only, no Gboard reference captured) | minor | Re-capture Gboard's clipboard panel and match: Gboard uses a header row with back/clipboard toggle and edit icons, 2-column tiles, no ABC/Clear/Manage bottom bar; '0 min. ago' timestamp is not shown on Gboard tiles | |
| V120 | clipboard / Keyboard top / strip under panel | minor | Same fix as keyboard top (1515) | |
| V121 | all (shift, capslock, symbols, symbols2) / Keyboard top edge and shadow | minor | Make the keyboard 12 px (4 dp) taller so the top sits at y=1515. Replace the inner top shadow with an outer 4 dp shadow above the edge (light max #e5e4eb, dark max about #1d1e23) | |
| V122 | all / Strip apps-grid icon | minor | Done with V114: a 48 px outlined grid on the 34 dp accent disc. | r4 |
| V123 | all / Strip icon glyph shapes | minor | Done: Frog's own clipboard (outlined board, clasp, three square-ended lines), six-tooth gear with its hole and palette, at Gboard's sizes (48x56, 48x50, 50x50 px; ink within 2% on rest_text). | r4 |
| V124 | all / Key row vertical geometry | minor | Once the strip is the right height, make letter keys about 40 dp tall (119-122 px) with 10-11 dp gaps, so the rows centre at 1731, 1882, 2033, 2187 | |
| V125 | shift / capslock / Number hint glyphs on top row | minor | Reduce the hint text size about 18% (to cap height 18 px) and place it 10 px from the top and 7 px from the right edge (right-aligned glyph bounds). r4: within 1 px of r03 on shift and caps lock. | r4 |
| V126 | shift / Shift icon (one-shot shifted) | minor | Scale the shift icon up about 20% (to about 21x19 dp) | |
| V127 | all / Backspace icon | minor | Scale the backspace icon to about 25x21 dp (76x62 px) and centre it about 3 px further left. r4: 76x60, ink +1.5%. | r4 |
| V128 | all / Enter icon shape | minor | Use Gboard's wider return glyph, about 65x42 px, with a long shaft and a short right stub. r4: 57x36 with square ends, as r03 measures it. | r4 |
| V129 | shift / capslock / Emoji key icon | minor | Scale the emoji icon to 60 px (20 dp) | |
| V130 | symbols / Symbol glyph sizes, row 2 and row 3 | minor | Apply the same font-size increase and face change as for letters | |
| V131 | symbols / Vertical placement of _ + * | minor | Lay symbols out on a shared font baseline the way Gboard does (do not centre each glyph's bounds), and use the Google Sans metrics | |
| V132 | symbols / =\< key label | minor | Draw the more-symbols label larger (about 37 px tall) and at medium weight | |
| V133 | symbols / symbols2 / 1234 (numpad) key label | minor | Make the 12/34 label bold and about 30% larger (69 px total height) | |
| V134 | symbols2 / © and ® glyphs | minor | Use a font or rendering that keeps © and ® superscript-sized, about 34 px and top-aligned with the cap height | |
| V135 | symbols2 / Check mark glyph | minor | Use U+2713 in a font with a light stroke (Google Sans or Noto Sans Symbols) and make it 63 px wide | |
| V136 | symbols2 / Other glyph sizes and positions (row 1 and row 3) | minor | Same font-size and face change, with baseline-based placement | |
| V137 | all 6 scenes / Key rows: y and heights | minor | Use key heights of about 121 px for rows 1-3 and 125 px for row 4 (40.3/41.7 dp), with 30 px (10 dp) gaps. The row-4 bottom should land at y=2249 and row 1 should start at 1671. | |
| V138 | all 6 scenes / Number hint digits (row 1) | minor | Move the hints up 2 px (top inset 11 px) and right (right inset about 6-7 px). Use the Gboard/Google Sans style digit face (wider round 0) or a medium weight, at about 23-24 px glyph height. r4: within 1 px of r03. | r4 |
| V139 | all 6 scenes / Shift icon | minor | Draw the shift icon about 1.25x larger (about 22-23 dp) with a heavier stroke. | |
| V140 | all 6 scenes / Backspace icon | minor | Scale the backspace icon about 1.28x (about 26x21 dp) and centre it. r4: 76x60, ink +1.5%. | r4 |
| V141 | all 6 scenes / Enter icon shape and size | minor | Use the keyboard_return glyph and widen it to about 65x42 px (about 22x14 dp). r4: 57x36 with square ends, as r03 measures it. | r4 |
| V142 | all 6 scenes / Emoji key icon | minor | Make the emoji key smiley about 20 dp (60 px). | |
| V143 | all 6 scenes / Strip left grid (menu) icon | minor | Done with V114 (accent disc and outlined grid). | r4 |
| V144 | all 6 scenes / Suggestion text size and slot centres | minor | Make the strip text about 7% larger. Lay the slots out between the grid icon and the mic like Gboard (dividers at x=391 and 684), so the outer slot centres land at 259 and 813. | |
| V145 | nextword / Prediction content after 'how are ' | minor | Use bigram/trigram context ('how are') for predictions. 'you' and 'things' should rank high; Frog's list looks like unigram-after-'are'. Put the best prediction in the middle slot ('you'). | |
| V146 | all (preview_g) / Top-edge shadow | minor | Remove the inner top gradient. If a shadow is kept, draw it above the edge (about 12 px), fading upward | |
| V147 | all (preview_g) / Toolbar icon size | minor | Done: clipboard 47x55 px (Gboard 48x56), gear 49x51 (48x50), palette 51x51 (50x50), centres unchanged. The one-handed and text-editing tools keep their 55 px, where Gboard's sticker is 56. | r4 |
| V148 | all (preview_g) / Right circular toolbar button | minor | Use diameter 102 px (34 dp), centre x=1010, and show the mic glyph | |
| V149 | all (preview_g) / Key row y-centres and heights | minor | After the toolbar fix, start row 1 at 1671 and end row 4 at 2249: keys about 121 px with 30 px gaps | |
| V150 | all (preview_g) / Enter icon shape | minor | Use a wider return arrow (64x40 px), or widen the path's shaft. r4: 57x36 with square ends, as r03 measures it. | r4 |
| V151 | preview_g / Preview glyph | minor | Use the key label colour (#1a1b20 / #e2e2e9) and about 63 px glyph height | |
| V152 | preview_q / More-keys indicator dots | minor | For keys with long-press alternatives, draw 3 dots (about 6 px each, 29 px total width) about 10 px below the preview glyph | |
| V153 | preview_q / Preview glyph for q | minor | Same as preview_g: use the label colour and centre the glyph in the circle | |
| V154 | accent_e / Accent cell pitch | minor | Use square 120 px (40 dp) cells | |
| V155 | accent_e / Accent glyph colour and size | minor | Use the key label colours #1a1b20 / #e2e2e9 | |
| V156 | accent_period / Period highlight | minor | Use a circle centred on the key's x position | |
| V157 | accent_period / Pressed period key | minor | Use the same hidden-key, faded-label treatment as the preview | |
| V158 | accent_period / Symbol glyphs in the panel | minor | Use the label colours and the Gboard glyph size (about 43 px cap height) | |
| V159 | space_hold / Pressed key fill colour | minor | Use #e2e2e9 for the light-theme pressed fill | |
| V160 | emoji / Header row vertical placement | nit | Header pills 102 px (34dp) tall with a 15 px top inset and a 16 px gap to the grid. | |
| V161 | emoji / Grid scrollbar thumb | nit | Thumb colour #959595 in light and #68696b in dark. | |
| V162 | emoji / Bottom bar vertical position | nit | Bottom bar starts at y 2134 with its centre at y 2200. | |
| V163 | all, light+dark / Key horizontal geometry | nit | Use 13 px side margins and Gboard's rounding (92/93 px alternating). Edges then land within 1 px of Gboard: right edges at 1066 not 1067, and space starting at 385 not 387. | |
| V164 | all, light+dark / Key corner radius and colours | nit | No colour change is needed. Optionally lower the corner radius by 1 px, to about 13 px (4.33 dp). | |
| V165 | all, light+dark / ?123 label, comma, period | nit | Increase the ?123 text by about 5% and make the period dot about 7-8 px. r4: ?123 exact (86x33 light, 90x34 dark); period 8x7 vs 8x8, ink +4.7%. | r4 |
| V166 | rest_password (light+dark) / Bottom row layout (no emoji key) | nit | Enlarge the done/check glyph to about 58x42 px and move it up about 4 px so that it is centred on the key. r4: Gboard's r03 done check is 53x40; drawn so (ink +0.7%, IoU 0.97). | r4 |
| V167 | all, light+dark / System nav row (collapse chevron / globe) | nit | No change needed. | |
| V168 | rest_email, rest_url / Letter key horizontal geometry | nit | Use a 13px side inset and 92.5px key pitch slots so key edges match within 1px. | |
| V169 | rest_email, rest_url / Key corner radius and colours | nit | No change needed. | |
| V170 | rest_url / Bottom row '/' key | nit | No change beyond the shared geometry fixes. | |
| V171 | rest_email, rest_url, rest_number, rest_phone / Nav row (collapse chevron and globe) | nit | No change needed. | |
| V172 | clip_strip (keyboard) / Key x geometry and corner radius | nit | Shift Frog keys 1 px right/narrower at the outer edges (row1 13..1066) and space bar 385-798; otherwise matches | |
| V173 | clip_strip (keyboard) / ?123 label | nit | Increase ?123 font ~5% and align to pill centre -2 px | |
| V174 | clip_strip / all / Nav row (collapse chevron, globe) | nit | None | |
| V175 | clip_strip / all / Key and background colours | nit | None | |
| V176 | menu / Drag tooltip | nit | None needed (transient onboarding); optional if a customizable menu is added | |
| V177 | theme_panel / Keyboard geometry in this scene | nit | See clip_strip rows | |
| V178 | all / Key horizontal geometry | nit | Shrink keys by 1 px, or apply the 1 px rounding the same way Gboard does | |
| V179 | all / ?123 / ABC label on bottom-left pill | nit | Increase the label size about 9% and use the Google Sans face. r4: ?123 / ABC exact boxes on the accent key. | r4 |
| V180 | all 6 scenes / Key horizontal geometry and corner radii | nit | Keys from the middle to the right sit 1 px further right. Round the key x positions to Gboard's 106.67 px pitch starting at x=13 (left inset 13 px, right inset 13 px). | |
| V181 | all 6 scenes / ?123 label, comma and period glyphs | nit | Make '?123' about 4% larger. Make the comma and period a little larger and 3 px lower (y offset 78 from the key top). r4: ?123 exact; comma and period within 1 px. | r4 |
| V182 | typo_helo, nextword, emoji_suggest (and others … / Suggestion dividers | nit | Make the dividers 3 px (1 dp) wide, centred on y=1580, at x=391 and 684. | |
| V183 | all (preview_g) / Horizontal key geometry | nit | Move the side inset 1 px inward (13 px) to match exactly | |
| V184 | all (preview_g) / Number hint glyphs | nit | Use the same (wider) digit font as the labels and a 7 px right / 12 px top inset | |
| V185 | preview_g / Preview vertical offset | nit | Place the popup centre at key cy - 160 px | |
| V186 | accent_e / Long-pressed e key | nit | Resolved by placing the panel above row 1 and applying the pressed-key treatment | |
| V187 | space_hold / Frog languages panel clipping | nit | Make the chip area scroll with a fade, or fit its height to the content | |

## Popups and press motion (round 4, measured on r03)

Captures are 1080 px wide at 480 dpi (3 px per dp); recordings were read frame by frame.

| Item | Gboard 15.1 (r03) | Frog now | Where |
|---|---|---|---|
| Long-press panel shadow | Two soft layers: 188 right under the bottom edge on the 238 strip, 221 at +18 px, gone by about +33 px; 210 just beside the sides; 227 just above the top. Dark: 25 on 30 under the edge | Two `setShadowLayer` layers fitted to every pixel around both panels in both themes: key 1.83 dp blur, 0.7 dp drop, alpha 24; ambient 5.2 dp blur, 5.3 dp drop, alpha 39. Within ±6 of the samples except one corner pixel (the real shadow leans left, lit from the screen centre) | `OverlayStyle`, `KeyOverlay.drawChoices` |
| Selection colours | #B0C6FF circle in both themes; the default "3" in #001945, still shown (navy) after sliding to "é"; the newly selected "é" in the panel ink | Circle `theme.enterKey`, default cell `theme.onEnterKey`, every other cell `theme.ink`, exactly so on Gboard's own scheme (Clean, Dynamic Color, faint dark pairing included). Other palettes keep those roles only where they read at 3:1 and otherwise take the other ink, so a white Enter ink never vanishes on a white panel (Default, Paper, Mist, Cloud, My themes) | `OverlayStyle.cellInk`, `OverlayStyle.choiceInks` |
| Dimming behind the panel | None (only the pressed key's label fades) | Still dimmed: `OverlayStyle.DIM_BEHIND` stays true until the popups 8 criterion ("keyboard dimmed behind it") is amended | `OverlayStyle.DIM_BEHIND` |
| Panel pop-in | 0.43, 0.62, 0.96, 1.0 of full size in the frames 0, 34, 55, 77 ms after its first; translucent at first | 55 ms ease-out from 0.4 (Frog's frames after the first reach the screen about 20 ms behind their clock, so the curve runs that much ahead: display latency, the second frame drawn one vsync after the first but shown 33 ms after it, which Gboard's frames go through too) | `MoreKeysStyle.POP_IN_*` |
| Closing after a choice | é typed on the lift; the key's label is back at once; the panel stays 44 ms while the strip updates under it | Typed in the same up event, then the panel lingers 40 ms, owning no touches; a shortcut choice (emoji, one-handed, settings) and lifting off the panel close it at once | `OverlayStyle.CLOSE_LINGER_MS`, `TouchOutput.closeMoreKeysAfterChoice` |
| Panel glyphs | Accent glyphs 2 px and punctuation 1 px higher than Frog's cap-centred rule; sizes already within 1 px ("'" 13 px, "?" 42 px, "&" 43 px) | 0.5 dp higher | `OverlayStyle.CHOICE_GLYPH_DY_DP` |
| Preview glyph of letters without dots | "g" at 1691-1753 and "h" at 1689-1751: both centred by ink in a bubble centred at 1722.5; letters with dots ("e", "q") keep the baseline rule | Lower-case letters without choices and with a descender ("g", "j") are centred by their ink (0.5 dp above the bubble centre); "g" moves up 16 px. Every other letter keeps the shared baseline: "h" already matches, and no capture shows Gboard lifting x-height letters (m, x, z, v) | `OverlayStyle.previewBaseline` |
| Press fade on release | Space pressed only in the frames it is touched, at rest in the next; a tapped Delete never tints | No fade (`PreviewTiming.PRESS_FADE_MS` = 0) | `PreviewTiming.pressAmount` |
| Preview linger | Per tap, first frame to last frame showing the bubble: "e" 93, 75, 89, 82 ms; four bubbles at once at 2.516 s ("e", "h", "l", "o") | Unchanged: "e" 91, 93, 69, 88 ms with `LINGER_MS` 100 and four bubbles. A shorter linger would end Frog's bubbles about two frames before Gboard's; `PreviewTimingTest` replays the r03 "e" taps and the four-bubble frame | `PreviewTiming.LINGER_MS` |
