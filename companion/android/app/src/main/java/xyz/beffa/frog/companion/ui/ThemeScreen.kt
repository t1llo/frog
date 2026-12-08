package xyz.beffa.frog.companion.ui

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.windowInsetsBottomHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import xyz.beffa.frog.companion.R
import xyz.beffa.frog.companion.keyboard.KeyboardPalettes
import xyz.beffa.frog.companion.keyboard.KeyboardPrefs
import xyz.beffa.frog.companion.keyboard.KeyboardThemeStyle
import xyz.beffa.frog.companion.keyboard.MyTheme
import xyz.beffa.frog.companion.keyboard.MyThemeStore
import xyz.beffa.frog.companion.ui.ThemeCardSpec as Spec

/**
 * The keyboard's Theme page, opened by the keyboard's palette button and from Settings: a gallery of
 * cards, each a small drawing of that theme's keyboard (background, space bar, enter key). Tapping a
 * card stores it at once and moves the check; the keyboard redraws in it on its next start.
 * "My themes" leads with Gboard's "+" card, which opens a small editor (background, keys and accent
 * swatches over a live card) that saves the user's own solid theme; touch and hold one to delete it.
 *
 * Laid out after Gboard's Theme page (see [ThemeCardSpec]) in the page's own Material You colours,
 * not Frog's app colours, so it reads as the keyboard's settings.
 */
@Composable
fun ThemeScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val preview = LocalInspectionMode.current
    val prefs = remember { if (preview) null else KeyboardPrefs(context) }
    val dynamicAvailable = Build.VERSION.SDK_INT >= 31 && !preview
    val darkPage = isSystemInDarkTheme()
    val page = rememberThemePageColors(context, darkPage, dynamicAvailable)
    val fonts = rememberThemeFonts(preview)
    var selected by remember {
        mutableStateOf(ThemeCatalog.selectedId(prefs?.themeStyle ?: KeyboardThemeStyle.DYNAMIC, dynamicAvailable))
    }
    var colorsOpen by rememberSaveable { mutableStateOf(true) }
    val myStore = remember { if (preview) null else MyThemeStore(context) }
    var myThemes by remember { mutableStateOf(myStore?.all().orEmpty()) }
    var editing by rememberSaveable { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<KeyboardThemeStyle?>(null) }
    val dynamicSwatch = remember(darkPage, dynamicAvailable) {
        if (!dynamicAvailable) {
            null
        } else {
            ThemeCatalog.swatchOf(KeyboardThemeStyle.DYNAMIC, KeyboardPalettes.dynamicPalette(context, darkPage), darkPage)
        }
    }
    val cards = remember(dynamicAvailable) { ThemeCatalog.cards(dynamicAvailable) }
    val pick: (ThemeCatalog.Card) -> Unit = { card ->
        selected = card.id
        prefs?.themeStyle = ThemeCatalog.styleFor(card.id)
    }
    val myCards = remember(myThemes) { ThemeCatalog.myCards(myThemes) }
    val canAdd = myStore == null || myThemes.size < KeyboardThemeStyle.MY_SLOTS.size
    BackHandler(onBack = onBack)

    if (editing) {
        MyThemeEditor(
            page = page,
            fonts = fonts,
            onDismiss = { editing = false },
            onSave = { theme ->
                editing = false
                val slot = myStore?.add(theme)
                if (slot != null) {
                    myThemes = myStore.all()
                    selected = slot.id
                    prefs?.themeStyle = slot
                }
            },
        )
    }
    deleting?.let { slot ->
        DeleteMyThemeDialog(
            page = page,
            fonts = fonts,
            onDismiss = { deleting = null },
            onDelete = {
                deleting = null
                myStore?.remove(slot)
                myThemes = myStore?.all().orEmpty()
                val stored = ThemeCatalog.styleFor(selected)
                val next = ThemeCatalog.afterDelete(stored, slot)
                if (next != stored) {
                    prefs?.themeStyle = next
                    selected = ThemeCatalog.selectedId(next, dynamicAvailable)
                }
            },
        )
    }

    val scroll = rememberScrollState()
    val titleGone by remember {
        derivedStateOf { scroll.value > (Spec.TITLE_BASELINE_DP * context.resources.displayMetrics.density) }
    }
    val barTitleAlpha by animateFloatAsState(if (titleGone) 1f else 0f, label = "barTitle")
    // The scrollbar ([ThemeScrollbar]): shown on open and while the page moves, then faded out.
    val thumbColor = remember(page, darkPage) {
        Color(ThemeScrollbar.color(page.background.toArgb(), page.label.toArgb(), darkPage))
    }
    val thumbFade = remember { ThemeScrollbar.Fade() }
    val thumbAlpha = remember { mutableFloatStateOf(1f) }
    LaunchedEffect(scroll) {
        thumbFade.open(withFrameMillis { it }, scroll.value)
        snapshotFlow { scroll.value to scroll.isScrollInProgress }.collectLatest { (value, moving) ->
            thumbFade.update(withFrameMillis { it }, value, moving)
            // Frame time throughout, so the waits and the fade share the model's clock.
            while (true) {
                val now = withFrameMillis { it }
                thumbAlpha.floatValue = thumbFade.alpha(now)
                val next = thumbFade.next(now)
                if (next == ThemeScrollbar.Fade.SETTLED) break
                if (next > 0L) delay(next)
            }
        }
    }

    Column(Modifier.fillMaxSize().background(page.background).statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(Spec.TOP_BAR_DP.dp), verticalAlignment = Alignment.CenterVertically) {
            // A 24 dp arrow centred 27.8 dp from the edge, as on Gboard's page.
            IconButton(onClick = onBack, modifier = Modifier.padding(start = (Spec.BACK_CENTER_DP - 24f).dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back", tint = page.backInk, modifier = Modifier.size(Spec.BACK_ICON_DP.dp))
            }
            // The small title shows once the large one has scrolled away, as a collapsing bar does.
            if (barTitleAlpha > 0f) {
                Text(
                    "Theme",
                    style = fonts.barTitle,
                    color = page.title,
                    maxLines = 1,
                    modifier = Modifier.padding(start = 12.dp).graphicsLayer { alpha = barTitleAlpha },
                )
            }
        }
        Column(
            Modifier
                .fillMaxWidth()
                .weight(1f)
                // Drawn before the scroll, so in the visible area's own coordinates.
                .drawWithContent {
                    drawContent()
                    val alpha = thumbAlpha.floatValue
                    val max = scroll.maxValue
                    if (alpha <= 0f || max <= 0 || max == Int.MAX_VALUE) return@drawWithContent
                    val viewport = size.height
                    val content = viewport + max
                    val trackTop = ThemeScrollbar.TRACK_TOP_DP.dp.toPx()
                    val length = ThemeScrollbar.thumbLength(viewport, content, trackTop)
                    if (length <= 0f) return@drawWithContent
                    val top = ThemeScrollbar.thumbTop(viewport, content, scroll.value.toFloat(), trackTop, length)
                    val w = ThemeScrollbar.WIDTH_DP.dp.toPx()
                    drawRect(thumbColor, topLeft = Offset(size.width - w, top), size = Size(w, length), alpha = alpha)
                }
                .verticalScroll(scroll),
        ) {
            BaselineText(
                "Theme",
                fonts.title,
                page.title,
                Spec.TITLE_BASELINE_DP.dp,
                // Its 'T' inks at x = 73 px, 2 px left of the page padding plus the letter's spacing.
                Modifier.padding(start = (Spec.PAGE_PADDING_DP - 2f / 3f).dp).semantics { heading() },
            )
            // My themes: Gboard's "+" card first, then the user's own themes.
            SectionTitle(ThemeCatalog.Section.MINE.title, Spec.FIRST_SECTION_BASELINE_DP.dp, page, fonts)
            Spacer(Modifier.height(Spec.SECTION_TO_CARDS_DP.dp))
            val mine: List<ThemeCatalog.Card?> = (if (canAdd) listOf(null) else emptyList<ThemeCatalog.Card?>()) + myCards
            mine.chunked(Spec.COLUMNS).forEachIndexed { rowIndex, row ->
                if (rowIndex > 0) Spacer(Modifier.height(Spec.GUTTER_DP.dp))
                MyThemesRow(
                    row = row,
                    page = page,
                    selected = selected,
                    onAdd = { editing = true },
                    onPick = pick,
                    onDelete = { deleting = it.style },
                )
            }
            SectionTitle(ThemeCatalog.Section.DEFAULT.title, Spec.MINE_TO_DEFAULT_BASELINE_DP.dp, page, fonts)
            Spacer(Modifier.height(Spec.SECTION_TO_CARDS_DP.dp))
            val defaults = cards.filter { it.section == ThemeCatalog.Section.DEFAULT }
            defaults.chunked(Spec.COLUMNS).forEachIndexed { rowIndex, row ->
                if (rowIndex > 0) Spacer(Modifier.height(Spec.LABEL_TO_NEXT_ROW_DP.dp))
                CardRow(row, labelled = true, page, fonts, darkPage, dynamicSwatch, selected, pick)
            }
            // The row reaches down to the first Colors cards, so the 48 dp button around the chevron
            // fits inside it: a shorter row squeezed the button and lifted the chevron 29 px.
            Box(Modifier.fillMaxWidth().height((Spec.NEXT_SECTION_BASELINE_DP + Spec.SECTION_TO_CARDS_DP).dp)) {
                BaselineText(
                    ThemeCatalog.Section.COLORS.title,
                    fonts.section,
                    page.accent,
                    Spec.NEXT_SECTION_BASELINE_DP.dp,
                    Modifier.padding(start = Spec.PAGE_PADDING_DP.dp).semantics { heading() },
                )
                CollapseButton(
                    open = colorsOpen,
                    page = page,
                    onClick = { colorsOpen = !colorsOpen },
                    // A 48 dp target around the 24 dp circle, on the title's row as on Gboard.
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(
                            top = (Spec.NEXT_SECTION_BASELINE_DP - Spec.CHEVRON_ABOVE_BASELINE_DP - 24f).dp,
                            end = (Spec.CHEVRON_END_DP + Spec.CHEVRON_BUTTON_DP / 2 - 24f).dp,
                        ),
                )
            }
            AnimatedVisibility(colorsOpen, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) {
                Column {
                    cards.filter { it.section == ThemeCatalog.Section.COLORS }.chunked(Spec.COLUMNS).forEachIndexed { rowIndex, row ->
                        if (rowIndex > 0) Spacer(Modifier.height(Spec.GUTTER_DP.dp))
                        CardRow(row, labelled = false, page, fonts, darkPage, dynamicSwatch, selected, pick)
                    }
                }
            }
            Spacer(Modifier.height(32.dp))
            Spacer(Modifier.windowInsetsBottomHeight(WindowInsets.navigationBars))
        }
    }
}

/** The page's colours: Material You's on Android 12+, otherwise the baseline tones Gboard's page shows. */
@Immutable
internal data class ThemePageColors(
    val background: Color,
    val title: Color,
    val accent: Color,
    val onAccent: Color,
    val label: Color,
    val ring: Color,
    val chevronFill: Color,
    val chevronInk: Color,
    val backInk: Color,
)

@Composable
private fun rememberThemePageColors(context: Context, dark: Boolean, dynamic: Boolean): ThemePageColors = remember(dark, dynamic) {
    if (dynamic) {
        val s = if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        ThemePageColors(
            background = s.surfaceContainer,
            title = s.onSurface,
            accent = s.primary,
            onAccent = s.onPrimary,
            label = s.onSurfaceVariant,
            ring = s.surfaceContainerHighest,
            chevronFill = s.surfaceContainerHighest,
            chevronInk = s.onSurface,
            backInk = s.onSurfaceVariant,
        )
    } else if (dark) {
        ThemePageColors(
            background = Color(0xFF1E1F25), title = Color(0xFFE2E2E9), accent = Color(0xFFB0C6FF),
            onAccent = Color(0xFF152E60), label = Color(0xFFC5C6D0), ring = Color(0xFF33343A),
            chevronFill = Color(0xFF33343A), chevronInk = Color(0xFFE2E2E9), backInk = Color(0xFFC5C6D0),
        )
    } else {
        ThemePageColors(
            background = Color(0xFFEEEDF4), title = Color(0xFF1A1B20), accent = Color(0xFF475D92),
            onAccent = Color(0xFFFFFFFF), label = Color(0xFF44464F), ring = Color(0xFFE2E2E9),
            chevronFill = Color(0xFFE2E2E9), chevronInk = Color(0xFF1A1B20), backInk = Color(0xFF44464F),
        )
    }
}

internal class ThemeFonts(val barTitle: TextStyle, val title: TextStyle, val section: TextStyle, val label: TextStyle)

/**
 * The phone's Google Sans when it has one (Pixel), at the sizes Gboard's page uses. Otherwise the
 * bundled Google Sans Flex (SIL OFL 1.1), set to Gboard's letter heights and line lengths in the
 * capture: the title wider than Flex sets it ("Theme" 256 px), section titles tighter ("Default"
 * 134 px), and the cards' labels a size smaller and tracked out ([ThemeCardSpec.FLEX_LABEL_SP]).
 */
@Composable
private fun rememberThemeFonts(preview: Boolean): ThemeFonts = remember {
    fun system(name: String): FontFamily? {
        if (preview) return null
        val face = android.graphics.Typeface.create(name, android.graphics.Typeface.NORMAL)
        return if (face == android.graphics.Typeface.DEFAULT) null else FontFamily(androidx.compose.ui.text.font.Typeface(face))
    }
    val display = system("google-sans")
    val text = system("google-sans-text")
    if (display != null && text != null) {
        ThemeFonts(
            barTitle = TextStyle(fontFamily = display, fontSize = 22.sp),
            title = TextStyle(fontFamily = display, fontSize = Spec.TITLE_SP.sp),
            section = TextStyle(fontFamily = display, fontSize = Spec.SECTION_SP.sp),
            label = TextStyle(fontFamily = text, fontSize = Spec.LABEL_SP.sp),
        )
    } else {
        val flex = FontFamily(Font(R.font.google_sans_flex_regular))
        ThemeFonts(
            barTitle = TextStyle(fontFamily = flex, fontSize = 21.sp, letterSpacing = (-0.03).em),
            title = TextStyle(fontFamily = flex, fontSize = Spec.TITLE_SP.sp, letterSpacing = 0.035.em),
            section = TextStyle(fontFamily = flex, fontSize = (Spec.SECTION_SP + 0.1f).sp, letterSpacing = (-0.02).em),
            label = TextStyle(fontFamily = flex, fontSize = Spec.FLEX_LABEL_SP.sp, letterSpacing = Spec.FLEX_LABEL_TRACKING_EM.em),
        )
    }
}

@Composable
private fun SectionTitle(title: String, baseline: Dp, page: ThemePageColors, fonts: ThemeFonts) {
    BaselineText(
        title,
        fonts.section,
        page.accent,
        baseline,
        Modifier.padding(start = Spec.PAGE_PADDING_DP.dp).semantics { heading() },
    )
}

/**
 * One line of text whose box ends on its baseline, [baseline] below the box's top, so the page's
 * baseline-to-baseline rhythm can be written down directly. Descenders draw into the space below.
 */
@Composable
private fun BaselineText(
    text: String,
    style: TextStyle,
    color: Color,
    baseline: Dp,
    modifier: Modifier = Modifier,
    textAlign: TextAlign? = null,
) {
    Text(
        text,
        style = style,
        color = color,
        maxLines = 1,
        softWrap = false,
        textAlign = textAlign,
        modifier = modifier.layout { measurable, constraints ->
            val placeable = measurable.measure(constraints.copy(minHeight = 0, maxHeight = Constraints.Infinity))
            val first = placeable[FirstBaseline]
            val textBaseline = if (first == androidx.compose.ui.layout.AlignmentLine.Unspecified) placeable.height else first
            val height = baseline.roundToPx()
            layout(placeable.width, height) { placeable.place(0, height - textBaseline) }
        },
    )
}

@Composable
private fun CardRow(
    row: List<ThemeCatalog.Card>,
    labelled: Boolean,
    page: ThemePageColors,
    fonts: ThemeFonts,
    darkPage: Boolean,
    dynamicSwatch: ThemeCatalog.Swatch?,
    selected: String,
    onPick: (ThemeCatalog.Card) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = Spec.PAGE_PADDING_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(Spec.GUTTER_DP.dp),
    ) {
        for (column in 0 until Spec.COLUMNS) {
            val card = row.getOrNull(column)
            Column(Modifier.weight(1f)) {
                if (card != null) {
                    val swatch = if (card.style == KeyboardThemeStyle.DYNAMIC && dynamicSwatch != null) dynamicSwatch else card.swatch(darkPage)
                    ThemeCardView(card, swatch, card.id == selected, page) { onPick(card) }
                    if (labelled && card.label != null) {
                        BaselineText(
                            card.label,
                            fonts.label,
                            page.label,
                            Spec.LABEL_BASELINE_DP.dp,
                            Modifier.fillMaxWidth(),
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            }
        }
    }
}

/**
 * A theme card: a ring (the accent when chosen), and inside it the theme's keyboard in miniature,
 * its background with a space bar in the key colour and an enter key in the enter colour. System
 * Auto is drawn half light, half dark. The chosen card carries a check badge in its middle.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ThemeCardView(
    card: ThemeCatalog.Card,
    swatch: ThemeCatalog.Swatch,
    selected: Boolean,
    page: ThemePageColors,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(Spec.CORNER_DP.dp)
    val darkHalf = if (card.split) card.dark else null
    Box(
        Modifier
            .fillMaxWidth()
            .aspectRatio(1f / Spec.ASPECT)
            .clip(shape)
            .then(
                if (onLongClick == null) {
                    Modifier.selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
                } else {
                    // My themes: touch and hold offers to delete.
                    Modifier
                        .combinedClickable(role = Role.RadioButton, onLongClickLabel = "Delete", onLongClick = onLongClick, onClick = onClick)
                        .semantics { this.selected = selected }
                },
            )
            .semantics { contentDescription = card.style.label }
            .themeThumbnail(swatch, darkHalf, selected, page),
    )
}

/** A theme card's drawing: the ring, the keyboard in miniature and, when chosen, the check badge. */
private fun Modifier.themeThumbnail(
    swatch: ThemeCatalog.Swatch,
    darkHalf: ThemeCatalog.Swatch?,
    selected: Boolean,
    page: ThemePageColors,
    /** The editor's live card letters its space bar in the keys' ink, so a poor pairing shows. */
    keyInk: Int? = null,
): Modifier = drawWithCache {
    val ring = Spec.RING_DP.dp.toPx()
    val corner = Spec.CORNER_DP.dp.toPx()
    val w = size.width
    val h = size.height
    val inner = Path().apply {
        addRoundRect(RoundRect(ring, ring, w - ring, h - ring, CornerRadius((corner - ring).coerceAtLeast(0f))))
    }
    val pillTopLeft = Offset(w * Spec.PILL_LEFT, h * Spec.PILL_TOP)
    val pillSize = Size(w * (Spec.PILL_RIGHT - Spec.PILL_LEFT), h * (Spec.PILL_BOTTOM - Spec.PILL_TOP))
    val pillCorner = CornerRadius(Spec.PILL_CORNER_DP.dp.toPx())
    val enterTopLeft = Offset(w * Spec.ENTER_LEFT, h * Spec.ENTER_TOP)
    val enterSize = Size(w * (Spec.ENTER_RIGHT - Spec.ENTER_LEFT), h * (Spec.ENTER_BOTTOM - Spec.ENTER_TOP))
    val enterCorner = CornerRadius(enterSize.height / 2)
    val badge = w * Spec.BADGE_DIAMETER
    val center = Offset(w / 2, h / 2)
    // The check, drawn in a 24-unit box 0.62 of the badge wide.
    val unit = badge * 0.62f / 24f
    val check = Path().apply {
        moveTo(center.x + (4.6f - 12f) * unit, center.y + (12.4f - 12f) * unit)
        lineTo(center.x + (9.3f - 12f) * unit, center.y + (17f - 12f) * unit)
        lineTo(center.x + (19.4f - 12f) * unit, center.y + (6.9f - 12f) * unit)
    }
    val checkStroke = Stroke(width = 2.5f * unit, cap = StrokeCap.Round, join = StrokeJoin.Round)
    val ringColor = if (selected) page.accent.copy(alpha = Spec.SELECTED_RING_ALPHA) else page.ring
    val letters = keyInk?.let { ink ->
        android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            color = ink
            textAlign = android.graphics.Paint.Align.CENTER
            textSize = pillSize.height * 0.62f
        }
    }
    val lettersBaseline = letters?.let { pillTopLeft.y + pillSize.height / 2f - (it.ascent() + it.descent()) / 2f } ?: 0f
    onDrawBehind {
        drawRect(ringColor)
        clipPath(inner) {
            drawRect(Color(swatch.background))
            if (darkHalf != null) clipRect(left = w / 2) { drawRect(Color(darkHalf.background)) }
        }
        drawRoundRect(Color(swatch.bar), pillTopLeft, pillSize, pillCorner)
        if (darkHalf != null) {
            clipRect(left = w / 2) { drawRoundRect(Color(darkHalf.bar), pillTopLeft, pillSize, pillCorner) }
        }
        drawRoundRect(Color((darkHalf ?: swatch).enter), enterTopLeft, enterSize, enterCorner)
        if (letters != null) {
            drawContext.canvas.nativeCanvas.drawText("abc", pillTopLeft.x + pillSize.width / 2f, lettersBaseline, letters)
        }
        if (selected) {
            drawCircle(page.accent, radius = badge / 2, center = center)
            drawPath(check, page.onAccent, style = checkStroke)
        }
    }
}

/** The "My themes" cards of one row: the "+" card (a null entry) and the user's own themes. */
@Composable
private fun MyThemesRow(
    row: List<ThemeCatalog.Card?>,
    page: ThemePageColors,
    selected: String,
    onAdd: () -> Unit,
    onPick: (ThemeCatalog.Card) -> Unit,
    onDelete: (ThemeCatalog.Card) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = Spec.PAGE_PADDING_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(Spec.GUTTER_DP.dp),
    ) {
        for (column in 0 until Spec.COLUMNS) {
            Box(Modifier.weight(1f)) {
                if (column < row.size) {
                    val card = row[column]
                    if (card == null) {
                        AddThemeCard(page, onAdd)
                    } else {
                        ThemeCardView(card, card.light, card.id == selected, page, onLongClick = { onDelete(card) }) { onPick(card) }
                    }
                }
            }
        }
    }
}

/** Gboard's "+" card: an accent ring around the page colour with a plus in its middle. */
@Composable
private fun AddThemeCard(page: ThemePageColors, onClick: () -> Unit) {
    Box(
        Modifier
            .fillMaxWidth()
            .aspectRatio(1f / Spec.ASPECT)
            .clip(RoundedCornerShape(Spec.CORNER_DP.dp))
            .clickable(role = Role.Button, onClickLabel = "Make a theme", onClick = onClick)
            .semantics { contentDescription = "New theme" }
            .drawWithCache {
                val ring = Spec.RING_DP.dp.toPx()
                val corner = Spec.CORNER_DP.dp.toPx()
                val inner = Path().apply {
                    addRoundRect(
                        RoundRect(ring, ring, size.width - ring, size.height - ring, CornerRadius((corner - ring).coerceAtLeast(0f))),
                    )
                }
                val arm = Spec.PLUS_DP.dp.toPx() / 2f
                val bar = Spec.PLUS_BAR_DP.dp.toPx() / 2f
                val c = Offset(size.width / 2f, size.height / 2f)
                onDrawBehind {
                    drawRect(page.accent)
                    clipPath(inner) { drawRect(page.background) }
                    drawRect(page.accent, Offset(c.x - arm, c.y - bar), Size(arm * 2f, bar * 2f))
                    drawRect(page.accent, Offset(c.x - bar, c.y - arm), Size(bar * 2f, arm * 2f))
                }
            },
    )
}

/**
 * The "+" card's editor: a live card over three rows of swatches (background, keys, accent); Save
 * adds the theme to My themes and chooses it.
 */
@Composable
private fun MyThemeEditor(page: ThemePageColors, fonts: ThemeFonts, onDismiss: () -> Unit, onSave: (MyTheme) -> Unit) {
    var background by rememberSaveable { mutableIntStateOf(MyThemeOptions.start.background) }
    var key by rememberSaveable { mutableIntStateOf(MyThemeOptions.start.key) }
    var accent by rememberSaveable { mutableIntStateOf(MyThemeOptions.start.accent) }
    // Only keys that read on the chosen background are offered ([MyThemeOptions.keysFor]).
    val theme = MyThemeOptions.fit(MyTheme(background, key, accent))
    val swatch = ThemeCatalog.swatchOf(theme)
    val keyInk = remember(theme) { KeyboardPalettes.customPalette(theme).ink }
    ThemeDialog(page, onDismiss) {
        Text("New theme", style = fonts.section, color = page.title)
        Spacer(Modifier.height(16.dp))
        Box(Modifier.fillMaxWidth(0.5f).align(Alignment.CenterHorizontally)) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .aspectRatio(1f / Spec.ASPECT)
                    .clip(RoundedCornerShape(Spec.CORNER_DP.dp))
                    .semantics { contentDescription = "Preview" }
                    .themeThumbnail(swatch, null, selected = false, page = page, keyInk = keyInk),
            )
        }
        SwatchRow("Background", MyThemeOptions.backgrounds, background, page, fonts) {
            background = it
            key = MyThemeOptions.fit(MyTheme(it, key, accent)).key
        }
        SwatchRow("Keys", MyThemeOptions.keysFor(background), theme.key, page, fonts) { key = it }
        SwatchRow("Accent", MyThemeOptions.accents, accent, page, fonts) { accent = it }
        Spacer(Modifier.height(20.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDismiss) { Text("Cancel", color = page.accent) }
            TextButton(onClick = { onSave(theme) }) { Text("Save", color = page.accent) }
        }
    }
}

/** One labelled row of colour swatches; the chosen one carries an accent ring. */
@Composable
private fun SwatchRow(title: String, colors: List<Int>, chosen: Int, page: ThemePageColors, fonts: ThemeFonts, onPick: (Int) -> Unit) {
    Spacer(Modifier.height(16.dp))
    Text(title, style = fonts.label, color = page.label)
    Spacer(Modifier.height(8.dp))
    colors.chunked(SWATCHES_PER_ROW).forEachIndexed { rowIndex, row ->
        if (rowIndex > 0) Spacer(Modifier.height(8.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            for (color in row) {
                val on = color == chosen
                Box(
                    Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .selectable(selected = on, role = Role.RadioButton) { onPick(color) }
                        .semantics { contentDescription = "$title #%06X".format(color and 0xFFFFFF) }
                        .drawWithCache {
                            val ringWidth = 3.dp.toPx()
                            onDrawBehind {
                                drawCircle(page.ring)
                                drawCircle(Color(color), radius = size.minDimension / 2f - 1.dp.toPx())
                                if (on) {
                                    drawCircle(page.accent, radius = size.minDimension / 2f - ringWidth / 2f, style = Stroke(ringWidth))
                                    drawCircle(page.background, radius = size.minDimension / 2f - ringWidth * 1.5f, style = Stroke(ringWidth / 1.5f))
                                }
                            }
                        },
                )
            }
        }
    }
}

/** Asks before a My themes card goes. */
@Composable
private fun DeleteMyThemeDialog(page: ThemePageColors, fonts: ThemeFonts, onDismiss: () -> Unit, onDelete: () -> Unit) {
    ThemeDialog(page, onDismiss) {
        Text("Delete this theme?", style = fonts.section, color = page.title)
        Spacer(Modifier.height(12.dp))
        Text("It leaves My themes. If the keyboard uses it, it goes back to Dynamic Color.", style = fonts.label, color = page.label)
        Spacer(Modifier.height(16.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDismiss) { Text("Cancel", color = page.accent) }
            TextButton(onClick = onDelete) { Text("Delete", color = page.accent) }
        }
    }
}

/** A dialog in the Theme page's own colours. */
@Composable
private fun ThemeDialog(page: ThemePageColors, onDismiss: () -> Unit, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(28.dp))
                .background(page.background)
                .verticalScroll(rememberScrollState())
                .padding(24.dp),
            content = content,
        )
    }
}

private const val SWATCHES_PER_ROW = 6

/** The Colors section's round collapse button with its chevron; points down while the section is open. */
@Composable
private fun CollapseButton(open: Boolean, page: ThemePageColors, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val turn by animateFloatAsState(if (open) 0f else 180f, label = "chevron")
    Box(
        modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(role = Role.Button, onClickLabel = if (open) "Collapse" else "Expand", onClick = onClick)
            .semantics { contentDescription = if (open) "Hide colours" else "Show colours" },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(Spec.CHEVRON_BUTTON_DP.dp).rotate(turn)) {
            drawCircle(page.chevronFill)
            val stroke = Spec.CHEVRON_STROKE_DP.dp.toPx()
            val hw = Spec.CHEVRON_HALF_WIDTH_DP.dp.toPx()
            val hh = Spec.CHEVRON_HALF_HEIGHT_DP.dp.toPx()
            val c = center
            drawLine(page.chevronInk, Offset(c.x - hw, c.y - hh), Offset(c.x, c.y + hh), stroke, StrokeCap.Round)
            drawLine(page.chevronInk, Offset(c.x + hw, c.y - hh), Offset(c.x, c.y + hh), stroke, StrokeCap.Round)
        }
    }
}

// Previews --------------------------------------------------------------------------------------------

@Preview(name = "Theme, light", widthDp = 411, heightDp = 919, showBackground = true)
@Composable
fun ThemeScreenPreviewLight() = FrogTheme(dark = false) { ThemeScreen(onBack = {}) }

@Preview(name = "Theme, dark", widthDp = 411, heightDp = 919, showBackground = true, uiMode = Configuration.UI_MODE_NIGHT_YES)
@Composable
fun ThemeScreenPreviewDark() = FrogTheme(dark = true) { ThemeScreen(onBack = {}) }
