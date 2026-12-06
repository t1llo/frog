import FrogAccessibility
import FrogCore
import FrogPasteboard
import FrogSelection

extension AppEnvironment {
    /// Registers FrogSelection's live service under its protocol, over the Accessibility and pasteboard services
    /// registered before it. Building it is cheap: nothing observes or polls until a feature captures or watches.
    static func registerSelection(_ services: Services) {
        let accessibility = services.resolve((any AccessibilityService).self)
        let pasteboard = services.resolve((any PasteboardService).self)
        services.register((any SelectionService).self,
                          LiveSelectionService(accessibility: accessibility, pasteboard: pasteboard))
    }
}
