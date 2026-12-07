public import FrogCore
public import SwiftUI
import AppKit
import FrogKit

/// A shortcut recorder built on Frog's own 24 pt button and `KeyCaps` primitives, bound to a `KeyCombo?` that the
/// feature stores in its own settings. While recording, Frog's shortcuts and switcher gestures are suspended so key
/// presses reach the recorder; invalid combos are rejected and the reason shows directly under the control.
public struct ShortcutRecorder: View {
    @Binding private var combo: KeyCombo?
    private let action: ActionID
    private let input: any InputService
    @State private var recording = false
    @State private var hovering = false
    @State private var error: ShortcutError?
    @State private var session = ShortcutRecorderSession()

    public init(_ combo: Binding<KeyCombo?>, for action: ActionID, input: any InputService) {
        _combo = combo
        self.action = action
        self.input = input
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: FrogStyle.space4) {
            if recording {
                Button(action: stopRecording) {
                    Text("Press shortcut…")
                        .font(FrogType.bodyMedium)
                        .foregroundStyle(FrogStyle.accentText)
                        .lineLimit(1)
                        .padding(.horizontal, FrogButtonStyle.horizontalPadding)
                        .frame(height: FrogStyle.compactHeight)
                        .background(FrogStyle.accentSoft, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(FrogStyle.accent, lineWidth: 1.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Press a shortcut, Escape to cancel, or Delete to clear")
                .accessibilityLabel("Recording shortcut")
            } else if let current = combo {
                HStack(spacing: FrogStyle.space4) {
                    Button(action: beginRecording) {
                        KeyCaps(current)
                            .padding(.horizontal, FrogStyle.space6)
                            .frame(height: FrogStyle.compactHeight)
                            .frogRowHighlight(hovering: hovering)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Click to change shortcut")
                    .accessibilityLabel("Shortcut: \(current.displayString)")
                    .accessibilityHint("Click to record a new shortcut")

                    if hovering {
                        Button {
                            error = nil
                            combo = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(FrogStyle.muted)
                                .frame(width: 18, height: FrogStyle.compactHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear shortcut")
                        .help("Clear shortcut")
                    }
                }
                .onHover { hovering = $0 }
                .accessibilityAction(named: "Clear shortcut") {
                    error = nil
                    combo = nil
                }
            } else {
                Button("Record shortcut", action: beginRecording)
                    .buttonStyle(.frog())
                    .accessibilityLabel("Record shortcut")
            }

            if let error {
                Text(error.description)
                    .font(FrogType.caption)
                    .foregroundStyle(FrogStyle.critical)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func beginRecording() {
        guard !recording else { return }
        error = nil
        recording = true
        session.start(input: input, onKeyDown: { keyCode, flags in
            handleKeyDown(keyCode: keyCode, flags: flags)
        }, onCancel: {
            stopRecording()
        })
    }

    private func stopRecording() {
        session.stop()
        if recording { recording = false }
    }

    private func handleKeyDown(keyCode code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard !ShortcutRules.modifierCodes.contains(code) else { return true }
        let modifiers = Self.modifiers(from: flags, keyCode: code)
        if code == 53, modifiers.isEmpty {
            stopRecording()
            return true
        }
        if (code == 51 || code == 117), modifiers.isEmpty {
            error = nil
            combo = nil
            stopRecording()
            return true
        }
        let candidate = KeyCombo(keyCode: code, modifiers: modifiers)
        if let problem = input.validate(candidate, for: action), problem != .takenByFrog(action) {
            error = problem
            return true
        }
        error = nil
        combo = candidate
        stopRecording()
        return true
    }

    private static let navigationAndFunctionCodes: Set<UInt16> = ShortcutRules.functionKeys.union([
        115, 116, 117, 119, 121, 123, 124, 125, 126,
    ])

    private static func modifiers(from flags: NSEvent.ModifierFlags, keyCode: UInt16) -> KeyCombo.Modifiers {
        var result: KeyCombo.Modifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        // macOS sets `.function` automatically on F-keys and arrow/navigation keys; only treat it as an explicit
        // modifier on other keys.
        if flags.contains(.function), !navigationAndFunctionCodes.contains(keyCode) {
            result.insert(.function)
        }
        return result
    }
}

/// Owns the shortcut suspension, local key monitor, and window-resign observers while `ShortcutRecorder` records.
@MainActor
private final class ShortcutRecorderSession {
    private var suspension: InputSubscription?
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []

    func start(input: any InputService, onKeyDown: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool, onCancel: @escaping @MainActor () -> Void) {
        stop()
        suspension = input.suspendShortcuts()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode
            let flags = event.modifierFlags
            let consume = MainActor.assumeIsolated { onKeyDown(code, flags) }
            return consume ? nil : event
        }
        let resignWindow = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onCancel() }
        }
        let resignApp = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onCancel() }
        }
        observers = [resignWindow, resignApp]
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        suspension?.cancel()
        suspension = nil
    }

    isolated deinit {
        stop()
    }
}

/// Hosts the recorder and suspends Frog's shortcuts and switcher gestures while it (or its field editor) has the
/// keyboard focus.
final class RecorderContainer: NSView {
    private let field: NSView
    private let input: any InputService
    private var focusObservation: NSKeyValueObservation?
    private var keyObservers: [any NSObjectProtocol] = []
    private var suspension: InputSubscription?

    var isSuspended: Bool { suspension != nil }

    init(field: NSView, input: any InputService) {
        self.field = field
        self.input = input
        super.init(frame: .zero)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: topAnchor),
            field.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservation?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
        keyObservers = []
        focusObservation?.invalidate()
        focusObservation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.focusChanged(window.firstResponder) }
        }
        if let window {
            let resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.suspension = nil }
            }
            let become = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.focusChanged(self?.window?.firstResponder) }
            }
            keyObservers = [resign, become]
        } else {
            suspension = nil
        }
    }

    func focusChanged(_ responder: NSResponder?) {
        let recording = responder === field || (responder as? NSText)?.delegate === field as AnyObject
        if recording, suspension == nil { suspension = input.suspendShortcuts() }
        if !recording { suspension = nil }
    }
}
