package xyz.beffa.frog.companion.keyboard

/**
 * Every feature the top bar and the expanded features menu (the ⊞ button) can offer. Frog lists
 * only what it can really do: no sticker, GIF or voice slots that would sit greyed out. The entry
 * order is the menu grid's order, Gboard's own: One-handed, Text editing, Floating, Resize, Emoji.
 *
 * [pinnable] tools can be dragged into the top bar; [inMenu] tools get a tile in the menu grid.
 * [MAC] is neither: the round button at the right end of the bar (and of the menu's top row) is
 * always the Mac button, so a Mac tile would only repeat it. [LANGUAGES] is neither too: Gboard's
 * menu has no Languages tile, switching lives on the globe key and the space bar's long-press, and
 * the language settings in Frog's Settings. Both stay tools so they can still be dispatched; a
 * saved bar that pinned Languages gets another tool in that slot on [ToolbarConfig.decode].
 * [UNDO] is pinnable but not in the menu: Gboard's menu has no Undo tile, so it stays only on a bar
 * that pinned it before, until something else is dropped on its slot.
 */
enum class ToolbarTool(val id: String, val label: String, val pinnable: Boolean = true, val inMenu: Boolean = true) {
    ONE_HANDED("one_handed", "One-handed"),
    TEXT_EDITING("text_editing", "Text editing"),
    FLOATING("floating", "Floating"),
    RESIZE("resize", "Resize"),
    EMOJI("emoji", "Emoji"),
    UNDO("undo", "Undo", inMenu = false),
    LANGUAGES("languages", "Languages", pinnable = false, inMenu = false),
    MAC("mac", "Mac", pinnable = false, inMenu = false),
    CLIPBOARD("clipboard", "Clipboard"),
    SETTINGS("settings", "Settings"),
    THEME("theme", "Theme");

    /** False where the tool has nothing to do, so the bar leaves it out instead of greying it. */
    fun availableIn(field: FieldKind): Boolean = when (this) {
        EMOJI -> field == FieldKind.TEXT || field == FieldKind.EMAIL || field == FieldKind.URL
        else -> true
    }

    companion object {
        fun byId(id: String): ToolbarTool? = entries.firstOrNull { it.id == id }
    }
}

/**
 * The tools pinned to the top bar, in order, as Gboard's "hold and drag to customise" menu edits
 * them. Always exactly [SLOTS] distinct pinnable tools; everything else is a tile in the menu grid.
 */
class ToolbarConfig private constructor(val pinned: List<ToolbarTool>) {

    /** The menu grid: every menu tool not in the bar, in the menu's fixed order. */
    val menuTiles: List<ToolbarTool> get() = ToolbarTool.entries.filter { it.inMenu && it !in pinned }

    /** What the idle bar shows for [field]: pinned tools that work there, in pinned order. */
    fun visibleIn(field: FieldKind): List<ToolbarTool> = pinned.filter { it.availableIn(field) }

    /**
     * Drops [tool] on bar slot [slot]. A tool from the grid replaces the slot's tool (which goes back
     * to the grid, unless it has no tile there); a tool already in the bar swaps places. Non-pinnable
     * tools, tools in neither the bar nor the grid, and bad slots are ignored.
     */
    fun drop(tool: ToolbarTool, slot: Int): ToolbarConfig {
        if (!tool.pinnable || slot !in pinned.indices) return this
        val current = pinned.indexOf(tool)
        if (current < 0 && !tool.inMenu) return this
        if (current == slot) return this
        val next = pinned.toMutableList()
        if (current >= 0) {
            next[current] = next[slot]
        }
        next[slot] = tool
        return ToolbarConfig(next)
    }

    fun encode(): String = pinned.joinToString(",") { it.id }

    override fun equals(other: Any?) = other is ToolbarConfig && other.pinned == pinned
    override fun hashCode() = pinned.hashCode()
    override fun toString() = "ToolbarConfig(${encode()})"

    companion object {
        const val SLOTS = 5

        /**
         * Gboard's bar is grid, sticker, GIF, clipboard, settings, theme, mic. Frog keeps clipboard,
         * settings and theme in Gboard's places and fills the two expressive slots with Gboard's own
         * first menu tiles, One-handed and Text editing.
         */
        val DEFAULT = ToolbarConfig(
            listOf(
                ToolbarTool.ONE_HANDED,
                ToolbarTool.TEXT_EDITING,
                ToolbarTool.CLIPBOARD,
                ToolbarTool.SETTINGS,
                ToolbarTool.THEME,
            ),
        )

        /**
         * Reads a saved bar. A pinned Languages tool (retired from the menu) is replaced in its own
         * slot by the first default, then any, pinnable tool not already pinned, so the user's other
         * tools keep their places. An old "mac", unknown and duplicate ids are dropped, as bars saved
         * with "mac" have long been read, and the bar is topped up. Only the bar is saved and the grid is derived from it, so
         * a tool added later (Floating) appears in the grid of every saved bar, and one retired from the
         * grid (Undo) leaves it while a bar that pinned it keeps it. Topping up only uses grid tools.
         */
        fun decode(raw: String?): ToolbarConfig {
            if (raw.isNullOrBlank()) return DEFAULT
            // null marks a retired tool's slot, filled below.
            val slots = ArrayList<ToolbarTool?>(SLOTS)
            for (part in raw.split(',')) {
                if (slots.size >= SLOTS) break
                val tool = ToolbarTool.byId(part.trim()) ?: continue
                when {
                    tool == ToolbarTool.LANGUAGES -> slots.add(null)
                    tool.pinnable && tool !in slots -> slots.add(tool)
                }
            }
            if (slots.none { it != null }) return DEFAULT
            val spare = (DEFAULT.pinned + ToolbarTool.entries)
                .filter { it.pinnable && it.inMenu && it !in slots }
                .distinct()
                .iterator()
            val filled = slots.mapNotNull { it ?: spare.nextOrNull() }.toMutableList()
            while (filled.size < SLOTS) filled.add(spare.nextOrNull() ?: break)
            return ToolbarConfig(filled)
        }

        private fun <T> Iterator<T>.nextOrNull(): T? = if (hasNext()) next() else null
    }
}
