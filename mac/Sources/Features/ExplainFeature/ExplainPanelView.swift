import AppKit
import FrogKit
import SwiftUI

/// The floating answer panel shown beside the selection: a quiet header with the model, a scrollable Markdown answer
/// with follow-up turns and quick preset chips, a status/recovery line, a follow-up question field, and the shared
/// `FrogFooter` band.
struct ExplainPanelView: View {
    @Bindable var model: ExplainPanelModel
    @State private var contentHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 0
    @FocusState private var questionFocused: Bool

    private static let fadeHeight: CGFloat = 20
    private static let followUpID = "follow-up"
    /// Thin bar caret at the end of streaming text; does not blink.
    private static let caret = "\u{258F}"

    private var scrollHeight: CGFloat {
        min(contentHeight + Self.fadeHeight, max(80, model.maxHeight - chromeHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, FrogStyle.cardPadding)
                .padding(.trailing, FrogStyle.panelInset)
                .padding(.vertical, FrogStyle.panelInset)
                .background(PanelDragRegion())
                .measured(ContentChromeHeightKey.self)

            if hasContent {
                ScrollViewReader { proxy in
                    ScrollView {
                        answerContent
                            .padding(.horizontal, FrogStyle.cardPadding)
                            .padding(.top, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .measured(AnswerContentHeightKey.self)
                    }
                    .scrollIndicators(.never)
                    .bottomScrollFade(height: Self.fadeHeight)
                    .frame(height: scrollHeight)
                    .onPreferenceChange(AnswerContentHeightKey.self) { contentHeight = $0 }
                    .onChange(of: model.session?.pendingQuestion) { _, question in
                        guard question != nil else { return }
                        withAnimation(FrogMotion.reveal) { proxy.scrollTo(Self.followUpID, anchor: .top) }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                statusLine
                if showsQuickFollowUps {
                    quickFollowUpBar
                }
                if showsQuestionField {
                    followUpField
                }
                footer
            }
            .measured(ContentChromeHeightKey.self)
        }
        .frame(width: ExplainPanelPlacement.width)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(ContentChromeHeightKey.self) { chromeHeight = $0 }
        .onChange(of: chromeHeight + (hasContent ? scrollHeight : 0), initial: true) { _, height in
            model.heightChanged(height)
        }
        .onChange(of: model.focusTick) { _, _ in
            questionFocused = true
        }
        .foregroundStyle(FrogStyle.ink)
        .frogPanel()
        .background { keyboardShortcuts }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Explain answer")
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: FrogStyle.space4) {
            HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space6) {
                Text(model.session?.title ?? "Explain")
                    .font(FrogType.section)
                    .foregroundStyle(FrogStyle.ink)
                    .layoutPriority(1)
                if let session = model.session, !session.modelName.isEmpty {
                    let label = session.modelLabel.isEmpty ? session.modelName : session.modelLabel
                    Text(label)
                        .font(FrogType.small)
                        .truncationMode(.middle)
                        .help(label)
                }
            }
            Spacer(minLength: FrogStyle.space8)
            if canReset {
                PanelHeaderIcon(symbol: "arrow.counterclockwise", title: "New answer", help: "Start a fresh answer (⌘N)") {
                    model.newAnswer()
                }
            }
            let pinTitle = model.pinned ? "Stop keeping open" : "Keep open"
            PanelHeaderIcon(symbol: model.pinned ? "pin.fill" : "pin", title: pinTitle, active: model.pinned) {
                model.togglePin()
            }
        }
        .foregroundStyle(FrogStyle.muted)
        .lineLimit(1)
    }

    // MARK: Answer content

    @ViewBuilder
    private var answerContent: some View {
        if let session = model.session {
            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                if session.phase == .awaitingQuestion {
                    selectionPreview(session.selection)
                    quickStarterBar
                }
                ForEach(Array(session.turns.enumerated()), id: \.offset) { index, turn in
                    if !turn.question.isEmpty {
                        questionRow(turn.question, isFirst: index == 0)
                    }
                    AnswerMarkdownView(text: turn.answer)
                }
                if let pending = session.pendingQuestion, !session.turns.isEmpty {
                    questionRow(pending, isFirst: false).id(Self.followUpID)
                } else if session.turns.isEmpty, let initial = session.initialQuestion {
                    questionRow(initial, isFirst: true)
                }
                if !session.partial.isEmpty {
                    AnswerMarkdownView(text: session.partial + (session.phase.isRunning ? Self.caret : ""))
                }
            }
            .font(FrogType.body)
            .lineSpacing(3)
            .textSelection(.enabled)
        }
    }

    private func selectionPreview(_ text: String) -> some View {
        Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(FrogType.small)
            .foregroundStyle(FrogStyle.muted)
            .lineLimit(3)
            .padding(.leading, FrogStyle.space8)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1).fill(FrogStyle.border).frame(width: 2)
            }
            .fixedSize(horizontal: false, vertical: true)
    }

    private var quickStarterBar: some View {
        HStack(spacing: FrogStyle.space6) {
            ForEach(AnswerPrompt.quickStarters, id: \.title) { preset in
                QuickPromptChip(title: preset.title) {
                    model.ask(preset.prompt)
                }
            }
        }
        .padding(.top, FrogStyle.space4)
    }

    private var quickFollowUpBar: some View {
        HStack(spacing: FrogStyle.space6) {
            ForEach(AnswerPrompt.quickFollowUps, id: \.title) { preset in
                QuickPromptChip(title: preset.title) {
                    model.ask(preset.prompt)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FrogStyle.panelInset)
        .padding(.top, FrogStyle.space4)
    }

    private func questionRow(_ text: String, isFirst: Bool) -> some View {
        Text(text)
            .font(FrogType.label)
            .foregroundStyle(FrogStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, isFirst ? 0 : FrogStyle.space8)
    }

    // MARK: Status & Recovery

    @ViewBuilder
    private var statusLine: some View {
        if let session = model.session, !session.phase.isRunning, let line = session.statusLine {
            HStack(spacing: FrogStyle.space8) {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.warning)
                        .accessibilityHidden(true)
                }
                Text(line)
                    .font(failed ? FrogType.small : FrogType.caption)
                    .foregroundStyle(failed ? FrogStyle.ink : FrogStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: FrogStyle.space8)
                switch model.recovery {
                case .retry:
                    Button("Retry") { model.retry() }
                case .openSettings:
                    Button("Open Settings") { model.openSettings() }
                case .allowAccessibility:
                    Button("Open System Settings") { model.allowAccessibility() }
                case nil:
                    EmptyView()
                }
            }
            .buttonStyle(.frog(small: true))
            .padding(.horizontal, FrogStyle.cardPadding)
            .padding(.vertical, FrogStyle.panelInset)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Follow-up input

    private var followUpField: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space4) {
            FrogTextField(followUpPlaceholder, text: $model.question)
                .font(FrogType.row)
                .focused($questionFocused)
                .padding(.horizontal, FrogStyle.rowInset)
                .frogControlSurface(height: FrogStyle.controlHeight, radius: FrogStyle.controlRadius)
                .disabled(followUpBlocked || (failed && !hasAnswer))
                .onSubmit { model.ask(model.question) }
                .accessibilityLabel(awaitingQuestion ? "Ask about the selection" : "Ask a follow-up")
            if let message = model.followUpMessage {
                Text(message)
                    .font(FrogType.caption)
                    .foregroundStyle(FrogStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(FrogStyle.panelInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Footer

    private var footer: some View {
        let running = model.session?.phase.isRunning == true
        return FrogFooter {
            if running {
                PulseDot()
                Text(model.session?.statusLine ?? "Answering…")
            }
        } actions: {
            if running {
                FrogFooterHint("Stop", keys: "⌘.") { model.stop() }
            } else if hasAnswer {
                FrogFooterHint(model.copied ? "Copied" : "Copy", keys: "⌘↩") { model.copy() }
            }
            FrogFooterHint("Close", keys: "esc") { model.close() }
        }
    }

    /// Keyboard shortcuts wired cleanly through SwiftUI without installing NSEvent monitors.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("") { model.close() }.keyboardShortcut("w", modifiers: .command)
            Button("") { model.stop() }.keyboardShortcut(".", modifiers: .command)
            Button("") { model.copy() }.keyboardShortcut(.return, modifiers: .command)
            Button("") { if canReset { model.newAnswer() } }.keyboardShortcut("n", modifiers: .command)
        }
        .labelsHidden()
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: Derived state

    private var awaitingQuestion: Bool { model.session?.phase == .awaitingQuestion }

    private var failed: Bool {
        if case .failed = model.session?.phase { true } else { false }
    }

    private var followUpBlocked: Bool {
        guard let session = model.session else { return true }
        if session.phase == .awaitingQuestion { return false }
        return session.followUpBlock != nil && !session.phase.isRunning
    }

    private var followUpPlaceholder: String {
        guard let session = model.session else { return "Ask a follow-up" }
        if session.phase == .awaitingQuestion { return "Ask about the selection" }
        if !failed, !session.phase.isRunning, let block = session.followUpBlock { return block }
        return "Ask a follow-up"
    }

    private var hasContent: Bool {
        guard let session = model.session else { return false }
        return session.phase == .awaitingQuestion
            || !session.turns.isEmpty
            || !session.partial.isEmpty
            || session.initialQuestion != nil
    }

    private var hasAnswer: Bool {
        model.session?.latestCopyableAnswer != nil
    }

    private var showsQuestionField: Bool {
        awaitingQuestion || hasAnswer || model.session?.phase.isRunning == true
    }

    private var showsQuickFollowUps: Bool {
        guard let session = model.session else { return false }
        return session.phase.isDone && session.turns.count == 1 && session.followUpBlock == nil
    }

    private var canReset: Bool {
        guard let session = model.session else { return false }
        return !session.selection.isEmpty && (!session.turns.isEmpty || session.phase == .stopped || failed)
    }
}

// MARK: Supporting panel chrome

private struct PanelHeaderIcon: View {
    let symbol: String
    let title: String
    var help: String? = nil
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(active ? FrogStyle.accentText : hovering ? FrogStyle.ink : FrogStyle.muted)
                .frame(minWidth: FrogStyle.compactHeight, minHeight: FrogStyle.compactHeight, maxHeight: FrogStyle.compactHeight)
                .frogRowHighlight(hovering: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? title)
        .accessibilityLabel(title)
    }
}

private struct QuickPromptChip: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FrogType.caption.weight(.medium))
                .foregroundStyle(hovering ? FrogStyle.ink : FrogStyle.muted)
                .padding(.horizontal, FrogStyle.space8)
                .frame(height: 20)
                .frogControlSurface(hovering: hovering, height: 20, capsule: true)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct PulseDot: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(FrogStyle.accent)
            .frame(width: 7, height: 7)
            .opacity(on || reduceMotion ? 1 : 0.4)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
            .accessibilityHidden(true)
    }
}

private struct PanelDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

private struct AnswerContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ContentChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

private extension View {
    func measured<Key: PreferenceKey>(_ key: Key.Type) -> some View where Key.Value == CGFloat {
        background(GeometryReader { proxy in Color.clear.preference(key: key, value: proxy.size.height) })
    }
}
