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

def value(row, key):
    s = row[key].rstrip('~')
    return float(s) if s else None

def replay(binpath, work, capture, code):
    conf = work / 'car.conf'
    conf.write_text('CARTYPE=' + code + '\nOPTCANDB=2\n')
    data = subprocess.check_output([str(binpath), '--timeline', str(capture), '1000'],
                                   env={**os.environ, 'NDG_CARCONF': str(conf)}, text=True)
    return list(csv.DictReader(io.StringIO(data), delimiter='\t'))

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
    assert value(rows[1], 'AMB') == 5 and value(rows[8], 'AMB') == 5  # 0x364 B7, signed degC
    assert value(rows[10], 'AMB') == 5  # wrong bus (can0) / short frame never overwrite it
    last = rows[-1]
    assert value(last, 'AMB') == -3  # signed; the out-of-range 0x7F (127) is ignored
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
    if len(sys.argv) > 1:
        real = replay(binary, work, Path(sys.argv[1]).resolve(), 'NE')
        assert max(value(r, 'BT_MAX') or 0 for r in real) == 20
        assert min(value(r, 'BT_MAX') for r in real if value(r, 'BT_MAX') is not None) == 7
        assert max(value(r, 'BT_WCS_INLET') or 0 for r in real) == 28
        assert max(value(r, 'BT_HEATER') or 0 for r in real) == 4700
        assert max(value(r, 'COOL_ACT') or 0 for r in real) == 185
        assert value(real[-1], 'BMSSOC') == 75.5
        print(f'PASS: original capture ({len(real)} timeline rows)')
    print('PASS: NE fields, malformed/wrong-bus guards, EV6 gets only the shared BMS frames, unrelated/unknown models unaffected')
