# exp.py OUT ROUNDS PROJECT... : V8 variants in turns on an idle machine, wall time from start to exit
import sys,os,subprocess,time,json,random,hashlib,statistics as st
sys.path[:0]=['ts-goose/docs/speed']
import bench
from pathlib import Path
root=Path('t3code').resolve(); W=Path('.').resolve(); node=str(W/'tools/node/bin/node')
O=str(W/'bin/v8/o3.wasm'); S='--singleThreaded'
V8=str(W/'ts-goose/tools/port/v8.mjs')
V={
 'base':([node,V8,O,S],{}),
 'tsc-rs':([node,str(W/'bin/tsrust/speed/bin/tsc-wasm.js'),S],{}),
 'fork':([node,V8,O],{}),
 'fork3M':([node,'--wasm-tiering-budget=3000000',V8,O],{}),
 'forknostack':([node,'--no-wasm-stack-checks',V8,O],{}),
 'native1':([str(W/'bin/native/ts-goose'),S],{}),
 'native':([str(W/'bin/native/ts-goose')],{}),
}
bench.CONFIG='tsconfig.exp.tmp.json'; bench.BASE='tsconfig.expbase.tmp.json'
a=['-p',bench.CONFIG,'--noEmit','--incremental','false','--composite','false','--pretty','false']
LIMIT=150
def run(p,c,e,x=()):
    s=time.time(); q=subprocess.Popen([*c,*a,*x],cwd=root/p,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env={**os.environ,**e})
    try: out,err=q.communicate(timeout=LIMIT)
    except subprocess.TimeoutExpired: q.kill(); out,err=q.communicate(); print('HANG',p,c,len(out),flush=True)
    return time.time()-s,hashlib.md5(out).hexdigest()[:6],q.returncode,err.decode()[-4000:],out
R={}; out=open(sys.argv[1],'w'); rounds=int(sys.argv[2]); P=sys.argv[3:]
with bench.temporary_configs(root,P):
  for p in P:
    print('==',p,flush=True)
    for _ in range(2): print('\n'.join(l[:400] for l in run(p,V['fork'][0],{'LOUD':'1'})[3].splitlines() if 'dispatch' not in l),flush=True)
    for r in range(rounds+1):
        L=list(V); random.Random(f'{p}{r//2}').shuffle(L)
        if r%2: L.reverse()
        for n in L:
            w,h,c,err,_=run(p,V[n][0],{**V[n][1]}); out.write(json.dumps([p,n,r,w,h,c])+'\n'); out.flush()
            if r: R.setdefault((p,n),[]).append(w)
            if h!=R.setdefault((p,'hash',n=='tsc-rs'),h): print('DIFFERS',p,n,h,c,err,flush=True)
    b=st.median(R[p,'base'])
    for n in ('base','tsc-rs','fork','native'):
        q=subprocess.run(['/usr/bin/time','-v',*V[n][0],*a],cwd=root/p,capture_output=True,text=True); print(n,[l.strip() for l in q.stderr.splitlines() if 'Maximum' in l or 'Minor' in l or 'time (sec' in l],flush=True)
    for n in V: x=sorted(R[p,n]); print(f'{p:24}{n:10}{st.median(x)*1000:8.0f} ms  {st.median(x)/b:.3f}   ({x[0]*1000:.0f}-{x[-1]*1000:.0f})',flush=True)

    good=R[p,'hash',False]; T=[]; bad=0
    while len(T)<60 and sum(T)<240:
        w,h,c,err,_=run(p,V['fork'][0],{}); T.append(w)
        if h!=good: bad+=1; print('STRESS DIFFERS',p,h,c,err,flush=True)
    print('stress',p,len(T),'runs',bad,'bad, median',round(st.median(T)*1000),'max',round(max(T)*1000),flush=True)
