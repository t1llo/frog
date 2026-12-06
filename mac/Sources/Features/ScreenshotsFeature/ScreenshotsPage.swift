import AppKit
import FrogCapture
import FrogCore
import FrogKit
import SwiftUI

/// Screenshots' page: what was copied last, where macOS saves screenshots, and the options.
struct ScreenshotsPage: View {
    let feature: ScreenshotsFeature
    let model: ScreenshotsModel
    @Bindable var settings: SettingsBox<ScreenshotsSettings>

    var body: some View {
        FrogPage {
            ScreenshotsStatus(model: model)
            FrogSection(footer: targetNote) {
                FrogRow(folderTitle, caption: "Where macOS saves screenshots") {
                    Button("Show in Finder") { feature.showSaveFolder() }
                        .buttonStyle(.frog())
                        .disabled(model.location == nil)
                }
                FrogRow("Latest screenshot", caption: model.message ?? "Copy it again") {
                    Button("Copy") {
                        Task {
                            do {
                                try await feature.copyLatest()
                                model.message = nil
                            } catch {
                                model.message = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.frog())
                }
            }
            FrogSection("Options") {
                FrogRow("Copy the file too", caption: "Pastes as a file in Finder, Mail and chats. Waits until macOS saves it") {
                    Toggle("Copy the file too", isOn: $settings.value.copyFile).labelsHidden()
                }
                FrogRow("Copy screen recordings", caption: "As a file, once the recording is saved") {
                    Toggle("Copy screen recordings", isOn: $settings.value.copyRecordings).labelsHidden()
                }
                FrogRow("Play a sound", caption: "When a screenshot is on the clipboard") {
                    Toggle("Play a sound", isOn: $settings.value.playSound).labelsHidden()
                }
            }
        }
        .task { await feature.refreshLocation() }
    }

    private var folderTitle: String {
        guard let folder = model.location?.folder else { return "Save folder" }
        return (folder.path as NSString).abbreviatingWithTildeInPath
    }

    /// Frog sees only screenshots macOS saves as files.
    private var targetNote: String? {
        guard let location = model.location, !location.savesScreenshotsAsFiles else { return nil }
        if location.screenshotTarget == "clipboard" {
            return "macOS puts screenshots on the clipboard itself, without saving a file. To keep a file too, choose a folder in Screenshot's Options (⇧⌘5)"
        }
        return "macOS sends screenshots to an app instead of a folder, so Frog doesn't see them. Choose a folder in Screenshot's Options (⇧⌘5)"
    }
}

/// The page's state: what was copied last, as Stay awake shows its session.
private struct ScreenshotsStatus: View {
    let model: ScreenshotsModel

    var body: some View {
        FrogSection {
            HStack(spacing: FrogStyle.space12) {
                FrogIconTile(symbol: ScreenshotsFeature.info.symbol, tint: .teal, size: .header)
                VStack(alignment: .leading, spacing: FrogStyle.space2) {
                    Text(model.lastCopied == nil ? "Ready to copy" : "Copied to the clipboard")
                        .font(FrogType.title).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(Self.caption(model.lastCopied, at: context.date))
                            .font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: FrogStyle.space8)
            }
            .padding(.vertical, FrogStyle.space12)
            .accessibilityElement(children: .combine)
        }
    }

    static func caption(_ copied: ScreenshotsModel.Copied?, at now: Date) -> String {
        guard let copied else { return "Take a screenshot as usual (⇧⌘4 or ⇧⌘5), then paste it anywhere" }
        let when = copied.time.formatted(.relative(presentation: .named, unitsStyle: .wide))
        return "\(copied.name) · \(when)"
    }
}
