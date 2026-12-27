import Toybox.Activity;
import Toybox.Lang;

// Mobility / Flexibility / Yoga / Calisthenics Session Profiles & Hands-Free Hold Haptic Schedules.
module MobilityMode {
    const MODE_MOBILITY     = 0; // Joint CARs, Dynamic Stretching & Multi-Planar Flows
    const MODE_DEEP_STRETCH = 1; // Loaded / Machine-Aided / PNF / Yin End-Range Holds
    const MODE_YOGA_FLOW    = 2; // Floor & Standing Yoga Postures + Breath-Linked Transitions
    const MODE_CALISTHENICS = 3; // Bodyweight Strength-Through-Length, Hangs, Bridges & Isometrics
    const MODE_COUNT        = 4;

    // Hands-free stationary hold milestone haptic schedules
    const CUE_30_60         = 0; // 30s, 60s, 90s, 120s
    const CUE_15_30_45_60   = 1; // 15s, 30s, 45s, 60s, 90s (Calisthenics / CARs isometrics)
    const CUE_30_45_60_90   = 2; // 30s, 45s, 60s, 90s, 120s (Deep Stretch / Yin)
    const CUE_OFF           = 3; // Silent
    const CUE_COUNT         = 4;

    function modeTitle(mode as Number) as String {
        if (mode == MODE_DEEP_STRETCH) { return "DEEP STRETCH"; }
        if (mode == MODE_YOGA_FLOW) { return "YOGA FLOW"; }
        if (mode == MODE_CALISTHENICS) { return "CALISTHENICS"; }
        return "MOBILITY";
    }

    function modeSubtitle(mode as Number) as String {
        if (mode == MODE_DEEP_STRETCH) { return "END-RANGE · RELEASE"; }
        if (mode == MODE_YOGA_FLOW) { return "FLOW · BREATH · ROM"; }
        if (mode == MODE_CALISTHENICS) { return "BODYWEIGHT · ROM"; }
        return "JOINT CARs · 3D ROM";
    }

    function fitSessionName(mode as Number) as String {
        // Strictly <= 15 chars per Connect IQ ActivityRecording.createSession SDK guideline
        if (mode == MODE_DEEP_STRETCH) { return "Deep Stretch"; }
        if (mode == MODE_YOGA_FLOW) { return "Yoga Mobility"; }
        if (mode == MODE_CALISTHENICS) { return "Calisthenics"; }
        return "Mobility";
    }

    function fitSubSport(mode as Number) as Activity.SubSport {
        if (mode == MODE_YOGA_FLOW && (Activity has :SUB_SPORT_YOGA)) {
            return Activity.SUB_SPORT_YOGA;
        }
        if (Activity has :SUB_SPORT_FLEXIBILITY_TRAINING) {
            return Activity.SUB_SPORT_FLEXIBILITY_TRAINING;
        }
        return Activity.SUB_SPORT_GENERIC;
    }

    function fitBadgeText(mode as Number) as String {
        return modeTitle(mode) + " · SAVED";
    }

    function cuePillLabel(cueIdx as Number) as String {
        if (cueIdx == CUE_15_30_45_60) { return "HOLD 15/30/60"; }
        if (cueIdx == CUE_30_45_60_90) { return "HOLD 30/45/90"; }
        if (cueIdx == CUE_OFF) { return "HOLD VIBE OFF"; }
        return "HOLD 30/60S";
    }

    function cueMenuLabel(cueIdx as Number) as String {
        if (cueIdx == CUE_15_30_45_60) { return "15s / 30s / 45s / 60s"; }
        if (cueIdx == CUE_30_45_60_90) { return "30s / 45s / 60s / 90s"; }
        if (cueIdx == CUE_OFF) { return "Off"; }
        return "30s / 60s / 90s";
    }

    // Returns next hold milestone target in seconds for progress ring display (e.g. 15, 30, 45, 60, 90, 120)
    function nextHoldMilestoneSec(holdSec as Number, cueIdx as Number) as Number {
        if (cueIdx == CUE_15_30_45_60) {
            if (holdSec < 15) { return 15; }
            if (holdSec < 30) { return 30; }
            if (holdSec < 45) { return 45; }
            if (holdSec < 60) { return 60; }
            return ((holdSec / 30) + 1) * 30;
        }
        if (cueIdx == CUE_30_45_60_90) {
            if (holdSec < 30) { return 30; }
            if (holdSec < 45) { return 45; }
            if (holdSec < 60) { return 60; }
            if (holdSec < 90) { return 90; }
            return ((holdSec / 30) + 1) * 30;
        }
        if (holdSec < 30) { return 30; }
        if (holdSec < 60) { return 60; }
        return ((holdSec / 30) + 1) * 30;
    }

    // True when `holdSec` hits an exact milestone second for the selected cue schedule
    function isHoldMilestoneSecond(holdSec as Number, cueIdx as Number) as Boolean {
        if (cueIdx == CUE_OFF || holdSec <= 0) {
            return false;
        }
        if (cueIdx == CUE_15_30_45_60) {
            if (holdSec == 15 || holdSec == 30 || holdSec == 45 || holdSec == 60) {
                return true;
            }
            return (holdSec > 60) && ((holdSec % 30) == 0);
        }
        if (cueIdx == CUE_30_45_60_90) {
            if (holdSec == 30 || holdSec == 45 || holdSec == 60 || holdSec == 90) {
                return true;
            }
            return (holdSec > 90) && ((holdSec % 30) == 0);
        }
        return (holdSec % 30) == 0;
    }
}
