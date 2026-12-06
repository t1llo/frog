import AppKit
import FrogCore
import FrogIntelligence
import FrogKit
import SwiftUI

/// Abstraction over the prebuilt floating overlay panel so unit tests never touch AppKit windows.
@MainActor
protocol DictationPanelHosting: AnyObject {
    var isShown: Bool { get }
    func update(
        phase: DictationPhase,
        style: DictationSettings.OverlayStyle,
        escapeArmed: Bool,
        pressedWhileFinishing: Bool,
        liveText: String
    )
    func hide()
    func prewarm()
    func tearDown()
}

/// Pure geometry calculations for both the minimal dictation bean and the full popup, anchored bottom-center
/// of the active display's visible frame (ported from `native/FrogApp/Platform/DictationController.swift`).
@MainActor
enum DictationOverlayLayout {
    static let beanHeight: CGFloat = FrogStyle.pillRadius * 2 // 36 pt capsule
    static let bottomMargin: CGFloat = 24
    static let maximumPopupHeight: CGFloat = 220
    static let maximumTranscriptHeight: CGFloat = 104
    static let recordingPopupHeight: CGFloat = 118
    static let failedPopupHeight: CGFloat = 122
    static let compactPopupHeight: CGFloat = 50

    static func usesBean(phase: DictationPhase, style: DictationSettings.OverlayStyle) -> Bool {
        if case .notice = phase { return true }
        return style == .minimal && !phase.isFailed
    }

    static func beanWidth(phase: DictationPhase, escapeArmed: Bool, pressedWhileFinishing: Bool) -> CGFloat {
        if escapeArmed { return 220 }
        switch phase {
        case .recording:
            return 120
        case .transcribing, .cleaningUp:
            return pressedWhileFinishing ? 176 : 56
        case .notice(let message, _):
            let estimated = CGFloat(message.count) * 6.8 + 52
            return min(340, max(160, estimated.rounded()))
        case .preparing, .idle, .failed:
            return 56
        }
    }

    static func frame(
        phase: DictationPhase,
        style: DictationSettings.OverlayStyle,
        escapeArmed: Bool,
        pressedWhileFinishing: Bool,
        liveText: String,
        visibleFrame: NSRect
    ) -> NSRect {
        if usesBean(phase: phase, style: style) {
            let width = min(
                beanWidth(phase: phase, escapeArmed: escapeArmed, pressedWhileFinishing: pressedWhileFinishing),
                max(1, visibleFrame.width - 32)
            )
            let height = beanHeight
            let x = (visibleFrame.midX - width / 2).rounded()
            let y = (visibleFrame.minY + min(bottomMargin, max(0, (visibleFrame.height - height) / 2))).rounded()
            return NSRect(x: x, y: y, width: width, height: height)
        }
        return popupFrame(phase: phase, text: liveText, visibleFrame: visibleFrame)
    }

    private static func popupFrame(phase: DictationPhase, text: String, visibleFrame: NSRect) -> NSRect {
        let recording = phase == .recording
        let failed = phase.isFailed
        let hasTranscript = (recording || failed) && !text.isEmpty
        let width = min(recording || failed ? 360.0 : 300.0, max(1, visibleFrame.width - 32))
        var height = recording ? recordingPopupHeight : failed ? failedPopupHeight : compactPopupHeight
        if hasTranscript {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            let bounds = (DictationTranscript.displayTail(text) as NSString).boundingRect(
                with: NSSize(width: max(1, width - 24), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: paragraph]
            )
            height += min(maximumTranscriptHeight, ceil(bounds.height) + 2) + 8
        }
        height = min(height, maximumPopupHeight, max(1, visibleFrame.height - 48))
        let x = (visibleFrame.midX - width / 2).rounded()
        let y = (visibleFrame.minY + min(bottomMargin, max(0, (visibleFrame.height - height) / 2))).rounded()
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// Non-activating prebuilt floating panel for Dictation, created in `start()` so showing it on shortcut press
/// never constructs SwiftUI views on the hot path and never steals focus from the active app.
@MainActor
final class LiveDictationPanel: DictationPanelHosting {
    private let prebuilt: PrebuiltPanel<DictationOverlayView>

    init(model: DictationModel) {
        let initialSize = CGSize(width: 120, height: DictationOverlayLayout.beanHeight)
        prebuilt = PrebuiltPanel(
            size: initialSize,
            placement: PanelPlacement(fromTop: 0.96, centered: false),
            allowsKey: false,
            perfName: "dictation to bean"
        ) {
            DictationOverlayView(model: model)
        }
        prebuilt.hidesOnResignKey = false
        prebuilt.panel.title = "Dictation"
    }

    var isShown: Bool { prebuilt.isShown }

    func update(
        phase: DictationPhase,
        style: DictationSettings.OverlayStyle,
        escapeArmed: Bool,
        pressedWhileFinishing: Bool,
        liveText: String
    ) {
        guard phase != .idle else {
            hide()
            return
        }
        let screen = prebuilt.isShown
            ? (prebuilt.panel.screen ?? PanelPlacement.activeScreen() ?? NSScreen.main)
            : (PanelPlacement.activeScreen() ?? NSScreen.main)
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetFrame = DictationOverlayLayout.frame(
            phase: phase,
            style: style,
            escapeArmed: escapeArmed,
            pressedWhileFinishing: pressedWhileFinishing,
            liveText: liveText,
            visibleFrame: visible
        )

        let wasShown = prebuilt.isShown
        prebuilt.resize(to: targetFrame.size)
        if !wasShown {
            prebuilt.panel.setFrame(targetFrame, display: false)
            prebuilt.show(on: screen)
            if prebuilt.panel.frame != targetFrame {
                prebuilt.panel.setFrame(targetFrame, display: true)
            }
        } else if prebuilt.panel.frame != targetFrame {
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = FrogMotion.fadeOutCurve
                    prebuilt.panel.animator().setFrame(targetFrame, display: true)
                }
            } else {
                prebuilt.panel.setFrame(targetFrame, display: true)
            }
            prebuilt.panel.invalidateShadow()
        }
    }

    func hide() {
        prebuilt.hide()
    }

    func prewarm() {
        prebuilt.prewarm()
    }

    func tearDown() {
        prebuilt.hide()
        prebuilt.panel.orderOut(nil)
        prebuilt.panel.contentView = nil
    }
}

// MARK: SwiftUI Overlay Views

/// Chooses between the minimal dictation bean and the full popup (failed recordings always expand to show Retry).
struct DictationOverlayView: View {
    let model: DictationModel

    var body: some View {
        if DictationOverlayLayout.usesBean(phase: model.phase, style: model.overlayStyle) {
            DictationBeanView(model: model)
        } else {
            DictationFullPopupView(model: model)
        }
    }
}

/// The minimal dictation bean: a 36-point capsule at the bottom-center of the active screen with the pulsing
/// recording dot and waveform, Escape-twice cancel prompt, or brief status notice.
struct DictationBeanView: View {
    let model: DictationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    @State private var loadingPulsing = false

    var body: some View {
        HStack(spacing: FrogStyle.space8) {
            leadingIndicator
            if case .notice(let message, _) = model.phase {
                Text(message)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if model.escapeArmed {
                HStack(spacing: FrogStyle.space4) {
                    Text("Press").font(FrogType.label).foregroundStyle(FrogStyle.muted)
                    KeyCaps("esc", compact: true)
                    Text("again to cancel").font(FrogType.label).foregroundStyle(FrogStyle.muted)
                }
                .fixedSize()
                .transition(.opacity)
            } else if model.phase == .recording {
                MicrophoneWaveformView(meter: model.meter, bars: 18)
                    .frame(width: 66, height: 18)
            } else if model.phase.isFinishing, model.pressedWhileFinishing {
                Text(model.statusText)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, FrogStyle.space16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Capsule())
        .onTapGesture {
            if model.phase == .recording { model.stopRecording() }
        }
        .help(model.phase == .recording
              ? "\(model.statusText) Click to stop, press Esc twice to cancel."
              : model.statusText)
        .frogPanel(pill: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.statusText)
        .accessibilityAction(named: Text("Stop recording")) { model.stopRecording() }
        .accessibilityAction(named: Text("Cancel dictation")) { model.cancelSession(reason: "cancelled") }
    }

    @ViewBuilder private var leadingIndicator: some View {
        switch model.phase {
        case .notice(_, let isError):
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isError ? FrogStyle.warning : FrogStyle.good)
        case .recording where model.noMicrophoneInput:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(FrogStyle.warning)
                .help("No microphone input")
        case .recording where model.microphoneDelivering:
            Circle()
                .fill(FrogStyle.accent)
                .frame(width: 8, height: 8)
                .opacity(pulsing ? 0.45 : 1)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        pulsing = true
                    }
                }
        case .transcribing where model.modelLoading:
            FrogSpinner(size: .mini, label: model.statusText)
                .opacity(loadingPulsing ? 0.5 : 1)
                .onAppear {
                    guard !reduceMotion else { return }
                    loadingPulsing = false
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        loadingPulsing = true
                    }
                }
                .onDisappear { loadingPulsing = false }
        default:
            FrogSpinner(size: .mini, label: model.statusText)
        }
    }
}

/// Full dictation popup: microphone selector, live waveform, live partial transcript, footer hints, and
/// failure recovery controls (Retry, Copy partial text, Discard).
struct DictationFullPopupView: View {
    let model: DictationModel
    @State private var copiedPartial = false

    var body: some View {
        let failed = model.phase.isFailed
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            HStack(spacing: FrogStyle.space12) {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(FrogStyle.warning)
                } else if model.phase != .recording {
                    FrogSpinner(size: .mini, label: model.statusText)
                } else {
                    microphoneMenu
                }

                Text(model.statusText)
                    .font(FrogType.section)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)

                if model.phase == .recording {
                    Text(DictationTranscript.durationSummary(Double(model.elapsed)))
                        .font(FrogType.body)
                        .monospacedDigit()
                        .foregroundStyle(FrogStyle.muted)
                }

                if case .failed(_, let canRetry) = model.phase, canRetry {
                    Button { model.retryTranscription() } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.frog())
                    .help("Transcribe the recording again")
                }

                if model.phase != .recording {
                    IconAction(failed ? "Discard recording" : "Cancel dictation", symbol: "xmark") {
                        if failed { model.discardSession() } else { model.cancelSession(reason: "cancelled") }
                    }
                }
            }
            .frame(height: 26)

            if case .failed(let message, _) = model.phase {
                Text(message)
                    .font(FrogType.small)
                    .foregroundStyle(FrogStyle.muted)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(message)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            if model.phase == .recording {
                HStack(spacing: FrogStyle.space8) {
                    if model.noMicrophoneInput {
                        Label("No microphone input", systemImage: "exclamationmark.triangle.fill")
                            .font(FrogType.small)
                            .foregroundStyle(FrogStyle.warning)
                            .fixedSize()
                    }
                    MicrophoneWaveformView(meter: model.meter)
                }
                .frame(height: 28)
            }

            if (model.phase == .recording || failed), !model.liveText.isEmpty {
                ScrollView {
                    Text(DictationTranscript.displayTail(model.liveText))
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(minHeight: 0, maxHeight: DictationOverlayLayout.maximumTranscriptHeight)
            }

            if failed {
                HStack(spacing: FrogStyle.space8) {
                    Text("The recording is kept until you retry or discard it.")
                        .font(FrogType.caption)
                        .foregroundStyle(FrogStyle.muted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if !model.liveText.isEmpty {
                        Button(copiedPartial ? "Copied" : "Copy partial text") {
                            model.copyPartialTranscript()
                            copiedPartial = true
                        }
                        .buttonStyle(.frog())
                        .fixedSize()
                    }
                }
                .frame(height: 22)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.phase == .recording {
                FrogFooter {
                    EmptyView()
                } actions: {
                    FrogFooterHint(model.stopHint.title, keys: model.stopHint.keys ?? "") {
                        model.stopRecording()
                    }
                    FrogFooterHint(model.escapeArmed ? "Press again to cancel" : "Cancel", keys: "esc") {
                        model.cancelSession(reason: "cancelled")
                    }
                }
            }
        }
        .onChange(of: model.phase) { _, _ in copiedPartial = false }
        .clipped()
        .foregroundStyle(FrogStyle.ink)
        .frogPanel()
    }

    private var microphoneMenu: some View {
        Menu {
            Button { model.selectMicrophone(nil) } label: {
                Label("System default", systemImage: model.settings.value.microphoneUID == nil ? "checkmark" : "mic")
            }
            ForEach(model.microphones) { device in
                Button { model.selectMicrophone(device.uid) } label: {
                    Label(device.name, systemImage: model.settings.value.microphoneUID == device.uid ? "checkmark" : "mic")
                }
            }
        } label: {
            HStack(spacing: FrogStyle.space4) {
                Image(systemName: "mic.fill").font(FrogType.label).foregroundStyle(FrogStyle.accent)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(FrogStyle.muted)
            }
            .padding(.horizontal, FrogStyle.space8)
            .frame(height: FrogStyle.compactHeight)
            .background(FrogStyle.control, in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Change microphone")
        .simultaneousGesture(TapGesture().onEnded { model.refreshMicrophones() })
    }
}

/// Live audio waveform rendered as thin rounded vertical bars that scroll in from the trailing edge.
struct MicrophoneWaveformView: View {
    let meter: MicrophoneMeter
    var bars: Int? = nil

    var body: some View {
        let levels = bars.map { Array(meter.levels.suffix($0)) } ?? meter.levels
        Canvas { context, size in
            let count = max(levels.count, 1)
            let step = size.width / CGFloat(count)
            let width = min(3, max(2, step * 0.45))
            for (index, level) in levels.enumerated() {
                let height = max(width, CGFloat(level) * size.height)
                let rect = CGRect(
                    x: CGFloat(index) * step + (step - width) / 2,
                    y: (size.height - height) / 2,
                    width: width,
                    height: height
                )
                let age = Double(index + 1) / Double(count)
                let strength = level > 0.02 ? 0.45 + 0.5 * age : 0.3
                context.fill(Capsule().path(in: rect), with: .color(FrogStyle.accent.opacity(strength)))
            }
        }
        .accessibilityLabel("Microphone input level")
        .accessibilityValue("\(Int((levels.last ?? 0) * 100)) percent")
    }
}
