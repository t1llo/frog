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
    private(set) var enabled = SMAppService.mainApp.status == .enabled
    private(set) var problem: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = nil
        } catch {
            problem = "macOS did not change the login item: \(error.localizedDescription)"
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}
