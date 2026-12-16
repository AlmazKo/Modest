from pathlib import Path
import math,csv,json,statistics as st,collections
import sys
if len(sys.argv) != 2:
    sys.exit("Usage: phases.py DIRECTORY_WITH_LOCATION-TABS-BLOCK.jsonl")
p=Path(sys.argv[1])
rows=[]
def med(v):return st.median(v)
def p95(v):return sorted(v)[math.ceil(len(v)*.95)-1]
for f in sorted(p.glob('*-?-?.jsonl')):
 loc,tabs,block=f.stem.split('-')
 for line in f.open():
  r=json.loads(line)
  if r['run']<0:continue
  start=r['start']; total=r['ms']; n='42' if r['file']=='notes.txt' else '59'
  ev=[]
  for a in r['events']:
   name,ts=a.split(); t=(float(ts)-start)*1000
   if t>=0: ev.append((name,t))
   if name=='paint'+n and t>=0:break
  d=dict(ev)
  boundaries=['received','checked','readBytes','leave','remembered','tab','loaded','saved','recent','title','finished','draw'+n,'drawable'+n,'paint'+n]
  v=[d[x] for x in boundaries]
  assert all(t>=u for u,t in zip(v,v[1:])),(f,r['run'],ev)
  values=[v[0]]+[b-a for a,b in zip(v,v[1:])]
  names=['delivery','route','fileRead','leaving','oldState','tabSetup','load','newState','recents','titleTree','gitFocus','untilDraw','drawable','submitFlush']
  row=dict(location=loc,tabs=int(tabs),block=int(block),run=r['run'],case=r['case'],file=r['file'],total=total,local=total-v[0],**dict(zip(names,values)))
  for name in ['main','NSApplication','window_created','window_configured','first_frame_presented','menu']:
   row[name]=d.get(name)
  row['stateWrites']=row['oldState']+row['newState']
  rows.append(row)
if not rows:sys.exit("No matching trial files")
with (p/'samples.csv').open('w') as f:
 w=csv.DictWriter(f,fieldnames=rows[0]);w.writeheader();w.writerows(rows)
for case in ['launch','running']:
 for loc in ['repo','outside']:
  for tabs in [1,0]:
   rr=[r for r in rows if (r['case'],r['location'],r['tabs'])==(case,loc,tabs)]
   if rr:
    v=[r['total'] for r in rr];print(case,loc,tabs,len(v),*(round(z,1) for z in [med(v),p95(v),max(v)]),sum(t>=(100 if case=='launch' else 50) for t in v))
for key,rr in [('cold-tabs',[r for r in rows if r['case']=='launch' and r['tabs']]),('running-tabs',[r for r in rows if r['case']=='running' and r['tabs']]),('slow-tabs',[r for r in rows if r['case']=='running' and r['tabs'] and r['total']>=50]),('fast-tabs',[r for r in rows if r['case']=='running' and r['tabs'] and r['total']<50])]:
 if not rr:continue
 print(key,len(rr),{col:round(med([r[col] for r in rr]),1) for col in ['total','local','delivery','fileRead','stateWrites','tabSetup','load','recents','titleTree','gitFocus','untilDraw','drawable','submitFlush']})
 if key=='cold-tabs':print('launch milestones',{k:round(med([r[k] for r in rr]),1) for k in ['main','NSApplication','window_created','window_configured','first_frame_presented','menu']})
 if key=='slow-tabs':
  print('slowest', [(r['location'],*[round(r[k],1) for k in ['total','delivery','local','tabSetup','untilDraw','submitFlush']]) for r in sorted(rr,key=lambda r:-r['total'])[:5]])
