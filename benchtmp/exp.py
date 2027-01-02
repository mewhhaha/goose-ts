# exp.py OUT ROUNDS PROJECT... : V8 variants in turns on an idle machine, wall time from start to exit
import sys,os,subprocess,time,json,random,hashlib,statistics as st
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve(); node=str(W/'tools/node/bin/node')
O=str(W/'bin/v8/o3.wasm'); F=str(W/'ts-goose/tools/port/fast.mjs'); S='--singleThreaded'
fast=lambda **e: ([node,F,O,S],e)
V={
 'base':([node,str(W/'ts-goose/tools/port/v8.mjs'),O,S],{}),
 'tsc-rs':([node,str(W/'bin/tsrust/speed/bin/tsc-wasm.js'),S],{}),
 'nostack':fast(FLAGS='--no-wasm-stack-checks'),
 'budget3M':fast(FLAGS='--wasm-tiering-budget=3000000'),
 'budget1M':fast(FLAGS='--wasm-tiering-budget=1000000'),
 'pgo':fast(PGO=str(W/'pgo')),
 'prefault':fast(PREFAULT='32'),
 'all':fast(PGO=str(W/'pgo'),PREFAULT='32',FLAGS='--no-wasm-stack-checks'),
 'native1':([str(W/'bin/native/ts-goose'),S],{}),
 'native':([str(W/'bin/native/ts-goose')],{}),
}
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
T=W/'times.txt'
def run(p,c,e,x=()):
    s=time.time(); q=subprocess.Popen([*c,*a,*x],cwd=root/p,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env={**os.environ,**e,'TIMES':str(T),'T0':str(s*1000)}); out,err=q.communicate(); return time.time()-s,hashlib.md5(out).hexdigest()[:6],q.returncode,err[-300:],out
R={}; out=open(sys.argv[1],'w'); rounds=int(sys.argv[2]); P=sys.argv[3:]
with bench.temporary_configs(root,P):
  for p in P:
    print('==',p,flush=True)
    for n in ('base','native1','native'):
        o=run(p,*V[n],['--extendedDiagnostics'])[4].decode(); print(n,'|',' | '.join(' '.join(l.split()) for l in o.splitlines() if any(k in l for k in('time','Memory','Types','Instantiations','Files'))),flush=True)
    for r in range(rounds+1):
        L=list(V); random.Random(f'{p}{r//2}').shuffle(L)
        if r%2: L.reverse()
        for n in L:
            w,h,c,err,_=run(p,V[n][0],{**V[n][1],'NAME':f'{p} {n}'}); out.write(json.dumps([p,n,r,w,h,c])+'\n'); out.flush()
            if r: R.setdefault((p,n),[]).append(w)
            if h!=R.setdefault((p,'hash',n=='tsc-rs'),h): print('DIFFERS',p,n,h,c,err,flush=True)
    b=st.median(R[p,'base'])
    for n in V: x=sorted(R[p,n]); print(f'{p:24}{n:10}{st.median(x)*1000:8.0f} ms  {st.median(x)/b:.3f}   ({x[0]*1000:.0f}-{x[-1]*1000:.0f})',flush=True)
    # bounds: the same check three times in one process, and four processes at once
    run(p,*fast(REPEAT='3',NAME=f'{p} repeat')); run(p,*fast(REPEAT='3',NAME=f'{p} repeat-nostack',FLAGS='--no-wasm-stack-checks'))
    for k in (2,4):
        s=time.time(); Q=[subprocess.Popen([*fast()[0],*a],cwd=root/p,stdout=subprocess.DEVNULL,env={**os.environ,'TIMES':str(T),'T0':str(s*1000),'NAME':f'{p} {k}-at-once'}) for _ in range(k)]; [q.wait() for q in Q]; print(f'{p:24}{k} at once {(time.time()-s)*1000:.0f} ms',flush=True)
print(T.read_text())
