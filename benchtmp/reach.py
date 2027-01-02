import sys,subprocess,time,collections,hashlib
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve()
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
c=[str(W/'bin/native/tsc'),*'--allow-files / --allow-fork --allow-env FORCE_COLOR --allow-env NO_COLOR --allow-env TERM --output-limit 64000000000 --'.split()]
with bench.temporary_configs(root,['apps/server']):
    p='apps/server'; seen=0
    for i in range(120):
        s=time.time(); q=subprocess.run(c+a,cwd=root/p,capture_output=True,text=True); t=time.time()-s
        if 'AGAIN' in q.stderr:
            seen+=1; print('## RUN',i,round(t,2)); print('\n'.join('## '+l.replace(str(root),'')[:1500] for l in q.stderr.splitlines()))
            if seen>=5: break
    print('## runs',i+1,'seen',seen)
