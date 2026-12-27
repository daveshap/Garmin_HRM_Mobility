import Toybox.Activity;
import Toybox.ActivityMonitor;
import Toybox.ActivityRecording;
import Toybox.Application;
import Toybox.Attention;
import Toybox.FitContributor;
import Toybox.Lang;
import Toybox.Sensor;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Coordinates HRM 600 lock verification (+ double-tap wrist fallback gate), 4 Mobility/Flexibility/Yoga/Calisthenics
// profiles, unified 25 Hz 6-Axis IMU + 1-ms R-R high-rate sensor streaming, hands-free hold milestone haptics,
// burn-in-safe 48s Max-Awake AMOLED screen hold, dynamic 15 Hz <-> 1 Hz <-> 0 Hz timer scaling, onboard wrist
// optical HR suppression, and native Flexibility / Yoga `.FIT` + FitContributor recording.
class MobilitySession {
    public static const PHASE_LOBBY  = 0;
    public static const PHASE_ACTIVE = 1;
    public static const PHASE_PAUSED = 2;
    public static const PHASE_SAVED  = 3;

    public static const PAGE_ROM_SPHERE   = 0; // Page 1/4: 72-Zone Lambert 3D ROM Radar Globe + Entropy
    public static const PAGE_HOLD_RELEASE = 1; // Page 2/4: Hands-Free Hold Clock + HRM 600 Autonomic Release
    public static const PAGE_PLANES_CTRL  = 2; // Page 3/4: 3D Rotation Plane Bars + Fluidity + Hold/Flow Time
    public static const PAGE_CARDIO_HRV   = 3; // Page 4/4: Full-Session HR & HRV rMSSD Trend + Kcal + Released
    public static const PAGE_COUNT        = 4;

    public static const SUMMARY_SPHERE = 0;    // Saved Page 1/3: Painted ROM Globe + ROM % / Entropy / Planes / Fluidity
    public static const SUMMARY_EFFORT = 1;    // Saved Page 2/3: HR/HRV Curve + Hold/Flow Time + Released Holds + Effort
    public static const SUMMARY_DONE   = 2;    // Saved Page 3/3: FIT Profile Recap + Best Hold + [ NEW SESSION ]
    public static const SUMMARY_PAGE_COUNT = 3;

    public static const DISPLAY_HIGH_POWER = 0;
    public static const DISPLAY_LOW_POWER  = 1;
    public static const DISPLAY_OFF        = 2;

    public static const FAST_UI_PERIOD_MS   = 66;   // ~15 Hz live reticle & smooth hold arc in DISPLAY_HIGH_POWER
    public static const SLOW_LOOP_PERIOD_MS = 1000; // 1 Hz in Lobby, Paused, Low-Power AOD, or Display Off

    public static const ONBOARD_SUPPRESS_WATCHDOG_MS     = 3500;
    public static const ONBOARD_SUPPRESS_PROVE_WINDOW_MS = 10000;

    // Burn-in-safe maximum screen-awake window (< Garmin's 60s BacklightOnTooLongException ceiling)
    public static const KEEP_AWAKE_MAX_WINDOW_MS     = 48000;
    public static const KEEP_AWAKE_PULSE_INTERVAL_MS = 3000;
    public static const KEEP_AWAKE_REST_RESET_MS     = 5000;

    // FitContributor developer field IDs
    private const FIT_ROM_RECORD_ID     = 0;
    private const FIT_FLUID_RECORD_ID   = 1;
    private const FIT_TREMOR_RECORD_ID  = 2;
    private const FIT_HRV_RECORD_ID     = 3;
    private const FIT_ENTROPY_SESS_ID   = 4;
    private const FIT_PLANES_SESS_ID    = 5;

    public var hrm as HrmManager;
    public var engine as MobilityEngine;
    public var hrSeries as FullSeriesBuffer;
    public var hrvSeries as FullSeriesBuffer;

    private var mLoopTimer as Timer.Timer;
    private var mPostSaveTimer as Timer.Timer;
    private var mServicesRunning as Boolean = false;
    private var mTimerRunning as Boolean = false;
    private var mTimerPeriodMs as Number = SLOW_LOOP_PERIOD_MS;
    private var mHrSensorEnabled as Boolean = false;
    private var mHighRateListenerActive as Boolean = false;
    private var mGyroActive as Boolean = false;
    private var mOnboardHrSuppressed as Boolean = false;
    private var mOnboardSuppressedAtMs as Number? = null;
    private var mOnboardSuppressionBlocked as Boolean = false;

    // Mode & user preferences
    private var mMode as Number = MobilityMode.MODE_MOBILITY;
    private var mDurationIdx as Number = 0; // 0=OPEN, 1=15m, 2=20m, 3=30m, 4=45m
    private var mHoldCueIdx as Number = MobilityMode.CUE_30_60;
    private var mKeepAwakeEnabled as Boolean = true;

    private var mPhase as Number = PHASE_LOBBY;
    private var mPage as Number = PAGE_ROM_SPHERE;
    private var mSummaryPage as Number = SUMMARY_SPHERE;

    // Pre-start HRM 600 lock warning & intentional double-tap wrist override
    private var mGateWarnAtMs as Number? = null;
    private var mStartedWithWristOverride as Boolean = false;

    // Pause-exact active session clock
    private var mAccumActiveMs as Number = 0;
    private var mSegmentStartMs as Number? = null;
    private var mActiveSeconds as Number = 0;
    private var mLastHousekeepingMs as Number? = null;

    private var mLastDisplayMode as Number = DISPLAY_HIGH_POWER;

    // Managed burn-in-safe AMOLED screen hold state
    private var mKeepAwakeWindowStartMs as Number? = null;
    private var mLastBacklightPulseMs as Number? = null;
    private var mKeepAwakeRestStartMs as Number? = null;
    private var mKeepAwakeCoolingDown as Boolean = false;
    private var mBacklightPulseCount as Number = 0;

    // Native Sensor & FIT recording state
    private var mSystemHr as Number? = null;
    private var mLastSystemHrMs as Number? = null;
    private var mSysHrRejectCount as Number = 0;
    private var mLiveCalories as Number? = null;

    private var mFitSession as ActivityRecording.Session? = null;
    private var mFitRomField as FitContributor.Field? = null;
    private var mFitFluidField as FitContributor.Field? = null;
    private var mFitTremorField as FitContributor.Field? = null;
    private var mFitHrvField as FitContributor.Field? = null;
    private var mFitEntropyField as FitContributor.Field? = null;
    private var mFitPlanesField as FitContributor.Field? = null;

    private var mSavedSummary as Dictionary = {};

    public function initialize() {
        hrm = new HrmManager();
        engine = new MobilityEngine();
        hrSeries = new FullSeriesBuffer();
        hrvSeries = new FullSeriesBuffer();
        mLoopTimer = new Timer.Timer();
        mPostSaveTimer = new Timer.Timer();
        loadPreferences();
    }

    private function loadPreferences() as Void {
        try {
            var md = Application.Storage.getValue("mobMode");
            if (md instanceof Number && md >= 0 && md < MobilityMode.MODE_COUNT) {
                mMode = md;
            }
            var di = Application.Storage.getValue("mobDurIdx");
            if (di instanceof Number && di >= 0 && di <= 4) {
                mDurationIdx = di;
            }
            var hc = Application.Storage.getValue("mobCueIdx");
            if (hc instanceof Number && hc >= 0 && hc < MobilityMode.CUE_COUNT) {
                mHoldCueIdx = hc;
            }
            var ka = Application.Storage.getValue("mobKeepAwake");
            if (ka instanceof Boolean) {
                mKeepAwakeEnabled = ka;
            }
        } catch (e) {
        }
    }

    public static function durationSecondsForIndex(idx as Number) as Number {
        if (idx == 1) { return 900; }  // 15 MIN
        if (idx == 2) { return 1200; } // 20 MIN
        if (idx == 3) { return 1800; } // 30 MIN
        if (idx == 4) { return 2700; } // 45 MIN
        return 0;                      // OPEN
    }

    public static function durationLabelForIndex(idx as Number) as String {
        if (idx == 1) { return "15 MIN"; }
        if (idx == 2) { return "20 MIN"; }
        if (idx == 3) { return "30 MIN"; }
        if (idx == 4) { return "45 MIN"; }
        return "OPEN TIME";
    }

    public static function lobbyCueShortLabel(cueIdx as Number) as String {
        if (cueIdx == MobilityMode.CUE_15_30_45_60) { return "CUE 15-60S"; }
        if (cueIdx == MobilityMode.CUE_30_45_60_90) { return "CUE 30-90S"; }
        if (cueIdx == MobilityMode.CUE_OFF) { return "CUE OFF"; }
        return "CUE 30/60S";
    }

    public static function currentSystemDisplayMode() as Number {
        if (System has :getDisplayMode) {
            var mode = System.getDisplayMode();
            if (mode == System.DISPLAY_MODE_OFF) {
                return DISPLAY_OFF;
            }
            if (mode == System.DISPLAY_MODE_LOW_POWER) {
                return DISPLAY_LOW_POWER;
            }
        }
        return DISPLAY_HIGH_POWER;
    }

    public function displayMode() as Number {
        return currentSystemDisplayMode();
    }

    public static function desiredTimerPeriodMs(phase as Number, displayMode as Number) as Number {
        if (phase == PHASE_ACTIVE && displayMode == DISPLAY_HIGH_POWER) {
            return FAST_UI_PERIOD_MS;
        }
        return SLOW_LOOP_PERIOD_MS;
    }

    public static function shouldRequestDisplayUpdate(displayMode as Number) as Boolean {
        return displayMode != DISPLAY_OFF;
    }

    public function startAppServices() as Void {
        if (mPhase == PHASE_SAVED) {
            return;
        }
        mServicesRunning = true;
        enableHeartRateSensor();
        hrm.setSessionPaused(mPhase == PHASE_PAUSED);
        hrm.startListening();
        var nowMs = System.getTimer();
        syncOnboardOpticalHrState(nowMs);
        syncHighRateSensorListener();
        syncTimerCadence();
        notifyUserInteraction(nowMs);
    }

    private function shutdownRuntimeHardware() as Void {
        if (mTimerRunning) {
            try {
                mLoopTimer.stop();
            } catch (e) {
            }
            mTimerRunning = false;
        }
        unregisterHighRateSensorListener();
        disableHeartRateSensor();
        hrm.stopListening();
        mServicesRunning = false;
    }

    public function stopAppServices() as Void {
        try {
            mPostSaveTimer.stop();
        } catch (eT) {
        }
        if (mFitSession != null) {
            try {
                engine.flushActiveHoldOnStop();
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
                if (mActiveSeconds >= 10) {
                    writeSessionFitSummaries();
                    (mFitSession as ActivityRecording.Session).save();
                } else {
                    (mFitSession as ActivityRecording.Session).discard();
                }
            } catch (e) {
            }
            clearFitHandles();
        }
        shutdownRuntimeHardware();
    }

    private function syncTimerCadence() as Void {
        if (!mServicesRunning || mPhase == PHASE_SAVED) {
            if (mTimerRunning) {
                try {
                    mLoopTimer.stop();
                } catch (e) {
                }
                mTimerRunning = false;
            }
            return;
        }
        var dispMode = currentSystemDisplayMode();
        var targetMs = desiredTimerPeriodMs(mPhase, dispMode);
        if (!mTimerRunning || mTimerPeriodMs != targetMs) {
            if (mTimerRunning) {
                try {
                    mLoopTimer.stop();
                } catch (eStop) {
                }
            }
            mLoopTimer.start(method(:onLoopTimer), targetMs, true);
            mTimerPeriodMs = targetMs;
            mTimerRunning = true;
        }
    }

    private function enableHeartRateSensor() as Void {
        if (mHrSensorEnabled) {
            return;
        }
        try {
            Sensor.setEnabledSensors([Sensor.SENSOR_HEARTRATE] as Array<Sensor.SensorType>);
            Sensor.enableSensorEvents(method(:onSensorEvent));
            mHrSensorEnabled = true;
        } catch (e) {
            mHrSensorEnabled = false;
        }
    }

    public function onSensorEvent(info as Sensor.Info) as Void {
        if (info.heartRate != null && (info.heartRate as Number) > 0) {
            acceptSanitizedSystemHr(info.heartRate as Number, System.getTimer());
        }
    }

    // Rejects isolated 1-3s BLE 0x2A37 Heart Rate Value spikes (e.g. 77 -> 136 BPM) in Lobby / fallback HR.
    public function acceptSanitizedSystemHr(rawHr as Number, nowMs as Number) as Void {
        if (rawHr < 28 || rawHr > 225) {
            return;
        }
        if (mSystemHr != null && mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= 4000) {
            var prev = mSystemHr as Number;
            if (rawHr > prev + 22 && (rawHr.toFloat() > prev.toFloat() * 1.32f)) {
                mSysHrRejectCount += 1;
                if (mSysHrRejectCount < 4) {
                    return;
                }
            }
        }
        mSysHrRejectCount = 0;
        mSystemHr = rawHr;
        mLastSystemHrMs = nowMs;
    }

    private function disableHeartRateSensor() as Void {
        try {
            Sensor.enableSensorEvents(null);
        } catch (e) {
        }
        try {
            Sensor.setEnabledSensors([] as Array<Sensor.SensorType>);
        } catch (e2) {
        }
        mHrSensorEnabled = false;
        mOnboardHrSuppressed = false;
        mOnboardSuppressedAtMs = null;
    }

    public function syncOnboardOpticalHrState(nowMs as Number) as Void {
        if (!mServicesRunning || !mHrSensorEnabled) {
            mOnboardHrSuppressed = false;
            mOnboardSuppressedAtMs = null;
            return;
        }
        if (!(Sensor has :disableSensorType) || !(Sensor has :enableSensorType) || !(Sensor has :SENSOR_ONBOARD_HEARTRATE)) {
            return;
        }

        var strapConnected = hrm.isConnected();
        var reconnecting = (hrm.state() == HrmManager.STATE_RECONNECTING);

        if (mOnboardHrSuppressed && strapConnected && mOnboardSuppressedAtMs != null) {
            var sinceSuppressMs = Fmt.elapsedMs(nowMs, mOnboardSuppressedAtMs);
            var hrStale = (mLastSystemHrMs == null)
                || (Fmt.elapsedMs(nowMs, mLastSystemHrMs) >= ONBOARD_SUPPRESS_WATCHDOG_MS);
            if (sinceSuppressMs >= ONBOARD_SUPPRESS_WATCHDOG_MS
                && sinceSuppressMs <= ONBOARD_SUPPRESS_PROVE_WINDOW_MS
                && hrStale) {
                mOnboardSuppressionBlocked = true;
                restoreOnboardOpticalHr();
                return;
            }
        }

        var wantSuppress = !mOnboardSuppressionBlocked && (strapConnected || (mOnboardHrSuppressed && reconnecting));
        if (wantSuppress && !mOnboardHrSuppressed) {
            try {
                Sensor.enableSensorType(Sensor.SENSOR_HEARTRATE);
                Sensor.disableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE);
                mOnboardHrSuppressed = true;
                mOnboardSuppressedAtMs = nowMs;
            } catch (e) {
                mOnboardHrSuppressed = false;
                mOnboardSuppressedAtMs = null;
            }
        } else if (!wantSuppress && mOnboardHrSuppressed) {
            restoreOnboardOpticalHr();
        }
    }

    private function restoreOnboardOpticalHr() as Void {
        try {
            if ((Sensor has :enableSensorType) && (Sensor has :SENSOR_ONBOARD_HEARTRATE)) {
                Sensor.enableSensorType(Sensor.SENSOR_HEARTRATE);
                Sensor.enableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE);
            } else {
                Sensor.setEnabledSensors([Sensor.SENSOR_HEARTRATE] as Array<Sensor.SensorType>);
            }
        } catch (e) {
        }
        mOnboardHrSuppressed = false;
        mOnboardSuppressedAtMs = null;
    }

    // Registers ONE unified 1-second batch listener combining 25 Hz 3-axis Accelerometer, 25 Hz 3-axis
    // Gyroscope (with crash-proof accel-only fallback), and HRM 600 1-ms R-R `:heartBeatIntervals`.
    private function syncHighRateSensorListener() as Void {
        var shouldListen = mServicesRunning && (mPhase == PHASE_ACTIVE);
        if (!shouldListen) {
            unregisterHighRateSensorListener();
            return;
        }
        if (mHighRateListenerActive || !(Sensor has :registerSensorDataListener)) {
            return;
        }

        var accRate = 25;
        var gyrRate = 25;
        if (Sensor has :getMaxSampleRateForSensorType) {
            try {
                var maxAcc = Sensor.getMaxSampleRateForSensorType(:accelerometer);
                if (maxAcc > 0 && maxAcc < accRate) { accRate = maxAcc; }
            } catch (eAcc) {}
            try {
                var maxGyr = Sensor.getMaxSampleRateForSensorType(:gyroscope);
                if (maxGyr > 0 && maxGyr < gyrRate) { gyrRate = maxGyr; }
                if (maxGyr <= 0) { gyrRate = 0; }
            } catch (eGyr) {
                gyrRate = 0;
            }
        } else if (Sensor has :getMaxSampleRate) {
            try {
                var maxR = Sensor.getMaxSampleRate();
                if (maxR > 0 && maxR < accRate) { accRate = maxR; gyrRate = maxR; }
            } catch (eMax) {}
        }

        if (gyrRate > 0) {
            try {
                var accOpts = { :enabled => true, :sampleRate => accRate } as Dictionary;
                var gyrOpts = { :enabled => true, :sampleRate => gyrRate } as Dictionary;
                var hbiOpts = { :enabled => true } as Dictionary;
                var fullOpts = {
                    :period => 1,
                    :accelerometer => accOpts,
                    :gyroscope => gyrOpts,
                    :heartBeatIntervals => hbiOpts
                } as Dictionary;
                Sensor.registerSensorDataListener(method(:onHighRateSensorData), fullOpts);
                mHighRateListenerActive = true;
                mGyroActive = true;
                return;
            } catch (eFull) {
            }
        }

        try {
            var accFallbackOpts = { :enabled => true, :sampleRate => accRate } as Dictionary;
            var hbiFallbackOpts = { :enabled => true } as Dictionary;
            var fallbackOpts = {
                :period => 1,
                :accelerometer => accFallbackOpts,
                :heartBeatIntervals => hbiFallbackOpts
            } as Dictionary;
            Sensor.registerSensorDataListener(method(:onHighRateSensorData), fallbackOpts);
            mHighRateListenerActive = true;
            mGyroActive = false;
        } catch (eFallback) {
            mHighRateListenerActive = false;
            mGyroActive = false;
        }
    }

    private function unregisterHighRateSensorListener() as Void {
        if (!mHighRateListenerActive || !(Sensor has :unregisterSensorDataListener)) {
            return;
        }
        try {
            Sensor.unregisterSensorDataListener();
        } catch (e) {
        }
        mHighRateListenerActive = false;
        mGyroActive = false;
    }

    public function onHighRateSensorData(data as Sensor.SensorData) as Void {
        if (mPhase != PHASE_ACTIVE) {
            return;
        }
        var nowMs = System.getTimer();

        // 1. Ingest 25 Hz 3-axis Accelerometer + 3-axis Gyroscope batch
        if ((data has :accelerometerData) && data.accelerometerData != null) {
            var acc = data.accelerometerData as Sensor.AccelerometerData;
            var gxArr = null as Array<Float>?;
            var gyArr = null as Array<Float>?;
            var gzArr = null as Array<Float>?;
            if ((data has :gyroscopeData) && data.gyroscopeData != null) {
                var gyr = data.gyroscopeData as Sensor.GyroscopeData;
                gxArr = gyr.x;
                gyArr = gyr.y;
                gzArr = gyr.z;
            }
            engine.onImuBatch(acc.x, acc.y, acc.z, gxArr, gyArr, gzArr, mHoldCueIdx);
            var milestoneSec = engine.consumePendingHoldMilestoneSec();
            if (milestoneSec > 0) {
                vibrateHoldMilestone(milestoneSec);
            }
        }

        // 2. Ingest HRM 600 1-ms beat-to-beat R-R intervals (only when external chest strap is locked!)
        if (hrm.isConnected() && (data has :heartRateData) && data.heartRateData != null) {
            var hrData = data.heartRateData as Sensor.HeartRateData;
            if ((hrData has :heartBeatIntervals) && hrData.heartBeatIntervals != null) {
                var bbi = hrData.heartBeatIntervals;
                if (bbi.size() > 0) {
                    engine.onRrIntervals(bbi, nowMs);
                }
            }
        }
    }

    // --- Burn-In-Safe Maximum Screen-Awake Hold (< Garmin's 60s BacklightOnTooLongException Limit) ---

    public function notifyUserInteraction(nowMs as Number) as Void {
        if (!mKeepAwakeEnabled || mPhase == PHASE_SAVED || mPhase == PHASE_PAUSED) {
            return;
        }
        if (mKeepAwakeCoolingDown) {
            if (mKeepAwakeRestStartMs != null && Fmt.elapsedMs(nowMs, mKeepAwakeRestStartMs) >= 1500) {
                mKeepAwakeCoolingDown = false;
                mKeepAwakeRestStartMs = null;
                mKeepAwakeWindowStartMs = nowMs;
                pulseBacklightSafe(nowMs);
            }
            return;
        }
        if (mKeepAwakeWindowStartMs == null) {
            mKeepAwakeWindowStartMs = nowMs;
        }
        if (Fmt.elapsedMs(nowMs, mKeepAwakeWindowStartMs) < KEEP_AWAKE_MAX_WINDOW_MS) {
            if (mLastBacklightPulseMs == null || Fmt.elapsedMs(nowMs, mLastBacklightPulseMs) >= 1000) {
                pulseBacklightSafe(nowMs);
            }
        }
    }

    public function manageScreenKeepAwake(nowMs as Number, dispMode as Number, prevDispMode as Number) as Void {
        if (!mKeepAwakeEnabled || (mPhase != PHASE_ACTIVE && mPhase != PHASE_LOBBY)) {
            return;
        }
        if (prevDispMode != DISPLAY_HIGH_POWER && dispMode == DISPLAY_HIGH_POWER) {
            if (!mKeepAwakeCoolingDown || (mKeepAwakeRestStartMs != null && Fmt.elapsedMs(nowMs, mKeepAwakeRestStartMs) >= 2000)) {
                mKeepAwakeCoolingDown = false;
                mKeepAwakeRestStartMs = null;
                mKeepAwakeWindowStartMs = nowMs;
                pulseBacklightSafe(nowMs);
                return;
            }
        }
        if (mKeepAwakeCoolingDown) {
            if (dispMode != DISPLAY_HIGH_POWER) {
                if (mKeepAwakeRestStartMs == null) {
                    mKeepAwakeRestStartMs = nowMs;
                } else if (mPhase == PHASE_ACTIVE && Fmt.elapsedMs(nowMs, mKeepAwakeRestStartMs) >= KEEP_AWAKE_REST_RESET_MS) {
                    mKeepAwakeCoolingDown = false;
                    mKeepAwakeRestStartMs = null;
                    mKeepAwakeWindowStartMs = nowMs;
                    pulseBacklightSafe(nowMs);
                }
            }
            return;
        }
        if (mKeepAwakeWindowStartMs == null) {
            mKeepAwakeWindowStartMs = nowMs;
        }
        if (Fmt.elapsedMs(nowMs, mKeepAwakeWindowStartMs) >= KEEP_AWAKE_MAX_WINDOW_MS) {
            mKeepAwakeCoolingDown = true;
            mKeepAwakeRestStartMs = (dispMode != DISPLAY_HIGH_POWER) ? nowMs : null;
            return;
        }
        if (mLastBacklightPulseMs == null || Fmt.elapsedMs(nowMs, mLastBacklightPulseMs) >= KEEP_AWAKE_PULSE_INTERVAL_MS) {
            pulseBacklightSafe(nowMs);
        }
    }

    private function pulseBacklightSafe(nowMs as Number) as Void {
        mLastBacklightPulseMs = nowMs;
        mBacklightPulseCount += 1;
        try {
            if ((Toybox has :Attention) && (Attention has :backlight)) {
                Attention.backlight(true);
            }
        } catch (e) {
            mKeepAwakeCoolingDown = true;
            mKeepAwakeRestStartMs = null;
        }
    }

    // --- Main Loop & 1-Hz Housekeeping ---

    public function activeElapsedMs(nowMs as Number) as Number {
        if (mPhase == PHASE_ACTIVE && mSegmentStartMs != null) {
            return mAccumActiveMs + Fmt.elapsedMs(nowMs, mSegmentStartMs);
        }
        return mAccumActiveMs;
    }

    public function targetDurationSec() as Number {
        return durationSecondsForIndex(mDurationIdx);
    }

    public function onLoopTimer() as Void {
        if (mPhase == PHASE_SAVED) {
            shutdownRuntimeHardware();
            return;
        }

        var nowMs = System.getTimer();
        var dispMode = currentSystemDisplayMode();
        manageScreenKeepAwake(nowMs, dispMode, mLastDisplayMode);
        syncTimerCadence();

        if (mPhase == PHASE_ACTIVE) {
            var targetSec = targetDurationSec();
            var elSec = (activeElapsedMs(nowMs) / 1000).toNumber();
            if (targetSec > 0 && elSec >= targetSec) {
                vibrateSessionComplete();
                saveSession();
                return;
            }
        }

        if (mLastHousekeepingMs == null || Fmt.elapsedMs(nowMs, mLastHousekeepingMs) >= 980) {
            mLastHousekeepingMs = nowMs;
            onOneSecondHousekeeping(nowMs);
        }

        var shouldDraw = shouldRequestDisplayUpdate(dispMode);
        mLastDisplayMode = dispMode;

        if (shouldDraw) {
            WatchUi.requestUpdate();
        }
    }

    private function onOneSecondHousekeeping(nowMs as Number) as Void {
        var ai = Activity.getActivityInfo();
        var gotFreshHr = false;
        if (ai != null) {
            if (ai.currentHeartRate != null && (ai.currentHeartRate as Number) > 0) {
                acceptSanitizedSystemHr(ai.currentHeartRate as Number, nowMs);
                gotFreshHr = true;
            }
            if (ai.calories != null && (ai.calories as Number) >= 0) {
                mLiveCalories = ai.calories;
            }
        }
        if (!gotFreshHr && (mLastSystemHrMs == null || Fmt.elapsedMs(nowMs, mLastSystemHrMs) > 1500)) {
            try {
                var si = Sensor.getInfo();
                if (si != null && si.heartRate != null && (si.heartRate as Number) > 0) {
                    acceptSanitizedSystemHr(si.heartRate as Number, nowMs);
                }
            } catch (e) {
            }
        }
        if (mLastSystemHrMs == null || Fmt.elapsedMs(nowMs, mLastSystemHrMs) > 6000) {
            mSystemHr = null;
        }

        var isSessionRunning = (mPhase == PHASE_ACTIVE || mPhase == PHASE_PAUSED);
        hrm.setSessionPaused(mPhase == PHASE_PAUSED);
        hrm.onSecondTickWithHr(nowMs, isSessionRunning, mSystemHr);
        if (hrm.consumeBeatListenerRefreshNeeded()) {
            try {
                Sensor.enableSensorEvents(method(:onSensorEvent));
            } catch (eEv) {
            }
            unregisterHighRateSensorListener();
        }
        syncOnboardOpticalHrState(nowMs);
        syncHighRateSensorListener();

        if (mGateWarnAtMs != null && Fmt.elapsedMs(nowMs, mGateWarnAtMs) > 4500) {
            mGateWarnAtMs = null;
        }

        if (mPhase == PHASE_ACTIVE) {
            mActiveSeconds = (activeElapsedMs(nowMs) / 1000).toNumber();
            if (hrm.isConnected()) {
                mStartedWithWristOverride = false;
            }
            engine.onActiveSecondTick(nowMs);
            hrSeries.pushSecond(effectiveHeartRate());
            hrvSeries.pushSecond(engine.hrvRmssd());
            writeLiveFitRecords();
        }
    }

    private function vibrateHoldMilestone(holdSec as Number) as Void {
        if (mHoldCueIdx == MobilityMode.CUE_OFF) {
            return;
        }
        try {
            var ds = System.getDeviceSettings();
            if (!ds.vibrateOn || !(Toybox has :Attention) || !(Attention has :vibrate)) {
                return;
            }
            if ((holdSec % 60) == 0) {
                // Distinct warm double-pulse on whole-minute hold milestones (60s, 120s...)
                Attention.vibrate([
                    new Attention.VibeProfile(58, 70),
                    new Attention.VibeProfile(0, 55),
                    new Attention.VibeProfile(78, 95)
                ]);
            } else {
                // Crisp subtle single pulse on sub-minute milestones (15s, 30s, 45s, 90s)
                Attention.vibrate([new Attention.VibeProfile(48, 65)]);
            }
        } catch (e) {
        }
    }

    private function vibrateSessionComplete() as Void {
        try {
            var ds = System.getDeviceSettings();
            if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                Attention.vibrate([
                    new Attention.VibeProfile(65, 110),
                    new Attention.VibeProfile(0, 70),
                    new Attention.VibeProfile(80, 110),
                    new Attention.VibeProfile(0, 70),
                    new Attention.VibeProfile(100, 180)
                ]);
            }
        } catch (e) {
        }
    }

    // --- HRM 600 Pre-Start Lock Gate (1-Tap with Strap, Intentional 2-Tap Override Warning Without Strap) ---

    public function isStrapGateWarningActive() as Boolean {
        return mGateWarnAtMs != null && Fmt.elapsedMs(System.getTimer(), mGateWarnAtMs) <= 4500;
    }

    public function isWristOverrideActive() as Boolean {
        return mStartedWithWristOverride && !hrm.isConnected();
    }

    public function requestStartFromLobby() as Boolean {
        if (mPhase != PHASE_LOBBY) {
            return false;
        }
        var nowMs = System.getTimer();
        if (!hrm.isConnected()) {
            if (mGateWarnAtMs == null || Fmt.elapsedMs(nowMs, mGateWarnAtMs) > 4500) {
                mGateWarnAtMs = nowMs;
                if (hrm.state() == HrmManager.STATE_DROPPED) {
                    hrm.reconnectNow(false);
                }
                try {
                    var ds = System.getDeviceSettings();
                    if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                        Attention.vibrate([
                            new Attention.VibeProfile(90, 110),
                            new Attention.VibeProfile(0, 65),
                            new Attention.VibeProfile(90, 110)
                        ]);
                    }
                } catch (e) {
                }
                WatchUi.requestUpdate();
                return false;
            }
            mStartedWithWristOverride = true;
        } else {
            mStartedWithWristOverride = false;
        }

        mGateWarnAtMs = null;
        beginActiveMobility();
        return true;
    }

    private function beginActiveMobility() as Void {
        var nowMs = System.getTimer();
        engine.reset();
        hrSeries.reset();
        hrvSeries.reset();
        mAccumActiveMs = 0;
        mSegmentStartMs = nowMs;
        mActiveSeconds = 0;
        mLiveCalories = null;
        mPage = PAGE_ROM_SPHERE;

        if (Toybox has :ActivityRecording) {
            try {
                mFitSession = ActivityRecording.createSession({
                    :name => MobilityMode.fitSessionName(mMode),
                    :sport => Activity.SPORT_TRAINING,
                    :subSport => MobilityMode.fitSubSport(mMode)
                });
                if (mFitSession != null) {
                    setupFitFields(mFitSession as ActivityRecording.Session);
                    (mFitSession as ActivityRecording.Session).start();
                }
            } catch (e) {
                mFitSession = null;
            }
        }

        mPhase = PHASE_ACTIVE;
        mKeepAwakeCoolingDown = false;
        mKeepAwakeRestStartMs = null;
        mKeepAwakeWindowStartMs = nowMs;
        pulseBacklightSafe(nowMs);
        hrm.setSessionPaused(false);
        syncOnboardOpticalHrState(nowMs);
        syncHighRateSensorListener();
        syncTimerCadence();
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    private function setupFitFields(session as ActivityRecording.Session) as Void {
        clearFitFieldsOnly();
        if (!(Toybox has :FitContributor)) {
            return;
        }
        try {
            mFitRomField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitRomLabel) as String,
                FIT_ROM_RECORD_ID,
                FitContributor.DATA_TYPE_UINT8,
                { :mesgType => FitContributor.MESG_TYPE_RECORD, :units => WatchUi.loadResource(Rez.Strings.FitRomUnits) as String }
            );
        } catch (e1) { mFitRomField = null; }
        try {
            mFitFluidField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitFluidLabel) as String,
                FIT_FLUID_RECORD_ID,
                FitContributor.DATA_TYPE_UINT8,
                { :mesgType => FitContributor.MESG_TYPE_RECORD, :units => WatchUi.loadResource(Rez.Strings.FitFluidUnits) as String }
            );
        } catch (e2) { mFitFluidField = null; }
        try {
            mFitTremorField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitTremorLabel) as String,
                FIT_TREMOR_RECORD_ID,
                FitContributor.DATA_TYPE_UINT16,
                { :mesgType => FitContributor.MESG_TYPE_RECORD, :units => WatchUi.loadResource(Rez.Strings.FitTremorUnits) as String }
            );
        } catch (e3) { mFitTremorField = null; }
        try {
            mFitHrvField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitHrvLabel) as String,
                FIT_HRV_RECORD_ID,
                FitContributor.DATA_TYPE_UINT16,
                { :mesgType => FitContributor.MESG_TYPE_RECORD, :units => WatchUi.loadResource(Rez.Strings.FitHrvUnits) as String }
            );
        } catch (e4) { mFitHrvField = null; }
        try {
            mFitEntropyField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitEntropyLabel) as String,
                FIT_ENTROPY_SESS_ID,
                FitContributor.DATA_TYPE_UINT8,
                { :mesgType => FitContributor.MESG_TYPE_SESSION, :units => WatchUi.loadResource(Rez.Strings.FitRomUnits) as String }
            );
        } catch (e5) { mFitEntropyField = null; }
        try {
            mFitPlanesField = session.createField(
                WatchUi.loadResource(Rez.Strings.FitPlanesLabel) as String,
                FIT_PLANES_SESS_ID,
                FitContributor.DATA_TYPE_UINT8,
                { :mesgType => FitContributor.MESG_TYPE_SESSION, :units => WatchUi.loadResource(Rez.Strings.FitRomUnits) as String }
            );
        } catch (e6) { mFitPlanesField = null; }
    }

    private function writeLiveFitRecords() as Void {
        if (mFitRomField != null) {
            try { (mFitRomField as FitContributor.Field).setData(engine.romSpherePct()); } catch (e1) {}
        }
        var fluid = engine.fluidityScore();
        if (mFitFluidField != null && fluid != null) {
            try { (mFitFluidField as FitContributor.Field).setData(fluid as Number); } catch (e2) {}
        }
        var trem = engine.holdTremorMg();
        if (mFitTremorField != null && trem != null) {
            try { (mFitTremorField as FitContributor.Field).setData(trem as Number); } catch (e3) {}
        }
        var hrv = engine.hrvRmssd();
        if (mFitHrvField != null && hrv != null) {
            try { (mFitHrvField as FitContributor.Field).setData(hrv as Number); } catch (e4) {}
        }
    }

    private function writeSessionFitSummaries() as Void {
        var ent = engine.spatialEntropyPct();
        if (mFitEntropyField != null && ent != null) {
            try { (mFitEntropyField as FitContributor.Field).setData(ent as Number); } catch (e1) {}
        }
        var pln = engine.planarBalancePct();
        if (mFitPlanesField != null && pln != null) {
            try { (mFitPlanesField as FitContributor.Field).setData(pln as Number); } catch (e2) {}
        }
    }

    private function clearFitFieldsOnly() as Void {
        mFitRomField = null;
        mFitFluidField = null;
        mFitTremorField = null;
        mFitHrvField = null;
        mFitEntropyField = null;
        mFitPlanesField = null;
    }

    private function clearFitHandles() as Void {
        mFitSession = null;
        clearFitFieldsOnly();
    }

    public function pauseSession() as Void {
        if (mPhase != PHASE_ACTIVE) {
            return;
        }
        var nowMs = System.getTimer();
        if (mSegmentStartMs != null) {
            mAccumActiveMs += Fmt.elapsedMs(nowMs, mSegmentStartMs);
            mSegmentStartMs = null;
        }
        mActiveSeconds = (mAccumActiveMs / 1000).toNumber();
        engine.flushActiveHoldOnStop();
        if (mFitSession != null && (mFitSession as ActivityRecording.Session).isRecording()) {
            try {
                (mFitSession as ActivityRecording.Session).stop();
            } catch (e) {
            }
        }
        mPhase = PHASE_PAUSED;
        hrm.setSessionPaused(true);
        syncHighRateSensorListener();
        syncTimerCadence();
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function resumeSession() as Void {
        if (mPhase != PHASE_PAUSED) {
            return;
        }
        var nowMs = System.getTimer();
        mSegmentStartMs = nowMs;
        if (mFitSession != null && !(mFitSession as ActivityRecording.Session).isRecording()) {
            try {
                (mFitSession as ActivityRecording.Session).start();
            } catch (e) {
            }
        }
        mPhase = PHASE_ACTIVE;
        mKeepAwakeCoolingDown = false;
        mKeepAwakeRestStartMs = null;
        mKeepAwakeWindowStartMs = nowMs;
        pulseBacklightSafe(nowMs);
        hrm.setSessionPaused(false);
        syncOnboardOpticalHrState(nowMs);
        syncHighRateSensorListener();
        syncTimerCadence();
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function saveSession() as Void {
        var nowMs = System.getTimer();
        if (mPhase == PHASE_ACTIVE && mSegmentStartMs != null) {
            mAccumActiveMs += Fmt.elapsedMs(nowMs, mSegmentStartMs);
            mSegmentStartMs = null;
        }
        mActiveSeconds = (mAccumActiveMs / 1000).toNumber();
        engine.flushActiveHoldOnStop();
        engine.onActiveSecondTick(nowMs);

        writeSessionFitSummaries();
        if (mFitSession != null) {
            try {
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
            } catch (eStop) {
            }
        }

        var ai = Activity.getActivityInfo();
        var fitAvgHr = (ai != null && ai.averageHeartRate != null && (ai.averageHeartRate as Number) > 0)
            ? (ai.averageHeartRate as Number)
            : engine.avgSessionBpm();
        var fitMaxHr = (ai != null && ai.maxHeartRate != null && (ai.maxHeartRate as Number) > 0)
            ? (ai.maxHeartRate as Number)
            : engine.maxSessionBpm();
        var fitKcal = (ai != null && ai.calories != null && (ai.calories as Number) >= 0)
            ? (ai.calories as Number)
            : mLiveCalories;

        var dwellCopy = new Array<Number>[MobilityEngine.SPHERE_TILES];
        for (var i = 0; i < MobilityEngine.SPHERE_TILES; i++) {
            dwellCopy[i] = engine.tileDwellMs(i);
        }

        mSavedSummary = {
            :mode => mMode,
            :durationSec => mActiveSeconds,
            :romPct => engine.romSpherePct(),
            :unlockedTiles => engine.unlockedTiles(),
            :tileDwellMs => dwellCopy,
            :entropyPct => engine.spatialEntropyPct(),
            :planesPct => engine.planarBalancePct(),
            :fluidity => engine.averageFluidityScore(),
            :tremorMg => engine.averageHoldTremorMg(),
            :holdSec => engine.holdTotalSeconds(),
            :flowSec => engine.flowTotalSeconds(),
            :completedHolds => engine.completedHolds(),
            :releasedHolds => engine.releasedHolds(),
            :bestHoldSec => engine.bestHoldSeconds(),
            :avgHr => fitAvgHr,
            :maxHr => fitMaxHr,
            :kcal => fitKcal,
            :peakHrv => engine.peakRmssd(),
            :recoveryHrs => readNativeRecoveryHours()
        } as Dictionary;

        if (mFitSession != null) {
            try {
                (mFitSession as ActivityRecording.Session).save();
            } catch (eSave) {
            }
            clearFitHandles();
        }

        mSummaryPage = SUMMARY_SPHERE;
        mPhase = PHASE_SAVED;
        shutdownRuntimeHardware();

        // One-shot 2.5s post-save native recovery refresh once Garmin finishes committing the FIT record
        try {
            mPostSaveTimer.start(method(:onPostSaveRefresh), 2500, false);
        } catch (ePost) {
        }
        WatchUi.requestUpdate();
    }

    public function onPostSaveRefresh() as Void {
        if (mPhase != PHASE_SAVED) {
            return;
        }
        var rec = readNativeRecoveryHours();
        if (rec != null) {
            mSavedSummary[:recoveryHrs] = rec;
            WatchUi.requestUpdate();
        }
    }

    private function readNativeRecoveryHours() as Number? {
        try {
            var ami = ActivityMonitor.getInfo();
            if (ami != null && (ami has :timeToRecovery) && ami.timeToRecovery != null) {
                var h = ami.timeToRecovery as Number;
                if (h >= 0 && h <= 200) {
                    return h;
                }
            }
        } catch (e) {
        }
        return null;
    }

    public function discardSession() as Void {
        if (mFitSession != null) {
            try {
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
                (mFitSession as ActivityRecording.Session).discard();
            } catch (e) {
            }
            clearFitHandles();
        }
        returnToLobby();
    }

    public function returnToLobby() as Void {
        try {
            mPostSaveTimer.stop();
        } catch (e) {
        }
        var wasShutdown = !mServicesRunning;
        engine.reset();
        hrSeries.reset();
        hrvSeries.reset();
        mAccumActiveMs = 0;
        mSegmentStartMs = null;
        mActiveSeconds = 0;
        mGateWarnAtMs = null;
        mStartedWithWristOverride = false;
        mOnboardSuppressionBlocked = false;
        mPhase = PHASE_LOBBY;
        mPage = PAGE_ROM_SPHERE;
        hrm.resetForLobby();
        if (wasShutdown) {
            startAppServices();
        } else {
            var nowMs = System.getTimer();
            syncOnboardOpticalHrState(nowMs);
            syncHighRateSensorListener();
            syncTimerCadence();
            notifyUserInteraction(nowMs);
        }
        WatchUi.requestUpdate();
    }

    // --- Getters, Setters & Test Seams ---

    public function mode() as Number { return mMode; }
    public function durationIndex() as Number { return mDurationIdx; }
    public function holdCueIndex() as Number { return mHoldCueIdx; }
    public function keepAwakeEnabled() as Boolean { return mKeepAwakeEnabled; }
    public function isKeepAwakeCoolingDown() as Boolean { return mKeepAwakeCoolingDown; }
    public function backlightPulseCountForTest() as Number { return mBacklightPulseCount; }
    public function phase() as Number { return mPhase; }
    public function page() as Number { return mPage; }
    public function summaryPage() as Number { return mSummaryPage; }
    public function activeSeconds() as Number { return mActiveSeconds; }
    public function liveCalories() as Number? { return mLiveCalories; }
    public function savedSummary() as Dictionary { return mSavedSummary; }
    public function areRuntimeServicesActive() as Boolean { return mServicesRunning; }
    public function isHighRateListenerActive() as Boolean { return mHighRateListenerActive; }
    public function isGyroActive() as Boolean { return mGyroActive; }
    public function isOnboardOpticalHrSuppressed() as Boolean { return mOnboardHrSuppressed; }

    public function setSystemHrSampleForTest(hr as Number?, sampleAtMs as Number?) as Void {
        mSystemHr = hr;
        mLastSystemHrMs = sampleAtMs;
    }

    public function setMode(mode as Number) as Void {
        if (mPhase != PHASE_LOBBY) { return; }
        var next = ((mode % MobilityMode.MODE_COUNT) + MobilityMode.MODE_COUNT) % MobilityMode.MODE_COUNT;
        var changed = (next != mMode);
        mMode = next;
        try { Application.Storage.setValue("mobMode", mMode); } catch (e) {}
        if (changed) { hrm.feedbackTick(); }
        WatchUi.requestUpdate();
    }

    public function stepMode(delta as Number) as Void {
        setMode(mMode + delta);
    }

    public function cycleDuration() as Void {
        mDurationIdx = (mDurationIdx + 1) % 5;
        try { Application.Storage.setValue("mobDurIdx", mDurationIdx); } catch (e) {}
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function cycleHoldCue() as Void {
        mHoldCueIdx = (mHoldCueIdx + 1) % MobilityMode.CUE_COUNT;
        try { Application.Storage.setValue("mobCueIdx", mHoldCueIdx); } catch (e) {}
        if (mHoldCueIdx != MobilityMode.CUE_OFF) { hrm.feedbackTick(); }
        WatchUi.requestUpdate();
    }

    public function toggleKeepAwake() as Void {
        mKeepAwakeEnabled = !mKeepAwakeEnabled;
        try { Application.Storage.setValue("mobKeepAwake", mKeepAwakeEnabled); } catch (e) {}
        if (mKeepAwakeEnabled) {
            var nowMs = System.getTimer();
            mKeepAwakeCoolingDown = false;
            mKeepAwakeRestStartMs = null;
            mKeepAwakeWindowStartMs = nowMs;
            pulseBacklightSafe(nowMs);
            hrm.feedbackTick();
        }
        WatchUi.requestUpdate();
    }

    public function nextPage() as Void {
        mPage = (mPage + 1) % PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function prevPage() as Void {
        mPage = (mPage + PAGE_COUNT - 1) % PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function setPage(p as Number) as Void {
        if (p >= 0 && p < PAGE_COUNT) {
            mPage = p;
            WatchUi.requestUpdate();
        }
    }

    public function nextSummaryPage() as Void {
        mSummaryPage = (mSummaryPage + 1) % SUMMARY_PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function prevSummaryPage() as Void {
        mSummaryPage = (mSummaryPage + SUMMARY_PAGE_COUNT - 1) % SUMMARY_PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function setSummaryPage(p as Number) as Void {
        if (p >= 0 && p < SUMMARY_PAGE_COUNT) {
            mSummaryPage = p;
            WatchUi.requestUpdate();
        }
    }

    public function effectiveHeartRate() as Number? {
        if (hrm.isConnected()) {
            var inst = engine.instantaneousBpm();
            if (inst != null && (inst as Number) > 0) {
                return inst;
            }
        }
        var ai = Activity.getActivityInfo();
        if (ai != null && ai.currentHeartRate != null && (ai.currentHeartRate as Number) > 0) {
            return ai.currentHeartRate;
        }
        if (mSystemHr != null && (mSystemHr as Number) > 0) {
            return mSystemHr;
        }
        var strap = hrm.strapBpm();
        if (strap != null && (strap as Number) > 0) {
            return strap;
        }
        return null;
    }
}
