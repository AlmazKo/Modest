#!/usr/bin/env python3
"""Sample malloc and IOSurface memory of a separate Modest test process."""
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from small import document


def snapshot(pid):
    def run(*cmd):
        return subprocess.check_output([*cmd, str(pid)], text=True, timeout=15)

    vm = run('vmmap', '-summary')
    heap = run('heap', '-s')
    surface = re.search(r'^IOSurface\s+\S+\s+\S+\s+(\S+)', vm, re.M)[1]
    total = int(re.search(r'All zones: \d+ nodes \((\d+) bytes\)', heap)[1])
    rows = re.findall(r'^\s*(\d+)\s+(\d+)\s+[\d.]+\s+Swift\._ContiguousArrayStorage<(?:Swift.Array<)?Swift.UInt16>', heap, re.M)
    return surface, total, sum(int(size) for _, size in rows)


def sample(binary, root, kind, kib):
    paths = [root / f'{i}.{kind}' for i in range(8)]
    for path in paths:
        path.write_bytes(document(kind, kib))
    checkpoint = ['wait:3000', 'profile', 'wait:4000']
    steps = checkpoint.copy()
    for i, path in enumerate(paths[1:], 1):
        steps += [f'open:{path}', 'wait:300']
        if i in (1, 7):
            steps += checkpoint
    steps += ['closetab'] * 8 + checkpoint
    env = {k: v for k, v in os.environ.items() if not k.startswith('MODEST_')}
    env.update(MODEST_STATE=str(root/'state'), MODEST_DO=','.join(steps),
               MODEST_TRACE='1', MODEST_DUMP='/dev/null')
    trace = root / 'trace'
    with trace.open('w') as log:
        proc = subprocess.Popen([binary, paths[0], '-tabs', 'YES', '-softWrap', 'NO'],
                                cwd=root, env=env, stderr=log)
        try:
            for n, tabs in enumerate([1, 2, 8, 0], 1):
                deadline = time.monotonic() + 30
                while True:
                    samples = re.findall(r'profile (\S+) (\S+) \d+ \d+ (\d+)', trace.read_text())
                    if len(samples) == n:
                        break
                    if time.monotonic() > deadline or proc.poll() is not None:
                        raise RuntimeError(trace.read_text())
                    time.sleep(.05)
                state, mode, footprint = samples[-1]
                if state != ('open' if tabs else 'closed'):
                    raise RuntimeError(samples)
                start = time.monotonic()
                metrics = snapshot(proc.pid)
                if time.monotonic() - start > 3.8:
                    raise RuntimeError('Sampling exceeded the checkpoint window')
                yield kind, kib, tabs, mode, footprint, *metrics
            if proc.wait(timeout=15):
                raise RuntimeError(trace.read_text())
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait()


if __name__ == '__main__':
    binary = Path(sys.argv[1]).resolve() / 'Contents/MacOS/Modest'
    out = csv.writer(sys.stdout, lineterminator='\n')
    out.writerow(['kind', 'KiB', 'tabs', 'mode', 'footprint_B', 'IOSurface_dirty', 'heap_B', 'UTF16_arrays_B'])
    for kind, size in [('kt', 500), ('txt', 200)]:
        with tempfile.TemporaryDirectory() as work:
            for row in sample(binary, Path(work), kind, size):
                out.writerow(row)
                sys.stdout.flush()
