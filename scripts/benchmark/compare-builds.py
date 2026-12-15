#!/usr/bin/env python3
"""Compare in-process first-frame markers of two Release builds on the same input."""
import argparse
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
for key in ('before', 'after', 'fixture'):
    parser.add_argument(key, type=Path)
parser.add_argument('--pairs', type=int, default=20)
parser.add_argument('--highlight', action='store_true', help='use builds with probe/highlight.patch applied')
args = parser.parse_args()
if args.pairs < 1:
    parser.error('Choose a positive pair count')
fixture = args.fixture.resolve(strict=True)
out = csv.writer(sys.stdout)
out.writerow(['pair', 'scenario', 'build', 'ms'])
with tempfile.TemporaryDirectory() as work:
    for pair in range(-1, args.pairs):
        for tag in (('before', 'after') if pair % 2 == 0 else ('after', 'before')):
            app = getattr(args, tag).resolve() / 'Contents/MacOS/Modest'
            state = Path(work) / f'{tag}-{pair}.json'
            env = dict(os.environ, MODEST_TRACE='1' if args.highlight else 'exit', MODEST_STATE=str(state))
            r = subprocess.run([app, fixture], env=env, cwd=work, capture_output=True,
                               text=True, check=True, timeout=30)
            label = 'fully highlighted' if args.highlight else 'first frame presented'
            marker = re.search(r'([\d.]+) ms  ' + label, r.stderr)
            if not marker:
                sys.exit('Missing submission marker')
            if pair >= 0:
                out.writerow([pair, fixture.name, tag, marker[1]])
