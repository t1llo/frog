import Foundation
import Testing
@testable import FrogSensors

struct BatteryRegistryTests {
    private func properties(current: Any = -1_500, external: Bool = false, charging: Bool = false) -> [String: Any] {
        ["BatteryInstalled": true, "ExternalConnected": external, "IsCharging": charging, "Voltage": 12_000,
         "InstantAmperage": current]
    }

    @Test func millivoltsAndSignedMilliampsGiveTheBatterysDirection() {
        #expect(BatteryRegistry.flow(properties: properties()) == .drawing(watts: 18))
        #expect(BatteryRegistry.flow(properties: properties(current: 2_000, external: true, charging: true)) == .charging(watts: 24))
        // A plugged-in Mac may draw extra from the battery.
        #expect(BatteryRegistry.flow(properties: properties(external: true)) == .drawing(watts: 18))
        #expect(BatteryFlow.charging(watts: 24).watts == 24)
    }

    @Test func wholeMacDrawTemperatureFullChargeAndHealthFromOneSnapshot() {
        var values = properties(current: 0, external: true)
        values["PowerTelemetryData"] = ["SystemLoad": 26_778, "SystemPowerIn": 26_778]
        values["Temperature"] = 3_071
        values["FullyCharged"] = true
        values["DesignCapacity"] = 6_075
        values["AppleRawMaxCapacity"] = 5_468
        values["MaxCapacity"] = 100
        values["CycleCount"] = 212
        #expect(BatteryRegistry.flow(properties: values) == nil, "A full battery on the adapter moves no power")
        #expect(abs((BatteryRegistry.systemWatts(properties: values) ?? 0) - 26.778) < 0.001)
        #expect(abs((BatteryRegistry.celsius(properties: values) ?? 0) - 30.71) < 0.001)
        #expect(BatteryRegistry.fullyCharged(properties: values))
        #expect(abs((BatteryRegistry.maximumCapacity(properties: values) ?? 0) - 0.9001) < 0.001)
        #expect(BatteryRegistry.cycleCount(properties: values) == 212)

        values["PowerTelemetryData"] = ["SystemLoad": 0]
        values["Temperature"] = 12_000
        values["AppleRawMaxCapacity"] = nil
        values["CycleCount"] = -4
        #expect(BatteryRegistry.systemWatts(properties: values) == nil, "No load is no reading")
        #expect(BatteryRegistry.celsius(properties: values) == nil, "120 °C is a broken counter")
        #expect(BatteryRegistry.maximumCapacity(properties: values) == nil, "MaxCapacity 100 is a percentage on Apple silicon")
        #expect(BatteryRegistry.cycleCount(properties: values) == nil)
        #expect(BatteryRegistry.systemWatts(properties: [:]) == nil)
        // Intel: MaxCapacity in mAh.
        #expect(BatteryRegistry.maximumCapacity(properties: ["DesignCapacity": 5_000, "MaxCapacity": 4_000]) == 0.8)
    }

    @Test func signedAndUnsigned32And64BitEncodingsAgree() {
        let encodings: [NSNumber] = [NSNumber(value: Int32(-1_500)), NSNumber(value: Int64(-1_500)),
                                     NSNumber(value: UInt32(bitPattern: -1_500)), NSNumber(value: UInt64(bitPattern: -1_500))]
        for value in encodings {
            #expect(BatteryRegistry.flow(properties: properties(current: value)) == .drawing(watts: 18))
        }
        // Unsigned 16-bit raw bus values are not the published signed contract.
        #expect(BatteryRegistry.flow(properties: properties(current: UInt16(bitPattern: -1_500))) == nil)
    }

    @Test func instantCurrentWinsAndTheAverageIsOnlyAFallbackWhenAbsent() {
        var values = properties()
        values["Amperage"] = -500
        #expect(BatteryRegistry.flow(properties: values) == .drawing(watts: 18))
        values.removeValue(forKey: "InstantAmperage")
        #expect(BatteryRegistry.flow(properties: values) == .drawing(watts: 6))
        for invalid: Any in [0, "-1500", NSNull(), 80_000] {
            values["InstantAmperage"] = invalid
            #expect(BatteryRegistry.flow(properties: values) == nil, "An invalid current is not replaced by a stale average")
        }
        values.removeValue(forKey: "InstantAmperage")
        values.removeValue(forKey: "Amperage")
        #expect(BatteryRegistry.flow(properties: values) == nil)
    }

    @Test func missingFlagsAndInconsistentStatesAreUnavailable() {
        for key in ["BatteryInstalled", "ExternalConnected", "IsCharging", "Voltage"] {
            var values = properties()
            values.removeValue(forKey: key)
            #expect(BatteryRegistry.flow(properties: values) == nil, "\(key)")
        }
        var desktop = properties()
        desktop["BatteryInstalled"] = false
        #expect(BatteryRegistry.flow(properties: desktop) == nil)
        #expect(BatteryRegistry.flow(properties: properties(current: 1_000)) == nil)
        #expect(BatteryRegistry.flow(properties: properties(current: 1_000, external: true)) == nil)
        #expect(BatteryRegistry.flow(properties: properties(current: 1_000, charging: true)) == nil)
        #expect(BatteryRegistry.flow(properties: properties(external: true, charging: true)) == nil)
    }

    @Test func malformedAndImplausibleMeasurementsNeverBecomeWatts() {
        for voltage: Any in [0, -12_000, 100, 65_535, UInt64.max, true, "12000", Double.nan] {
            var values = properties()
            values["Voltage"] = voltage
            #expect(BatteryRegistry.flow(properties: values) == nil, "Invalid voltage: \(voltage)")
        }
        for current: Any in [0, -20_001, 20_001, Int64.min, UInt64(1) << 40, false, "-1500", Double.infinity, -1_500.5] {
            #expect(BatteryRegistry.flow(properties: properties(current: current)) == nil, "Invalid current: \(current)")
        }
        var excessive = properties(current: -20_000)
        excessive["Voltage"] = 25_000
        #expect(BatteryRegistry.flow(properties: excessive) == nil, "500 W is outside laptop bounds")
        #expect(BatteryRegistry.flow(properties: properties(current: -1)) == .drawing(watts: 0.012),
                "A small valid current is not rounded to an invented zero")
    }
}
