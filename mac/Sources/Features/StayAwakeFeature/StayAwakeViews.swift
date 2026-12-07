import AppKit
import FrogCore
import FrogInput
import FrogKit
import FrogPower
import SwiftUI

/// The feature's colour, as Frog's sidebar draws it.
let stayAwakeTint = FrogTint.orange

/// Where the Mac stands, at a glance, with the one switch that changes it: the feature's tile (a full cup while a
/// session runs), the state in large type ("Awake until 17:30", "Sleeps as usual"), what it means under it, and the
/// switch that starts or ends the session.
struct StayAwakeStatusCard: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    var compact = false

    var body: some View {
        let on = model.isEnabled
        HStack(spacing: FrogStyle.space12) {
            if !compact {
                FrogIconTile(symbol: on ? "cup.and.saucer.fill" : "cup.and.saucer", tint: stayAwakeTint, size: .header)
            }
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(model.title).font(compact ? FrogType.rowMedium : FrogType.title).foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                // The time left counts down by the minute while a session with an end runs.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(model.caption(at: model.now)).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: FrogStyle.space8)
            Toggle("Keep this Mac awake", isOn: Binding(get: { model.isEnabled }, set: { feature.setEnabled($0) }))
                .labelsHidden().toggleStyle(.frogSwitch)
                .controlSize(compact ? .small : .regular)
        }
        .padding(.vertical, compact ? FrogStyle.space8 : FrogStyle.space12)
        .accessibilityElement(children: .contain)
    }
}

/// The length of the next session, and of the running one, counted from now when it changes.
struct StayAwakeDurationPicker: View {
    let feature: StayAwakeFeature
    let settings: StayAwakeSettings
    var compact = false

    var body: some View {
        FrogDropdown(selected: settings.duration, sections: [FrogDropdownSection(values: Self.options(settings.duration))],
                     width: compact ? 130 : 220, compact: compact,
                     item: { FrogDropdownItem(Self.title(of: $0, settings: settings, short: compact)) }) { choice in
            feature.update { $0.duration = choice }
        }
    }

    /// The fixed choices, and the custom length while it is the one in use, so the list shows its checkmark.
    static func options(_ selected: DurationChoice) -> [DurationChoice] {
        DurationChoice.presets + [.custom]
    }

    /// A choice as the list and its button say it: a custom one by its length, and in the popup "Until 18:00".
    static func title(of choice: DurationChoice, settings: StayAwakeSettings, short: Bool) -> String {
        switch choice {
        case .custom: settings.duration == .custom ? StayAwakeLength.title(minutes: settings.customMinutes) : "Custom…"
        case .untilTime where short: "Until \(timeTitle(settings.until))"
        default: choice.title
        }
    }

    static func timeTitle(_ time: String) -> String {
        guard let clock = StayAwakeLength.clockTime(time),
              let date = Calendar.current.date(from: DateComponents(hour: clock.hour, minute: clock.minute)) else { return time }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Every half hour, and the configured time when the settings file has one in between.
    static func times(including current: String) -> [String] {
        var times = (0..<48).map { String(format: "%02d:%02d", $0 / 2, $0 % 2 * 30) }
        if !times.contains(current) { times.append(current); times.sort() }
        return times
    }
}

/// The end time of an "Until a time" session.
struct StayAwakeUntilPicker: View {
    let feature: StayAwakeFeature
    let settings: StayAwakeSettings
    var compact = false

    var body: some View {
        FrogDropdown(selected: settings.until,
                     sections: [FrogDropdownSection(values: StayAwakeDurationPicker.times(including: settings.until))],
                     width: compact ? 130 : 220, compact: compact, searchPrompt: "Time",
                     item: { FrogDropdownItem(StayAwakeDurationPicker.timeTitle($0)) }) { time in
            feature.update { $0.until = time }
        }
    }
}

/// A length typed in: a whole number of minutes or hours, chosen with Return.
struct StayAwakeCustomDuration: View {
    /// The custom length in use, which picks the unit the field starts in.
    let current: Int
    let choose: (Int) -> Void
    @State private var text = ""
    @State private var hours: Bool
    @State private var invalid = false

    init(current: Int, choose: @escaping (Int) -> Void) {
        self.current = current
        self.choose = choose
        _hours = State(initialValue: current % 60 == 0)
    }

    var body: some View {
        HStack(spacing: FrogStyle.space6) {
            FrogTextField(hours ? "Hours" : "Minutes", text: $text)
                .frame(width: FrogStyle.numberFieldWidth)
                .onSubmit(submit)
                // Whole numbers only; anything else typed or pasted is dropped.
                .onChange(of: text) { _, value in
                    let digits = String(value.filter(\.isASCIIDigit).prefix(5))
                    if digits != value { text = digits }
                    invalid = false
                }
                .accessibilityLabel("Custom duration")
                .accessibilityHint("Type a number and press Return")
            FrogSegments([false, true], selected: hours, compact: true, title: { $0 ? "h" : "min" }) { hours = $0 }
                .fixedSize()
                .accessibilityLabel("Unit")
            Button("Set", action: submit).buttonStyle(.frog(small: true)).disabled(text.isEmpty)
        }
        .help(invalid ? "Up to a week: \(StayAwakeLength.maxMinutes / 60) hours" : "Type how long, choose minutes or hours, and press Return.")
    }

    private func submit() {
        guard let minutes = StayAwakeLength.customMinutes(text, hours: hours) else {
            invalid = true
            NSSound.beep()
            return
        }
        text = ""
        choose(minutes)
    }
}

/// Only a running session keeps a screen lit, so while none runs the switch is disabled and its caption says what it
/// waits for.
struct StayAwakeScreenRow: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let settings: StayAwakeSettings

    var body: some View {
        FrogRow("Keep the screen on", caption: !model.isEnabled ? "Available while this Mac is kept awake."
                : settings.keepScreenOn ? "The display stays lit as well." : "The display can sleep while apps keep running.") {
            // While no session runs, rest the disabled knob on the off side so it never looks active.
            Toggle("Keep the screen on", isOn: Binding(get: { model.isEnabled && settings.keepScreenOn },
                                                       set: { on in feature.update { $0.keepScreenOn = on } }))
                .labelsHidden().toggleStyle(.frogSwitch).controlSize(.small).disabled(!model.isEnabled)
        }
    }
}

/// The lid-closed mode: a system setting that needs a one-time setup in Terminal, which a session does not, so its
/// access rows show only while it is on.
struct StayAwakeLidRows: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let on: Bool
    /// The popup shows the switch and its messages; the page also the access row.
    var showsAccess = true

    var body: some View {
        let lid = model.lid
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            FrogRow("Stay awake with the lid closed",
                    caption: on ? (model.lidCovered ? "Sleep is off for the whole Mac until the session ends." : "Turns off sleep for the whole Mac.")
                        : "Needs a one-time setup in Terminal.") {
                Toggle("Stay awake with the lid closed", isOn: Binding(get: { on }, set: { value in feature.update { $0.lidClosed = value } }))
                    .labelsHidden().toggleStyle(.frogSwitch).controlSize(.small)
            }
            if on {
                if showsAccess {
                    FrogRow("Access") {
                        if lid.isConfiguringAccess {
                            HStack(spacing: FrogStyle.space8) {
                                FrogSpinner()
                                Text("Finish in Terminal…").font(FrogType.small).foregroundStyle(FrogStyle.muted)
                                Button("Cancel") { lid.cancelAccessGuide() }.buttonStyle(.frog())
                            }
                        } else if lid.accessState == .ready {
                            HStack(spacing: FrogStyle.space8) {
                                Label("Ready", systemImage: "checkmark.circle.fill").font(FrogType.small)
                                    .foregroundStyle(FrogStyle.good)
                                Button("Reset…") { lid.configureAccess(.reset) }.buttonStyle(.frog()).disabled(lid.isBusy)
                            }
                        } else if lid.accessState == .checking {
                            HStack(spacing: FrogStyle.space8) {
                                FrogSpinner()
                                Text(lid.accessState.title).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                            }
                        } else {
                            HStack(spacing: FrogStyle.space8) {
                                Button("Check") { Task { await lid.refreshAccess(force: true); model.accessMayHaveChanged() } }
                                    .buttonStyle(.frog())
                                Button("Set up…") { lid.configureAccess() }.buttonStyle(.frog(.primary))
                            }
                        }
                    }
                    if case .unavailable(let message) = lid.accessState { FrogRowNote(message, tone: FrogStyle.warning) }
                } else if lid.accessState == .needsSetup {
                    FrogRowNote("Set up access on the Stay awake page.", tone: FrogStyle.warning)
                }
                if let error = lid.error {
                    FrogRowNote(error, tone: FrogStyle.warning)
                } else if let message = (showsAccess ? lid.accessNotice : nil) ?? lid.notice {
                    FrogRowNote(message)
                }
            }
        }
        .task(id: on) { if on { await lid.refreshAccess(); model.accessMayHaveChanged() } }
        // Setup finished in Terminal while a session runs: the session now also covers a closed lid.
        .onChange(of: lid.accessState) { _, _ in model.accessMayHaveChanged() }
    }
}

/// One way the menu bar cup can look, drawn as it would be with two hours and twenty minutes of four left.
struct StayAwakeStyleTile: View {
    let style: MenuBarStyle
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        let now = Date()
        let face = StayAwakeFace(style: style, on: true, startedAt: now.addingTimeInterval(-100 * 60 - 30),
                                 deadline: now.addingTimeInterval(140 * 60 + 30), now: now)
        Button(action: choose) {
            VStack(spacing: FrogStyle.space6) {
                StayAwakeIcon(face: face)
                    .foregroundStyle(FrogStyle.ink)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous).fill(FrogStyle.control))
                    .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
                        .strokeBorder(selected ? FrogStyle.accent : .clear, lineWidth: 2))
                Text(style.title).font(FrogType.small).foregroundStyle(selected ? FrogStyle.ink : FrogStyle.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Stay awake's page: where the Mac stands with the switch that changes it, then the session, the menu bar cup and
/// the shortcut.
struct StayAwakePage: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let settings: SettingsBox<StayAwakeSettings>
    let input: (any InputService)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let value = settings.value
        FrogPage {
            FrogPageHeader("Stay awake", subtitle: "Keep your Mac from sleeping for a set duration or until stopped")
            FrogSection("Session") {
                StayAwakeStatusCard(feature: feature, model: model)
                if model.resumed {
                    FrogRowNote("Resumed after Frog quit unexpectedly.")
                }
                if let notice = model.notice {
                    FrogRowNote(notice, tone: FrogStyle.warning)
                }
                // Duration sets up the next session as well as the running one, so it stays fully available.
                FrogRow("Duration", caption: model.isEnabled ? "A new length counts from now." : nil) {
                    StayAwakeDurationPicker(feature: feature, settings: value)
                }
                if value.duration == .custom {
                    FrogRow("Custom length", caption: "Up to a week.") {
                        StayAwakeCustomDuration(current: value.customMinutes) { minutes in feature.chooseCustom(minutes) }
                    }
                }
                if value.duration == .untilTime {
                    FrogRow("Until") { StayAwakeUntilPicker(feature: feature, settings: value) }
                }
                StayAwakeScreenRow(feature: feature, model: model, settings: value)
                // Keeping awake with the lid closed is a way of keeping awake too, so it sits with the session.
                StayAwakeLidRows(feature: feature, model: model, on: value.lidClosed)
                if let input {
                    FrogRow("Shortcut", caption: feature.shortcutProblem ?? "Turn Stay awake on or off") {
                        ShortcutRecorder(Binding(get: { settings.value.shortcut },
                                                 set: { combo in feature.update { $0.shortcut = combo } }),
                                         for: StayAwakeFeature.toggleAction, input: input)
                    }
                }
            }
            FrogSection("Menu bar") {
                FrogRow("Show in the menu bar", caption: "A cup that shows the session and opens its controls.") {
                    Toggle("Show in the menu bar", isOn: Binding(get: { value.menuBarItem },
                                                                 set: { on in change { $0.menuBarItem = on } }))
                }
                if value.menuBarItem {
                    FrogRow("Also while the Mac can sleep", caption: value.menuBarWhileOff
                            ? "An empty cup starts a session from the menu bar." : "The cup appears only while this Mac is kept awake.") {
                        Toggle("Also while the Mac can sleep", isOn: Binding(get: { value.menuBarWhileOff },
                                                                            set: { on in feature.update { $0.menuBarWhileOff = on } }))
                    }
                    HStack(spacing: FrogStyle.space12) {
                        ForEach(MenuBarStyle.allCases, id: \.self) { style in
                            StayAwakeStyleTile(style: style, selected: value.menuBarStyle == style) {
                                feature.update { $0.menuBarStyle = style }
                            }
                        }
                    }
                    .padding(.vertical, FrogStyle.space8)
                }
            }
        }
        .task { await model.refresh() }
    }

    private func change(_ edit: @escaping (inout StayAwakeSettings) -> Void) {
        withAnimation(reduceMotion ? nil : FrogMotion.reveal) { feature.update(edit) }
    }
}

/// Stay awake row inside Frog's main menu bar popover: orange cup tile, title, inline duration picker while off
/// (or session end time while on), and a trailing switch aligned to the menu's two edges.
struct StayAwakeMenuRow: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let settings: SettingsBox<StayAwakeSettings>

    init(feature: StayAwakeFeature) {
        self.feature = feature
        self.model = feature.model
        self.settings = feature.settings
    }

    var body: some View {
        let value = settings.value
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            HStack(spacing: FrogStyle.space10) {
                FrogIconTile(symbol: model.isEnabled ? "cup.and.saucer.fill" : "cup.and.saucer",
                             tint: stayAwakeTint, size: .sidebar)
                VStack(alignment: .leading, spacing: 0) {
                    Text(StayAwakeFeature.info.name).font(FrogType.row).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    if model.isEnabled {
                        Text(model.deadline.map { "Until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Until turned off")
                            .font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                            .frame(height: FrogStyle.compactHeight - FrogStyle.space4, alignment: .leading)
                    } else {
                        FrogDropdown(selected: value.duration,
                                     sections: [FrogDropdownSection(values: StayAwakeDurationPicker.options(value.duration))],
                                     width: 112, compact: true,
                                     item: { FrogDropdownItem(StayAwakeDurationPicker.title(of: $0, settings: value, short: true)) }) { choice in
                            feature.update { $0.duration = choice }
                        }
                        .fitToContent()
                        .accessibilityLabel("Stay-awake duration")
                        // Align the value text with "Stay awake" above; only the hover fill reaches past.
                        .padding(.leading, -7)
                        .frame(height: FrogStyle.compactHeight - FrogStyle.space4)
                    }
                }
                Spacer(minLength: FrogStyle.space6)
                Toggle("Stay awake", isOn: Binding(get: { model.isEnabled }, set: { feature.setEnabled($0) }))
                    .labelsHidden().toggleStyle(.frogSwitch).controlSize(.small)
                    .accessibilityHint("Keep this Mac awake")
            }
            .padding(.horizontal, FrogStyle.rowPadding).padding(.vertical, FrogStyle.space6)
            if let notice = model.notice {
                Text(String(notice.prefix(300))).font(FrogType.caption)
                    .foregroundStyle(FrogStyle.warning).lineLimit(2)
                    .padding(.horizontal, FrogStyle.rowPadding).padding(.bottom, FrogStyle.space6)
                    .help("Open Stay awake for details.")
            }
        }
        .task { await model.refresh() }
    }
}

/// The menu bar cup's popup: unified with MonitorPopup and UsagePopup (292 pt wide, 40 pt header with open-page
/// action, cards inset by `panelCardInset`, and `FrogFooter` on `frogFooterBand()`).
struct StayAwakePopup: View {
    static let width: CGFloat = 292
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let settings: SettingsBox<StayAwakeSettings>
    var openPage: () -> Void = {}
    var close: () -> Void = {}

    var body: some View {
        let value = settings.value
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: FrogStyle.space8) {
                    FrogIconTile(symbol: model.isEnabled ? "cup.and.saucer.fill" : "cup.and.saucer",
                                 tint: stayAwakeTint, size: .sidebar)
                    Text(StayAwakeFeature.info.name).font(FrogType.section).lineLimit(1).fixedSize()
                    Spacer(minLength: FrogStyle.space6)
                    IconAction("Open Stay awake", symbol: "arrow.up.forward.app", bordered: true) {
                        close()
                        openPage()
                    }
                }
                .padding(.horizontal, FrogStyle.cardPadding).frame(height: 40)
                VStack(alignment: .leading, spacing: FrogStyle.space4) {
                    StayAwakeStatusCard(feature: feature, model: model, compact: true)
                        .padding(.horizontal, FrogStyle.rowPadding)
                        .background(FrogStyle.inset, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                        .padding(.horizontal, FrogStyle.listInset)
                        .padding(.top, FrogStyle.listInset)
                    VStack(alignment: .leading, spacing: 0) {
                        FrogRow("Duration") { StayAwakeDurationPicker(feature: feature, settings: value, compact: true) }
                        if value.duration == .custom {
                            FrogRow("Custom length") {
                                StayAwakeCustomDuration(current: value.customMinutes) { minutes in feature.chooseCustom(minutes) }
                            }
                        }
                        if value.duration == .untilTime {
                            FrogRow("Until") { StayAwakeUntilPicker(feature: feature, settings: value, compact: true) }
                        }
                        StayAwakeScreenRow(feature: feature, model: model, settings: value)
                        StayAwakeLidRows(feature: feature, model: model, on: value.lidClosed, showsAccess: false)
                        if let notice = model.notice {
                            FrogRowNote(String(notice.prefix(300)), tone: FrogStyle.warning)
                        }
                    }
                    .padding(.horizontal, FrogStyle.rowInset)
                    .padding(.bottom, FrogStyle.space4)
                }
                .frogCardSurface()
                .padding(.bottom, FrogStyle.space8)
            }
            .padding([.horizontal, .top], FrogStyle.panelCardInset)
            FrogFooter {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    FrogFooterStatus(footerStatusText, tone: model.isEnabled ? .good : .off)
                }
            } actions: {
                FrogFooterHint("Close", keys: "esc", action: close)
            }
        }
        .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
        .font(FrogType.body).foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent).controlSize(.small)
        .frogPanel()
        .task { await model.refresh() }
    }

    private var footerStatusText: String {
        guard model.isEnabled else { return "Off" }
        if let deadline = model.deadline {
            return "Until \(deadline.formatted(date: .omitted, time: .shortened))"
        }
        return "Active"
    }
}
