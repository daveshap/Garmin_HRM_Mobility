import Toybox.Lang;
import Toybox.Math;

// Zero-Guesswork 6-Axis IMU + HRM 600 1-ms R-R Neuro-Mechanical Mobility Engine.
//
// Computes strictly from real FR965 25 Hz 3-axis Accelerometer + 3-axis Gyroscope and HRM 600 R-R intervals:
//   1. Steel-Proof 6-Axis Complementary Gravity Vector `g_hat = (gx, gy, gz)` on S^2 (zero magnetometer warp).
//   2. Archimedes Equal-Area 72-Zone Geodesic Sphere (`6` gz elevation bands x `12` azimuth wedges, exact
//      pi/18 steradians each) with `600 ms` controlled-dwell unlock gate (`<= 95 deg/s`) blocking arm-flail noise.
//   3. Shannon Spatial Dwell Entropy (`0..100%`) across the 72 spherical zones.
//   4. Orthonormal 3D Rotational Plane Decomposition (`ELEV %` Sagittal/Frontal Arc, `TWIST %` Forearm Axial
//      Internal/External Rotation, `TRANS %` World-Vertical Transverse Sweep) + 3-Plane Isotropy (`0..100%`).
//   5. Articular Fluidity (`0..100`, normalized angular jerk roughness during `8..85 deg/s` controlled flow)
//      and End-Range Postural Tremor (`mG` RMS in `2.5..12.5 Hz` high-pass band during stationary holds).
//   6. Hands-Free Auto-Hold Timer (`>= 2.5s` stillness with `240 ms` micro-twitch grace) + 3-Layer Split-Beat
//      ECG R-R DSP verifying Parasympathetic Stretch Release (`RELEASING` vs `STEADY` vs `GUARDING`).
class MobilityEngine {
    public static const SPHERE_BANDS = 6;
    public static const SPHERE_SECTORS = 12;
    public static const SPHERE_TILES = 72;         // 6 * 12 exact equal-area zones on S^2
    public static const TILE_UNLOCK_MS = 600;      // >= 0.60s controlled dwell to unlock a ROM zone

    public static const REGIME_HOLD = 0;           // < 7.5 deg/s settled posture / isometric stretch
    public static const REGIME_FLOW = 1;           // 7.5 .. 85 deg/s controlled articular glide / slow eccentric
    public static const REGIME_TRANSITION = 2;     // > 85 deg/s brisk transition / walking between stations

    public static const RELEASE_NONE = 0;          // Not currently in an active hold
    public static const RELEASE_SETTLING = 1;      // First 10s of hold (establishing baseline)
    public static const RELEASE_STEADY = 2;        // Calm low-tremor steady hold
    public static const RELEASE_RELEASING = 3;     // Parasympathetic HR drop / R-R lengthening detected!
    public static const RELEASE_GUARDING = 4;      // Sympathetic HR climb or high postural tremor (>= 32 mG)

    public static const HOLD_ONSET_MS = 2500;      // 2.5s stillness latches active hold timer
    public static const HOLD_MIN_COUNTED_MS = 12000;
    public static const HOLD_TWITCH_GRACE_MS = 240;

    public static const RR_MIN_MS = 270;
    public static const RR_MAX_MS = 2200;
    public static const RMSSD_WINDOW = 48;
    public static const RMSSD_MIN_PAIRS = 6;
    public static const RR_STALE_MS = 10000;

    private static const DEG_TO_RAD = 0.0174532925f;
    private static const RAD_TO_DEG = 57.2957795f;
    private static const LN_72 = 4.2766661f;
    private static const LN_3 = 1.0986123f;

    // 6-axis body-frame unit gravity vector g_hat in S^2
    private var mHasGravity as Boolean = false;
    private var mGx as Float = 0.0f;
    private var mGy as Float = 0.0f;
    private var mGz as Float = 1.0f;
    private var mCurrentTile as Number = 0;
    private var mLiveOmegaDeg as Float = 0.0f;

    // 72 equal-area sphere dwell accumulators (milliseconds of controlled dwell)
    private var mTileDwellMs as Array<Number>;
    private var mUnlockedTiles as Number = 0;
    private var mTotalControlledMs as Number = 0;
    private var mCachedEntropyPct as Number? = null;

    // 3D orthonormal rotational plane energy accumulators (deg^2 / s)
    private var mEnergyElev as Float = 0.0f;
    private var mEnergyTwist as Float = 0.0f;
    private var mEnergyTrans as Float = 0.0f;
    private var mFlowSamplesMs as Number = 0;

    // Articular fluidity (angular jerk roughness during controlled flow)
    private var mHasPrevGyro as Boolean = false;
    private var mPrevWx as Float = 0.0f;
    private var mPrevWy as Float = 0.0f;
    private var mPrevWz as Float = 0.0f;
    private var mSmoothRoughness as Float? = null;
    private var mFluidityScore as Number? = null;
    private var mFluiditySum as Float = 0.0f;
    private var mFluidityTicks as Number = 0;

    // 2.5-12.5 Hz high-pass postural tremor filter (milli-g RMS during holds)
    private var mAccelLpMg as Float? = null;
    private var mTremorSqEma as Float = 0.0f;
    private var mHoldTremorMg as Number? = null;
    private var mTremorSum as Float = 0.0f;
    private var mTremorTicks as Number = 0;

    // Time-under-mobility regime durations (ms) & hands-free hold state machine
    private var mRegime as Number = REGIME_FLOW;
    private var mHoldTotalMs as Number = 0;
    private var mFlowTotalMs as Number = 0;
    private var mTransitionTotalMs as Number = 0;

    private var mStillAccumMs as Number = 0;
    private var mTwitchElapsedMs as Number = 0;
    private var mInActiveHold as Boolean = false;
    private var mLastFiredHoldCueSec as Number = 0;
    private var mPendingMilestoneSec as Number = 0;
    private var mLastCompletedHoldSec as Number? = null;
    private var mBestHoldSec as Number = 0;
    private var mCompletedHolds as Number = 0;
    private var mReleasedHolds as Number = 0;
    private var mReleasedHoldMs as Number = 0;

    // Intra-hold neuro-mechanical autonomic release baseline (multi-breath cycle filtered so single RSA exhales never false-trigger)
    private var mHoldStartBpm as Float? = null;
    private var mHoldStartBpmSum as Float = 0.0f;
    private var mHoldStartBpmCount as Number = 0;
    private var mHoldSlowBpm as Float? = null;
    private var mHoldStartRmssd as Number? = null;
    private var mHoldMinBpm as Float? = null;
    private var mHoldPeakRmssd as Number? = null;
    private var mHoldAchievedRelease as Boolean = false;
    private var mReleaseState as Number = RELEASE_NONE;

    // 3-layer Anti-Harmonic Split-Beat + Asymmetric Filter + 3-Beat Median ECG R-R DSP
    private var mRecentRr as Array<Number>;
    private var mSortTmp as Array<Number>;
    private var mRecentCount as Number = 0;
    private var mRecentHead as Number = 0;
    private var mPrevValidRr as Number? = null;
    private var mConsecutiveRejects as Number = 0;
    private var mLastRejectedRr as Number? = null;
    private var mPendingShortRr as Number? = null;
    private var mPendingShortAtMs as Number? = null;
    private var mConsecutiveRecombines as Number = 0;
    private var mMed3Rr as Array<Number>;
    private var mMed3Count as Number = 0;
    private var mMed3Head as Number = 0;
    private var mLastRrAtMs as Number? = null;

    private var mDiffSqRing as Array<Float>;
    private var mDiffCount as Number = 0;
    private var mDiffHead as Number = 0;
    private var mLiveRmssd as Number? = null;
    private var mPeakRmssd as Number = 0;

    private var mInstBpm as Float? = null;
    private var mDisplayBpm as Float? = null;
    private var mBpmSum as Float = 0.0f;
    private var mBpmCount as Number = 0;
    private var mMaxBpm as Number = 0;

    public function initialize() {
        mTileDwellMs = new Array<Number>[SPHERE_TILES];
        mRecentRr = new Array<Number>[5];
        mSortTmp = new Array<Number>[5];
        mMed3Rr = new Array<Number>[3];
        mDiffSqRing = new Array<Float>[RMSSD_WINDOW];
        reset();
    }

    public function reset() as Void {
        for (var i = 0; i < SPHERE_TILES; i++) {
            mTileDwellMs[i] = 0;
        }
        for (var r = 0; r < 5; r++) {
            mRecentRr[r] = 0;
            mSortTmp[r] = 0;
        }
        for (var m = 0; m < 3; m++) {
            mMed3Rr[m] = 0;
        }
        for (var d = 0; d < RMSSD_WINDOW; d++) {
            mDiffSqRing[d] = 0.0f;
        }

        mHasGravity = false;
        mGx = 0.0f;
        mGy = 0.0f;
        mGz = 1.0f;
        mCurrentTile = 0;
        mLiveOmegaDeg = 0.0f;

        mUnlockedTiles = 0;
        mTotalControlledMs = 0;
        mCachedEntropyPct = null;

        mEnergyElev = 0.0f;
        mEnergyTwist = 0.0f;
        mEnergyTrans = 0.0f;
        mFlowSamplesMs = 0;

        mHasPrevGyro = false;
        mPrevWx = 0.0f;
        mPrevWy = 0.0f;
        mPrevWz = 0.0f;
        mSmoothRoughness = null;
        mFluidityScore = null;
        mFluiditySum = 0.0f;
        mFluidityTicks = 0;

        mAccelLpMg = null;
        mTremorSqEma = 0.0f;
        mHoldTremorMg = null;
        mTremorSum = 0.0f;
        mTremorTicks = 0;

        mRegime = REGIME_FLOW;
        mHoldTotalMs = 0;
        mFlowTotalMs = 0;
        mTransitionTotalMs = 0;

        mStillAccumMs = 0;
        mTwitchElapsedMs = 0;
        mInActiveHold = false;
        mLastFiredHoldCueSec = 0;
        mPendingMilestoneSec = 0;
        mLastCompletedHoldSec = null;
        mBestHoldSec = 0;
        mCompletedHolds = 0;
        mReleasedHolds = 0;
        mReleasedHoldMs = 0;

        mHoldStartBpm = null;
        mHoldStartBpmSum = 0.0f;
        mHoldStartBpmCount = 0;
        mHoldSlowBpm = null;
        mHoldStartRmssd = null;
        mHoldMinBpm = null;
        mHoldPeakRmssd = null;
        mHoldAchievedRelease = false;
        mReleaseState = RELEASE_NONE;

        mRecentCount = 0;
        mRecentHead = 0;
        mPrevValidRr = null;
        mConsecutiveRejects = 0;
        mLastRejectedRr = null;
        mPendingShortRr = null;
        mPendingShortAtMs = null;
        mConsecutiveRecombines = 0;
        mMed3Count = 0;
        mMed3Head = 0;
        mLastRrAtMs = null;

        mDiffCount = 0;
        mDiffHead = 0;
        mLiveRmssd = null;
        mPeakRmssd = 0;

        mInstBpm = null;
        mDisplayBpm = null;
        mBpmSum = 0.0f;
        mBpmCount = 0;
        mMaxBpm = 0;
    }

    // Maps any unit vector (gx, gy, gz) on S^2 to its exact equal-area Archimedes tile [0..71].
    //   - Band b in [0..5]: uniform slices of gz in [+1.0 .. -1.0] (center face-up -> outer inverted rim)
    //   - Sector s in [0..11]: uniform 30-deg azimuth slices of atan2(gy, gx)
    public static function sphereTileForVector(gx as Float, gy as Float, gz as Float) as Number {
        var clampedZ = Fmt.clampFloat(gz, -1.0f, 1.0f);
        var band = ((1.0f - clampedZ) * 3.0f).toNumber();
        if (band < 0) { band = 0; }
        if (band >= SPHERE_BANDS) { band = SPHERE_BANDS - 1; }

        var deg = Math.atan2(gy, gx).toFloat() * RAD_TO_DEG;
        if (deg < 0.0f) {
            deg += 360.0f;
        }
        var sector = (deg / 30.0f).toNumber();
        if (sector < 0) { sector = 0; }
        if (sector >= SPHERE_SECTORS) { sector = SPHERE_SECTORS - 1; }

        return band * SPHERE_SECTORS + sector;
    }

    // Ingests synchronized 1-second batches (~25 Hz) of triaxial accelerometer (milli-g) and optional
    // triaxial gyroscope (deg/s) samples from FR965 `Sensor.registerSensorDataListener`.
    public function onImuBatch(
        axArr as Array<Number>,
        ayArr as Array<Number>,
        azArr as Array<Number>,
        gxArr as Array<Float>?,
        gyArr as Array<Float>?,
        gzArr as Array<Float>?,
        cueSchedule as Number
    ) as Void {
        var n = axArr.size();
        if (n <= 0 || ayArr.size() < n || azArr.size() < n) {
            return;
        }

        var dtSec = 1.0f / n.toFloat();
        var dtMs = Fmt.round(1000.0f / n.toFloat());
        if (dtMs < 10) { dtMs = 10; }

        var gLen = 0;
        if (gxArr != null && gyArr != null && gzArr != null) {
            var lx = (gxArr as Array<Float>).size();
            var ly = (gyArr as Array<Float>).size();
            var lz = (gzArr as Array<Float>).size();
            gLen = lx;
            if (ly < gLen) { gLen = ly; }
            if (lz < gLen) { gLen = lz; }
        }
        var hasGyro = (gLen > 0);

        for (var i = 0; i < n; i++) {
            var wx = 0.0f;
            var wy = 0.0f;
            var wz = 0.0f;
            if (hasGyro) {
                var gi = (i * gLen) / n;
                if (gi >= gLen) { gi = gLen - 1; }
                wx = (gxArr as Array<Float>)[gi];
                wy = (gyArr as Array<Float>)[gi];
                wz = (gzArr as Array<Float>)[gi];
            }
            processSingleImuSample(
                axArr[i].toFloat(),
                ayArr[i].toFloat(),
                azArr[i].toFloat(),
                hasGyro,
                wx,
                wy,
                wz,
                dtSec,
                dtMs,
                cueSchedule
            );
        }
    }

    private function processSingleImuSample(
        axMg as Float,
        ayMg as Float,
        azMg as Float,
        hasGyro as Boolean,
        wxIn as Float,
        wyIn as Float,
        wzIn as Float,
        dtSec as Float,
        dtMs as Number,
        cueSchedule as Number
    ) as Void {
        var aMagMg = Math.sqrt(axMg * axMg + ayMg * ayMg + azMg * azMg).toFloat();
        var aMagG = aMagMg / 1000.0f;

        if (mAccelLpMg == null) {
            mAccelLpMg = aMagMg;
        } else {
            mAccelLpMg = 0.62f * (mAccelLpMg as Float) + 0.38f * aMagMg;
        }
        var hpMg = aMagMg - (mAccelLpMg as Float);

        var ux = 0.0f;
        var uy = 0.0f;
        var uz = 1.0f;
        if (aMagMg > 50.0f) {
            ux = axMg / aMagMg;
            uy = ayMg / aMagMg;
            uz = azMg / aMagMg;
        }
        if (!mHasGravity) {
            mGx = ux;
            mGy = uy;
            mGz = uz;
            mHasGravity = true;
        }

        var wxDeg = wxIn;
        var wyDeg = wyIn;
        var wzDeg = wzIn;
        if (hasGyro) {
            var rawW = Math.sqrt(wxDeg * wxDeg + wyDeg * wyDeg + wzDeg * wzDeg).toFloat();
            updateGravityWithGyro(ux, uy, uz, aMagG, wxDeg, wyDeg, wzDeg, rawW, dtSec);
        } else {
            var prevGx = mGx;
            var prevGy = mGy;
            var prevGz = mGz;
            updateGravityAccelOnly(ux, uy, uz, aMagG);
            wxDeg = ((prevGy * mGz - prevGz * mGy) * RAD_TO_DEG) / dtSec;
            wyDeg = ((prevGz * mGx - prevGx * mGz) * RAD_TO_DEG) / dtSec;
            wzDeg = ((prevGx * mGy - prevGy * mGx) * RAD_TO_DEG) / dtSec;
        }

        var omegaSq = wxDeg * wxDeg + wyDeg * wyDeg + wzDeg * wzDeg;
        var omegaDeg = Math.sqrt(omegaSq).toFloat();
        mLiveOmegaDeg = 0.35f * omegaDeg + 0.65f * mLiveOmegaDeg;
        mCurrentTile = sphereTileForVector(mGx, mGy, mGz);

        var gErr = (aMagG - 1.0f).abs();
        if (omegaDeg <= 95.0f && gErr <= 0.35f) {
            var prevDwell = mTileDwellMs[mCurrentTile];
            var nextDwell = prevDwell + dtMs;
            mTileDwellMs[mCurrentTile] = nextDwell;
            if (prevDwell < TILE_UNLOCK_MS && nextDwell >= TILE_UNLOCK_MS) {
                mUnlockedTiles += 1;
            }
            mTotalControlledMs += dtMs;
        }

        if (omegaDeg >= 6.0f && omegaDeg <= 140.0f) {
            accumulatePlaneAndFluiditySample(wxDeg, wyDeg, wzDeg, omegaSq, omegaDeg, dtSec, dtMs);
        }
        mPrevWx = wxDeg;
        mPrevWy = wyDeg;
        mPrevWz = wzDeg;
        mHasPrevGyro = true;

        updateHoldAndRegimeSample(omegaDeg, gErr, hpMg, dtMs, cueSchedule);
    }

    private function updateGravityWithGyro(
        ux as Float,
        uy as Float,
        uz as Float,
        aMagG as Float,
        wxDeg as Float,
        wyDeg as Float,
        wzDeg as Float,
        rawOmegaDeg as Float,
        dtSec as Float
    ) as Void {
        var wxRad = wxDeg * DEG_TO_RAD;
        var wyRad = wyDeg * DEG_TO_RAD;
        var wzRad = wzDeg * DEG_TO_RAD;
        var cx = wyRad * mGz - wzRad * mGy;
        var cy = wzRad * mGx - wxRad * mGz;
        var cz = wxRad * mGy - wyRad * mGx;

        var px = mGx - cx * dtSec;
        var py = mGy - cy * dtSec;
        var pz = mGz - cz * dtSec;
        var pNorm = Math.sqrt(px * px + py * py + pz * pz).toFloat();
        if (pNorm > 0.001f) {
            px /= pNorm;
            py /= pNorm;
            pz /= pNorm;
        }

        var alpha = 0.0f;
        var gErr = (aMagG - 1.0f).abs();
        if (gErr <= 0.12f && rawOmegaDeg < 4.5f) {
            alpha = 0.36f;
        } else if (gErr <= 0.18f) {
            alpha = 0.14f;
        } else if (gErr <= 0.40f) {
            alpha = 0.03f;
        }
        blendGravityGreatCircleSafe(px, py, pz, ux, uy, uz, alpha);
    }

    private function updateGravityAccelOnly(ux as Float, uy as Float, uz as Float, aMagG as Float) as Void {
        if ((aMagG - 1.0f).abs() <= 0.30f) {
            blendGravityGreatCircleSafe(mGx, mGy, mGz, ux, uy, uz, 0.32f);
        }
    }

    // Blends predicted gravity (px,py,pz) toward measured 1g direction (ux,uy,uz) on S^2, breaking
    // antipodal collinearity (dot < -0.75) with an orthogonal tangent nudge so 180-deg flips never stall.
    private function blendGravityGreatCircleSafe(
        px as Float,
        py as Float,
        pz as Float,
        ux as Float,
        uy as Float,
        uz as Float,
        alpha as Float
    ) as Void {
        if (alpha <= 0.0f) {
            mGx = px;
            mGy = py;
            mGz = pz;
            return;
        }
        var fx = (1.0f - alpha) * px + alpha * ux;
        var fy = (1.0f - alpha) * py + alpha * uy;
        var fz = (1.0f - alpha) * pz + alpha * uz;
        var dot = px * ux + py * uy + pz * uz;
        if (dot < -0.75f) {
            // Orthogonal vector to u guarantees great-circle escape from antipodal fixed point
            if (uz.abs() < 0.9f) {
                fx -= 0.28f * uy;
                fy += 0.28f * ux;
            } else {
                fx += 0.28f * uz;
                fz -= 0.28f * ux;
            }
        }
        var fNorm = Math.sqrt(fx * fx + fy * fy + fz * fz).toFloat();
        if (fNorm > 0.001f) {
            mGx = fx / fNorm;
            mGy = fy / fNorm;
            mGz = fz / fNorm;
        }
    }

    private function accumulatePlaneAndFluiditySample(
        wxDeg as Float,
        wyDeg as Float,
        wzDeg as Float,
        omegaSq as Float,
        omegaDeg as Float,
        dtSec as Float,
        dtMs as Number
    ) as Void {
        var wTrans = wxDeg * mGx + wyDeg * mGy + wzDeg * mGz;
        var tx = 1.0f - mGx * mGx;
        var ty = -mGx * mGy;
        var tz = -mGx * mGz;
        var tLen = Math.sqrt(tx * tx + ty * ty + tz * tz).toFloat();
        var wTwist = 0.0f;
        var wElev = 0.0f;
        if (tLen > 0.14f) {
            wTwist = (wxDeg * tx + wyDeg * ty + wzDeg * tz) / tLen;
            var remSq = omegaSq - wTrans * wTrans - wTwist * wTwist;
            wElev = (remSq > 0.0f) ? Math.sqrt(remSq).toFloat() : 0.0f;
        } else {
            wTwist = wxDeg;
            wElev = Math.sqrt(wyDeg * wyDeg + wzDeg * wzDeg).toFloat();
            wTrans = 0.0f;
        }

        mEnergyElev += (wElev * wElev) * dtSec;
        mEnergyTwist += (wTwist * wTwist) * dtSec;
        mEnergyTrans += (wTrans * wTrans) * dtSec;
        mFlowSamplesMs += dtMs;

        if (omegaDeg >= 8.0f && omegaDeg <= 85.0f && mHasPrevGyro) {
            var dwx = wxDeg - mPrevWx;
            var dwy = wyDeg - mPrevWy;
            var dwz = wzDeg - mPrevWz;
            var alphaDegS2 = Math.sqrt(dwx * dwx + dwy * dwy + dwz * dwz).toFloat() / dtSec;
            var roughness = alphaDegS2 / (omegaDeg + 12.0f);
            if (mSmoothRoughness == null) {
                mSmoothRoughness = roughness;
            } else {
                mSmoothRoughness = 0.08f * roughness + 0.92f * (mSmoothRoughness as Float);
            }
            if (mFlowSamplesMs >= 2000) {
                var rawScore = 100.0f * Math.pow(2.7182818f, -0.085f * (mSmoothRoughness as Float)).toFloat();
                mFluidityScore = Fmt.clampInt(Fmt.round(rawScore), 0, 100);
            }
        }
    }

    private function updateHoldAndRegimeSample(
        omegaDeg as Float,
        gErr as Float,
        hpMg as Float,
        dtMs as Number,
        cueSchedule as Number
    ) as Void {
        if (omegaDeg < 7.5f && gErr < 0.14f) {
            mTwitchElapsedMs = 0;
            var prevStillSec = (mStillAccumMs / 1000).toNumber();
            mStillAccumMs += dtMs;
            var curStillSec = (mStillAccumMs / 1000).toNumber();

            mTremorSqEma = 0.88f * mTremorSqEma + 0.12f * (hpMg * hpMg);
            if (mStillAccumMs >= HOLD_ONSET_MS) {
                mInActiveHold = true;
                mRegime = REGIME_HOLD;
                mHoldTotalMs += dtMs;
                mHoldTremorMg = Fmt.round(Math.sqrt(mTremorSqEma).toFloat());
                updateIntraHoldReleaseState();

                if (curStillSec > prevStillSec
                    && curStillSec != mLastFiredHoldCueSec
                    && MobilityMode.isHoldMilestoneSecond(curStillSec, cueSchedule)) {
                    mLastFiredHoldCueSec = curStillSec;
                    mPendingMilestoneSec = curStillSec;
                }
            } else {
                mFlowTotalMs += dtMs;
            }
            return;
        }

        if (mInActiveHold && omegaDeg < 14.0f && gErr < 0.22f && mTwitchElapsedMs < HOLD_TWITCH_GRACE_MS) {
            mTwitchElapsedMs += dtMs;
            mStillAccumMs += dtMs;
            mHoldTotalMs += dtMs;
            return;
        }

        if (mInActiveHold) {
            finalizeCompletedHold();
        }
        mStillAccumMs = 0;
        mTwitchElapsedMs = 0;
        mInActiveHold = false;
        mLastFiredHoldCueSec = 0;
        mReleaseState = RELEASE_NONE;

        if (omegaDeg <= 85.0f) {
            mRegime = REGIME_FLOW;
            mFlowTotalMs += dtMs;
        } else {
            mRegime = REGIME_TRANSITION;
            mTransitionTotalMs += dtMs;
        }
    }

    // Ingests raw 1-ms beat-to-beat R-R intervals from HRM 600 using our 3-layer Split-Beat + Asymmetric Filter DSP.
    public function onRrIntervals(intervalsMs as Array<Number>, nowMs as Number) as Void {
        if (intervalsMs.size() == 0) {
            return;
        }
        if (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) > 4500) {
            mPrevValidRr = null;
            mRecentCount = 0;
            mRecentHead = 0;
            mConsecutiveRejects = 0;
            mLastRejectedRr = null;
            mPendingShortRr = null;
            mPendingShortAtMs = null;
            mConsecutiveRecombines = 0;
            mMed3Count = 0;
            mMed3Head = 0;
        }

        var addedDiff = false;

        for (var i = 0; i < intervalsMs.size(); i++) {
            var rr = intervalsMs[i];
            if (rr < 140 || rr > RR_MAX_MS) {
                mPendingShortRr = null;
                mPendingShortAtMs = null;
                continue;
            }

            // Layer 1: Anti-Harmonic Split-Beat Recombiner (>= 3-beat anchor + < 2 consecutive recombines)
            var anchor = (mRecentCount >= 3) ? medianOfRecentRr() : 0;
            var hasAnchor = (anchor > 0);
            var streamLive = (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) <= 3500);
            var canRecombine = (rr < RR_MIN_MS) || (mConsecutiveRecombines < 3);
            if (mPendingShortRr != null) {
                if (!hasAnchor || mPendingShortAtMs == null || Fmt.elapsedMs(nowMs, mPendingShortAtMs) > 1600) {
                    mPendingShortRr = null;
                    mPendingShortAtMs = null;
                } else {
                    var wasSubMin = ((mPendingShortRr as Number) < RR_MIN_MS);
                    var sumRr = (mPendingShortRr as Number) + rr;
                    var ancF = anchor.toFloat();
                    if (sumRr.toFloat() < ancF * 0.74f) {
                        mPendingShortRr = sumRr;
                        mPendingShortAtMs = nowMs;
                        continue;
                    }
                    mPendingShortRr = null;
                    mPendingShortAtMs = null;
                    if (sumRr.toFloat() >= ancF * 0.74f && sumRr.toFloat() <= ancF * 1.34f && (wasSubMin || mConsecutiveRecombines < 3)) {
                        rr = sumRr;
                        if (!wasSubMin) {
                            mConsecutiveRecombines += 1;
                        }
                    } else if (rr < RR_MIN_MS) {
                        continue;
                    }
                }
            } else if (streamLive && hasAnchor && canRecombine && rr.toFloat() < anchor.toFloat() * 0.74f) {
                mPendingShortRr = rr;
                mPendingShortAtMs = nowMs;
                continue;
            } else {
                mConsecutiveRecombines = 0;
            }

            if (rr < RR_MIN_MS || rr > RR_MAX_MS) {
                continue;
            }

            // Layer 2: Asymmetric physiological step/median filter + 4-beat consistent re-anchor
            if (!passesMedianArtifactFilter(rr)) {
                if (mLastRejectedRr != null) {
                    var lastRejF = (mLastRejectedRr as Number).toFloat();
                    var rejDiff = (rr - (mLastRejectedRr as Number)).abs().toFloat();
                    if ((rejDiff / lastRejF) <= 0.15f) {
                        mConsecutiveRejects += 1;
                    } else {
                        mConsecutiveRejects = 1;
                    }
                } else {
                    mConsecutiveRejects = 1;
                }
                mLastRejectedRr = rr;
                if (mConsecutiveRejects < 4) {
                    continue;
                }
                mRecentCount = 0;
                mRecentHead = 0;
                mMed3Count = 0;
                mMed3Head = 0;
                mPrevValidRr = null;
                mDisplayBpm = null;
                mConsecutiveRecombines = 0;
            }
            mConsecutiveRejects = 0;
            mLastRejectedRr = null;

            pushRecentRr(rr);
            var med3Rr = pushAndGetMedian3Rr(rr);
            mLastRrAtMs = nowMs;

            var bpm = 60000.0f / rr.toFloat();
            var med3Bpm = 60000.0f / med3Rr.toFloat();
            mInstBpm = bpm;

            // Layer 3: 3-beat median + ~2.5s rolling display BPM + multi-breath (~8-beat) intra-hold release BPM
            if (mDisplayBpm == null) {
                mDisplayBpm = med3Bpm;
            } else {
                mDisplayBpm = 0.38f * med3Bpm + 0.62f * (mDisplayBpm as Float);
            }
            if (mInActiveHold) {
                if (mHoldSlowBpm == null) {
                    mHoldSlowBpm = med3Bpm;
                } else {
                    mHoldSlowBpm = 0.20f * med3Bpm + 0.80f * (mHoldSlowBpm as Float);
                }
                if (mStillAccumMs <= 6500) {
                    mHoldStartBpmSum += med3Bpm;
                    mHoldStartBpmCount += 1;
                    mHoldStartBpm = mHoldStartBpmSum / mHoldStartBpmCount.toFloat();
                }
            }
            var roundedDisp = Fmt.round(mDisplayBpm as Float);
            if (roundedDisp > mMaxBpm) { mMaxBpm = roundedDisp; }
            mBpmSum += med3Bpm;
            mBpmCount += 1;

            if (mPrevValidRr != null) {
                var prev = mPrevValidRr as Number;
                var delta = (rr - prev).toFloat();
                var ratio = (delta < 0.0f ? -delta : delta) / prev.toFloat();
                if (ratio <= 0.42f) {
                    mDiffSqRing[mDiffHead] = delta * delta;
                    mDiffHead = (mDiffHead + 1) % RMSSD_WINDOW;
                    if (mDiffCount < RMSSD_WINDOW) {
                        mDiffCount += 1;
                    }
                    addedDiff = true;
                }
            }
            mPrevValidRr = rr;
        }

        if (addedDiff) {
            recomputeRmssd();
        }
        if (mInActiveHold) {
            updateIntraHoldReleaseState();
        }
    }

    // Called once per active second to recompute Shannon entropy, accumulate session averages, and expire stale R-R.
    public function onActiveSecondTick(nowMs as Number) as Void {
        if (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) > RR_STALE_MS) {
            mLiveRmssd = null;
            mInstBpm = null;
            mDisplayBpm = null;
        }

        recomputeSpatialEntropy();

        if (mFluidityScore != null && mRegime == REGIME_FLOW) {
            mFluiditySum += (mFluidityScore as Number).toFloat();
            mFluidityTicks += 1;
        }
        if (mHoldTremorMg != null && mInActiveHold) {
            mTremorSum += (mHoldTremorMg as Number).toFloat();
            mTremorTicks += 1;
        }
    }

    // Flushes an in-progress hold when the user pauses or saves the session mid-stretch.
    public function flushActiveHoldOnStop() as Void {
        if (mInActiveHold) {
            finalizeCompletedHold();
            mInActiveHold = false;
            mStillAccumMs = 0;
            mReleaseState = RELEASE_NONE;
        }
    }

    public function consumePendingHoldMilestoneSec() as Number {
        var sec = mPendingMilestoneSec;
        mPendingMilestoneSec = 0;
        return sec;
    }

    private function updateIntraHoldReleaseState() as Void {
        if (!mInActiveHold) {
            mReleaseState = RELEASE_NONE;
            return;
        }

        if (mHoldStartBpm == null && mDisplayBpm != null && mStillAccumMs <= 8000) {
            mHoldStartBpm = mDisplayBpm;
            mHoldSlowBpm = mDisplayBpm;
            mHoldMinBpm = mDisplayBpm;
        }
        if (mHoldStartRmssd == null && mLiveRmssd != null && mStillAccumMs <= 10000) {
            mHoldStartRmssd = mLiveRmssd;
            mHoldPeakRmssd = mLiveRmssd;
        }

        var evalBpm = (mHoldSlowBpm != null) ? mHoldSlowBpm : mDisplayBpm;
        if (evalBpm != null) {
            if (mHoldMinBpm == null || (evalBpm as Float) < (mHoldMinBpm as Float)) {
                mHoldMinBpm = evalBpm;
            }
        }
        if (mLiveRmssd != null) {
            if (mHoldPeakRmssd == null || (mLiveRmssd as Number) > (mHoldPeakRmssd as Number)) {
                mHoldPeakRmssd = mLiveRmssd;
            }
        }

        // Require >= 10s (spanning >1 complete respiratory cycle) before scoring autonomic release vs guarding
        if (mStillAccumMs < 10000) {
            mReleaseState = RELEASE_SETTLING;
            return;
        }

        var highTremor = (mHoldTremorMg != null && (mHoldTremorMg as Number) >= 32);
        if (mHoldStartBpm != null && evalBpm != null) {
            var hrDelta = (evalBpm as Float) - (mHoldStartBpm as Float);
            var rmssdGain = (mHoldStartRmssd != null && mLiveRmssd != null)
                ? ((mLiveRmssd as Number) - (mHoldStartRmssd as Number))
                : 0;

            if (hrDelta >= 4.0f || highTremor) {
                mReleaseState = RELEASE_GUARDING;
                return;
            }
            // Multi-breath cycle-smoothed HR drop <= -3.0 BPM (or sustained +6 ms rMSSD gain without HR climb)
            if (hrDelta <= -3.0f || (rmssdGain >= 6 && hrDelta <= 0.5f && !highTremor)) {
                mReleaseState = RELEASE_RELEASING;
                if (mStillAccumMs >= HOLD_MIN_COUNTED_MS) {
                    mHoldAchievedRelease = true;
                }
                return;
            }
            // Already-calm low-HR parasympathetic hold with rock-steady low tremor (<= 16 mG) after >= 18s
            if (!highTremor && hrDelta <= -1.0f && mStillAccumMs >= 18000
                && (mHoldTremorMg == null || (mHoldTremorMg as Number) <= 16)) {
                mHoldAchievedRelease = true;
            }
        } else if (highTremor) {
            mReleaseState = RELEASE_GUARDING;
            return;
        }

        mReleaseState = mHoldAchievedRelease ? RELEASE_RELEASING : RELEASE_STEADY;
    }

    private function finalizeCompletedHold() as Void {
        var sec = (mStillAccumMs / 1000).toNumber();
        if (sec >= 5) {
            mLastCompletedHoldSec = sec;
        }
        if (mStillAccumMs >= HOLD_MIN_COUNTED_MS) {
            mCompletedHolds += 1;
            if (sec > mBestHoldSec) {
                mBestHoldSec = sec;
            }
            if (mHoldAchievedRelease) {
                mReleasedHolds += 1;
                mReleasedHoldMs += mStillAccumMs;
            }
        }
        mHoldStartBpm = null;
        mHoldStartBpmSum = 0.0f;
        mHoldStartBpmCount = 0;
        mHoldSlowBpm = null;
        mHoldStartRmssd = null;
        mHoldMinBpm = null;
        mHoldPeakRmssd = null;
        mHoldAchievedRelease = false;
    }

    private function recomputeSpatialEntropy() as Void {
        if (mTotalControlledMs < 5000) {
            mCachedEntropyPct = null;
            return;
        }
        var totF = mTotalControlledMs.toFloat();
        var hSum = 0.0f;
        for (var i = 0; i < SPHERE_TILES; i++) {
            var dwell = mTileDwellMs[i];
            if (dwell > 0) {
                var p = dwell.toFloat() / totF;
                hSum -= p * Math.ln(p).toFloat();
            }
        }
        var pct = Fmt.round((hSum / LN_72) * 100.0f);
        mCachedEntropyPct = Fmt.clampInt(pct, 0, 100);
    }

    private function passesMedianArtifactFilter(rr as Number) as Boolean {
        var rrF = rr.toFloat();
        if (mPrevValidRr != null) {
            var prevF = (mPrevValidRr as Number).toFloat();
            if (rrF < prevF * 0.74f || rrF > prevF * 1.42f) {
                return false;
            }
        }
        if (mRecentCount < 3) {
            return true;
        }
        var med = medianOfRecentRr();
        if (med <= 0) {
            return true;
        }
        var medF = med.toFloat();
        return (rrF >= medF * 0.66f) && (rrF <= medF * 1.58f);
    }

    private function medianOfRecentRr() as Number {
        var n = mRecentCount;
        if (n <= 0) {
            return 0;
        }
        for (var i = 0; i < n; i++) {
            mSortTmp[i] = mRecentRr[i];
        }
        for (var a = 1; a < n; a++) {
            var key = mSortTmp[a];
            var b = a - 1;
            while (b >= 0 && mSortTmp[b] > key) {
                mSortTmp[b + 1] = mSortTmp[b];
                b -= 1;
            }
            mSortTmp[b + 1] = key;
        }
        return mSortTmp[n / 2];
    }

    private function pushRecentRr(rr as Number) as Void {
        mRecentRr[mRecentHead] = rr;
        mRecentHead = (mRecentHead + 1) % 5;
        if (mRecentCount < 5) {
            mRecentCount += 1;
        }
    }

    private function pushAndGetMedian3Rr(rr as Number) as Number {
        mMed3Rr[mMed3Head] = rr;
        mMed3Head = (mMed3Head + 1) % 3;
        if (mMed3Count < 3) {
            mMed3Count += 1;
        }
        if (mMed3Count == 1) {
            return mMed3Rr[0];
        }
        if (mMed3Count == 2) {
            return (mMed3Rr[0] + mMed3Rr[1]) / 2;
        }
        var a = mMed3Rr[0];
        var b = mMed3Rr[1];
        var c = mMed3Rr[2];
        if (a > b) { var t1 = a; a = b; b = t1; }
        if (b > c) { var t2 = b; b = c; c = t2; }
        if (a > b) { var t3 = a; a = b; b = t3; }
        return b;
    }

    private function recomputeRmssd() as Void {
        if (mDiffCount < RMSSD_MIN_PAIRS) {
            mLiveRmssd = null;
            return;
        }
        var sumSq = 0.0f;
        for (var i = 0; i < mDiffCount; i++) {
            sumSq += mDiffSqRing[i];
        }
        var val = Fmt.round(Math.sqrt(sumSq / mDiffCount.toFloat()).toFloat());
        mLiveRmssd = val;
        if (val > mPeakRmssd) {
            mPeakRmssd = val;
        }
    }

    // --- Public Readouts (Strictly null when unmeasured — zero guesses!) ---

    public function hasGravityVector() as Boolean { return mHasGravity; }
    public function gravityX() as Float { return mGx; }
    public function gravityY() as Float { return mGy; }
    public function gravityZ() as Float { return mGz; }
    public function currentTileIndex() as Number { return mCurrentTile; }
    public function tileDwellMs(tileIdx as Number) as Number {
        if (tileIdx < 0 || tileIdx >= SPHERE_TILES) { return 0; }
        return mTileDwellMs[tileIdx];
    }

    public function unlockedTiles() as Number {
        return mUnlockedTiles;
    }

    public function romSpherePct() as Number {
        return Fmt.round((mUnlockedTiles.toFloat() * 100.0f) / SPHERE_TILES.toFloat());
    }

    public function spatialEntropyPct() as Number? {
        return mCachedEntropyPct;
    }

    // Returns [elevPct, twistPct, transPct] summing to 100, or null before >= 3s of controlled movement
    public function planeSharePcts() as Array<Number>? {
        var tot = mEnergyElev + mEnergyTwist + mEnergyTrans;
        if (mFlowSamplesMs < 3000 || tot <= 10.0f) {
            return null;
        }
        var elev = Fmt.clampInt(Fmt.round((mEnergyElev / tot) * 100.0f), 0, 100);
        var twist = Fmt.clampInt(Fmt.round((mEnergyTwist / tot) * 100.0f), 0, 100);
        var trans = 100 - elev - twist;
        if (trans < 0) {
            trans = 0;
            if (elev >= twist) {
                elev = 100 - twist;
            } else {
                twist = 100 - elev;
            }
        }
        return [elev, twist, trans] as Array<Number>;
    }

    // 3-plane normalized rotational isotropy (0% = 1-plane linear needle, 100% = balanced 3D multi-planar work)
    public function planarBalancePct() as Number? {
        var tot = mEnergyElev + mEnergyTwist + mEnergyTrans;
        if (mFlowSamplesMs < 3000 || tot <= 10.0f) {
            return null;
        }
        var q1 = mEnergyElev / tot;
        var q2 = mEnergyTwist / tot;
        var q3 = mEnergyTrans / tot;
        var h = 0.0f;
        if (q1 > 0.0001f) { h -= q1 * Math.ln(q1).toFloat(); }
        if (q2 > 0.0001f) { h -= q2 * Math.ln(q2).toFloat(); }
        if (q3 > 0.0001f) { h -= q3 * Math.ln(q3).toFloat(); }
        return Fmt.clampInt(Fmt.round((h / LN_3) * 100.0f), 0, 100);
    }

    public function fluidityScore() as Number? {
        return mFluidityScore;
    }

    public function averageFluidityScore() as Number? {
        if (mFluidityTicks > 0) {
            return Fmt.round(mFluiditySum / mFluidityTicks.toFloat());
        }
        return mFluidityScore;
    }

    public function holdTremorMg() as Number? {
        return mHoldTremorMg;
    }

    public function averageHoldTremorMg() as Number? {
        if (mTremorTicks > 0) {
            return Fmt.round(mTremorSum / mTremorTicks.toFloat());
        }
        return mHoldTremorMg;
    }

    public function regime() as Number { return mRegime; }
    public function isHolding() as Boolean { return mInActiveHold; }
    public function currentHoldSeconds() as Number { return mInActiveHold ? (mStillAccumMs / 1000).toNumber() : 0; }
    public function currentHoldMs() as Number { return mInActiveHold ? mStillAccumMs : 0; }
    public function liveAngularSpeedDeg() as Number { return Fmt.round(mLiveOmegaDeg); }

    public function holdTotalSeconds() as Number { return (mHoldTotalMs / 1000).toNumber(); }
    public function flowTotalSeconds() as Number { return (mFlowTotalMs / 1000).toNumber(); }
    public function transitionTotalSeconds() as Number { return (mTransitionTotalMs / 1000).toNumber(); }

    public function completedHolds() as Number { return mCompletedHolds; }
    public function releasedHolds() as Number { return mReleasedHolds; }
    public function releasedHoldSeconds() as Number { return (mReleasedHoldMs / 1000).toNumber(); }
    public function bestHoldSeconds() as Number {
        var cur = currentHoldSeconds();
        return (cur > mBestHoldSec) ? cur : mBestHoldSec;
    }
    public function lastCompletedHoldSeconds() as Number? { return mLastCompletedHoldSec; }
    public function releaseState() as Number { return mReleaseState; }

    public function currentHoldHrDeltaBpm() as Number? {
        var curBpm = (mHoldSlowBpm != null) ? mHoldSlowBpm : mDisplayBpm;
        if (!mInActiveHold || mHoldStartBpm == null || curBpm == null) {
            return null;
        }
        return Fmt.round((curBpm as Float) - (mHoldStartBpm as Float));
    }

    public function instantaneousBpm() as Number? {
        if (mDisplayBpm != null) {
            return Fmt.round(mDisplayBpm as Float);
        }
        return (mInstBpm != null) ? Fmt.round(mInstBpm as Float) : null;
    }

    public function hrvRmssd() as Number? { return mLiveRmssd; }
    public function peakRmssd() as Number? { return (mPeakRmssd > 0) ? mPeakRmssd : null; }
    public function avgSessionBpm() as Number? {
        return (mBpmCount > 0) ? Fmt.round(mBpmSum / mBpmCount.toFloat()) : null;
    }
    public function maxSessionBpm() as Number? {
        return (mBpmCount > 0 && mMaxBpm > 0) ? mMaxBpm : null;
    }
}
