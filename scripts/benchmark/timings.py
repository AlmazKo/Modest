#!/usr/bin/env python3
"""Measure direct launches or correlate Finder gestures, document frames and screen signatures."""
import argparse
import bisect
import collections
import csv
import ctypes
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import threading
import time

lib = ctypes.CDLL(None)
lib.mach_absolute_time.restype = lib.mach_continuous_time.restype = ctypes.c_uint64
timebase = (ctypes.c_uint32 * 2)()
lib.mach_timebase_info(ctypes.byref(timebase))
SECONDS_PER_TICK = timebase[0] / timebase[1] / 1e9


def now():
    return lib.mach_absolute_time() * SECONDS_PER_TICK


def write_csv(path, rows):
    if not rows:
        raise ValueError('No measurements')
    with path.open('w', newline='') as stream:
        writer = csv.DictWriter(stream, fieldnames=rows[0])
        writer.writeheader()
        writer.writerows(rows)


def screen_matches(path, rows):
    times, signatures = [], []
    for line in path.read_text().splitlines():
        stamp, values = line.split()
        cells = list(map(int, values.split(',')))
        if len(cells) != 120:
            raise ValueError('Incomplete screen signature')
        times.append(float(stamp))
        signatures.append(tuple(v for j, v in enumerate(cells) if j % 12 < 9))

    def at(t):
        index = bisect.bisect_right(times, t) - 1
        if index < 0:
            raise ValueError('Start capture before the first launch')
        return signatures[index]

    references = {}
    for file in {row['file'] for row in rows}:
        settled = [at(row['reference_s']) for row in rows if row['file'] == file]
        references[file] = collections.Counter(settled).most_common(1)[0][0]
    if len(set(references.values())) != len(references) or any(not sum(r) for r in references.values()):
        raise ValueError('The screen region does not distinguish the documents')

    for row in rows:
        start, end = row['start_s'], row['reference_s']
        ref = references[row['file']]
        def distance(cells):
            return sum(abs(a-b) for a,b in zip(cells, ref)) / sum(ref)
        valid = end <= times[-1] and distance(at(start)) >= .25 and distance(at(end)) <= .05
        for threshold, key in [(.25, 'screen75_ms'), (.05, 'screen95_ms')]:
            row[key] = None
            if valid:
                for i in range(bisect.bisect_left(times, start), bisect.bisect_right(times, end)):
                    if distance(signatures[i]) < threshold:
                        row[key] = (times[i] - start) * 1000
                        break


def terminal(args):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        notes = work / 'notes.txt'
        config = work / 'config.json'
        notes.write_text('A short note for a launch measurement.\n' * 41)
        config.write_text('{\n' + ',\n'.join(f'  "entry{i}": {i}' for i in range(56)) + '\n}\n')
        rows = []
        for i in range(-2, args.runs):
            file = (notes, config)[i % 2]
            env = dict(os.environ, MODEST_TRACE='1', MODEST_STATE=str(work/'state'))
            start = now()
            process = subprocess.Popen([args.app/'Contents/MacOS/Modest', file], env=env,
                                       stderr=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
            stages = {}
            submitted = threading.Event()
            def read_trace():
                for line in process.stderr:
                    stamp = now()
                    if ' ms  ' in line:
                        label = line.rstrip().split(' ms  ', 1)[1]
                        stages.setdefault(label, (stamp-start)*1000)
                        if label == 'first frame presented':
                            submitted.set()
            reader = threading.Thread(target=read_trace)
            reader.start()
            try:
                if not submitted.wait(10):
                    raise RuntimeError('No first-frame marker')
                time.sleep(.85 if args.frames else .25)
                end = now()
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                reader.join()
            if i >= 0:
                rows.append(dict(run=i, file=file.name, start_s=start, reference_s=end-.1,
                                 main_ms=stages['main'], appkit_ms=stages['NSApplication'],
                                 window_ms=stages['window created'], submitted_ms=stages['first frame presented']))
            time.sleep(.2)
    return rows


def finder(args):
    calibration = json.loads(args.clock.read_text())
    gestures = []
    for line in args.gestures.read_text().splitlines():
        if line.startswith('{'):
            event = json.loads(line)
            if 'count:2 needed:2' in event.get('eventMessage', ''):
                gestures.append(event['machTimestamp'] * calibration['seconds_per_tick'] - calibration['offset_s'])
    events = [(key, float(t)) for key,t in (s.split() for s in args.trace.read_text().splitlines())]
    rows = []
    # Match the app's callbacks in chronological order; reject ambiguous clicks.
    for i, start in enumerate(gestures):
        end = gestures[i+1] if i+1 < len(gestures) else start+5
        observed = [(k,t) for k,t in events if start <= t < end]
        received = [t for k,t in observed if k == 'received']
        if len(received) != 1:
            raise ValueError(f'Gesture {i+1} has {len(received)} open callbacks; isolate this trial')
        launch = any(k == 'main' for k,t in observed)
        n = 42 if launch else 59
        submitted = next(t for k,t in observed if k == f'paint{n}' and t >= received[0])
        if submitted+.45 >= end:
            raise ValueError('Leave at least one second between opens')
        rows.append(dict(run=i//2, case='launch' if launch else 'running', file=f'{n} lines',
                         start_s=start, reference_s=submitted+.45,
                         received_ms=(received[0]-start)*1000, submitted_ms=(submitted-start)*1000))
    return rows


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest='mode', required=True)
    modes.add_parser('clock', help='print calibration for Finder logs from this boot')
    term = modes.add_parser('terminal')
    term.add_argument('--app', type=Path, default=Path('/Applications/Modest.app'))
    term.add_argument('--runs', type=int, default=32)
    find = modes.add_parser('finder')
    for key in ['trace', 'gestures', 'clock']:
        find.add_argument('--'+key, type=Path, required=True)
    for sub in [term, find]:
        sub.add_argument('--frames', type=Path, help='optional signature stream from probe/frames.swift')
        sub.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.mode == 'clock':
        offset = (lib.mach_continuous_time() - lib.mach_absolute_time()) * SECONDS_PER_TICK
        print(json.dumps(dict(seconds_per_tick=SECONDS_PER_TICK, offset_s=offset)))
    else:
        if args.mode == 'terminal' and args.runs < 1:
            parser.error('Choose a positive run count')
        rows = terminal(args) if args.mode == 'terminal' else finder(args)
        if args.frames:
            screen_matches(args.frames, rows)
        write_csv(args.output, rows)
        if args.frames and any(row['screen95_ms'] is None for row in rows):
            parser.exit(1, 'Some screen matches failed. See empty fields in the CSV.\n')
