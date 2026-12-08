package xyz.beffa.frog.companion.keyboard

/**
 * Every feature the top bar and the expanded features menu (the ⊞ button) can offer. Frog lists
 * only what it can really do: no sticker, GIF or voice slots that would sit greyed out. The entry
 * order is the menu grid's order, Gboard's own: One-handed, Text editing, Floating, Resize, ...
 *
 * [pinnable] tools can be dragged into the top bar; [inMenu] tools get a tile in the menu grid.
 * [MAC] is neither: the round button at the right end of the bar (and of the menu's top row) is
 * always the Mac button, so a Mac tile would only repeat it. [LANGUAGES] is neither too: Gboard's
 * menu has no Languages tile, switching lives on the globe key and the space bar's long-press, and
 * the language settings in Frog's Settings. Both stay tools so they can still be dispatched; saved
 * bars that pinned them drop them on [ToolbarConfig.decode].
 */
enum class ToolbarTool(val id: String, val label: String, val pinnable: Boolean = true, val inMenu: Boolean = true) {
    ONE_HANDED("one_handed", "One-handed"),
    TEXT_EDITING("text_editing", "Text editing"),
    FLOATING("floating", "Floating"),
    RESIZE("resize", "Resize"),
    EMOJI("emoji", "Emoji"),
    UNDO("undo", "Undo"),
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
     * to the grid); a tool already in the bar swaps places. Non-pinnable tools and bad slots are
     * ignored.
     */
    fun drop(tool: ToolbarTool, slot: Int): ToolbarConfig {
        if (!tool.pinnable || slot !in pinned.indices) return this
        val current = pinned.indexOf(tool)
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
         * Reads a saved bar, dropping unknown, duplicate and non-pinnable ids (an old "mac" or
         * "languages") and topping it up. Only the bar is saved and the grid is derived from it, so a
         * tool added later (Floating) appears in the grid of every saved bar.
         */
        fun decode(raw: String?): ToolbarConfig {
            if (raw.isNullOrBlank()) return DEFAULT
            val saved = raw.split(',')
                .mapNotNull { ToolbarTool.byId(it.trim()) }
                .filter { it.pinnable }
                .distinct()
                .take(SLOTS)
            if (saved.isEmpty()) return DEFAULT
            val filled = saved.toMutableList()
            for (t in DEFAULT.pinned + ToolbarTool.entries) {
                if (filled.size >= SLOTS) break
                if (t.pinnable && t !in filled) filled.add(t)
            }
            return ToolbarConfig(filled)
        }
    }
}
