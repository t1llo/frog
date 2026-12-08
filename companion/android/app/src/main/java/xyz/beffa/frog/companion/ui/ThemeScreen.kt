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
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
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
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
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
import xyz.beffa.frog.companion.R
import xyz.beffa.frog.companion.keyboard.KeyboardPalettes
import xyz.beffa.frog.companion.keyboard.KeyboardPrefs
import xyz.beffa.frog.companion.keyboard.KeyboardThemeStyle
import xyz.beffa.frog.companion.ui.ThemeCardSpec as Spec

/**
 * The keyboard's Theme page, opened by the keyboard's palette button and from Settings: a gallery of
 * cards, each a small drawing of that theme's keyboard (background, space bar, enter key). Tapping a
 * card stores it at once and moves the check; the keyboard redraws in it on its next start.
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
    val dynamicSwatch = remember(darkPage, dynamicAvailable) {
        if (!dynamicAvailable) {
            null
        } else {
            val p = KeyboardPalettes.dynamicPalette(context, darkPage)
            ThemeCatalog.Swatch(p.background, p.key, p.enterKey)
        }
    }
    val cards = remember(dynamicAvailable) { ThemeCatalog.cards(dynamicAvailable) }
    val pick: (ThemeCatalog.Card) -> Unit = { card ->
        selected = card.id
        prefs?.themeStyle = ThemeCatalog.styleFor(card.id)
    }
    BackHandler(onBack = onBack)

    val scroll = rememberScrollState()
    val titleGone by remember {
        derivedStateOf { scroll.value > (Spec.TITLE_BASELINE_DP * context.resources.displayMetrics.density) }
    }
    val barTitleAlpha by animateFloatAsState(if (titleGone) 1f else 0f, label = "barTitle")

    Column(Modifier.fillMaxSize().background(page.background).statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(Spec.TOP_BAR_DP.dp), verticalAlignment = Alignment.CenterVertically) {
            // Icon centre 31.8 dp from the edge, as on Gboard's page.
            IconButton(onClick = onBack, modifier = Modifier.padding(start = 7.8.dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back", tint = page.backInk, modifier = Modifier.size(26.dp))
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
        Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(scroll)) {
            BaselineText(
                "Theme",
                fonts.title,
                page.title,
                Spec.TITLE_BASELINE_DP.dp,
                Modifier.padding(start = Spec.PAGE_PADDING_DP.dp).semantics { heading() },
            )
            SectionTitle(ThemeCatalog.Section.DEFAULT.title, Spec.FIRST_SECTION_BASELINE_DP.dp, page, fonts)
            Spacer(Modifier.height(Spec.SECTION_TO_CARDS_DP.dp))
            val defaults = cards.filter { it.section == ThemeCatalog.Section.DEFAULT }
            defaults.chunked(Spec.COLUMNS).forEachIndexed { rowIndex, row ->
                if (rowIndex > 0) Spacer(Modifier.height(Spec.LABEL_TO_NEXT_ROW_DP.dp))
                CardRow(row, labelled = true, page, fonts, darkPage, dynamicSwatch, selected, pick)
            }
            Box(Modifier.fillMaxWidth().height(Spec.NEXT_SECTION_BASELINE_DP.dp)) {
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
                    // A 48 dp target around the 27.5 dp circle, which sits centred on the title's letters.
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(
                            top = (Spec.NEXT_SECTION_BASELINE_DP - 6.3f - Spec.CHEVRON_BUTTON_DP / 2 - 24f).dp,
                            end = (Spec.CHEVRON_END_DP + Spec.CHEVRON_BUTTON_DP / 2 - 24f).dp,
                        ),
                )
            }
            AnimatedVisibility(colorsOpen, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) {
                Column {
                    Spacer(Modifier.height(Spec.SECTION_TO_CARDS_DP.dp))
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
 * bundled Google Sans Flex (SIL OFL 1.1): its small-optical-size instance sets wider and a little
 * taller, so it runs half a size smaller and slightly tighter to match the page's letter heights and
 * line lengths.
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
        val tight = (-0.03).em
        ThemeFonts(
            barTitle = TextStyle(fontFamily = flex, fontSize = 21.sp, letterSpacing = tight),
            title = TextStyle(fontFamily = flex, fontSize = (Spec.TITLE_SP - 0.5f).sp, letterSpacing = tight),
            section = TextStyle(fontFamily = flex, fontSize = (Spec.SECTION_SP - 0.5f).sp, letterSpacing = tight),
            label = TextStyle(fontFamily = flex, fontSize = (Spec.LABEL_SP - 1f).sp, letterSpacing = tight),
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
@Composable
private fun ThemeCardView(
    card: ThemeCatalog.Card,
    swatch: ThemeCatalog.Swatch,
    selected: Boolean,
    page: ThemePageColors,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(Spec.CORNER_DP.dp)
    val darkHalf = if (card.split) card.dark else null
    Box(
        Modifier
            .fillMaxWidth()
            .aspectRatio(1f / Spec.ASPECT)
            .clip(shape)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .semantics { contentDescription = card.style.label }
            .drawWithCache {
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
                onDrawBehind {
                    drawRect(ringColor)
                    clipPath(inner) {
                        drawRect(Color(swatch.background))
                        if (darkHalf != null) clipRect(left = w / 2) { drawRect(Color(darkHalf.background)) }
                    }
                    drawRoundRect(Color(swatch.key), pillTopLeft, pillSize, pillCorner)
                    if (darkHalf != null) {
                        clipRect(left = w / 2) { drawRoundRect(Color(darkHalf.key), pillTopLeft, pillSize, pillCorner) }
                    }
                    drawRoundRect(Color((darkHalf ?: swatch).enter), enterTopLeft, enterSize, enterCorner)
                    if (selected) {
                        drawCircle(page.accent, radius = badge / 2, center = center)
                        drawPath(check, page.onAccent, style = checkStroke)
                    }
                }
            },
    )
}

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
            val stroke = 2.2.dp.toPx()
            val hw = 6.5.dp.toPx()
            val hh = 3.3.dp.toPx()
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
