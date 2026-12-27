import Toybox.Lang;
import Toybox.System;
import Toybox.Test;

(:test)
function hrm600GateNativeMenuPairingOnboardOhrSuppressionAndSavedShutdown(logger as Test.Logger) as Boolean {
    var sess = new MobilitySession();
    sess.startAppServices();

    // 1. Native-menu paired HRM regression guard: both ANT+ RunningDynamics & passive BLE scanner activate
    Test.assertEqual(sess.hrm.isRadioActive(), true);
    Test.assertEqual(sess.hrm.isAntSearchActive(), true);
    Test.assertEqual(sess.hrm.shouldRunPassiveBleScanner(), true);

    // 2. First START tap without HRM 600 warns and blocks accidental strap-less start
    Test.assertEqual(sess.hrm.isConnected(), false);
    Test.assertEqual(sess.requestStartFromLobby(), false);
    Test.assertEqual(sess.phase(), MobilitySession.PHASE_LOBBY);
    Test.assertEqual(sess.isStrapGateWarningActive(), true);

    // 3. Lock HRM 600 over BLE -> ANT+ search releases, onboard wrist OHR suppresses, and START succeeds!
    var t0 = System.getTimer();
    sess.setSystemHrSampleForTest(72, t0 + 2600);
    sess.hrm.onExternalHrPacket(72, "BLE", 0, t0 + 2600);
    sess.syncOnboardOpticalHrState(t0 + 2600);
    Test.assertEqual(sess.hrm.isConnected(), true);
    Test.assertEqual(sess.hrm.isAntSearchActive(), false);
    Test.assertEqual(sess.isOnboardOpticalHrSuppressed(), true);

    Test.assertEqual(sess.requestStartFromLobby(), true);
    Test.assertEqual(sess.phase(), MobilitySession.PHASE_ACTIVE);
    Test.assertEqual(sess.isWristOverrideActive(), false);
    Test.assertEqual(sess.isHighRateListenerActive(), true);

    // 4. Dynamic 15 Hz / 1 Hz / 0 Hz AMOLED cadence & clean hardware shutdown on Save
    Test.assertEqual(
        MobilitySession.desiredTimerPeriodMs(MobilitySession.PHASE_ACTIVE, MobilitySession.DISPLAY_HIGH_POWER),
        MobilitySession.FAST_UI_PERIOD_MS
    );
    Test.assertEqual(
        MobilitySession.desiredTimerPeriodMs(MobilitySession.PHASE_ACTIVE, MobilitySession.DISPLAY_LOW_POWER),
        MobilitySession.SLOW_LOOP_PERIOD_MS
    );

    sess.saveSession();
    Test.assertEqual(sess.phase(), MobilitySession.PHASE_SAVED);
    Test.assertEqual(sess.areRuntimeServicesActive(), false);
    Test.assertEqual(sess.isHighRateListenerActive(), false);
    Test.assertEqual(sess.hrm.isRadioActive(), false);

    sess.stopAppServices();
    return true;
}

(:test)
function singleDetentTouchSwipesNeverSkipMiddlePagesAndKeepAwakeCapsUnder48s(logger as Test.Logger) as Boolean {
    // 1. 32-bit signed System.getTimer() wraparound guard
    Test.assertEqual(Fmt.elapsedMs(-2147482648, 2147482648), 2000);

    var sess = new MobilitySession();
    var del = new MobilityDelegate(sess);
    sess.startAppServices();

    // Lobby mode cycling across all 4 modes
    sess.setMode(MobilityMode.MODE_MOBILITY);
    del.stepByDirection(1);
    Test.assertEqual(sess.mode(), MobilityMode.MODE_DEEP_STRETCH);
    del.stepByDirection(1);
    Test.assertEqual(sess.mode(), MobilityMode.MODE_YOGA_FLOW);
    del.stepByDirection(1);
    Test.assertEqual(sess.mode(), MobilityMode.MODE_CALISTHENICS);
    del.stepByDirection(1);
    Test.assertEqual(sess.mode(), MobilityMode.MODE_MOBILITY);

    // Lobby BLE 0x2A37 spike sanitizer blocks 76 -> 138 BPM 1-2s glitch
    sess.acceptSanitizedSystemHr(76, 2000);
    sess.acceptSanitizedSystemHr(138, 3000);
    Test.assertEqual(sess.effectiveHeartRate(), 76);

    // Lock strap and start active session
    sess.hrm.onExternalHrPacket(76, "BLE", 0, 3500);
    Test.assertEqual(sess.requestStartFromLobby(), true);
    Test.assertEqual(sess.page(), MobilitySession.PAGE_ROM_SPHERE);

    // 2. Single swipe (DRAG_START -> DRAG_CONTINUE -> DRAG_STOP -> trailing OS SWIPE 40ms later)
    //    advances strictly 1 page at a time across all 4 pages!
    del.simulateDragThenTrailingSwipeForTest(227, 320, 227, 205, 10000);
    Test.assertEqual(sess.page(), MobilitySession.PAGE_HOLD_RELEASE);

    // Cooldown (<450ms) blocks bounce
    del.handleTouchTurn(1, 10200);
    Test.assertEqual(sess.page(), MobilitySession.PAGE_HOLD_RELEASE);

    del.simulateDragThenTrailingSwipeForTest(227, 320, 227, 205, 10600);
    Test.assertEqual(sess.page(), MobilitySession.PAGE_PLANES_CTRL);

    del.simulateDragThenTrailingSwipeForTest(227, 320, 227, 205, 11200);
    Test.assertEqual(sess.page(), MobilitySession.PAGE_CARDIO_HRV);

    // 3. Burn-in-safe 48s Max-Awake hold enters rest at >= 48,000ms and resets after 5s AOD rest
    var tStart = System.getTimer();
    sess.manageScreenKeepAwake(tStart + 4000, MobilitySession.DISPLAY_HIGH_POWER, MobilitySession.DISPLAY_HIGH_POWER);
    Test.assertEqual(sess.isKeepAwakeCoolingDown(), false);

    sess.manageScreenKeepAwake(tStart + 48500, MobilitySession.DISPLAY_HIGH_POWER, MobilitySession.DISPLAY_HIGH_POWER);
    Test.assertEqual(sess.isKeepAwakeCoolingDown(), true);
    var pCool = sess.backlightPulseCountForTest();

    sess.manageScreenKeepAwake(tStart + 52000, MobilitySession.DISPLAY_LOW_POWER, MobilitySession.DISPLAY_HIGH_POWER);
    sess.manageScreenKeepAwake(tStart + 57500, MobilitySession.DISPLAY_LOW_POWER, MobilitySession.DISPLAY_LOW_POWER);
    Test.assertEqual(sess.isKeepAwakeCoolingDown(), false);
    Test.assert(sess.backlightPulseCountForTest() > pCool);

    sess.stopAppServices();
    return true;
}
