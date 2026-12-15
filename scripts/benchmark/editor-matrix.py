"""Measure six installed Mac editors against the verified opening and startup corpus."""
import argparse
import csv
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
APPS = Path('/Applications')
EDITORS = {
    'Modest': 'Modest.app/Contents/MacOS/Modest',
    'Sublime Text': 'Sublime Text.app/Contents/MacOS/sublime_text',
    'Zed': 'Zed.app/Contents/MacOS/zed',
    'VS Code': 'Visual Studio Code.app/Contents/MacOS/Code',
    'IntelliJ IDEA': 'IntelliJ IDEA.app/Contents/MacOS/idea',
    'TextEdit': None,
}


def launch(name, folder, file, temp, sampler):
    env = os.environ.copy()
    args = [file]
    if name == 'Modest':
        env['MODEST_STATE'] = str(temp / 'state')
    elif name == 'Sublime Text':
        env.update(HOME=str(temp), CFFIXED_USER_HOME=str(temp))
        args = ['--multiinstance', file]
    elif name == 'Zed':
        args = ['--user-data-dir', temp / 'profile', file]
    elif name == 'VS Code':
        user = temp / 'profile/User'
        user.mkdir(parents=True)
        (user / 'settings.json').write_text(json.dumps({'workbench.startupEditor':'none','update.mode':'none'}))
        args = ['--user-data-dir', user.parent, '--extensions-dir', temp / 'extensions', '--skip-welcome', file]
    elif name == 'IntelliJ IDEA':
        options = temp / 'config/options'
        options.mkdir(parents=True)
        (options / 'other.xml').write_text('<application />')
        entries = ''.join(f'<entry key="{p}" value="true"/>' for p in {folder, folder.resolve()})
        (options / 'trusted-paths.xml').write_text(f'<application><component name="Trusted.Paths"><option name="TRUSTED_PROJECT_PATHS"><map>{entries}</map></option></component></application>')
        props = temp / 'idea.properties'
        props.write_text(''.join(f'idea.{k}.path={temp/k}\n' for k in ('config','system','log','plugins')))
        env['IDEA_PROPERTIES'] = str(props)
        args = [folder, file]
    start = time.clock_gettime(time.CLOCK_MONOTONIC)
    if name == 'TextEdit':
        pid = int(sp.check_output([sampler, 'textedit', file], timeout=30))
        return pid, None, start
    process = sp.Popen([APPS / EDITORS[name], *args], env=env, cwd=temp, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
    return process.pid, process, start


def trial(name, fixture, sampler):
    with tempfile.TemporaryDirectory() as tmp:
        temp = Path(tmp)
        folder = temp / 'TestProject'
        folder.mkdir()
        file = folder / fixture.name
        shutil.copyfile(fixture, file)
        pid, process, start = launch(name, folder, file, temp, sampler)
        try:
            sample = sp.run([sampler, str(pid), file.name, str(start)], capture_output=True, text=True, timeout=50)
            if sample.returncode:
                raise RuntimeError(sample.stdout.strip() or 'sampler failed')
            title, idle, cpu, memory, peak = map(float, sample.stdout.split())
            return [round(1000*title,1),round(idle,3),round(cpu,3),round(memory,1),round(peak,1),'ok']
        finally:
            try:
                if process is not None:
                    process.terminate()
                else:
                    os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            if process:
                try:
                    process.wait(4)
                except sp.TimeoutExpired:
                    process.kill()
                    process.wait()


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('corpus', type=Path)
parser.add_argument('csv', type=Path)
parser.add_argument('--runs', type=int, default=3)
parser.add_argument('--small-only', action='store_true', help='Only run the empty text and ten-line YAML cases')
parser.add_argument('--app', type=Path, default=APPS/'Modest.app')
args = parser.parse_args()
if args.runs < 1:
    parser.error('Expected at least one round')
EDITORS['Modest'] = args.app.resolve() / 'Contents/MacOS/Modest'
failed = False
fixtures = sorted((args.corpus/'startup').glob('*')) + sorted((args.corpus/'opening').glob('*'))
if len(fixtures) != 6:
    parser.error('Expected an unpacked v1 corpus with four startup and two opening files')
with tempfile.TemporaryDirectory() as tmp, args.csv.open('x') as out:
    empty = Path(tmp) / 'empty.txt'
    empty.touch()
    small = [empty, HERE / 'fixtures/yaml-project/config.yaml']
    fixtures = small if args.small_only else fixtures + small
    sampler = Path(tmp) / 'sampler'
    sp.run(['swiftc','-O',HERE/'editor-sampler.swift','-o',sampler],check=True)
    writer = csv.writer(out,lineterminator='\n')
    writer.writerow(['file','editor','run','title_ms','idle_confirmed_s','cpu_s','footprint_MiB','peak_MiB','status'])
    names = list(EDITORS)
    for i in range(args.runs):
        for fixture in fixtures:
            for name in names[i%len(names):] + names[:i%len(names)]:
                try:
                    values = trial(name, fixture, sampler)
                except (RuntimeError, OSError, sp.SubprocessError) as error:
                    failed = True
                    values = ['']*5 + [str(error)]
                writer.writerow([fixture.name,name,i+1,*values])
                out.flush()
sys.exit(int(failed))
