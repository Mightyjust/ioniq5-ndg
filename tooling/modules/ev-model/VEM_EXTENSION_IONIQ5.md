# Extended Google energy model (VEM v1.2) for the IONIQ 5 NE 72.6 kWh

What this adds to the frame that `ev_aa_model.so` sends to Google Maps (sensor 23, `VehicleEnergyModel`), where every
value comes from, when it is sent, and what is **measured**, what comes from the **car profile** and what is only a
**model prediction**. Only the IONIQ 5 NE 72.6 kWh profile (`ioniq5-lr-726-rwd`, `"vem_ext": 1` in `cars.json`) uses any
of it. Inster, EV6 and the generic fallback send exactly the frame they sent before (byte for byte, checked by
`test_vem_ext.c` against hashes recorded from the unextended code).

**Read-only.** Nothing here writes to the car: no CAN TX, no change to BMS or heating control. The shim reads the CAN
decoder's state file and sends numbers to the phone. **Transmission is not proof that Google uses a field.** Prediction
happens on Google's servers; the only values confirmed to change Maps' output on an IONIQ 5 are the ones of the base model
(1.3 current energy, 1.4 capacity: arrival charge). Nothing in this document has been A/B-tested in Maps yet (see
[Open tests](#what-still-needs-a-car-test)).

## Settings (hub › Android Auto › "Extended Maps data", NE profile only)

| Key | Default | Values |
|---|---|---|
| `AA_EV_VEM` (alias `EV_AA_VEM`) | 1 | **0** off: the previous frame, byte for byte · **1** live: only values the car reports now (plus the profile's heat pump) · **2** extended (beta): additionally model-based fields |
| `AA_EV_HEATPUMP` (alias `EV_AA_HEATPUMP`) | 0 | **0** car profile (NE 72.6: fitted) · **1** not fitted · **2** fitted |

They are persistent hub choices like the thermal ones, reloaded live over the control FIFO (no restart), forwarded at boot by
`arm.sh`. The shim writes `/tmp/ev_aa_vem.json` every 5 s (what the last frame carried, sources, notes); the hub shows it,
`/tmp/ev_aa_model.log` gets a `VEM ext …` line at the first frame and then every minute.

## Field table

Class: **M** measured now · **P** profile (fixed per car, with its evidence) · **F** model forecast / assumption.
Validity = freshness of the CAN value (age in the decoder's state file) and accepted range. A value outside either is
**left out of the frame**, never replaced by a default that looks like a measurement.

| VEM field | Level | Class | Source | Unit | Sent when |
|---|---|---|---|---|---|
| 1.7 outside temperature | 1 | M | `AMB` = can1 0x31C B0 × 0.5 − 41 | °C float | age ≤ 120 s, −40..60. Independent of the thermal mode (also while mode 2 simulates another ambient). Otherwise the legacy value stays: configured `EV_AA_OUTSIDE_TEMP`, else the 15 °C default (a default, reported as such in the status file) |
| 1.8 battery temperature | 1 | M | `BT_MIN` = lowest cell temperature (can1 0x2FC B2, signed) | °C float | age ≤ 30 s, −30..60. The minimum is the representative value: the cold side limits charge acceptance and triggers the heater, and it is the value the thermal model's cold limit is keyed on. Not the mean, not the inlet water temperature |
| 1.5 hvac status | 1 | M | `ACW` (climate power, 0x092: DATC − PTC) ≥ 150 W, or `AC_RPM` > 0 | enum | ACW or AC_RPM age ≤ 10 s. 60 s hysteresis before a change (Maps re-plans on aux changes). Unknown (no data) = field omitted. The OFF state has **not** been observed in any recording yet: it follows from ACW < 150 W and compressor 0 rpm |
| 1.11 heat pump equipped | 1 | P | `heat_pump` in `cars.json`, or the hub choice | bool | always for the NE profile |
| 6 auxiliary drain at time | 1 | M (+F for the heater duration) | `ACW` + `PTCW` + `LDCW` (12 V DC/DC), plus `BT_HEATER` while the battery heater runs | W, rel. time s | `ACW` and `LDCW` both ≤ 10 s old (a partial sum would understate). Value rounded to 100 W; changes < 400 W follow at once, larger ones after 60 s |
| 2.1 road-load constant A, cold | 2 | F | `road_a_cold` in `cars.json` (+55 N at ≤ 5 °C, 0 at ≥ 10 °C, linear between, held below 5 °C) | N | live outside temperature present and `EV_AA_ROAD_A` not set by hand. Quantised to 5 N, an update needs a 30 N change (Maps re-routes at 50 N) |
| 8.2 charging curves by battery temp. | 2 | F | the thermal model (`thermal_model.h`): 7 sets at −5, 0, 5, 10, 15, 20, 25 °C, 5 DC rows (350/150/100/50/25 kW) × 16 headroom points, simulated with warming during the charge. The 4 AC rows are copied from 8.1 (AC does not depend on the battery temperature) | % headroom → Wh and s | profile has a thermal model, size inside its band, **thermal mode ≠ 2** |
| 10 battery preconditioning | 2 | F | thermal model + live `BT_MIN`/`BT_MAX`: ideal pack temperature per charger power (50/100/150/350 kW; where the cold limit stops binding, never above the heater cut-off 20 °C), conditioning power 4.7 kW (nominal heater), additional energy to reach 5/10/15/20 °C from the live state, max. temperature rise a 10→80 % charge adds at each power | W, °C, Wh | same as 8.2 and live pack temperatures present |
| 9 charging time | 2 | M (unverified decode) | `CHG`==1, then `RTIMEQ`/`TSOCQ` (DC) or `RTIME`/`TSOC` | Wh, s | plugged in, value 1..1440 min, age ≤ 30 s; target % missing = 100 %. **No charging recording exists**, the decode of these keys is unverified |

### Block 6 in detail

`[0]` is the current measured drain: `ACW + PTCW + LDCW` (cabin A/C and PTC, 12 V system). While the battery heater runs
(`BT_HEATER` > 200 W, age ≤ 120 s: its source frame 0x25D is event-driven and 0x364 B0 bit 4 clears it) two more entries
bound it: `{0, base + heater}`, `{t_stop, base + heater}`, `{t_stop + 60 s, base}` with `t_stop` = minutes until the thermal model
says the heater cuts out (pack min 20 °C at the heater's power). That duration is a **model** value; if the model cannot give
it (pack temperatures missing, outside its domain, > 90 min) the heater is **not** counted (status note) so it cannot be
held forever. Beyond the last entry Maps keeps the last value; a fall-back to field 7 would only apply if 7 were sent.

**Why no field 7 (aux vs. temperature):** the only measured temperatures are 3–7 °C (climate 0.8–1.2 kW and 12 V 0.3–0.5 kW
while driving, up to 2.3 kW climate while standing). A table over −20..30 °C would be an assumption, and Maps keeps its own
heat-pump-aware model for the part beyond block 6. Added when data at other temperatures exist.

**Double counting.** The heater is counted once: in block 6 (energy of the heater run), never also in 8.2/10 power
(8.2 is charge acceptance, 10 is the energy to bring the pack to temperature *before* a charge; Maps adds the two only for a
planned charging stop). `AA_EV_THERMAL=2` ("Active") already bends the 8.1 tables for the cold for the scenario it simulates;
with it active, 8.2 and 10 are **omitted** (status note) so the temperature is applied once. The cold road-load correction
applies to A only, not to the charging tables.

## Not sent, and why

| Field | Reason |
|---|---|
| 3 drivetrain losses, 5 battery losses | The data cannot separate them from road load. Pack power ≈ MCU power with only 4.5–7 % difference (shaft 5–80 kW), regeneration recovers ≈ 86 %, there is no grade/altitude in any recording and the BMS remaining energy is not consistent with terminal energy. Steady-speed fits trade A against C (A 195…436 N). Inventing efficiencies would shift the road-load fit |
| 2 road-load B, C, 1.6 `reference_air_density` | Baseline A = 195 N, C = 0.46 unchanged (Open-HMG's NE data: 190 / 0.40). Level 2 raises A only; the air density stays 1.225 because changing it as well would count the cold-air effect twice |
| 7 aux vs. temperature | see above |
| 1.8/1.5/6 when the value is stale, out of range, or the profile is not the NE | omitted, see table |

## Evidence behind the profile and model values

* **Heat pump (1.11).** Measured on the reference car at ≈ 5 °C: the PTC heater draws 0 W while heating, the compressor runs
  760–1260 rpm (Car Scanner and the CAN decode agree) and vent air reaches 38–54 °C on only 0.4–1.4 kW climate power.
  A resistive heater would need far more than that. This is evidence for the reference car only: on a car without the heat pump
  option choose "Not fitted" in the hub (`AA_EV_HEATPUMP` = 1).
* **Outside temperature.** The 0x31C decode matched Car Scanner "Outdoor Temperature" on all 2974 samples within 0.5 °C
  (3.5–7 °C only).
* **Auxiliary drain.** Standstill closure on the 21 Dec drive: pack power = 0.73·LDC + 1.02·DATC + 0.16 kW (residual mean
  0.09 kW, sd 0.12). The plain sum LDC + climate understates the measured pack power by 0.09 kW on average (not corrected); the remainder
  `OTHER_KW` was 0.09–0.17 kW.
* **Cold road load (+55 N at ≤ 5 °C).** Force at 120 km/h from the 54 km drive at ≈ 5 °C: 794–851 N (shaft-based, wheel-
  equivalent 730–780 N) against 705 N in the profile, i.e. ΔA ≈ +50 N; Open-HMG's winter interpolation gives ≈ +60 N. **Only the 3–7 °C range is measured**: the correction is held constant below 5 °C and fades to 0 at 10 °C by
  assumption. Level 2 only, because the fit has no altitude data and is of limited accuracy.
* **Charging tables by temperature (8.2).** Built from the same two-node thermal model as the thermal forecast
  ([THERMAL_IONIQ5.md](THERMAL_IONIQ5.md)): cold limit table, warm-up during the charge, DC150 10→80 % modelled 20.7 min vs 21.6 min
  observed. The model is calibrated on historical Car Scanner logs, **not** on a charging recording of the CAN
  decode; treat 8.2 as an estimate.
* **Preconditioning (10).** The heater energy from a 7 °C pack to the 20 °C cut-off comes out at 2.48 kWh at 4.7 kW (≈ 32 min),
  in line with the heating runs measured on the reference car (2.0–2.6 kWh for 11–13 K).

## Frame size

Legacy NE frame ≈ 2.46 kB (with the 8.1 tables). Level 1 adds ≈ 16 bytes (2.47 kB). Level 2 adds the 7 sets of 8.2 plus
block 10: ≈ 11.8 kB. Sent every 5 s on the existing channel; the shim caches the 8.2 simulation (it only depends on size and
ambient), so the cost per frame is the encoding.

The CAN decoder's state file is read as a whole (16 KiB buffer in the shim): on the 21 Dec recording it is 13.1 kB and every key used
here sits in the first 4.4 kB. In the same recording `RTIME` reads 680 min while not charging, which is why block 9 is gated on
`CHG` == 1 and not on the remaining-time value alone.

## Tests (automated, host only: `evtests.sh`-style, no car)

* `test_vem_ext.c`: legacy golden hashes of all 27 frames of every profile (`vem_legacy_golden.txt`, recorded from the
  unextended code); inactive profiles and level 0; wire layout of 1.5/1.7/1.8/1.11, 6, 8.2, 9, 10 decoded with an independent
  protobuf reader; valid, missing, stale and invalid CAN values; heater handling; hysteresis and rate filters; thermal-mode-2
  exclusivity; tables monotonic, cold slower than warm, AC rows identical to 8.1; size band; status file.
* `test_ioniq5_settings.py`: both new keys in `MODULES.conf` (defaults, choices), in the hub page, live reload through the
  real `settings-apply.sh`, boot forwarding in `arm.sh`.
* Existing: `test_ioniq5_thermal.c` (unchanged, passes), `cars_gen.h` sync with `cars.json`, CAN-RX NE tests.

## What still needs a car test

1. **Does Maps use the fields?** A/B on a **parked** car or the test system: same route, same SoC, `AA_EV_VEM` 0, 1, 2 in turn,
   compare the arrival charge and the charge-stop plan. Do not navigate in traffic with a deliberately wrong prediction.
   Note the ambient and whether the climate was running. Expected visible effect, if any: arrival charge with the climate on
   (6), colder road load (2), charge duration in the cold (8.2/10).
2. 1.5 OFF state (A/C fully off) and the hysteresis in real use.
3. Charging decode (9) and the first DC session logged with the CAN recorder (calibrates 8.2 and 10).
4. Temperatures other than 3–7 °C (aux vs. temperature for block 7, cold road load slope, heater at −10 °C).
5. Grade/altitude or a coast-down for the separation of road load, drivetrain and battery losses (blocks 3 and 5).
6. Another NE car with a different equipment (heat pump absent: `AA_EV_HEATPUMP` = 1).

## Files

`vem_ext.h` (pure functions: filters, simulations, 8.2/10 encoders), `ev_aa_model_shim.c` (`vem_collect`, `build_frame_ex`,
status file), `cars.json` (`heat_pump`, `vem_ext`, `road_a_cold`) → `gen_cars.py` → `cars_gen.h`, `test_vem_ext.c`,
`vem_legacy_golden.txt`, hub page `homescreen-pages/NdgAA_EvModel.qml`, settings `MODULES.conf` / `core/settings-apply.sh` /
`ev-model/arm.sh`.
