import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.WatchUi;

// Circular-Chord-Safe 454x454 AMOLED Mobility Instrument Renderer for Forerunner 965.
//
// Screens:
//   - Pre-Start Lobby: HRM 600 Lock Gate + 4-Mode Mobility Carousel + Duration & Hold-Haptic Pills
//   - Active Page 1/4 (15 Hz): 72-Zone Lambert Equal-Area 3D ROM Sphere Radar + Live Reticle + Entropy
//   - Active Page 2/4 (15 Hz): Hands-Free Hold Clock + HRM 600 Autonomic Stretch Release + Tremor / HRV
//   - Active Page 3/4 (1 Hz):  3D Rotational Plane Balance Bars (ELEV / TWIST / TRANS) + Fluidity + Hold/Flow
//   - Active Page 4/4 (1 Hz):  Full-Session Dual HR & HRV rMSSD Trend + Avg HR / Kcal / Released Holds
//   - Low-Power AOD (1 Hz):    <3% lit-pixel 4-point orbiting stationary HUD
//   - Post-Session Saved:      3-Page Swipable Visual Mobility & Autonomic Release Report
class MobilityView extends WatchUi.View {
    private const CX = 227;

    private var mSession as MobilitySession;

    private var fHero as Graphics.FontType;
    private var fBig as Graphics.FontType;
    private var fVal as Graphics.FontType;
    private var fTitle as Graphics.FontType;
    private var fSub as Graphics.FontType;
    private var fLbl as Graphics.FontType;
    private var fMicro as Graphics.FontType;
    private var fIcons as Graphics.FontType;

    // Precomputed 5-degree trig table (73 entries: 0..360 deg -> <0.10 px arc sagitta, zero chord gaps!),
    // equal-area Lambert radii, and zero-alloc polygon buffers
    private var mAng5Cos as Array<Float>;
    private var mAng5Sin as Array<Float>;
    private var mBandNormR as Array<Float>;  // 7 entries: sqrt(b / 6.0) for b = 0..6
    private var mPie8 as Array<[Numeric, Numeric]>;
    private var mWedge14 as Array<[Numeric, Numeric]>;

    public function initialize(session as MobilitySession) {
        View.initialize();
        mSession = session;

        fHero = loadBoldFont(84, Graphics.FONT_NUMBER_HOT);
        fBig = loadBoldFont(66, Graphics.FONT_NUMBER_MEDIUM);
        fVal = loadBoldFont(42, Graphics.FONT_MEDIUM);
        fTitle = loadBoldFont(34, Graphics.FONT_SMALL);
        fSub = loadBoldFont(26, Graphics.FONT_SMALL);
        fLbl = loadBoldFont(24, Graphics.FONT_SMALL);
        fMicro = loadBoldFont(23, Graphics.FONT_SMALL);
        fIcons = WatchUi.loadResource(Rez.Fonts.F_icons24) as Graphics.FontType;

        mAng5Cos = new Array<Float>[73];
        mAng5Sin = new Array<Float>[73];
        for (var k = 0; k <= 72; k++) {
            var rad = (k.toFloat() * 5.0f) * 0.0174532925f;
            mAng5Cos[k] = Math.cos(rad).toFloat();
            mAng5Sin[k] = Math.sin(rad).toFloat();
        }
        mBandNormR = new Array<Float>[7];
        for (var b = 0; b <= 6; b++) {
            mBandNormR[b] = Math.sqrt(b.toFloat() / 6.0f).toFloat();
        }
        mPie8 = new Array<[Numeric, Numeric]>[8];
        for (var p = 0; p < 8; p++) {
            mPie8[p] = [0, 0] as [Numeric, Numeric];
        }
        mWedge14 = new Array<[Numeric, Numeric]>[14];
        for (var w = 0; w < 14; w++) {
            mWedge14[w] = [0, 0] as [Numeric, Numeric];
        }
    }

    private function loadBoldFont(px as Number, fallback as Graphics.FontDefinition) as Graphics.FontType {
        if (Graphics has :getVectorFont) {
            var vf = Graphics.getVectorFont({
                :face => ["RobotoCondensedBold", "RobotoBold", "BionicBold"],
                :size => px
            });
            if (vf != null) {
                return vf as Graphics.FontType;
            }
        }
        return fallback;
    }

    private function loadRegularFont(px as Number, fallback as Graphics.FontDefinition) as Graphics.FontType {
        if (Graphics has :getVectorFont) {
            var vf = Graphics.getVectorFont({
                :face => ["RobotoCondensedRegular", "RobotoRegular"],
                :size => px
            });
            if (vf != null) {
                return vf as Graphics.FontType;
            }
        }
        return fallback;
    }

    public function onUpdate(dc as Dc) as Void {
        var dispMode = mSession.displayMode();
        if (dispMode == MobilitySession.DISPLAY_OFF) {
            return;
        }
        if (dispMode == MobilitySession.DISPLAY_LOW_POWER) {
            drawLowPowerAod(dc);
            return;
        }

        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
        dc.setColor(Pal.BG, Pal.BG);
        dc.clear();

        var ph = mSession.phase();
        var nowMs = System.getTimer();
        if (ph == MobilitySession.PHASE_LOBBY) {
            drawLobby(dc, nowMs);
        } else if (ph == MobilitySession.PHASE_SAVED) {
            drawSavedSummary(dc);
        } else {
            var pg = mSession.page();
            if (pg == MobilitySession.PAGE_ROM_SPHERE) {
                drawRomSpherePage(dc);
            } else if (pg == MobilitySession.PAGE_HOLD_RELEASE) {
                drawHoldReleasePage(dc);
            } else if (pg == MobilitySession.PAGE_PLANES_CTRL) {
                drawPlanesAndControlPage(dc);
            } else {
                drawCardioHrvTrendPage(dc);
            }
            if (ph == MobilitySession.PHASE_PAUSED) {
                drawPausedPill(dc);
            }
        }
    }

    // --- Ultra-Sparse Burn-In-Safe Stationary AOD (<3% lit pixels, 4-point subpixel orbit) ---

    public function drawLowPowerAod(dc as Dc) as Void {
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(false);
        }
        dc.setColor(Pal.BG, Pal.BG);
        dc.clear();

        var nowMs = System.getTimer();
        var orbitStep = ((nowMs & 0x7FFFFFFF) / 15000) % 4;
        var ox = (orbitStep == 0 || orbitStep == 3) ? -3 : 3;
        var oy = (orbitStep < 2) ? -3 : 3;

        var ph = mSession.phase();
        if (ph == MobilitySession.PHASE_SAVED) {
            var sum = mSession.savedSummary();
            var rom = sumInt(sum, :romPct, 0);
            dc.setColor(Pal.AOD_GREEN, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX + ox, 148 + oy, fSub, "MOBILITY SAVED", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(Pal.AOD_INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX + ox, 214 + oy, fBig, rom.toString() + "% ROM", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }

        var connected = mSession.hrm.isConnected();
        var topTxt = "NEED HRM 600";
        var topCol = Pal.AOD_AMBER;
        if (ph == MobilitySession.PHASE_LOBBY) {
            topTxt = connected ? "HRM 600 READY" : "CHECK HRM 600";
            topCol = connected ? Pal.AOD_GREEN : Pal.AOD_AMBER;
        } else if (ph == MobilitySession.PHASE_PAUSED) {
            topTxt = "PAUSED";
            topCol = Pal.AOD_AMBER;
        } else if (mSession.engine.isHolding()) {
            var rs = mSession.engine.releaseState();
            topTxt = (rs == MobilityEngine.RELEASE_RELEASING) ? "RELEASING" : ((rs == MobilityEngine.RELEASE_GUARDING) ? "SOFTEN" : "HOLDING");
            topCol = (rs == MobilityEngine.RELEASE_RELEASING)
                ? Pal.AOD_GREEN
                : ((rs == MobilityEngine.RELEASE_GUARDING) ? Pal.AOD_AMBER : Pal.AOD_CYAN);
        } else {
            topTxt = "FLOWING";
            topCol = Pal.AOD_CYAN;
        }

        dc.setColor(topCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 134 + oy, fTitle, topTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var centerStr = "--";
        if (ph == MobilitySession.PHASE_ACTIVE) {
            if (mSession.engine.isHolding()) {
                centerStr = mSession.engine.currentHoldSeconds().toString() + "s";
            } else {
                centerStr = headerTimerString();
            }
        } else {
            var lHr = mSession.effectiveHeartRate();
            centerStr = (lHr != null) ? (lHr as Number).toString() : "--";
        }
        dc.setColor(Pal.AOD_INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 214 + oy, fHero, centerStr, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var hr = mSession.effectiveHeartRate();
        var foot = ((hr != null) ? ((hr as Number).toString() + " BPM") : "-- BPM")
            + " · ROM " + mSession.engine.romSpherePct().toString() + "%";
        dc.setColor(Pal.AOD_SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 304 + oy, fSub, foot, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Pre-Start Lobby (HRM 600 Lock Gate + 4-Mode Mobility Carousel) ---

    private function drawLobby(dc as Dc, nowMs as Number) as Void {
        var hrm = mSession.hrm;
        var connected = hrm.isConnected();
        var hrmState = hrm.state();
        var gateWarn = mSession.isStrapGateWarningActive();

        // 1. Top HRM 600 Gate Card: x=99..355 (w=256), y=42..134 (h=92), r=22 -> outer corner 213.4 px < 227 px
        var cardX = 99;
        var cardY = 42;
        var cardW = 256;
        var cardH = 92;
        var borderCol = connected ? Pal.HRM_OK : (gateWarn ? Pal.HRM_DROP : Pal.HRM_WARN);

        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(cardX, cardY, cardW, cardH, 22);
        dc.setPenWidth(connected ? 3 : 2);
        dc.setColor(borderCol, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(cardX, cardY, cardW, cardH, 22);

        var titleTxt = connected
            ? hrm.displayStrapTitle()
            : (gateWarn ? "NO HRM 600" : ((hrmState == HrmManager.STATE_RECONNECTING)
                ? ("SYNCING " + hrm.reconnectSecondsLeft(nowMs).toString() + "S")
                : "HRM 600 · SYNC"));

        var iconW = 24;
        var titleW = dc.getTextWidthInPixels(titleTxt, fLbl);
        var row1StartX = CX - ((iconW + 8 + titleW) / 2);
        dc.setColor(borderCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(row1StartX + iconW / 2, cardY + 28, fIcons, "C", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(row1StartX + iconW + 8, cardY + 28, fLbl, titleTxt, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var hrVal = connected ? mSession.effectiveHeartRate() : null;
        if (connected && hrVal != null) {
            var numStr = (hrVal as Number).toString();
            var unitStr = "BPM · LOCKED";
            var numW = dc.getTextWidthInPixels(numStr, fVal);
            var unitW = dc.getTextWidthInPixels(unitStr, fLbl);
            var row2StartX = CX - ((numW + 8 + unitW) / 2);
            dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(row2StartX, cardY + 64, fVal, numStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(Pal.HRM_OK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(row2StartX + numW + 8, cardY + 68, fLbl, unitStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            var subHint = gateWarn ? "TAP START FOR WRIST" : "WEAR STRAP · OPEN MODE";
            dc.setColor(gateWarn ? Pal.HRM_WARN : Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, cardY + 66, fLbl, subHint, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // 2. Center 4-Mode Mobility Carousel Card: x=59..395 (w=336), y=145..253 (h=108), r=20
        var pX = 59;
        var pY = 145;
        var pW = 336;
        var pH = 108;
        var mode = mSession.mode();
        var modeCol = modeThemeColor(mode);

        dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
        dc.fillRoundedRectangle(pX, pY, pW, pH, 20);
        dc.setPenWidth(2);
        dc.setColor(modeCol, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(pX, pY, pW, pH, 20);

        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(pX + 18, pY + 46, fTitle, "<", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(pX + pW - 18, pY + 46, fTitle, ">", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, pY + 32, fVal, MobilityMode.modeTitle(mode), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(modeCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, pY + 67, fLbl, MobilityMode.modeSubtitle(mode), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        for (var i = 0; i < MobilityMode.MODE_COUNT; i++) {
            var dx = CX - 27 + i * 18;
            var dy = pY + pH - 16;
            if (i == mode) {
                dc.setColor(modeCol, modeCol);
                dc.fillCircle(dx, dy, 4);
            } else {
                dc.setColor(Pal.MUTED, Pal.MUTED);
                dc.fillCircle(dx, dy, 2);
            }
        }

        // 3. Target Duration Pill + Hold Haptics Pill: y=264..314 (h=50), w=144 each
        drawOptionPill(
            dc,
            77,
            264,
            144,
            50,
            MobilitySession.durationLabelForIndex(mSession.durationIndex()),
            Pal.FLOW
        );
        var cueIdx = mSession.holdCueIndex();
        drawOptionPill(
            dc,
            233,
            264,
            144,
            50,
            MobilitySession.lobbyCueShortLabel(cueIdx),
            (cueIdx != MobilityMode.CUE_OFF) ? Pal.ROM_HI : Pal.MUTED
        );

        // 4. Bottom Start Button: x=115..339 (w=224), y=328..392 (h=64), r=26
        var bX = 115;
        var bY = 328;
        var bW = 224;
        var bH = 64;
        if (connected) {
            dc.setColor(Pal.HRM_OK, Pal.HRM_OK);
            dc.fillRoundedRectangle(bX, bY, bW, bH, 26);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, bY + 32, fTitle, "START", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else if (gateWarn) {
            dc.setColor(Pal.HRM_WARN, Pal.HRM_WARN);
            dc.fillRoundedRectangle(bX, bY, bW, bH, 26);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, bY + 32, fSub, "START · WRIST", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            dc.setColor(Pal.CARD, Pal.CARD);
            dc.fillRoundedRectangle(bX, bY, bW, bH, 26);
            dc.setPenWidth(2);
            dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
            dc.drawRoundedRectangle(bX, bY, bW, bH, 26);
            dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, bY + 32, fTitle, "START", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        dc.setColor(Pal.MUTED, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 414, fMicro, "HOLD UP · TUNE", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawOptionPill(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        text as String,
        accent as Number
    ) as Void {
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 16);
        dc.setColor(accent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + w / 2, y + h / 2, fLbl, text, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Shared Top Status Strip Across Active Pages 1..4 ---

    private function drawActiveHeader(dc as Dc, rightBadge as String, rightCol as Number) as Void {
        // 4 page dots centered at y = 18
        var curPg = mSession.page();
        for (var i = 0; i < MobilitySession.PAGE_COUNT; i++) {
            var dx = CX - 24 + i * 16;
            if (i == curPg) {
                dc.setColor(Pal.INK, Pal.INK);
                dc.fillCircle(dx, 18, 4);
            } else {
                dc.setColor(Pal.MUTED, Pal.MUTED);
                dc.fillCircle(dx, 18, 2);
            }
        }

        // Left Strap Pill (100..222) + Right Badge Pill (232..354), y=34..70 (outer corner 218.5 px < 227 px)
        var connected = mSession.hrm.isConnected();
        var wristMode = mSession.isWristOverrideActive();
        var sCol = connected ? Pal.HRM_OK : (wristMode ? Pal.HRM_WARN : Pal.HRM_DROP);
        var sTxt = connected ? "STRAP" : (wristMode ? "WRIST" : "NO HRM");

        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(100, 34, 122, 36, 17);
        dc.setPenWidth(2);
        dc.setColor(sCol, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(100, 34, 122, 36, 17);
        dc.fillCircle(118, 52, 5);
        dc.setColor(connected ? Pal.INK : sCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(170, 52, fLbl, sTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(232, 34, 122, 36, 17);
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(232, 34, 122, 36, 17);
        dc.setColor(rightCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(293, 52, fLbl, rightBadge, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function headerTimerString() as String {
        var target = mSession.targetDurationSec();
        var el = mSession.activeSeconds();
        if (target > 0) {
            var rem = target - el;
            if (rem < 0) { rem = 0; }
            return Fmt.timerMS(rem);
        }
        return Fmt.timerMS(el);
    }

    // --- Active Page 1/4: 72-Zone Lambert Equal-Area 3D ROM Sphere Radar ---

    private function drawRomSpherePage(dc as Dc) as Void {
        drawActiveHeader(dc, headerTimerString(), Pal.SUB);

        var eng = mSession.engine;
        drawRomGlobe(
            dc,
            CX,
            200,
            106,
            null,
            eng.hasGravityVector(),
            eng.gravityX(),
            eng.gravityY(),
            eng.gravityZ()
        );

        var romStr = eng.romSpherePct().toString() + "%";
        var ent = eng.spatialEntropyPct();
        var entStr = (ent != null) ? ((ent as Number).toString() + "%") : "--";
        var zonesStr = eng.unlockedTiles().toString() + "/72";

        drawMiniMetric(dc, 134, 344, "ROM", romStr, Pal.ROM_HI);
        drawMiniMetric(dc, CX, 344, "ENTROPY", entStr, Pal.FLOW);
        drawMiniMetric(dc, 320, 344, "ZONES", zonesStr, Pal.INK);
    }

    // Renders the 72-zone Archimedes/Lambert Equal-Area 3D Orientation Sphere at arbitrary (gCx, gCy, rMax).
    private function drawRomGlobe(
        dc as Dc,
        gCx as Number,
        gCy as Number,
        rMax as Number,
        savedDwellArr as Array<Number>?,
        showCursor as Boolean,
        gx as Float,
        gy as Float,
        gz as Float
    ) as Void {
        var rF = rMax.toFloat();
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillCircle(gCx, gCy, rMax);

        // 1. Fill visited equal-area annular wedges (b = 0..5 from center face-up to outer inverted rim)
        for (var b = 0; b < MobilityEngine.SPHERE_BANDS; b++) {
            var rIn = mBandNormR[b] * rF;
            var rOut = mBandNormR[b + 1] * rF;
            var baseIdx = b * MobilityEngine.SPHERE_SECTORS;

            for (var s = 0; s < MobilityEngine.SPHERE_SECTORS; s++) {
                var dwell = readGlobeTileDwell(savedDwellArr, baseIdx + s);
                if (dwell <= 0) {
                    continue;
                }
                var col = (dwell >= 4000)
                    ? Pal.ROM_HI
                    : ((dwell >= MobilityEngine.TILE_UNLOCK_MS) ? Pal.ROM_MID : Pal.ROM_LO);
                fillGlobeWedge(dc, gCx, gCy, b, s, rIn, rOut, col);
            }
        }

        // 2. Crisp geodesic grid spokes & equal-area latitude rings (band 3 = 0 deg equatorial horizon!)
        dc.setPenWidth(1);
        dc.setColor(Pal.GRID_DARK, Graphics.COLOR_TRANSPARENT);
        for (var s2 = 0; s2 < MobilityEngine.SPHERE_SECTORS; s2++) {
            var ks = s2 * 6;
            var ex = gCx + Fmt.round(rF * mAng5Cos[ks]);
            var ey = gCy - Fmt.round(rF * mAng5Sin[ks]);
            dc.drawLine(gCx, gCy, ex, ey);
        }
        for (var b2 = 1; b2 < MobilityEngine.SPHERE_BANDS; b2++) {
            var rb = Fmt.round(mBandNormR[b2] * rF);
            if (b2 == 3) {
                dc.setPenWidth(2);
                dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
                dc.drawCircle(gCx, gCy, rb);
                dc.setPenWidth(1);
                dc.setColor(Pal.GRID_DARK, Graphics.COLOR_TRANSPARENT);
            } else {
                dc.drawCircle(gCx, gCy, rb);
            }
        }

        dc.setPenWidth(3);
        dc.setColor(Pal.FLOW, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(gCx, gCy, rMax);

        // 3. Live 15 Hz 3D limb orientation reticle orb
        if (showCursor) {
            var clampedZ = Fmt.clampFloat(gz, -1.0f, 1.0f);
            var rCur = rF * Math.sqrt((1.0f - clampedZ) * 0.5f).toFloat();
            var ang = Math.atan2(gy, gx).toFloat();
            var curX = gCx + Fmt.round(rCur * Math.cos(ang).toFloat());
            var curY = gCy - Fmt.round(rCur * Math.sin(ang).toFloat());

            dc.setColor(Pal.BG, Pal.BG);
            dc.fillCircle(curX, curY, 8);
            dc.setColor(Pal.CURSOR, Pal.CURSOR);
            dc.fillCircle(curX, curY, 6);
            dc.setColor(Pal.ROM_HI, Pal.ROM_HI);
            dc.fillCircle(curX, curY, 3);
        }
    }

    private function readGlobeTileDwell(savedDwellArr as Array<Number>?, idx as Number) as Number {
        if (savedDwellArr != null) {
            return (savedDwellArr as Array<Number>)[idx];
        }
        return mSession.engine.tileDwellMs(idx);
    }

    // 5-degree subdivided arc fill (7 points along outer arc + 7 points along inner arc => <0.10 px sagitta,
    // eliminating straight-chord crescent slivers against circular rings!)
    private function fillGlobeWedge(
        dc as Dc,
        gCx as Number,
        gCy as Number,
        b as Number,
        s as Number,
        rIn as Float,
        rOut as Float,
        col as Number
    ) as Void {
        dc.setColor(col, col);
        var kBase = s * 6;
        if (b == 0) {
            mPie8[0][0] = gCx;
            mPie8[0][1] = gCy;
            for (var step = 0; step <= 6; step++) {
                var k = kBase + step;
                mPie8[step + 1][0] = gCx + Fmt.round(rOut * mAng5Cos[k]);
                mPie8[step + 1][1] = gCy - Fmt.round(rOut * mAng5Sin[k]);
            }
            dc.fillPolygon(mPie8);
            return;
        }
        for (var step2 = 0; step2 <= 6; step2++) {
            var ko = kBase + step2;
            mWedge14[step2][0] = gCx + Fmt.round(rOut * mAng5Cos[ko]);
            mWedge14[step2][1] = gCy - Fmt.round(rOut * mAng5Sin[ko]);

            var ki = kBase + (6 - step2);
            mWedge14[7 + step2][0] = gCx + Fmt.round(rIn * mAng5Cos[ki]);
            mWedge14[7 + step2][1] = gCy - Fmt.round(rIn * mAng5Sin[ki]);
        }
        dc.fillPolygon(mWedge14);
    }

    // --- Active Page 2/4: Hands-Free Hold Clock & HRM 600 Autonomic Stretch Release ---

    private function drawHoldReleasePage(dc as Dc) as Void {
        drawActiveHeader(dc, headerTimerString(), Pal.SUB);

        var eng = mSession.engine;
        var ringCx = CX;
        var ringCy = 200;
        var rOuter = 108;

        dc.setPenWidth(13);
        dc.setColor(Pal.CARD_HI, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(ringCx, ringCy, rOuter);

        if (eng.isHolding()) {
            var holdMs = eng.currentHoldMs();
            var holdSec = eng.currentHoldSeconds();
            var rs = eng.releaseState();
            var rCol = releaseColor(rs);

            var nextGoalSec = MobilityMode.nextHoldMilestoneSec(holdSec, mSession.holdCueIndex());
            var prog = Fmt.clampFloat(holdMs.toFloat() / (nextGoalSec * 1000).toFloat(), 0.0f, 1.0f);
            var sweepDeg = Fmt.round(prog * 360.0f);
            if (sweepDeg >= 360) {
                dc.setColor(rCol, Graphics.COLOR_TRANSPARENT);
                dc.drawCircle(ringCx, ringCy, rOuter);
            } else if (sweepDeg >= 3) {
                var endDeg = 90 - sweepDeg;
                while (endDeg < 0) { endDeg += 360; }
                dc.setColor(rCol, Graphics.COLOR_TRANSPARENT);
                dc.drawArc(ringCx, ringCy, rOuter, Graphics.ARC_CLOCKWISE, 90, endDeg);
            }

            var topTag = "HOLDING";
            if (rs == MobilityEngine.RELEASE_RELEASING) {
                topTag = "RELEASING";
            } else if (rs == MobilityEngine.RELEASE_GUARDING) {
                topTag = "SOFTEN";
            }
            dc.setColor(rCol, Graphics.COLOR_TRANSPARENT);
            dc.drawText(ringCx, ringCy - 36, fSub, topTag, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(ringCx, ringCy + 8, fBig, Fmt.timerMS(holdSec), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            var hrDelta = eng.currentHoldHrDeltaBpm();
            var subTag = (hrDelta != null)
                ? (Fmt.signedIntStr(hrDelta) + " BPM")
                : ("GOAL " + Fmt.timerMS(nextGoalSec));
            dc.setColor((hrDelta != null && (hrDelta as Number) <= -2) ? Pal.ROM_HI : Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(ringCx, ringCy + 52, fMicro, subTag, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            var omega = eng.liveAngularSpeedDeg();
            var flowProg = Fmt.clampFloat(omega.toFloat() / 85.0f, 0.04f, 1.0f);
            var fSweep = Fmt.round(flowProg * 360.0f);
            var fEnd = 90 - fSweep;
            while (fEnd < 0) { fEnd += 360; }
            dc.setColor(Pal.FLOW, Graphics.COLOR_TRANSPARENT);
            if (fSweep >= 358) {
                dc.drawCircle(ringCx, ringCy, rOuter);
            } else {
                dc.drawArc(ringCx, ringCy, rOuter, Graphics.ARC_CLOCKWISE, 90, fEnd);
            }

            dc.setColor(Pal.FLOW, Graphics.COLOR_TRANSPARENT);
            dc.drawText(ringCx, ringCy - 36, fSub, "FLOWING", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            // Pixel-centered "[omega] °/S" on shared baseline
            var numStr = omega.toString();
            var unitStr = "°/S";
            var numW = dc.getTextWidthInPixels(numStr, fBig);
            var unitW = dc.getTextWidthInPixels(unitStr, fSub);
            var startX = ringCx - ((numW + 4 + unitW) / 2);
            dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(startX, ringCy + 8, fBig, numStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(startX + numW + 4, ringCy + 16, fSub, unitStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

            var lastH = eng.lastCompletedHoldSeconds();
            var lastTxt = (lastH != null) ? ("LAST " + Fmt.timerMS(lastH as Number)) : "PAUSE TO CLOCK";
            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(ringCx, ringCy + 52, fMicro, lastTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        var hr = mSession.effectiveHeartRate();
        var hrStr = (hr != null) ? (hr as Number).toString() : "--";
        var hrv = eng.hrvRmssd();
        var hrvStr = (hrv != null) ? (hrv as Number).toString() : "--";
        var trem = eng.holdTremorMg();
        var tremStr = (trem != null) ? ((trem as Number).toString() + "mG") : "--";
        var tremCol = (trem != null && (trem as Number) >= 32) ? Pal.HRM_WARN : Pal.FLOW;

        drawMiniMetric(dc, 134, 344, "HR", hrStr, Pal.HR_WAVE);
        drawMiniMetric(dc, CX, 344, "HRV MS", hrvStr, Pal.ROM_HI);
        drawMiniMetric(dc, 320, 344, "TREMOR", tremStr, tremCol);
    }

    // --- Active Page 3/4: 3D Rotational Plane Balance Bars & Neuromuscular Control ---

    private function drawPlanesAndControlPage(dc as Dc) as Void {
        // Keep persistent workout clock in top-right header pill across ALL 4 active pages!
        drawActiveHeader(dc, headerTimerString(), Pal.SUB);

        var eng = mSession.engine;
        var bal = eng.planarBalancePct();
        var balTxt = (bal != null) ? ("BALANCE " + (bal as Number).toString() + "%") : "BALANCE --";
        var balCol = (bal != null && (bal as Number) >= 70) ? Pal.ROM_HI : Pal.FLOW;

        // 3D Rotation Planes Card: x=63..391 (w=328), y=84..294 (h=210), r=16 -> outer corner 203.0 px < 227 px
        var cX = 63;
        var cY = 84;
        var cW = 328;
        var cH = 210;
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(cX, cY, cW, cH, 16);
        dc.setPenWidth(1);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(cX, cY, cW, cH, 16);

        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cX + 16, cY + 21, fMicro, "3D PLANES", Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(balCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cX + cW - 16 - dc.getTextWidthInPixels(balTxt, fMicro), cY + 21, fMicro, balTxt, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var shares = eng.planeSharePcts();
        var ePct = (shares != null) ? (shares as Array<Number>)[0] : null;
        var wPct = (shares != null) ? (shares as Array<Number>)[1] : null;
        var tPct = (shares != null) ? (shares as Array<Number>)[2] : null;

        drawPlaneRow(dc, cX, cY + 66, cW, "ELEV", ePct, Pal.FLOW);
        drawPlaneRow(dc, cX, cY + 116, cW, "TWIST", wPct, Pal.TWIST);
        drawPlaneRow(dc, cX, cY + 166, cW, "TRANS", tPct, Pal.TRANS);

        var fluid = eng.fluidityScore();
        var fluidStr = (fluid != null) ? (fluid as Number).toString() : "--";
        var holdStr = Fmt.timerMS(eng.holdTotalSeconds());
        var flowStr = Fmt.timerMS(eng.flowTotalSeconds());

        drawMiniMetric(dc, 134, 344, "FLUIDITY", fluidStr, Pal.ROM_HI);
        drawMiniMetric(dc, CX, 344, "HOLD", holdStr, Pal.FLOW);
        drawMiniMetric(dc, 320, 344, "FLOW", flowStr, Pal.INK);
    }

    private function drawPlaneRow(
        dc as Dc,
        cardX as Number,
        cy as Number,
        cardW as Number,
        label as String,
        pct as Number?,
        col as Number
    ) as Void {
        dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cardX + 16, cy, fLbl, label, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var barX = cardX + 86;
        var barW = 168;
        var barH = 18;
        var barY = cy - barH / 2;

        dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
        dc.fillRoundedRectangle(barX, barY, barW, barH, 8);

        if (pct != null && (pct as Number) > 0) {
            var fillW = Fmt.round(((pct as Number).toFloat() / 100.0f) * barW.toFloat());
            if (fillW < 12) { fillW = 12; }
            if (fillW > barW) { fillW = barW; }
            dc.setColor(col, col);
            dc.fillRoundedRectangle(barX, barY, fillW, barH, 8);
        }

        var pctStr = (pct != null) ? ((pct as Number).toString() + "%") : "--";
        dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cardX + cardW - 16 - dc.getTextWidthInPixels(pctStr, fLbl), cy, fLbl, pctStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Active Page 4/4: Full-Session Dual HR & HRV rMSSD Trend + Effort ---

    private function drawCardioHrvTrendPage(dc as Dc) as Void {
        drawActiveHeader(dc, headerTimerString(), Pal.SUB);

        drawDualSeriesCard(dc, 67, 84, 320, 204, true);

        var eng = mSession.engine;
        var avgHr = eng.avgSessionBpm();
        var avgStr = (avgHr != null) ? (avgHr as Number).toString() : "--";
        var kcal = mSession.liveCalories();
        var kcalStr = (kcal != null) ? (kcal as Number).toString() : "--";
        var relStr = eng.releasedHolds().toString();

        drawMiniMetric(dc, 134, 344, "AVG HR", avgStr, Pal.HR_WAVE);
        drawMiniMetric(dc, CX, 344, "KCAL", kcalStr, Pal.TRANS);
        drawMiniMetric(dc, 320, 344, "RELEASED", relStr, Pal.ROM_HI);
    }

    private function drawDualSeriesCard(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        showLiveReadouts as Boolean
    ) as Void {
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(1);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 16);

        var leftHeader = "HR -- BPM";
        var rightHeader = "HRV -- MS";
        if (showLiveReadouts) {
            var liveHr = mSession.effectiveHeartRate();
            var liveHrv = mSession.engine.hrvRmssd();
            leftHeader = (liveHr != null) ? ("HR " + (liveHr as Number).toString() + " BPM") : "HR -- BPM";
            rightHeader = (liveHrv != null) ? ("HRV " + (liveHrv as Number).toString() + " MS") : "HRV -- MS";
        } else {
            var hrMin = mSession.hrSeries.minValue();
            var hrMax = mSession.hrSeries.maxValue();
            var hrvMin = mSession.hrvSeries.minValue();
            var hrvMax = mSession.hrvSeries.maxValue();
            leftHeader = (hrMin != null && hrMax != null)
                ? ("HR " + (hrMin as Number).toString() + "-" + (hrMax as Number).toString())
                : "HR --";
            rightHeader = (hrvMin != null && hrvMax != null)
                ? ("HRV " + (hrvMin as Number).toString() + "-" + (hrvMax as Number).toString() + " MS")
                : "HRV --";
        }

        dc.setColor(Pal.HR_WAVE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + 14, y + 20, fLbl, leftHeader, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.ROM_HI, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + w - 14 - dc.getTextWidthInPixels(rightHeader, fLbl), y + 20, fLbl, rightHeader, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var plotX = x + 16;
        var plotY = y + 44;
        var plotW = w - 32;
        var plotH = h - 62;

        var hasHr = mSession.hrSeries.count() >= 2 && mSession.hrSeries.hasValidData();
        var hasHrv = mSession.hrvSeries.count() >= 2 && mSession.hrvSeries.hasValidData();

        if (!hasHr && !hasHrv) {
            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, y + h / 2 + 10, fSub, "RECORDING TREND...", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }

        if (hasHrv) {
            plotNormalizedBuffer(dc, mSession.hrvSeries, plotX, plotY, plotW, plotH, Pal.ROM_HI, 3);
        }
        if (hasHr) {
            plotNormalizedBuffer(dc, mSession.hrSeries, plotX, plotY, plotW, plotH, Pal.HR_WAVE, 3);
        }
    }

    // Sub-pixel 3-point smoothed polyline with rounded vertex joins (eliminates integer-bucket stair-stepping
    // and thick-segment butt-cap notches while keeping missing data gaps distinct).
    private function plotNormalizedBuffer(
        dc as Dc,
        buf as FullSeriesBuffer,
        plotX as Number,
        plotY as Number,
        plotW as Number,
        plotH as Number,
        col as Number,
        penW as Number
    ) as Void {
        var n = buf.count();
        var minV = buf.minValue();
        var maxV = buf.maxValue();
        if (n < 2 || minV == null || maxV == null) {
            return;
        }
        var lo = (minV as Number).toFloat();
        var hi = (maxV as Number).toFloat();
        if (hi - lo < 8.0f) {
            var mid = (hi + lo) * 0.5f;
            lo = mid - 4.0f;
            hi = mid + 4.0f;
        }
        var span = hi - lo;
        var vals = buf.values();

        dc.setPenWidth(penW);
        dc.setColor(col, col);
        var prevX = -1;
        var prevY = -1;
        var lastX = -1;
        var lastY = -1;

        for (var i = 0; i < n; i++) {
            var v = vals[i];
            var px = plotX + Fmt.round((i.toFloat() / (n - 1).toFloat()) * plotW.toFloat());
            if (v != FullSeriesBuffer.MISSING) {
                var vf = smoothedSeriesSample(vals, n, i);
                var norm = Fmt.clampFloat((vf - lo) / span, 0.0f, 1.0f);
                var py = plotY + plotH - Fmt.round(norm * plotH.toFloat());
                if (prevX >= 0) {
                    dc.drawLine(prevX, prevY, px, py);
                    dc.fillCircle(prevX, prevY, 1);
                }
                prevX = px;
                prevY = py;
                lastX = px;
                lastY = py;
            } else {
                prevX = -1;
            }
        }
        if (lastX >= 0) {
            dc.setColor(Pal.INK, Pal.INK);
            dc.fillCircle(lastX, lastY, 4);
        }
    }

    private function smoothedSeriesSample(vals as Array<Number>, n as Number, idx as Number) as Float {
        var c = vals[idx].toFloat();
        var sum = c * 2.0f;
        var w = 2.0f;
        if (idx > 0 && vals[idx - 1] != FullSeriesBuffer.MISSING) {
            sum += vals[idx - 1].toFloat();
            w += 1.0f;
        }
        if (idx + 1 < n && vals[idx + 1] != FullSeriesBuffer.MISSING) {
            sum += vals[idx + 1].toFloat();
            w += 1.0f;
        }
        return sum / w;
    }

    private function drawMiniMetric(
        dc as Dc,
        cx as Number,
        topY as Number,
        label as String,
        val as String,
        valCol as Number
    ) as Void {
        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, topY, fMicro, label, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(valCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, topY + 34, fVal, val, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawPausedPill(dc as Dc) as Void {
        dc.setColor(Pal.HRM_WARN, Pal.HRM_WARN);
        dc.fillRoundedRectangle(157, 72, 140, 30, 14);
        dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 87, fMicro, "PAUSED", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Post-Session 3-Page Swipable Mobility & Autonomic Release Summary ---

    private function drawSavedSummary(dc as Dc) as Void {
        var pg = mSession.summaryPage();
        for (var i = 0; i < MobilitySession.SUMMARY_PAGE_COUNT; i++) {
            var dx = CX + (i - 1) * 16;
            if (i == pg) {
                dc.setColor(Pal.INK, Pal.INK);
                dc.fillCircle(dx, 18, 4);
            } else {
                dc.setColor(Pal.MUTED, Pal.MUTED);
                dc.fillCircle(dx, 18, 2);
            }
        }

        var sum = mSession.savedSummary();
        if (pg == MobilitySession.SUMMARY_SPHERE) {
            drawSavedSphereScoreboard(dc, sum);
        } else if (pg == MobilitySession.SUMMARY_EFFORT) {
            drawSavedStretchEffort(dc, sum);
        } else {
            drawSavedFitRecap(dc, sum);
        }
    }

    private function sumInt(sum as Dictionary, key as Symbol, fallback as Number) as Number {
        var v = sum[key];
        if (v instanceof Number) {
            return v as Number;
        }
        return fallback;
    }

    private function drawSavedSphereScoreboard(dc as Dc, sum as Dictionary) as Void {
        dc.setColor(Pal.ROM_HI, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 46, fSub, "3D MOBILITY SCORE", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var dwellArr = sum[:tileDwellMs] as Array<Number>?;
        drawRomGlobe(dc, 144, 184, 74, dwellArr, false, 0.0f, 0.0f, 1.0f);

        var romPct = sumInt(sum, :romPct, 0);
        var tiles = sumInt(sum, :unlockedTiles, 0);

        dc.setColor(Pal.ROM_HI, Graphics.COLOR_TRANSPARENT);
        dc.drawText(308, 164, fBig, romPct.toString() + "%", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(308, 216, fLbl, tiles.toString() + " / 72 ZONES", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var ent = sum[:entropyPct] as Number?;
        var pln = sum[:planesPct] as Number?;
        var fl = sum[:fluidity] as Number?;

        var entStr = (ent != null) ? ((ent as Number).toString() + "%") : "--";
        var plnStr = (pln != null) ? ((pln as Number).toString() + "%") : "--";
        var flStr = (fl != null) ? (fl as Number).toString() : "--";

        dc.setColor(Pal.HAIRLINE, Pal.HAIRLINE);
        dc.fillRectangle(78, 290, 298, 1);

        drawMiniMetric(dc, 134, 326, "ENTROPY", entStr, Pal.FLOW);
        drawMiniMetric(dc, CX, 326, "3D PLANES", plnStr, Pal.TWIST);
        drawMiniMetric(dc, 320, 326, "FLUIDITY", flStr, Pal.INK);
    }

    private function drawSavedStretchEffort(dc as Dc, sum as Dictionary) as Void {
        dc.setColor(Pal.FLOW, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 44, fSub, "HOLDS & EFFORT", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        drawDualSeriesCard(dc, 67, 68, 320, 152, false);

        var holdSec = sumInt(sum, :holdSec, 0);
        var flowSec = sumInt(sum, :flowSec, 0);
        var relHolds = sumInt(sum, :releasedHolds, 0);
        var totHolds = sumInt(sum, :completedHolds, 0);
        var kcal = sum[:kcal] as Number?;

        var holdStr = Fmt.timerMS(holdSec);
        var flowStr = Fmt.timerMS(flowSec);
        var relStr = relHolds.toString() + " / " + totHolds.toString();
        var kcalStr = (kcal != null) ? ((kcal as Number).toString() + " KCAL") : "--";

        dc.setColor(Pal.HAIRLINE, Pal.HAIRLINE);
        dc.fillRectangle(CX - 1, 238, 2, 148);

        drawCompactStat(dc, 148, 248, "HOLD TIME", holdStr, Pal.FLOW);
        drawCompactStat(dc, 306, 248, "RELEASED", relStr, Pal.ROM_HI);
        drawCompactStat(dc, 148, 324, "FLOW TIME", flowStr, Pal.INK);
        drawCompactStat(dc, 306, 324, "ENERGY", kcalStr, Pal.TRANS);
    }

    private function drawCompactStat(dc as Dc, cx as Number, topY as Number, lbl as String, val as String, col as Number) as Void {
        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, topY, fMicro, lbl, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, topY + 30, fTitle, val, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawSavedFitRecap(dc as Dc, sum as Dictionary) as Void {
        var mode = sumInt(sum, :mode, MobilityMode.MODE_MOBILITY);
        dc.setColor(Pal.HRM_OK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 46, fSub, MobilityMode.fitBadgeText(mode), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var cX = 71;
        var cY = 74;
        var cW = 312;
        var cH = 204;
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(cX, cY, cW, cH, 18);
        dc.setPenWidth(1);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(cX, cY, cW, cH, 18);

        var durSec = sumInt(sum, :durationSec, 0);
        dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, cY + 54, fBig, Fmt.timerMS(durSec), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, cY + 102, fMicro, "GARMIN CONNECT · .FIT", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var bestH = sumInt(sum, :bestHoldSec, 0);
        var pkHrv = sum[:peakHrv] as Number?;
        var recHrs = sum[:recoveryHrs] as Number?;

        var leftFoot = "BEST HOLD " + Fmt.timerMS(bestH);
        var rightFoot = (pkHrv != null)
            ? ("PEAK HRV " + (pkHrv as Number).toString())
            : ((recHrs != null) ? ("REC " + (recHrs as Number).toString() + "H") : "PEAK HRV --");

        dc.setColor(Pal.HAIRLINE, Pal.HAIRLINE);
        dc.fillRectangle(cX + 20, cY + 132, cW - 40, 1);

        dc.setColor(Pal.FLOW, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cX + 86, cY + 166, fLbl, leftFoot, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.ROM_HI, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cX + cW - 82, cY + 166, fLbl, rightFoot, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // Action button: x=107..347 (w=240), y=304..368 (h=64), r=26 -> outer corner 201.8 px < 227 px
        dc.setColor(Pal.HRM_OK, Pal.HRM_OK);
        dc.fillRoundedRectangle(107, 304, 240, 64, 26);
        dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 336, fTitle, "NEW SESSION", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Color Helpers ---

    private function modeThemeColor(mode as Number) as Number {
        if (mode == MobilityMode.MODE_DEEP_STRETCH) { return Pal.ROM_HI; }
        if (mode == MobilityMode.MODE_YOGA_FLOW) { return Pal.FLOW; }
        if (mode == MobilityMode.MODE_CALISTHENICS) { return Pal.TRANS; }
        return Pal.ROM_HI;
    }

    private function releaseColor(rs as Number) as Number {
        if (rs == MobilityEngine.RELEASE_RELEASING) { return Pal.ROM_HI; }
        if (rs == MobilityEngine.RELEASE_GUARDING) { return Pal.HRM_WARN; }
        return Pal.FLOW;
    }
}
