public import FrogCore
public import SwiftUI
import AppKit
import KeyboardShortcuts

/// A shortcut field for settings pages: KeyboardShortcuts' recorder, bound to a `KeyCombo?` that the feature
/// stores in its own settings. While it records, Frog's shortcuts are suspended so the keys reach it; a combo
/// that `InputService.validate` refuses is not taken and the reason shows below the field.
///
/// KeyboardShortcuts keeps a copy under `KeyboardShortcuts_frog.<action>` in user defaults to draw the field;
/// the binding is the source of truth and is written into that copy whenever the field appears.
public struct ShortcutRecorder: View {
    @Binding private var combo: KeyCombo?
    private let action: ActionID
    private let input: any InputService
    @State private var error: ShortcutError?

    public init(_ combo: Binding<KeyCombo?>, for action: ActionID, input: any InputService) {
        _combo = combo
        self.action = action
        self.input = input
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RecorderField(combo: $combo, error: $error, action: action, input: input)
                .fixedSize()
            if let error {
                Text(error.description)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct RecorderField: NSViewRepresentable {
    @Binding var combo: KeyCombo?
    @Binding var error: ShortcutError?
    let action: ActionID
    let input: any InputService

    private var name: KeyboardShortcuts.Name { KeyboardShortcuts.Name("frog.\(action.rawValue)") }

    func makeNSView(context: Context) -> RecorderContainer {
        KeyboardShortcuts.setShortcut(combo.map(Self.shortcut), for: name)
        let coordinator = context.coordinator
        let field = KeyboardShortcuts.RecorderCocoa(for: name) { shortcut in
            MainActor.assumeIsolated { coordinator.changed(shortcut) }
        }
        return RecorderContainer(field: field, input: input)
    }

    func updateNSView(_ view: RecorderContainer, context: Context) {
        context.coordinator.parent = self
        let stored = KeyboardShortcuts.getShortcut(for: name).map(Self.combo)
        if stored != combo { KeyboardShortcuts.setShortcut(combo.map(Self.shortcut), for: name) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator {
        var parent: RecorderField
        init(parent: RecorderField) { self.parent = parent }

        func changed(_ shortcut: KeyboardShortcuts.Shortcut?) {
            guard let shortcut else {
                parent.error = nil
                parent.combo = nil
                return
            }
            let new = RecorderField.combo(shortcut)
            if let problem = parent.input.validate(new, for: parent.action), problem != .takenByFrog(parent.action) {
                parent.error = problem
                // Put the field back to what the binding holds.
                KeyboardShortcuts.setShortcut(parent.combo.map(RecorderField.shortcut), for: parent.name)
                return
            }
            parent.error = nil
            parent.combo = new
        }
    }

    static func combo(_ shortcut: KeyboardShortcuts.Shortcut) -> KeyCombo {
        KeyCombo(keyCode: UInt16(clamping: shortcut.carbonKeyCode),
                 modifiers: ShortcutRules.modifiers(carbon: UInt32(truncatingIfNeeded: shortcut.carbonModifiers)))
    }

    static func shortcut(_ combo: KeyCombo) -> KeyboardShortcuts.Shortcut {
        KeyboardShortcuts.Shortcut(carbonKeyCode: Int(combo.keyCode),
                                   carbonModifiers: Int(ShortcutRules.carbonModifiers(combo.modifiers)))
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
