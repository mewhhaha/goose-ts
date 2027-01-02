# exp.py OUT ROUNDS PROJECT... : V8 variants in turns on an idle machine, wall time from start to exit
import sys,os,subprocess,time,json,random,hashlib,statistics as st
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve(); node=str(W/'tools/node/bin/node')
S='--singleThreaded'
M=lambda n: str(W/f'bin/v8/{n}.wasm')
H=lambda d='tools/port': str(W/f'ts-goose/{d}/v8.mjs')
hf='--experimental-wasm-compilation-hints'
F=lambda *f: ([node,*f,H(),M('rw')],{})
L=('--no-wasm-loop-peeling','--no-wasm-loop-unrolling')
V={
 'tsc-rs':([node,str(W/'bin/tsrust/speed/bin/tsc-wasm.js'),S],{}),
 'new':F(),
 'noinl':F('--no-wasm-inlining'),
 'noloop':F(*L),
 'b6':F('--wasm-tiering-budget=6000000'),
 'b30':F('--wasm-tiering-budget=30000000'),
 'lazyv':F('--wasm-lazy-validation'),
 'noreas':F('--no-turbo-wasm-address-reassociation'),
 'nodeopt':F('--no-wasm-deopt'),
 'pool2':F('--v8-pool-size=2'),
 'combo':F('--no-wasm-inlining',*L,'--wasm-lazy-validation'),
 'nostack':F('--no-wasm-stack-checks'),
}
V['fork']=V['new']
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
LIMIT=150
def run(p,c,e,x=()):
    s=time.time(); q=subprocess.Popen([*c,*a,*x],cwd=root/p,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env={**os.environ,**e})
    try: out,err=q.communicate(timeout=LIMIT)
    except subprocess.TimeoutExpired: q.kill(); out,err=q.communicate(); print('HANG',p,c,len(out),flush=True)
    return time.time()-s,hashlib.md5(out).hexdigest()[:6],q.returncode,err.decode()[-9000:],out
R={}; out=open(sys.argv[1],'w'); rounds=int(sys.argv[2]); P=sys.argv[3:]
with bench.temporary_configs(root,P):
  for p in P:
    print('==',p,flush=True)
    for n in ('new','combo'): print(n); print('\n'.join(l[:200] for l in run(p,V[n][0],{'LOUD':'1','T0':str(time.time()*1000)})[3].splitlines()),flush=True)
    del V['fork']
    for r in range(rounds+1):
        L=list(V); random.Random(f'{p}{r//2}').shuffle(L)
        if r%2: L.reverse()
        for n in L:
            w,h,c,err,_=run(p,V[n][0],{**V[n][1]}); out.write(json.dumps([p,n,r,w,h,c])+'\n'); out.flush()
            if r: R.setdefault((p,n),[]).append(w)
            if h!=R.setdefault((p,'hash',n=='tsc-rs'),h): print('DIFFERS',p,n,h,c,err,flush=True)
    b=st.median(R[p,'tsc-rs']); V['fork']=V['new']
    for n in ('new','noinl','combo','b30'):
        q=subprocess.run(['/usr/bin/time','-v',*V[n][0],*a],cwd=root/p,capture_output=True,text=True); print(n,[l.strip() for l in q.stderr.splitlines() if 'Maximum' in l or 'Minor' in l or 'time (sec' in l],flush=True)
    for n in V:
      if n!='fork': x=sorted(R[p,n]); print(f'{p:24}{n:10}{st.median(x)*1000:8.0f} ms  {st.median(x)/b:.3f}   ({x[0]*1000:.0f}-{x[-1]*1000:.0f})',flush=True)

    good=R[p,'hash',False]; T=[]; bad=0
    while len(T)<60 and sum(T)<5:
        w,h,c,err,_=run(p,V['fork'][0],{}); T.append(w)
        if h!=good: bad+=1; print('STRESS DIFFERS',p,h,c,err,flush=True)
    print('stress',p,len(T),'runs',bad,'bad, median',round(st.median(T)*1000),'max',round(max(T)*1000),flush=True)
