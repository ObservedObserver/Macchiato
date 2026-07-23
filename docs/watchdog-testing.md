# Sleep Watchdog Testing

The sleep watchdog runs only while **Keep Awake** is enabled. It reacts to
changes to the macOS power-management preferences, system wake, and power-source
changes. A 60-second timer with six seconds of leeway is the fallback if an
event is missed.

Routine healthy checks are intentionally silent. Unified logging records only
drift recovery and errors under the `app.macchiato.Macchiato` subsystem and
`SleepWatchdog` category.

For a short live test, stream debug-level events to see every trigger and check:

```sh
/usr/bin/log stream \
  --level debug \
  --style compact \
  --predicate 'subsystem == "app.macchiato.Macchiato" AND category == "SleepWatchdog"'
```

Debug checks are not intended as durable week-long evidence; successful
repairs and errors use persistent notice/error levels.

## Automated Checks

```sh
swift test
xcodebuild \
  -project Macchiato.xcodeproj \
  -scheme Macchiato \
  -configuration Debug \
  build \
  CODE_SIGNING_ALLOWED=NO
```

The tests cover healthy no-op checks, repair and verification, cancellation
before repair, file writes, atomic preference-file replacement and rearming,
the fallback timer, and stopping the watcher.

## Manual Drift Recovery

1. Enable **Keep Awake** and verify both protections:

   ```sh
   pmset -g live | grep SleepDisabled
   pmset -g assertions | grep -C 2 Macchiato
   ```

   Expected: `SleepDisabled 1` and a Macchiato
   `PreventUserIdleSystemSleep` assertion.

2. Simulate an external reset while Macchiato remains enabled:

   ```sh
   sudo pmset -a disablesleep 0
   ```

3. Recheck within a few seconds:

   ```sh
   pmset -g live | grep SleepDisabled
   ```

   Expected: the file event triggers a verified repair back to
   `SleepDisabled 1`.

4. Turn **Keep Awake** off and verify that monitoring does not undo the user
   action:

   ```sh
   pmset -g live | grep SleepDisabled
   pmset -g assertions | grep -C 2 Macchiato || true
   ```

   Expected: `SleepDisabled 0` and no Macchiato assertion.

## Event Checks

With **Keep Awake** enabled:

- Disconnect and reconnect AC power, then confirm `SleepDisabled 1`.
- Put the Mac through a normal sleep/wake cycle when practical, then confirm
  `SleepDisabled 1`.
- Leave the app enabled for more than one minute. The fallback performs a read
  but must not rewrite a healthy setting.

## Week-Long Evidence

Inspect drift and error events after the soak period:

```sh
/usr/bin/log show \
  --last 7d \
  --style compact \
  --predicate 'subsystem == "app.macchiato.Macchiato" AND category == "SleepWatchdog"'
```

Also note any time the Apple-menu **Sleep** command unexpectedly becomes
available while Macchiato still shows **Keep Awake** as enabled. Record whether
the Mac had just woken, changed power source, or changed a system energy setting.

For long closed-lid sessions, monitor battery level and temperature and avoid
placing the Mac in an enclosed bag while it is running.
