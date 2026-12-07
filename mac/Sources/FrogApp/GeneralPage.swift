import AppKit
import FrogCore
import FrogKit
import ServiceManagement
import SwiftUI

/// Frog's own settings: identity and version at a glance, startup and settings folder, software updates, and every
/// feature with its on/off switch.
struct GeneralPage: View {
    let model: SettingsModel
    @State private var login = LoginItem()

    var body: some View {
        let updates = UpdateService.shared
        FrogPage {
            FrogPageHeader("General", subtitle: "Frog and its features")
            HStack(spacing: FrogStyle.space12) {
                FrogMark(size: 40)
                VStack(alignment: .leading, spacing: FrogStyle.space2) {
                    Text("Frog").font(FrogType.title).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    Text(Self.versionDisplay).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                }
                Spacer(minLength: FrogStyle.space8)
                if let version = updates.readyVersion {
                    HStack(spacing: FrogStyle.space8) {
                        FrogStatusLabel("Version \(version) ready", tone: .warning)
                        Button("Install…") { updates.check() }.buttonStyle(.frog(.primary))
                    }
                } else if updates.isStarted {
                    FrogStatusLabel("Up to date", tone: .good)
                } else {
                    FrogStatusLabel("Updates off", tone: .off)
                }
            }
            .padding(.horizontal, FrogStyle.rowInset)
            .padding(.vertical, FrogStyle.space4)
            FrogSection("Startup & files", footer: login.problem) {
                FrogRow("Open at login", caption: "Frog starts in the menu bar when you log in.") {
                    Toggle("Open at login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                }
                FrogRow("Settings folder", caption: (AppDirectories.support.path as NSString).abbreviatingWithTildeInPath) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppDirectories.support])
                    }
                }
            }
            FrogSection("Updates", footer: updates.isStarted ? nil : "Automatic updates are available in the signed Frog app.") {
                if let version = updates.readyVersion {
                    FrogRow("Version \(version) is ready", caption: "Frog installs it when it quits.") {
                        Button("Install and relaunch…") { updates.check() }
                            .buttonStyle(.frog(.primary))
                    }
                }
                FrogRow("Check automatically", caption: "Check for new releases in the background.") {
                    Toggle("Check automatically", isOn: Binding(
                        get: { updates.automaticChecks },
                        set: { updates.setAutomaticChecks($0) }
                    ))
                    .frogDisabled(updates.isStarted ? nil : "Available in the signed Frog app")
                }
                FrogRow("Download updates automatically", caption: updates.isStarted && !updates.automaticChecks ? "Turn on automatic checks first." : "Prepare updates in the background and install on quit.") {
                    Toggle("Download updates automatically", isOn: Binding(
                        get: { updates.automaticDownloads },
                        set: { updates.setAutomaticDownloads($0) }
                    ))
                    .frogDisabled(!updates.isStarted ? "Available in the signed Frog app" : !updates.automaticChecks ? "Turn on automatic checks first" : nil)
                }
                FrogRow("Software updates", caption: updates.isStarted ? "Current version: \(Self.version)" : nil) {
                    Button("Check for updates") { updates.check() }
                        .frogDisabledShowingReason(updates.isStarted && !updates.canCheck ? "Checking…" : nil)
                        .frogDisabled(!updates.isStarted ? "Available in the signed Frog app" : nil)
                }
            }
            FrogSection("Features", count: model.features.count) {
                ForEach(model.features, id: \.id) { info in
                    FrogRow(info.name, caption: info.summary) {
                        Button { model.navigate(to: .feature(info.id)) } label: {
                            FrogIconTile(symbol: info.symbol, tint: FeatureTints.tint(for: info.id), size: .list,
                                         dimmed: !model.isEnabled(info.id))
                        }
                        .buttonStyle(.plain).help("Open \(info.name)")
                    } control: {
                        FeatureSwitch(model: model, info: info)
                    }
                }
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "Development build"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    static var versionDisplay: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String, !short.isEmpty else {
            return "Development build"
        }
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "Version \(short) (\(build))"
        }
        return "Version \(short)"
    }
}

/// Whether Frog opens at login, through the system's login items. A build that is not an app bundle cannot
/// register itself, and says so.
@MainActor
@Observable
final class LoginItem {
    @ObservationIgnored private let readStatus: () -> SMAppService.Status
    @ObservationIgnored private let registerAction: () throws -> Void
    @ObservationIgnored private let unregisterAction: () throws -> Void

    private(set) var enabled: Bool
    private(set) var problem: String?

    init(
        readStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
        register: @escaping () throws -> Void = { try SMAppService.mainApp.register() },
        unregister: @escaping () throws -> Void = { try SMAppService.mainApp.unregister() }
    ) {
        self.readStatus = readStatus
        self.registerAction = register
        self.unregisterAction = unregister
        self.enabled = readStatus() == .enabled
    }

    func refresh() {
        enabled = readStatus() == .enabled
    }

    func set(_ on: Bool) {
        do {
            if on { try registerAction() } else { try unregisterAction() }
            problem = nil
        } catch {
            problem = "macOS did not change the login item: \(error.localizedDescription)"
        }
        refresh()
    }
}
