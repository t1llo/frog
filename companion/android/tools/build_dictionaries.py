#!/usr/bin/env python3
"""Builds Frog Keyboard's dictionary assets: app/src/main/assets/dict/<lang>.dict.

usage: build_dictionaries.py [--cache DIR] [--out DIR] [--langs en,de,...] [--words 100000] [--new-corpus]

One binary file per language holds everything the on-device predictor needs:
  * the top ~100k words with a unigram log-probability, their casing and an "offensive" flag,
  * forced corrections ("im" -> "I'm") from the AOSP English whitelist and CURATED_CONTRACTIONS,
  * bigram and trigram next-word continuations plus sentence-start predictions (English also 4-grams,
    estimated with interpolated Kneser-Ney, see build_ngrams_kn),
  * keyword -> emoji suggestions.

Sources (downloaded into --cache when missing; every input is pinned by SHA-256):
  * AOSP LatinIME word lists, Apache License 2.0
    https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/<AOSP_COMMIT>/dictionaries/
  * Tatoeba sentences, CC BY 2.0 FR, https://tatoeba.org. Tatoeba serves only its latest weekly export, so
    a byte-identical rebuild needs the cached exports the shipped files were built from (keep --cache).
    --new-corpus accepts a newer export instead; its hashes are then recorded in SOURCES.json and should
    replace TATOEBA_SHA256 below in the same commit as the rebuilt dictionaries.
  * English only: the user turns of two task-oriented dialog corpora, for conversational next words
    (n-grams only; the unigram costs still come from AOSP and Tatoeba), pinned by commit and SHA-256:
    Taskmaster-1/2/3 by Google LLC, CC BY 4.0, https://github.com/google-research-datasets/Taskmaster
    MultiWOZ 2.2, MIT License, https://github.com/budzianowski/multiwoz
  * Unicode CLDR emoji annotations (cldr-json) and emoji-test.txt, Unicode License v3
  * lists written for Frog, MIT like the rest of Frog: keyword and phrase -> emoji and chat words (CURATED_*
    below), how common emoji are in messages (EMOJI_POPULAR) and everyday text messages (tools/phrases_<lang>.tsv)

Only the Python standard library is used. The output is byte-for-byte deterministic for the same inputs.
assets/dict/NOTICE.txt carries the attributions and licence texts for the shipped files; keep it with them.

File format (all integers big-endian; varint = unsigned LEB128):
  "FDIC" u8 version   (1, or 2 for the Kneser-Ney n-gram tables marked v2 below)
  u8 len + ASCII language code
  u16 K, K x u16      key alphabet (lower-case chars; a key char is stored as its index + 1)
  u32 N               words, sorted by lower-case key, then by display form
  N x (u8 shared-prefix, u8 suffix-length, suffix codes)       front-coded keys
  N x u8              cost = round(-ln P(word) * 12), clamped to 255
  N x u8              flags: bits 0-1 case (0 = key, 1 = Capitalised, 2 = UPPER, 3 = explicit), bit 2 offensive,
                      bit 3 name (kept out of next-word predictions)
  u32 E, E x (varint word-index delta, u8 len, UTF-8)          explicit display forms
  u16 W, W x (u8 len, UTF-8 typed, u8 len, UTF-8 target)        whitelist
  u32 B, B x (varint context-index delta, [v2: u8 backoff], u8 k, k x (varint word rank, u8 cost))
                      bigrams; context N = sentence start; cost = round(-ln P(word | context) * 16)
  u32 T, T x (varint ctx1 delta, varint ctx2 (delta when ctx1 repeats), [v2: u8 backoff], u8 k, k x (...))
                      trigrams, sorted by (ctx1, ctx2); in v2 ctx1 may be N (the sentence start)
  v2 only: u32 Q, Q x (varint ctx1 delta, varint ctx2 (delta when ctx1 repeats), varint ctx3 (delta when ctx1
                      and ctx2 repeat), u8 backoff, u8 k, k x (...))      4-grams, sorted by (ctx1, ctx2, ctx3)
  In v2, P(word | context) is the interpolated Kneser-Ney estimate and backoff = round(-ln gamma * 16), gamma
  being the mass a context leaves to the next shorter one: a word it does not list has P ~ gamma * P(shorter).
  A word's rank is its position when all words are ordered by (unigram cost, index): frequent words get
  short varints.
  u16 M, M x (u8 len, UTF-8 keyword, u8 len, UTF-8 emoji separated by spaces [, '|', strict emoji])
                      a keyword is a word, or a few words for emoji after a phrase ("how are you"); the strict
                      list (only when it differs) holds the emoji CLDR annotates with the word itself
"""
import argparse
import base64
import bz2
import collections
import gzip
import hashlib
import json
import math
import os
import re
import struct
import sys
import urllib.request

AOSP_COMMIT = '127336e9f29d69607eab55982324b210279ae8c5'
AOSP_URL = 'https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/%s/dictionaries/%s?format=TEXT'
AOSP_SHA256 = {
    'en_US_wordlist.combined.gz': '0f78dd455b532be169a23f233227b811fabced4b5bd7fc9c40cc05839793bcbd',
    'de_wordlist.combined.gz': '07ae553cd55f9901412065bad7617379908ed5f2a701d226ffde85a9b8ffd5c0',
    'fr_wordlist.combined.gz': 'cc917a0a81acab0ea12089c2fb06b5c6be98c75f23a7605bfdbbeb698abfd65e',
    'es_wordlist.combined.gz': '889ad52bce2933e2a30a0560b8d5a76f5334500e776a7db7c7cb3e9e79fc2652',
    'it_wordlist.combined.gz': '4ac1fa3b112130416843f5abc2a61fdbd2395a41fb6a719790cd7c45934218ec',
    'nl_wordlist.combined.gz': 'a647ed5fdd846d3240572c9cb10fb8c30880df2ebefea6184a378adb713cd0cd',
    'pt_BR_wordlist.combined.gz': 'f9b7c2f610eacebc782c7d24e64d8ad2620b449defbac326507dfb5702c6c48b',
    'pt_PT_wordlist.combined.gz': '5f95bd4c2b1ada44069e9551e9eff9f1dd572f42a9edac1b23a9d7bf0445971b',
    'en_emoji.combined.gz': 'e657a3aee2c149e2beffe46751dd58d013d862c5d874e76882bf7567a4220880',
    'fr_emoji.combined.gz': 'c09425cdbc0739826d063cce5e4e1810fcaaf21a99b17f6c475530d24390225f',
}
TATOEBA_URL = 'https://downloads.tatoeba.org/exports/per_language/%s/%s_sentences.tsv.bz2'
TATOEBA_SHA256 = {
    'eng': '06f0fe7ea94fb93fda0d5d75822890cfd0e7160ae5f535c6b8fea7e2c04db1fd',
    'deu': '28dafacb0769642d215815b2557f025f64cf83262ca10a4cf085f7148f19d926',
    'fra': '4a6898c86cc4c61b2396fec78b6f53382f2a40fb5eabd35254a7167d77950d26',
    'spa': '35488d8280f04d7a48eb3cdf490299bb14b6e8231a3b98701c04b0f99baf9161',
    'ita': '5382503625f5a1bd155e533855ddd5230e404f13de7fb6f3f7c1e9913e33c261',
    'por': '3a3a3edfb11100bfbfe63b089fae8926dba6c237eb734c29d4a07d31cac1b319',
    'nld': 'b8a96bf62b7d95b1a5967429c46c852d95aafe7c4575c4a317c9bb7ebe9ce2ab',
}
# Conversational next words for English: the user turns of task-oriented dialogs (people typing requests and
# replies), pinned by commit and SHA-256. Each file is cached as <cache>/<name>/<path with '/' as '_'>.
CHAT_CORPORA = [
    dict(name='taskmaster', commit='d92cb6af3005f1dc09c39e75e7daf4a04905e00b',
         url='https://raw.githubusercontent.com/google-research-datasets/Taskmaster/%s/%s', files={
             'TM-1-2019/self-dialogs.json': '1e590ed0ccee279e40c2fb9e083d3b9417477c6bfe35ce5b2277167698dd858d',
             'TM-1-2019/woz-dialogs.json': 'cd3bc4e968487315d412c044d30af2bf0a4b33c3ef8b74c589f1e1fa832bf72f',
             'TM-2-2020/data/flights.json': '86b37b5ae25f530fd18ced78800d30c3b54f7b34bb208ecb51842718f04e760b',
             'TM-2-2020/data/food-ordering.json': '0a042e566a816a5d0abebe6f7e8cfd6abaa89729ffc42f433d327df7342b12f8',
             'TM-2-2020/data/hotels.json': '975b0242f1e37ea1ab94ccedd7e0d6ee5831599d5df1f16143e71110d6c6006a',
             'TM-2-2020/data/movies.json': '6f67c9a1f04abc111186e5bcfbe3050be01d0737fd6422901402715bc1f3dd0d',
             'TM-2-2020/data/music.json': 'e5db60d6576fa010bef87a70a8b371d293d48cde8524c1d3ed7c3022f079d95d',
             'TM-2-2020/data/restaurant-search.json': 'fb9735f89e7ebc7c877f976da4c30391af6a6277991b597c0755564657ff8f47',
             'TM-2-2020/data/sports.json': '8191531bfa5a8426b1508c396ab9886a19c7c620b443c436ec10d8d4708d0eac',
             'TM-3-2020/data/data_00.json': '4edf97557e1aa7f654bf97994b5eae42653ef6d4f5e50136f7664d7e5cdff7b6',
             'TM-3-2020/data/data_01.json': 'a4fef75ec7824bb3fb29b8afe9ed63f3354b81077bb9b6f58f2349bb60d660fc',
             'TM-3-2020/data/data_02.json': '25cb4788c4c857740152612397b0e687dfeade14c7dbfeed501a53290725aedf',
             'TM-3-2020/data/data_03.json': '5e1f15544f259c804438458f34a6c7f00400e30dba7648c37a0b31886c5dd903',
             'TM-3-2020/data/data_04.json': '17d8deb3bc6c3551c564cb9003a47202a835e011477b1e3c81711b083bf4064b',
             'TM-3-2020/data/data_05.json': '12e58018be7b42aa16968ab914d03c56af9fae9fb5feec7448e01f738c50d2fe',
             'TM-3-2020/data/data_06.json': 'a4e290dafc6362ca8d4d786d6e70f6339297b0414cca4fe0ec79c1d383d65673',
             'TM-3-2020/data/data_07.json': 'becec1c0e9b88781fbb81f5d032826f85d77756cfae7c37acbca9b4b2a470fdb',
             'TM-3-2020/data/data_08.json': 'c2718197cedfb1ff7b830492ddbdc36c213ac98c83ba974ff0ea0eeeffdfe9b5',
             'TM-3-2020/data/data_09.json': 'a8867eb49010fa735b3c0b2f47df4cc225c79b6ca919009db857f454cccc986d',
             'TM-3-2020/data/data_10.json': '88a8ce81f2c843c7a52a1a6c016d790e6547d5a3ffdd000ca00f0676c02e077b',
             'TM-3-2020/data/data_11.json': '10e5d2dadb7a55b08d41605498b46320fa2df7b87c71a820df4245e9eeeba4d1',
             'TM-3-2020/data/data_12.json': 'be255d29439d10fc33bb222a1294da0af7ed4bdf8ede84c389d9b744e9cdf343',
             'TM-3-2020/data/data_13.json': 'a477d4668398b86bc7f68f86c20a423e81b4dbc41002a5d605dee0c6cee250b8',
             'TM-3-2020/data/data_14.json': '92c7a0ca1fce8845610a7fdb00972750228351b2c2065e76120c328c806cc1e5',
             'TM-3-2020/data/data_15.json': 'e67e9d649d29f3edc12796cb4b1308cc7cb89f676c12e96d8fea558510b6ee18',
             'TM-3-2020/data/data_16.json': 'f0d3f22ee8b9224ea4efc57182f1620f849f3b90050cc04992319aab04e7b453',
             'TM-3-2020/data/data_17.json': '15c469a030aae16a98969675b238f368436ec0a5074f3eb79458fdc81cf489d4',
             'TM-3-2020/data/data_18.json': '28dfe3f65c1cd7bab8ed9da0e667ee1aec1561cf41237531f30c889cafb0997d',
             'TM-3-2020/data/data_19.json': '7ae99d1237c25519269c3e6969ab0ecd88509828c436cbecb8a86831007c3868',
         }),
    dict(name='multiwoz', commit='fe0c8e65cfcd8462bd33c86e35f21addc84ca82b',
         url='https://raw.githubusercontent.com/budzianowski/multiwoz/%s/data/MultiWOZ_2.2/%s', files={
             'train/dialogues_001.json': '895a8109bf01fa5ecf15ccdbd2dfe1628bd923f6b61dcd2e26b10ee5076a1596',
             'train/dialogues_002.json': '2f3ea771d4e01cb2780357738cff7f7496b87d34c221cc240df74501312438d3',
             'train/dialogues_003.json': 'da24961d28486be2d8462ee4d86a809db819d588ba90ae1a783383d95eb85daa',
             'train/dialogues_004.json': '30c1172db1071c853b16215d1946de908d68d2b6ff8da7801de307000a179106',
             'train/dialogues_005.json': 'eaf58716df5de99524b3e0e7edf477b74749512788a6a51f53f2bdd76768d39a',
             'train/dialogues_006.json': '8e75fd543b1964bc5e7118085d977f479c98fcdf6d606b971f67a45fb1745c83',
             'train/dialogues_007.json': '02323f8298439d713c6d7d226f4bd7ec246ec993ee11911b54f98cb8a598f206',
             'train/dialogues_008.json': '1129fbed480352ae304f0ae5b4915c194e9619c43f1577ccb0d450e10d24ea98',
             'train/dialogues_009.json': '87d9e43b1ba51a4a4688703da79d3a09b14d8013570545da24c597daa18e2f45',
             'train/dialogues_010.json': 'e7ad0d5da2909b08197295e45fe4695b9dc2f67d458374b2aab8db5094e97b26',
             'train/dialogues_011.json': '82e2d2900a037b866a01d05974734dd419e89b329fe29ef93b35eea96d27feb8',
             'train/dialogues_012.json': 'b6bf292325db67682dd7b6fafbf1051cc2262e92f7c37cab213e975888594bb2',
             'train/dialogues_013.json': 'c33fe4b3952c016e1e1645f472a7097f93dfb476a19940fd9386865ef9adf685',
             'train/dialogues_014.json': 'ce33dbbf93a40d0dcc671a9d6a2ed1f987914f5b5f05f6df493a5b342efda954',
             'train/dialogues_015.json': 'd895c0439bc2ad89ef1689896e3be630eadebc33dae77b42a426fd16a271718e',
             'train/dialogues_016.json': '3e6bc0bca4262022ccbce0d5ce3150e536e7d21aeb9fbdef9e83cced4dfd124b',
             'train/dialogues_017.json': 'b6ab2cd9b6e8983364526845b7cbec1749338209bf7ac2313c25e1e2226ebab5',
             'dev/dialogues_001.json': 'e7ddb563e4da5766ea820cc826dead77e7ca219c19b761e218d62d9c999a252e',
             'dev/dialogues_002.json': 'ede6a2c17fd6c5846214b8cabc1ef8f7cc8be01cfbacaa162bcafec9e87724e9',
             'test/dialogues_001.json': 'd6f43876cf130fdb2dfa8f96bc056b0995354137f02122e004925d01264ed386',
             'test/dialogues_002.json': '89af95d8f596a448e733d59b31be78f1dd1632eddd99d5cb298a3fcb1ac9d185',
         }),
]
CLDR_VERSION = '46.0.0'
CLDR_URL = 'https://cdn.jsdelivr.net/npm/cldr-annotations-full@%s/annotations/%s/annotations.json'
CLDR_SHA256 = {
    'en': '2405d3f2e4c5812a4faf93d965630246269e0177ce907d863c7d6bb197e957c1',
    'de': '1071d9ccbcad11b9c02f05fa5a2d5f42feddb0cb177d20132e40ac988d14c3af',
    'fr': '78b50ed824fd2b68e7cbc3ab92f364407aa285d9f7920785bdb8d3b138d97fef',
    'es': '1e6fa1a8b9eb4a8b60132609ae2482cf4ad088b9d2590648933b595660f30648',
    'it': 'a83b02d080127d76ea41042a5dfa18b38366842b8cb70a4a6ed905e53547b0a7',
    'pt': '08103beaa9826074dfff8943f126855fc8a71555a8527e98e2c7b1b5b6407a18',
    'nl': '1acc1c209e7d67394644ff9a90f73a57475885d9383a70e5215c979ab096a263',
}
EMOJI_TEST_URL = 'https://unicode.org/Public/emoji/16.0/emoji-test.txt'
EMOJI_TEST_SHA256 = '24f0c534e86cf142e2496953e8f0e46a3e702392911eddcd29c6cced85139697'

LANGS = {
    # kn: n-grams up to 4 words estimated with interpolated Kneser-Ney (file version 2); chat: CHAT_CORPORA too.
    'en': dict(aosp=['en_US'], tatoeba='eng', emoji_aosp='en_emoji', kn=True, chat=True),
    'de': dict(aosp=['de'], tatoeba='deu'),
    'fr': dict(aosp=['fr'], tatoeba='fra', emoji_aosp='fr_emoji'),
    'es': dict(aosp=['es'], tatoeba='spa'),
    'it': dict(aosp=['it'], tatoeba='ita'),
    # Brazilian spelling first; European-only spellings are kept a little rarer so both are recognised.
    'pt': dict(aosp=['pt_BR', 'pt_PT'], tatoeba='por'),
    'nl': dict(aosp=['nl'], tatoeba='nld'),
}

# Chat words the AOSP lists lack, so they are never "corrected" away (written for Frog).
CURATED_WORDS = {
    '*': ['lol', 'lmao', 'omg', 'haha', 'hahaha', 'hehe', 'xd', 'ok', 'okay', 'wow', 'wtf', 'ps'],
    'en': ['thx', 'pls', 'plz', 'idk', 'imo', 'tbh', 'brb', 'btw', 'ttyl', 'np', 'ty', 'ur', 'ya', 'yep', 'nope',
           'xoxo', 'smh', 'fyi', 'asap', 'lmk', 'nvm', 'ikr', 'rn', 'tho', 'cuz', 'gonna', 'wanna', 'gotta', 'yup',
           'bday', 'gf', 'bf', 'dm', 'irl', 'omw', 'jk', 'k', 'hmm', 'ugh', 'yay', 'emoji', 'emojis', 'selfie',
           'app', 'apps', 'wifi', 'whatsapp', 'gmail', 'iphone', 'android', 'google', 'youtube', 'instagram'],
    'de': ['hdl', 'hdgdl', 'lg', 'vg', 'mfg', 'gn8', 'danke', 'bitte', 'tschüss', 'ciao', 'hey', 'jo', 'nö', 'ne',
           'gell', 'emoji', 'emojis', 'selfie', 'app', 'apps', 'wlan', 'handy', 'whatsapp'],
    'fr': ['mdr', 'ptdr', 'stp', 'svp', 'bisous', 'bise', 'slt', 'cc', 'jsp', 'tkt', 'dac', 'emoji', 'selfie'],
    'es': ['jaja', 'jajaja', 'xfa', 'porfa', 'tqm', 'besos', 'emoji', 'selfie', 'vale'],
    'it': ['ahah', 'ahahah', 'cmq', 'nn', 'xké', 'tvb', 'emoji', 'selfie'],
    'pt': ['kkk', 'kkkk', 'rs', 'vc', 'tb', 'blz', 'obg', 'bjs', 'emoji', 'selfie'],
    'nl': ['hoi', 'doei', 'xx', 'ff', 'idd', 'emoji', 'selfie', 'app', 'appje'],
}

# Greetings and chat words people type far more often than books and the Tatoeba sentences use them.
# Their probability is raised by CHAT_BOOST so "helo" becomes "hello", not "help", as on a phone keyboard.
CHAT_WORDS = {
    'en': ['hello', 'hi', 'hey', 'thanks', 'bye', 'okay', 'yeah', 'lol', 'haha', 'sorry', 'tonight',
           'tomorrow', 'awesome', 'cool', 'congrats', 'babe'],
    'de': ['hallo', 'hi', 'hey', 'danke', 'tschüss', 'bitte', 'okay', 'genau', 'morgen', 'heute', 'gerne',
           'super', 'lg', 'sorry'],
    'fr': ['salut', 'bonjour', 'coucou', 'merci', 'bisous', 'ok', 'oui', 'demain', 'génial', 'désolé'],
    'es': ['hola', 'gracias', 'vale', 'adiós', 'jaja', 'mañana', 'genial', 'perdón', 'besos'],
    'it': ['ciao', 'grazie', 'ok', 'domani', 'stasera', 'bello', 'scusa', 'baci'],
    'pt': ['olá', 'oi', 'obrigado', 'obrigada', 'tchau', 'amanhã', 'beijos', 'desculpa', 'legal'],
    'nl': ['hallo', 'hoi', 'doei', 'bedankt', 'dank', 'oké', 'morgen', 'vanavond', 'sorry', 'leuk'],
}
CHAT_BOOST = 1.5  # nats (x4.5)

# Keyword -> emoji the CLDR annotations rank poorly for chat, written for Frog. Checked first.
CURATED_EMOJI = {
    'en': {
        'hello': '👋 🤗', 'hi': '👋 😊', 'hey': '👋 😊', 'bye': '👋 😘', 'love': '❤️ 😍', 'lol': '😂 🤣',
        'haha': '😂 🤣', 'hahaha': '😂 🤣', 'lmao': '🤣 😂', 'thanks': '🙏 😊', 'thank': '🙏 😊', 'happy': '😊 😁',
        'sad': '😢 😔', 'sorry': '😔 🙏', 'ok': '👌 👍', 'okay': '👌 👍', 'yes': '👍 ✅', 'no': '🙅 ❌',
        'party': '🥳 🎉', 'birthday': '🎂 🥳', 'cool': '😎 👍', 'kiss': '😘 💋', 'night': '🌙 😴',
        'morning': '☀️ ☕', 'sleep': '😴 💤', 'tired': '😴 😩', 'angry': '😠 😡', 'wow': '😮 🤩', 'omg': '😱 😮',
        'pizza': '🍕', 'coffee': '☕', 'beer': '🍺 🍻', 'wine': '🍷 🥂', 'cake': '🎂 🍰', 'fire': '🔥',
        'cat': '🐱 🐈', 'dog': '🐶 🐕', 'sun': '☀️ 🌞', 'rain': '🌧️ ☔', 'snow': '❄️ ☃️', 'heart': '❤️ 💕',
        'congrats': '🎉 🥳', 'congratulations': '🎉 🥳', 'good': '👍 😊', 'great': '👍 🙌', 'please': '🙏 🥺',
        'miss': '🥺 😢', 'hug': '🤗', 'hugs': '🤗', 'music': '🎵 🎶', 'money': '💰 💸', 'home': '🏠 🏡',
        'car': '🚗', 'christmas': '🎄 🎅', 'frog': '🐸',
    },
    'de': {
        'hallo': '👋 🤗', 'hi': '👋 😊', 'hey': '👋 😊', 'tschüss': '👋 😘', 'liebe': '❤️ 😍', 'danke': '🙏 😊',
        'traurig': '😢 😔', 'sorry': '😔 🙏', 'ok': '👌 👍', 'okay': '👌 👍', 'ja': '👍 ✅', 'nein': '🙅 ❌',
        'party': '🥳 🎉', 'geburtstag': '🎂 🥳', 'cool': '😎 👍', 'kuss': '😘 💋', 'nacht': '🌙 😴',
        'morgen': '☀️ ☕', 'kaffee': '☕', 'bier': '🍺 🍻', 'wein': '🍷 🥂', 'kuchen': '🎂 🍰', 'pizza': '🍕',
        'katze': '🐱 🐈', 'hund': '🐶 🐕', 'sonne': '☀️ 🌞', 'regen': '🌧️ ☔', 'schnee': '❄️ ☃️', 'herz': '❤️ 💕',
        'glückwunsch': '🎉 🥳', 'lol': '😂 🤣', 'haha': '😂 🤣', 'frosch': '🐸', 'weihnachten': '🎄 🎅',
    },
    'fr': {
        'bonjour': '👋 😊', 'salut': '👋 😊', 'coucou': '👋 🤗', 'amour': '❤️ 😍', 'merci': '🙏 😊',
        'triste': '😢 😔', 'désolé': '😔 🙏', 'oui': '👍 ✅', 'non': '🙅 ❌', 'fête': '🥳 🎉',
        'anniversaire': '🎂 🥳', 'bisous': '😘 💋', 'nuit': '🌙 😴', 'café': '☕', 'bière': '🍺 🍻',
        'vin': '🍷 🥂', 'gâteau': '🎂 🍰', 'pizza': '🍕', 'chat': '🐱 🐈', 'chien': '🐶 🐕', 'soleil': '☀️ 🌞',
        'cœur': '❤️ 💕', 'mdr': '😂 🤣', 'haha': '😂 🤣', 'grenouille': '🐸', 'noël': '🎄 🎅',
    },
    'es': {
        'hola': '👋 😊', 'adiós': '👋 😘', 'amor': '❤️ 😍', 'gracias': '🙏 😊', 'triste': '😢 😔',
        'perdón': '😔 🙏', 'sí': '👍 ✅', 'no': '🙅 ❌', 'fiesta': '🥳 🎉', 'cumpleaños': '🎂 🥳',
        'besos': '😘 💋', 'beso': '😘 💋', 'noche': '🌙 😴', 'café': '☕', 'cerveza': '🍺 🍻', 'vino': '🍷 🥂',
        'pastel': '🎂 🍰', 'pizza': '🍕', 'gato': '🐱 🐈', 'perro': '🐶 🐕', 'sol': '☀️ 🌞', 'corazón': '❤️ 💕',
        'jaja': '😂 🤣', 'jajaja': '😂 🤣', 'rana': '🐸', 'navidad': '🎄 🎅',
    },
    'it': {
        'ciao': '👋 😊', 'amore': '❤️ 😍', 'grazie': '🙏 😊', 'triste': '😢 😔', 'scusa': '😔 🙏', 'sì': '👍 ✅',
        'no': '🙅 ❌', 'festa': '🥳 🎉', 'compleanno': '🎂 🥳', 'bacio': '😘 💋', 'baci': '😘 💋',
        'notte': '🌙 😴', 'caffè': '☕', 'birra': '🍺 🍻', 'vino': '🍷 🥂', 'torta': '🎂 🍰', 'pizza': '🍕',
        'gatto': '🐱 🐈', 'cane': '🐶 🐕', 'sole': '☀️ 🌞', 'cuore': '❤️ 💕', 'haha': '😂 🤣', 'rana': '🐸',
        'natale': '🎄 🎅',
    },
    'pt': {
        'olá': '👋 😊', 'oi': '👋 😊', 'tchau': '👋 😘', 'amor': '❤️ 😍', 'obrigado': '🙏 😊',
        'obrigada': '🙏 😊', 'triste': '😢 😔', 'desculpa': '😔 🙏', 'sim': '👍 ✅', 'não': '🙅 ❌',
        'festa': '🥳 🎉', 'aniversário': '🎂 🥳', 'beijo': '😘 💋', 'beijos': '😘 💋', 'noite': '🌙 😴',
        'café': '☕', 'cerveja': '🍺 🍻', 'vinho': '🍷 🥂', 'bolo': '🎂 🍰', 'pizza': '🍕', 'gato': '🐱 🐈',
        'cachorro': '🐶 🐕', 'sol': '☀️ 🌞', 'coração': '❤️ 💕', 'kkk': '😂 🤣', 'kkkk': '😂 🤣', 'sapo': '🐸',
        'natal': '🎄 🎅',
    },
    'nl': {
        'hallo': '👋 🤗', 'hoi': '👋 😊', 'doei': '👋 😘', 'liefde': '❤️ 😍', 'bedankt': '🙏 😊',
        'dank': '🙏 😊', 'verdrietig': '😢 😔', 'sorry': '😔 🙏', 'ja': '👍 ✅', 'nee': '🙅 ❌', 'feest': '🥳 🎉',
        'verjaardag': '🎂 🥳', 'kus': '😘 💋', 'nacht': '🌙 😴', 'koffie': '☕', 'bier': '🍺 🍻', 'wijn': '🍷 🥂',
        'taart': '🎂 🍰', 'pizza': '🍕', 'kat': '🐱 🐈', 'hond': '🐶 🐕', 'zon': '☀️ 🌞', 'hart': '❤️ 💕',
        'haha': '😂 🤣', 'kikker': '🐸', 'kerst': '🎄 🎅',
    },
}

# Emoji after a phrase rather than its last word ("how are you " -> 👋 ☺️, where "you" has none), written for
# Frog. The predictor looks the phrase up after the words are committed, before the last word's own emoji.
# Only moments where Gboard was seen to show emoji are listed ("hello how are you "); add one with its capture.
CURATED_PHRASE_EMOJI = {
    'en': {
        'how are you': '👋 ☺️',
    },
}

# How common emoji are in everyday messages, in two coarse levels written for Frog from general knowledge (MIT):
# faces, hearts and hands people send all the time, then everyday things. A keyword's emoji are ranked by
# EMOJI_LEVEL_COST per level below the first (unlisted emoji are a level below the last) plus EMOJI_TIER_COST,
# how closely CLDR ties the emoji to the word: "world" offers the globes before the world map.
EMOJI_POPULAR = [
    """😂 🤣 ❤️ 😍 🥰 😘 😊 ☺️ 🙂 😀 😃 😄 😁 😆 😅 😉 😋 😎 😇 🤗 🤩 🥳 😌 😏 🤔 🙄 😒 😔 😢 😭 🥺
       😩 😱 😳 😬 😡 😴 🙃 😜 🤪 🤭 🙈 💀 👀 💕 💖 💗 💓 💞 💙 💚 💛 💜 🧡 🖤 🤍 💔 🔥 ✨ 💯 🎉
       👍 👎 👌 👏 🙏 🙌 💪 👋 ✌️ 🤞 🤝 🤷 🤦 ✅""",
    """😐 😑 😶 🤨 😮 😯 😲 🥱 😪 😫 😓 😥 😰 😨 😤 😠 🤬 😈 🤡 🤓 🧐 😷 🤒 🤢 🤮 🥵 🥶 🤯 😵 🤤 😛 😝
       🥲 🫠 🫶 💋 💌 💘 💝 ❣️ 💫 💥 💦 💨 💤 👻 🤖 👑 💎 💍 🌹 🌸 🌺 🌻 🌷 🌼 🍀 🌈 ☀️ 🌞 🌙 ⭐ 🌟
       ⚡ ❄️ ☃️ ☔ 🌧️ 🌊 🌎 🌍 🌏 🎂 🎁 🎈 🎄 🎅 🎃 🏆 🥇 ⚽ 🏀 🎵 🎶 🎮 📱 💻 📷 📸 💰 💸 💡 📚 ✈️
       🚗 🚀 🏠 🏡 🏖️ 🍕 🍔 🍟 🌮 🍝 🍣 🍦 🍩 🍪 🍰 🧁 🍿 ☕ 🍺 🍻 🍷 🥂 🍾 🍹 🍎 🍓 🍉 🍌 🍑 🥑 🐶
       🐕 🐱 🐈 🐰 🐻 🐼 🦄 🐸 🐷 🐵 🦋 🐝 🐢 🐍 🐟 🐬 ❌ ❗ ❓ ‼️ ⚠️ 🆗 🔜 👶 💃 🕺 🙋 🙅 💁 👉 👇 👆 ☝️ 🤙
       ✍️ 👊 ✊ 🤘 🫡""",
]
EMOJI_LEVEL_COST = 0.5
# A keyword's tie to an emoji, CLDR's strongest first: 1 the emoji's name is the word, 2 the head of its short
# name ("map" in "world map"; any word of it outside EMOJI_HEAD_LAST), 3 another word of its short name or one
# of its few (<= 12) keywords, 4 one of its many keywords, 5 the AOSP emoji shortcuts.
EMOJI_TIER_COST = {1: 0.0, 2: 1.0, 3: 1.25, 4: 1.75, 5: 1.25}
EMOJI_HEAD_LAST = {'en'}
# Strict emoji (emojiFor(word, strict = true), for the glide strip) are the ones CLDR ties to the word itself:
# tiers 1 and 2, and tier 3 outside the faces and people, whose keywords are moods and greetings rather than
# things ("hello" is a keyword of 🫂 people hugging, so it has none; "world" has the globes).
EMOJI_FEELING_GROUPS = {'Smileys & Emotion', 'People & Body'}
# The globe showing the part of the world most of a language's speakers live in goes first.
REGIONAL_GLOBE = {'en': '🌎', 'pt': '🌎'}
DEFAULT_GLOBE = '🌍'

# Offensive words are kept (typed in full they are words, never "corrected" away) but flagged, so they are
# never offered as completions, corrections or predictions. As in LatinIME with "Block offensive words" on,
# an entry is flagged when the AOSP list marks it (flags=offensive or possibly_offensive=true) or it is in
# OFFENSIVE_EXTRA, unless OFFENSIVE_ALLOW lists it. Keys are lower-case and match every casing.
# possibly_offensive also marks many ordinary words ("kommen", "crianças", "au sein de", "sedere"):
# OFFENSIVE_ALLOW gives those back. The AOSP lists miss much common profanity and many slurs in every
# language but English: OFFENSIVE_EXTRA adds them. Both lists are written for Frog.
OFFENSIVE_ALLOW = {
    'en': """kw screw screws screwed screwing serials seminal urine urinary urea uric urination urinate urinating
             urinates urinal urinals urology urologist urologists urological urologic urinalysis ureter ureters
             ureteral ureteric uremia uremic uridine urobilinogen urokinase uricosuric polyuria dysuria stud studs
             fetus fetuses fetus's circumcision circumcised circumcisions circumcise morphine codeine diazepam
             belladonna gossypol phalloidin coprostanol spermidine estriol spermaceti stripping uterus uterine utero
             uteri uteruses placenta placental placentals placentation placentas menstrual menstruation
             menstruating menses menarche lactation lactating mammary testes testis gonads gonad gonorrhea
             syphilitic neurosyphilis venereal std nasty naughty suck sucks sucking hardcore supremacy damned
             damning dung fanny fanny's dungy mariposa silverback spook spooks shrimping chubs teeny recta
             flatulence flatulent flatus estrus vasectomy vasectomies fallopian invagination invaginated proctitis
             gravidarum veneris hymen pubescence intersex intersexual intersexuality asexuals cremaster seminoma
             spermatogenesis spermatic spermatophore spermatheca spermatogonia seminiferous mammoplasty
             vaginismus vaginitis transvaginal prostitute's poop poo pee peed condom condoms booty""",
    'de': """kommen gekommen extrem weißer dreier böse eindringen ausgezogen reif schritt jüdisch farbiger sinnlich
             schmutzig geblasen after blasen genagelt angekettet geschlechtlich geil lecken rasiert dreckig besoffen
             stöhnen proxy sandwich latte lutschen mist puff re""",
    'fr': """sein bande relation séries professionnelle queue amateurs trou exposée poitrine soumise tante marteau
             black fous hardcore épuisé postérieur jouir tournante maudit poteau pointeur fétiche israélite pédale
             pipe flic obsédé lèvre coincée rondelle touffe pomper blaireau joui borgne lactation timbré gousse
             mandrin raton soixante-neuf énervé extase maquereau excitée poireau volage sphincter frisé babouin décolleté
             uriner blasé fessier étouffement allaitement déshabillé tata coquine boute-en-train vibrateur
             gémissement judas malpropre pompant malpropres minou polisson infantilisme""",
    'es': """serie amarillo chino perro caliente polvo escolar huevo trío expuesto flauta conejo bruja maldición paja
             inútil corridas maduro madura mango mástil pasivo corrida gallina corrido lactancia clímax moro faciales
             tonto maldito empalme melón carnal despreciable gorila lujuria calvo estúpido ostras rabo impotente
             desgraciado idiota pilón polvos capullo introducciones capullos fetiche insultado melones escatología
             esfínter estrangulamiento escote afeitado chupar lamer semental gemidos judas gamberro chulo mariquita
             apestoso infantilismo nenas afeitadas tapaculos cuchitril lactar sopladura palote""",
    'it': """cappella legato cinese spagnola ragazze partner polacco esposto seno seni adulto supremo pene sedere ebreo
             montata labbra padrona amatoriali bambola sporco terrorista silenzioso impotente rimpiazzo sega eccitato
             spugna bordello marocchino carnale soffocamento lussuria schizzo dannato seriali allattamento finocchio
             mutande ragazzine dannazione idiota bestiale osceno succhiare ispanico schifo scollatura allattare
             indecente leccare sfiatatoio gemito carnalità inguine preadolescente infantilismo necrotica
             penthouse""",
    'nl': """gemeenschap kruis volwassen hoogtepunt gezicht amateurs gemeen plassen bloot racisme meiden plas jood
             zuigen stijve minderjarigen spuiten vies geschoren racistisch achterdeur likken smerig handboeien snee
             strippen krikken serienummers verleidelijk penthouse proxy stout likt schoolmeisje luilak kreunen
             zinnelijkheid slipje zinnelijk infantilisme seksist""",
    'pt': """crianças negro peito adulto garotas exposto botão coroas lábios traseiro traseiros anormal proibidas escrava
             supremacia vacas faciais sujo amadoras maduras sufocar carnal esfíncter colegiais lactação piranha pelada
             pinto auréola espancar lamber chupeta xixi nojento chupando lactante cofrinho malcriado cocô esguichando
             infantilismo depilada""",
}
OFFENSIVE_EXTRA = {
    'en': 'retard retarded chinky',
    'de': """ficken fick fickt gefickt ficker arschloch hure huren hurensohn wichser schlampe nutte nutten schwuchtel mongo
             kanake kanaken neger negern missgeburt missgeburten arsch scheiß scheiss bastarde""",
    'fr': """enculer enculés salaud salauds salope salopard saloperie conne connes connards conneries nique niquer
             couilles couillon putes putains merdes merdeux merdier merdique chier connasse pédé enfoirés bâtarde
             bâtardes chiennes chattes gouines nègres racailles tapettes emmerdes emmerdeur pisser baise-moi""",
    'es': """puto putos putas cabrones pendejo pendeja pendejos chingar chingada culero hijoputa mierdas maricones
             gilipolleces jodida jodidas jodidos joderte jodería follado follados follando zorras perras pollas
             culonas culones mamadas""",
    'it': """cazzi cazzate minchia vaffanculo fanculo figa stronza stronzata stronzate puttane fottuta fottuti
             negretti checche""",
    'nl': """kut klootzak klootzakken lul hoer hoeren neuken mongool flikker flikkers kutwijf godver verdomde""",
    'pt': """caralho buceta piroca cacete cacetes otário otários arrombado arrombados arrombadas corno fdp porras
             merdas vadias vagabundas""",
}

# Contractions typed without the apostrophe, forced like the AOSP English whitelist ("im" -> "I'm").
# Most elisions are already found by the error model (an apostrophe left out is cheap); these are the ones
# a name or another word would win otherwise ("jaime" -> "Jaime", "dovè" -> "dove"). Written for Frog.
CURATED_CONTRACTIONS = {
    'fr': {"jaime": "j'aime", 'cest': "c'est", 'jai': "j'ai", 'quil': "qu'il", 'quils': "qu'ils",
           'cetait': "c'était", 'daccord': "d'accord", 'aujourdhui': "aujourd'hui",
           'jespere': "j'espère", 'quelquun': "quelqu'un", 'jusqua': "jusqu'à", 'nimporte': "n'importe"},
    'it': {'dovè': "dov'è", 'comè': "com'è", 'cosè': "cos'è", 'cè': "c'è", 'lho': "l'ho", 'lha': "l'ha",
           'unaltra': "un'altra"},
}

CURATED_FREQUENCY = 110
WHITELIST_SKIP = {'hoes'}  # an insult, not a typo of "how's"

UNIGRAM_SLOPE = 0.05       # nats per AOSP frequency step
CORPUS_WEIGHT = 0.35       # share of the Tatoeba unigram in the blended probability
REGIONAL_PENALTY = 25      # AOSP frequency steps taken off spellings found only in a secondary list
BIGRAM_MIN_CONTEXT = 8     # occurrences of a context word before its continuations are kept
BIGRAM_TOP = (8, 4)        # continuations kept for contexts seen >= 100 times, and for rarer ones
TRIGRAM_MIN_CONTEXT = 20
TRIGRAM_CONTEXTS = 20000
TRIGRAM_TOP = 4
START_TOP = 24
EMOJI_PER_KEYWORD = 2

# Kneser-Ney n-grams (kn languages). Counts are integers: a Tatoeba token counts TATOEBA_UNIT, a chat-corpus
# token CHAT_UNIT (so chat text weighs 0.3 of a sentence and needs a few uses to survive discounting).
TATOEBA_UNIT = 10
CHAT_UNIT = 3
KN_DISCOUNT = (7, 7.5, 8)       # per order 2, 3, 4, in count units: n1 / (n1 + 2 n2) of the English counts
KN_BIGRAM_MIN = 8 * TATOEBA_UNIT
KN_BIGRAM_TOP = (12, 6)         # continuations kept for contexts seen >= 100 times, and for rarer ones
KN_TRIGRAM_MIN = 10 * TATOEBA_UNIT
KN_TRIGRAMS = 100000
KN_TRIGRAM_TOP = (8, 5)
KN_QUAD_MIN = 10 * TATOEBA_UNIT
KN_QUADS = 60000
KN_QUAD_TOP = 5
KN_MIN_CONTINUATION = 2 * CHAT_UNIT  # a continuation seen once in Tatoeba or twice in chat text
# The dialog corpora's users fill in the same request templates thousands of times ("can you tell me", "do you
# have any", "I am looking for a"): a sequence seen n times there counts CHAT_UNIT * n^CHAT_DAMPING, so their
# breadth stays while their templates no longer outweigh everyday sentences ("I am looking" 4,116 times).
CHAT_DAMPING = 0.75

# Everyday text messages, written for Frog from general knowledge (MIT like the rest of Frog): the replies and
# sign-offs people type every day but books and the dialog corpora rarely contain. Each line is one message
# and counts as CURATED_CHAT_UNIT sentences, enough to lead a specific context but not to override a common
# one ("do you" has some 20,000 continuations in Tatoeba). No line may contain a context of the next-word
# eval or its hold-out (NextWordEvalTest), nor one of their expected word pairs: those scores must measure
# the corpora, not this list (NextWordEvalTest.curatedChatStaysOutOfTheEvalContexts checks it).
CURATED_CHAT_UNIT = 200 * TATOEBA_UNIT
CURATED_CHAT = {
    'en': """
        congratulations|i'll let you know|i'll text you when i get there|i'm almost there|i'm running late
        sorry i'm late|talk soon|keep me posted|where should we meet|how long will it take|i think so
        i guess so|sure thing|okay thanks|thanks a lot|you're welcome|my pleasure|that's great|that's awesome
        that's so cool|that's too bad|that's fine|that would be great|me too|same here|yes please|maybe later
        maybe next time|not yet|almost done|all good|got it|well done|have fun|safe travels|get well soon
        hope you're doing well|never mind|my bad|i'm sorry|sorry about that|i'm at home|i'm at work|i'm tired
        i know right|i agree|i forgot|what happened|is everything okay|is that okay|me neither|just kidding
        oh no|wait for me|hurry up|be careful|call you back|one sec|it's okay|it's fine|it's up to you
        up to you|great idea
    """,
}

# Everyday text messages with a weight each, one file per language (tools/phrases_<lang>.tsv, written for Frog,
# MIT): the chat register the corpora lack ("talk to you later", "call me when you get home"). A weight point
# counts as PHRASE_UNIT, 100 Tatoeba sentences (half a CURATED_CHAT message): a weight-3 message leads a context
# the corpora know little ("see you t...") but not one they know well ("do you" has some 20,000 continuations).
# NextWordEvalTest checks that no line contains a context of its hold-out set followed by a word.
PHRASES_FILE = 'phrases_%s.tsv'
PHRASE_UNIT = 100 * TATOEBA_UNIT

# In the dialog corpora people talk to a booking assistant ("hello assistant, I need a table"): the words they
# address it with are left out, so "hello" is not followed by "assistant" as it never is in a message.
CHAT_VOCATIVES = {'assistant'}

# A sentence-start context whose likeliest continuation has less than this probability is a list of the corpus's
# topics, not a pattern ("The police...", "The teacher..." in Tatoeba): it is left out of the trigram table, so
# the word's own continuations apply at a sentence start too ("The same", "The first").
KN_START_FLAT = 0.03

TOKEN = re.compile(r"[^\W\d_](?:[\w'-]*[^\W_])?", re.UNICODE)
SENTENCE_END = re.compile(r'[.!?…]+')
CLAUSE_BREAK = re.compile(r'[,;:()"«»“”„]+')


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def fetch(url, path, expected=None, base64_body=False, hint=''):
    if not os.path.exists(path):
        log('downloading', url)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        req = urllib.request.Request(url, headers={'User-Agent': 'frog-dictionary-builder'})
        with urllib.request.urlopen(req, timeout=120) as r:
            body = r.read()
        if base64_body:
            body = base64.b64decode(body)
        tmp = path + '.part'
        with open(tmp, 'wb') as f:
            f.write(body)
        os.replace(tmp, path)
    digest = sha256(path)
    if expected and digest != expected:
        sys.exit('%s: sha256 %s, expected %s%s' % (path, digest, expected, hint))
    return digest


# ---------------------------------------------------------------------------------------------- sources

def read_aosp(path):
    """Yields (word, f, flags, not_a_word, [whitelist targets]) from a LatinIME .combined list.

    flags is the ':'-separated AOSP flags field plus a "possibly_offensive" token when the entry carries
    possibly_offensive=true (most lists mark profanity that way rather than with flags=offensive).
    """
    entry = None
    with gzip.open(path, 'rt', encoding='utf-8') as f:
        for line in f:
            if line.startswith(' word='):
                if entry:
                    yield entry
                fields = dict(kv.split('=', 1) for kv in line.strip().split(',') if '=' in kv)
                flags = fields.get('flags', '')
                if fields.get('possibly_offensive') == 'true':
                    flags += ':possibly_offensive'
                entry = [fields['word'], int(fields.get('f', '0')), flags, fields.get('not_a_word') == 'true', []]
            elif line.startswith('  shortcut=') and entry:
                fields = dict(kv.split('=', 1) for kv in line.strip().split(',') if '=' in kv)
                entry[4].append((fields['shortcut'], fields.get('f', '')))
    if entry:
        yield entry


def load_emoji_test(path):
    """Maps every unqualified/minimally-qualified emoji to its fully-qualified form, plus a rank (CLDR order)
    and the emoji's group ("Smileys & Emotion", "Travel & Places", ...)."""
    qualified, rank, groups = {}, {}, {}
    order = 0
    group = None
    with open(path, encoding='utf-8') as f:
        for line in f:
            if line.startswith('# group:'):
                group = line.split(':', 1)[1].strip()
            if not line.strip() or line.startswith('#'):
                continue
            cps, rest = line.split(';', 1)
            status = rest.split('#', 1)[0].strip()
            text = ''.join(chr(int(c, 16)) for c in cps.split())
            if status == 'fully-qualified':
                rank[text] = order
                groups[text] = group
                order += 1
                qualified[text] = text
                qualified.setdefault(text.replace('️', ''), text)
    return qualified, rank, groups


def corpus_sentences(path):
    with bz2.open(path, 'rt', encoding='utf-8') as f:
        for line in f:
            parts = line.rstrip('\n').split('\t')
            if len(parts) >= 3:
                yield parts[2].replace('’', "'").replace('‘', "'")


def read_phrases(path):
    """(message, weight) pairs of a tools/phrases_<lang>.tsv file: "message<TAB>weight" lines, '#' comments."""
    out = []
    with open(path, encoding='utf-8') as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip('\n')
            if not line.strip() or line.startswith('#'):
                continue
            parts = line.split('\t')
            if len(parts) != 2 or not parts[1].strip().isdigit() or not 1 <= int(parts[1]) <= 3:
                raise SystemExit('%s:%d: expected "message<TAB>weight 1-3"' % (path, n))
            out.append((parts[0].strip().replace('’', "'"), int(parts[1])))
    return out


def chat_utterances(cache, sources):
    """The user turns of CHAT_CORPORA (Taskmaster's "utterances", MultiWOZ's "turns"), in a fixed order."""
    for corpus in CHAT_CORPORA:
        for rel in sorted(corpus['files']):
            path = os.path.join(cache, corpus['name'], rel.replace('/', '_'))
            sources['%s %s' % (corpus['name'], rel)] = fetch(corpus['url'] % (corpus['commit'], rel), path,
                                                              corpus['files'][rel])
            with open(path, encoding='utf-8') as f:
                dialogs = json.load(f)
            for dialog in dialogs:
                for turn in dialog.get('utterances') or dialog.get('turns') or []:
                    if (turn.get('speaker') or '').upper() == 'USER':
                        text = turn.get('text') or turn.get('utterance') or ''
                        yield text.replace('’', "'").replace('‘', "'")


# ---------------------------------------------------------------------------------------------- n-grams

class KnCounts:
    """Weighted counts of 2-, 3- and 4-word sequences over word ids (0 = the sentence start), packed in ints."""
    BITS = 18

    def __init__(self, words):
        self.ids = {w: i + 1 for i, w in enumerate(sorted(words))}
        if len(self.ids) >= 1 << self.BITS:
            raise SystemExit('too many words for KnCounts')
        self.bi, self.tri, self.quad = {}, {}, {}

    def add_damped(self, other, unit, power):
        """Adds [other]'s counts (one per occurrence) as unit * n^power, rounded up: repetition counts less."""
        for mine, theirs in ((self.bi, other.bi), (self.tri, other.tri), (self.quad, other.quad)):
            for k, n in theirs.items():
                mine[k] = mine.get(k, 0) + math.ceil(unit * n ** power)

    @staticmethod
    def start(sentence_start):
        """The words before the first word of a clause: the sentence start, or nothing known."""
        return [0] if sentence_start else []

    def add(self, run, word, unit):
        """Counts [word] after the ids in [run] (at most the last three), then appends it to [run]."""
        w = self.ids[word]
        n = len(run)
        if n:
            b = self.BITS
            k = (run[-1] << b) | w
            self.bi[k] = self.bi.get(k, 0) + unit
            if n >= 2:
                k |= run[-2] << (2 * b)
                self.tri[k] = self.tri.get(k, 0) + unit
                if n >= 3:
                    k |= run[-3] << (3 * b)
                    self.quad[k] = self.quad.get(k, 0) + unit
            if n == 3:
                del run[0]
        run.append(w)


def build_ngrams_kn(grams, entries, index, first_of_key, predictable):
    """Next-word tables estimated with interpolated Kneser-Ney (Chen & Goodman 1998).

    P4(w | t u v) = max(c(tuvw) - D4, 0) / c(tuv.) + g(tuv) P3(w | u v)
    P3(w | u v)   = max(c(uvw) - D3, 0) / c(uv.) + g(uv) P2'(w | v)
    P2(w | v)     = max(c(vw) - D2, 0) / c(v.) + g(v) P1(w)          (bigram table: v is the last word known)
    P2'(w | v)    = the same over continuation counts N1+(. v w), as in Kneser-Ney's lower orders
    P1(w)         = N1+(. w) / N1+(. .)                             (in how many contexts w appears)
    g(ctx)        = D * N1+(ctx .) / c(ctx .)                        (the mass left to the shorter context)

    Contexts are merged by lower-case key (like the v1 tables); the sentence start is a context word of its
    own (N). Each table keeps its most likely continuations with P and the context's g. A 4-gram context
    whose three best words, in order, are what its trigram already gives is dropped.
    """
    n = len(entries)
    START, OTHER, S = n, n + 1, 17
    mask = (1 << S) - 1
    b, bmask = KnCounts.BITS, (1 << KnCounts.BITS) - 1
    ctx_of = [None] * (len(grams.ids) + 1)
    out_of = [OTHER] * (len(grams.ids) + 1)
    ctx_of[0] = START
    for w, i in grams.ids.items():
        if w in index:
            ctx_of[i] = first_of_key[w.lower()]
            out_of[i] = index[w]

    def merge(table, order):
        out = {}
        for k, c in table.items():
            key = out_of[k & bmask]
            for pos in range(1, order):
                cx = ctx_of[(k >> (b * pos)) & bmask]
                if cx is None:
                    break
                key |= cx << (S * pos)
            else:
                out[key] = out.get(key, 0) + c
        return out

    bi, tri, quad = merge(grams.bi, 2), merge(grams.tri, 3), merge(grams.quad, 4)
    d2, d3, d4 = KN_DISCOUNT
    d2_cont = d2 / TATOEBA_UNIT  # continuation counts count contexts, not tokens

    def totals(table):
        count, types = collections.Counter(), collections.Counter()
        for k, c in table.items():
            count[k >> S] += c
            types[k >> S] += 1
        return count, types

    c2, t2 = totals(bi)
    c3, t3 = totals(tri)
    c4, t4 = totals(quad)
    left = collections.Counter(k & mask for k in bi)
    left_total = sum(left.values())
    cont = collections.Counter(k & ((1 << 2 * S) - 1) for k in tri)
    cont_c, cont_t = totals(cont)

    def p1(w):
        return (left.get(w, 0) + 0.5) / (left_total + 0.5 * (n + 2))

    def p2(w, v):
        cv = c2.get(v, 0)
        if not cv:
            return p1(w)
        return max(bi.get((v << S) | w, 0) - d2, 0) / cv + d2 * t2[v] / cv * p1(w)

    def p2_cont(w, v):
        cv = cont_c.get(v, 0)
        if not cv:
            return p1(w)
        return max(cont.get((v << S) | w, 0) - d2_cont, 0) / cv + d2_cont * cont_t[v] / cv * p1(w)

    def p3(w, ctx):
        cc = c3.get(ctx, 0)
        if not cc:
            return p2_cont(w, ctx & mask)
        return max(tri.get((ctx << S) | w, 0) - d3, 0) / cc + d3 * t3[ctx] / cc * p2_cont(w, ctx & mask)

    def p4(w, ctx):
        cc = c4[ctx]
        return max(quad.get((ctx << S) | w, 0) - d4, 0) / cc + d4 * t4[ctx] / cc * p3(w, ctx & ((1 << 2 * S) - 1))

    ok = [predictable(w) for w in entries]

    def followers(table, selected):
        out = collections.defaultdict(list)
        for k, c in table.items():
            ctx, w = k >> S, k & mask
            if c >= KN_MIN_CONTINUATION and w != OTHER and ok[w] and ctx in selected:
                out[ctx].append(w)
        return out

    def best(words_, p, k):
        return sorted(((p(w), w) for w in words_), key=lambda x: (-x[0], x[1]))[:k]

    def gamma(d, types, count):
        return cost_q(min(1.0, d * types / count), 16)

    # Bigrams, with the sentence start as context N.
    selected = {v for v, c in c2.items() if c >= KN_BIGRAM_MIN}
    foll2 = followers(bi, selected)
    bigrams = []
    for v in sorted(selected):
        k = START_TOP if v == START else KN_BIGRAM_TOP[0] if c2[v] >= 100 * TATOEBA_UNIT else KN_BIGRAM_TOP[1]
        top = best(foll2.get(v, ()), lambda w: p2(w, v), k)
        if top:
            bigrams.append((v, gamma(d2, t2[v], c2[v]), [(entries[w], cost_q(p, 16)) for p, w in top]))

    # Trigrams: the most frequent contexts.
    selected = sorted((ctx for ctx, c in c3.items() if c >= KN_TRIGRAM_MIN), key=lambda x: (-c3[x], x))[:KN_TRIGRAMS]
    selected = set(selected)
    foll3 = followers(tri, selected)
    trigrams = []
    tri_top = {}
    flat = []
    for ctx in sorted(selected):
        k = KN_TRIGRAM_TOP[0] if c3[ctx] >= 100 * TATOEBA_UNIT else KN_TRIGRAM_TOP[1]
        top = best(foll3.get(ctx, ()), lambda w: p3(w, ctx), k)
        if top and ctx >> S == START and top[0][0] < KN_START_FLAT:
            flat.append(entries[ctx & mask])
            continue
        if top:
            tri_top[ctx] = [w for _, w in top]
            trigrams.append(((ctx >> S, ctx & mask), gamma(d3, t3[ctx], c3[ctx]),
                             [(entries[w], cost_q(p, 16)) for p, w in top]))
    if flat:
        log('  %d flat sentence-start contexts left to their word: %s' % (len(flat), ' '.join(sorted(flat)[:40])))

    # 4-grams: the most frequent contexts that change the three best words.
    selected = sorted((ctx for ctx, c in c4.items() if c >= KN_QUAD_MIN), key=lambda x: (-c4[x], x))[:KN_QUADS]
    selected = set(selected)
    foll4 = followers(quad, selected)
    quads = []
    for ctx in sorted(selected):
        top = best(foll4.get(ctx, ()), lambda w: p4(w, ctx), KN_QUAD_TOP)
        if not top:
            continue
        lower = ctx & ((1 << 2 * S) - 1)
        shorter = tri_top.get(lower, [])
        pool = set(shorter) | set(foll4.get(ctx, ()))
        if [w for _, w in best(pool, lambda w: p3(w, lower), 3)] == [w for _, w in top[:3]]:
            continue
        quads.append(((ctx >> (2 * S), (ctx >> S) & mask, ctx & mask), gamma(d4, t4[ctx], c4[ctx]),
                      [(entries[w], cost_q(p, 16)) for p, w in top]))
    return bigrams, trigrams, quads


# ---------------------------------------------------------------------------------------------- language

def case_class(key, display):
    if display == key:
        return 0, None
    cap = key[0].upper() + key[1:]
    if len(key[0].upper()) == 1 and display == cap:
        return 1, None
    up = key.upper()
    if len(up) == len(key) and display == up:
        return 2, None
    return 3, display


def build_language(lang, conf, cache, n_words, emoji_q, emoji_rank, emoji_groups, new_corpus=False):
    sources = {}

    # Word list ------------------------------------------------------------------------------------
    words = {}          # display -> [f, offensive]
    whitelist = {}
    allow = set(OFFENSIVE_ALLOW.get(lang, '').split())
    blocked = set(OFFENSIVE_EXTRA.get(lang, '').split())

    def offensive(word, flags):
        key = word.lower()
        tokens = flags.split(':')
        if key in blocked or 'offensive' in tokens:
            return True
        return 'possibly_offensive' in tokens and key not in allow
    for i, name in enumerate(conf['aosp']):
        file = '%s_wordlist.combined.gz' % name
        path = os.path.join(cache, 'aosp', file)
        sources[file] = fetch(AOSP_URL % (AOSP_COMMIT, file), path, AOSP_SHA256[file], base64_body=True)
        penalty = 0 if i == 0 else REGIONAL_PENALTY
        for word, f, flags, not_a_word, shortcuts in read_aosp(path):
            for target, kind in shortcuts:
                # Only the English list has a reviewed whitelist; the others hold a few odd entries.
                if kind == 'whitelist' and i == 0 and lang == 'en':
                    whitelist.setdefault(word.lower(), (word, target, not_a_word))
            if not_a_word or not word or len(word) > 48 or any(c.isspace() for c in word):
                continue
            f = max(0, f - penalty)
            prev = words.get(word)
            if prev is None:
                words[word] = [f, offensive(word, flags)]
            else:
                if i == 0 or prev[0] < f:
                    prev[0] = max(prev[0], f)
                prev[1] = prev[1] or offensive(word, flags)
    # Plurals of offensive words ("bitches", "putains") unless allowed: the lists flag only some of them.
    offensive_keys = {w.lower() for w, (_, off) in words.items() if off}
    for w, entry in words.items():
        key = w.lower()
        if not entry[1] and len(key) >= 4 and key.endswith('s') and key[:-1] in offensive_keys and key not in allow:
            entry[1] = True
    for typed, target in CURATED_CONTRACTIONS.get(lang, {}).items():
        if typed not in words:
            whitelist.setdefault(typed, (typed, target, True))
    for extra in CURATED_WORDS['*'] + CURATED_WORDS.get(lang, []):
        # Lower-case chat spellings are words of their own ("ok" next to "OK"), never corrected away.
        entry = words.setdefault(extra, [CURATED_FREQUENCY, False])
        entry[0] = max(entry[0], CURATED_FREQUENCY)

    # Corpus counts ---------------------------------------------------------------------------------
    file = '%s_sentences.tsv.bz2' % conf['tatoeba']
    path = os.path.join(cache, 'tatoeba', file)
    sources[file] = fetch(TATOEBA_URL % (conf['tatoeba'], conf['tatoeba']), path,
                          None if new_corpus else TATOEBA_SHA256[conf['tatoeba']],
                          hint=' (Tatoeba replaced its export: restore the cached file or pass --new-corpus)')
    by_key = collections.defaultdict(list)
    for w in words:
        by_key[w.lower()].append(w)

    def clauses():
        """Yields (tokens, starts_sentence) for each clause of the corpus."""
        for sentence in corpus_sentences(path):
            for chunk in SENTENCE_END.split(sentence):
                for part_i, part in enumerate(CLAUSE_BREAK.split(chunk)):
                    tokens = TOKEN.findall(part)
                    if tokens:
                        yield tokens, part_i == 0

    # A capitalised first word ("Das", "Tom") stands for the form people write mid-sentence.
    mid_sentence = collections.Counter()
    for tokens, starts in clauses():
        for tok in tokens[1 if starts else 0:]:
            if tok.lower() in by_key:
                mid_sentence[tok] += 1
    resolved = {}

    def resolve(token, sentence_start):
        """The dictionary form a corpus token stands for, or None."""
        memo = (token, sentence_start and token[:1].isupper())
        if memo in resolved:
            return resolved[memo]
        forms = by_key.get(token.lower())
        if not forms:
            w = None
        elif memo[1]:
            w = max(forms, key=lambda f: (mid_sentence.get(f, 0), words[f][0], f))
        elif token in words:
            w = token
        else:
            w = max(forms, key=lambda f: (words[f][0], f == f.lower(), f))
        resolved[memo] = w
        return w

    START = '<s>'
    uni = collections.Counter()
    bi = collections.defaultdict(collections.Counter)
    tri = collections.defaultdict(collections.Counter)
    total = 0
    kn = conf.get('kn', False)
    grams = KnCounts(words) if kn else None
    for tokens, starts in clauses():
        prev2, prev1 = None, (START if starts else None)
        run = grams.start(starts) if kn else None
        for j, tok in enumerate(tokens):
            w = resolve(tok, starts and j == 0)
            if w is None:
                prev2, prev1 = None, None
                if kn:
                    run = grams.start(False)
                continue
            uni[w] += 1
            total += 1
            if kn:
                grams.add(run, w, TATOEBA_UNIT)
                continue
            if prev1 is not None:
                bi[prev1][w] += 1
                if prev2 is not None:
                    tri[(prev2, prev1)][w] += 1
            prev2, prev1 = prev1, w
    if kn and conf.get('chat'):
        # The chat corpora add next words only: the unigram costs below keep to the word lists and Tatoeba.
        chat_tokens = 0
        chat = KnCounts(words)
        for text in chat_utterances(cache, sources):
            for chunk in SENTENCE_END.split(text):
                for part_i, part in enumerate(CLAUSE_BREAK.split(chunk)):
                    run = chat.start(part_i == 0)
                    for j, tok in enumerate(TOKEN.findall(part)):
                        w = resolve(tok, part_i == 0 and j == 0)
                        if w is None or tok.lower() in CHAT_VOCATIVES:
                            run = chat.start(False)
                            continue
                        chat.add(run, w, 1)
                        chat_tokens += 1
        grams.add_damped(chat, CHAT_UNIT, CHAT_DAMPING)
        chat = None
        log('  %s: %d chat-corpus tokens' % (lang, chat_tokens))
    if kn:
        messages = [m.strip() for m in CURATED_CHAT.get(lang, '').replace('\n', '|').split('|') if m.strip()]
        for message in messages:
            run = grams.start(True)
            for j, tok in enumerate(TOKEN.findall(message)):
                w = resolve(tok, False)
                if w is None:
                    raise SystemExit('curated chat word missing from the %s dictionary: %r' % (lang, tok))
                grams.add(run, w, CURATED_CHAT_UNIT)
        log('  %s: %d curated chat messages' % (lang, len(messages)))
        phrases_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), PHRASES_FILE % lang)
        if os.path.exists(phrases_path):
            sources[PHRASES_FILE % lang] = sha256(phrases_path)
            phrases = read_phrases(phrases_path)
            for message, weight in phrases:
                run = grams.start(True)
                for tok in TOKEN.findall(message):
                    w = resolve(tok, False)
                    if w is None:
                        raise SystemExit('%s: word missing from the %s dictionary: %r' % (phrases_path, lang, tok))
                    grams.add(run, w, PHRASE_UNIT * weight)
            log('  %s: %d messages from %s' % (lang, len(phrases), PHRASES_FILE % lang))
    if kn:
        log('  %s: %d corpus tokens, %d bigram, %d trigram and %d 4-gram types counted' %
            (lang, total, len(grams.bi), len(grams.tri), len(grams.quad)))
    else:
        log('  %s: %d corpus tokens, %d bigram contexts, %d trigram contexts' % (lang, total, len(bi), len(tri)))

    # Unigram probabilities: AOSP frequencies blended with the conversational corpus -----------------
    z = sum(math.exp(UNIGRAM_SLOPE * f) for f, _ in words.values())
    prob = {}
    names = set()
    for w, (f, _) in words.items():
        p_list = math.exp(UNIGRAM_SLOPE * f) / z
        p_corpus = uni.get(w, 0) / total if total else 0.0
        # Tatoeba's sentences overuse a few names (Tom, Mary...) and topics: cap the corpus share.
        cap = (20 if w[:1].isupper() and w.lower() != w else 50) * p_list
        if p_corpus > cap:
            if w[:1].isupper() and w != 'I' and not w.startswith("I'"):
                names.add(w)
            p_corpus = cap
        # A lower-case entry the corpus mostly writes capitalised mid-sentence, with no capitalised entry
        # of its own, is a name the corpus overuses ("tom" in German, which lists no "Tom").
        capitalised = w[:1].upper() + w[1:]
        if w == w.lower() and capitalised not in words and \
                mid_sentence.get(capitalised, 0) > 3 * mid_sentence.get(w, 0) + 10:
            if p_corpus > p_list:
                names.add(w)
            p_corpus = min(p_corpus, p_list)
        prob[w] = (1 - CORPUS_WEIGHT) * p_list + CORPUS_WEIGHT * p_corpus
    for w in CHAT_WORDS.get(lang, []):
        if w in prob:
            prob[w] *= math.exp(CHAT_BOOST)
    ranked = sorted(words, key=lambda w: (-prob[w], w))[:n_words]
    keep = set(ranked)
    # Always keep the whitelist targets and the curated words.
    for _, target, _ in whitelist.values():
        if target in words:
            keep.add(target)
    for extra in CURATED_WORDS['*'] + CURATED_WORDS.get(lang, []):
        if extra in words:
            keep.add(extra)
    entries = sorted(keep, key=lambda w: (w.lower(), w))
    index = {w: i for i, w in enumerate(entries)}
    first_of_key = {}
    for i, w in enumerate(entries):
        first_of_key.setdefault(w.lower(), i)
    top_p = max(prob.values())
    log('  %s: %d words kept (%d offensive), P(top)=%.3f, %d corpus-biased names' %
        (lang, len(entries), sum(words[w][1] for w in entries), top_p, len(names)))

    # Whitelist: forced corrections. Non-words always ("im" -> "I'm", "alot" -> "a lot"); valid words only
    # into a contraction ("ill" -> "I'll"), never into another word ("nave" -> "have"), which the
    # predictor's error model and context decide instead.
    wl = []
    for key, (typed, target, typed_is_non_word) in sorted(whitelist.items()):
        if typed_is_non_word or ("'" in target and key not in WHITELIST_SKIP):
            wl.append((key, target))

    # N-grams ---------------------------------------------------------------------------------------
    def predictable(w):
        return w in index and not words[w][1] and w not in names

    def top_continuations(counter, k, min_count):
        total_c = sum(counter.values())
        out = []
        for w, c in counter.most_common():
            if len(out) >= k:
                break
            if c < min_count:
                break
            if predictable(w):
                out.append((w, cost_q(c / total_c, 16)))
        return out

    if kn:
        bigrams, trigrams, quads = build_ngrams_kn(grams, entries, index, first_of_key, predictable)
        grams = None
        log('  %s: %d bigram contexts, %d trigram contexts, %d 4-gram contexts, %d whitelist entries' %
            (lang, len(bigrams), len(trigrams), len(quads), len(wl)))
        emoji = build_emoji(lang, conf, cache, sources, emoji_q, emoji_rank, emoji_groups, by_key, words, prob)
        return dict(entries=entries, words=words, prob=prob, names=names, whitelist=wl, bigrams=bigrams,
                    trigrams=trigrams, quads=quads, kn=True, emoji=emoji, sources=sources)

    bigrams = []
    merged = {}
    for c in bi:
        if c != START and c in index:
            merged.setdefault(first_of_key[c.lower()], collections.Counter()).update(bi[c])
    for ctx in sorted(merged):
        seen = sum(merged[ctx].values())
        if seen < BIGRAM_MIN_CONTEXT:
            continue
        conts = top_continuations(merged[ctx], BIGRAM_TOP[0] if seen >= 100 else BIGRAM_TOP[1], 2)
        if conts:
            bigrams.append((ctx, conts))
    start = top_continuations(bi[START], START_TOP, 2)
    if start:
        bigrams.append((len(entries), start))

    trigram_keys = sorted((k for k in tri if k[0] != START and k[0] in index and k[1] in index and
                           sum(tri[k].values()) >= TRIGRAM_MIN_CONTEXT),
                          key=lambda k: (-sum(tri[k].values()), k))[:TRIGRAM_CONTEXTS]
    tri_merged = {}
    for k in trigram_keys:
        key = (first_of_key[k[0].lower()], first_of_key[k[1].lower()])
        tri_merged.setdefault(key, collections.Counter()).update(tri[k])
    trigrams = []
    for key in sorted(tri_merged):
        conts = top_continuations(tri_merged[key], TRIGRAM_TOP, 3)
        if conts:
            trigrams.append((key, conts))
    log('  %s: %d bigram contexts, %d trigram contexts, %d whitelist entries' %
        (lang, len(bigrams), len(trigrams), len(wl)))

    # Emoji -----------------------------------------------------------------------------------------
    emoji = build_emoji(lang, conf, cache, sources, emoji_q, emoji_rank, emoji_groups, by_key, words, prob)

    return dict(entries=entries, words=words, prob=prob, names=names, whitelist=wl, bigrams=bigrams,
                trigrams=trigrams, emoji=emoji, sources=sources)


def build_emoji(lang, conf, cache, sources, emoji_q, emoji_rank, emoji_groups, by_key, words, prob):
    """keyword -> (emoji, strict emoji), best first: see EMOJI_POPULAR and EMOJI_FEELING_GROUPS."""
    path = os.path.join(cache, 'cldr', 'annotations_%s.json' % lang)
    sources['cldr annotations %s' % lang] = fetch(CLDR_URL % (CLDR_VERSION, lang), path, CLDR_SHA256[lang])
    with open(path, encoding='utf-8') as f:
        annotations = json.load(f)['annotations']['annotations']
    common = set(sorted(by_key, key=lambda k: -max(prob[w] for w in by_key[k]))[:120])

    candidates = collections.defaultdict(dict)    # keyword -> emoji -> tier

    def offer(keyword, emoji_text, tier):
        e = emoji_q.get(emoji_text)
        if e is None:
            return
        keyword = keyword.lower().strip()
        if len(keyword) < 2 or not TOKEN.fullmatch(keyword):
            return
        prev = candidates[keyword].get(e)
        if prev is None or tier < prev:
            candidates[keyword][e] = tier

    for raw, ann in annotations.items():
        names = ann.get('tts', [])
        keywords = ann.get('default', [])
        for name in names:
            parts = name.lower().split()
            if len(parts) == 1:
                offer(parts[0], raw, 1)
            elif len(parts) <= 3:
                for i, p in enumerate(parts):
                    offer(p, raw, 2 if i == len(parts) - 1 or lang not in EMOJI_HEAD_LAST else 3)
        for kw in keywords:
            if ' ' not in kw:
                offer(kw, raw, 3 if len(keywords) <= 12 else 4)
    aosp_list = conf.get('emoji_aosp')
    if aosp_list:
        file = '%s.combined.gz' % aosp_list
        path = os.path.join(cache, 'aosp', file)
        sources[file] = fetch(AOSP_URL % (AOSP_COMMIT, file), path, AOSP_SHA256[file], base64_body=True)
        for word, _, _, _, shortcuts in read_aosp(path):
            if not word.startswith('emoji-'):
                for target, _ in shortcuts:
                    offer(word, target, 5)

    popular = [{emoji_q.get(e, e) for e in level.split()} for level in EMOJI_POPULAR]
    globe = emoji_q.get(REGIONAL_GLOBE.get(lang, DEFAULT_GLOBE))

    def popularity(e):
        return EMOJI_LEVEL_COST * next((i for i, level in enumerate(popular) if e in level), len(popular))

    def strict_tie(e, tier):
        return tier <= 2 or (tier == 3 and emoji_groups.get(e) not in EMOJI_FEELING_GROUPS)

    out = {}
    for keyword, options in candidates.items():
        if keyword not in by_key or (keyword in common and min(options.values()) > 1):
            continue
        best = sorted(options, key=lambda e: (popularity(e) + EMOJI_TIER_COST[options[e]], e != globe, options[e],
                                              emoji_rank.get(e, 1 << 20)))
        strict = [e for e in best if strict_tie(e, options[e])]
        out[keyword] = (best[:EMOJI_PER_KEYWORD], strict[:EMOJI_PER_KEYWORD])
    for keyword, text in CURATED_EMOJI.get(lang, {}).items():
        strict = out[keyword][1] if keyword in out else []
        out[keyword] = ([emoji_q.get(e, e) for e in text.split()], strict)
    for phrase, text in CURATED_PHRASE_EMOJI.get(lang, {}).items():
        if any(by_key.get(w) is None for w in phrase.split()):
            raise SystemExit('phrase emoji: a word of %r is missing from the %s dictionary' % (phrase, lang))
        out[phrase] = ([emoji_q.get(e, e) for e in text.split()], [])
    return out


# ---------------------------------------------------------------------------------------------- output

def cost_q(p, scale):
    return max(0, min(255, int(round(-math.log(max(p, 1e-30)) * scale))))


def varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def short_utf8(s):
    b = s.encode('utf-8')
    if len(b) > 255:
        raise ValueError('too long: %r' % s)
    return bytes([len(b)]) + b


def write_language(lang, data, out_path):
    entries = data['entries']
    keys = [w.lower() for w in entries]
    alphabet = sorted({c for k in keys for c in k})
    if len(alphabet) > 255:
        raise SystemExit('%s: %d distinct key chars' % (lang, len(alphabet)))
    code = {c: i + 1 for i, c in enumerate(alphabet)}

    v2 = data.get('kn', False)
    buf = bytearray(b'FDIC')
    buf.append(2 if v2 else 1)
    buf += short_utf8(lang)
    buf += struct.pack('>H', len(alphabet))
    for c in alphabet:
        buf += struct.pack('>H', ord(c))
    buf += struct.pack('>I', len(entries))
    prev = ''
    for k in keys:
        shared = 0
        limit = min(len(prev), len(k), 255)
        while shared < limit and prev[shared] == k[shared]:
            shared += 1
        suffix = k[shared:]
        if len(suffix) > 255:
            raise SystemExit('key too long: %r' % k)
        buf.append(shared)
        buf.append(len(suffix))
        buf += bytes(code[c] for c in suffix)
        prev = k
    costs = [cost_q(data['prob'][w], 12) for w in entries]
    buf += bytes(costs)
    rank = {entries[i]: r for r, i in enumerate(sorted(range(len(entries)), key=lambda i: (costs[i], i)))}
    explicit = []
    for i, (w, k) in enumerate(zip(entries, keys)):
        cls, display = case_class(k, w)
        flags = cls
        if data['words'][w][1]:
            flags |= 4
        if w in data['names']:
            flags |= 8
        buf.append(flags)
        if display is not None:
            explicit.append((i, display))
    buf += struct.pack('>I', len(explicit))
    last = 0
    for i, display in explicit:
        buf += varint(i - last) + short_utf8(display)
        last = i
    buf += struct.pack('>H', len(data['whitelist']))
    for typed, target in data['whitelist']:
        buf += short_utf8(typed) + short_utf8(target)
    def continuations(conts):
        buf.append(len(conts))
        for w, c in conts:
            buf.extend(varint(rank[w]))
            buf.append(c)

    # v1 entries are (context, continuations), v2 entries (context, backoff, continuations).
    buf += struct.pack('>I', len(data['bigrams']))
    last = 0
    for ctx, *rest in data['bigrams']:
        buf += varint(ctx - last)
        last = ctx
        if v2:
            buf.append(rest[0])
        continuations(rest[-1])
    buf += struct.pack('>I', len(data['trigrams']))
    last_a, last_b = 0, 0
    for (a, b), *rest in data['trigrams']:
        buf += varint(a - last_a) + varint(b - last_b if a == last_a else b)
        last_a, last_b = a, b
        if v2:
            buf.append(rest[0])
        continuations(rest[-1])
    if v2:
        buf += struct.pack('>I', len(data['quads']))
        last_a, last_b, last_c = 0, 0, 0
        for (a, b, c), backoff, conts in data['quads']:
            same_a = a == last_a
            same_ab = same_a and b == last_b
            buf += varint(a - last_a) + varint(b - last_b if same_a else b) + varint(c - last_c if same_ab else c)
            last_a, last_b, last_c = a, b, c
            buf.append(backoff)
            continuations(conts)
    emoji = sorted(data['emoji'].items())
    buf += struct.pack('>H', len(emoji))
    for keyword, (list_, strict) in emoji:
        text = ' '.join(list_)
        if strict != list_:
            text += '|' + ' '.join(strict)
        buf += short_utf8(keyword) + short_utf8(text)
    with open(out_path, 'wb') as f:
        f.write(buf)
    return len(buf)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--cache', default=os.path.expanduser('~/.cache/frog-dictionaries'))
    ap.add_argument('--out', default=os.path.join(here, '..', 'app', 'src', 'main', 'assets', 'dict'))
    ap.add_argument('--langs', default=','.join(LANGS))
    ap.add_argument('--words', type=int, default=100000)
    ap.add_argument('--new-corpus', action='store_true',
                    help='accept Tatoeba exports other than the pinned ones (records their hashes)')
    args = ap.parse_args()

    emoji_test = os.path.join(args.cache, 'unicode', 'emoji-test.txt')
    fetch(EMOJI_TEST_URL, emoji_test, EMOJI_TEST_SHA256)
    emoji_q, emoji_rank, emoji_groups = load_emoji_test(emoji_test)
    os.makedirs(args.out, exist_ok=True)
    manifest_path = os.path.join(args.out, 'SOURCES.json')
    previous = {}
    if os.path.exists(manifest_path):
        with open(manifest_path, encoding='utf-8') as f:
            previous = json.load(f).get('languages', {})
    manifest = {'aosp_commit': AOSP_COMMIT, 'cldr': CLDR_VERSION, 'emoji_test': '16.0', 'languages': previous}
    total = 0
    for lang in args.langs.split(','):
        log('building', lang)
        data = build_language(lang, LANGS[lang], args.cache, args.words, emoji_q, emoji_rank, emoji_groups,
                              args.new_corpus)
        size = write_language(lang, data, os.path.join(args.out, '%s.dict' % lang))
        total += size
        manifest['languages'][lang] = {
            'words': len(data['entries']), 'bytes': size, 'bigram_contexts': len(data['bigrams']),
            'trigram_contexts': len(data['trigrams']), 'emoji_keywords': len(data['emoji']),
            'inputs_sha256': data['sources'],
        }
        if data.get('kn'):
            manifest['languages'][lang]['quadgram_contexts'] = len(data['quads'])
            if LANGS[lang].get('chat'):
                manifest['languages'][lang]['chat_corpora'] = {c['name']: c['commit'] for c in CHAT_CORPORA}
        log('  %s: %d bytes' % (lang, size))
    with open(manifest_path, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, indent=1, sort_keys=True, ensure_ascii=False)
        f.write('\n')
    log('total %d bytes' % total)


if __name__ == '__main__':
    main()
