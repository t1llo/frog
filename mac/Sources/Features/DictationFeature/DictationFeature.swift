public import FrogCore
public import SwiftUI
import FrogKit

/// Speak instead of typing. Placeholder until its step of the rebuild (docs/rebuild/architecture.md, "How the rebuild runs").
@MainActor
public final class DictationFeature: Feature {
    public static let info = FeatureInfo(id: "dictation", name: "Dictation", symbol: "waveform", group: .text,
                                         summary: "Speak instead of typing")

    private let context: FeatureContext

    public init(context: FeatureContext) {
        self.context = context
    }

    public func start() async {}

    public func stop() async {}

    public func settingsView() -> AnyView {
        AnyView(PlaceholderPage(info: Self.info))
    }
}
