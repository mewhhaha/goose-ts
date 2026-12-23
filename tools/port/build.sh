#!/bin/sh
# Translate the TypeScript compiler to Goose and build it. Usage: build.sh TYPESCRIPT_TSC_DIR OUTPUT_DIR
#
# OUTPUT_DIR/ts-goose takes the arguments of tsc. It grants files, processes and color settings to OUTPUT_DIR/tsc, the
# finished program, which starts with the library parsed, bound and checked. To grant less, run that one as
#   tsc --allow-files DIR -- ARGUMENTS
# Without --allow-fork one process does all the work, with the same result. OUTPUT_DIR/tsc-plain is the same program
# before that preparation. GOOSEW and WTIME_AOT name other tools than those on PATH. CHECKED=1 keeps the index and
# memory checks of the generated code.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
source=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
export GOWORK=off GOFLAGS=-mod=mod
indexes=--unsafe-no-index-checks
memory=--unsafe-no-memory-checks
if [ "${CHECKED:-0}" = 1 ]; then
  indexes=
  memory=
fi
python3 -B "$here/upstream/derive.py" --source "$source" --output "$out/tree"
(cd "$here" && go build -o "$out/port" .)
"$out/port" -C "$out/tree" -o "$out/goose" ./cmd/goosetsc
"${GOOSEW:-goosew}" "$out/goose/main.goose" --target wasm-direct -O2 --wasm-memory64 --wasm-sparse-stacks \
  --wasm-stack-reserve "${STACK_RESERVE:-2G}" --wasm-bundled-host $indexes --cache-dir "$out/cache" --jobs auto -o "$out/tsc.wasm"
"${WTIME_AOT:-wtime-aot}" "$out/tsc.wasm" -o "$out/tsc-plain" --backend x64 --whole-program \
  --native-stack-mib 4096 $memory
"$out/tsc-plain" --allow-files / --allow-fork -- --write-image "$out/tsc"
cat > "$out/ts-goose" <<'EOF'
#!/bin/sh
self=$0
if [ -h "$self" ]; then self=$(readlink -f "$self"); fi
exec "${self%/*}/tsc" --allow-files / --allow-fork --allow-env FORCE_COLOR --allow-env NO_COLOR --allow-env TERM -- "$@"
EOF
chmod +x "$out/ts-goose"
# The program contains TypeScript.
cp "$source/LICENSE" "$out/LICENSE-TYPESCRIPT"
if [ -f "$source/../NOTICE.txt" ]; then cp "$source/../NOTICE.txt" "$out/NOTICE-TYPESCRIPT"; fi
