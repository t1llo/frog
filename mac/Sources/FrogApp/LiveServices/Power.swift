import FrogCore
import FrogPower

extension AppEnvironment {
    /// Registers FrogPower's live services under their protocols. Owned by whoever builds FrogPower.
    static func registerPower(_ services: Services) {
        let power = LivePowerService()
        services.register((any PowerService).self, power)
        // The lid-closed setting outlives Frog. If an earlier run left it on (a crash, a force quit), sleep is
        // restored now, whether Stay awake is on or not. One file check when there is nothing to restore.
        power.recoverAtLaunch()
    }
}
