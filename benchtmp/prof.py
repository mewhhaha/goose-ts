import sys,subprocess,os,re,collections
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve(); node=str(W/'tools/node/bin/node'); p=sys.argv[1]
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
with bench.temporary_configs(root,[p]):
  for mode in ([],):
    c=[node,'--perf-basic-prof','--interpreted-frames-native-stack',str(W/'ts-goose/tools/port/v8.mjs'),str(W/'rw.wasm'),*a,*mode]
    c=[node,'--perf-basic-prof',str(W/'ts-goose/tools/port/v8.mjs'),str(W/'rw.wasm'),*a,*mode]
    for ev in ('cpu-clock',):
        q=subprocess.run(['perf','record','-e',ev,'-F','1500','-g','-o',str(W/'perf.data'),'--',*c],cwd=root/p,capture_output=True,text=True)
        print('###',mode,ev,q.returncode,q.stderr[-300:],flush=True)
        for args in (['--no-children','--sort','comm,dso'],['--no-children','--sort','dso'],):
            o=subprocess.run(['perf','report','-i',str(W/'perf.data'),'--stdio','--no-inline','-g','none',*args],capture_output=True,text=True).stdout
            print('\n'.join([l for l in o.splitlines() if l and l[0]!='#'][:25]),flush=True)
        o=subprocess.run(['perf','report','-i',str(W/'perf.data'),'--stdio','--no-inline','-g','none','--no-children','--sort','dso,symbol'],capture_output=True,text=True).stdout
        lines=[l for l in o.splitlines() if l and l[0]!='#']
        for k,rx in (('kernel',r'\[k'),('node',r' node .*\[\.\]'),('jit',r'JS:|perf-\d+\.map|\[JIT\]')):
            L=[l for l in lines if re.search(rx,l)]
            print('---',k,round(sum(float(l.split('%')[0]) for l in L),1),flush=True); print('\n'.join(l[:170] for l in L[:45]),flush=True)
        o=subprocess.run(['perf','report','-i',str(W/'perf.data'),'--stdio','--no-inline','--no-children','--sort','symbol','-G','-g','caller,0.5,callee,function,percent','--percent-limit','1.5'],capture_output=True,text=True).stdout
        print('--- callers'); print(chr(10).join([l[:140] for l in o.splitlines() if l and l[0]!='#'][:150]),flush=True)
