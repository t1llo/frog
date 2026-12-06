public import SwiftUI
public import QuartzCore

/// Frog's design tokens: sizes, radii, spacing and colours. A view never invents its own.
///
/// Corners nest: a shape inside another has the outer radius minus the gap between them, so both curves share one
/// centre. Every row, field and highlight is `controlRadius`; each container is that plus the gap its content keeps
/// from its edge.
public enum FrogStyle {
    // MARK: Radii

    /// Key caps, badges, colour swatches: small marks inside a control.
    public static let smallRadius: CGFloat = 4
    /// Rows and their highlight, fields, menu rows, symbol tiles and blocks inside a card or popup.
    public static let controlRadius: CGFloat = 10
    /// The gap between a card's edge and the rows of a list inside it.
    public static let listInset: CGFloat = 4
    /// Cards, grouped settings, lists and previews.
    public static let cardRadius: CGFloat = controlRadius + listInset
    /// The gap between a popup's edge and its search field, rows and blocks.
    public static let panelInset: CGFloat = 8
    /// Popups, menus and floating panels.
    public static let panelRadius: CGFloat = controlRadius + panelInset
    /// The gap between a popup's edge and a card inside it, and between two such cards.
    public static let panelCardInset: CGFloat = panelRadius - cardRadius
    public static let panelCardGap: CGFloat = panelCardInset
    /// The settings window's corner as macOS 26 draws a window with a toolbar.
    public static let windowRadius: CGFloat = 26
    /// How far the settings window's sidebar panel floats in from the window's edges.
    public static let sidebarInset: CGFloat = 8
    /// The sidebar panel, concentric with the window's corner.
    public static let sidebarRadius: CGFloat = windowRadius - sidebarInset
    /// The gap between the sidebar's edge and its rows: the rows' highlight starts 18 in from the window's edge.
    public static let sidebarRowInset: CGFloat = 18 - sidebarInset
    /// Small floating status pills, 36 points tall.
    public static let pillRadius: CGFloat = 18

    // MARK: Sizes

    /// Dropdowns, fields, search boxes and segmented controls.
    public static let controlHeight: CGFloat = 28
    /// Buttons everywhere, and the same controls in popups, panel headers and dense rows.
    public static let compactHeight: CGFloat = 24
    /// The value field of every number stepper.
    public static let numberFieldWidth: CGFloat = 64
    /// The least height of a `FrogRow`: a 28-point control with `space6` above and below.
    public static let rowHeight: CGFloat = controlHeight + 2 * space6
    /// A row of a menu-bar popup's card: denser than a settings row.
    public static let menuRowHeight: CGFloat = 30
    /// Where a row's icon or text starts and its control ends inside any card.
    public static let rowInset: CGFloat = cardPadding
    /// A row of the settings window's sidebar.
    public static let sidebarRowHeight: CGFloat = 28
    /// The gap between the sidebar's groups.
    public static let sidebarGroupGap: CGFloat = space10
    /// A group's header in the sidebar.
    public static let sidebarHeaderHeight: CGFloat = 18
    public static let sidebarWidth: CGFloat = 212
    /// The bar above a page that holds its title, subtitle and actions.
    public static let toolbarHeight: CGFloat = 60
    /// How far below the toolbar its veil fades out over a scrolled page.
    public static let toolbarFade: CGFloat = space12
    /// Space around a page's content and between its sections.
    public static let pagePadding: CGFloat = 20
    /// The fade over a page's bottom edge while its content runs on below.
    public static let pageBottomFade: CGFloat = space16 * 2
    public static let sectionSpacing: CGFloat = 30
    /// Where content starts inside a card, a section card, and a popup's header, body and footer.
    public static let cardPadding: CGFloat = 14
    public static let rowPadding: CGFloat = cardPadding - listInset
    /// Space around a sheet's content, its header and its buttons.
    public static let sheetPadding: CGFloat = 20
    /// The widest a settings page's column grows.
    public static let pageWidth: CGFloat = 720
    /// Dashboards, tables and grids.
    public static let wideWidth: CGFloat = 1080
    /// How a disabled control is drawn: its normal look, faded.
    public static let disabledOpacity: Double = 0.6

    // MARK: Spacing scale

    /// 2 between a title and its caption, 4 inside a label, 6 and 8 between controls, 10 between blocks inside a
    /// card, 12 between a row's icon, text and control, 16 between groups.
    public static let space2: CGFloat = 2
    public static let space4: CGFloat = 4
    public static let space6: CGFloat = 6
    public static let space8: CGFloat = 8
    public static let space10: CGFloat = 10
    public static let space12: CGFloat = 12
    public static let space16: CGFloat = 16

    // MARK: Colours

    @MainActor private static var colors: FrogColors { FrogAppearance.shared.colors }

    /// The window's background.
    @MainActor public static var canvas: Color { colors.canvas }
    /// The theme's opaque sidebar colour.
    @MainActor public static var opaqueSidebar: Color { colors.sidebarOpaque }
    /// The settings window's sidebar panel: a thin layer of the text colour over the canvas.
    @MainActor public static var sidebar: Color { colors.sidebar }
    /// Popovers and dropdown lists.
    @MainActor public static var surface: Color { colors.surface }
    @MainActor public static var inset: Color { colors.inset }
    @MainActor public static var border: Color { colors.border }
    /// Text.
    @MainActor public static var ink: Color { colors.ink }
    /// Secondary text: captions, subtitles, hints. Every theme's keeps at least 4.5:1 on its cards.
    @MainActor public static var muted: Color { colors.muted }
    /// A text field's placeholder, a step lighter than `muted`.
    @MainActor public static var placeholder: Color { colors.placeholder }
    /// The one colour of selection, primary actions and switches.
    @MainActor public static var accent: Color { colors.accent }
    @MainActor public static var accentSoft: Color { colors.accentSoft }
    /// The accent as text, eased until it reads at 4.5:1.
    @MainActor public static var accentText: Color { colors.accentText }
    /// Text and symbols on an accent fill.
    @MainActor public static var onAccent: Color { colors.onAccent }
    @MainActor public static var good: Color { colors.good }
    @MainActor public static var warning: Color { colors.warning }
    @MainActor public static var critical: Color { colors.critical }
    /// A hovered row or control.
    @MainActor public static var hover: Color { colors.hover }
    /// A control held down.
    @MainActor public static var pressed: Color { colors.pressed }
    /// Cards and section cards.
    @MainActor public static var card: Color { colors.card }
    /// Buttons, fields, dropdowns and search boxes: one step above a card.
    @MainActor public static var control: Color { colors.control }
    /// The empty part of a meter.
    @MainActor public static var track: Color { colors.track }
    @MainActor public static var separator: Color { colors.separator }
    /// The faint edge of a pane or popup.
    @MainActor public static var hairline: Color { colors.hairline }
    /// What is chosen: a neutral raised layer.
    @MainActor public static var selection: Color { colors.selection }
    @MainActor public static var sidebarSelection: Color { colors.selection }
    /// A value still being measured.
    @MainActor public static var skeleton: Color { colors.skeleton }
    /// The track of a switch that is off.
    @MainActor public static var switchTrack: Color { colors.switchTrack }
    @MainActor public static var switchOn: Color { colors.accent }
    /// An on switch in a window that is not in front, or one that cannot be changed.
    @MainActor public static var switchOnInactive: Color { colors.switchOnInactive }
    /// The band under a popup's footer.
    @MainActor public static var footerBand: Color { colors.footerBand }
    @MainActor public static var glassSheen: Color { colors.glassSheen }
    @MainActor public static var glassEdge: Color { colors.glassEdge }
    /// Graph lines.
    @MainActor public static var series: Color { colors.series }
    @MainActor public static var seriesSecondary: Color { colors.seriesSecondary }

    /// For loads and limits where low is unremarkable: accent, then warning, then critical.
    @MainActor public static func level(_ fraction: Double, warning: Double = 0.7, critical: Double = 0.9) -> Color {
        fraction >= critical ? Self.critical : fraction >= warning ? Self.warning : accent
    }
}

/// Frog's type scale. Every text uses one of these. Nothing is under 11, and a sentence someone reads is at least 12.
public enum FrogType {
    /// The one hero line.
    public static let hero = Font.system(size: 26, weight: .bold)
    /// The open page's title in the settings window's toolbar.
    public static let pageTitle = Font.system(size: 20, weight: .bold)
    /// Sheet titles, standalone panels, big figures inside a card.
    public static let title = Font.system(size: 17, weight: .semibold)
    /// What is typed into a keyboard panel's search line.
    public static let query = Font.system(size: 15)
    /// Row titles in section cards and sidebar rows.
    public static let row = Font.system(size: 13)
    public static let rowMedium = Font.system(size: 13, weight: .semibold)
    /// Section headings, popup titles and empty-state titles.
    public static let section = Font.system(size: 13, weight: .semibold)
    /// Sheet subtitles and empty-state messages.
    public static let lead = Font.system(size: 13)
    /// List items, field text, dropdown values and menu rows.
    public static let body = Font.system(size: 13)
    /// Buttons and the titles of settings and cards.
    public static let bodyMedium = Font.system(size: 13, weight: .medium)
    /// Row captions, secondary lines, compact controls, a page's subtitle.
    public static let small = Font.system(size: 12)
    /// Small group labels, key caps, footer hints.
    public static let label = Font.system(size: 11, weight: .medium)
    /// Timestamps, paths, counts, badges and footnotes.
    public static let caption = Font.system(size: 11)
    public static let mono = Font.system(size: 11, design: .monospaced)
}

/// Frog's motion: short, strong ease-outs, nothing that bounces, nothing on keyboard surfaces.
public enum FrogMotion {
    /// A button answering a press.
    public static let press = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    /// A hover fill leaving. It arrives at once.
    public static let hoverOut = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.15)
    /// A choice moving to another option: a segment's thumb, a switch's knob.
    public static let slide = Animation.timingCurve(0.25, 1, 0.5, 1, duration: 0.18)
    /// Something occasional arriving.
    public static let reveal = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.2)
    /// The same leaving, a little faster.
    public static let exit = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    /// A checkbox's mark.
    public static let check = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    /// Floating windows fading out, for `NSAnimationContext`.
    public static let fadeOut: TimeInterval = 0.2
    nonisolated(unsafe) public static let fadeOutCurve = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    /// How long a copy stays confirmed.
    public static let confirmation = Duration.seconds(1.5)

    /// Hover in is instant and hover out fades, except on keyboard surfaces, where nothing moves.
    public static func hover(_ active: Bool, keyboardSurface: Bool) -> Animation? {
        active || keyboardSurface ? nil : hoverOut
    }
}

extension EnvironmentValues {
    /// True on surfaces driven by the keyboard (command bar, switchers, dropdown lists): highlights move at once.
    @Entry public var frogKeyboardSurface = false
    /// True inside a popup or floating panel, whose surfaces follow the popup transparency.
    @Entry public var frogPopupSurface = false
    /// True inside a card or popup, where a heading is a small sub-group caption.
    @Entry public var frogDenseContainer = false
    /// True for the trailing control of a row: its buttons are `compactHeight`.
    @Entry public var frogRowAccessory = false
    /// True in a slot whose last control ends on the content edge.
    @Entry public var frogTrailingGhost = false
    /// The title of the row a control sits in; a control that shows only its value is named by it.
    @Entry public var frogRowTitle: String? = nil
    /// True on the pages of the settings window, whose toolbar shows the title.
    @Entry public var frogToolbarTitle = false
}
