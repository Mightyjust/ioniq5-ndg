/* Extended Google Vehicle Energy Model (VEM v1.2) fields for variants with "vem_ext" in cars.json.
 * Included by ev_aa_model_shim.c after the protobuf helpers, cars_gen.h, charge_w(), thermal_model.h and CHG_INPUT_W.
 * No I/O, no CAN, no commands: pure functions on numbers (host-testable), see VEM_EXTENSION_IONIQ5.md for sources,
 * units, validity and what is measured / assumed / predicted.
 *
 *   level 1 "live"      1.5 hvac_status, 1.7 outside temperature (CAN), 1.8 battery temperature (min cell), 1.11 heat pump,
 *                       6 auxiliary drain at time (measured climate + 12 V + battery heater, heater bounded by the thermal model)
 *   level 2 "extended"  + road-load constant raised in the cold (2.1), 8.2 charging curves by battery temperature,
 *                       9 charging time while plugged in, 10 battery preconditioning (all model-based, experimental)
 * Level 0 and every variant without vem_ext send exactly the legacy frame.
 */
#ifndef NDG_VEM_EXT_H
#define NDG_VEM_EXT_H
#include <time.h>

/* no libm: the .so is linked with -ldl -lpthread only */
static double vem_rnd(double x) { return (double)(long)(x < 0 ? x - 0.5 : x + 0.5); }
#define VEM_MAX_AUX 3
#define VEM_NTEMP   7
#define VEM_NHEAD   16
#define VEM_NDCROW  5                       /* the first rows of CHG_INPUT_W are DC chargers */
static const double VEM_TEMPS[VEM_NTEMP] = { -5, 0, 5, 10, 15, 20, 25 };            /* battery temperature of each 8.2 set, C */
static const float  VEM_HEAD[VEM_NHEAD]  = { 100, 90, 80, 70, 60, 50, 40, 30, 20, 15, 10, 6, 4, 2, 1, 0.5f };   /* headroom % */
#define VEM_TBL_GAP_C 3.0                    /* Tmax - Tmin of a pack at the start of an 8.2 set (assumption) */

struct vem_ext {
    int level;                               /* 1 live, 2 extended */
    int have_outside; float outside_c;       /* 1.7 from CAN (otherwise the legacy value is kept) */
    int have_batt; float batt_c;             /* 1.8 */
    int hvac;                                /* 1.5: 0 = unknown (not sent), 1 off, 2 on */
    int heat_pump;                           /* 1.11: -1 not sent, 0 / 1 */
    int naux, aux_t[VEM_MAX_AUX], aux_w[VEM_MAX_AUX];      /* 6: relative_time_sec, W */
    double road_a_add;                       /* N added to the road-load constant (level 2) */
    int temp_tables;                         /* 8.2 */
    double tbl_ambient;                      /* ambient used while simulating the 8.2 sets */
    int have_pre; struct thermal_state pre_live; double pre_ambient;   /* 10: needs live battery temperatures */
    int have_ctime; int ctime_wh, ctime_s;   /* 9 */
};

/* ------------------------------------------------------------------------------------------------ filters */
struct vem_hyst { int init, state, pend; time_t since; };
/* HVAC state with a 60 s hysteresis (Maps re-plans on aux changes; a blower toggling must not flip the field).
 * known = fresh data exists, on = climate power >= threshold. Returns 0 unknown, 1 off, 2 on. */
static int vem_hvac(struct vem_hyst *h, int known, int on, time_t now)
{
    if (!known) { h->init = 0; h->state = 0; h->pend = 0; return 0; }
    int want = on ? 2 : 1;
    if (!h->init) { h->init = 1; h->state = want; h->pend = 0; return h->state; }
    if (want == h->state) { h->pend = 0; return h->state; }
    if (h->pend != want) { h->pend = want; h->since = now; }
    else if (now - h->since >= 60) { h->state = want; h->pend = 0; }
    return h->state;
}
struct vem_auxf { int init, sent, pend; time_t since; };
/* Maps re-routes when auxiliary_drain_at_time[0] moves by 500 W or more: values are rounded to 100 W, changes below 400 W
 * follow at once, bigger ones only after they held for 60 s. */
static int vem_aux_filter(struct vem_auxf *f, double w, time_t now)
{
    if (!(w >= 0)) w = 0;
    int q = (int)(w / 100.0 + 0.5) * 100;
    if (!f->init) { f->init = 1; f->sent = q; f->pend = -1; return f->sent; }
    int d = q > f->sent ? q - f->sent : f->sent - q;
    if (d < 400) { f->sent = q; f->pend = -1; return f->sent; }
    int dp = f->pend < 0 ? 100000 : (q > f->pend ? q - f->pend : f->pend - q);
    if (dp >= 400) { f->pend = q; f->since = now; }
    else if (now - f->since >= 60) { f->sent = q; f->pend = -1; }
    return f->sent;
}
/* road-load constant added in the cold (cars.json road_a_cold: ascending points, held outside the range) */
static double vem_cold_a(const struct car_variant *v, double t)
{
    if (v->ncold_a <= 0) return 0;
    if (t <= v->cold_a[0][0]) return v->cold_a[0][1];
    for (int i = 1; i < v->ncold_a; i++)
        if (t <= v->cold_a[i][0])
            return v->cold_a[i-1][1] + (v->cold_a[i][1] - v->cold_a[i-1][1]) * (t - v->cold_a[i-1][0]) / (v->cold_a[i][0] - v->cold_a[i-1][0]);
    return v->cold_a[v->ncold_a-1][1];
}
/* Maps re-routes when road-load A moves by 50 N or more: quantised to 5 N, an update needs a 30 N change */
static double vem_cold_a_filter(double *applied, int *init, double raw)
{
    double q = vem_rnd(raw / 5.0) * 5.0;
    if (!*init) { *init = 1; *applied = q; return *applied; }
    double d = q - *applied; if (d < 0) d = -d;
    if (d >= 30.0) *applied = q;
    return *applied;
}

/* --------------------------------------------------------------------------------------- thermal-model helpers */
/* minutes the battery heater needs at heater_kw until the observed cut-off (Tmin >= heater_stop_c), 0 when already warm;
 * -1 = outside the model domain or longer than 90 min. Model-based, not measured. */
static double vem_heater_minutes(const struct car_variant *cv, struct thermal_state live, double ambient, double heater_kw)
{
    if (!cv->thermal.enabled || !thermal_valid(live) || !(heater_kw > 0.2 && heater_kw <= 6)) return -1;
    double t = 0;
    while (live.tmin < cv->thermal.heater_stop_c) {
        if (t > 90) return -1;
        thermal_step(&cv->thermal, &live, ambient, heater_kw, 0, 0.1); t += 0.1;
        if (!thermal_valid(live)) return -1;
    }
    return t;
}
/* heater energy (Wh) from the live state until Tmin reaches target_c at the nominal heater power; -1 = not reachable */
static double vem_heater_wh_to(const struct car_variant *cv, struct thermal_state live, double ambient, double target_c)
{
    if (!cv->thermal.enabled || !thermal_valid(live) || target_c > cv->thermal.heater_stop_c) return -1;
    double kw = cv->thermal.nominal_heater_kw, t = 0;
    while (live.tmin < target_c) {
        if (t > 180) return -1;
        thermal_step(&cv->thermal, &live, ambient, kw, 0, 0.1); t += 0.1;
        if (!thermal_valid(live)) return -1;
    }
    return kw * 1000.0 * t / 60.0;
}
/* seconds to full from <soc0> for a pack that starts at battery temperature <tmin> (Tmax = tmin + gap) and warms up
 * as it charges (DC only; AC does not use the thermal limits). 0 = outside the model domain. */
static int vem_secs_from(const struct car_variant *cv, double tmin, double gap, double ambient, int input_w, int cap,
                         double soc0, double *secs)
{
    struct thermal_state st = { tmin, tmin + gap };
    if (!thermal_valid(st)) return 0;
    double t = 0; int start = (int)(soc0 * 10 + 0.5);
    for (int i = start; i < TH_BINS; i++) {
        double p = th_max(100, thermal_pack_w(cv, st, input_w, (i + 0.5) / 10, cap));
        double s = cap / 1000.0 / p * 3600;
        t += s;
        if (input_w > 22000) {
            thermal_step(&cv->thermal, &st, ambient, 0, p / 1000, s / 60);
            if (!thermal_valid(st)) return 0;
        }
    }
    *secs = t; return 1;
}
struct vem_tbl {                              /* cache of the 8.2 sets: they depend only on the profile, the size and the ambient */
    int valid, cap, amb10; unsigned char ok[VEM_NTEMP];
    float secs[VEM_NTEMP][VEM_NDCROW][VEM_NHEAD];
};
static void vem_tbl_fill(struct vem_tbl *c, const struct car_variant *cv, int cap, double ambient)
{
    int amb10 = (int)vem_rnd(ambient * 10);
    if (c->valid && c->cap == cap && c->amb10 == amb10) return;
    memset(c, 0, sizeof *c); c->cap = cap; c->amb10 = amb10; c->valid = 1;
    for (int t = 0; t < VEM_NTEMP; t++) {
        c->ok[t] = 1;
        for (int r = 0; r < VEM_NDCROW && c->ok[t]; r++)
            for (int k = 0; k < VEM_NHEAD; k++) {
                double s;
                if (!vem_secs_from(cv, VEM_TEMPS[t], VEM_TBL_GAP_C, ambient, CHG_INPUT_W[r], cap, 100.0 - VEM_HEAD[k], &s)) { c->ok[t] = 0; break; }
                c->secs[t][r][k] = (float)s;
            }
    }
}
/* same arithmetic as the 8.1 rows of build_frame() (AC rows do not depend on the battery temperature) */
static float vem_base_secs(const struct car_variant *cv, int in_w, float h, int cap)
{
    float secs = 0.0f, wh_per_pct = cap / 100.0f;
    for (float soc = 100.0f - h; soc < 100.0f; soc += 0.1f) { float p = charge_w(cv, in_w, soc + 0.05f, cap); if (p < 100.0f) p = 100.0f; secs += wh_per_pct * 0.1f / p * 3600.0f; }
    return secs;
}
/* 8.2 = repeated ChargingCurvesAtTemperature {1 battery_temp_celsius f, 2 repeated ChargingCurveAtPower}; returns the sets written */
static int vem_emit_temp_tables(buf_t *curves, const struct car_variant *cv, int cap, const struct vem_ext *ex, struct vem_tbl *cache)
{
    vem_tbl_fill(cache, cv, cap, ex->tbl_ambient);
    int sets = 0; float wh_per_pct = cap / 100.0f;
    for (int t = 0; t < VEM_NTEMP; t++) {
        if (!cache->ok[t]) continue;
        buf_t set; buf_init(&set); buf_i32f(&set, 1, (float)VEM_TEMPS[t]);
        for (size_t c = 0; c < sizeof CHG_INPUT_W / sizeof CHG_INPUT_W[0]; c++) {
            buf_t row; buf_init(&row); buf_vfield(&row, 1, (uint64_t)CHG_INPUT_W[c]);
            for (int k = 0; k < VEM_NHEAD; k++) {
                float secs = c < VEM_NDCROW ? cache->secs[t][c][k] : vem_base_secs(cv, CHG_INPUT_W[c], VEM_HEAD[k], cap);
                buf_t pt; buf_init(&pt);
                buf_vfield(&pt, 1, (uint64_t)(long)(VEM_HEAD[k] * wh_per_pct + 0.5f)); buf_vfield(&pt, 2, (uint64_t)(long)(secs + 0.5f));
                buf_msg(&row, 2, &pt); buf_free(&pt);
            }
            buf_msg(&set, 2, &row); buf_free(&row);
        }
        buf_msg(curves, 2, &set); buf_free(&set); sets++;
    }
    return sets;
}

/* 10 = BatteryPreconditioning {1 repeated {u32 W, f temp}, 2 u32 W, 3 repeated {f temp, u32 additional Wh}, 5 repeated {u32 W, f increase}}.
 * Targets never exceed the observed heater cut-off (Tmin 20 C): the car's own heater stops there. Returns 0 if the model cannot answer. */
static int vem_emit_precond(buf_t *vem, const struct car_variant *cv, int cap, const struct vem_ext *ex)
{
    if (!ex->have_pre || !cv->thermal.enabled) return 0;
    static const int P_IN[4] = { 50000, 100000, 150000, 350000 };
    double stop = cv->thermal.heater_stop_c, peak = cv->dc_peak_w * (double)cap / cv->curve_ref_wh * cv->dc_eff;
    buf_t pre; buf_init(&pre);
    double last_t = -1000;
    for (int i = 0; i < 4; i++) {                      /* ideal pack temperature per charger power = where the cold limit stops binding */
        double need = th_min(P_IN[i] * (double)cv->dc_eff, peak) / 1000.0, t = -20;
        while (t < stop && thermal_limit(cv->thermal.cold, cv->thermal.ncold, t) < need) t += 0.5;
        if (t <= last_t) t = last_t + 0.5;               /* the table has to be ascending in power AND temperature */
        if (t > stop) t = stop;
        last_t = t;
        buf_t e; buf_init(&e); buf_vfield(&e, 1, (uint64_t)P_IN[i]); buf_i32f(&e, 2, (float)t);
        buf_msg(&pre, 1, &e); buf_free(&e);
    }
    buf_vfield(&pre, 2, (uint64_t)(long)(cv->thermal.nominal_heater_kw * 1000.0 + 0.5));
    double prev = 0; int n = 0;
    for (int i = 0; i < 4; i++) {
        double target = i == 3 ? stop : 5.0 + 5.0 * i, wh = ex->pre_live.tmin >= target ? 0 : vem_heater_wh_to(cv, ex->pre_live, ex->pre_ambient, target);
        if (wh < 0) break;
        if (wh < prev) wh = prev;
        buf_t e; buf_init(&e); buf_i32f(&e, 1, (float)target); buf_vfield(&e, 2, (uint64_t)(long)(wh - prev + 0.5));
        buf_msg(&pre, 3, &e); buf_free(&e); prev = wh; n++;
    }
    if (!n) { buf_free(&pre); return 0; }
    for (int i = 0; i < 4; i++) {                      /* temperature rise a 10 -> 80 % charge can add at this charger power (model) */
        struct thermal_state st = { 15, 15 + VEM_TBL_GAP_C };
        int in_w = P_IN[i], ok = 1;
        for (int b = 100; b < 800 && ok; b++) {
            double p = th_max(100, thermal_pack_w(cv, st, in_w, (b + 0.5) / 10, cap));
            double s = cap / 1000.0 / p * 3600;
            thermal_step(&cv->thermal, &st, ex->pre_ambient, 0, p / 1000, s / 60);
            if (!thermal_valid(st)) ok = 0;
        }
        if (!ok) continue;
        buf_t e; buf_init(&e); buf_vfield(&e, 1, (uint64_t)in_w); buf_i32f(&e, 2, (float)(st.tmin - 15 < 0 ? 0 : st.tmin - 15));
        buf_msg(&pre, 5, &e); buf_free(&e);
    }
    buf_msg(vem, 10, &pre); buf_free(&pre);
    return 1;
}
#endif
