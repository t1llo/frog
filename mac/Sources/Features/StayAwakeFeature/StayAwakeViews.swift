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
            FrogIconTile(symbol: on ? "cup.and.saucer.fill" : "cup.and.saucer", tint: stayAwakeTint,
                         size: compact ? .list : .header)
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(model.title).font(compact ? FrogType.rowMedium : FrogType.title).foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                // The time left counts down by the minute while a session with an end runs.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(model.caption(at: model.now)).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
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
            Toggle("Keep the screen on", isOn: Binding(get: { settings.keepScreenOn },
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
            FrogPageHeader("Stay awake", subtitle: "Keep your Mac from sleeping, for a while or until you stop it.")
            FrogSection { StayAwakeStatusCard(feature: feature, model: model) }
            if model.resumed {
                FrogRowNote("Resumed after Frog quit unexpectedly.")
                    .padding(.horizontal, FrogStyle.rowInset)
            }
            if let notice = model.notice {
                FrogRowNote(notice, tone: FrogStyle.warning).padding(.horizontal, FrogStyle.rowInset)
            }
            FrogSection("Session") {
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
            if let input {
                FrogSection("Shortcut") {
                    FrogRow("Turn Stay awake on or off", caption: feature.shortcutProblem) {
                        ShortcutRecorder(Binding(get: { settings.value.shortcut },
                                                 set: { combo in feature.update { $0.shortcut = combo } }),
                                         for: StayAwakeFeature.toggleAction, input: input)
                    }
                }
            }
        }
        .task { await model.refresh() }
    }

    private func change(_ edit: @escaping (inout StayAwakeSettings) -> Void) {
        withAnimation(reduceMotion ? nil : FrogMotion.reveal) { feature.update(edit) }
    }
}

/// The menu bar cup's popup: the status card, how long, and the session's settings.
struct StayAwakePopup: View {
    let feature: StayAwakeFeature
    let model: StayAwakeModel
    let settings: SettingsBox<StayAwakeSettings>

    var body: some View {
        let value = settings.value
        VStack(alignment: .leading, spacing: FrogStyle.panelCardGap) {
            StayAwakeStatusCard(feature: feature, model: model, compact: true)
                .padding(.horizontal, FrogStyle.rowInset)
                .frogCardSurface()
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
            .frogCardSurface()
        }
        .padding(FrogStyle.panelCardInset)
        .frame(width: 340)
        .frogPanel()
        .task { await model.refresh() }
    }
}
