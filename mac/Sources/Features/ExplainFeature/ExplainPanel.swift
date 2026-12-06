import AppKit
import FrogCore
import FrogKit
import Observation
import SwiftUI

/// Observable state rendered by `ExplainPanelView`.
@MainActor
@Observable
final class ExplainPanelModel {
    var session: AnswerSession?
    var recovery: ExplainRecovery?
    var followUpMessage: String?
    var pinned = false
    /// Shows "Copied" in place of "Copy" briefly after copying an answer.
    var copied = false
    var question = ""
    /// The tallest the panel grows before its answer scrolls.
    var maxHeight: CGFloat = ExplainPanelPlacement.tallest
    /// Bumps whenever a new session or Ask prompt opens so the view can focus the question field.
    var focusTick = 0

    @ObservationIgnored var ask: (String) -> Void = { _ in }
    @ObservationIgnored var stop: () -> Void = {}
    @ObservationIgnored var retry: () -> Void = {}
    @ObservationIgnored var copy: () -> Void = {}
    @ObservationIgnored var newAnswer: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var allowAccessibility: () -> Void = {}
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var togglePin: () -> Void = {}
    @ObservationIgnored var heightChanged: (CGFloat) -> Void = { _ in }
}

/// What recovery button the panel can offer beside a failure or stopped answer.
public enum ExplainRecovery: Equatable, Sendable {
    case retry
    case openSettings
    case allowAccessibility
}

/// The floating answer panel as `ExplainController` drives it.
/// The live one wraps `FrogKit.PrebuiltPanel`; tests pass a fake that records calls and never opens a window.
@MainActor
protocol ExplainPanelHosting: AnyObject {
    var isShown: Bool { get }
    var isPinned: Bool { get set }
    var isKeyWindow: Bool { get }
    var model: ExplainPanelModel { get }
    var onEscapeInPanel: (() -> Void)? { get set }
    var onDismissEvent: ((PanelEvent) -> Void)? { get set }

    func show(_ session: AnswerSession, anchor: CGRect?, pointer: CGPoint, sourcePID: pid_t?,
              pinByDefault: Bool, recovery: ExplainRecovery?)
    func update(_ session: AnswerSession, recovery: ExplainRecovery?, followUpMessage: String?)
    func hide()
    func prewarm()
    func tearDown()
}

/// The live floating answer panel: built once when `ExplainFeature` starts via `PrebuiltPanel`, positioned near
/// the text selection (or pointer / screen center), clamped inside the display's visible frame, and resized while
/// keeping the edge next to the selection anchored.
@MainActor
final class LiveExplainPanel: ExplainPanelHosting {
    let model = ExplainPanelModel()
    var onEscapeInPanel: (() -> Void)?
    var onDismissEvent: ((PanelEvent) -> Void)?

    private var prebuilt: PrebuiltPanel<ExplainPanelView>?
    private var placement: ExplainPanelPlacement.Result?
    private var desiredHeight: CGFloat = ExplainPanelPlacement.defaultHeight
    private var sourcePID: pid_t?
    private var activationObserver: (any NSObjectProtocol)?

    init() {
        let prebuilt = PrebuiltPanel(
            size: CGSize(width: ExplainPanelPlacement.width, height: ExplainPanelPlacement.defaultHeight),
            allowsKey: true,
            perfName: "shortcut to explain"
        ) { [model] in
            ExplainPanelView(model: model)
        }
        prebuilt.panel.title = "Explain answer"
        prebuilt.panel.isMovableByWindowBackground = true
        prebuilt.hidesOnResignKey = false
        prebuilt.panel.onCancel = { [weak self] in
            self?.onEscapeInPanel?()
        }
        prebuilt.panel.onResignKey = { [weak self] in
            guard let self, self.isShown else { return }
            self.onDismissEvent?(.clickOutside)
        }
        self.prebuilt = prebuilt
        model.heightChanged = { [weak self] height in
            self?.resize(to: height)
        }
    }

    var isShown: Bool { prebuilt?.isShown ?? false }
    var isKeyWindow: Bool { prebuilt?.panel.isKeyWindow == true }

    var isPinned: Bool {
        get { model.pinned }
        set { model.pinned = newValue }
    }

    func show(_ session: AnswerSession, anchor: CGRect?, pointer: CGPoint, sourcePID: pid_t?,
              pinByDefault: Bool, recovery: ExplainRecovery?) {
        guard let prebuilt else { return }
        self.sourcePID = sourcePID
        if !isShown {
            model.pinned = pinByDefault
        }
        model.question = ""
        model.copied = false
        model.followUpMessage = nil
        model.recovery = recovery
        model.session = session
        if session.phase == .awaitingQuestion {
            model.focusTick += 1
        }
        installActivationObserver()

        // Keep an already-visible pinned panel where the user placed it.
        if prebuilt.isShown, model.pinned { return }

        let screens = NSScreen.screens
        let visibleFrames = screens.map(\.visibleFrame)
        var result = ExplainPanelPlacement.place(
            size: CGSize(width: ExplainPanelPlacement.width, height: desiredHeight),
            anchor: anchor,
            pointer: pointer,
            screens: visibleFrames
        )
        model.maxHeight = ExplainPanelPlacement.maxHeight(on: result.screen)
        if desiredHeight > model.maxHeight {
            result = ExplainPanelPlacement.place(
                size: CGSize(width: ExplainPanelPlacement.width, height: model.maxHeight),
                anchor: anchor,
                pointer: pointer,
                screens: visibleFrames
            )
        }
        placement = result

        let targetScreen = screens.first { $0.visibleFrame == result.screen } ?? PanelPlacement.activeScreen(pointer: pointer)
        prebuilt.resize(to: result.frame.size)
        prebuilt.show(on: targetScreen)
        prebuilt.panel.setFrame(result.frame, display: true)
        prebuilt.panel.invalidateShadow()
    }

    func update(_ session: AnswerSession, recovery: ExplainRecovery?, followUpMessage: String?) {
        let finished = model.session?.phase.isDone == false && session.phase.isDone && model.session?.id == session.id
        model.session = session
        model.recovery = recovery
        model.followUpMessage = followUpMessage
        if finished, let panel = prebuilt?.panel {
            NSAccessibility.post(
                element: panel,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: "Answer ready",
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }

    func hide() {
        removeActivationObserver()
        prebuilt?.hide()
        placement = nil
        sourcePID = nil
        model.session = nil
        model.recovery = nil
        model.followUpMessage = nil
        model.question = ""
        model.pinned = false
        model.copied = false
    }

    func prewarm() {
        prebuilt?.prewarm()
    }

    func tearDown() {
        hide()
        prebuilt?.panel.close()
        prebuilt = nil
        onEscapeInPanel = nil
        onDismissEvent = nil
    }

    // MARK: Layout & Observers

    private func resize(to height: CGFloat) {
        desiredHeight = max(120, height.rounded(.up))
        guard let prebuilt, prebuilt.isShown, var current = placement else { return }
        let target = min(desiredHeight, model.maxHeight)
        if model.pinned || ExplainPanelPlacement.moved(prebuilt.panel.frame, from: current.frame) {
            current = ExplainPanelPlacement.Result(frame: prebuilt.panel.frame, above: false, screen: current.screen)
        }
        guard abs(target - current.frame.height) >= 1 else { return }
        let resized = ExplainPanelPlacement.resized(current, height: target)
        placement = resized
        prebuilt.resize(to: resized.frame.size)
        prebuilt.panel.setFrame(resized.frame, display: true)
    }

    private func installActivationObserver() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return }
                let isSource = pid != nil && pid == self.sourcePID
                self.onDismissEvent?(.appActivated(isSource: isSource))
            }
        }
    }

    private func removeActivationObserver() {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }
}
