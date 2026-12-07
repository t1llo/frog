import AppKit
import FrogCore
import FrogKit
import FrogSensors
import SwiftUI

/// The meter in the menu bar: the chosen readings in the chosen style and colours. It reads only the rounded
/// reading and the settings, so it redraws only when what it shows changes.
struct MeterLabel: View {
    let model: SystemMonitorModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let face = MonitorFormat.face(model.menuReading, settings: model.settings.value, dark: scheme == .dark)
        MeterImage(face: face).equatable()
            .accessibilityLabel(MonitorFormat.description(model.menuReading).replacingOccurrences(of: "\n", with: ", "))
    }
}

/// Draws a face; equal faces leave the image alone.
private struct MeterImage: View, Equatable {
    let face: MenuBarMeterFace

    var body: some View {
        let image = MenuBarMeter.image(face)
        Image(nsImage: image)
            .renderingMode(image.isTemplate ? .template : .original)
            .foregroundStyle(.primary)
            .frame(width: image.size.width, height: MenuBarMeter.height)
    }
}

/// The overview beneath the menu bar item: the feature's header, the overview, and a footer that says whether
/// readings are live.
struct MonitorPopup: View {
    let model: SystemMonitorModel
    let openPage: () -> Void
    let close: () -> Void
    /// The width of every popup under a status item.
    static let width: CGFloat = 292

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: FrogStyle.space8) {
                    FrogIconTile(symbol: SystemMonitorFeature.info.symbol, tint: .teal, size: .sidebar)
                    Text(SystemMonitorFeature.info.name).font(FrogType.section).lineLimit(1).fixedSize()
                    Spacer(minLength: FrogStyle.space6)
                    IconAction("Open System monitor", symbol: "arrow.up.forward.app", bordered: true) {
                        close()
                        openPage()
                    }
                }
                .padding(.horizontal, FrogStyle.cardPadding).frame(height: 40)
                MonitorOverview(model: model, presenter: .popup).padding(.bottom, FrogStyle.space8)
            }
            .padding([.horizontal, .top], FrogStyle.panelCardInset)
            FrogFooter {
                LiveStatus(model: model)
            } actions: {
                FrogFooterHint("Close", keys: "esc", action: close)
            }
        }
        .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
        .font(FrogType.body).foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent).controlSize(.small)
        .frogPanel()
        .background(PopupWindowSizing())
    }
}

/// Embedded body for Frog's main menu bar `System` tab: compact header with open-page action, followed by the live
/// telemetry overview cards.
struct SystemMenuTabView: View {
    let model: SystemMonitorModel
    let openPage: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.panelCardGap) {
            HStack(spacing: FrogStyle.space6) {
                Text("Overview").font(FrogType.small).foregroundStyle(FrogStyle.muted)
                Spacer(minLength: FrogStyle.space6)
                IconAction("Open System monitor", symbol: "arrow.up.forward.app", bordered: true) {
                    close()
                    openPage()
                }
            }
            .padding(.horizontal, FrogStyle.cardPadding)
            .padding(.bottom, FrogStyle.space2)
            MonitorOverview(model: model, presenter: .menuTab)
        }
    }
}

/// Live once readings come in, and until then the one "Measuring…" for the whole overview.
struct LiveStatus: View {
    let model: SystemMonitorModel
    var body: some View {
        let live = model.history.count >= 2
        FrogFooterStatus(live ? "Live" : "Measuring…", tone: live ? .good : .off)
    }
}
