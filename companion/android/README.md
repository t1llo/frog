# Frog Companion for Android

Frog Companion is the Android side of Frog's **Phone** feature. It keeps one Android phone and Frog on your Mac in sync:

- What you copy on the Mac lands on the phone's clipboard. Files are saved to Downloads.
- What you copy on the phone lands on the Mac's clipboard on its own while **Frog Keyboard** is your keyboard, including codes you tap in an authenticator app.
- Shared text, photos and files go to the Mac from the share sheet; the notification, a Quick Settings tile and the launcher shortcut send the clipboard with one tap.
- The history keeps recent clips in both directions; tap one to copy it again.

### Frog Keyboard

Android 10+ lets only the app on screen and the keyboard in use read the clipboard. So Frog Companion includes a full keyboard, and while it is the keyboard in use it sees every copy, in every app, and sends it to the Mac. Nothing flashes on screen and no accessibility access is needed.

- Typing: English (QWERTY), German (QWERTZ, Swiss German, and QWERTZ with dedicated ä/ö/ü keys), French (AZERTY), Spanish (with ñ), Italian, Portuguese, and Dutch layouts; digits and accents on long-press, two symbol pages, number pad for number and phone fields, `@` and `/` keys in email and URL fields, an Enter key that follows the field (Search, Send, Next, Done), two-thumb rollover, slide on the space bar to move the cursor, swipe left or hold delete to delete words, double-tap Shift for caps lock, optional number row. Tap the globe key to switch between enabled languages (Settings → Frog Keyboard → Languages).
- Suggestions and auto-correction come from Android's spell checker (the active keyboard language) plus words you type often, which stay on the phone. Delete right after an auto-correction to undo it; tap the word you typed in the strip to keep it from then on.
- Clipboard history: the strip shows the newest clip, from the Mac or copied here, for a few minutes (one tap pastes it). The clipboard button opens a two-column clipboard history with pinned clips, recent clips from both the phone and your paired Mac, one-tap pin/unpin, delete, and clear recent — working on-device even when unpaired.
- Password managers (Bitwarden, 1Password, Google Password Manager) show their logins as chips in the strip on Android 11+, as on Gboard. The chips are drawn by the password manager, so the keyboard never sees the passwords.
- The emoji key opens Gboard's emoji panel: recently used emoji, every Unicode 18.0 emoji the phone's font can draw in nine categories, skin tones and genders on long-press (the last choice sticks, and Settings has a default skin tone), search by name or keyword in all seven keyboard languages, and a :-) tab with emoticons and kaomoji. Backspace deletes a whole emoji, flags and family emoji included. Emoji are drawn by the phone's own emoji font, as they are in the app you type into; Apple's emoji artwork is Apple's and can't ship in an Android app. GIFs, stickers and Emoji Kitchen are left out: they need Google's content service.
- Clips an app marks sensitive (password managers) stay on the phone, except short numeric one-time codes.
- Long-press the space bar to switch keyboards. Settings → Frog Keyboard has its switches.

Turn it on from the card in the app: **Turn on Frog Keyboard** (Android's keyboard list), then **Switch to Frog Keyboard**. Not there yet: swipe typing, voice typing, and next-word prediction.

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

## Third-party data

The emoji data in `app/src/main/assets/emoji/` is generated by `tools/gen_emoji.py` (run it again to move to a newer Unicode or CLDR release). It bundles no images or fonts. Full notices are in `app/src/main/assets/emoji/NOTICE.txt`:

- Unicode emoji-test.txt 18.0 and Unicode CLDR 49 annotations (emoji names and search keywords in en, de, fr, es, it, pt, nl): Copyright © Unicode, Inc., Unicode License v3.
- AndroidX emoji2-emojipicker category lists (emoji order and skin-tone/gender grouping): Copyright The Android Open Source Project, Apache License 2.0.
