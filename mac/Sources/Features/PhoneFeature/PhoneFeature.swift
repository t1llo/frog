import Foundation
public import FrogCore
import FrogPasteboard
public import SwiftUI

/// Phone: pairs Android phones running Frog Companion and shares clipboard items and files over
/// Wi-Fi (Bonjour + TCP) or Bluetooth LE. Off by default; while off, nothing listens or advertises.
@MainActor
public final class PhoneFeature: Feature {
    public static let info = FeatureInfo(
        id: "phone",
        name: "Phone",
        symbol: "iphone",
        group: .tools,
        summary: "Share the clipboard and files with your Android phone",
        enabledByDefault: false
    )

    static let sendClipboardID: ActionID = "phone.send"
    static let pairPhoneID: ActionID = "phone.pair"

    private let context: FeatureContext
    let settings: SettingsBox<PhoneSettings>
    public let controller: PhoneController

    public convenience init(context: FeatureContext) {
        let isLiveApp = Bundle.main.bundleURL.pathExtension == "app"
            && ProcessInfo.processInfo.environment["FROG_SUPPORT_DIR"] == nil
        let support = AppDirectories.support
        let pairings = PhonePairingStore(
            fileURL: PhonePairingStore.defaultFile(in: support),
            secrets: isLiveApp ? KeychainPhoneSecretStore() : InMemoryPhoneSecretStore()
        )
        let downloads = isLiveApp ? nil : support.appendingPathComponent("Downloads", isDirectory: true)
        self.init(context: context, pairings: pairings, downloads: downloads,
                  startsTransports: isLiveApp, postsNotifications: isLiveApp)
    }

    init(context: FeatureContext, pairings: PhonePairingStore, downloads: URL?,
         startsTransports: Bool, postsNotifications: Bool) {
        self.context = context
        self.settings = context.settings(PhoneSettings.self)
        let pasteboard = context.service((any PasteboardService).self)
        self.controller = PhoneController(
            store: pairings,
            pasteboard: pasteboard,
            downloads: downloads,
            autoSend: settings.value.autoSend,
            startsTransports: startsTransports,
            postsNotifications: postsNotifications
        )
    }

    public func start() async {
        controller.autoSend = settings.value.autoSend
        controller.start()
        context.actions.register([
            Action(id: Self.sendClipboardID, title: "Send clipboard to phone",
                   keywords: ["phone", "android", "companion", "send", "share", "files", "copy"],
                   symbol: Self.info.symbol) { [weak self] _ in
                _ = await self?.controller.sendClipboard()
            },
            Action(id: Self.pairPhoneID, title: "Pair a phone",
                   keywords: ["phone", "android", "companion", "connect", "qr"],
                   symbol: "qrcode") { [weak self] _ in
                guard let self else { return }
                self.controller.beginPairing()
                if let navigation = self.context.services.resolveIfPresent((any AppNavigation).self) {
                    navigation.showSettings(Self.info.id)
                }
            },
        ], owner: Self.info.id)
    }

    public func stop() async {
        controller.stop()
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(PhonePage(phone: controller, settings: settings) { [weak self] enabled in
            guard let self else { return }
            self.settings.value.autoSend = enabled
            self.controller.autoSend = enabled
        })
    }
}
