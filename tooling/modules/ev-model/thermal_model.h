/* Experimental, passive two-node thermal forecast. Included after cars_gen.h
 * and charge_w(). No I/O, CAN messages, BMS commands or external libraries. */
#ifndef NDG_THERMAL_MODEL_H
#define NDG_THERMAL_MODEL_H
struct thermal_state { double tmin, tmax; };
struct thermal_arrival {
    struct thermal_state temp;
    double ambient_c, soc, heater_kwh;
};
static double th_min(double a, double b) { return a < b ? a : b; }
static double th_max(double a, double b) { return a > b ? a : b; }
static int thermal_valid(struct thermal_state s)
{
    return s.tmin >= -30 && s.tmax <= 60 && s.tmax >= s.tmin && s.tmax - s.tmin <= 25;
}

/* dt in minutes, power in kW. The same I^2 proxy is used for driving and DC
 * (driving coefficient is unvalidated; use a supplied average load scenario).
 * The two nodes represent measured extrema, not physical cell heat capacities. */
static void thermal_step(const struct thermal_profile *p, struct thermal_state *s,
                         double ambient, double heater_kw, double pack_kw, double dt)
{
    while (dt > 1e-8) {
        double h = th_min(dt, 0.1), gap = s->tmax - s->tmin;
        double q = pack_kw / 100.0; q *= q;
        double lo = s->tmin + h * (p->min_coupling * gap - p->ambient_loss * (s->tmin - ambient) + p->dc_min_gain * q);
        double hi = s->tmax + h * (-p->max_coupling * gap - p->ambient_loss * (s->tmax - ambient) + p->heater_gain * heater_kw + p->dc_max_gain * q);
        s->tmin = lo; s->tmax = th_max(lo, hi); dt -= h;
    }
}
/* Heater is assumed to remain in its selected scenario until the observed
 * 20 C minimum-temperature cutoff; no automatic restart or BMS claim. */
static int thermal_forecast(const struct thermal_profile *p, struct thermal_state start,
                            double ambient, double soc, int capacity_wh, double minutes,
                            double heater_kw, double drive_kw, struct thermal_arrival *out)
{
    if (!p->enabled || !thermal_valid(start) || !(ambient >= -30 && ambient <= 45) ||
        !(soc >= 0 && soc <= 100) || capacity_wh < 1000 || !(minutes >= 0 && minutes <= 120) ||
        !(heater_kw >= 0 && heater_kw <= 6) || !(drive_kw >= 0 && drive_kw <= 60)) return 0;
    out->temp = start; out->ambient_c = ambient; out->soc = soc; out->heater_kwh = 0;
    for (double left = minutes; left > 1e-8;) {
        double dt = th_min(left, 0.1);
        if (out->temp.tmin >= p->heater_stop_c) heater_kw = 0;
        thermal_step(p, &out->temp, ambient, heater_kw, drive_kw, dt);
        out->heater_kwh += heater_kw * dt / 60;
        out->soc -= (drive_kw + heater_kw) * dt / 60 * 100000 / capacity_wh;
        if (out->soc < 0 || !thermal_valid(out->temp)) return 0;
        left -= dt;
    }
    return 1;
}
static double thermal_limit(const double points[][2], int n, double t)
{
    if (t <= points[0][0]) return points[0][1];
    for (int i = 1; i < n; i++) {
        if (t <= points[i][0])
            return points[i-1][1] + (points[i][1] - points[i-1][1]) *
                   (t - points[i-1][0]) / (points[i][0] - points[i-1][0]);
    }
    return points[n-1][1];
}
static double thermal_pack_w(const struct car_variant *cv, struct thermal_state s,
                             int input_w, double soc, int capacity_wh)
{
    double base = charge_w(cv, input_w, (float)soc, capacity_wh);
    if (input_w <= 22000) return base;  /* AC unchanged */
    /* Limits are pack-side kW; base already includes DC efficiency. */
    double cold = thermal_limit(cv->thermal.cold, cv->thermal.ncold, s.tmin);
    double hot = thermal_limit(cv->thermal.hot, cv->thermal.nhot, s.tmax);
    return th_min(base, 1000 * th_min(cold, hot));
}
/* One scenario, not universal time-to-full: SOC below arrival uses frozen
 * arrival temperature; from arrival onward the DC trajectory evolves.
 * All headroom points are suffix integrals of the SAME trajectory. */
#define TH_BINS 1000
static int thermal_table(const struct car_variant *cv, const struct thermal_arrival *a,
                         int input_w, int capacity_wh, double seconds[TH_BINS + 1])
{
    if (!cv->thermal.enabled || !thermal_valid(a->temp) || !(a->soc >= 0 && a->soc <= 100)) return 0;
    struct thermal_state state = a->temp;
    int start = (int)(a->soc * 10 + 0.5);
    for (int i = 0; i < TH_BINS; i++) {
        double p = th_max(100, thermal_pack_w(cv, state, input_w, (i + 0.5) / 10, capacity_wh));
        seconds[i] = capacity_wh / 1000.0 / p * 3600;
        if (i >= start && input_w > 22000) {
            thermal_step(&cv->thermal, &state, a->ambient_c, 0, p / 1000, seconds[i] / 60);
            if (!thermal_valid(state)) return 0;  /* outside model domain -> baseline */
        }
    }
    seconds[TH_BINS] = 0;
    for (int i = TH_BINS - 1; i >= 0; i--) seconds[i] += seconds[i+1];
    return 1;
}
static double thermal_remaining(const double seconds[TH_BINS + 1], double soc)
{
    double x = th_max(0, th_min(100, soc)) * 10;
    int i = (int)x;
    if (i >= TH_BINS) return 0;
    return seconds[i] + (seconds[i+1] - seconds[i]) * (x-i);
}
#endif
