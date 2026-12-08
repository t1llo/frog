# Frog Companion for Android

Frog Companion is the Android side of Frog's **Phone** feature. It keeps one Android phone and Frog on your Mac in sync:

- What you copy on the Mac lands on the phone's clipboard. Files are saved to Downloads.
- What you copy on the phone lands on the Mac's clipboard on its own while **Frog Keyboard** is your keyboard, including codes you tap in an authenticator app.
- Shared text, photos and files go to the Mac from the share sheet; the notification, a Quick Settings tile and the launcher shortcut send the clipboard with one tap.
- The history keeps recent clips in both directions; tap one to copy it again.

### Frog Keyboard

Android 10+ lets only the app on screen and the keyboard in use read the clipboard. So Frog Companion includes a full keyboard, and while it is the keyboard in use it sees every copy, in every app, and sends it to the Mac. Nothing flashes on screen and no accessibility access is needed.

- Typing: English (QWERTY), German (QWERTZ, Swiss German, and QWERTZ with dedicated ä/ö/ü keys), French (AZERTY), Spanish (with ñ), Italian, Portuguese, and Dutch layouts; digits and accents on long-press, two symbol pages, number pad for number and phone fields, `@` and `/` keys in email and URL fields, an Enter key that follows the field (Search, Send, Next, Done), two-thumb rollover, slide on the space bar to move the cursor, swipe left or hold delete to delete words, double-tap Shift for caps lock, optional number row. Tap the globe key to switch between enabled languages (Settings → Frog Keyboard → Languages).
- Glide typing: slide through the letters of a word without lifting your finger, as on Gboard. A trail follows your finger, the best guesses show live in the strip, and the word goes in when you lift, with a space before the next glided or typed word but not before punctuation (which keeps the space for the word after it: "hello, world"). Tap a guess in the strip to swap the word, or press delete once to remove it. Shift and caps lock carry over; it is off in password, number and phone fields. The decoder is Frog's own (SHARK2-style shape and location matching over the bundled dictionaries, a short list of everyday word forms, and words you type often) and runs on the phone. Settings → Frog Keyboard → Glide typing turns it, or its trail, off.
- Suggestions, auto-correction and next-word predictions work offline from bundled dictionaries (about 100,000 words per language, with word pairs and triples) plus the words and word pairs you type, which stay on the phone. The strip shows what you typed on the left, the best word in the middle (bold when Space will put it in) and another word or up to two emoji on the right. Delete right after an auto-correction to undo it; tap the word you typed to keep it from then on; touch and hold a suggestion to remove it. Nothing is learned in password fields or incognito tabs.
- Toolbar, as on Gboard: the grid button on the left opens all features (hold and drag a tile onto the top row to customise it); the tools in between are one-handed mode, text editing, clipboard, settings and theme by default; the round button on the right is your Mac, and turns green while it is connected. While you type, the toolbar gives way to suggestions.
- Text editing panel (arrows, select, Home/End, select all, copy, paste, delete), one-handed mode (switch side, back to full width, resize) and resize mode (drag the handle to make the keys taller or shorter; it is remembered).
- Clipboard history: the strip shows the newest clip, from the Mac or copied here, for a minute (three for Mac clips; one tap pastes it, then offers Undo). The clipboard button opens a two-column clipboard history with pinned clips, recent clips from both the phone and your paired Mac, an on/off switch, an edit mode to pin, delete or select several, and clear recent — working on-device even when unpaired. As on Gboard, unpinned clips copied on the phone leave the history after an hour; Mac clips follow the Mac's history, and pinned clips stay.
- Password managers (Bitwarden, 1Password, Google Password Manager) show their logins as chips in the strip on Android 11+, as on Gboard. The chips are drawn by the password manager, so the keyboard never sees the passwords.
- The emoji key opens Gboard's emoji panel: recently used emoji, every Unicode 18.0 emoji the phone's font can draw in nine categories, skin tones and genders on long-press (the last choice sticks, and Settings has a default skin tone), search by name or keyword in all seven keyboard languages, and a :-) tab with emoticons and kaomoji. Backspace deletes a whole emoji, flags and family emoji included. Emoji are drawn by the phone's own emoji font, as they are in the app you type into; Apple's emoji artwork is Apple's and can't ship in an Android app. GIFs, stickers and Emoji Kitchen are left out: they need Google's content service.
- Clips an app marks sensitive (password managers) stay on the phone, except short numeric one-time codes.
- Long-press the space bar to pick a language, open Language settings or switch keyboards. With one language the globe key switches to the next keyboard, as on Gboard. Settings → Frog Keyboard has its switches.
- All toolbar and panel icons are drawn in code for Frog; no third-party icons, fonts or images are bundled.

Turn it on from the card in the app: **Turn on Frog Keyboard** (Android's keyboard list), then **Switch to Frog Keyboard**. Not there yet: voice typing.

Once paired, the app reconnects on its own: it tries the Mac's last addresses, then Bonjour, then Bluetooth LE, retries at most every 15 seconds, and connects within moments when Wi-Fi comes back or the Mac's Bonjour service appears.

It connects over Wi-Fi when the phone and Mac share a network, and over Bluetooth LE when they don't. Everything is end-to-end encrypted with a key made during pairing. There is no server and no account.

The wire format is specified in [docs/companion-protocol.md](../../docs/companion-protocol.md). The Mac and Android implementations check the same test vector.

## Pairing

1. Open Frog on your Mac, then **Settings → Phone → Pair a phone**.
2. Open Frog Companion on the phone and scan the QR code.

## Building

Requirements: JDK 17 or later and the Android SDK (compile SDK 37). Point the build at them with environment variables or a `local.properties` file (`sdk.dir=...`, never committed):

```sh
export JAVA_HOME=/path/to/jdk
export ANDROID_HOME=/path/to/android/sdk

./gradlew :app:assembleDebug :app:testDebugUnitTest
```

The debug APK is written to `app/build/outputs/apk/debug/app-debug.apk`. Install it on a phone with USB debugging on:

```sh
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

### Release builds

```sh
./gradlew :app:bundleRelease   # app/build/outputs/bundle/release/app-release.aab
./gradlew :app:assembleRelease # app/build/outputs/apk/release/
```

Release builds are minified with R8. They are signed when signing values are available, from a `keystore.properties` file next to `settings.gradle.kts`:

```properties
storeFile=/path/to/upload-keystore.jks
storePassword=...
keyAlias=...
keyPassword=...
```

or from the environment: `FROG_COMPANION_KEYSTORE`, `FROG_COMPANION_KEYSTORE_PASSWORD`, `FROG_COMPANION_KEY_ALIAS`, `FROG_COMPANION_KEY_PASSWORD`. Without them the release build is left unsigned. `keystore.properties`, `*.jks` and `*.keystore` are ignored by Git; keep keys out of this repository.

### Dictionaries

`app/src/main/assets/dict/<lang>.dict` are generated, not edited by hand. `tools/build_dictionaries.py` (Python 3, standard library only) downloads its inputs into a cache directory when they are missing, checks their hashes and rebuilds the files reproducibly:

```sh
python3 tools/build_dictionaries.py --cache /tmp/frog-dict-cache   # all languages; --langs en,de for some
```

They contain data from the [AOSP LatinIME word lists](https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/dictionaries/) (Apache License 2.0, © The Android Open Source Project), word counts from [Tatoeba](https://tatoeba.org) sentences ([CC BY 2.0 FR](https://creativecommons.org/licenses/by/2.0/fr/)), English next-word counts from the user turns of [Taskmaster-1/2/3](https://github.com/google-research-datasets/Taskmaster) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), Google LLC) and [MultiWOZ 2.2](https://github.com/budzianowski/multiwoz) (MIT, © 2019 Paweł Budzianowski) and Unicode CLDR emoji annotations and emoji-test.txt (Unicode License v3, © Unicode, Inc.). `assets/dict/NOTICE.txt` ships the attributions and licence texts in the app; `assets/dict/SOURCES.json` lists the exact inputs.

Every input is pinned by SHA-256. Tatoeba only serves its latest weekly export, so rebuilding the shipped files byte for byte needs the cached exports they were built from; `--new-corpus` accepts a newer export and records its hashes (update `TATOEBA_SHA256` in the same commit). Offensive words stay in the files so they are never "corrected" away, but they are flagged and never suggested or predicted: the AOSP `offensive` and `possibly_offensive` marks plus the script's curated per-language block and allow lists.

## Layout

```
app/src/main/java/xyz/beffa/frog/companion/
  protocol/   handshake, HKDF keys, AES-GCM frames, messages, pairing QR
  transport/  TCP, Bluetooth LE GATT pipe, NSD discovery, the session
  service/    foreground service, connection controller, notifications
  clipboard/  reading and writing the clipboard, share target, tile, sender activity
  keyboard/   Frog Keyboard: input method service, key view, strip, clip panel, text rules, clip sync
  data/       pairing store (secret wrapped by an Android Keystore key), history
  ui/         Compose screens and Frog's design tokens (Theme.kt)
app/src/test/ protocol tests, including the cross-platform vector
```

The application ID is `com.tillo.frogcompanion`; the Kotlin package is `xyz.beffa.frog.companion`.

## Third-party assets

- **Google Sans Flex** (`app/src/main/res/font/google_sans_flex_regular.ttf`, `google_sans_flex_medium.ttf`, and the modified **Frog Key Sans** in `key_label_regular.ttf`, `key_label_medium.ttf`), the key label font of Frog Keyboard. Copyright 2015 The Google Sans Flex Authors, licensed under the SIL Open Font License 1.1 (no Reserved Font Name). The bundled files are static instances of the variable font from [google/fonts](https://github.com/google/fonts/tree/main/ofl/googlesansflex) (regular wght 380 / wdth 86 and medium wght 485 / wdth 100, optical size 15, ROND 0, built by `tools/key_font/instance_key_font.py`), subset to Latin, punctuation, currency and math characters. Frog Key Sans takes some glyphs from other locations of the same variable font, scaled or raised to match Gboard's key labels (listed in `tools/key_font/README.md`); it is a Modified Version under the same licence. Full licence: `app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`. When the device ships Google Sans Text, the keyboard uses that instead.
- **Frog Strip Sans** (`app/src/main/res/font/strip_chip.ttf`, `strip_word.ttf`), the suggestion strip's clip chip label and suggestion words: plain static instances of the same Google Sans Flex variable font (chip wght 450 / wdth 86, words wght 344 / wdth 85, optical size 15, ROND 0, built by `tools/strip_font/instance_strip_font.py`, see `tools/strip_font/README.md`), subset like the key fonts and renamed. Copyright 2015 The Google Sans Flex Authors, SIL Open Font License 1.1 (no Reserved Font Name); Modified Versions under the same licence. Full licence: `app/src/main/assets/licenses/GoogleSansFlex-OFL.txt`. When the device ships Google Sans Text, the strip uses that instead.

## Third-party code

- **AOSP LatinIME** (Copyright (C) 2011 The Android Open Source Project, Apache License 2.0): the column placement of Frog Keyboard's long-press panel (`keyboard/MoreKeysPanel.kt`) is derived from LatinIME's `MoreKeysKeyboard.java`, and the US English long-press letters (`keyboard/Layouts.kt`) follow the English entries of its `KeyboardTextsTable.java`. The notice and the license text ship in the app as `app/src/main/assets/licenses/aosp-latinime.txt`.

## Third-party data

The emoji data in `app/src/main/assets/emoji/` is generated by `tools/gen_emoji.py` (run it again to move to a newer Unicode or CLDR release). It bundles no images or fonts. Full notices are in `app/src/main/assets/emoji/NOTICE.txt`:

- Unicode emoji-test.txt 18.0 and Unicode CLDR 49 annotations (emoji names and search keywords in en, de, fr, es, it, pt, nl): Copyright © Unicode, Inc., Unicode License v3.
- AndroidX emoji2-emojipicker category lists (emoji order and skin-tone/gender grouping): Copyright The Android Open Source Project, Apache License 2.0.
