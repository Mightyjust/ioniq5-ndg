# ev-model — EV range + charging model for Google Maps (Android Auto)

![Android Auto page](img/aa.jpg)

**What you see:** hub › Android Auto › "EV range in Google Maps" (`AA_EV_MODEL`, default on). Maps shows arrival SoC
and plans charge stops with charge-time estimates.

**How:** `ev-model/arm.sh` injects `bin/ev_aa_model.so` into the running AppProjection (no restart). It swaps 5
validated pointers in libreceiver-lib, each checked against its original first, so the car advertises sensor 23
(Google Vehicle Energy Model v1.2) and answers it: mass, 49 kWh per 100 displayed SoC % (was 46; measured ~500 Wh per displayed % + CAN 0x56D), displayed SoC (session-bus `/PhevInterface`),
regen, and 9 charger tables built from the EVKX curve (80 kW peak; modelled DC 10→80 % 31 min, 11 kW AC 10→100 % 4.4 h).

**Race / timing:** the sensor list is exchanged **once per phone connection**, so it must be loaded before the
phone connects. `payload.sh` starts it at plug and waits up to 240 s for AppProjection. A phone that is already
connected needs one reconnect. **Persistence:** process memory only; restoring the pointers = disarm in place.
Docs: `features/ev-model-publishing/`.

**Per-car data:** `cars.json` (→ `gen_cars.py` → `cars_gen.h`, built into the .so). A car is picked by its MICOM car type
(`CARTYPE`, else `PVV`, from `/tmp/.ndg_car.conf`) or `EV_AA_CAR`; the battery size (the `AA_EV_CAP_WH` setting, also read
as `EV_AA_CAPACITY_WH`, else the BMS value via CAN) picks the variant. Variants: Inster 49 kWh (tested) and 42 kWh
(estimate), EV6 Long Range 74.0 kWh (community) and Standard Range 58 kWh (estimate); the EV6 has no charging curve yet.
IONIQ 5 (NE) Long Range 72.6 kWh (MY21/MY22) has an unverified RWD baseline (70 kWh usable,
221 kW peak, 10.5 kW OBC). Its estimated DC curve uses sampled/interpolated data from
[EVKX's Project 45 72.6 kWh curve](https://evkx.net/models/hyundai/ioniq_5/ioniq_5_project_45_awd/chargingcurve/);
capacity, mass and motor power use [EV Database](https://ev-database.org/de/pkw/1478/Hyundai-IONIQ-5-726-kWh).
The 10.5 kW OBC is from [Hyundai Austria](https://www.hyundai.at/media/45223/hyundai-ioniq-5-pl_721_web2_td.pdf).
Road load is estimated; regen uses the existing defaults. The variant covers 68.0–72.999 kWh
and is not the default (other NE battery sizes are not covered). If auto capacity is unavailable or incorrect,
select the 70 kWh usable option in the hub. The model describes charging estimates, not actual BMS control.
**IONIQ 5 experimental thermal forecast:** the 72.6 kWh RWD profile now also contains a two-node
thermal model calibrated on historical Car Scanner logs, with live temperatures from the NE CAN-RX patch.
It predicts min/max pack temperatures, heater energy, arrival SOC and DC charge time for an explicitly
supplied horizon/load scenario. The Android Auto hub card offers persistent Off / Diagnosis / Active (beta),
manual horizon, load, heater assumption and outside temperature choices plus fresh read-only forecast values.
Default diagnosis-only; explicit Active mode is required for adaptive Android Auto DC tables. Heater choices
are model hypotheses, never heater commands. The 70 kWh size and thermal settings are registered in MODULES.conf.
See [THERMAL_IONIQ5.md](THERMAL_IONIQ5.md) for calibration, config, tests, and limitations.
**IONIQ 5 extended Maps data** (`AA_EV_VEM` 0 off / 1 live / 2 extended beta, `AA_EV_HEATPUMP`): for the same profile the frame can also
carry the outside and battery temperature, A/C state, heat pump, the measured auxiliary drain (A/C + 12 V + battery heater) and, in
level 2, a cold road load, charging curves by battery temperature, preconditioning data and the charging time. Every
value is either measured now with a freshness limit, a fixed profile fact or a labelled model estimate; stale or invalid values are
left out, other cars keep their frame byte for byte, nothing is written to the car. Which fields, from where, what is verified and what
needs a car test: [VEM_EXTENSION_IONIQ5.md](VEM_EXTENSION_IONIQ5.md).
To add a car or a curve, edit `cars.json` with a published source and open a pull request.
**SoC:** the cluster value from `ndg_canrx` (floored like the cluster, Oldcustard), else D-Bus `get_bat_state`; junk
doubles from 3D-High cars are rejected (Oldcustard, ultragain). The last valid SoC is used for 2 min, then no model.
Build: `build_ev_aa_model.sh` (docker debian:jessie, or `CAR_LIBS=<car /lib>` against the car's own glibc, Oldcustard).
