/* Host-only test: no constructor / no injection, no vehicle I/O. */
#define EV_AA_UNIT_TEST
#include "ev_aa_model_shim.c"
#include <assert.h>

static int near(double a, double b, double tol) { return a > b-tol && a < b+tol; }
static void replay_checkpoints(const struct thermal_profile *p, const char *path)
{
    FILE *f = fopen(path, "r"); assert(f);
    char line[256], name[32], prev_name[32] = "";
    struct thermal_state s = {0,0};
    double t, lo, hi, amb, kw, prev_t = 0, prev_kw = 0, error2 = 0;
    int n = 0;
    assert(fgets(line, sizeof line, f));
    while (fgets(line, sizeof line, f)) {
        assert(sscanf(line,"%31[^,],%lf,%lf,%lf,%lf,%lf",name,&t,&lo,&hi,&amb,&kw)==6);
        if (strcmp(name,prev_name)) {
            s.tmin = lo; s.tmax = hi; prev_t = t; prev_kw = kw;
            snprintf(prev_name,sizeof prev_name,"%s",name); continue;
        }
        /* Last checkpoint after heater off uses 0 kW over that interval.
         * records4 shutdown is only bracketed by a gap; using last active time. */
        thermal_step(p, &s, amb, kw != prev_kw ? kw : prev_kw, 0, t-prev_t);
        printf("%s %5.2f min actual %.0f/%.0f model %.2f/%.2f\n",name,t,lo,hi,s.tmin,s.tmax);
        assert(near(s.tmin,lo,2.1) && near(s.tmax,hi,2.1));
        error2 += (s.tmin-lo)*(s.tmin-lo)+(s.tmax-hi)*(s.tmax-hi); n += 2;
        prev_t = t; prev_kw = kw;
    }
    fclose(f);
    assert(n == 18 && error2/n < 1.5);
    printf("checkpoint mean squared error: %.3f C^2\n",error2/n);
}
int main(int argc, char **argv)
{
    assert(argc == 2);
    const struct car_variant *cv = NULL;
    for (int i = 0; i < NCARS; i++) {
        if (!strcmp(CARS[i].id,"ioniq5-lr-726-rwd")) cv = &CARS[i];
        else assert(!CARS[i].thermal.enabled);
    }
    assert(cv && cv->thermal.enabled && cv->capacity_wh == 70000);
    assert(!CAR_FALLBACK.thermal.enabled);
    replay_checkpoints(&cv->thermal, argv[1]);

    struct thermal_state s = {6,8};
    struct thermal_arrival a;
    assert(thermal_forecast(&cv->thermal,s,5,50,70000,12,4.65,0,&a));
    printf("paired live-log replay (12min): %.2f/%.2f C\n",a.temp.tmin,a.temp.tmax);
    assert(near(a.temp.tmin,9,2.5) && near(a.temp.tmax,20,2.5));
    assert(near(a.heater_kwh,.93,.01));
    assert(thermal_forecast(&cv->thermal,s,5,50,70000,40,4.65,0,&a));
    assert(a.heater_kwh < 4.65 * 40/60 && a.temp.tmin >= 20);
    struct thermal_arrival cold, warm, driven;
    assert(thermal_forecast(&cv->thermal,s,-5,50,70000,30,0,0,&cold));
    assert(thermal_forecast(&cv->thermal,s,15,50,70000,30,0,0,&warm));
    assert(warm.temp.tmin > cold.temp.tmin && warm.temp.tmax > cold.temp.tmax);
    assert(thermal_forecast(&cv->thermal,s,5,50,70000,30,0,20,&driven));
    assert(near(driven.soc,50-10000.0/70000*100,.01));
    assert(!thermal_forecast(&cv->thermal,s,5,1,70000,30,0,20,&driven));
    assert(!thermal_forecast(&cv->thermal,(struct thermal_state){20,10},5,50,70000,30,0,0,&driven));
    assert(!thermal_forecast(&cv->thermal,s,100,50,70000,30,0,0,&driven));

    assert(thermal_pack_w(cv,(struct thermal_state){18,27},350000,30,70000) <= 115000);
    assert(thermal_pack_w(cv,(struct thermal_state){30,42},350000,45,70000) <= 150000);
    assert(thermal_pack_w(cv,s,11000,30,70000) == charge_w(cv,11000,30,70000));
    struct thermal_arrival ready = {{22,28},14.5,17,0};
    double table[TH_BINS+1];
    assert(thermal_table(cv,&ready,350000,70000,table));
    for (int i=0;i<TH_BINS;i++) assert(table[i]>table[i+1]);
    double eta = (thermal_remaining(table,17)-thermal_remaining(table,79.5))/60;
    printf("DC350 modeled 17->79.5%%: %.2f min (observed 15.94 min)\n",eta);
    assert(eta > 10 && eta < 24);

    double v;
    assert(fresh_num("{\"BT_MIN\":0,\"BT_MIN_OK\":1,\"BT_MIN_AGE\":12}","BT_MIN",30000,&v) && v==0);
    assert(!fresh_num("{\"BT_MIN\":0,\"BT_MIN_OK\":0,\"BT_MIN_AGE\":12}","BT_MIN",30000,&v));
    assert(!fresh_num("{\"BT_MIN\":5,\"BT_MIN_OK\":1,\"BT_MIN_AGE\":30001}","BT_MIN",30000,&v));
    assert(!fresh_num("{\"BT_MIN\":5,\"BT_MIN_OK\":1}","BT_MIN",30000,&v));
    assert(!fresh_num("{\"BT_MIN\":null,\"BT_MIN_OK\":1,\"BT_MIN_AGE\":12}","BT_MIN",30000,&v));
    const char *json = "{\"BT_MIN\":6,\"BT_MIN_OK\":1,\"BT_MIN_AGE\":500,\"BT_MAX\":8,\"BT_MAX_OK\":1,\"BT_MAX_AGE\":800,\"BT_HEATER\":4700,\"BT_HEATER_OK\":1,\"BT_HEATER_AGE\":100}";
    struct thermal_state live;
    double heater;
    const char *ambient_src;
    g_thermal_minutes = 12;
    assert(thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src)); /* no ambient */
    set_kv("EV_AA_OUTSIDE_TEMP","5");
    assert(!thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    assert(near(heater,4.7,.01) && !strcmp(ambient_src,"configured"));
    assert(thermal_arrival_from_json(NULL,cv,70000,50,&live,&a,&heater,&ambient_src));
    assert(thermal_arrival_from_json(json,cv,77400,50,&live,&a,&heater,&ambient_src));
    assert(thermal_arrival_from_json("{\"BT_MIN\":6,\"BT_MIN_OK\":1,\"BT_MIN_AGE\":500}",cv,70000,50,&live,&a,&heater,&ambient_src));
    set_kv("EV_AA_THERMAL_MINUTES","bad");
    assert(thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    g_thermal_config_ok=1;
    /* UI settings arrive after manual EV_AA_* entries. The encoded outside
     * temperature is separate from the legacy AA outside-temperature input. */
    set_kv("AA_EV_THERMAL","2");
    set_kv("AA_EV_THERMAL_MIN","30");
    set_kv("AA_EV_THERMAL_DRIVE","15");
    set_kv("AA_EV_THERMAL_HEATER","2");
    set_kv("AA_EV_THERMAL_AMB","26"); /* -5 C */
    assert(g_thermal_mode==2 && g_thermal_minutes==30 && g_thermal_drive_kw==15 && g_thermal_heater==1);
    assert(!thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    assert(a.ambient_c==-5 && near(heater,4.7,.01) && !strcmp(ambient_src,"manual") && g_outside_temp==5);
    FILE *status=tmpfile(); assert(status);
    thermal_status_json(status,1234,json,NULL,&a,1,18.3);
    rewind(status); char serialized[2048]; size_t got=fread(serialized,1,sizeof serialized-1,status);
    serialized[got]=0; fclose(status);
    assert(strstr(serialized,"\"time\":1234") && strstr(serialized,"\"adjusted\":1") &&
           strstr(serialized,"\"ambient\":-5.0") && strstr(serialized,"\"heater_kw\":4.70") &&
           strstr(serialized,"\"error\":\"\"") && strstr(serialized,"\"dc350_to80_min\":18.3"));
    printf("ui snapshot: %s\n",serialized);
    set_kv("AA_EV_THERMAL_AMB","0"); /* explicit Auto: do not use old manual 5 C */
    assert(thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    set_kv("AA_EV_THERMAL_AMB","36");  /* 5 C */
    set_kv("AA_EV_THERMAL_HEATER","1"); /* off scenario */
    assert(!thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src) && heater==0);
    set_kv("AA_EV_THERMAL","0");
    assert(thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    status=tmpfile(); assert(status);
    thermal_status_json(status,1235,NULL,"disabled/no thermal profile",NULL,0,-1);
    rewind(status); got=fread(serialized,1,sizeof serialized-1,status); serialized[got]=0; fclose(status);
    assert(strstr(serialized,"\"mode\":0") && strstr(serialized,"\"adjusted\":0") &&
           strstr(serialized,"\"tmin\":null") && strstr(serialized,"\"heater_kw\":null") &&
           strstr(serialized,"\"arrival_min\":null"));
    printf("ui disabled snapshot: %s\n",serialized);
    set_kv("AA_EV_THERMAL","1");
    assert(g_thermal_mode==1);
    set_kv("AA_EV_THERMAL_MIN","17"); /* not a registered step */
    assert(!g_thermal_config_ok && thermal_arrival_from_json(json,cv,70000,50,&live,&a,&heater,&ambient_src));
    g_thermal_config_ok=1;
    struct thermal_arrival second = {{18,27},10,10,0};
    assert(thermal_table(cv,&second,150000,70000,table));
    printf("DC150 modeled 10->79.5%%: %.2f min (observed 21.62 min, unknown charger limit)\n",
       (thermal_remaining(table,10)-thermal_remaining(table,79.5))/60);
    unsigned char *base, *adapted, *fallback; size_t nb, na, nf;
    assert(!build_frame(&base,&nb,cv,cv,11900,70000,15,cv->road_a,NULL));
    int on = build_frame(&adapted,&na,cv,cv,11900,70000,15,cv->road_a,&ready);
    assert(on && (nb != na || memcmp(base,adapted,nb)));
    struct thermal_arrival bad = {{35,20},14.5,17,0};
    assert(!build_frame(&fallback,&nf,cv,cv,11900,70000,15,cv->road_a,&bad));
    assert(nb==nf && !memcmp(base,fallback,nb));
    free(base); free(adapted); free(fallback);
    /* Even an arrival accidentally provided to another car cannot change it. */
    assert(!build_frame(&base,&nb,&CARS[0],&CARS[0],32830,49000,15,196,NULL));
    assert(!build_frame(&adapted,&na,&CARS[0],&CARS[0],32830,49000,15,196,&ready));
    assert(nb==na && !memcmp(base,adapted,nb)); free(base); free(adapted);
    puts("thermal tests passed");
    return 0;
}
