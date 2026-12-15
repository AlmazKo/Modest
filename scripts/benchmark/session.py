#!/usr/bin/env python3
"""Profile editing in six fresh macOS sessions with temporary, autosaved JSON files."""
import argparse
import csv
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import tempfile

CASES = ('one', 'one-tree', '50', '50-tree', 'big', 'big-tree')
DARWIN = ctypes.CDLL(None)
TIMEBASE = (ctypes.c_uint32 * 2)()
DARWIN.mach_timebase_info(TIMEBASE)


def cpu_ms(pid):
    # rusage_info_v4 starts with a 16-byte UUID followed by user and system ticks.
    usage = (ctypes.c_uint64 * 128)()
    if DARWIN.proc_pid_rusage(pid, 4, ctypes.byref(usage)) != 0:
        raise RuntimeError(f'Cannot read CPU usage for {pid}')
    return (usage[2] + usage[3]) * TIMEBASE[0] / TIMEBASE[1] / 1e6


def fixtures(root, big):
    root.mkdir()
    files = [root / f'tab{i:02}.json' for i in range(50)]
    row = b'{"id":123,"message":"' + b'a' * 70 + b'"}'

    def document(count):
        return b'[\n' + b',\n'.join([row] * count) + b'\n]'

    data = document(1000)
    for path in files:
        path.write_bytes(data)
    if big:
        files[0].write_bytes(document(300000))
    for i in range(80):
        folder = root / f'src{i}'
        folder.mkdir()
        for j in range(20):
            (folder / f'{j}.txt').touch()
    return files


def measure(app, work, case, log):
    root = work / 'project'
    files = fixtures(root, case.startswith('big'))
    steps = ['profile']
    if case.endswith('-tree'):
        steps.append(f'open:{root}')
    if case.startswith('50'):
        steps.extend(f'open:{path}' for path in files[1:])
    steps += ['profile', 'wait:1600', 'profile', 'wait:650', 'profile']
    if case.startswith('50'):
        steps.extend(f'tab:{i}' for i in range(1, 51))
    steps += ['profile', 'wait:450', 'profile', 'bench-read', 'profile',
              'bench-edit', 'profile', 'wait:1100', 'profile']
    env = {k: v for k, v in os.environ.items() if not k.startswith('MODEST_')}
    env.update(MODEST_DO=','.join(steps), MODEST_TRACE='1', MODEST_DUMP='/dev/null',
               MODEST_STATE=str(work / 'state'), MODEST_AUTOSAVE='0.25', MODEST_BENCH_ALL='1')
    cmd = [app, files[0], '-tabs', 'YES', '-autosave', 'YES', '-softWrap', 'NO', '-fullJSONParsing', 'NO']
    marks, bench = [], {}
    with subprocess.Popen(cmd, cwd=work, env=env, stderr=subprocess.PIPE, text=True) as process:
        for line in process.stderr:
            log.write(line)
            if ' ms  profile ' in line:
                fields = line.split()
                marks.append((float(fields[0]), cpu_ms(process.pid),
                              int(fields[-2]) / 2**20, int(fields[-1]) / 2**20))
            if line.startswith('bench '):
                fields = line.split()
                bench[fields[2].rstrip(':')] = float(fields[4])
        if process.wait() or len(marks) != 9:
            raise RuntimeError(f'Incomplete session, see {log.name}')
    t, cpu, memory, peak = zip(*marks)
    return [round(x, 2) for x in (
        t[1] - t[0], cpu[2], memory[3], cpu[3] - cpu[2], t[4] - t[3], cpu[4] - cpu[3],
        memory[5], bench['search'], bench['type'], bench['newline'], bench['undo'],
        cpu[8] - cpu[7], memory[8], peak[8])]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('out', type=Path)
    parser.add_argument('--runs', type=int, default=3)
    parser.add_argument('--cases', choices=CASES, nargs='+', default=CASES)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    writer = csv.writer(sys.stdout, lineterminator='\n')
    writer.writerow('case open_ms cpu_ready MiB settle_cpu switch_ms switch_cpu switched_MiB search type newline undo post_cpu end_MiB peak_MiB'.split())
    for repeat in range(args.runs):
        for case in args.cases:
            name = f'{case}-{repeat}'
            with tempfile.TemporaryDirectory() as work, (args.out / f'{name}.log').open('w') as log:
                writer.writerow([name, *measure(args.app.resolve() / 'Contents/MacOS/Modest', Path(work), case, log)])
                sys.stdout.flush()
