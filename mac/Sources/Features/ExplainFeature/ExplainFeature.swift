public import FrogCore
public import SwiftUI
import FrogKit

/// Ask about selected text. Placeholder until its step of the rebuild (docs/rebuild/architecture.md, "How the rebuild runs").
@MainActor
public final class ExplainFeature: Feature {
    public static let info = FeatureInfo(id: "explain", name: "Explain", symbol: "questionmark.bubble", group: .text,
                                         summary: "Ask about selected text")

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
