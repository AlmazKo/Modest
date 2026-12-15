#!/usr/bin/env python3
"""Measure a fresh Modest process on exact byte boundaries using generated ASCII files."""
import argparse
import csv
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

MIB = 1 << 20
THRESHOLDS = [1, 2.5, 8, 32, 64, 256, 640]


def generate(path, size):
    # Consecutive sizes differ only in trailing whitespace. Keep the same
    # row width from the smallest control through the one-GiB file.
    if path.suffix == '.xml':
        head, tail = b'<records>\n', b'</records>'
        prefix, suffix = b'  <record id="123"><message>', b'</message></record>\n'
    else:
        head, tail = b'[\n', b'{}\n]'
        prefix, suffix = b'  {"id":123,"active":true,"message":"', b'"},\n'
    row = prefix + b'a' * (1024 - len(prefix) - len(suffix)) + suffix
    rows, pad = divmod(size - len(head) - len(tail), len(row))
    digest = hashlib.sha256()
    with path.open('wb') as out:
        def add(data):
            digest.update(data)
            out.write(data)
        add(head)
        block = row * 1024
        for _ in range(rows // 1024):
            add(block)
        add(row * (rows % 1024))
        add(tail + b' ' * pad)
    assert path.stat().st_size == size
    return digest.hexdigest()


def launch(app, file, steps, initial=True):
    env = {k: v for k, v in os.environ.items() if not k.startswith('MODEST_')}
    with tempfile.TemporaryDirectory() as work:
        env.update(MODEST_TRACE='1', MODEST_DUMP='/dev/null', MODEST_STATE=str(Path(work) / 'state'),
                   MODEST_DO=steps)
        cmd = [app, file, '-tabs', 'YES', '-softWrap', 'NO', '-fullJSONParsing', 'NO'] if initial else [app]
        result = subprocess.run(cmd, cwd=work, env=env, capture_output=True, check=True, timeout=90)
    return result.stderr.decode(errors='replace')


def retention(app, file, out, check_release):
    generate(file, 1024 * MIB)
    failures = []
    out.writerow('launch step since_launch_ms state mode partition_limit lines footprint_MiB peak_MiB'.split())
    for name in ['initial', 'later', 'no-read']:
        prefix = f'wait:1800,open:{file},' if name == 'later' else ''
        action = 'wait:200' if name == 'no-read' else 'bench-read'
        steps = (prefix + f'wait:1200,profile,{action},profile,closetab,wait:500,profile,'
                 'wait:3000,profile,wait:6500,profile')
        trace = launch(app, file, steps, initial=name != 'later')
        samples = re.findall(r'([\d.]+) ms  profile (\w+) ([\w-]+) (\d+) (\d+) (\d+) (\d+)', trace)
        if [r[1] for r in samples] != ['open', 'open', 'closed', 'closed', 'closed']:
            raise ValueError(f'Unexpected tab states for {name}')
        labels = ['open', 'before-close', 'closed-500', 'closed-3500', 'closed-10000']
        for label, sample in zip(labels, samples):
            out.writerow([name, label, *sample[:5], *[round(int(x) / MIB, 2) for x in sample[5:]]])
        sys.stdout.flush()
        # Leave headroom for allocator noise and window resources while
        # detecting the old failure where almost the entire input stayed resident.
        released = int(samples[1][5]) - int(samples[-1][5])
        if check_release and released < file.stat().st_size * 0.75:
            failures.append(f'{name} released {released / MIB:.1f} MiB')
    if failures:
        sys.exit('Expected a drop of at least 768 MiB after close. ' + ', '.join(failures))


def measure(app, file, wait, close_wait):
    trace = launch(app, file, f'wait:{wait},profile,bench-read,profile,closetab,wait:{close_wait},profile')
    frame = re.search(r'([\d.]+) ms  first frame presented', trace)
    whole = re.search(r'([\d.]+) ms  whole file read, (\d+) lines, indexed (true|false)', trace)
    samples = re.findall(r' ms  profile (\w+) ([\w-]+) (\d+) (\d+) (\d+) (\d+)', trace)
    stats = dict((k, (avg, peak)) for k, avg, peak in
                 re.findall(r'bench -read ([\w-]+): avg ([\d.]+) max ([\d.]+)', trace))
    if not frame or [s[0] for s in samples] != ['open', 'open', 'closed'] or len(stats) != 4:
        raise ValueError(f'Incomplete benchmark. Check the build and wait time. Samples {samples}')
    size = file.stat().st_size
    mode, limit, lines = samples[0][1:4]
    if bool(whole) != (size > MIB) or (whole and (whole[2] != lines or (whole[3] == 'true') != (limit != '0'))):
        raise ValueError(f'Unexpected staging or indexing for {size} bytes')
    if mode.endswith('-pending') or samples[1][1:4] != samples[0][1:4]:
        raise ValueError(f'Unsettled syntax for {size} bytes. Increase --wait')
    memory = [round(int(x) / MIB, 2) for x in [samples[0][4], samples[1][4], samples[1][5], samples[2][4]]]
    return [mode, limit, lines, frame[1], whole[1] if whole else '', *memory,
            *stats['frame'], *stats['scroll-jump'], *stats['scroll-smooth'], *stats['search']]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=Path('/Applications/Modest.app'))
    parser.add_argument('--retention', action='store_true', help='trace a 1 GiB tab through ten seconds after close')
    parser.add_argument('--check-release', action='store_true', help='run retention and require a 768 MiB drop in every case')
    parser.add_argument('--runs', type=int, default=3)
    parser.add_argument('--wait', type=int, default=400, help='extra settling time in ms')
    parser.add_argument('--close-wait', type=int, default=500, help='delay after closing the tab in ms')
    parser.add_argument('--sizes', type=float, nargs='+', default=[0.09375, *THRESHOLDS, 1024])
    args = parser.parse_args()
    app = args.app.resolve() / 'Contents/MacOS/Modest'
    if args.runs < 1 or min(args.wait, args.close_wait) < 0 or not all(0.001 <= s <= 1024 for s in args.sizes):
        parser.error('Invalid repetitions, wait or size')
    out = csv.writer(sys.stdout, lineterminator='\n')
    if args.retention or args.check_release:
        with tempfile.TemporaryDirectory() as work:
            retention(app, Path(work) / 'sample.json', out, args.check_release)
        return
    out.writerow(('threshold_MiB delta_bytes ext bytes sha256 run mode partition_limit lines first_ms whole_ms '
                  'open_MiB exercised_MiB peak_MiB closed_MiB frame_ms frame_max_ms jump_ms jump_max_ms '
                  'smooth_ms smooth_max_ms search_ms search_max_ms').split())
    with tempfile.TemporaryDirectory() as work:
        warm = Path(work) / 'warm.json'
        generate(warm, 98304)
        measure(app, warm, args.wait, args.close_wait)
        for size in args.sizes:
            ext = 'xml' if size == 32 else 'json'
            file = Path(work) / ('sample.' + ext)
            offsets = [-1, 0, 1] if size in THRESHOLDS else [0]
            for delta in offsets:
                n = int(size * MIB) + delta
                sha = generate(file, n)
                print(f'{ext} {n} bytes', file=sys.stderr, flush=True)
                for run in range(1, args.runs + 1):
                    values = measure(app, file, args.wait, args.close_wait)
                    out.writerow([size, delta, ext, n, sha, run, *values])
                    sys.stdout.flush()


if __name__ == '__main__':
    main()
