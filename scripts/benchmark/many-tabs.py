#!/usr/bin/env python3
"""Compare 24 small TXT documents in fresh processes, in ABBA order."""
import argparse
import csv
from pathlib import Path
import re
import sys
import tempfile

from boundaries import launch
from small import document


def measure(app, root):
    paths = [root / f'{n}.txt' for n in range(24)]
    data = document('txt', 500)
    for path in paths:
        path.write_bytes(data)
    steps = ['wait:1600', 'profile']
    for i, path in enumerate(paths[1:], 1):
        steps += [f'open:{path}', 'wait:180']
        if i in (7, 15, 23):
            steps += ['wait:2600', 'profile']
    steps += ['tab:1', 'wait:2700', 'profile']
    trace = launch(app.resolve() / 'Contents/MacOS/Modest', paths[0], ','.join(steps))
    lines = data.count(b'\n') + 1
    samples = re.findall(rf'profile open plain 0 {lines} (\d+) (\d+)', trace)
    if len(samples) != 5 or trace.count('tab suspended') < 24 or 'tab resumed' not in trace:
        raise RuntimeError(trace)
    for stage, (size, peak) in zip(['one', 'eight', 'sixteen', 'twenty-four', 'return'], samples):
        yield stage, round(int(size) / 2**20, 2), round(int(peak) / 2**20, 2)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('old', type=Path)
    parser.add_argument('new', type=Path)
    args = parser.parse_args()
    out = csv.writer(sys.stdout, lineterminator='\n')
    out.writerow(['build', 'stage', 'MiB', 'peak_MiB'])
    for build in ('old', 'new', 'new', 'old'):
        with tempfile.TemporaryDirectory() as work:
            for sample in measure(getattr(args, build), Path(work)):
                out.writerow([build, *sample])
            sys.stdout.flush()
