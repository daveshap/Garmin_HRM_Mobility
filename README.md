# Garmin HRM Mobility (`Mobility HRM`)

> [!IMPORTANT]
> **Repository Consolidated & Archived:** Active development for all HRM-centric Garmin applications is now consolidated in **[daveshap/Garmin_HRM_Apps](https://github.com/daveshap/Garmin_HRM_Apps)** (see [`Garmin_HRM_Mobility/`](https://github.com/daveshap/Garmin_HRM_Apps/tree/main/Garmin_HRM_Mobility)). This standalone repository is archived as read-only.

Rep-agnostic **3D Range-of-Motion, Movement Entropy, Articular Fluidity & Autonomic Stretch-Release** workout application for **Garmin Forerunner 965 (`fr965`, `454 × 454` AMOLED)** paired with an external **Garmin HRM 600** chest strap.

Built for **joint CARs, dynamic & static stretching, machine-assisted flexibility, yoga flows, and bodyweight calisthenics**—replacing Garmin's generic Cardio profile with real 6-axis kinematic + 1-ms ECG R-R neuro-mechanical metrics and native Garmin Connect **Flexibility** (`SUB_SPORT_FLEXIBILITY_TRAINING`) / **Yoga** (`SUB_SPORT_YOGA`) `.FIT` recording.

---

## Core Metrics (Zero Rep-Counting, Zero Form-Guessing)

1. **72-Zone Equal-Area 3D ROM Sphere (`ROM %`):**
   - Uses a gym-steel-proof **6-axis Gyroscope + Gravity complementary filter** ($\hat{g}_{\text{body}} \in S^2$, immune to magnetic distortion from steel racks and weight stacks) projected onto an **Archimedes/Lambert Equal-Area 72-Zone Geodesic Radar Globe**.
   - Requires `>= 0.60s` of controlled dwell (`<= 95 °/s`) to unlock a zone so fast ballistic arm-swinging never inflates range of motion.
2. **Shannon Spatial Dwell Entropy (`ENTROPY %`) & 3D Rotational Isotropy (`ISO %`):**
   - **Entropy (`0–100%`):** Measures how evenly your controlled training time distributes across the 72 spherical zones.
   - **3D Rotational Planes (`ELEV` / `TWIST` / `TRANS` + `ISO %`):** Orthonormal energy decomposition separating **Sagittal/Frontal Elevation**, **Forearm Axial Pronation/Supination Twist**, and **World-Vertical Transverse Sweeps**.
3. **Articular Fluidity (`0–100`) & End-Range Postural Tremor (`mG`):**
   - **Fluidity:** Normalized triaxial angular jerk roughness during controlled articular sweeps (`8–85 °/s`).
   - **Tremor:** High-pass `2.5–12.5 Hz` physiological tremor RMS in milli-$g$ during isometric/end-range holds.
4. **Hands-Free Auto-Hold Clock & HRM 600 Autonomic Stretch Release:**
   - Automatically clocks stationary holds (`>= 2.5s`) with hands-free wrist micro-vibrations at `15s / 30s / 45s / 60s / 90s` when you are inverted, hanging, or folded over.
   - Fuses **HRM 600 1-ms R-R intervals** (3-layer split-beat recombiner + asymmetric artifact filter) with postural tremor to verify true parasympathetic stretch relaxation (**`RELEASING`** vs **`HOLDING`** vs **`SOFTEN`**).

---

## Quick Verification & Build (Windows / Connect IQ SDK 9.2.0)

```powershell
# 1. Regenerate 8-bit grayscale halo-free BMFont icon atlas
python .\tools\gen_icons.py

# 2. Run static safety, zero-GPS, zero-hijack radio & AMOLED power audit
node .\tools\check_mobility.js

# 3. Build optimized release binary for Forerunner 965
monkeyc -f .\monkey.jungle -d fr965 -o .\bin\Garmin_HRM_Mobility.prg -y C:\Users\daves\developer_key -r -O 2p -w
```

Sideload `bin\Garmin_HRM_Mobility.prg` into `GARMIN\APPS\` on your Forerunner 965 over USB MTP.
