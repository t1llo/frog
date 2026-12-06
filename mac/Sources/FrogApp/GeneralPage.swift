import AppKit
import FrogCore
import FrogKit
import ServiceManagement
import SwiftUI

/// Frog's own settings: opening at login, every feature with its switch, and where Frog keeps its files.
struct GeneralPage: View {
    let model: SettingsModel
    @State private var login = LoginItem()

    var body: some View {
        FrogPage {
            FrogSection("Startup", footer: login.problem) {
                FrogRow("Open at login", caption: "Frog starts in the menu bar when you log in.") {
                    Toggle("Open at login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                }
            }
            FrogSection("Features", count: model.features.count) {
                ForEach(model.features, id: \.id) { info in
                    FrogRow(info.name, caption: info.summary) {
                        Button { model.route = .feature(info.id) } label: {
                            FrogIconTile(symbol: info.symbol, tint: FeatureTints.tint(for: info.id), size: .list,
                                         dimmed: !model.isEnabled(info.id))
                        }
                        .buttonStyle(.plain).help("Open \(info.name)")
                    } control: {
                        FeatureSwitch(model: model, info: info)
                    }
                }
            }
            FrogSection("About") {
                FrogRow("Version", caption: Self.version) {
                    FrogMark(size: 24)
                }
                FrogRow("Settings", caption: (AppDirectories.support.path as NSString).abbreviatingWithTildeInPath) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppDirectories.support])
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
