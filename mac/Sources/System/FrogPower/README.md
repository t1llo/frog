# FrogPower

The Mac's power, behind `PowerService`: holds that keep the Mac and its screen awake, the system-wide
"sleep disabled" setting that keeps it awake with the lid closed, power sources, and sleep and wake.

## Getting the service

```swift
// Composition root (FrogApp/LiveServices/Power.swift)
let power = LivePowerService()
services.register((any PowerService).self, power)
power.recoverAtLaunch()          // restores sleep if a crashed run left the lid-closed setting on

// At quit (before the app terminates)
let restored = await power.prepareToQuit()   // false: sleep could not be restored, say so

// A feature
let power: any PowerService = context.service()
// A test
let power = FakePowerService()   // counts assertions, sends power and sleep events on request
```

## Keeping awake

```swift
var hold: AwakeHold? = power.holdAwake(screen: true, reason: "Frog's Stay awake is on")
hold?.isHolding          // false when macOS refused an assertion
hold?.release()          // or drop it: a dropped hold releases itself
```

A hold is IOPM assertions: `PreventUserIdleSystemSleep`, plus `PreventUserIdleDisplaySleep` with `screen` (the screen
then also does not lock), which is what `caffeinate -i` and `caffeinate -d -i` take. A screen hold also declares user
activity once, so a display about to dim stays on. Holds need no setup and no permission, and macOS releases them when
Frog quits or crashes, so they can never outlive Frog. To change `screen`, take the new hold before releasing the old
one; the Mac then never has a moment without one.

## The lid-closed setting

`power.lidClosedSleep` (`LidClosedSleep`, `@Observable`) is the system-wide `pmset -a disablesleep` setting, which keeps
the Mac awake with its lid closed. It needs a one-time setup: a Terminal guide (`SetupGuide`) adds a sudoers rule in
`/etc/sudoers.d/frog-awake` that allows exactly `pmset -a disablesleep 0` and `1` without a password. The password goes
to `sudo` in Terminal, never to Frog. `configureAccess(.reset)` restores sleep first, then empties that file.

- It reads nothing until a feature turns it on (`configureFeature(enabled: true)`); its once-a-minute check runs only
  while the setting is on or Frog owns it.
- Before turning the setting on it writes `stay-awake-session.json` in the support folder, naming this process (pid
  and start time). The setting outlives Frog, so `prepareToQuit()` restores sleep, and at the next launch
  `recoverAtLaunch()` restores it after a crash. It never resumes the setting by itself. A marker whose process still
  runs (another copy of Frog) is left alone.
- Every change reads the setting back; a command that "succeeded" but did not apply is an error.
- It refuses to turn on below 20 % on battery, and turns itself off (notice "Low battery · Sleep restored") when an
  unplugged battery drops below that.
- `sudo -n -k -ll` checks access without running anything and ignores cached admin credentials, so an admin login is
  never mistaken for lasting access.

## Power sources, sleep and wake

```swift
power.observePowerSources { sources in … }.store(in: &observations)   // IOPS notifications, no polling
power.observeSleepWake { event in if event == .didWake { … } }.store(in: &observations)
let sources = await power.powerSources()                              // read off the main actor
```

Nothing is watched while no observation exists. `PowerSources.read()` is a few system calls, no subprocess.

## Tests

`FakePowerService` (with `FakeAssertionBackend` and `FakeSleepSettingSystem`) covers everything without touching the
Mac: tests check which assertions are held, drive the sleep setting and battery in memory, and send power and wake
events. `LidClosedSleep` takes a directory for its marker, so tests use a temporary folder.
