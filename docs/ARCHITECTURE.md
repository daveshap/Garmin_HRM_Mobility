# Architecture and Maintenance

## Design Intent

**Mobility HRM** (`Garmin_HRM_Mobility`) is a **Forerunner 965 (`fr965`, `454 × 454` AMOLED)** mobility, flexibility, yoga, and calisthenics workout application (`type="watch-app"`, unique UUID `a3d94e71b6824c509f1e84c27350d9b6`) that fuses **`25 Hz` 6-axis wrist IMU kinematics** (`AccelerometerData` + `GyroscopeData`) with **`1-ms` ECG R-R beat-to-beat intervals** from an external **Garmin HRM 600** chest strap.

### Core Engineering Invariants
1. **Zero-Hijack Native `.FIT` & R-R Ownership (`HrmManager.mc` + `MobilitySession.mc`):**
   - Never calls `BluetoothLowEnergy.pairDevice()` or opens a raw `Ant.GenericChannel` (120), preserving 100% native `Toybox.Sensor` ownership for `:heartBeatIntervals` and `ActivityRecording`.
   - Never blocks BLE scanning or `AntPlus.RunningDynamics` when `Toybox.Sensor.getRegisteredSensors()` returns `0` entries (straps paired in Garmin's system *Sensors & Accessories* menu are not CIQ `SensorDelegate` pairings).
   - Suppresses onboard wrist optical HR via `Sensor.disableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE)` when the HRM 600 locks (guarded by a `3.5s` proof-window watchdog).
2. **Steel-Proof 6-Axis Attitude & Unified High-Rate Sensor Listener (`MobilityEngine.mc` + `MobilitySession.mc`):**
   - Deliberately omits 3D magnetometer fusion so indoor steel squat racks, weight stacks, and machines cannot warp orientation angles.
   - Streams `25 Hz` 3-axis Accelerometer, `25 Hz` 3-axis Gyroscope (with automatic accel-only fallback), and `1-ms` `:heartBeatIntervals` through a single unified `Sensor.registerSensorDataListener` registration.
3. **Zero GPS, Burn-In-Safe Max-Awake Hold & Dynamic `15 Hz ↔ 1 Hz ↔ 0 Hz` AMOLED Power Discipline:**
   - `Positioning` permission is omitted completely from `manifest.xml`.
   - Holds the AMOLED screen awake in managed `48-second` high-power windows (`KEEP_AWAKE_MAX_WINDOW_MS = 48000`, `try/catch`-guarded `Attention.backlight(true)` every `3.0s`) followed by a `5s` live `1 Hz` Low-Power AOD burn-in reset.
   - Runs at `66 ms` (`~15 Hz`) only during `PHASE_ACTIVE && DISPLAY_MODE_HIGH_POWER`, scales to `1000 ms` (`1 Hz`) in Lobby / Paused / Low-Power AOD / Display Off, and shuts down to `0 Hz` (all timers, radios, and sensors `100% OFF`) in `PHASE_SAVED` and `onStop()`.
4. **Wraparound-Safe Signed 32-bit Timestamps & Zero-Guesswork Telemetry:**
   - All `System.getTimer()` timestamps are nullable `Number? = null` measured exclusively via 64-bit masked `Fmt.elapsedMs()`.
   - Every unmeasured metric starts `null` and renders `--`—never seeded with placeholder baselines.

---

## Source Map

| File | Responsibility |
| --- | --- |
| `source/MobilityApp.mc` | `Application.AppBase` lifecycle entry point (`onStart` / `onStop`). |
| `source/MobilitySession.mc` | HRM 600 lock gate (+ 2-tap wrist override), unified `25 Hz` 6-axis IMU + R-R listener, `48s` burn-in-safe screen hold, `15 Hz / 1 Hz / 0 Hz` timer scaling, onboard OHR suppression, hold milestone haptics, and native `SUB_SPORT_FLEXIBILITY_TRAINING` / `SUB_SPORT_YOGA` `.FIT` recording. |
| `source/MobilityMode.mc` | 4 workout profiles (**Mobility**, **Deep Stretch**, **Yoga Flow**, **Calisthenics**), native `.FIT` sub-sport mapping, and hands-free hold milestone haptic schedules. |
| `source/MobilityEngine.mc` | 6-axis complementary gravity filter on $S^2$, Archimedes 72-zone equal-area sphere dwell & Shannon spatial entropy, orthonormal 3-plane rotation decomposition (`ELEV / TWIST / TRANS` + isotropy), angular-jerk fluidity, `2.5–12.5 Hz` postural tremor RMS, auto-hold detector, and 3-layer split-beat ECG R-R stretch-release engine. |
| `source/HrmManager.mc` | Zero-hijack dual-channel (`AntPlus.RunningDynamics` + `3.5s` max ON / `15s` connected OFF passive BLE `0x180D`) HRM 600 verifier. |
| `source/FullSeriesBuffer.mc` | `O(1)` 180-slot pairwise-decimated full-session `HR` and `HRV rMSSD` history buffer. |
| `source/MobilityView.mc` | Circular-chord-safe `454 × 454` AMOLED renderer (Lobby, Page 1 Lambert 3D ROM Globe, Page 2 Hold & Stretch Release Ring, Page 3 3D Rotation Planes & Fluidity, Page 4 Dual HR/HRV Trend, Low-Power AOD, and 3-Page Saved Report). |
| `source/MobilityDelegate.mc` | Single-detent FR965 touchscreen (`onDrag` + gesture-locked trailing-`onSwipe` suppression + `450 ms` cooldown) and 5-button navigation, `Tune Mobility` `Menu2`, and `Paused` `Menu2`. |
| `source/Fmt.mc` | High-contrast AMOLED `Pal` colors, 32-bit wraparound-safe `elapsedMs`, and formatters. |
| `tools/gen_icons.py` | `16x` supersampled box-filtered 8-bit grayscale (`mode="L"`, `alphaChnl=1`) BMFont generator. |
| `tools/check_mobility.js` | Static & binary invariant audit (`String.equals()`, 32-bit timer guards, zero-GPS, zero-hijack radio, `<=50s` `try/catch`-guarded `Attention.backlight`, `.mbc` 4-level AA check). |
| `tests/` | FR965 simulator Monkey C unit-test suite covering 72-zone ROM sphere, anti-flail gate, Shannon entropy, 3D plane isotropy, fluidity, tremor, R-R split-beat stretch release, HRM gate, and touch detents. |
