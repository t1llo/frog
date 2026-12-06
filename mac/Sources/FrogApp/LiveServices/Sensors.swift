import Foundation
import FrogCore
import FrogSensors

extension AppEnvironment {
    /// Registers FrogSensors's live services under their protocols. Owned by whoever builds FrogSensors.
    /// Building the service starts nothing: it samples only while the System monitor shows readings.
    static func registerSensors(_ services: Services) {
        let storageLog = AppDirectories.support.appendingPathComponent(StorageLog.fileName)
        services.register((any SensorService).self, LiveSensorService(storageLog: storageLog))
    }
}
