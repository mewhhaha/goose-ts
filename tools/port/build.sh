#!/bin/sh
# Translate the TypeScript compiler to Goose and build it. Usage: build.sh TYPESCRIPT_TSC_DIR OUTPUT_DIR
set -eu
here=$(cd "$(dirname "$0")" && pwd)
source=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
export GOWORK=off GOFLAGS=-mod=mod
python3 -B "$here/upstream/derive.py" --source "$source" --output "$out/tree"
(cd "$here" && go build -o "$out/port" .)
"$out/port" -C "$out/tree" -o "$out/goose" ./cmd/goosetsc
goosew "$out/goose/main.goose" --target wasm-direct -O2 --wasm-memory64 --wasm-sparse-stacks \
  --wasm-stack-reserve "${STACK_RESERVE:-128M}" --cache-dir "$out/cache" --jobs auto -o "$out/tsc.wasm"
wtime-aot "$out/tsc.wasm" -o "$out/tsc" --backend x64
