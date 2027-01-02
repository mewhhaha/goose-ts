set -e
one() { n=$1; shift; (time env RW=1 "$@" node ts-goose/tools/port/optimize.mjs --wasm32 library.wasm mod/$n.wasm) 2> mod/$n.txt || { echo "FAILED $n"; grep -v non-existing mod/$n.txt | tail -5; }; grep real mod/$n.txt | sed "s/^/$n /"; }
mkdir -p mod
one rw A=1 & one pii1 LIMITS=--partial-inlining-ifs=1 & wait
one pii4 LIMITS=--partial-inlining-ifs=4 & one fi120 FI=120 & wait
one oc100 OC=100 & one gufa EXTRA="--gufa-optimizing --local-cse --licm" & wait
one wraponly EXTRA= NOSSA=1 O1='{"inlineMcopy":0}' O2='{"inlineMcopy":0,"foldHeap":false,"splitMemOffset":false}' & one wrapmc EXTRA= NOSSA=1 O2='{"foldHeap":false,"splitMemOffset":false}' & wait
one conv LEVEL="--converge -O3" & one tail O2='{"tailcall":true}' & wait
one O4 LEVEL=-O4 || true
python3 ts-goose/tools/port/training/expand.py training
for i in 1 2 3 4; do node --trace-wasm-compilation-times ts-goose/tools/port/v8.mjs mod/rw.wasm --noEmit -p training > t$i.txt; echo "exit $?"; done
for k in 30 60 100 150; do node ts-goose/benchtmp/hints.mjs mod/rw.wasm mod/h$k.wasm $k t1.txt t2.txt t3.txt t4.txt; done
rm -f mod/*.txt; ls -la mod
