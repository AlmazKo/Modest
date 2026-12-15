#!/usr/bin/env python3
"""Measure small documents and tab suspension with the Release editor."""
import argparse
import csv
from pathlib import Path
import re
import sys
import tempfile

from boundaries import launch


def document(kind, kib):
    size = kib * 1024
    if kind == 'kt':
        row = 'fun value%d(x: Int): Int = x + %d\n'
        lines = [row % (i, i) for i in range(size // 32)]
        data = ''.join(lines).encode()[:size].rpartition(b'\n')[0] + b'\n'
    else:
        row = b'  {"id":123,"active":true,"message":"Sample message for the editor"},\n'
        data = b'[\n' + row * ((size - 6) // len(row)) + b'{}\n]'
    if kind == 'txt':  # Avoid JSON content detection while preserving the line lengths.
        data = b'X' + data[1:]
    return data.ljust(size)


def measure(app, root, kind, kib):
    files = [root / f'{i}.{kind}' for i in range(8)]
    data = document(kind, kib)
    for path in files:
        path.write_bytes(data)
    steps = ['wait:1500', 'profile']
    for i, path in enumerate(files[1:], 1):
        steps += [f'open:{path}', 'wait:300']
        if i in (1, 7):
            steps += ['profile', 'wait:2400', 'profile']
    steps += ['closetab'] * 8 + ['wait:2600', 'profile']
    trace = launch(app, files[0], ','.join(steps))
    samples = re.findall(r'profile (\S+) (\S+) \d+ (\d+) (\d+) (\d+)', trace)
    if [s[0] for s in samples] != ['open'] * 5 + ['closed'] or trace.count('tab suspended') < 7:
        raise RuntimeError(trace)
    expected = {'txt': 'plain', 'kt': 'kotlin-tree', 'json': 'json-tree'}[kind]
    if any(s[1] != expected for s in samples[:5]):
        raise RuntimeError(samples)
    for stage, (_, mode, rows, footprint, peak) in zip(
            ['one', 'two-warm', 'two', 'eight-warm', 'eight', 'closed'], samples):
        yield kind, kib, stage, mode, rows, round(int(footprint)/2**20, 2), round(int(peak)/2**20, 2)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    binary = args.app.resolve() / 'Contents/MacOS/Modest'
    out = csv.writer(sys.stdout, lineterminator='\n')
    out.writerow(['kind', 'KiB', 'stage', 'mode', 'lines', 'MiB', 'peak_MiB'])
    for size in (50, 200, 500):
        for kind in ('txt', 'json', 'kt'):
            with tempfile.TemporaryDirectory() as work:
                out.writerows(measure(binary, Path(work), kind, size))
                sys.stdout.flush()
