/// Lets a feature bring Frog's own windows forward: its settings page, say, from a command bar action.
/// FrogApp registers the live one; features resolve `(any AppNavigation).self`.
@MainActor
public protocol AppNavigation: AnyObject {
    /// Opens the settings window on a feature's page, or on General when `feature` is nil, and activates Frog.
    func showSettings(_ feature: FeatureID?)
}

extension FeatureContext {
    /// Opens this feature's settings page. Does nothing in tests that registered no navigation.
    public func showOwnPage() {
        services.resolveIfPresent((any AppNavigation).self)?.showSettings(id)
    }
}
