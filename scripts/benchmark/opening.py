#!/usr/bin/env python3
"""Replay the four-round macOS large-file comparison with private copies and profiles."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('sqlite', type=Path, help='SQLite amalgamation (sqlite3.c)')
parser.add_argument('output', type=Path, help='new report directory')
parser.add_argument('--xml', type=Path, help='frozen records.xml')
parser.add_argument('--app', type=Path, default=Path('/Applications/Modest.app'))
parser.add_argument('--modest-only', action='store_true')
parser.add_argument('--runs', type=int, default=4)
args = parser.parse_args()
if args.runs < 1:
    parser.error('Expected at least one round')
apps = {'Modest': [args.app.resolve() / 'Contents/MacOS/Modest']}
if not args.modest_only:
    apps['Zed'] = [Path('/Applications/Zed.app/Contents/MacOS/zed'), '--user-data-dir']
    apps['Sublime'] = [Path('/Applications/Sublime Text.app/Contents/MacOS/sublime_text'), '--multiinstance', '--safe-mode']


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


hashes = {name: sha(cmd[0]) for name, cmd in apps.items()}
args.output.mkdir(parents=True, exist_ok=False)
with tempfile.TemporaryDirectory(prefix='modest-opening-') as tmp:
    work = Path(tmp)
    tool = work / 'resources'
    sp.run(['xcrun', 'swiftc', '-O', HERE / 'resources.swift', '-o', tool], check=True)
    shutil.copyfile(args.sqlite, work / 'sqlite3.c')
    if args.xml:
        shutil.copyfile(args.xml, work / 'records.xml')
    else:
        with (work / 'records.xml').open('wb') as xml:
            sp.run([sys.executable, HERE / 'fixtures/xml.py'], stdout=xml, check=True)
    fixtures = {'opening.csv': work / 'sqlite3.c', 'opening-xml.csv': work / 'records.xml'}
    for path in fixtures.values():
        hashes[path.name] = sha(path)
    (args.output / 'sha256.json').write_text(json.dumps(hashes, indent=2) + '\n')
    env = {k: v for k, v in os.environ.items() if not k.startswith('MODEST_')}
    env['MODEST_STATE'] = str(work / 'state.json')
    (work / 'home').mkdir()
    if "Zed" in apps:
        apps["Zed"].append(work / "zed")
    config = work / 'zed/config'
    config.mkdir(parents=True)
    (config / 'settings.json').write_text(json.dumps(dict(enable_language_server=False,
        auto_update=False, restore_on_startup='none', telemetry=dict(diagnostics=False, metrics=False))))
    for report, fixture in fixtures.items():
        with (args.output / report).open('w', newline='') as f:
            out = csv.writer(f, lineterminator='\n')
            out.writerow(['run', 'editor', 'window_s', 'idle_s', 'cpu_s', 'footprint_MiB', 'peak_MiB', 'processes'])
            for i in range(args.runs):
                for name, cmd in apps.items():
                    child = env.copy()
                    if name == 'Sublime':
                        child.update(HOME=str(work / 'home'), CFFIXED_USER_HOME=str(work / 'home'))
                    result = sp.run([tool, '120', *cmd, fixture], cwd=work, env=child,
                                    text=True, stdout=sp.PIPE, check=True)
                    values = re.findall(r'=([-\d.]+)', result.stdout)
                    if len(values) != 6 or min(map(float, values[:2])) <= 0:
                        raise ValueError(result.stdout)
                    print(fixture.name, i, name, result.stdout.strip(), flush=True)
                    out.writerow([i, name, *values])
                    f.flush()
