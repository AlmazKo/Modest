#!/usr/bin/env python3
"""Measure macOS editor relaunches and generate a self-contained HTML report."""
import argparse
import csv
from datetime import datetime
import hashlib
from html import escape
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
APPS = {'Modest': 'Modest', 'Sublime': 'Sublime Text', 'Zed': 'Zed', 'Editora': 'Editora'}
MODES = {'Modest': 'Installed preferences, isolated document state',
         'Sublime': 'Separate instance, isolated user profile, session restore disabled',
         'Zed': 'Isolated user data directory',
         'Editora': 'New instance, session restore disabled, isolated config'}
TITLE = 'Document window'
FRAME = 'Modest frame submission'


def fixtures(directory):
    data = {
        'notes.txt': 'A short note for a launch measurement.\n' * 41,
        'config.json': '{\n' + ',\n'.join(f'  "entry{i}": {i}' for i in range(56)) + '\n}\n',
    }
    # Ten lines per section, with prose, headings, lists and fenced code.
    sections = []
    for i in range(1, 72):
        sections.extend([f'## Section {i}', '', f'This section documents option {i}.', '',
                         '- Read the configuration.', '- Apply the option.', '',
                         '```json', f'{{"option": {i}, "enabled": true}}', '```'])
    data['reference.md'] = '\n'.join(sections) + '\n'
    paths = []
    for name, content in data.items():
        path = directory / name
        path.write_bytes(content.encode('utf-8'))
        paths.append(path)
    return paths


def installed(path):
    with (path / 'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    exe = path / 'Contents/MacOS' / info['CFBundleExecutable']
    if not os.access(exe, os.X_OK):
        raise ValueError(f'Missing executable: {exe}')
    return exe, f"{info.get('CFBundleShortVersionString', '?')} ({info.get('CFBundleVersion', '?')})"


def text_command(*cmd):
    result = subprocess.run(cmd, capture_output=True, text=True)
    return result.stdout.strip()


def measure(name, exe, path, work, watcher, metric):
    env = os.environ.copy()
    for key in list(env):
        if key.startswith(('MODEST_', 'EDITORA_')):
            del env[key]
    env['MODEST_STATE'] = str(work / 'modest-state.json')
    env['EDITORA_CONFIG_DIR'] = str(work / 'editora-config')
    flags = {'Modest': [], 'Editora': ['--new-instance', '--no-session'],
             'Sublime': ['--multiinstance'], 'Zed': ['--user-data-dir', str(work / 'zed')]}
    if name == 'Sublime':
        home = str(work / 'sublime-home')
        env.update(HOME=home, CFFIXED_USER_HOME=home)
    (work / 'modest-state.json').unlink(missing_ok=True)
    cmd = [str(exe), *flags[name], str(path)]
    if metric == TITLE:
        cmd.insert(0, str(watcher))
    else:
        env['MODEST_TRACE'] = 'exit'
    result = subprocess.run(cmd, env=env, cwd=work, capture_output=True, text=True, timeout=25)
    if result.returncode:
        raise ValueError(result.stderr.strip()[-400:] or f'Child exited with status {result.returncode}')
    if metric == TITLE:
        return float(result.stdout.strip())
    mark = re.search(r'^\s*([\d.]+) ms  first frame presented$', result.stderr, re.M)
    lines = path.read_bytes().count(b'\n') + 1
    if not mark or f'frame, {lines} lines,' not in result.stderr[:mark.start()]:
        raise ValueError('Missing first-frame marker for the requested document')
    return float(mark[1])


def chart(metric, rows, files):
    parts = []
    values = [r['ms'] for r in rows if r['metric'] == metric and r['ms'] is not None]
    maximum = max(values, default=1)
    for f in files:
        parts.append(f'<h3>{escape(f.name)}</h3>')
        names = dict.fromkeys(r['editor'] for r in rows if r['metric'] == metric and r['file'] == f.name)
        for name in names:
            attempts = [r for r in rows if (r['metric'], r['file'], r['editor']) == (metric, f.name, name)]
            v = sorted(r['ms'] for r in attempts if r['ms'] is not None)
            if not v:
                parts.append(f'<p>{name} · No valid samples</p>')
                continue
            median = statistics.median(v)
            p95 = v[math.ceil(.95 * len(v)) - 1]
            dots = ''.join(f'<i style="left:{100 * sample / maximum:.3f}%"></i>' for sample in v)
            parts.append(f'<div class="label"><strong>{name}</strong><b>{median:.1f} ms</b></div>'
                         f'<div class="track"><div style="width:{100 * median / maximum:.3f}%"></div></div>'
                         f'<div class="dots" aria-hidden="true">{dots}</div>'
                         f'<small>{len(v)}/{len(attempts)} runs · P95 {p95:.1f} · range {v[0]:.1f}–{v[-1]:.1f} ms</small>')
    return ''.join(parts)


def report(dest, rows, files, apps, notes, system, runs):
    def item(text):
        return '<li>' + escape(text) + '</li>'
    details = ''.join(item(f'{n} {version} · {MODES[n]}') for n, (_, version) in apps.items())
    fixture_list = ''.join(item(f'{p.name} · {len(p.read_bytes().splitlines())} lines · {p.stat().st_size:,} bytes'
                                f' · SHA-256 {hashlib.sha256(p.read_bytes()).hexdigest()}') for p in files)
    raw = ''.join('<tr>' + ''.join('<td>' + escape(str(v)) + '</td>' for v in
                  (r['round'], r['metric'], r['file'], r['editor'],
                   f"{r['ms']:.1f}" if r['ms'] is not None else r['error'])) + '</tr>' for r in rows)
    html = f"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Editor startup benchmark</title>
<style>
*{{box-sizing:border-box}}body{{margin:0 auto;padding:32px 18px 60px;max-width:880px;background:#f5f4ed;color:#172e28;font:16px/1.5 system-ui,sans-serif}}
h1{{font:600 clamp(2rem,7vw,3.8rem)/1.07 Georgia,serif;margin:10px 0}}h2{{margin:0 0 8px}}h3{{border-top:1px solid #d5dad1;padding-top:16px;margin-bottom:8px}}
section,details{{background:#fffefa;border:1px solid #d5dad1;border-radius:12px;padding:20px;margin-top:18px}}
.label{{display:flex;justify-content:space-between;margin-top:12px}}.track{{height:10px;background:#e6ebe3;margin:4px 0;border-radius:3px;overflow:hidden}}.track div{{background:#216e59;height:100%}}.dots{{position:relative;height:9px;margin:2px 3px}}.dots i{{position:absolute;top:2px;width:5px;height:5px;border-radius:50%;background:#a95825;transform:translateX(-50%)}}small{{color:#485b54}}a{{color:#185748}}
li,td{{overflow-wrap:anywhere}}table{{border-collapse:collapse;font-size:.88rem}}td,th{{text-align:left;padding:5px;border-bottom:1px solid #ddd}}summary{{cursor:pointer;font-weight:650}}.scroll{{overflow:auto}}@media(max-width:500px){{section,details{{padding:14px}}}}
</style><main><h1>Editor startup benchmark</h1><p>{escape(system)}<br>{escape(datetime.now().astimezone().isoformat(timespec='seconds'))}</p>
<section><h2>Launch to document window</h2><p>Median milliseconds from launching the executable with a file argument until its process owns an on-screen window with the filename in its title. WindowServer polling interval: 5 ms. Text visibility and input readiness require separate measurements.</p>
{chart(TITLE, rows, files)}</section>
<section><h2>First document frame</h2><p>Modest only. From process creation to its first Metal frame submission and Core Animation flush, in a separate run. This marker precedes confirmation of pixels on the display.</p>
{chart(FRAME, rows, files)}</section>
<section><h2>Published reference</h2><p>Editora reports a single-file median of 520 ms for Editora 0.22.0, 590 ms for VS Code 1.142.0 and 2,180 ms for IntelliJ IDEA 2026.2.3. Five runs on an M5 with 16 GB and macOS 27.0. Their Markdown has 710 lines; our generated document has the same line count and different contents. Compare editors directly using the local charts above. <a href="https://editora-project.dev/compare/">Editora’s published methodology</a></p>
<p>Apple defines a separate first-frame and responsiveness metric in XCTest. This report uses the window-title observer and Modest’s own marker. <a href="https://developer.apple.com/documentation/xctest/xctapplicationlaunchmetric">Apple’s launch metric</a></p></section>
<section><h2>Run conditions</h2><p>Direct executable launch, fresh measured process, no project. One discarded warm-up per editor, file and metric. {runs} measured rounds. Editor order rotates each round. Files and filesystem caches stay warm. Bars show medians from zero on a common scale within each chart. Dots show individual runs. P95 uses nearest rank.</p><ul>{details}</ul>
<h3>Fixtures</h3><ul>{fixture_list}</ul></section>
{('<section><h2>Skipped or incomplete measurements</h2><ul>' + ''.join(item(n) for n in notes) + '</ul></section>') if notes else ''}
<details><summary>Individual measurements</summary><div class="scroll"><table><tr><th>Round</th><th>Metric</th><th>File</th><th>Editor</th><th>ms / error</th></tr>{raw}</table></div></details></main></html>"""
    (dest / 'report.html').write_text(html, encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runs', type=int, default=5, help='measured rounds per scenario (default: 5)')
    parser.add_argument('--app', action='append', metavar='EDITOR=/path/to/App.app',
                        help='select an editor and bundle; repeat for comparisons (Modest, Sublime, Editora, Zed)')
    parser.add_argument('--fixtures', type=Path, help='directory containing frozen startup fixtures')
    parser.add_argument('--output', type=Path, help='new report directory (default: timestamped under output/)')
    args = parser.parse_args()
    if sys.platform != 'darwin' or args.runs < 1:
        parser.error('macOS and a positive --runs value are required')
    requested = {}
    if args.app:
        for entry in args.app:
            name, sep, path = entry.partition('=')
            if not sep or name not in APPS or not path or name in requested:
                parser.error(f'Invalid or duplicate --app: {entry}')
            requested[name] = Path(path).expanduser().resolve()
        if 'Modest' not in requested:
            parser.error('Include --app Modest=/path/to/Modest.app for the frame test')
    else:
        requested = {name: Path('/Applications') / (bundle + '.app') for name, bundle in APPS.items()}
    notes, apps = [], {}
    for name, path in requested.items():
        if not path.is_dir() and not args.app and name != 'Modest':
            notes.append(f'{name}: application not installed at {path}')
            continue
        try:
            apps[name] = installed(path)
        except (OSError, ValueError, KeyError) as err:
            parser.error(str(err))
    dest = (args.output or ROOT / 'output' / 'editor-startup' / datetime.now().strftime('%Y%m%d-%H%M%S-%f')).resolve()
    dest.mkdir(parents=True, exist_ok=False)
    system = ' · '.join([text_command('sysctl', '-n', 'machdep.cpu.brand_string'),
                         f"{int(text_command('sysctl', '-n', 'hw.memsize')) // 2**30} GB",
                         'macOS ' + platform.mac_ver()[0], text_command('sw_vers', '-buildVersion')])
    rows = []
    failed = False
    with tempfile.TemporaryDirectory(prefix='modest-benchmark-') as tmp:
        work = Path(tmp)
        files = fixtures(work)
        if args.fixtures:
            for path in files:
                shutil.copyfile(args.fixtures / path.name, path)
        saved = dest / 'fixtures'
        saved.mkdir()
        for path in files:
            shutil.copyfile(path, saved / path.name)
        if 'Zed' in apps:
            config = work / 'zed/config'
            config.mkdir(parents=True)
            (config / 'settings.json').write_text(json.dumps({'restore_on_startup': 'none', 'auto_update': False}))
        watcher = work / 'window'
        subprocess.run(['xcrun', 'swiftc', '-O', str(ROOT / 'scripts/benchmark/window.swift'),
                        '-o', str(watcher)], check=True)
        displays = text_command(str(watcher), '--displays')
        power = text_command('pmset', '-g', 'batt').splitlines()
        system += ' · ' + displays
        if power:
            system += ' · ' + power[0].removeprefix('Now drawing from ').strip("'")
        if 'Sublime' in apps:
            prefs = work / 'sublime-home/Library/Application Support/Sublime Text/Packages/User'
            prefs.mkdir(parents=True)
            (prefs / 'Preferences.sublime-settings').write_text(json.dumps({
                'hot_exit': False, 'remember_open_files': False, 'update_check': False,
            }))
        binaries = {name: {'bundle': str(exe.parents[2]), 'version': version,
                           'sha256': hashlib.sha256(exe.read_bytes()).hexdigest()}
                    for name, (exe, version) in apps.items()}
        (dest / 'environment.json').write_text(json.dumps({'system': system, 'apps': binaries,
                                                         'runs': args.runs}, indent=2))
        for metric, names in [(TITLE, list(apps)), (FRAME, ['Modest'])]:
            for path in files:
                active = names.copy()
                for i in range(args.runs + 1):
                    if not active:
                        break
                    offset = i % len(active)
                    for name in active[offset:] + active[:offset]:
                        time.sleep(.5)
                        error, ms = '', None
                        try:
                            ms = measure(name, apps[name][0], path, work, watcher, metric)
                        except (ValueError, subprocess.TimeoutExpired) as err:
                            error = str(err)
                            failed = True
                            notes.append(f'{metric} / {path.name} / {name} / round {i}: {error}')
                            if i == 0:
                                active.remove(name)
                        if i:
                            rows.append(dict(round=i, metric=metric, file=path.name, editor=name, ms=ms, error=error))
                        print(i, metric, path.name, name, error or f'{ms:.1f} ms', flush=True)
        report(dest, rows, files, apps, notes, system, args.runs)
    with (dest / 'samples.csv').open('w', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=['round','metric','file','editor','ms','error'])
        writer.writeheader()
        writer.writerows(rows)
    print(dest / 'report.html')
    return int(failed)


if __name__ == '__main__':
    sys.exit(main())
