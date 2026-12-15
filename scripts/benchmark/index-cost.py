#!/usr/bin/env python3
"""Compare CPU time, wall time and peak footprint across index sizes."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from session_size import resize_session

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('fixtures', type=Path)
parser.add_argument('probe', type=Path)
parser.add_argument('--counts', type=int, nargs='+', default=[1, 4, 8, 16, 36])
args = parser.parse_args()
f = args.fixtures
print('input,run,bytes,partitions,wall_ms,cpu_ms,peak_delta_MiB,lines,units')


def measure(label, path):
    expected = None
    for run in range(1, 4):
        for count in args.counts[::-1] if run == 2 else args.counts:
            result = subprocess.check_output([args.probe, path, str(count)], text=True).strip()
            summary = result.split(',')[-2:]
            if expected and expected != summary:
                raise ValueError('Inconsistent line index')
            expected = summary
            print(f'{label},{run},{result}', flush=True)


with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'sample.jsonl'
    source = f / 'sessions/01.jsonl'
    # Stop at a complete record. Repeat the source for sizes beyond one session.
    for size in [1, 8, 16, 32, 64, 128, 256, 512, 1024]:
        resize_session(source, path, size)
        measure(f'{size}MiB', path)
for name in ['sessions/01.jsonl', 'sessions/02.jsonl', 'tabs/large.json', 'synthetic/big.log', 'synthetic/big.jsonl']:
    measure(name, f / name)
