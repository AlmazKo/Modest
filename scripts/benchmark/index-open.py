#!/usr/bin/env python3
"""Compare two local Modest builds on the same fixtures, without measuring search."""
import argparse
import os
from pathlib import Path
import re
import resource
import subprocess
import tempfile

from session_size import resize_session

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('fixtures', type=Path)
parser.add_argument('before', type=Path)
parser.add_argument('after', type=Path)
args = parser.parse_args()
apps = [p.resolve() / 'Contents/MacOS/Modest' for p in (args.before, args.after)]
env = {k: v for k, v in os.environ.items() if not k.startswith('MODEST_')}
env.update(MODEST_TRACE='1', MODEST_DUMP='/dev/null', MODEST_DO='wait:450')
print('input,build,run,bytes,frame_ms,whole_ms,process_cpu_ms', flush=True)


def cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def compare(name, file):
    for run in range(4):
        for i in ([0, 1] if run % 2 == 0 else [1, 0]):
            with tempfile.TemporaryDirectory() as work:
                env['MODEST_STATE'] = str(Path(work) / 'state')
                start = cpu()
                p = subprocess.run([apps[i], file.resolve(), '-tabs', 'YES', '-softWrap', 'NO', '-fullJSONParsing', 'NO'],
                                   env=env, cwd=work, capture_output=True, timeout=30, check=True)
                used = (cpu() - start) * 1000
                trace = p.stderr.decode(errors='replace')
                frame = re.search(r'([\d.]+) ms  first frame presented', trace)
                whole = re.search(r'([\d.]+) ms  whole file read', trace)
                if not frame or (file.stat().st_size > 1 << 20 and not whole):
                    raise ValueError(f'Incomplete load for {name}')
                print(name, i, run, file.stat().st_size, frame[1], whole[1] if whole else '', round(used, 2),
                      sep=',', flush=True)


for name in ['small/0.json', 'sessions/07.jsonl', 'tabs/large.json', 'synthetic/big.log',
             'sessions/03.jsonl', 'sessions/01.jsonl']:
    compare(name, args.fixtures / name)
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'sample.jsonl'
    for size in [512, 1024]:
        resize_session(args.fixtures / 'sessions/01.jsonl', path, size)
        compare(f'{size}MiB', path)
