#!/usr/bin/env python3
"""Offline regression for NE Gen5W signal decoding. No CAN sockets, no vehicle required.
Run from anywhere: python3 test_ioniq5_ne.py [optional real can_all.log].
"""
import csv
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
FIXTURE = '''# ndg_canrx buses: 0=can0 1=can1 2=can2
40 can1 237 8 00 35 9A 00 00 BF 1B 00
44 can1 2FC 8 2D 00 06 07 00 00 8F 9D
100 can1 364 8 00 04 00 00 08 08 00 05
5000 can1 25D 8 00 B4 2F 00 00 80 B4 70
5100 can0 2FC 8 00 00 06 00 00 00 00 9C
6000 can0 237 8 00 00 00 00 00 00 00 00
7000 can1 2FC 8 52 00 09 14 00 1A 8E 99
7100 can1 237 8 00 15 97 00 00 9B 1B 00
7200 can1 364 8 10 04 00 B9 1B 1C 00 05
8000 can1 364 3 00 00 00
9000 can0 364 8 00 00 00 00 00 00 00 00
9500 can1 2FC 8 52 00 09 01 00 00 00 99
10000 can1 147 8 01 04 7D 00 80 89 05 00
11000 can1 2FB 8 A9 17 23 04 E4 07 C4 C5
11100 can1 236 8 81 97 A3 00 9E 49 DA 60
11200 can1 25C 8 00 00 18 00 3D 59 09 00
11300 can0 2FB 8 A9 17 23 04 E4 07 20 30
11400 can1 2FB 8 A9 17 23 04 E4 07 C5 C4
11500 can1 236 3 81 97 A3
11600 can0 25C 8 00 00 18 00 01 00 09 00
11700 can1 364 8 00 04 00 B9 1B 1C 00 FD
11800 can1 364 8 00 04 00 B9 1B 1C 00 7F
11900 can1 237 8 00 15 92 00 00 03 1B 00
11950 can1 2FC 8 C7 02 08 0C 00 00 8A 94
12010 can1 237 8 00 45 92 00 00 CF 1B 00
12020 can1 2FC 8 83 FE 08 0C 00 00 8A 94
12100 can0 2FC 8 C7 02 08 0C 00 00 8A 94
12200 can1 2FC 3 C7 02 08
12300 can1 2FC 8 FF 7F 08 0C 00 00 8A 94
13000 can1 147 8 01 04 7D 00 80 89 05 00
'''

# NE chassis, real frames of the 2026-12-20 drive (about 22 km/h, a left-hand bend; see FIELDS.md "Chassis"):
# 0x0A2 wheels FL FR RL RR, 0x0EC steering, 0x04C yaw + lateral, 0x176 longitudinal (can1 only). The first lines mark the family.
CHASSIS = '''40 can1 237 8 00 35 9A 00 00 BF 1B 00
44 can1 2FC 8 2D 00 06 07 00 00 8F 9D
20000 can1 0A2 8 D4 02 A3 02 D5 02 AC 02
20001 can1 0EC 8 C7 07 99 0E 6C FB 00 01
20002 can1 04C 8 48 74 44 77 F4 83 60 00
20003 can1 176 8 E1 87 61 00 C3 03 00 00
20004 can0 316 8 00 00 00 F0 0C 80 08 00
21000 can0 0A2 8 FF 03 FF 03 FF 03 FF 03
21001 can1 0A2 8 D4 02 FF 3F D5 02 AC 02
21002 can1 0A2 3 D4 02 A3
21003 can1 04C 8 00 00 00 00 F4 83 60 00
21004 can1 176 8 E1 87 61 00 00 00 00 00
22000 can0 316 8 00 00 00 00 00 80 08 00
'''
CHASSIS_BAD_STEER = CHASSIS + '''23000 can1 0EC 8 C7 07 99 0E FF 7F 00 01
'''

# NE 2026-12-21 (real frames of a 62 min drive, paired with the Car Scanner log; the last two 481 / 31C lines are synthetic edge cases):
NE21 = '''40 can1 237 8 00 35 9A 00 00 BF 1B 00
44 can1 2FC 8 2D 00 06 07 00 00 8F 9D
500 can1 31C 8 5B 7D 00 01 01 57 76 FF
1500 can1 148 8 00 00 53 00 00 59 40 05
2500 can1 147 8 01 04 7D 00 80 66 04 00
3500 can1 481 8 1F C5 88 08 FE 30 40 00
4500 can1 1AB 8 E3 EA C2 00 70 60 10 01
5500 can1 1AB 8 6A 92 8B 00 71 08 84 00
6500 can1 31C 8 5F 84 00 00 00 5D 84 FF
7500 can0 31C 8 50 84 00 00 00 5D 84 FF
7600 can1 31C 3 20 84 00
7700 can1 364 8 00 04 00 B9 1B 1C 00 09
7800 can1 31C 8 FF 84 00 00 00 5D 84 FF
8500 can1 481 8 00 00 18 FC 00 00 00 00
9500 can1 147 8 01 04 7D 00 80 00 00 00
10500 can1 148 8 00 00 53 00 00 08 40 05
11500 can1 237 8 00 35 9A 00 00 BF 1B 00
'''

# NE consumption (real frames of the 2026-12-21 drive / the 2026-12-20 heater recording): climate total 0x092, LDC 0x257, heater flag 0x364 B0
NE_POWER = '''40 can1 237 8 00 35 9A 00 00 BF 1B 00
50 can1 253 8 00 00 00 00 00 00 00 00
51 can1 2D8 8 00 00 00 00 00 00 00 00
52 can1 257 8 00 94 2A 29 6E 07 00 94
53 can1 092 8 21 00 00 00 20 02 00 00
500 can1 2FC 8 2D 00 06 07 00 00 8F 9D
1500 can1 25D 8 00 B4 2F 00 00 80 B4 70
2500 can1 364 8 10 04 00 7D 0E 0D 00 05
3500 can1 364 8 00 04 00 1E 05 05 00 05
4500 can1 092 8 21 00 00 00 20 02 00 00
5500 can0 092 8 30 00 00 00 40 03 00 00
'''

def value(row, key):
    s = row[key].rstrip('~')
    return float(s) if s else None

def replay(binpath, work, capture, code):
    conf = work / 'car.conf'
    conf.write_text('CARTYPE=' + code + '\nOPTCANDB=2\n')
    data = subprocess.check_output([str(binpath), '--timeline', str(capture), '1000'],
                                   env={**os.environ, 'NDG_CARCONF': str(conf)}, text=True)
    return list(csv.DictReader(io.StringIO(data), delimiter='\t'))

def fast(binpath, work, capture, code):
    # --replay writes the 100 ms fast feed (hub.f) too; read its last state
    conf = work / 'car.conf'
    conf.write_text('CARTYPE=' + code + '\nOPTCANDB=2\n')
    out = work / 'fast.json'
    if out.exists():
        out.unlink()
    subprocess.run([str(binpath), '--replay', str(capture), str(work / 'state.json')], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   env={**os.environ, 'NDG_CARCONF': str(conf), 'NDG_FAST': str(out)})
    import json
    return json.loads(out.read_text())

def near(a, b, tol=0.011):
    return abs(a - b) <= tol

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    binary = work / 'ndg_canrx'
    subprocess.run(['gcc', '-O2', '-Wall', '-Wno-misleading-indentation', '-o', str(binary), str(HERE / 'ndg_canrx.c')], check=True)
    fixture = work / 'capture.log'
    fixture.write_text(FIXTURE)
    rows = replay(binary, work, fixture, 'NE')
    assert value(rows[1], 'BT_MAX') == 7
    assert value(rows[1], 'BMSSOC') == 77
    assert value(rows[1], 'BATT_V') == 710.3
    assert value(rows[6], 'BT_MAX') == 7  # sparse can0 mirror has zero B3
    assert value(rows[6], 'BT_HEATER') == 4700
    assert value(rows[8], 'BT_MAX') == 20
    assert value(rows[8], 'BT_MIN') == 9
    assert value(rows[8], 'BMSSOC') == 75.5
    assert value(rows[8], 'BATT_V') == 706.7
    assert value(rows[8], 'COOL_ACT') == 185
    assert value(rows[8], 'BT_HEATER_TEMP') == 27
    assert value(rows[8], 'BT_WCS_INLET') == 28
    assert value(rows[10], 'BT_MAX') == 20  # invalid min > max never overwrites it
    assert value(rows[10], 'BT_WCS_INLET') == 28  # wrong bus/malformed never overwrite it
    assert value(rows[8], 'BT_INLET') is None  # not the same OBD parameter
    # pack current 0x2FC B0:B1 (signed x0.1 A, + = discharge) and BATT_KW = current x the latest 0x237 voltage (<= 10 s old)
    assert value(rows[1], 'BATT_A') == 4.5 and value(rows[1], 'BATT_KW') == 3.20     # 710.3 V x 4.5 A
    assert value(rows[6], 'BATT_A') == 4.5     # the can0 0x2FC mirror (B0:B1 = 0) never overwrites the can1 current
    assert value(rows[8], 'BATT_A') == 8.2 and value(rows[8], 'BATT_KW') == 5.82     # voltage 6.96 s old is still used
    assert value(rows[10], 'BATT_KW') == 5.79                                        # 706.7 V x 8.2 A, voltage fresh
    # real drive frames: +71.1 A at 691.5 V, then regeneration -38.1 A at 711.9 V; can0 / short / 0x7FFF frames are ignored
    assert value(rows[12], 'BATT_A') == 71.1 and value(rows[12], 'BATT_KW') == 49.17
    assert value(rows[-1], 'BATT_A') == -38.1 and value(rows[-1], 'BATT_KW') == -27.12
    assert value(rows[1], 'AMB') is None and value(rows[8], 'AMB') is None  # 0x364 B7 is NOT the outside temperature (Car Scanner 2026-12-21)
    last = rows[-1]
    assert value(last, 'AMB') is None
    assert value(last, 'CV_MIN') == 3.92 and value(last, 'CV_MAX') == 3.94  # B6 > B7 and can0 never overwrite
    assert value(last, 'BMS_CHG_KW') == 188.46 and value(last, 'BMS_DIS_KW') == 247.94  # short frame ignored
    assert value(last, 'BMS_REM_WH') == 45690  # can0 mirror never overwrites
    for code in ('CV', 'CV1'):
        cv = replay(binary, work, fixture, code)[8]
        assert value(cv, 'BT_MAX') == 20 and value(cv, 'BT_INLET') == 27 and value(cv, 'BT_OUTLET') == 28
        assert value(cv, 'BT_HEATER_TEMP') is None and value(cv, 'AMB') is None  # NE-only thermal keys / outside temp
        # E-GMP twin: the EV6 shares the BMS frames 0x237 / 0x2FB / 0x25C, but not the NE-only 0x236 power limits
        assert value(cv, 'BATT_V') == 706.7 and value(cv, 'BMSSOC') == 75.5
        cvl = replay(binary, work, fixture, code)[-1]
        assert value(cvl, 'CV_MIN') == 3.92 and value(cvl, 'CV_MAX') == 3.94 and value(cvl, 'BMS_REM_WH') == 45690
        assert value(cvl, 'BMS_CHG_KW') is None and value(cvl, 'BMS_DIS_KW') is None
        assert value(cvl, 'BATT_A') is None and value(cvl, 'BATT_KW') is None   # the EV6 current is not verified: NE only
    for code in ('CE', 'UNKNOWN', ''):
        other = replay(binary, work, fixture, code)[8]
        assert value(other, 'BT_MAX') is None and value(other, 'BATT_V') is None
        assert value(other, 'BT_WCS_INLET') is None and value(other, 'AMB') is None
        otl = replay(binary, work, fixture, code)[-1]
        assert all(value(otl, k) is None for k in ('CV_MIN', 'CV_MAX', 'BMS_CHG_KW', 'BMS_DIS_KW', 'BMS_REM_WH', 'BATT_A', 'BATT_KW'))
    # ---- NE 2026-12-21: outside temperature, battery inlet, A/C rpm, motor torque, display speed above 128 km/h ----
    ne21 = work / 'ne21.log'
    ne21.write_text(NE21)
    r21 = replay(binary, work, ne21, 'NE')
    def at(sec):
        return [r for r in r21 if float(r['t_s']) <= sec][-1]
    assert value(at(1), 'AMB') == 4.5 and value(at(1), 'BT_INLET') is None                  # raw 91 x0.5 - 41 (Car Scanner 4.5; the cluster shows 5)
    assert value(at(2), 'BT_INLET') == 4.5                                                  # 0x148 B5 89 x0.5 - 40
    assert value(at(3), 'AC_RPM') == 1126 and value(at(3), 'ACW') is None                   # 0x147 B5:B6; the power field B3:B4 is 0 on the NE: no value
    assert value(at(4), 'MOTOR_NM') == 21.84
    assert value(at(5), 'SPD') == 136.0                                                     # B6 0x10 + (B7&3) << 8 = 272 x0.5 (the old decode gave 11 km/h)
    assert value(at(6), 'SPD') == 66.0
    assert value(at(7), 'AMB') == 6.5                                                       # raw 95
    assert value(at(9), 'AMB') == 6.5                                                       # can0 / short / 0xFF frames and 0x364 B7 never change it
    assert value(at(9), 'MOTOR_NM') == -10.0 and value(at(9), 'AC_RPM') == 1126
    assert value(at(10), 'AC_RPM') == 0 and value(at(11), 'BT_INLET') == 4.5                # rpm 0 is a value; a B5 of 8 is not a temperature
    for code in ('CV', 'CV1', 'CE', 'UNKNOWN', ''):                                         # NE only
        o21 = replay(binary, work, ne21, code)[-1]
        assert all(value(o21, k) is None for k in ('AMB', 'AC_RPM', 'MOTOR_NM')), code
        assert value(o21, 'BT_INLET') in (None, 27.0), code                                 # the EV6 has its own 0x364 B4 inlet (27 in this fixture), never the NE 0x148
    # ---- NE consumption: climate total, battery heater flag, power accounting ----
    pw = work / 'ne_power.log'
    pw.write_text(NE_POWER)
    rp = replay(binary, work, pw, 'NE')
    def pat(sec):
        return [r for r in rp if float(r['t_s']) <= sec][-1]
    assert value(pat(1), 'DATCW') == 680 and value(pat(1), 'ACW') == 680                    # (B5 & 0x3f) * 16 + (B4 >> 4) = 34 x 20 W; no PTC on the NE
    assert value(pat(1), 'LDCW') == 410 and value(pat(1), 'BATT_KW') == 3.20
    assert value(pat(1), 'OTHER_KW') == 2.11                                                # 3.20 - 0.41 - 0.68: the pack minus what is known
    assert value(pat(1), 'BT_HEATER') is None                                               # not sent, no flag yet
    assert value(pat(2), 'BT_HEATER') == 4700                                               # 0x25D
    assert value(pat(3), 'BT_HEATER') == 4700                                               # flag on (0x364 B0 bit 4): the power stays
    assert value(pat(4), 'BT_HEATER') == 0                                                  # flag off: 0 W (0x25D is not sent while the heater is off)
    assert value(pat(6), 'ACW') == 680                                                      # the can0 mirror never changes it
    for code in ('CV', 'CV1', 'CE', 'UNKNOWN', ''):
        pc = replay(binary, work, pw, code)[-1]
        assert value(pc, 'ACW') is None and value(pc, 'OTHER_KW') is None, code            # NE only (EV6 keeps DATCW from 0x092)
    # ---- NE chassis: wheels, steering, yaw, lateral, longitudinal (fast feed) ----
    chassis = work / 'chassis.log'
    chassis.write_text(CHASSIS)
    f = fast(binary, work, chassis, 'NE')
    assert f['wok'] == 1 and all(near(a, b) for a, b in zip(f['w'], (22.62, 21.09, 22.66, 21.38)))   # a can0 mirror, a filler slot (0x3FFF) and a short frame change nothing
    assert f['sok'] == 1 and near(f['steer'], -117.2)                  # s16 LE x0.1 deg
    assert f['eok'] == 1 and near(f['yaw'], 0.0) is False and near(f['yaw'], -15.0)    # the all-zero 0x04C (filler) was rejected
    assert near(f['lat'], -2.795) and f['lok'] == 1 and near(f['lon'], -0.61)   # (raw - 1024) x 0.01; the raw 0 frame is rejected
    rows = replay(binary, work, chassis, 'NE')
    assert value(rows[-1], 'DTEC') == 207      # the shutdown 0 of 0x316 is not a range
    # frames stop: after 2 s the values are no longer reported as live (no frozen numbers on the page)
    stale = work / 'chassis_stale.log'
    stale.write_text(CHASSIS + '25001 can1 237 8 00 35 9A 00 00 BF 1B 00\n')
    fs = fast(binary, work, stale, 'NE')
    assert fs['wok'] == 0 and fs['sok'] == 0 and fs['eok'] == 0 and fs['lok'] == 0
    bad = work / 'chassis_bad.log'
    bad.write_text(CHASSIS_BAD_STEER)
    fb = fast(binary, work, bad, 'NE')
    assert fb['sok'] == 0                      # 0x7FFF = not valid (the car going down): the page shows "--"
    for code in ('CV', 'CV1', 'CE', 'UNKNOWN', ''):
        fo = fast(binary, work, chassis, code)
        assert fo['wok'] == 0 and fo['sok'] == 0 and fo['eok'] == 0 and fo['lok'] == 0, code   # NE only: EV6 and others get nothing
    if len(sys.argv) > 1:
        real = replay(binary, work, Path(sys.argv[1]).resolve(), 'NE')
        assert max(value(r, 'BT_MAX') or 0 for r in real) == 20
        assert min(value(r, 'BT_MAX') for r in real if value(r, 'BT_MAX') is not None) == 7
        assert max(value(r, 'BT_WCS_INLET') or 0 for r in real) == 28
        assert max(value(r, 'BT_HEATER') or 0 for r in real) == 4700
        assert max(value(r, 'COOL_ACT') or 0 for r in real) == 185
        assert value(real[-1], 'BMSSOC') == 75.5
        print(f'PASS: original capture ({len(real)} timeline rows)')
    print('PASS: NE chassis (wheels, steering, yaw, lateral, longitudinal) and its guards')
    print('PASS: NE fields, malformed/wrong-bus guards, EV6 gets only the shared BMS frames, unrelated/unknown models unaffected')
