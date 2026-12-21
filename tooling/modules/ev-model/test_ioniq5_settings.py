#!/usr/bin/env python3
"""Offline check of the actual manifest and native settings-apply script.
Runs the shell script with all /tmp paths relocated and unrelated AA actions stubbed.
No car, existing NDG files, CAN, or live command pipe are accessed.
"""
import os
import pathlib
import re
import subprocess
import tempfile

MODS = pathlib.Path(__file__).resolve().parents[1]
manifest = (MODS / "MODULES.conf").read_text()
ui = (MODS / "homescreen-pages/NdgAA_EvModel.qml").read_text()
settings = (MODS / "core/settings-apply.sh").read_text()
arm = (MODS / "ev-model/arm.sh").read_text()
keys = {
    "AA_EV_CAP_WH": (0, {70000}),
    "AA_EV_THERMAL": (1, {0, 1, 2}),
    "AA_EV_THERMAL_MIN": (0, set(range(0, 121, 5))),
    "AA_EV_THERMAL_DRIVE": (0, set(range(0, 61, 5))),
    "AA_EV_THERMAL_HEATER": (0, {0, 1, 2}),
    "AA_EV_THERMAL_AMB": (0, set(range(77))),
    "AA_EV_VEM": (1, {0, 1, 2}),
    "AA_EV_HEATPUMP": (0, {0, 1, 2}),
}
for key, (default, required) in keys.items():
    m = re.search(r"^key\s*=\s*" + key + r"\s*\|\s*(\d+)\s*\|\s*([^|]+)", manifest, re.M)
    assert m and int(m[1]) == default and key in ui, key
    spec = m[2].strip()
    if "-" in spec:
        lo, hi, step = map(int, re.fullmatch(r"(\d+)-(\d+)/(\d+)", spec).groups())
        choices = set(range(lo, hi + 1, step))
    else:
        choices = set(map(int, spec.split(",")))
    assert required <= choices and default in choices, key
assert 'w: 70000' in ui
assert 'ev_aa_thermal.json' in arm and 'ev_aa_thermal.json' in ui
assert 'ev_aa_vem.json' in arm and 'ev_aa_vem.json' in ui
assert 'vemNow - vemData.time <= 20' in ui
assert 'EV_AA_VEM' in arm and 'EV_AA_HEATPUMP' in arm
assert 'thermalNow - thermalData.time <= 20' in ui
assert "echo reload" in settings

with tempfile.TemporaryDirectory(prefix="ndg-settings-test-") as d:
    root = pathlib.Path(d)
    tmp = root / "tmp"; tmp.mkdir()
    pd = tmp / ".ndg_tap/aa"; pd.mkdir(parents=True)
    mods = root / "modules"; (mods/"core").mkdir(parents=True); (mods/"android-auto").mkdir()
    stick = root / "stick"; stick.mkdir()
    log = root / "log"; log.touch()
    ram = tmp / ".ndg_settings.conf"
    cfg = tmp / "ev_aa_model.conf"
    pipe = tmp / "ev_aa_model.cmd"
    os.mkfifo(pipe)
    (mods / "_common.sh").write_text(f"""
USB_ROOT='{stick}'
NDG_MODS='{mods}'
L='{log}'
sync() {{ :; }}
T() {{ printf 'TEST RELOAD\\n' >> "$L"; }}
""")
    (mods / "android-auto/_aa_rearm.sh").write_text("""
aa_ev_ok(){ return 0; }
aa_session_active(){ return 1; }
aa_wired_wanted(){ return 1; }
aa_helper_loaded(){ return 1; }
aa_wired_start(){ :; }
""")
    script = mods / "core/settings-apply.sh"
    script.write_text(settings.replace("/tmp/", str(tmp)+"/"))
    # Initial defaults and manual legacy tunable; ensure unrelated options survive.
    initial = {"AA_EV_MODEL": 1, **{k: v[0] for k, v in keys.items()}}
    ram.write_text("".join(f"{k}={v}\n" for k,v in initial.items()))
    cfg.write_text("EV_AA_SOC=50\nEV_AA_CAR=NE\nEV_AA_OUTSIDE_TEMP=12\n"
                   + "".join(f"{k}={v[0]}\n" for k,v in keys.items() if k != "AA_EV_CAP_WH"))
    def choose(key, value, when):
        p = pd / f"{key}_{value}"; p.write_text("1")
        os.utime(p, (when,when))
    def run():
        subprocess.run(["sh",str(script)],check=True,capture_output=True,text=True,timeout=10)
        return cfg.read_text() if cfg.exists() else ""
    target = {"AA_EV_CAP_WH": 70000, "AA_EV_THERMAL": 2, "AA_EV_THERMAL_MIN": 30,
              "AA_EV_THERMAL_DRIVE": 20, "AA_EV_THERMAL_HEATER": 2, "AA_EV_THERMAL_AMB": 26,
              "AA_EV_VEM": 2, "AA_EV_HEATPUMP": 2}
    for k,v in target.items():
        choose(k,v,1001)
    conf = run()
    saved = (stick / "ndg-settings.conf").read_text()
    for k,v in target.items():
        assert f"{k}={v}\n" in saved
        if k != "AA_EV_CAP_WH": assert conf.count(k+"=")==1 and f"{k}={v}\n" in conf
    assert "EV_AA_CAPACITY_WH=70000\n" in conf and "EV_AA_SOC=50\n" in conf
    assert log.read_text().count("TEST RELOAD")==1
    # Active -> Off -> Diagnosis without restart; outside setting can switch back to Auto.
    for when,mode in [(1002,0),(1003,1)]:
        choose("AA_EV_THERMAL",mode,when)
        choose("AA_EV_THERMAL_AMB",0,when)
        conf = run()
        assert f"AA_EV_THERMAL={mode}\n" in conf and conf.count("AA_EV_THERMAL=")==1
        assert "AA_EV_THERMAL_AMB=0\n" in conf and "EV_AA_OUTSIDE_TEMP=12\n" in conf
        assert (stick/"ndg-settings.conf").read_text() == ram.read_text()
    assert log.read_text().count("TEST RELOAD")==3
    run()
    assert log.read_text().count("TEST RELOAD")==3  # same choices: no reload
    # The extended-VEM choices take the same live reload, change nothing else and survive a second pick.
    for when, vem, hp in [(1010, 0, 1), (1011, 1, 0), (1012, 2, 2)]:
        choose("AA_EV_VEM", vem, when); choose("AA_EV_HEATPUMP", hp, when)
        n = log.read_text().count("TEST RELOAD")
        conf = run()
        assert log.read_text().count("TEST RELOAD") == n + 1
        assert conf.count("AA_EV_VEM=") == 1 and f"AA_EV_VEM={vem}\n" in conf
        assert conf.count("AA_EV_HEATPUMP=") == 1 and f"AA_EV_HEATPUMP={hp}\n" in conf
        assert "AA_EV_THERMAL=1\n" in conf and "EV_AA_OUTSIDE_TEMP=12\n" in conf and "EV_AA_CAR=NE\n" in conf
        assert (stick/"ndg-settings.conf").read_text() == ram.read_text()
    assert log.read_text().count("TEST RELOAD")==6
    # Change while shim not loaded: saved choices exist for next arm.
    cfg.unlink()
    choose("AA_EV_THERMAL",2,1004)
    run()
    assert "AA_EV_THERMAL=2\n" in ram.read_text()
    assert log.read_text().count("TEST RELOAD")==6   # no config file (shim not armed): nothing to reload
    # Run the actual boot-time forwarding line in isolation.
    line = next(l.strip() for l in arm.splitlines() if l.strip().startswith("grep -E '^AA_EV_("))
    boot = subprocess.run(["sh","-c",line.replace("/tmp/.ndg_settings.conf",str(ram))],
                          check=True,capture_output=True,text=True).stdout
    assert "AA_EV_THERMAL=2\n" in boot and "AA_EV_THERMAL_MIN=30\n" in boot
    assert "AA_EV_THERMAL_AMB=0\n" in boot
    assert "AA_EV_VEM=2\n" in boot and "AA_EV_HEATPUMP=2\n" in boot
    assert "AA_EV_CAP_WH" not in boot and "AA_EV_MODEL" not in boot     # only the forwarded families
print("Settings tests passed: manifest, persistent 70 kWh, live reload, all modes, startup choices")
