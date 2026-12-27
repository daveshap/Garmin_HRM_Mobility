import Toybox.AntPlus;
import Toybox.Application;
import Toybox.Attention;
import Toybox.BluetoothLowEnergy;
import Toybox.Lang;
import Toybox.Sensor;
import Toybox.System;
import Toybox.WatchUi;

// Passive BLE Advertisement Delegate forwarding non-connecting scan results to HrmManager.
// NEVER calls BluetoothLowEnergy.pairDevice() so Garmin's native Toybox.Sensor & ActivityRecording
// stack retains 100% exclusive ownership of the HRM 600 connection for R-R intervals and .FIT recording.
class HrmBleDelegate extends BluetoothLowEnergy.BleDelegate {
    private var mOwner as HrmManager?;

    public function initialize(owner as HrmManager?) {
        BleDelegate.initialize();
        mOwner = owner;
    }

    public function detach() as Void {
        mOwner = null;
    }

    public function onScanResults(scanResults as BluetoothLowEnergy.Iterator) as Void {
        var owner = mOwner;
        if (owner != null) {
            owner.handleBleScanResults(scanResults);
        }
    }
}

// Zero-Hijack External HRM 600 Verifier for Forerunner 965 (System 8 / CIQ 5.2).
//
// HARDWARE INVARIANTS:
//   1. Never calls `BluetoothLowEnergy.pairDevice()` or opens raw `Ant.GenericChannel` (120),
//      leaving Garmin's native OS `Toybox.Sensor` stream (`:heartBeatIntervals` + `.FIT`) intact.
//   2. `Toybox.Sensor.getRegisteredSensors()` only enumerates CIQ `SensorDelegate` pairings and
//      returns 0 items for straps paired in Garmin's native system Sensors & Accessories menu—so
//      it is used solely as an optional ranking hint, NEVER to block BLE or ANT+ detection.
//   3. All timestamps are nullable `Number? = null` measured exclusively with `Fmt.elapsedMs()`
//      (immune to signed 32-bit `System.getTimer()` negative wraparound after 24.85 days uptime).
class HrmManager {
    public static const STATE_SEARCHING = 0;
    public static const STATE_CONNECTED = 1;
    public static const STATE_DROPPED = 2;
    public static const STATE_RECONNECTING = 3;

    public static const PACKET_TIMEOUT_MS = 6500;
    public static const PASSIVE_BLE_TIMEOUT_MS = 55000;

    // Proven 3.5s max scan window catches 1.3-2.0s secondary BLE advertisements when HRM 600
    // is already CONNECTED in Garmin's native Sensors menu, while stopping in <1s on first packet.
    public static const PASSIVE_SCAN_MAX_ON_MS = 3500;
    public static const PASSIVE_SCAN_REST_CONNECTED_MS = 15000;
    public static const PASSIVE_SCAN_REST_PAUSED_MS = 20000;
    public static const PASSIVE_SCAN_REST_DROPPED_MS = 6000;
    public static const PASSIVE_SCAN_REST_SEARCH_MS = 1200;
    public static const PASSIVE_SCAN_REST_RECONNECT_MS = 1000;

    public static const NATIVE_CONNECT_HEADSTART_MS = 2000;
    public static const NATIVE_HR_FRESH_MS = 8000;
    public static const BEACON_LATCH_HOLD_MS = 4500;
    public static const REG_SENSOR_REFRESH_MS = 30000;

    public static const LOCK_CONFIRM_SPAN_MS = 600;
    public static const CANDIDATE_MAX_SPAN_MS = 12000;
    public static const RECONNECT_WINDOW_MS = 15000;
    public static const ALERT_COOLDOWN_MS = 30000;

    public var hrServiceUuid as BluetoothLowEnergy.Uuid;

    private var mBleDelegate as HrmBleDelegate?;
    private var mBleReady as Boolean = false;
    private var mBleScanning as Boolean = false;
    private var mLastScanStartMs as Number? = null;
    private var mLastScanStopMs as Number? = null;

    private var mRunningDynamics as AntPlus.RunningDynamics? = null;
    private var mSavedBleName as String? = null;
    private var mSavedAntId as Number = 0;

    private var mNativeBleAddress as ByteArray? = null;
    private var mNativeSensorName as String? = null;
    private var mAllRegisteredExternalDisabled as Boolean = false;
    private var mLastRegCheckMs as Number? = null;

    private var mRadioActive as Boolean = false;
    private var mState as Number = STATE_SEARCHING;
    private var mEverConnected as Boolean = false;
    private var mIsSessionActive as Boolean = false;
    private var mIsSessionPaused as Boolean = false;

    private var mLatestSystemHr as Number? = null;
    private var mLastSystemHrMs as Number? = null;
    private var mObservedSystemHrStream as Boolean = false;

    private var mLastRadioBeaconMs as Number? = null;
    private var mLastRadioProto as String = "";
    private var mLastRadioAntId as Number = 0;

    private var mCandidateFirstMs as Number? = null;
    private var mCandidatePackets as Number = 0;

    private var mStrapBpm as Number? = null;
    private var mProtocol as String = "";
    private var mLastPacketMs as Number? = null;
    private var mPacketCount as Number = 0;

    private var mLastDropAlertMs as Number? = null;
    private var mLastConnectAlertMs as Number? = null;
    private var mReconnectStartedMs as Number? = null;
    private var mPendingNativeReenable as Boolean = false;
    private var mNativeHeadstartFromMs as Number? = null;
    private var mNeedBeatListenerRefresh as Boolean = false;

    public function initialize() {
        hrServiceUuid = BluetoothLowEnergy.longToUuid(0x0000180D00001000L, 0x800000805F9B34FBL);
        loadSavedIdentity();
        refreshNativeRegisteredHrm();
    }

    public static function isHrmDeviceName(name as String?) as Boolean {
        if (name == null) {
            return false;
        }
        var up = name.toUpper();
        return (up.find("HRM") != null) || (up.find("HEART") != null);
    }

    private function loadSavedIdentity() as Void {
        try {
            var n = Application.Storage.getValue("hrmBleName");
            if (n instanceof String && n.length() > 0) {
                mSavedBleName = n;
            }
            var aid = Application.Storage.getValue("hrmAntId");
            if (aid instanceof Number && aid > 0) {
                mSavedAntId = aid;
            }
        } catch (e) {
        }
    }

    public function refreshNativeRegisteredHrm() as Void {
        mNativeBleAddress = null;
        mNativeSensorName = null;
        mAllRegisteredExternalDisabled = false;

        if (!(Sensor has :getRegisteredSensors)) {
            syncRunningDynamics();
            return;
        }
        try {
            var iter = Sensor.getRegisteredSensors(Sensor.SENSOR_HEARTRATE);
            var foundAnyExternal = false;
            var foundEnabledExternal = false;

            for (var info = iter.next(); info != null; info = iter.next()) {
                if (info instanceof Sensor.SensorInfo) {
                    var tech = info.technology;
                    var isExternal = (tech == Sensor.SENSOR_TECHNOLOGY_BLE) || (tech == Sensor.SENSOR_TECHNOLOGY_ANT);
                    if (!isExternal) {
                        continue;
                    }
                    foundAnyExternal = true;
                    if (info.enabled) {
                        foundEnabledExternal = true;
                        if (info.name != null && info.name.length() > 0 && mNativeSensorName == null) {
                            mNativeSensorName = info.name;
                        }
                        if (info.data != null) {
                            var d = info.data as Dictionary;
                            if (d.hasKey(:bleAddress) && (d[:bleAddress] instanceof ByteArray) && mNativeBleAddress == null) {
                                mNativeBleAddress = d[:bleAddress] as ByteArray;
                            }
                            if (d.hasKey(:antSerialNumber) && (d[:antSerialNumber] instanceof Number) && mSavedAntId == 0) {
                                var sn = d[:antSerialNumber] as Number;
                                if (sn > 0) {
                                    mSavedAntId = sn & 0xFFFF;
                                }
                            }
                        }
                    }
                }
            }
            mAllRegisteredExternalDisabled = (foundAnyExternal && !foundEnabledExternal);
        } catch (e) {
        }
        syncRunningDynamics();
    }

    public function consumeBeatListenerRefreshNeeded() as Boolean {
        var needed = mNeedBeatListenerRefresh;
        mNeedBeatListenerRefresh = false;
        return needed;
    }

    public function clearSavedStrap() as Void {
        mSavedBleName = null;
        mSavedAntId = 0;
        try {
            Application.Storage.deleteValue("hrmBleName");
            Application.Storage.deleteValue("hrmAntId");
        } catch (e) {
        }
        reconnectNowAt(System.getTimer(), true);
    }

    public function effectiveTimeoutMs() as Number {
        if (mProtocol.equals("BLE")) {
            return PASSIVE_BLE_TIMEOUT_MS;
        }
        return PACKET_TIMEOUT_MS;
    }

    private function initBle() as Void {
        if (!(Toybox has :BluetoothLowEnergy)) {
            return;
        }
        if (mBleReady && mBleDelegate != null) {
            return;
        }
        try {
            var del = new HrmBleDelegate(self);
            mBleDelegate = del;
            BluetoothLowEnergy.setDelegate(del);
            mBleReady = true;
            releaseAnyLegacyCiqBlePairings();
        } catch (e) {
            mBleDelegate = null;
            mBleReady = false;
        }
    }

    private function teardownBle(nowMs as Number) as Void {
        stopBleScan(nowMs);
        releaseAnyLegacyCiqBlePairings();
        if (mBleDelegate != null) {
            (mBleDelegate as HrmBleDelegate).detach();
            mBleDelegate = null;
        }
        if (mBleReady && (Toybox has :BluetoothLowEnergy)) {
            try {
                BluetoothLowEnergy.setDelegate(new BluetoothLowEnergy.BleDelegate());
            } catch (e) {
            }
        }
        mBleReady = false;
    }

    private function releaseAnyLegacyCiqBlePairings() as Void {
        if (!mBleReady) {
            return;
        }
        try {
            var it = BluetoothLowEnergy.getPairedDevices();
            for (var d = it.next(); d != null; d = it.next()) {
                if (d instanceof BluetoothLowEnergy.Device) {
                    try {
                        BluetoothLowEnergy.unpairDevice(d);
                    } catch (e2) {
                    }
                }
            }
        } catch (e) {
        }
    }

    private function syncRunningDynamics() as Void {
        var shouldRunAnt = mRadioActive
            && !mAllRegisteredExternalDisabled
            && !(mState == STATE_CONNECTED && mProtocol.equals("BLE"));

        if (!shouldRunAnt) {
            mRunningDynamics = null;
            return;
        }
        if (mRunningDynamics != null) {
            return;
        }
        if (!(Toybox has :AntPlus) || !(AntPlus has :RunningDynamics)) {
            return;
        }
        try {
            mRunningDynamics = new AntPlus.RunningDynamics(null);
        } catch (e) {
            mRunningDynamics = null;
        }
    }

    public function startListening() as Void {
        var nowMs = System.getTimer();
        mRadioActive = true;
        initBle();
        stopBleScan(nowMs);
        releaseAnyLegacyCiqBlePairings();
        refreshNativeRegisteredHrm();
        mLastRegCheckMs = nowMs;
        mNativeHeadstartFromMs = nowMs;
    }

    public function stopListening() as Void {
        var nowMs = System.getTimer();
        mRadioActive = false;
        teardownBle(nowMs);
        mRunningDynamics = null;
    }

    public function resetForLobby() as Void {
        mIsSessionActive = false;
        mIsSessionPaused = false;
        if (mState == STATE_DROPPED && !mEverConnected) {
            mState = STATE_SEARCHING;
        }
        syncRunningDynamics();
    }

    public function setSessionPaused(paused as Boolean) as Void {
        mIsSessionPaused = paused;
    }

    public function isRadioActive() as Boolean {
        return mRadioActive;
    }

    public function isBleScanning() as Boolean {
        return mBleScanning;
    }

    public function isAntSearchActive() as Boolean {
        return mRunningDynamics != null;
    }

    private function startBleScan(nowMs as Number) as Void {
        if (!mBleReady || mBleScanning) {
            return;
        }
        try {
            BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_SCANNING);
            mBleScanning = true;
            mLastScanStartMs = nowMs;
        } catch (e) {
            mBleScanning = false;
        }
    }

    private function stopBleScan(nowMs as Number) as Void {
        if (!mBleReady || !mBleScanning) {
            return;
        }
        try {
            BluetoothLowEnergy.setScanState(BluetoothLowEnergy.SCAN_STATE_OFF);
        } catch (e) {
        }
        mBleScanning = false;
        mLastScanStopMs = nowMs;
    }

    public function reconnectNow(withHaptic as Boolean) as Void {
        reconnectNowAt(System.getTimer(), withHaptic);
    }

    public function reconnectNowAt(nowMs as Number, withHaptic as Boolean) as Void {
        if (withHaptic) {
            buzzTap();
        }
        mState = STATE_RECONNECTING;
        mStrapBpm = null;
        mCandidateFirstMs = null;
        mCandidatePackets = 0;
        mLastRadioBeaconMs = null;
        mReconnectStartedMs = nowMs;

        if (mRadioActive && !mBleReady) {
            initBle();
        }
        stopBleScan(nowMs);
        releaseAnyLegacyCiqBlePairings();
        refreshNativeRegisteredHrm();
        mLastRegCheckMs = nowMs;

        try {
            Sensor.disableSensorType(Sensor.SENSOR_HEARTRATE);
            mPendingNativeReenable = true;
        } catch (e) {
            mPendingNativeReenable = false;
            mNativeHeadstartFromMs = nowMs;
        }
        WatchUi.requestUpdate();
    }

    public function onSecondTickWithHr(
        nowMs as Number,
        isSessionActive as Boolean,
        systemHr as Number?
    ) as Void {
        mIsSessionActive = isSessionActive;

        if (systemHr != null && systemHr > 0) {
            mLatestSystemHr = systemHr;
            mLastSystemHrMs = nowMs;
            mObservedSystemHrStream = true;
        } else if (mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) > NATIVE_HR_FRESH_MS) {
            mLatestSystemHr = null;
        }

        if (mLastRegCheckMs == null || Fmt.elapsedMs(nowMs, mLastRegCheckMs) >= REG_SENSOR_REFRESH_MS) {
            refreshNativeRegisteredHrm();
            mLastRegCheckMs = nowMs;
        }

        if (mPendingNativeReenable) {
            mPendingNativeReenable = false;
            try {
                Sensor.enableSensorType(Sensor.SENSOR_HEARTRATE);
            } catch (e) {
            }
            mNativeHeadstartFromMs = nowMs;
            mLastScanStopMs = nowMs;
            mNeedBeatListenerRefresh = true;
        }

        var nativeHrFresh = hasFreshNativeHr(nowMs);

        if (nativeHrFresh && !mAllRegisteredExternalDisabled
            && mLastRadioBeaconMs != null
            && Fmt.elapsedMs(nowMs, mLastRadioBeaconMs) <= BEACON_LATCH_HOLD_MS
            && mLastRadioProto.length() > 0) {
            var latchedProto = mLastRadioProto;
            var latchedAntId = mLastRadioAntId;
            mLastRadioBeaconMs = null;
            onExternalHrPacket(mLatestSystemHr as Number, latchedProto, latchedAntId, nowMs);
        }

        if (mRadioActive) {
            syncRunningDynamics();
            pollManagedRunningDynamics(nowMs);
            drivePassiveBleScanner(nowMs);
        }

        if (mState == STATE_CONNECTED) {
            var timeoutMs = effectiveTimeoutMs();
            var ageMs = Fmt.elapsedMs(nowMs, mLastPacketMs);
            var nativeStreamLost = mObservedSystemHrStream && !nativeHrFresh;
            if (mLastPacketMs == null || ageMs > timeoutMs || nativeStreamLost || mAllRegisteredExternalDisabled) {
                mState = STATE_DROPPED;
                mStrapBpm = null;
                mCandidateFirstMs = null;
                mCandidatePackets = 0;
                syncRunningDynamics();
                if (mIsSessionActive) {
                    alertDropped(nowMs);
                }
                mLastScanStopMs = nowMs;
            } else {
                if (mLatestSystemHr != null && mLatestSystemHr > 0) {
                    mStrapBpm = mLatestSystemHr;
                }
                return;
            }
        }

        if (mState == STATE_RECONNECTING) {
            if (mReconnectStartedMs == null || Fmt.elapsedMs(nowMs, mReconnectStartedMs) >= RECONNECT_WINDOW_MS) {
                mReconnectStartedMs = null;
                mState = (mEverConnected || isSessionActive) ? STATE_DROPPED : STATE_SEARCHING;
            }
        }
    }

    private function hasFreshNativeHr(nowMs as Number) as Boolean {
        return mLatestSystemHr != null
            && (mLatestSystemHr as Number) > 0
            && mLastSystemHrMs != null
            && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= NATIVE_HR_FRESH_MS;
    }

    private function pastNativeConnectHeadstart(nowMs as Number) as Boolean {
        if (mPendingNativeReenable) {
            return false;
        }
        if (mNativeHeadstartFromMs == null) {
            return true;
        }
        return Fmt.elapsedMs(nowMs, mNativeHeadstartFromMs) >= NATIVE_CONNECT_HEADSTART_MS;
    }

    public static function computeBleScanRestGapMs(state as Number, isPaused as Boolean) as Number {
        if (state == STATE_RECONNECTING) {
            return PASSIVE_SCAN_REST_RECONNECT_MS;
        }
        if (isPaused) {
            return PASSIVE_SCAN_REST_PAUSED_MS;
        }
        if (state == STATE_CONNECTED) {
            return PASSIVE_SCAN_REST_CONNECTED_MS;
        }
        if (state == STATE_DROPPED) {
            return PASSIVE_SCAN_REST_DROPPED_MS;
        }
        return PASSIVE_SCAN_REST_SEARCH_MS;
    }

    public function shouldRunPassiveBleScanner() as Boolean {
        if (!mRadioActive || !mBleReady) {
            return false;
        }
        if (mProtocol.equals("ANT+") && mState == STATE_CONNECTED) {
            return false;
        }
        if (mAllRegisteredExternalDisabled) {
            return false;
        }
        return true;
    }

    private function drivePassiveBleScanner(nowMs as Number) as Void {
        if (!shouldRunPassiveBleScanner()) {
            if (mBleScanning) {
                stopBleScan(nowMs);
            }
            return;
        }
        if (!pastNativeConnectHeadstart(nowMs)) {
            return;
        }
        if (mBleScanning) {
            if (mLastScanStartMs == null || Fmt.elapsedMs(nowMs, mLastScanStartMs) >= PASSIVE_SCAN_MAX_ON_MS) {
                stopBleScan(nowMs);
            }
        } else {
            var restGapMs = computeBleScanRestGapMs(mState, mIsSessionPaused);
            if (mLastScanStopMs == null || Fmt.elapsedMs(nowMs, mLastScanStopMs) >= restGapMs) {
                startBleScan(nowMs);
            }
        }
    }

    private function pollManagedRunningDynamics(nowMs as Number) as Void {
        if (mRunningDynamics == null || mAllRegisteredExternalDisabled) {
            return;
        }
        try {
            var rd = mRunningDynamics as AntPlus.RunningDynamics;
            var ds = rd.getDeviceState();
            if (ds != null && ds.state == AntPlus.DEVICE_STATE_TRACKING) {
                var devNum = (ds.deviceNumber != null) ? ds.deviceNumber : 0;
                if (hasFreshNativeHr(nowMs)) {
                    mLastRadioBeaconMs = null;
                    onExternalHrPacket(mLatestSystemHr as Number, "ANT+", devNum, nowMs);
                } else {
                    mLastRadioBeaconMs = nowMs;
                    mLastRadioProto = "ANT+";
                    mLastRadioAntId = devNum;
                }
            }
        } catch (e) {
        }
    }

    public function handleBleScanResults(scanResults as BluetoothLowEnergy.Iterator) as Void {
        var nowMs = System.getTimer();

        if (mState == STATE_CONNECTED && mProtocol.find("ANT+") != null) {
            stopBleScan(nowMs);
            return;
        }
        if (mAllRegisteredExternalDisabled) {
            stopBleScan(nowMs);
            return;
        }

        var bestResult = null as BluetoothLowEnergy.ScanResult?;
        var bestScore = -9999;

        for (var r = scanResults.next(); r != null; r = scanResults.next()) {
            if (r instanceof BluetoothLowEnergy.ScanResult) {
                var rssi = r.getRssi();
                if (rssi < -92) {
                    continue;
                }
                var matchesNativeAddr = false;
                if (mNativeBleAddress != null && (r has :hasAddress)) {
                    try {
                        matchesNativeAddr = r.hasAddress(mNativeBleAddress as ByteArray);
                    } catch (eAddr) {
                        matchesNativeAddr = false;
                    }
                }
                var devName = r.getDeviceName();
                var advertisesHr = scanAdvertisesHr(r);
                var nameMatches = isHrmDeviceName(devName);
                var matchesNativeName = (mNativeSensorName != null && devName != null && devName.equals(mNativeSensorName));
                if (!matchesNativeAddr && !matchesNativeName && !advertisesHr && !nameMatches) {
                    continue;
                }

                var score = rssi;
                if (matchesNativeAddr) { score += 260; }
                if (matchesNativeName) { score += 160; }
                if (advertisesHr) { score += 50; }
                if (devName != null) {
                    var up = devName.toUpper();
                    if (up.find("HRM 600") != null || up.find("HRM-600") != null || up.find("HRM600") != null) {
                        score += 80;
                    } else if (up.find("HRM") != null) {
                        score += 40;
                    }
                    if (mSavedBleName != null && devName.equals(mSavedBleName)) {
                        score += 120;
                    }
                }
                if (score > bestScore) {
                    bestScore = score;
                    bestResult = r;
                }
            }
        }

        if (bestResult == null) {
            return;
        }

        var candidateName = bestResult.getDeviceName();
        if (candidateName != null && candidateName.length() > 0 && mSavedBleName == null) {
            mSavedBleName = candidateName;
            try {
                Application.Storage.setValue("hrmBleName", candidateName);
            } catch (e) {
            }
        }

        stopBleScan(nowMs);

        if (hasFreshNativeHr(nowMs)) {
            mLastRadioBeaconMs = null;
            onExternalHrPacket(mLatestSystemHr as Number, "BLE", 0, nowMs);
        } else {
            mLastRadioBeaconMs = nowMs;
            mLastRadioProto = "BLE";
            mLastRadioAntId = 0;
        }
    }

    private function scanAdvertisesHr(res as BluetoothLowEnergy.ScanResult) as Boolean {
        var uuids = res.getServiceUuids();
        for (var u = uuids.next(); u != null; u = uuids.next()) {
            if (u instanceof BluetoothLowEnergy.Uuid && u.equals(hrServiceUuid)) {
                return true;
            }
        }
        return false;
    }

    public function onExternalHrPacket(
        bpm as Number,
        protocol as String,
        antDeviceId as Number,
        nowMs as Number
    ) as Void {
        if (bpm <= 0) {
            return;
        }
        if (protocol.find("ANT+") != null) {
            stopBleScan(nowMs);
        }
        if (antDeviceId > 0 && antDeviceId != mSavedAntId) {
            mSavedAntId = antDeviceId;
            try {
                Application.Storage.setValue("hrmAntId", antDeviceId);
            } catch (e) {
            }
        }

        mStrapBpm = bpm;
        mProtocol = protocol.equals("ANT+RD") ? "ANT+" : protocol;
        mLastPacketMs = nowMs;
        mPacketCount += 1;
        syncRunningDynamics();

        if (mState == STATE_CONNECTED) {
            return;
        }

        if (mEverConnected && mIsSessionActive) {
            if (mCandidatePackets == 0 || mCandidateFirstMs == null) {
                mCandidateFirstMs = nowMs;
                mCandidatePackets = 1;
                return;
            }
            var spanMs = Fmt.elapsedMs(nowMs, mCandidateFirstMs);
            if (spanMs > CANDIDATE_MAX_SPAN_MS) {
                mCandidateFirstMs = nowMs;
                mCandidatePackets = 1;
                return;
            }
            mCandidatePackets += 1;
            if (spanMs < LOCK_CONFIRM_SPAN_MS) {
                return;
            }
        }

        var hadDroppedInSession = mIsSessionActive && (mState == STATE_DROPPED || mState == STATE_RECONNECTING);
        mState = STATE_CONNECTED;
        mReconnectStartedMs = null;
        mCandidateFirstMs = null;
        mCandidatePackets = 0;
        syncRunningDynamics();

        if (!mEverConnected) {
            mEverConnected = true;
            buzzTap();
        } else if (hadDroppedInSession) {
            alertConnected(nowMs);
        }
        WatchUi.requestUpdate();
    }

    public function feedbackTick() as Void {
        try {
            var ds = System.getDeviceSettings();
            if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                Attention.vibrate([new Attention.VibeProfile(38, 32)]);
            }
        } catch (e) {
        }
    }

    private function buzzTap() as Void {
        try {
            var ds = System.getDeviceSettings();
            if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                Attention.vibrate([new Attention.VibeProfile(50, 55)]);
            }
        } catch (e) {
        }
    }

    private function alertConnected(nowMs as Number) as Void {
        if (mLastConnectAlertMs != null && Fmt.elapsedMs(nowMs, mLastConnectAlertMs) < ALERT_COOLDOWN_MS) {
            return;
        }
        mLastConnectAlertMs = nowMs;
        try {
            var ds = System.getDeviceSettings();
            if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                Attention.vibrate([
                    new Attention.VibeProfile(65, 80),
                    new Attention.VibeProfile(0, 55),
                    new Attention.VibeProfile(85, 110)
                ]);
            }
        } catch (e) {
        }
    }

    private function alertDropped(nowMs as Number) as Void {
        if (mLastDropAlertMs != null && Fmt.elapsedMs(nowMs, mLastDropAlertMs) < ALERT_COOLDOWN_MS) {
            return;
        }
        mLastDropAlertMs = nowMs;
        try {
            var ds = System.getDeviceSettings();
            if (ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate)) {
                Attention.vibrate([
                    new Attention.VibeProfile(95, 220),
                    new Attention.VibeProfile(0, 90),
                    new Attention.VibeProfile(95, 220)
                ]);
            }
        } catch (e) {
        }
    }

    public function state() as Number {
        return mState;
    }

    public function isConnected() as Boolean {
        return mState == STATE_CONNECTED;
    }

    public function strapBpm() as Number? {
        return (mState == STATE_CONNECTED) ? mStrapBpm : null;
    }

    public function protocol() as String {
        return mProtocol;
    }

    public function displayStrapTitle() as String {
        var label = "HRM STRAP";
        var rawName = (mNativeSensorName != null && (mNativeSensorName as String).length() > 0)
            ? (mNativeSensorName as String)
            : mSavedBleName;
        if (rawName != null) {
            var up = (rawName as String).toUpper();
            if (up.find("HRM 600") != null || up.find("HRM-600") != null || up.find("HRM600") != null) {
                label = "HRM 600";
            } else if ((rawName as String).length() <= 11) {
                label = up;
            }
        }
        return (mProtocol.length() > 0) ? (label + " · " + mProtocol) : label;
    }

    public function reconnectSecondsLeft(nowMs as Number) as Number {
        if (mState != STATE_RECONNECTING || mReconnectStartedMs == null) {
            return 0;
        }
        var elapsed = Fmt.elapsedMs(nowMs, mReconnectStartedMs);
        var remMs = RECONNECT_WINDOW_MS - elapsed;
        if (remMs <= 0) {
            return 0;
        }
        return ((remMs + 999) / 1000).toNumber();
    }
}
