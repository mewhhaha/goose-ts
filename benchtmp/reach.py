import sys,subprocess,time,collections,hashlib
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve()
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
c=[str(W/'bin/native/tsc'),*'--allow-files / --allow-fork --allow-env FORCE_COLOR --allow-env NO_COLOR --allow-env TERM --output-limit 64000000000 --'.split()]
with bench.temporary_configs(root,['apps/server','apps/web','apps/mobile']):
  for p in ('apps/server','apps/web','apps/mobile'):
    n=collections.Counter(); T=[]; slow=[]
    for i in range(80 if p=='apps/server' else 10):
        s=time.time(); q=subprocess.run(c+a,cwd=root/p,capture_output=True,text=True); t=time.time()-s
        h=hashlib.md5(q.stdout.encode()).hexdigest()[:6]; T.append(t)
        k=tuple(sorted({l for l in q.stderr.splitlines()})); n[k]+=1
        if k: slow.append(t)
        if t>1.5*sorted(T)[len(T)//2]: print('## SLOW',round(t,2),k)
    print('##',p,'runs',len(T),'median',sorted(T)[len(T)//2],'max',max(T),'slow',len(slow),sum(slow)/max(1,len(slow)),h)
    for k,v in n.most_common(30): print('##',v,k)
  print(subprocess.run(c+a,cwd=root/'apps/server',capture_output=True,text=True).stdout)
