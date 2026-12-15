#!/usr/bin/env python3
"""Exercise last-owner release on the parser queue while closing suspended tabs."""
import argparse
from pathlib import Path
import tempfile

from boundaries import launch
from small import document


def test(binary, root):
    files = [root / f'{i}.kt' for i in range(8)]
    data = document('kt', 500)
    for path in files:
        path.write_bytes(data)
    steps = ['wait:500']
    for path in files[1:]:
        steps += [f'open:{path}', 'wait:100']
    steps += ['wait:2500'] + ['closetab'] * 8 + ['wait:1000', 'profile']
    trace = launch(binary, files[0], ','.join(steps))
    if (trace.count('tab suspended') < 7 or trace.count('tab resumed') < 7
            or 'profile closed plain 0 1 ' not in trace):
        raise RuntimeError(trace)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--runs', type=int, default=5)
    args = parser.parse_args()
    binary = args.app.resolve() / 'Contents/MacOS/Modest'
    for i in range(args.runs):
        with tempfile.TemporaryDirectory() as work:
            test(binary, Path(work))
        print(f'Passed {i+1}/{args.runs}', flush=True)
