#!/usr/bin/env python3
"""Measure the Modest editing hook at EOF on a caller-supplied fixture."""
import argparse
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('fixture', type=Path)
parser.add_argument('--runs', type=int, default=10)
args = parser.parse_args()
if args.runs < 1:
    parser.error('Choose a positive run count')
binary = args.app.resolve() / 'Contents/MacOS/Modest'
file = args.fixture.resolve(strict=True)
out = csv.writer(sys.stdout)
out.writerow(['run', 'sample', 'ms'])
with tempfile.TemporaryDirectory() as work:
    env = dict(os.environ, MODEST_DUMP='/dev/null', MODEST_BENCH_ALL='1',
               MODEST_STATE=str(Path(work) / 'state'),
               MODEST_DO='wait:1500,do:moveToEndOfDocument:,wait:300,benchEOF')
    for run in range(args.runs):
        result = subprocess.run([binary, file], cwd=work, env=env, capture_output=True,
                                text=True, check=True, timeout=60)
        match = re.search(r'bench EOF type: [^\n]*\n  ([\d. ]+)', result.stderr)
        if not match or len(match[1].split()) != 20:
            sys.exit('Expected twenty samples from the EOF hook')
        out.writerows((run, i, ms) for i, ms in enumerate(match[1].split()))
