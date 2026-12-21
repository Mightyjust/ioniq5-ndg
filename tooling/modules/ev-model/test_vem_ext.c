/* Host-only test of the extended Google energy-model fields (vem_ext.h + the shim's input collection). No vehicle I/O.
 *   gcc -O2 -std=gnu99 -Wall -Wextra -Wno-unused-function -o /tmp/test_vem_ext test_vem_ext.c -ldl -lpthread
 *   /tmp/test_vem_ext vem_legacy_golden.txt
 * Covers: (1) the legacy frames of every profile are byte-identical to the frames of the version before the extension
 * (FNV-1a of the whole frame, recorded from the unmodified shim); (2) valid / missing / stale / invalid inputs;
 * (3) the wire layout of every new field against the Google v1.2 schema; (4) filters, double-counting guards, sizes. */
#define EV_AA_UNIT_TEST
#include "ev_aa_model_shim.c"
#include <assert.h>

static int near_(double a, double b, double tol) { return a > b - tol && a < b + tol; }
static int fails;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)

/* ---------------------------------------------------------------- minimal protobuf reader (independent of the encoder) */
struct pbf { int field, wire; uint64_t v; const unsigned char *sub; size_t sublen; };
static int pb_next(const unsigned char **p, const unsigned char *end, struct pbf *f)
{
    if (*p >= end) return 0;
    uint64_t tag = 0; int sh = 0;
    while (*p < end) { unsigned char c = *(*p)++; tag |= (uint64_t)(c & 0x7f) << sh; sh += 7; if (!(c & 0x80)) break; }
    f->field = (int)(tag >> 3); f->wire = (int)(tag & 7); f->v = 0; f->sub = NULL; f->sublen = 0;
    if (f->wire == 0) { uint64_t v = 0; sh = 0; while (*p < end) { unsigned char c = *(*p)++; v |= (uint64_t)(c & 0x7f) << sh; sh += 7; if (!(c & 0x80)) break; } f->v = v; }
    else if (f->wire == 5) { if (end - *p < 4) return -1; f->v = (uint64_t)(*p)[0] | (uint64_t)(*p)[1] << 8 | (uint64_t)(*p)[2] << 16 | (uint64_t)(*p)[3] << 24; *p += 4; }
    else if (f->wire == 2) {
        uint64_t l = 0; sh = 0;
        while (*p < end) { unsigned char c = *(*p)++; l |= (uint64_t)(c & 0x7f) << sh; sh += 7; if (!(c & 0x80)) break; }
        if ((uint64_t)(end - *p) < l) return -1;
        f->sub = *p; f->sublen = (size_t)l; *p += l;
    }
    else return -1;
    return 1;
}
static int pb_count(const unsigned char *b, size_t n, int field)
{ const unsigned char *p = b; struct pbf f; int c = 0, r; while ((r = pb_next(&p, b + n, &f)) > 0) if (f.field == field) c++; return r < 0 ? -1 : c; }
static int pb_nth(const unsigned char *b, size_t n, int field, int nth, struct pbf *out)
{ const unsigned char *p = b; struct pbf f; int c = 0; while (pb_next(&p, b + n, &f) > 0) if (f.field == field && c++ == nth) { *out = f; return 1; } return 0; }
static int pb_has(const unsigned char *b, size_t n, int field) { struct pbf f; return pb_nth(b, n, field, 0, &f); }
static double pb_float(struct pbf *f) { uint32_t u = (uint32_t)f->v; float x; memcpy(&x, &u, 4); return x; }
/* frame -> the VehicleEnergyModel bytes (skip the 0x8003 message type, then field 23) */
static int vem_of(const unsigned char *frame, size_t n, const unsigned char **vem, size_t *vn)
{ struct pbf f; if (n < 4 || frame[0] != 0x80 || frame[1] != 0x03) return 0; if (!pb_nth(frame + 2, n - 2, 23, 0, &f)) return 0; *vem = f.sub; *vn = f.sublen; return 1; }
#define SUBOF(var, buf, len, fld) struct pbf var; if (!pb_nth(buf, len, fld, 0, &var)) { printf("FAIL line %d: no field %d\n", __LINE__, fld); fails++; memset(&var, 0, sizeof var); }

static unsigned long long fnv(const unsigned char *b, size_t n)
{ unsigned long long h = 1469598103934665603ULL; for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ULL; } return h; }

/* ---------------------------------------------------------------- helpers */
static const struct car_variant *ne(void) { for (int i = 0; i < NCARS; i++) if (!strcmp(CARS[i].id, "ioniq5-lr-726-rwd")) return &CARS[i]; return NULL; }
static void reset_state(void)
{ memset(&g_hvac_h, 0, sizeof g_hvac_h); memset(&g_aux_f, 0, sizeof g_aux_f); g_cold_a_applied = 0; g_cold_a_init = 0; memset(&g_vem_tbl, 0, sizeof g_vem_tbl);
  g_vem_level = 1; g_heatpump = 0; g_road_a_set = 0; g_ambient_set = 0; g_outside_temp = 15.0f; g_thermal_mode = 1; }
static char *cj(char *dst, size_t n, const char *fmt, ...)    /* a CAN json string */
{ va_list ap; va_start(ap, fmt); vsnprintf(dst, n, fmt, ap); va_end(ap); return dst; }
#define K(key, val, age) "\"" key "\":" val ",\"" key "_OK\":1,\"" key "_AGE\":" age ","
#define JSON(body) "{" body "\"END\":0}"
/* a winter drive: 4.5 C outside, pack 7/9 C, climate 780 W, 12 V 440 W, no heater */
#define BASE_JSON K("AMB", "4.5", "5000") K("BT_MIN", "7", "400") K("BT_MAX", "9", "400") K("ACW", "780", "100") K("LDCW", "440", "100")
static int frame_for(unsigned char **f, size_t *n, const char *json, int soc, struct vem_ext *ex, struct vem_info *inf, int adjusted_thermal, time_t now)
{
    const struct car_variant *v = ne();
    int cap = 70000, cur = soc * cap / 100;
    int on = vem_collect(ex, inf, v, v, cap, now, json, adjusted_thermal);
    build_frame_ex(f, n, v, v, cur, cap, g_outside_temp, v->road_a, NULL, on ? ex : NULL);
    return on;
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    const struct car_variant *cv = ne(); assert(cv && cv->vem_ext && cv->heat_pump == 1 && cv->ncold_a == 2);
    for (int i = 0; i < NCARS; i++) if (&CARS[i] != cv) CHECK(!CARS[i].vem_ext && CARS[i].heat_pump == -1 && CARS[i].ncold_a == 0);
    CHECK(!CAR_FALLBACK.vem_ext);

    /* ============ 1. legacy frames unchanged (golden hashes from the version before the extension) */
    {
        FILE *g = fopen(argv[1], "r"); CHECK(g); char line[256]; int lines = 0, bad = 0;
        for (int i = 0; i < NCARS + 1; i++) {
            const struct car_variant *v = i < NCARS ? &CARS[i] : &CAR_FALLBACK;
            for (int curve = 0; curve < 2; curve++) {
                if (curve && !v->has_curve) continue;
                for (int s = 0; s < 3; s++) {
                    int soc = s == 0 ? 7 : s == 1 ? 55 : 100, cap = v->capacity_wh; float ot = s == 0 ? -5.0f : s == 1 ? 15.0f : 31.5f;
                    unsigned char *f; size_t n; build_frame(&f, &n, v, curve ? v : NULL, (int)((long)soc * cap / 100), cap, ot, v->road_a + (s == 1 ? 30 : 0), NULL);
                    char want[256], got[256];
                    snprintf(got, sizeof got, "%s curve=%d soc=%d len=%zu fnv=%016llx", v->id, curve, soc, n, fnv(f, n));
                    if (!fgets(line, sizeof line, g)) { bad++; free(f); continue; }
                    line[strcspn(line, "\r\n")] = 0; snprintf(want, sizeof want, "%s", line);
                    if (strcmp(want, got)) { printf("golden mismatch\n  want %s\n  got  %s\n", want, got); bad++; }
                    lines++; free(f);
                }
            }
        }
        if (g) fclose(g);
        CHECK(bad == 0 && lines == 27);
        printf("legacy frames: %d of %d identical to the pre-extension version\n", lines - bad, lines);
    }

    /* ============ 2. inactive for every other car / level 0 */
    {
        struct vem_ext ex; struct vem_info inf; char js[2048]; cj(js, sizeof js, JSON(BASE_JSON));
        reset_state();
        for (int i = 0; i < NCARS; i++) if (&CARS[i] != cv) CHECK(!vem_collect(&ex, &inf, &CARS[i], &CARS[i], 49000, 1000, js, 0) && !inf.active);
        CHECK(!vem_collect(&ex, &inf, &CAR_FALLBACK, NULL, 49000, 1000, js, 0));
        g_vem_level = 0; CHECK(!vem_collect(&ex, &inf, cv, cv, 70000, 1000, js, 0) && !inf.active && strstr(inf.why, "AA_EV_VEM=0"));
        unsigned char *f, *g2; size_t n, n2;
        build_frame(&f, &n, cv, cv, 35000, 70000, 15, cv->road_a, NULL);
        frame_for(&g2, &n2, js, 50, &ex, &inf, 0, 1000);                      /* level 0 -> legacy */
        CHECK(n == n2 && !memcmp(f, g2, n)); free(f); free(g2);
        g_vem_level = 1;
        printf("inactive profiles / level 0: legacy frame\n");
    }

    /* ============ 3. level 1 with good inputs */
    unsigned char *legacy; size_t legacy_n;
    build_frame(&legacy, &legacy_n, cv, cv, 35000, 70000, 15, cv->road_a, NULL);
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[2048];
        reset_state(); cj(js, sizeof js, JSON(BASE_JSON));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000));
        const unsigned char *vem; size_t vn; CHECK(vem_of(f, n, &vem, &vn));
        SUBOF(vi, vem, vn, 1);
        struct pbf x;
        CHECK(pb_nth(vi.sub, vi.sublen, 7, 0, &x) && near_(pb_float(&x), 4.5, 1e-6));          /* 1.7 outside = CAN */
        CHECK(pb_nth(vi.sub, vi.sublen, 8, 0, &x) && near_(pb_float(&x), 7.0, 1e-6));          /* 1.8 battery = BT_MIN */
        CHECK(pb_nth(vi.sub, vi.sublen, 5, 0, &x) && x.v == 2);                                /* 1.5 hvac on */
        CHECK(pb_nth(vi.sub, vi.sublen, 11, 0, &x) && x.v == 1);                               /* 1.11 heat pump (profile) */
        CHECK(pb_nth(vi.sub, vi.sublen, 3, 0, &x) && pb_nth(x.sub, x.sublen, 1, 0, &x) && x.v == 35000);   /* current energy untouched */
        CHECK(pb_count(vem, vn, 6) == 1);                                                      /* 6: one entry */
        SUBOF(a0, vem, vn, 6);
        CHECK(!pb_has(a0.sub, a0.sublen, 1));                                                  /* relative time 0 omitted */
        SUBOF(dw, a0.sub, a0.sublen, 3); CHECK(pb_nth(dw.sub, dw.sublen, 1, 0, &x) && x.v == 1200);   /* 780 + 440 = 1220 -> 1200 W */
        CHECK(!pb_has(vem, vn, 9) && !pb_has(vem, vn, 10) && !pb_has(vem, vn, 3) && !pb_has(vem, vn, 5) && !pb_has(vem, vn, 7));
        SUBOF(cc, vem, vn, 8); CHECK(pb_count(cc.sub, cc.sublen, 1) == 9 && !pb_has(cc.sub, cc.sublen, 2));   /* 8.1 only, no 8.2 */
        /* everything else equals the legacy frame: road load, regen and the 8.1 tables are byte-identical */
        const unsigned char *lv; size_t ln; CHECK(vem_of(legacy, legacy_n, &lv, &ln));
        struct pbf l8, l2, l4; CHECK(pb_nth(lv, ln, 8, 0, &l8) && pb_nth(lv, ln, 2, 0, &l2) && pb_nth(lv, ln, 4, 0, &l4));
        SUBOF(r2, vem, vn, 2); SUBOF(r4, vem, vn, 4);
        CHECK(l8.sublen == cc.sublen && !memcmp(l8.sub, cc.sub, cc.sublen));
        CHECK(l2.sublen == r2.sublen && !memcmp(l2.sub, r2.sub, r2.sublen) && l4.sublen == r4.sublen && !memcmp(l4.sub, r4.sub, r4.sublen));
        CHECK(inf.active && ex.have_outside && ex.have_batt && ex.hvac == 2 && ex.heat_pump == 1 && ex.road_a_add == 0 && !ex.temp_tables);
        printf("level 1: 1.5/1.7/1.8/1.11 + 6 present, 2/4/8.1 byte-identical to legacy, frame %zu B (legacy %zu B)\n", n, legacy_n);
        free(f);
    }

    /* ============ 4. missing / stale / invalid inputs */
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[2048]; const unsigned char *vem; size_t vn; struct pbf x;
        reset_state();
        /* no CAN file at all: only the profile heat pump; 1.7 stays the legacy default */
        CHECK(frame_for(&f, &n, NULL, 50, &ex, &inf, 0, 1000) && !ex.have_outside && !ex.have_batt && ex.hvac == 0 && ex.naux == 0 && ex.heat_pump == 1);
        CHECK(vem_of(f, n, &vem, &vn)); SUBOF(vi, vem, vn, 1);
        CHECK(pb_nth(vi.sub, vi.sublen, 7, 0, &x) && near_(pb_float(&x), 15.0, 1e-6) && !pb_has(vi.sub, vi.sublen, 8) && !pb_has(vi.sub, vi.sublen, 5));
        CHECK(!strncmp(inf.outside_src, "default", 7)); free(f);
        /* stale outside temperature (> 120 s) and an out-of-range one */
        reset_state(); cj(js, sizeof js, JSON(K("AMB", "4.5", "130000") K("BT_MIN", "7", "400") K("ACW", "780", "100") K("LDCW", "440", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && !ex.have_outside && ex.have_batt); free(f);
        reset_state(); cj(js, sizeof js, JSON(K("AMB", "99", "100") K("BT_MIN", "7", "400")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && !ex.have_outside); free(f);
        reset_state(); cj(js, sizeof js, JSON(K("AMB", "-41", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && !ex.have_outside); free(f);
        reset_state(); cj(js, sizeof js, "{\"AMB\":4.5,\"AMB_OK\":0,\"AMB_AGE\":-1,\"BT_MIN\":null,\"BT_MIN_OK\":0,\"BT_MIN_AGE\":-1,\"END\":0}");
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && !ex.have_outside && !ex.have_batt); free(f);
        /* stale battery temperature (> 30 s) */
        reset_state(); cj(js, sizeof js, JSON(K("AMB", "4.5", "100") K("BT_MIN", "7", "30001")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.have_outside && !ex.have_batt); free(f);
        /* climate known but the 12 V power missing or stale: hvac yes, no block 6 (a partial sum would understate) */
        reset_state(); cj(js, sizeof js, JSON(K("ACW", "780", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.hvac == 2 && ex.naux == 0); free(f);
        reset_state(); cj(js, sizeof js, JSON(K("ACW", "780", "100") K("LDCW", "440", "10001")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.hvac == 2 && ex.naux == 0); free(f);
        reset_state(); cj(js, sizeof js, JSON(K("ACW", "-5", "100") K("LDCW", "440", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.hvac == 0 && ex.naux == 0); free(f);   /* negative = invalid */
        /* an explicitly configured outside temperature is used when the CAN has none; the CAN value wins when it exists */
        reset_state(); set_kv("EV_AA_OUTSIDE_TEMP", "-3"); cj(js, sizeof js, JSON(K("BT_MIN", "7", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && !ex.have_outside && !strcmp(inf.outside_src, "configured"));
        CHECK(vem_of(f, n, &vem, &vn)); { SUBOF(vi2, vem, vn, 1); CHECK(pb_nth(vi2.sub, vi2.sublen, 7, 0, &x) && near_(pb_float(&x), -3.0, 1e-6)); } free(f);
        cj(js, sizeof js, JSON(K("AMB", "6.5", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.have_outside && !strcmp(inf.outside_src, "CAN")); free(f);
        /* 1.7 is the CURRENT value even while the thermal mode 2 scenario uses another ambient */
        { struct thermal_arrival arr = {{20, 30}, -5.0, 60, 0}; struct vem_ext e2; struct vem_info i2; reset_state(); cj(js, sizeof js, JSON(K("AMB", "4.5", "100")));
          vem_collect(&e2, &i2, cv, cv, 70000, 1000, js, 1); build_frame_ex(&f, &n, cv, cv, 35000, 70000, 15, cv->road_a, &arr, &e2);
          CHECK(vem_of(f, n, &vem, &vn)); SUBOF(vi3, vem, vn, 1); CHECK(pb_nth(vi3.sub, vi3.sublen, 7, 0, &x) && near_(pb_float(&x), 4.5, 1e-6)); free(f); }
        /* heat pump choice */
        reset_state(); g_heatpump = 1; CHECK(frame_for(&f, &n, JSON(BASE_JSON), 50, &ex, &inf, 0, 1000) && ex.heat_pump == 0); free(f);
        g_heatpump = 2; CHECK(frame_for(&f, &n, JSON(BASE_JSON), 50, &ex, &inf, 0, 1000) && ex.heat_pump == 1); free(f);
        g_heatpump = 0; CHECK(frame_for(&f, &n, JSON(BASE_JSON), 50, &ex, &inf, 0, 1000) && ex.heat_pump == 1 && !strcmp(inf.hp_src, "profile"));
        CHECK(vem_of(f, n, &vem, &vn)); { SUBOF(vi4, vem, vn, 1); CHECK(pb_nth(vi4.sub, vi4.sublen, 11, 0, &x) && x.v == 1); } free(f);
        /* settings parsing */
        reset_state(); set_kv("AA_EV_VEM", "2"); CHECK(g_vem_level == 2); set_kv("AA_EV_VEM", "3"); CHECK(g_vem_level == 2);
        set_kv("AA_EV_VEM", "x"); CHECK(g_vem_level == 2); set_kv("EV_AA_VEM", "0"); CHECK(g_vem_level == 0);
        set_kv("AA_EV_HEATPUMP", "2"); CHECK(g_heatpump == 2); set_kv("AA_EV_HEATPUMP", "9"); CHECK(g_heatpump == 2);
        printf("missing / stale / invalid inputs handled\n");
    }

    /* ============ 5. filters */
    {
        struct vem_hyst h; memset(&h, 0, sizeof h);
        CHECK(vem_hvac(&h, 1, 1, 100) == 2);                       /* first sample is taken at once */
        CHECK(vem_hvac(&h, 1, 0, 110) == 2 && vem_hvac(&h, 1, 0, 169) == 2 && vem_hvac(&h, 1, 0, 170) == 1);   /* off only after 60 s */
        CHECK(vem_hvac(&h, 1, 1, 175) == 1 && vem_hvac(&h, 1, 0, 180) == 1);   /* a blip resets the timer */
        CHECK(vem_hvac(&h, 1, 1, 200) == 1 && vem_hvac(&h, 1, 1, 259) == 1 && vem_hvac(&h, 1, 1, 260) == 2);
        CHECK(vem_hvac(&h, 0, 0, 261) == 0 && vem_hvac(&h, 1, 0, 262) == 1);    /* no data -> unknown, then re-init */
        struct vem_auxf a; memset(&a, 0, sizeof a);
        CHECK(vem_aux_filter(&a, 1234, 0) == 1200);
        CHECK(vem_aux_filter(&a, 1500, 5) == 1500);                  /* small step follows */
        CHECK(vem_aux_filter(&a, 6200, 10) == 1500 && vem_aux_filter(&a, 6200, 69) == 1500);   /* heater switched on: held */
        CHECK(vem_aux_filter(&a, 6200, 70) == 6200);                 /* ... and accepted after 60 s */
        CHECK(vem_aux_filter(&a, 1500, 75) == 6200 && vem_aux_filter(&a, 1500, 100) == 6200 && vem_aux_filter(&a, 6300, 110) == 6300);
        CHECK(vem_aux_filter(&a, -50, 120) == 6300);                 /* negative input -> 0 -> big step, still held */
        double ap = 0; int ini = 0;
        CHECK(vem_cold_a_filter(&ap, &ini, 27.4) == 25.0);
        CHECK(vem_cold_a_filter(&ap, &ini, 32.0) == 25.0 && vem_cold_a_filter(&ap, &ini, 55.0) == 55.0);
        CHECK(vem_cold_a_filter(&ap, &ini, 40.0) == 55.0 && vem_cold_a_filter(&ap, &ini, 20.0) == 20.0);
        CHECK(near_(vem_cold_a(cv, 12), 0, 1e-9) && near_(vem_cold_a(cv, 10), 0, 1e-9) && near_(vem_cold_a(cv, 7.5), 27.5, 1e-9));
        CHECK(near_(vem_cold_a(cv, 5), 55, 1e-9) && near_(vem_cold_a(cv, -20), 55, 1e-9));   /* held below the measured range */
        printf("filters: hvac 60 s hysteresis, aux 100 W / 400 W / 60 s, road-load 5 N / 30 N, cold curve\n");
    }

    /* ============ 6. heater in block 6 */
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[2048]; struct pbf x; const unsigned char *vem; size_t vn;
        reset_state(); cj(js, sizeof js, JSON(BASE_JSON K("BT_HEATER", "4700", "20000")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000));
        CHECK(ex.naux == 3 && ex.aux_t[0] == 0 && ex.aux_t[1] > 60 && ex.aux_t[1] < 90 * 60 && ex.aux_t[2] == ex.aux_t[1] + 60);
        CHECK(ex.aux_w[0] == 5900 && ex.aux_w[1] == 5900 && ex.aux_w[2] == 1200 && inf.heater_counted);   /* 780 + 440 + 4700 W, rounded to 100 W; after the heater 1220 -> 1200 */
        printf("heater: [0 s %d W] [%d s %d W] [%d s %d W]\n", ex.aux_w[0], ex.aux_t[1], ex.aux_w[1], ex.aux_t[2], ex.aux_w[2]);
        CHECK(vem_of(f, n, &vem, &vn) && pb_count(vem, vn, 6) == 3);
        { struct pbf e1; CHECK(pb_nth(vem, vn, 6, 1, &e1) && pb_nth(e1.sub, e1.sublen, 1, 0, &x) && (int)x.v == ex.aux_t[1]); }
        free(f);
        /* heater frame older than 120 s: not counted as running */
        reset_state(); cj(js, sizeof js, JSON(BASE_JSON K("BT_HEATER", "4700", "120001")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.naux == 1 && ex.aux_w[0] == 1200 && !inf.heater_counted); free(f);
        /* heater running but no battery temperatures -> duration unknown -> not counted, with a note */
        reset_state(); cj(js, sizeof js, JSON(K("ACW", "780", "100") K("LDCW", "440", "100") K("BT_HEATER", "4700", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.naux == 1 && ex.aux_w[0] == 1200 && inf.notes[0]); free(f);
        /* heater off (0 W) */
        reset_state(); cj(js, sizeof js, JSON(BASE_JSON K("BT_HEATER", "0", "400000")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.naux == 1 && ex.aux_w[0] == 1200); free(f);
        /* pack already warm (Tmin >= 20): the model says the heater is done -> not extended */
        reset_state(); cj(js, sizeof js, JSON(K("AMB", "4.5", "100") K("BT_MIN", "21", "100") K("BT_MAX", "30", "100") K("ACW", "780", "100") K("LDCW", "440", "100") K("BT_HEATER", "4700", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.naux == 1); free(f);
        printf("block 6 heater handling ok\n");
    }

    /* ============ 7. level 2 */
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[4096]; struct pbf x; const unsigned char *vem; size_t vn;
        reset_state(); g_vem_level = 2;
        cj(js, sizeof js, JSON(BASE_JSON));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000));
        CHECK(near_(ex.road_a_add, 55, 1e-9) && ex.temp_tables && ex.have_pre);
        CHECK(vem_of(f, n, &vem, &vn));
        SUBOF(rl, vem, vn, 2); SUBOF(rl1, rl.sub, rl.sublen, 1); CHECK(pb_nth(rl1.sub, rl1.sublen, 1, 0, &x) && near_(pb_float(&x), cv->road_a + 55, 1e-3));
        SUBOF(cc, vem, vn, 8);
        int sets = pb_count(cc.sub, cc.sublen, 2); CHECK(sets >= 5 && sets <= VEM_NTEMP);
        double prev_t = -1000; double t350_cold = 0, t350_warm = 0, t11_a = -1, t11_b = -1;
        for (int i = 0; i < sets; i++) {
            struct pbf set; CHECK(pb_nth(cc.sub, cc.sublen, 2, i, &set));
            struct pbf tt; CHECK(pb_nth(set.sub, set.sublen, 1, 0, &tt)); double T = pb_float(&tt);
            CHECK(T > prev_t); prev_t = T;
            CHECK(pb_count(set.sub, set.sublen, 2) == 9);
            for (int r = 0; r < 9; r++) {
                struct pbf row; CHECK(pb_nth(set.sub, set.sublen, 2, r, &row));
                struct pbf pw; CHECK(pb_nth(row.sub, row.sublen, 1, 0, &pw) && (int)pw.v == CHG_INPUT_W[r]);
                CHECK(pb_count(row.sub, row.sublen, 2) == VEM_NHEAD);
                uint64_t lastwh = (uint64_t)1 << 40, lastsec = (uint64_t)1 << 40;
                for (int k = 0; k < VEM_NHEAD; k++) {
                    struct pbf pt, wh, sec; CHECK(pb_nth(row.sub, row.sublen, 2, k, &pt) && pb_nth(pt.sub, pt.sublen, 1, 0, &wh) && pb_nth(pt.sub, pt.sublen, 2, 0, &sec));
                    CHECK(wh.v < lastwh && sec.v <= lastsec && sec.v > 0); lastwh = wh.v; lastsec = sec.v;       /* headroom and time fall together */
                    if (k == 0 && r == 0 && T < -4) t350_cold = (double)sec.v;
                    if (k == 0 && r == 0 && T > 24) t350_warm = (double)sec.v;
                    if (k == 0 && r == 5) { if (t11_a < 0) t11_a = (double)sec.v; else t11_b = (double)sec.v; }
                }
            }
        }
        CHECK(t350_cold > 0 && t350_warm > 0 && t350_cold > t350_warm * 1.05);      /* a cold pack takes longer than a warm one */
        CHECK(t11_a > 0 && near_(t11_a, t11_b, 1.0));                               /* AC does not depend on the battery temperature */
        /* the AC rows of 8.2 equal those of 8.1 (same headroom, same seconds) */
        {
            struct pbf set0; CHECK(pb_nth(cc.sub, cc.sublen, 2, 0, &set0));
            for (int r = 5; r < 9; r++) {
                struct pbf row82, row81; CHECK(pb_nth(set0.sub, set0.sublen, 2, r, &row82) && pb_nth(cc.sub, cc.sublen, 1, r, &row81));
                for (int k = 0; k < VEM_NHEAD; k++) {
                    struct pbf pt, wh, sec; CHECK(pb_nth(row82.sub, row82.sublen, 2, k, &pt) && pb_nth(pt.sub, pt.sublen, 1, 0, &wh) && pb_nth(pt.sub, pt.sublen, 2, 0, &sec));
                    int found = 0;
                    for (int q = 0; q < pb_count(row81.sub, row81.sublen, 2); q++) {
                        struct pbf p1, w1, s1; pb_nth(row81.sub, row81.sublen, 2, q, &p1); pb_nth(p1.sub, p1.sublen, 1, 0, &w1); pb_nth(p1.sub, p1.sublen, 2, 0, &s1);
                        if (w1.v == wh.v) { found = 1; CHECK(near_((double)s1.v, (double)sec.v, 1.0)); }
                    }
                    CHECK(found);
                }
            }
        }
        /* block 10 */
        SUBOF(b10, vem, vn, 10);
        CHECK(pb_count(b10.sub, b10.sublen, 1) == 4 && pb_nth(b10.sub, b10.sublen, 2, 0, &x) && x.v == 4700);
        { double lt = -1000; uint64_t lp = 0;
          for (int i = 0; i < 4; i++) { struct pbf e, p, t; CHECK(pb_nth(b10.sub, b10.sublen, 1, i, &e) && pb_nth(e.sub, e.sublen, 1, 0, &p) && pb_nth(e.sub, e.sublen, 2, 0, &t));
              CHECK(p.v > lp && pb_float(&t) >= lt && pb_float(&t) <= cv->thermal.heater_stop_c); lp = p.v; lt = pb_float(&t); } }
        { int ne3 = pb_count(b10.sub, b10.sublen, 3); CHECK(ne3 == 4); double lt = -1000; uint64_t tot = 0;
          for (int i = 0; i < ne3; i++) { struct pbf e, t, w; CHECK(pb_nth(b10.sub, b10.sublen, 3, i, &e) && pb_nth(e.sub, e.sublen, 1, 0, &t)); CHECK(pb_float(&t) > lt); lt = pb_float(&t);
              if (pb_nth(e.sub, e.sublen, 2, 0, &w)) tot += w.v; }
          /* from 7 C to 20 C at 4.7 kW the model needs about 2 kWh (measured heating runs: 2.0 - 2.6 kWh for 11 - 13 C) */
          CHECK(tot > 1200 && tot < 3500); printf("block 10: heater energy 7 -> 20 C = %llu Wh\n", (unsigned long long)tot); }
        CHECK(pb_count(b10.sub, b10.sublen, 5) >= 3);
        { uint64_t lp = 0; double lt = -1; for (int i = 0; i < pb_count(b10.sub, b10.sublen, 5); i++) { struct pbf e, p, t; CHECK(pb_nth(b10.sub, b10.sublen, 5, i, &e) && pb_nth(e.sub, e.sublen, 1, 0, &p) && pb_nth(e.sub, e.sublen, 2, 0, &t));
              CHECK(p.v > lp && pb_float(&t) >= lt && pb_float(&t) >= 0 && pb_float(&t) < 40); lp = p.v; lt = pb_float(&t); } }
        printf("level 2: %d x 8.2 sets, block 10, frame %zu B\n", sets, n);
        CHECK(n < 16384);
        free(f);
        /* explicit road-load override: no cold correction */
        reset_state(); g_vem_level = 2; set_kv("EV_AA_ROAD_A", "210");
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.road_a_add == 0); free(f);
        /* no live outside temperature: no cold correction (the cold is not assumed) */
        reset_state(); g_vem_level = 2; cj(js, sizeof js, JSON(K("BT_MIN", "7", "100") K("BT_MAX", "9", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.road_a_add == 0 && ex.temp_tables && ex.have_pre); free(f);
        /* warm outside: no correction; a warm pack gets energy 0 in block 10 */
        reset_state(); g_vem_level = 2; cj(js, sizeof js, JSON(K("AMB", "21", "100") K("BT_MIN", "24", "100") K("BT_MAX", "27", "100")));
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000) && ex.road_a_add == 0);
        CHECK(vem_of(f, n, &vem, &vn)); { SUBOF(b10b, vem, vn, 10); uint64_t tot = 0; for (int i = 0; i < pb_count(b10b.sub, b10b.sublen, 3); i++) { struct pbf e, w; pb_nth(b10b.sub, b10b.sublen, 3, i, &e); if (pb_nth(e.sub, e.sublen, 2, 0, &w)) tot += w.v; } CHECK(tot == 0); } free(f);
        /* thermal mode 2 sends its own temperature-corrected 8.1: no 8.2 / 10 on top (the temperature would count twice) */
        reset_state(); g_vem_level = 2; cj(js, sizeof js, JSON(BASE_JSON));
        { struct vem_ext e2; struct vem_info i2; vem_collect(&e2, &i2, cv, cv, 70000, 1000, js, 1); CHECK(!e2.temp_tables && !e2.have_pre && i2.notes[0]); }
        CHECK(frame_for(&f, &n, js, 50, &ex, &inf, 1, 1000)); CHECK(vem_of(f, n, &vem, &vn) && !pb_has(vem, vn, 10)); { SUBOF(c2, vem, vn, 8); CHECK(!pb_has(c2.sub, c2.sublen, 2)); } free(f);
        /* a pack outside the profile's size band gets none of the thermal tables */
        reset_state(); g_vem_level = 2; { struct vem_ext e2; struct vem_info i2; vem_collect(&e2, &i2, cv, cv, 77400, 1000, js, 0); CHECK(!e2.temp_tables && !e2.have_pre); }
        printf("level 2 guards ok\n");
    }

    /* ============ 8. block 9 (charging time while plugged in) */
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[2048]; struct pbf x; const unsigned char *vem; size_t vn;
        reset_state(); g_vem_level = 2;
        cj(js, sizeof js, JSON(K("CHG", "1", "100") K("CHGQ", "0", "100") K("RTIME", "95", "100") K("TSOC", "80", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && ex.have_ctime && ex.ctime_wh == 56000 && ex.ctime_s == 5700);
        CHECK(vem_of(f, n, &vem, &vn)); { SUBOF(b9, vem, vn, 9); CHECK(pb_nth(b9.sub, b9.sublen, 1, 0, &x) && x.v == 56000); SUBOF(tr, b9.sub, b9.sublen, 2); CHECK(pb_nth(tr.sub, tr.sublen, 1, 0, &x) && x.v == 5700); }
        free(f);
        cj(js, sizeof js, JSON(K("CHG", "1", "100") K("CHGQ", "1", "100") K("RTIMEQ", "30", "100") K("RTIME", "999", "100") K("TSOCQ", "80", "100") K("TSOC", "100", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && ex.have_ctime && ex.ctime_s == 1800 && ex.ctime_wh == 56000); free(f);        /* DC uses the quick-charge keys */
        cj(js, sizeof js, JSON(K("CHG", "1", "100") K("CHGQ", "0", "100") K("RTIME", "95", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && ex.have_ctime && ex.ctime_wh == 70000); free(f);                             /* no target: 100 % */
        cj(js, sizeof js, JSON(K("CHG", "0", "100") K("RTIME", "95", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && !ex.have_ctime); free(f);                                                    /* not charging */
        cj(js, sizeof js, JSON(K("CHG", "1", "100") K("RTIME", "0", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && !ex.have_ctime); free(f);                                                    /* 0 min = unknown */
        cj(js, sizeof js, JSON(K("CHG", "1", "100") K("RTIME", "5000", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && !ex.have_ctime); free(f);                                                    /* > 24 h = invalid */
        cj(js, sizeof js, JSON(K("CHG", "1", "40000") K("RTIME", "95", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && !ex.have_ctime); free(f);                                                    /* stale state */
        reset_state(); g_vem_level = 1; cj(js, sizeof js, JSON(K("CHG", "1", "100") K("RTIME", "95", "100")));
        CHECK(frame_for(&f, &n, js, 20, &ex, &inf, 0, 1000) && !ex.have_ctime); free(f);                                                    /* level 1 never sends 9 */
        printf("block 9 gates ok\n");
    }

    /* ============ 9. status file */
    {
        struct vem_ext ex; struct vem_info inf; unsigned char *f; size_t n; char js[2048], ser[2048];
        reset_state(); g_vem_level = 2; cj(js, sizeof js, JSON(BASE_JSON));
        frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000);
        FILE *t = tmpfile(); vem_status_json(t, 1234, &ex, &inf, n); rewind(t); size_t got = fread(ser, 1, sizeof ser - 1, t); ser[got] = 0; fclose(t); free(f);
        CHECK(strstr(ser, "\"time\":1234") && strstr(ser, "\"level\":2") && strstr(ser, "\"active\":1") && strstr(ser, "\"outside_c\":4.5") && strstr(ser, "\"outside_source\":\"CAN\"")
              && strstr(ser, "\"battery_c\":7.0") && strstr(ser, "\"hvac\":\"on\"") && strstr(ser, "\"heat_pump\":1") && strstr(ser, "\"aux_w\":1200") && strstr(ser, "\"road_a_add\":55")
              && strstr(ser, "\"temp_tables\":1") && strstr(ser, "\"precond\":1") && strstr(ser, "\"charge_time\":0"));
        printf("status: %s\n", ser);
        frame_for(&f, &n, NULL, 50, &ex, &inf, 0, 1000); free(f);
        t = tmpfile(); vem_status_json(t, 1235, &ex, &inf, n); rewind(t); got = fread(ser, 1, sizeof ser - 1, t); ser[got] = 0; fclose(t);
        CHECK(strstr(ser, "\"outside_c\":null") && strstr(ser, "\"battery_c\":null") && strstr(ser, "\"aux_w\":null") && strstr(ser, "\"hvac\":\"unknown\""));
        g_vem_level = 0; frame_for(&f, &n, js, 50, &ex, &inf, 0, 1000); free(f);
        t = tmpfile(); vem_status_json(t, 1236, &ex, &inf, n); rewind(t); got = fread(ser, 1, sizeof ser - 1, t); ser[got] = 0; fclose(t);
        CHECK(strstr(ser, "\"active\":0") && strstr(ser, "\"fields\":[]"));
    }
    free(legacy);
    if (fails) { printf("%d CHECK(S) FAILED\n", fails); return 1; }
    printf("extended energy model tests passed\n");
    return 0;
}
