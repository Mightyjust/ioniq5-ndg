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
    assert value(rows[8], 'BATT_A') is None and value(rows[8], 'BATT_KW') is None
    for code in ('CV', 'CV1'):
        cv = replay(binary, work, fixture, code)[8]
        assert value(cv, 'BT_MAX') == 20 and value(cv, 'BT_INLET') == 27 and value(cv, 'BT_OUTLET') == 28
        assert value(cv, 'BT_HEATER_TEMP') is None and value(cv, 'BATT_V') is None
    for code in ('CE', 'UNKNOWN', ''):
        other = replay(binary, work, fixture, code)[8]
        assert value(other, 'BT_MAX') is None and value(other, 'BATT_V') is None
        assert value(other, 'BT_WCS_INLET') is None
    if len(sys.argv) > 1:
        real = replay(binary, work, Path(sys.argv[1]).resolve(), 'NE')
        assert max(value(r, 'BT_MAX') or 0 for r in real) == 20
        assert min(value(r, 'BT_MAX') for r in real if value(r, 'BT_MAX') is not None) == 7
        assert max(value(r, 'BT_WCS_INLET') or 0 for r in real) == 28
        assert max(value(r, 'BT_HEATER') or 0 for r in real) == 4700
        assert max(value(r, 'COOL_ACT') or 0 for r in real) == 185
        assert value(real[-1], 'BMSSOC') == 75.5
        print(f'PASS: original capture ({len(real)} timeline rows)')
    print('PASS: NE fields, malformed/wrong-bus guards, EV6 unchanged, unrelated/unknown models unaffected')
