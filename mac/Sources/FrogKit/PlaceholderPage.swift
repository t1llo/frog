public import SwiftUI
public import FrogCore

/// The page of a feature that is not rebuilt yet.
public struct PlaceholderPage: View {
    let info: FeatureInfo

    public init(info: FeatureInfo) { self.info = info }

    public var body: some View {
        FrogEmptyState(symbol: info.symbol, title: info.name, message: "\(info.summary). Not rebuilt yet.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
