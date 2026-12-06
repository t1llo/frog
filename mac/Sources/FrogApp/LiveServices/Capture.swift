import FrogCore
import FrogCapture

extension AppEnvironment {
    /// Registers FrogCapture's live services under their protocols. Owned by whoever builds FrogCapture.
    /// Building the service starts nothing: the screenshot watch begins with the first `captures()` stream and
    /// ScreenCaptureKit (and its permission prompt) with the first window or display image.
    static func registerCapture(_ services: Services) {
        services.register((any CaptureService).self, LiveCaptureService())
    }
}
