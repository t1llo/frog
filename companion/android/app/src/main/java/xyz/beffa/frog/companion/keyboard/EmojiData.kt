package xyz.beffa.frog.companion.keyboard

/** The emoji panel's categories, in the order phones usually show them. Drawn with the phone's emoji font. */
object EmojiData {
    data class Category(val icon: String, val name: String, val emojis: List<String>)

    private fun list(s: String) = s.trim().split(Regex("\\s+"))

    val categories: List<Category> = listOf(
        Category(
            "😀", "Smileys and emotions",
            list(
                """
                😀 😃 😄 😁 😆 😅 🤣 😂 🙂 🙃 🫠 😉 😊 😇 🥰 😍 🤩 😘 😗 ☺️ 😚 😙 🥲 😋 😛 😜 🤪 😝 🤑 🤗 🤭 🫢 🫣 🤫 🤔 🫡
                🤐 🤨 😐 😑 😶 🫥 😏 😒 🙄 😬 🤥 🫨 😌 😔 😪 🤤 😴 😷 🤒 🤕 🤢 🤮 🤧 🥵 🥶 🥴 😵 🤯 🤠 🥳 🥸 😎 🤓 🧐
                😕 🫤 😟 🙁 ☹️ 😮 😯 😲 😳 🥺 🥹 😦 😧 😨 😰 😥 😢 😭 😱 😖 😣 😞 😓 😩 😫 🥱 😤 😡 😠 🤬 😈 👿 💀 ☠️ 💩
                🤡 👹 👺 👻 👽 👾 🤖 😺 😸 😹 😻 😼 😽 🙀 😿 😾 🙈 🙉 🙊
                """,
            ),
        ),
        Category(
            "👋", "People and body",
            list(
                """
                👋 🤚 🖐️ ✋ 🖖 🫱 🫲 🫳 🫴 👌 🤌 🤏 ✌️ 🤞 🫰 🤟 🤘 🤙 👈 👉 👆 🖕 👇 ☝️ 🫵 👍 👎 ✊ 👊 🤛 🤜 👏 🙌 🫶 👐
                🤲 🤝 🙏 ✍️ 💅 🤳 💪 🦾 🦵 🦶 👂 👃 🧠 🫀 🫁 🦷 🦴 👀 👁️ 👅 👄 🫦
                👶 🧒 👦 👧 🧑 👱 👨 🧔 👩 🧓 👴 👵 🙍 🙎 🙅 🙆 💁 🙋 🧏 🙇 🤦 🤷 🧑‍💻 👩‍💻 👨‍💻 🧑‍🍳 🧑‍🎨 🧑‍🚀 🕵️ 💂 🥷 👷 🫅 🤴 👸
                👳 👲 🧕 🤵 👰 🤰 🫄 🤱 👼 🎅 🤶 🦸 🦹 🧙 🧚 🧛 🧜 🧝 🧞 🧟 💆 💇 🚶 🧍 🧎 🏃 💃 🕺 👯 🧖 🧗 🏇 ⛷️ 🏂 🏌️ 🏄
                🚣 🏊 ⛹️ 🏋️ 🚴 🚵 🤸 🤼 🤽 🤾 🤹 🧘 🛀 🛌 👭 👫 👬 💏 💑 👪 🗣️ 👤 👥 🫂 👣
                """,
            ),
        ),
        Category(
            "🐻", "Animals and nature",
            list(
                """
                🐶 🐱 🐭 🐹 🐰 🦊 🐻 🐼 🐻‍❄️ 🐨 🐯 🦁 🐮 🐷 🐽 🐸 🐵 🐔 🐧 🐦 🐤 🐣 🐥 🦆 🦅 🦉 🦇 🐺 🐗 🐴 🦄 🫎 🐝 🪱 🐛 🦋
                🐌 🐞 🐜 🪰 🪲 🪳 🦟 🦗 🕷️ 🦂 🐢 🐍 🦎 🦖 🦕 🐙 🦑 🦐 🦞 🦀 🪼 🐡 🐠 🐟 🐬 🐳 🐋 🦈 🦭 🐊 🐅 🐆 🦓 🦍 🦧 🦣 🐘
                🦛 🦏 🐪 🐫 🦒 🦘 🦬 🐃 🐂 🐄 🐎 🐖 🐏 🐑 🦙 🐐 🦌 🐕 🐩 🦮 🐈 🐈‍⬛ 🪶 🐓 🦃 🦤 🦚 🦜 🦢 🪿 🦩 🕊️ 🐇 🦝 🦨 🦡 🦫 🦦
                🦥 🐁 🐀 🐿️ 🦔 🐾 🐉 🐲 🌵 🎄 🌲 🌳 🌴 🪵 🌱 🌿 ☘️ 🍀 🎍 🪴 🎋 🍃 🍂 🍁 🪺 🪹 🍄 🐚 🪸 🪨 🌾 💐 🌷 🌹 🥀 🪻 🪷
                🌺 🌸 🌼 🌻 🌞 🌝 🌛 🌜 🌚 🌕 🌖 🌗 🌘 🌑 🌒 🌓 🌔 🌙 🌎 🌍 🌏 🪐 💫 ⭐ 🌟 ✨ ⚡ ☄️ 💥 🔥 🌪️ 🌈 ☀️ 🌤️ ⛅ 🌥️ ☁️
                🌦️ 🌧️ ⛈️ 🌩️ 🌨️ ❄️ ☃️ ⛄ 🌬️ 💨 💧 💦 🫧 ☔ ☂️ 🌊 🌫️
                """,
            ),
        ),
        Category(
            "🍔", "Food and drink",
            list(
                """
                🍏 🍎 🍐 🍊 🍋 🍌 🍉 🍇 🍓 🫐 🍈 🍒 🍑 🥭 🍍 🥥 🥝 🍅 🍆 🥑 🥦 🥬 🥒 🌶️ 🫑 🌽 🥕 🫒 🧄 🧅 🥔 🍠 🫘 🥐 🥯 🍞
                🥖 🥨 🧀 🥚 🍳 🧈 🥞 🧇 🥓 🥩 🍗 🍖 🦴 🌭 🍔 🍟 🍕 🫓 🥪 🥙 🧆 🌮 🌯 🫔 🥗 🥘 🫕 🥫 🍝 🍜 🍲 🍛 🍣 🍱 🥟 🦪
                🍤 🍙 🍚 🍘 🍥 🥠 🥮 🍢 🍡 🍧 🍨 🍦 🥧 🧁 🍰 🎂 🍮 🍭 🍬 🍫 🍿 🍩 🍪 🌰 🥜 🍯 🥛 🍼 🫖 ☕ 🍵 🧃 🥤 🧋 🍶 🍺
                🍻 🥂 🍷 🥃 🍸 🍹 🧉 🍾 🧊 🥄 🍴 🍽️ 🥣 🥡 🥢 🧂
                """,
            ),
        ),
        Category(
            "⚽", "Activities",
            list(
                """
                ⚽ 🏀 🏈 ⚾ 🥎 🎾 🏐 🏉 🥏 🎱 🪀 🏓 🏸 🏒 🏑 🥍 🏏 🪃 🥅 ⛳ 🪁 🏹 🎣 🤿 🥊 🥋 🎽 🛹 🛼 🛷 ⛸️ 🥌 🎿 🏆 🥇 🥈
                🥉 🏅 🎖️ 🏵️ 🎗️ 🎫 🎟️ 🎪 🎭 🩰 🎨 🎬 🎤 🎧 🎼 🎹 🥁 🪘 🎷 🎺 🪗 🎸 🪕 🎻 🪈 🎲 ♟️ 🎯 🎳 🎮 🎰 🧩
                """,
            ),
        ),
        Category(
            "🚗", "Travel and places",
            list(
                """
                🚗 🚕 🚙 🚌 🚎 🏎️ 🚓 🚑 🚒 🚐 🛻 🚚 🚛 🚜 🦯 🦽 🦼 🛴 🚲 🛵 🏍️ 🛺 🚨 🚔 🚍 🚘 🚖 🚡 🚠 🚟 🚃 🚋 🚞 🚝 🚄 🚅
                🚈 🚂 🚆 🚇 🚊 🚉 ✈️ 🛫 🛬 🛩️ 💺 🛰️ 🚀 🛸 🚁 🛶 ⛵ 🚤 🛥️ 🛳️ ⛴️ 🚢 ⚓ 🛟 🪝 ⛽ 🚧 🚦 🚥 🚏 🗺️ 🗿 🗽 🗼 🏰 🏯
                🏟️ 🎡 🎢 🎠 ⛲ ⛱️ 🏖️ 🏝️ 🏜️ 🌋 ⛰️ 🏔️ 🗻 🏕️ ⛺ 🛖 🏠 🏡 🏘️ 🏚️ 🏗️ 🏭 🏢 🏬 🏣 🏤 🏥 🏦 🏨 🏪 🏫 🏩 💒 🏛️ ⛪ 🕌
                🕍 🛕 🕋 ⛩️ 🛤️ 🛣️ 🗾 🎑 🏞️ 🌅 🌄 🌠 🎇 🎆 🌇 🌆 🏙️ 🌃 🌌 🌉 🌁
                """,
            ),
        ),
        Category(
            "💡", "Objects",
            list(
                """
                ⌚ 📱 📲 💻 ⌨️ 🖥️ 🖨️ 🖱️ 🖲️ 🕹️ 🗜️ 💽 💾 💿 📀 📼 📷 📸 📹 🎥 📽️ 🎞️ 📞 ☎️ 📟 📠 📺 📻 🎙️ 🎚️ 🎛️ 🧭 ⏱️ ⏲️ ⏰ 🕰️
                ⌛ ⏳ 📡 🔋 🪫 🔌 💡 🔦 🕯️ 🪔 🧯 🛢️ 💸 💵 💴 💶 💷 🪙 💰 💳 🪪 💎 ⚖️ 🪜 🧰 🪛 🔧 🔨 ⚒️ 🛠️ ⛏️ 🪚 🔩 ⚙️ 🪤 🧱
                ⛓️ 🧲 🔫 💣 🧨 🪓 🔪 🗡️ ⚔️ 🛡️ 🚬 ⚰️ 🪦 ⚱️ 🏺 🔮 📿 🧿 🪬 💈 ⚗️ 🔭 🔬 🕳️ 🩹 🩺 🩻 💊 💉 🩸 🧬 🦠 🧫 🧪 🌡️ 🧹
                🪠 🧺 🧻 🚽 🚰 🚿 🛁 🧼 🪥 🪒 🧽 🪣 🧴 🛎️ 🔑 🗝️ 🚪 🪑 🛋️ 🛏️ 🧸 🪆 🖼️ 🪞 🪟 🛍️ 🛒 🎁 🎈 🎏 🎀 🪄 🪅 🎊 🎉 🎎
                🏮 🎐 🧧 ✉️ 📩 📨 📧 💌 📥 📤 📦 🏷️ 🪧 📪 📫 📬 📭 📮 📯 📜 📃 📄 📑 🧾 📊 📈 📉 🗒️ 🗓️ 📆 📅 🗑️ 📇 🗃️ 🗳️ 🗄️
                📋 📁 📂 🗂️ 🗞️ 📰 📓 📔 📒 📕 📗 📘 📙 📚 📖 🔖 🧷 🔗 📎 🖇️ 📐 📏 🧮 📌 📍 ✂️ 🖊️ 🖋️ ✒️ 🖌️ 🖍️ 📝 ✏️ 🔍 🔎
                🔏 🔐 🔒 🔓
                """,
            ),
        ),
        Category(
            "❤️", "Symbols",
            list(
                """
                ❤️ 🩷 🧡 💛 💚 💙 🩵 💜 🖤 🩶 🤍 🤎 💔 ❤️‍🔥 ❤️‍🩹 ❣️ 💕 💞 💓 💗 💖 💘 💝 💟 ☮️ ✝️ ☪️ 🕉️ ☸️ ✡️ 🔯 🕎 ☯️ ☦️ 🛐 ⛎
                ♈ ♉ ♊ ♋ ♌ ♍ ♎ ♏ ♐ ♑ ♒ ♓ 🆔 ⚛️ ☢️ ☣️ 📴 📳 🆚 💮 🉐 ㊙️ ㊗️ 🅰️ 🅱️ 🆎 🆑 🅾️ 🆘 ❌ ⭕ 🛑 ⛔ 📛 🚫 💯 💢
                ♨️ 🚷 🚯 🚳 🚱 🔞 📵 🚭 ❗ ❕ ❓ ❔ ‼️ ⁉️ 🔅 🔆 〽️ ⚠️ 🚸 🔱 ⚜️ 🔰 ♻️ ✅ 💹 ❇️ ✳️ ❎ 🌐 💠 Ⓜ️ 🌀 💤 🏧 🚾 ♿
                🅿️ 🛗 🈳 🛂 🛃 🛄 🛅 🚹 🚺 🚼 ⚧️ 🚻 🚮 🎦 📶 🈁 🔣 ℹ️ 🔤 🔡 🔠 🆖 🆗 🆙 🆒 🆕 🆓 0️⃣ 1️⃣ 2️⃣ 3️⃣ 4️⃣ 5️⃣ 6️⃣ 7️⃣ 8️⃣
                9️⃣ 🔟 🔢 #️⃣ *️⃣ ⏏️ ▶️ ⏸️ ⏯️ ⏹️ ⏺️ ⏭️ ⏮️ ⏩ ⏪ ⏫ ⏬ ◀️ 🔼 🔽 ➡️ ⬅️ ⬆️ ⬇️ ↗️ ↘️ ↙️ ↖️ ↕️ ↔️ ↪️ ↩️ ⤴️ ⤵️ 🔀 🔁
                🔂 🔄 🔃 🎵 🎶 ➕ ➖ ➗ ✖️ 🟰 ♾️ 💲 💱 ™️ ©️ ®️ 〰️ ➰ ➿ 🔚 🔙 🔛 🔝 🔜 ✔️ ☑️ 🔘 🔴 🟠 🟡 🟢 🔵 🟣 ⚫ ⚪ 🟤 🔺
                🔻 🔸 🔹 🔶 🔷 🔳 🔲 ▪️ ▫️ ◾ ◽ ◼️ ◻️ 🟥 🟧 🟨 🟩 🟦 🟪 ⬛ ⬜ 🟫 🔈 🔇 🔉 🔊 🔔 🔕 📣 📢 💬 💭 🗯️ ♠️ ♣️ ♥️ ♦️
                🃏 🎴 🀄 🕐 🕑 🕒 🕓 🕔 🕕 🕖 🕗 🕘 🕙 🕚 🕛
                """,
            ),
        ),
        Category(
            "🏳️", "Flags",
            list(
                """
                🏳️ 🏴 🏁 🚩 🏳️‍🌈 🏳️‍⚧️ 🏴‍☠️ 🇺🇳 🇪🇺 🇨🇭 🇩🇪 🇦🇹 🇫🇷 🇮🇹 🇪🇸 🇵🇹 🇬🇧 🇮🇪 🇳🇱 🇧🇪 🇱🇺 🇩🇰 🇸🇪 🇳🇴 🇫🇮 🇮🇸 🇵🇱 🇨🇿 🇸🇰 🇭🇺 🇸🇮 🇭🇷 🇷🇸 🇧🇦 🇲🇪 🇦🇱
                🇲🇰 🇬🇷 🇧🇬 🇷🇴 🇲🇩 🇺🇦 🇧🇾 🇱🇹 🇱🇻 🇪🇪 🇷🇺 🇹🇷 🇨🇾 🇲🇹 🇺🇸 🇨🇦 🇲🇽 🇧🇷 🇦🇷 🇨🇱 🇨🇴 🇵🇪 🇻🇪 🇺🇾 🇨🇺 🇯🇲 🇯🇵 🇰🇷 🇨🇳 🇹🇼 🇭🇰 🇮🇳 🇵🇰 🇧🇩 🇹🇭 🇻🇳
                🇮🇩 🇵🇭 🇲🇾 🇸🇬 🇦🇺 🇳🇿 🇿🇦 🇳🇬 🇰🇪 🇪🇬 🇲🇦 🇹🇳 🇮🇱 🇸🇦 🇦🇪 🇮🇷 🇮🇶
                """,
            ),
        ),
    )

    /** Extra English & German aliases so common colloquial terms (lol, herz, frosch, ...) find the right emoji fast. */
    private val aliases: Map<String, String> = mapOf(
        "😀" to "smile happy grin grinsen fröhlich",
        "😃" to "smile happy grin lachen",
        "😄" to "smile happy laugh lachen",
        "😁" to "grin teeth smile grinsen",
        "😆" to "laugh haha xd lachen",
        "😅" to "sweat laugh nervous phew schwitzen",
        "🤣" to "rofl lol haha laugh lachen",
        "😂" to "lol joy tears laugh haha lachen",
        "🙂" to "smile ok slight lächeln",
        "🙃" to "upside down sarcasm",
        "🫠" to "melt schmelzen",
        "😉" to "wink zwinkern",
        "😊" to "blush warm smile happy süß",
        "😇" to "angel halo engel",
        "🥰" to "love hearts adore verliebt liebe",
        "😍" to "heart eyes love verliebt liebe",
        "🤩" to "star struck wow begeistert",
        "😘" to "kiss love kuss",
        "😋" to "yum delicious lecker",
        "😜" to "wink tongue crazy frech",
        "🤪" to "crazy goofy verrückt",
        "🤑" to "money rich geld",
        "🤗" to "hug umarmung",
        "🤭" to "oops giggle kichern",
        "🤫" to "shh quiet secret leise",
        "🤔" to "think hmm denken nachdenken",
        "🫡" to "salute yes sir",
        "🤨" to "suspicious skeptisch",
        "😐" to "neutral meh egal",
        "😑" to "expressionless genervt",
        "😏" to "smirk",
        "😒" to "unamused genervt",
        "🙄" to "eyeroll augenrollen",
        "😬" to "grimace awkward peinlich",
        "😌" to "relieved entspannt",
        "😔" to "sad pensive traurig",
        "😴" to "sleep tired zzz schlafen müde",
        "😷" to "mask sick krank",
        "🤒" to "fever sick krank",
        "🤢" to "nausea sick übel",
        "🤮" to "vomit puke kotzen",
        "🥵" to "hot heat heiß",
        "🥶" to "cold freeze kalt frieren",
        "🤯" to "mind blown shocked krass",
        "🤠" to "cowboy",
        "🥳" to "party birthday celebrate feiern geburtstag",
        "😎" to "cool sunglasses sonnenbrille",
        "🤓" to "nerd glasses brille",
        "😕" to "confused verwirrt",
        "😟" to "worried besorgt",
        "😮" to "wow surprised überrascht",
        "😳" to "flushed blush peinlich",
        "🥺" to "pleading puppy eyes bitte",
        "🥹" to "tears proud gerührt",
        "😢" to "cry sad tear weinen traurig",
        "😭" to "cry sob weinen heulen",
        "😱" to "scream shock angst",
        "😤" to "hmph angry wütend",
        "😡" to "angry mad wütend sauer",
        "😠" to "angry mad wütend",
        "🤬" to "swear curse fluchen",
        "😈" to "devil teufel",
        "💀" to "skull dead rip tot",
        "💩" to "poop shit kacke",
        "🤡" to "clown",
        "👻" to "ghost geist",
        "🤖" to "robot bot",
        "🙈" to "monkey see no evil affe",
        "👋" to "wave hi hello bye hallo tschüss winken",
        "👌" to "ok perfect passt",
        "✌️" to "peace victory",
        "🤞" to "fingers crossed luck glück",
        "🤙" to "call shaka",
        "👍" to "thumbs up yes ok good like daumen ja gut",
        "👎" to "thumbs down no bad nein schlecht",
        "👊" to "fist bump",
        "👏" to "clap applause klatschen applaus",
        "🙌" to "yay hooray hands",
        "🫶" to "heart hands love liebe",
        "🤝" to "handshake deal abgemacht",
        "🙏" to "pray please thanks bitte danke",
        "💪" to "strong muscle gym stark",
        "👀" to "eyes look augen schauen",
        "🧠" to "brain smart gehirn",
        "🤷" to "shrug idk egal",
        "🤦" to "facepalm",
        "💻" to "laptop computer mac work arbeit",
        "📱" to "phone mobile handy",
        "🐶" to "dog puppy hund",
        "🐱" to "cat kitty katze",
        "🐻" to "bear bär",
        "🐼" to "panda",
        "🐸" to "frog frosch",
        "🦊" to "fox fuchs",
        "🦁" to "lion löwe",
        "🐧" to "penguin pinguin",
        "🦋" to "butterfly schmetterling",
        "🐢" to "turtle schildkröte",
        "🦄" to "unicorn einhorn",
        "🌹" to "rose flower blume",
        "🌸" to "flower blossom blume",
        "🍀" to "clover luck klee glück",
        "🔥" to "fire hot lit flame feuer",
        "⭐" to "star stern",
        "🌟" to "star glow stern",
        "✨" to "sparkles magic glitzer",
        "⚡" to "lightning bolt fast blitz",
        "🌈" to "rainbow regenbogen",
        "☀️" to "sun sunny sonne",
        "🌧️" to "rain regen",
        "❄️" to "snow cold schnee",
        "🍎" to "apple apfel",
        "🍕" to "pizza",
        "🍔" to "burger",
        "🍟" to "fries pommes",
        "🌮" to "taco",
        "🍣" to "sushi",
        "🍰" to "cake kuchen",
        "🎂" to "birthday cake geburtstag torte",
        "🍫" to "chocolate schokolade",
        "☕" to "coffee cafe kaffee",
        "🍺" to "beer bier prost",
        "🍻" to "beers cheers prost bier",
        "🥂" to "champagne cheers prost",
        "🍷" to "wine wein",
        "⚽" to "soccer football fussball",
        "🏀" to "basketball",
        "🎾" to "tennis",
        "🏆" to "trophy win pokal",
        "🎮" to "game gaming controller zocken",
        "🎵" to "music note musik",
        "🎶" to "music notes musik",
        "🚗" to "car auto",
        "✈️" to "plane flight travel flugzeug urlaub",
        "🚀" to "rocket launch fast rakete",
        "🏠" to "house home haus zuhause",
        "🎁" to "gift present geschenk",
        "🎈" to "balloon luftballon",
        "🎉" to "party confetti tada feiern",
        "💸" to "money cash geld",
        "💰" to "money bag rich geld",
        "⏰" to "alarm clock time wecker uhr",
        "📅" to "calendar date termin kalender",
        "📌" to "pin",
        "🔒" to "lock private schloss",
        "🔑" to "key schlüssel",
        "💡" to "idea bulb licht idee",
        "❤️" to "heart love red herz liebe",
        "🩷" to "pink heart rosa herz",
        "🧡" to "orange heart herz",
        "💛" to "yellow heart gelb herz",
        "💚" to "green heart frog grün herz",
        "💙" to "blue heart blau herz",
        "💜" to "purple heart lila herz",
        "🖤" to "black heart schwarz herz",
        "🤍" to "white heart weiß herz",
        "💔" to "broken heart herz",
        "❤️‍🔥" to "fire heart passion",
        "💯" to "100 hundred perfect prozent",
        "✅" to "check yes done ok haken",
        "❌" to "cross no x nein",
        "⚠️" to "warning alert achtung",
        "❓" to "question frage",
        "❗" to "exclamation achtung",
        "🇨🇭" to "switzerland swiss schweiz ch",
        "🇩🇪" to "germany deutschland de",
        "🇦🇹" to "austria österreich at",
        "🇫🇷" to "france frankreich fr",
        "🇮🇹" to "italy italien it",
        "🇪🇸" to "spain spanien es",
        "🇬🇧" to "uk britain england gb",
        "🇺🇸" to "usa america us",
    )

    private data class SearchEntry(val emoji: String, val haystack: String)

    private val searchIndex: List<SearchEntry> by lazy {
        categories.flatMap { cat ->
            val catLower = cat.name.lowercase(java.util.Locale.ROOT)
            cat.emojis.map { emoji ->
                val unicodeName = buildString {
                    var i = 0
                    while (i < emoji.length) {
                        val cp = emoji.codePointAt(i)
                        i += Character.charCount(cp)
                        if (cp == 0xFE0F || cp == 0x200D) continue
                        val n = runCatching { Character.getName(cp) }.getOrNull()
                        if (!n.isNullOrEmpty()) {
                            append(n.lowercase(java.util.Locale.ROOT))
                            append(' ')
                        }
                    }
                }
                val alias = aliases[emoji].orEmpty()
                SearchEntry(emoji, "$alias $unicodeName $catLower")
            }
        }
    }

    /** Fast offline emoji search matching English/German aliases, official Unicode names, and categories. */
    fun search(query: String, limit: Int = 40): List<String> {
        val terms = query.trim().lowercase(java.util.Locale.ROOT).split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (terms.isEmpty()) return emptyList()
        val exact = ArrayList<String>()
        val partial = ArrayList<String>()
        for (entry in searchIndex) {
            if (!terms.all { it in entry.haystack }) continue
            val words = entry.haystack.split(' ')
            val startsWord = terms.all { t -> words.any { it.startsWith(t) } }
            if (startsWord) exact.add(entry.emoji) else partial.add(entry.emoji)
            if (exact.size >= limit) break
        }
        return (exact + partial).distinct().take(limit)
    }

    /** Starter emojis shown in Recent on a fresh install before you've built up your own history, like Gboard. */
    val starterRecents: List<String> = list(
        "😂 ❤️ 🤣 👍 😭 🙏 😘 🥰 😍 😊 🎉 🔥 ✨ 👀 🤔 😅 🥺 🥳 😎 👌 🐸 💯 ✅ 🙌",
    )
}

/**
 * Gboard-style frequency + recency emoji history. Tracks usage counts and order so your most-used
 * emojis rise to the top of the Recent tab while freshly tapped emojis stay near the front.
 */
class EmojiUsage(private val max: Int = 36) {
    data class Stat(val emoji: String, var count: Int, var lastTick: Long)

    private val stats = LinkedHashMap<String, Stat>()
    private var tick: Long = 0L

    fun record(emoji: String) {
        if (emoji.isBlank()) return
        tick++
        val existing = stats[emoji]
        if (existing != null) {
            existing.count++
            existing.lastTick = tick
        } else {
            stats[emoji] = Stat(emoji, 1, tick)
        }
        if (stats.size > max * 2) {
            val keep = ranked(max).toSet()
            stats.keys.retainAll(keep)
        }
    }

    /** Ranked by frequency + recency boost (just-used emojis surface quickly, frequent ones stay at top). */
    fun ranked(limit: Int = max): List<String> {
        if (stats.isEmpty()) return emptyList()
        val now = tick.coerceAtLeast(1L)
        return stats.values
            .sortedByDescending { stat ->
                val age = (now - stat.lastTick).coerceAtLeast(0L)
                val recencyBoost = 12.0 / (1.0 + age * 0.35)
                stat.count * 2.5 + recencyBoost
            }
            .take(limit)
            .map { it.emoji }
    }

    /** User's frequent/recent emojis, padded gently on a fresh install so Recent is immediately useful. */
    fun recentStrip(limit: Int = max): List<String> {
        val own = ranked(limit)
        if (own.size >= 16) return own
        return (own + EmojiData.starterRecents.filter { it !in own }).take(minOf(limit, 24))
    }

    fun encode(): String = stats.values.joinToString("\n") { "${it.emoji}\t${it.count}\t${it.lastTick}" }

    companion object {
        fun decode(raw: String?, legacyRecent: List<String> = emptyList(), max: Int = 36): EmojiUsage {
            val u = EmojiUsage(max)
            if (!raw.isNullOrBlank()) {
                var maxTick = 0L
                raw.lineSequence().forEach { line ->
                    val parts = line.split('\t')
                    if (parts.size == 3) {
                        val e = parts[0]
                        val c = parts[1].toIntOrNull() ?: return@forEach
                        val t = parts[2].toLongOrNull() ?: return@forEach
                        if (e.isNotBlank() && c > 0) {
                            u.stats[e] = Stat(e, c, t)
                            if (t > maxTick) maxTick = t
                        }
                    }
                }
                u.tick = maxTick
                if (u.stats.isNotEmpty()) return u
            }
            // Migrate legacy FIFO recent_emoji list (oldest recorded first so most-recent gets highest tick).
            for (e in legacyRecent.asReversed()) {
                u.record(e)
            }
            return u
        }
    }
}
