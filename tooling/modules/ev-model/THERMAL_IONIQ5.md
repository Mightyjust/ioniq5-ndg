# IONIQ 5 NE 72.6 kWh RWD — experimental thermal and DC forecast v1

## Scope and compatibility

This is the **combined** profile + thermal forecast + persistent hub UI patch,
based on NDG commit `9500d5d2b56b1c3e5a83a15ddfffadd3714898d3`.
It replaces the earlier two EV-model patches; do not apply either of those
separately. The NE CAN-RX patch is already installed in the user's test branch
and stays a separate prerequisite. The combined patch introduces the IONIQ 5
72.6 kWh profile (`ioniq5-lr-726-rwd`, 160 kW, MY21/22). Keep 72.6 kWh nominal and 70,000 Wh usable as
the model baseline; select **70 kWh usable** in the hub for this test. Two historical
long discharge counters extrapolate to 69.6 and 70.4 kWh, but integrated pack
power and remaining-energy estimates are lower. This is not a new capacity/SoH measurement.
The earlier profile patch's EVKX reference output curve, 221 kW peak, 10.5 kW OBC, variant band
and road-load parameters are retained. No model is added to other variants.

Requires the preceding NE CAN-RX patch for max temperature and paired-log fields.
Consumes only the existing passive JSON fields. No CAN TX, heater command, BMS
change, new diagnostics, or change to injector landmarks. The separate CAN-RX test
suite/its x3a expectation are not modified here.

Default `AA_EV_THERMAL=1` (Diagnosis) is log/UI-only; baseline AA charge curves still sent.
Mode 2 is an explicit test, not a production recommendation.

The measured/extended Maps fields (outside and battery temperature, A/C, heat pump, auxiliary drain, temperature-keyed charge curves
8.2, preconditioning 10) are a separate setting, `AA_EV_VEM`, documented in [VEM_EXTENSION_IONIQ5.md](VEM_EXTENSION_IONIQ5.md). They share the
thermal model of this document; with mode 2 active the 8.2 and 10 blocks are omitted so the temperature is applied only once.

## Calibration

Source: the five historical Car Scanner CSV recordings (misnamed .eml) and the
paired stationary CAN/OBD recording (all from one user's NE MY22 RWD).
The included fixture contains only thermal checkpoints, not the full captures.

| Trace | Ambient | Heating interval observed | Tmin start/end | Tmax start/end | HV energy |
|---|---:|---:|---:|---:|---:|
| records3 | 5.5 C, stationary | 38.20 min | 7/20 C | 8/32 C | 2.59 kWh |
| records4 | 9.5 C measured AFTER heat only | 28.56 min last active; next sample at 29.97 | 9/20 C | 12/32 C | 1.98 kWh |
| paired short capture | 5 C | 12 min from first active frame | 6/9 C | 8/20 C | heater 4.6–4.7 kW |

The old heating traces start with heating already active. The old 4.0–4.2 kW
is measured **total HV discharge**, not heater electrical power. For calibration
use an approximate effective input 4 kW; ambient of records4 is assumed constant.
Both old traces cease heating near Tmin 20–21 C and Tmax 32 C; Tmin continues
to rise while Tmax falls. The on/off threshold in the scenario is a heuristic,
not an identified BMS rule. No restart is simulated.

Two-node ODE in degrees C and minutes:
```
gap = Tmax - Tmin
dTmin/dt = 0.0414*gap - 0.003*(Tmin - ambient) + 0.287*(Ppack/100)^2
dTmax/dt = -0.0616*gap - 0.003*(Tmax - ambient)
            + 0.314*Pheater + 0.682*(Ppack/100)^2
```
Pheater and Ppack are kW; Ppack excludes heater during the driving scenario and
is net battery-side charging power during DC. The two-node parameters are fitted
against the two heating/cool-down checkpoint sets using equal weights, fixed ambient
loss 0.003/min (not identifiable here), heat gain and coupling fitted within
nonnegative bounds. Old HV draw is an imperfect proxy for heat input. Substeps
<=0.1 min keep the numerical update stable. The nodes represent the observed extrema,
not actual physical thermal masses. The transfer to driving is a **provisional
I^2-like proxy**, not fitted on highway driving; average power is not RMS current.
Parked cooling over hours and hot-weather active cooling are not calibrated.
The separate WCS/heater temperature fields are useful validation signals, not
additional fitted states in v1.

Checkpoint replay RMSE approximately 0.78 C on the *fit* data. The separate current
12-minute paired sample yields 9.44/19.94 C vs observed 9/20 C with 4.65 kW.
Not a confidence interval; sample sizes small.

DC heating gains fitted with measured pack power and observed temperature traces
3-1, 4-1, 6-1, 6-2, using ambient medians 5/13/15/14.5 C, equal weight per session.
Replay resets on gaps >10 s and uses left-end power in other intervals. Approximate
temperature mean absolute errors, Tmin/Tmax (C):
- 3-1: 0.33/0.84; 4-1: 0.28/1.25; 6-1: 0.43/0.53; 6-2: 0.50/1.13.
- 5-1 not in fit, assumed ambient 10 C: 0.67/1.16.
- Slower DC sessions 2-1 and 5-2 are poorly reproduced, particularly Tmax
  (about 4 and 5 C MAE). Thermal management/heater activity or station limits
  are not separable. The DC heating model is therefore not validated across all
  powers, and does not model active battery cooling explicitly.

## DC power and AA integration

Per SOC, retain existing warm charger-output curve and apply DC efficiency exactly
once, as before. Cap the resulting pack-side watts by the smaller of the Tmin and
Tmax scenario limits from `cars.json`. Caps are **not a measured acceptance map**:
cold points below 18 C, hot points above 49 C, transition shapes and endpoints
are extrapolation/engineering assumptions. The high-power reference observed
~182 kW at Tmin 23 C, ~214 kW once Tmin 25 C, and a fall near Tmax 42 C.
Temperature, SOC, vehicle strategy and station output are confounded. Do not
interpret caps, including hot derating, as BMS limits. AC behavior is not changed.

Forecast SOC subtracts assumed driving load and heater energy; no extra unmeasured
accessory load. Heater setting is only a prediction parameter. If enabled and active
it is assumed to continue at initial kW until the observed heuristic Tmin cutoff.
The horizon is NOT navigation ETA. The AA shim does not receive a verified route ETA,
planned stop SOC, weather at destination, charger power negotiation or future driving
load. A manually selected scenario is reprojected from the current state each tick.
No forecast values replace the real current energy sent to AA.

For mode 2 only, all 5 existing DC power rows are computed from one scenario-specific
SOC trajectory **per charger power**. Temperatures change during charge starting
at projected arrival SOC; earlier SOC bins use frozen arrival temperature.
All headroom entries are suffix integrals of the same trajectory, so subtracting
the time-to-full values is monotonic. For a different charging-start SOC, these
tables are only approximate. Google Maps' actual interpretation/caching of updated
tables needs an on-car test. The advertised maximum charging rate stays the existing
nominal profile peak; dynamic limitations are expressed through the tables.
Any invalid/out-of-domain simulation for any DC row falls back to all baseline
tables. AC rows are identical. In mode 1 only log estimates; no adaptive table sent.
No claim of route-specific Google Maps ETA support.

Example scenario check with same initial conditions as captured sessions:
| Session | Assumed charger output | Start SOC, Tmin/Tmax | Measured elapsed to 79.5% | Model |
|---|---:|---|---:|---:|
| 6-2 | 350 kW | 17%, 22/28 C | 15.94 min | 15.40 min |
| 5-1 | 150 kW | 10%, 18/27 C | 21.62 min | 20.66 min |

Neither charger rating is known from the source; these are plausible scenarios only.
6-2 contributed to the thermal fit. 5-1 uses assumed 10 C ambient. No independent
forecast validation. The 350 kW name is a station-input scenario, not the vehicle's
maximum acceptance.

## Configuration and live validation

### Hub controls (persistent, no file editing)

On the NDG Android Auto page, open the EV range card and select
**IONIQ 5 LR 72.6 (70 usable)**. The added **Temperature-dependent charging**
section appears on NE (or when this profile is selected). The native
`MODULES.conf` choice registry includes 70000 Wh and the following settings:

| Stick key | Choices | Default |
|---|---|---:|
| AA_EV_THERMAL | 0 Off, 1 Diagnosis, 2 Active (beta) | 1 |
| AA_EV_THERMAL_MIN | 0–120 min (5 min increments) | 0 |
| AA_EV_THERMAL_DRIVE | 0–60 kW (5 kW increments, excl. battery heater) | 0 |
| AA_EV_THERMAL_HEATER | 0 Auto (CAN), 1 Off, 2 On (assumed 4.7 kW) | 0 |
| AA_EV_THERMAL_AMB | 0 Auto (fresh CAN only); 1–76 encode -30..45 C as C+31 | 0 |

All settings use NDG's existing pick/atime mechanism, are saved in
`ndg-settings.conf` and forwarded to the running shim by `settings-apply.sh`
using its existing reload FIFO. On boot `arm.sh` appends registered UI settings
to the config. They take precedence over hand-set thermal options. At an
active AA sensor session the next model is sent in roughly 5 seconds; an
already connected phone might cache model tables, which needs a real test.
No restart is requested for thermal settings alone. The mode cannot replace
a previously mapped .so; the first install still needs a fresh projection
process or replug/reboot. Off/Diagnosis do not send adaptive curves.

The UI reads `/tmp/ev_aa_thermal.json` (written only when an energy model is
sent), displaying actual Tmin/Tmax and heater power, ambient with source,
forecast Tmin/Tmax, SOC, heater kWh and DC350 ETA to 80%. Missing data is
null. Incomplete JSON is ignored, snapshots older than 20s are hidden, and
predicted values remain hidden while the selected settings have not yet been
acknowledged by the shim. A disconnected phone or inactive sensor session
means the forecast waits for the next energy model. The selected mode and
scenario remain editable while parked. No heater command is issued.

### Legacy manual configuration

When UI keys are absent (standalone bench mode), the original
`EV_AA_THERMAL`, `EV_AA_THERMAL_MINUTES`, `EV_AA_THERMAL_DRIVE_KW`,
`EV_AA_THERMAL_HEATER` (auto/on/off) and explicit
`EV_AA_OUTSIDE_TEMP` are still accepted. With UI-managed settings, set ambient
through the UI: Auto explicitly requires fresh CAN, manual ambient is used
only for the thermal forecast and does not change the generic AA base frame.
For example a stationary 30 min scenario at 5 C:

```ini
AA_EV_CAP_WH=70000
AA_EV_THERMAL=1
AA_EV_THERMAL_MIN=30
AA_EV_THERMAL_DRIVE=0
AA_EV_THERMAL_HEATER=0
AA_EV_THERMAL_AMB=36
```

The current 3D-High decoder does not establish NE AMB; in that case select
the actual outside temperature manually (nearest whole degree).
The generic 15 C AA default is NOT treated as a measured ambient value.
Fresh /tmp/.ndg_can.json (mtime <=30s), BT_MIN/BT_MAX (_OK=1, _AGE<=30,000 ms),
known SOC (<=30s), plausible min/max and spread; AMB age <=120,000 ms if used.
Missing data or invalid forecast reverts to baseline. Current CAN decoder
filters transient zero temperatures; winter CAN validity needs capture.
Heater power must be fresh in Auto for nonzero horizon; missing is not off.
The assumed drive load excludes battery heater; horizon is explicitly manual,
not an actual route ETA. Log lines `THERMAL estimate:` or
`THERMAL unavailable` still occur roughly every 60s while sending AA models.
Make all choices while parked.

Test only in a separate release copy and first while parked:
1. Apply ONLY this combined EV-model patch to the source with the preceding NE
   can-rx patch already applied. Leave the original release untouched.
   It modifies the manifest; do not simply copy the QML and .so into the old
   release without regenerating the default settings.
2. Run offline tests below. Build with the original compatible glibc toolchain
   and confirm existing ABI checks and exported symbols. Do not use host-check
   library on the head unit. Build the complete test archive with
   `bash tooling/builds/build.sh <separate-output-dir>` after compiling the
   compatible binaries, preserving the already patched ndg_canrx binary.
   The archive generator produces ndg-settings.default.conf and the matching
   choice specs. Replug a separate test stick to seed the new choice files.
   Do not overwrite any original release or settings; copy/merge user settings
   into the test release without replacing generated defaults.

3. Start with mode 1. Check correct variant/70,000 Wh, actual temperatures and
   heater from CAN against Car Scanner. Verify missing inputs produce baseline.
   Open/close the battery size picker and scroll through the new controls; check
   on-car Qt 5 layout. Change 0/1/2, horizon/load, ambient Auto/manual and heater
   assumption while parked. Check persistence after replug, the accepted settings
   and snapshot timestamps, and confirm the no-restart reload reaches the shim.
4. Record 10–40 min with known ambient, heater-on/off, actual temperatures and
   power. Record driving and DC with actual station rating and delivered energy,
   especially cold weather, hot derating and slow DC.
5. Only then try mode 2 with the same scenario; reconnect the phone if required
   by the existing discovery behavior; compare Maps estimates vs actual.
   Turn mode back to 1/0 with reload if inconsistent; old .so and release backup
   remain rollback. Existing disarm/reboot procedures remain unchanged.

## Host regression commands (WSL/Linux)

From the repository root:
```sh
cd tooling/modules/ev-model
python3 gen_cars.py
python3 test_ioniq5_settings.py
gcc -O2 -std=gnu99 -Wall -Wextra -Wno-unused-function   -o /tmp/test_ioniq5_thermal test_ioniq5_thermal.c -ldl -lpthread
/tmp/test_ioniq5_thermal thermal_ioniq5_fixtures.csv
gcc -O2 -std=gnu99 -Wall -Wextra -Wno-unused-function   -o /tmp/test_vem_ext test_vem_ext.c -ldl -lpthread
/tmp/test_vem_ext vem_legacy_golden.txt   # extended Maps fields + legacy frames byte-identical
sh -n arm.sh
sh -n ../core/settings-apply.sh
NO_DOCKER=1 bash build_ev_aa_model.sh  # host syntax check only
# Actual release build: existing supported build workflow (Docker / CAR_LIBS).
```
The harness skips the injector constructor, runs pure forecast and protobuf tests,
checks capacity, wrong-profile isolation, missing/old inputs, simulation domain,
monotonic charge tables, UI setting precedence, status JSON, and base-frame fallback.
The Python settings test executes the actual settings-apply script in a temporary
directory with external/vehicle actions stubbed; it checks 70000 Wh registration,
persistent mode changes, one reload per changed settings set, boot propagation and
unrelated manual config preservation. Neither test runs vehicle I/O.
The desktop host has no compatible QtQuick runtime for an on-car UI test; a real
layout/render test, ABI build and phone/table behavior remain open.

## Entwickler-Übergabe (DE)

Ein einziger Patch, auf dem bereits CAN-RX-gepatchten NDG-Quellstand 9500d5d.
Die alten EV-Profil- und Thermal-Patches nicht separat anwenden.
`git apply --check <Patch>`, dann `git apply <Patch>`; Tests oben ausführen.
Die Testversion separat bauen, die kompatiblen Binärdateien und die neu
generierten Standard-Einstellungen prüfen, Originalrelease nicht verändern.
Im Auto die 70-kWh-Variante auswählen, Diagnose als Standard verwenden,
Außentemperatur bei fehlendem AMB manuell setzen und die drei Modi im Stand testen.
Bitte Testergebnisse und die neu gebaute Testrelease-Kopie zurückmelden.
