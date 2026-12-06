import Foundation
import Synchronization

/// The model settings as the services read them, off the main actor. `ModelManager` writes it whenever the settings
/// change; reading it never waits on the main actor.
final class IntelligenceState: Sendable {
    private let settings: Mutex<ModelsSettings>

    init(_ settings: ModelsSettings = ModelsSettings()) {
        self.settings = Mutex(settings)
    }

    var current: ModelsSettings { settings.withLock { $0 } }

    func update(_ new: ModelsSettings) { settings.withLock { $0 = new } }
}
