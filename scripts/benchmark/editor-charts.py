"""Render GitHub-compatible comparison charts from the archived editor samples."""
import argparse
import csv
from collections import defaultdict
from pathlib import Path
from statistics import median
from xml.sax.saxutils import escape

EDITORS = ['Modest', 'TextEdit', 'Zed', 'Sublime Text', 'VS Code', 'IntelliJ IDEA']
FILES = {'empty.txt':'Empty text file', 'config.yaml':'YAML · 10 lines',
         'notes.txt':'Text · 1,599 B', 'config.json':'JSON · 935 B',
         'reference.md':'Markdown · 710 lines', 'mixed.md':'Mixed Markdown · 132 B',
         'sqlite3.c':'SQLite C · 9.3 MB', 'records.xml':'XML · 100 MB'}
METRICS = {'title_ms':('Document window title','ms'), 'idle_confirmed_s':('Time to confirmed idle','s'),
           'cpu_s':('Process-tree CPU time','s'), 'footprint_MiB':('Memory at confirmed idle','MiB'),
           'peak_MiB':('Peak sampled memory','MiB')}


def chart(path, title, panels, unit, partial=()):
    width = 460 if len(panels) == 1 else 920
    height = 50 + ((len(panels)+1)//2)*204
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img">',
           f'<title>{escape(title)}</title><rect width="{width}" height="{height}" fill="#f4f7fa"/>',
           '<g font-family="system-ui,sans-serif" fill="#192f40">']

    def label(x,y,text,size,weight=400):
        svg.append(f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}">{escape(text)}</text>')

    label(16,28,f'{title} ({unit})',20,650)
    for i,(heading,values) in enumerate(panels):
        x,y = 16+(i%2)*460,52+(i//2)*204
        label(x,y+12,heading,15,650)
        maximum = max((v for v in values.values() if v is not None),default=1) or 1
        for j,name in enumerate(EDITORS):
            line = y+36+j*25
            label(x,line,name + ("*" if (heading,name) in partial else ""),13)
            value = values.get(name)
            if value is None:
                label(x+100,line,'No valid sample',12)
                continue
            length = 252*value/maximum
            fill = '#126d60' if name == 'Modest' else '#627c92'
            svg.append(f'<rect x="{x+100}" y="{line-11}" width="{length:.2f}" height="12" rx="2" fill="{fill}"/>')
            label(x+107+length,line,f'{value:,.{2 if unit=="s" else 1}f}',12)
    path.write_text('\n'.join(svg+['</g></svg>','']))


parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('matrix',type=Path)
parser.add_argument('yaml_csv',type=Path)
parser.add_argument('images',type=Path)
args=parser.parse_args()
samples=defaultdict(list)
with args.matrix.open() as f:
    for row in csv.DictReader(f):
        if row['status']=='ok':
            for key in METRICS:
                samples[row['file'],row['editor'],key].append(float(row[key]))
for key,(title,unit) in METRICS.items():
    panels=[]
    partial=set()
    for file,heading in FILES.items():
        values={e:median(samples[file,e,key]) for e in EDITORS if samples[file,e,key]}
        partial.update((heading,e) for e in values if len(samples[file,e,key]) < 3)
        panels.append((heading,values))
        if (file,key) in [('notes.txt','title_ms'),('records.xml','footprint_MiB')]:
            target='startup.svg' if file=='notes.txt' else 'memory.svg'
            chart(args.images/target,title,[(heading,values)],unit,partial)
    chart(args.images/f'editors-{key}.svg',title,panels,unit,partial)
yaml=defaultdict(list)
with args.yaml_csv.open() as f:
    for row in csv.DictReader(f):
        for name in EDITORS:
            prefix='Visual Studio Code' if name=='VS Code' else name
            if row['editor'].startswith(prefix+' ') and row['seconds_after_document']=='15':
                yaml[name].append(float(row['physical_footprint_MiB']))
chart(args.images/'editors-yaml-project.svg','Memory after 15 seconds',
      [('YAML folder · TextEdit opens the document alone',{e:median(yaml[e]) for e in EDITORS})],'MiB')
