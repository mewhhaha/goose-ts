#!/bin/sh
# Translate the TypeScript compiler to Goose and build it. Usage: build.sh TYPESCRIPT_TSC_DIR OUTPUT_DIR
#
# OUTPUT_DIR/ts-goose takes the arguments of tsc. It grants files, processes and color settings to OUTPUT_DIR/tsc, the
# finished program, which starts with the library parsed, bound and checked. To grant less, run that one as
#   tsc --allow-files DIR -- ARGUMENTS
# Without --allow-fork one process does all the work, with the same result. OUTPUT_DIR/tsc-plain is the same program
# before that preparation. GOOSEW and WTIME_AOT name other tools than those on PATH. CHECKED=1 keeps the index and
# memory checks of the generated code and does not optimize it, and then one process parses all files. TARGET_CPU names
# another level of x86-64 than v3, which most processors since 2013 have. Without a name, wtime-aot would use everything
# that the processor of the build has.
# PROFILE=1 adds Wasm function names and tsc-plain.map for docs/speed/hotspots.py.
# KEEP_BLOCKS=1 keeps the native training profile in OUTPUT_DIR/blocks.
# BLOCK_COUNTS=PATH reuses one such profile for the exact same Wasm module.
# V8=1 builds only the module for tools/port/v8.mjs.
# V8=1 ALLOC_PROFILE=1 makes a separate module that samples word allocations.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
source=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
export GOWORK=off GOFLAGS=-mod=mod
indexes=--unsafe-no-index-checks
memory=--unsafe-no-memory-checks
optimize=--optimize
names=
map=
reserve=${STACK_RESERVE:-16G}
words=
port_flags=
if [ "${KEEP_BLOCKS:-0}" = 1 ] || [ -n "${BLOCK_COUNTS:-}" ]; then
  if [ "${V8:-0}" = 1 ] || [ "${CHECKED:-0}" = 1 ]; then
    echo "build.sh: training profiles require an optimized native build" >&2
    exit 1
  fi
  if [ "${KEEP_BLOCKS:-0}" = 1 ] && [ -n "${BLOCK_COUNTS:-}" ]; then
    echo "build.sh: use either KEEP_BLOCKS or BLOCK_COUNTS" >&2
    exit 1
  fi
fi
if [ "${V8:-0}" = 1 ]; then
  port_flags=-v8
  # optimize.mjs finds functions by name, and removes the names.
  names=--wasm-names
  # With eight regions, eight small strides (including the stack) and
  # one large one for MEM fit in 14 GiB. V8 allows 16 GiB.
  if "${GOOSEW:-goosew}" --help | grep -q -- --wasm-word-reserve; then
    reserve=${STACK_RESERVE:-512M}
    words="--wasm-word-reserve ${WORD_RESERVE:-10G}"
  else
    if [ -n "${WORD_RESERVE:-}" ]; then
      echo "build.sh: WORD_RESERVE needs a goosew with --wasm-word-reserve" >&2
      exit 1
    fi
    reserve=${STACK_RESERVE:-2728M}
  fi
fi
if [ "${PROFILE:-0}" = 1 ]; then
  names=--wasm-names
  map=--function-map
fi
if [ "${ALLOC_PROFILE:-0}" = 1 ]; then
  if [ "${V8:-0}" != 1 ]; then
    echo "build.sh: ALLOC_PROFILE requires V8=1" >&2
    exit 1
  fi
  names=--wasm-names
  port_flags="$port_flags -profile-words"
fi
if [ "${CHECKED:-0}" = 1 ]; then
  indexes=
  memory=
  optimize=
  port_flags="$port_flags -check"
fi
python3 -B "$here/upstream/derive.py" --source "$source" --output "$out/tree"
python3 -B "$here/../../benchtmp/trace.py" "$out/tree"
(cd "$here" && go build -o "$out/port" .)
"$out/port" $port_flags -C "$out/tree" -o "$out/goose" ./cmd/goosetsc
if [ -z "$indexes" ]; then
  # The indexes of files that other processes parsed are beyond the lengths that this one has.
  sed -i 's/wt_lanes_open(count) == 1/false/' "$out/goose/runtime.goose"
fi
"${GOOSEW:-goosew}" "$out/goose/main.goose" --target wasm-direct -O2 --wasm-memory64 --wasm-sparse-stacks \
  --wasm-stack-reserve "$reserve" --wasm-word-views $words --wasm-bundled-host $indexes $names --cache-dir "$out/cache" --jobs auto -o "$out/tsc.wasm"
# The program contains TypeScript.
cp "$source/LICENSE" "$out/LICENSE-TYPESCRIPT"
if [ -f "$source/../NOTICE.txt" ]; then cp "$source/../NOTICE.txt" "$out/NOTICE-TYPESCRIPT"; fi
if [ "${V8:-0}" = 1 ]; then exit 0; fi
compile() {
  "${WTIME_AOT:-wtime-aot}" "$out/tsc.wasm" --backend x64 --target-cpu "${TARGET_CPU:-x86-64-v3}" --whole-program $optimize \
    --native-stack-mib 4096 --huge-pages $memory "$@"
}
if [ -n "${BLOCK_COUNTS:-}" ]; then
  # wtime-aot checks the module hash and instruction count before use.
  compile -o "$out/tsc-plain" $map --block-counts "$BLOCK_COUNTS"
elif [ -n "$optimize" ] && [ -z "${QUICK:-}" ]; then
  # These runs show which code is worth optimizing. TypeScript's own sources use much of the compiler, a little of it in
  # the way of today's projects. training/ has that, and is small, so it is checked several times. Errors in TypeScript's
  # sources do not matter, because their imports are missing. Crashes do.
  compile -o "$out/tsc-counting" --count-blocks "$out/blocks"
  train() {
    code=0
    "$out/tsc-counting" --allow-files / --allow-fork -- --pretty false "$@" > "$out/training.txt" || code=$?
    if [ "$code" -gt 2 ] || grep -q "^error" "$out/training.txt"; then
      cat "$out/training.txt" >&2; echo "build.sh: the training run failed with $code" >&2; exit 1
    fi
  }
  rm -rf "$out/training"
  python3 "$here/training/expand.py" "$out/training"
  for single in true false; do
    for _ in 1 2 3 4 5 6 7 8; do
      train --singleThreaded $single -p "$out/training"
      if [ "$code" != 0 ]; then cat "$out/training.txt" >&2; echo "build.sh: tools/port/training has errors" >&2; exit 1; fi
    done
    cd "$source/../packages/typescript"
    train --singleThreaded $single --ignoreConfig \
      --noEmit --strict --target esnext --module nodenext --allowImportingTsExtensions --types "" src/*/*.ts src/*/*/*.ts
    cd - > /dev/null
  done
  compile -o "$out/tsc-plain" $map --block-counts "$out/blocks"
  rm -r "$out/tsc-counting" "$out/training.txt" "$out/training"
  if [ "${KEEP_BLOCKS:-0}" != 1 ]; then rm "$out/blocks"; fi
else
  compile -o "$out/tsc-plain" $map
fi
"$out/tsc-plain" --allow-files / --allow-fork -- --write-image "$out/tsc"
build=$(cksum "$out/tsc" | tr ' ' - | cut -d- -f1,2)
sed "s/@BUILD@/$build/" "$here/launcher.sh" > "$out/ts-goose"
chmod +x "$out/ts-goose"
