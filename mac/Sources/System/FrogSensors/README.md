# FrogSensors

CPU, GPU, memory, storage, network and power readings for the System monitor, sampled off the main actor and
only while someone listens (architecture.md, rule 6).

## Using it

The composition root registers one instance:

```swift
services.register((any SensorService).self,
                  LiveSensorService(storageLog: AppDirectories.support.appendingPathComponent(StorageLog.fileName)))
```

A feature subscribes for what it shows, at the rate it shows it, and cancels when it is no longer on screen:

```swift
let sensors: any SensorService = context.service()
task = Task {
    for await snapshot in sensors.readings(SensorRequest(kinds: [.cpu, .gpu, .memory], interval: .seconds(2))) {
        model.show(snapshot)   // hop to the main actor; the read already happened off it
    }
}
task.cancel()
```

- **Shared sampler.** All subscribers share one sampling loop on an actor. It runs at the shortest interval asked
  for (never under 0.5 s) and reads the union of the kinds. Each subscriber hears at about its own interval. A new
  subscriber gets the newest reading at once when it is recent and covers its kinds.
- **Nothing runs without a subscriber.** The last subscription ending stops the loop and the sleep watcher.
- **Sleep and screen lock.** Sampling pauses while the Mac sleeps, every display sleeps, the screen is locked or
  another user's session is active, and restarts on wake/unlock with fresh baselines, so a pause never reads as load.
  Samples more than 30 s apart also start new baselines.
- **Deltas.** CPU (total and per core) and network are deltas: the first reading after a new baseline gives
  `.measuring` / nil, the next one (taken after at most a second) gives the value. A reading asked for less than
  0.5 s after the last repeats it instead of measuring a sliver.

## Kinds and what they cost

| Kind | Source | Notes |
| --- | --- | --- |
| `.cpu` | `host_processor_info` tick deltas | `cpu` (all cores) and `cores` (each). 32-bit wraparound handled; a reset is no reading. |
| `.gpu` | IOAccelerator `PerformanceStatistics["Device Utilization %"]` | The busiest device; `.unavailable` where no driver reports it. |
| `.memory` | `host_statistics64`, `vm.swapusage`, `kern.memorystatus_vm_pressure_level` | Used = app + wired + compressed, as Activity Monitor counts it. |
| `.storage` | `/System/Volumes/Data` resource values | Free includes purgeable space, as Finder shows it. Read at most every 30 s. With a storage log, `availableDayAgo` says what was free about 24 h ago. |
| `.volumes` | `mountedVolumeURLs` | Local, browsable volumes. At most every 30 s. |
| `.network` | `sysctl NET_RT_IFLIST2` 64-bit counters | Physical interfaces only (`en*`, `pdp_ip*`); VPN tunnels would count twice. |
| `.power` | IOPS power sources, AppleSmartBattery registry, `ProcessInfo` | Charge, charging, minutes remaining, health, maximum capacity, cycles, battery flow (W), whole-Mac draw (W), battery °C, thermal state, Low Power Mode. |

All parsing and delta math (`CPUDelta`, `CPUMeter`, `NetworkMeter`, `MemoryPages`, `GPUMath`, `BatteryRegistry`,
`PowerSourcesInfo`, `StorageLog`) is pure and tested with recorded values.

## Testing

`LiveSensorService(reader:sleepEvents:)` takes any `SensorReader` and a sleep/wake stream, so tests drive the
scheduling with recorded snapshots and no system calls. `sampleCount()` and `isSampling()` let a test check that
nothing samples without a subscriber.
