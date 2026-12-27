/**
 * Host-side source, manifest & binary audit for Garmin_HRM_Mobility.
 *
 * Verifies:
 *  1. Zero String identity (`== "..."`) bugs across all Monkey C source files.
 *  2. Zero signed 32-bit `System.getTimer()` negative-sentinel (`-1`, `< 0`) bugs.
 *  3. Zero Connect IQ radio hijack calls (`BluetoothLowEnergy.pairDevice`, `Ant.GenericChannel`).
 *  4. Burn-in-safe `Attention.backlight` guard (`KEEP_AWAKE_MAX_WINDOW_MS <= 50000` + `try / catch`
 *     inside `MobilitySession.mc` only).
 *  5. Zero `Positioning` GPS permission in `manifest.xml` and unique application UUID.
 *  6. Paired `enableSensorEvents(method(:onSensorEvent))` / `enableSensorEvents(null)`,
 *     `disableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE)`, `System.getDisplayMode()`, and native
 *     `SUB_SPORT_FLEXIBILITY_TRAINING` + `SUB_SPORT_YOGA`.
 *  7. 8-bit grayscale `alphaChnl=1` BMFont atlas and 4-level `[0,1,2,3]` `.mbc` antialiasing.
 */
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");
const assert = require("assert");

const ROOT = path.resolve(__dirname, "..");
const SRC_DIR = path.join(ROOT, "source");

// 1. Audit manifest.xml
const manifestText = fs.readFileSync(path.join(ROOT, "manifest.xml"), "utf8");
assert(
    !manifestText.includes('id="Positioning"'),
    "manifest.xml must NOT request Positioning (GPS) permission for indoor/outdoor mobility tracking"
);
assert(
    !manifestText.includes("8f3c92a46d1e4b879a52c40e17b83d61") &&
        !manifestText.includes("4b7e31d8c2a946f18e50b39d7a24c6f8"),
    "manifest.xml must use its own unique UUID so it coexists alongside Walk/Hike HRM and Breath HRM"
);

// 2. Audit Monkey C sources
const mcFiles = fs.readdirSync(SRC_DIR).filter((f) => f.endsWith(".mc"));
assert(mcFiles.length >= 9, "Expected at least 9 Monkey C source modules");

const ALLOWED_DURATION_COUNTERS = new Set([
    "mAccumActiveMs",
    "mTimerPeriodMs",
    "mTotalControlledMs",
    "mFlowSamplesMs",
    "mHoldTotalMs",
    "mFlowTotalMs",
    "mTransitionTotalMs",
    "mStillAccumMs",
    "mTwitchElapsedMs",
    "mReleasedHoldMs",
    "mTileDwellMs",
]);

for (const file of mcFiles) {
    const text = fs.readFileSync(path.join(SRC_DIR, file), "utf8");
    const lines = text.split(/\r?\n/);
    lines.forEach((line, idx) => {
        const stripped = line.replace(/\/\/.*$/, "");
        if (/([=!]=)\s*"[^"]*"/.test(stripped) || /"[^"]*"\s*([=!]=)/.test(stripped)) {
            throw new Error(`String identity operator in ${file}:${idx + 1}: ${line.trim()}`);
        }
        const timerMatch = stripped.match(/\b(m[A-Za-z0-9]*Ms)\b\s*(?:=\s*-\d+|[<>]=?\s*0|[=!]==?\s*-1)/);
        if (timerMatch && !ALLOWED_DURATION_COUNTERS.has(timerMatch[1])) {
            throw new Error(`Signed 32-bit timer sentinel bug in ${file}:${idx + 1}: ${line.trim()}`);
        }
        if (/\bBluetoothLowEnergy\.pairDevice\s*\(/.test(stripped) || /\bextends\s+Ant\.GenericChannel\b/.test(stripped)) {
            throw new Error(`Native .FIT sensor hijack call in ${file}:${idx + 1}: ${line.trim()}`);
        }
        if (/\bAttention\.backlight\s*\(/.test(stripped) && file !== "MobilitySession.mc") {
            throw new Error(`Unguarded Attention.backlight hazard in ${file}:${idx + 1}: ${line.trim()}`);
        }
        if (/!mHasEnabledNative(?:External|Ble|Ant)Hrm/.test(stripped)) {
            throw new Error(`Broken getRegisteredSensors() gate blocking native-menu HRM straps in ${file}:${idx + 1}: ${line.trim()}`);
        }
    });
}

const sessionText = fs.readFileSync(path.join(SRC_DIR, "MobilitySession.mc"), "utf8");
const modeText = fs.readFileSync(path.join(SRC_DIR, "MobilityMode.mc"), "utf8");
assert(
    sessionText.includes("System.getDisplayMode()"),
    "MobilitySession.mc must inspect System.getDisplayMode() for 15 Hz / 1 Hz / 0 Hz AMOLED power scaling"
);
assert(
    /Sensor\.enableSensorEvents\s*\(\s*method\s*\(\s*:onSensorEvent\s*\)\s*\)/.test(sessionText) &&
        /Sensor\.enableSensorEvents\s*\(\s*null\s*\)/.test(sessionText),
    "MobilitySession.mc must pair enableSensorEvents(method(:onSensorEvent)) with enableSensorEvents(null)"
);
assert(
    /Sensor\.disableSensorType\s*\(\s*Sensor\.SENSOR_ONBOARD_HEARTRATE\s*\)/.test(sessionText),
    "MobilitySession.mc must suppress onboard wrist optical HR when external HRM 600 is locked"
);
assert(
    modeText.includes("SUB_SPORT_FLEXIBILITY_TRAINING") && modeText.includes("SUB_SPORT_YOGA"),
    "MobilityMode.mc must map workouts to native SUB_SPORT_FLEXIBILITY_TRAINING and SUB_SPORT_YOGA"
);
const fitNameFn = modeText.match(/function\s+fitSessionName[\s\S]*?\n    \}/);
assert(fitNameFn, "MobilityMode.mc must define fitSessionName()");
const fitNames = [...fitNameFn[0].matchAll(/"([^"]+)"/g)].map((m) => m[1]);
assert(
    fitNames.length >= 4 && fitNames.every((n) => n.length <= 15),
    `Every FIT session name in MobilityMode.fitSessionName() must be <= 15 chars, got: ${fitNames.join(", ")}`
);
const keepAwakeMatch = sessionText.match(/KEEP_AWAKE_MAX_WINDOW_MS\s*=\s*(\d+)/);
assert(
    keepAwakeMatch && Number(keepAwakeMatch[1]) <= 50000,
    "MobilitySession.mc must cap Attention.backlight continuous hold <= 50000ms (< Garmin 60s limit)"
);
assert(
    /function\s+pulseBacklightSafe[\s\S]*?try\s*\{[\s\S]*?Attention\.backlight\s*\(\s*true\s*\)[\s\S]*?\}\s*catch\s*\(/.test(sessionText),
    "MobilitySession.mc must wrap Attention.backlight(true) inside pulseBacklightSafe try/catch"
);
console.log(`[PASS] Static safety, zero-GPS, zero-hijack HRM, & AMOLED power audit across ${mcFiles.length} Monkey C modules`);

// 3. Verify icons24.fnt grayscale format and compiled .mbc 4-level AA
const fntText = fs.readFileSync(path.join(ROOT, "resources", "fonts", "icons24.fnt"), "utf8");
assert(
    fntText.includes("alphaChnl=1 redChnl=0 greenChnl=0 blueChnl=0"),
    "icons24.fnt must use 8-bit grayscale alphaChnl=1 format"
);

const cacheDir = path.join(ROOT, "bin", "gen", "resources", "cache");
if (fs.existsSync(cacheDir)) {
    const mbcs = fs.readdirSync(cacheDir).filter((f) => f.startsWith("f") && f.endsWith(".mbc"));
    let verifiedFontMbc = 0;
    for (const mbc of mbcs) {
        const raw = fs.readFileSync(path.join(cacheDir, mbc));
        for (let off = 0; off < raw.length - 2; off++) {
            if (raw[off] === 0x78 && (raw[off + 1] === 0x9c || raw[off + 1] === 0xda)) {
                try {
                    const inflated = zlib.inflateSync(raw.subarray(off));
                    const shades = new Set();
                    for (const byte of inflated) {
                        shades.add((byte >> 6) & 3);
                        shades.add((byte >> 4) & 3);
                        shades.add((byte >> 2) & 3);
                        shades.add(byte & 3);
                    }
                    if (shades.size === 4) {
                        verifiedFontMbc++;
                    }
                    break;
                } catch (_) {}
            }
        }
    }
    assert(verifiedFontMbc >= 1, "Expected compiled font .mbc to contain 4-shade [0,1,2,3] AA glyphs");
    console.log(`[PASS] Compiled .mbc BMFont cache verified (${verifiedFontMbc} atlas with 4-level halo-free AA)`);
}
