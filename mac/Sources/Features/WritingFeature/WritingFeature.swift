public import FrogCore
public import SwiftUI
import FrogKit

/// Rewrite selected text with your rules. Placeholder until its step of the rebuild (docs/rebuild/architecture.md, "How the rebuild runs").
@MainActor
public final class WritingFeature: Feature {
    public static let info = FeatureInfo(id: "writing", name: "Writing", symbol: "text.cursor", group: .text,
                                         summary: "Rewrite selected text with your rules")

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
