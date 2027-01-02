# Repeating the native and V8 comparisons

For a quick two-tool test, start with the [measurement guide](profile.md).
To regenerate the README from the checked-in measurements, run
`python3 -B docs/speed/charts.py --reports`. This checks the raw rows
against the seeded schedule, diagnostics and input records, then writes
the medians, quartiles, SVGs and image descriptions.

To collect fresh measurements, use Bash on an idle Linux x86-64 machine.
Run one group at a time from the repository root. Start in a fresh
checkout. Stop after [README charts](#readme-charts) for the published
configuration. The extended runs below are optional.

## Prepare the programs

Use the [README measurement revisions](experiments.md#readme-measurements)
and the [T3 Code install](experiments.md#inputs-and-comparison).
Keep T3 Code at `../t3code`, the TypeScript checkout at `../TypeScript-7.1.2`
and ts-rust at `../ts-rust`. Put `goosew`, `wtime-aot`, Go, Node and
`wasm-opt` on PATH. Use the same Node 26 binary throughout, including
preparation. The [benchmark workflow](https://github.com/mewhhaha/goose-ts/blob/abeaa36c4e7925d36df54c57518f65578c470b99/.github/workflows/bench-charts.yml)
pins the build tools and shows how to prepare each competitor.

1. Run `sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/merged`.
   This trains the native build from scratch. Training can change the
   block counts and generated code between runs.
2. Follow [running in V8](../../tools/port/README.md#running-in-v8) to
   prepare and optimize `build/v8-small/o3.wasm` with `--wasm32`. Only
   the extended run also needs `build/v8/o3.wasm` with memory64.
3. **Extended run only.** Build the original translator from an archive. Substitute the current
   build script so it can replay the old module's own profile. The original
   V8 launcher needs the original memory layout. It uses a single checker
   below because the default overflowed on Server.

Five panic messages in the old compiler included the absolute path of
the source tree. Changing its length moved other strings and made the
old training profile unusable. The snippet replaces that prefix **only**
in the archived translator's panic text to recover the original bytes
in any build directory. The two paths stand for the original build
directories. There is no need to create either one. Compare the hashes
against the original modules before using the results. The new
translator uses package names and needs no such substitution.

```bash
set -eu
mkdir -p build
mkdir build/before-src
git archive 00a312a5 tools/port | tar -C build/before-src -xf -
cp tools/port/build.sh build/before-src/tools/port/build.sh
python3 -B - <<'PY'
from pathlib import Path
src = Path("build/before-src/tools/port/call.go")
old = "f.t.fset.Position(e.Pos()).String()"
text = src.read_text()
assert text.count(old) == 1
src.write_text(text.replace(old, 'strings.Replace(' + old +
    ', os.Getenv("FROM_DIR"), os.Getenv("TO_DIR"), 1)'))
PY
export FROM_DIR="$(pwd -P)/build/before/tree/" TO_DIR=/workspace/goose-ts/build/port/tree/
gzip -dc docs/speed/evidence/training/merged-before.wtcount.gz > build/before.counts
BLOCK_COUNTS="$PWD/build/before.counts" sh build/before-src/tools/port/build.sh ../TypeScript-7.1.2/tsc build/before
TO_DIR=/workspace/goose-ts/build/inspect/tree/ GOWORK=off GOFLAGS=-mod=mod \
    build/before/port -C "$PWD/build/before/tree" -o "$PWD/build/before/v8" ./cmd/goosetsc
unset FROM_DIR TO_DIR
goosew build/before/v8/main.goose --target wasm-direct -O2 --wasm-memory64 --wasm-sparse-stacks \
    --wasm-stack-reserve 2728M --wasm-word-views --wasm-bundled-host --unsafe-no-index-checks -o build/before/v8.wasm
sha256sum --check <<'HASHES'
21b0698ecb255efd51774b9bec37b23f7c7b7a506148298b919d2a49ea947e4a  build/before/tsc.wasm
5bc01cf402f82514906e01d21cfdf3773ae506c00d5e56f2451a4898f380b96f  build/before/v8.wasm
e434e998a5a5fe37c218b1e287e5a23dba4d1d6ade58774c92c92a89101b60a7  build/before/tsc-plain
HASHES
```

I tested the archive recipe in a different build directory. All 232
generated files for each target matched the corresponding original
translation. Both Wasm files and the unprepared native executable
matched byte for byte. The prepared executable had the same entry
point and code segment. Its data includes the clock and output path,
so keep track of the [actual image hashes](experiments.md#separating-training-variation-from-compiler-changes)
for each run.

Set these environment variables to absolute paths without spaces. Keep
each native executable next to its declarations. Leave the Wasm packages
intact, including worker scripts.

| Variable | File or directory |
|---|---|
| `TSC` | Native TypeScript 7.1.2 executable |
| `RATTLE` | Extended run only, ts-rattle main, `build/ts-rattle` from [tools/release.sh](https://github.com/pingdotgg/ts-rattle/blob/7816fdbcce30d89ebb68157f62fccedd50874434/tools/release.sh) |
| `RUSTY` | [Trained Rust branch](experiments.md#build-inputs) executable, with prepared library |
| `TSC_RS`, `TSRS_NATIVE` | Native tsc-rs and tsrs executables |
| `NODE` | Node.js executable |
| `TSRS` | Directory of `@tsrs/wasm` |
| `SPEED`, `SIZE` | ts-rust Wasm package directories for the speed and size builds |

## README charts

Choose an allowed four-CPU group for this host. Record any change
from the following affinity. Use the same group for both tracks. For
the CPU calibration, see [comparing commands](profile.md#comparing-commands).
The harness leaves failed or interrupted runs marked incomplete. Keep them
separate and fix the cause before repeating a group with a fresh output name.

```bash
set -eu
export GOMAXPROCS=4 TS_GOOSE_FORK_ERRORS=1
export TS_GO_REPO="$(realpath ../TypeScript-7.1.2/tsc)"
base=(--reference "$TSC" --library "$(dirname "$TSC")" --limit 360)
chart=(taskset -c 0-3 python3 -Bu docs/speed/bench.py record ../t3code "${base[@]}" --warmups 1 --rounds 6)
native=(
  --tool "goose=build/merged/ts-goose" --library build/merged/tsc.wasm
  --tool "rusty=$RUSTY --fast --checkers 4" --library "$(dirname "$RUSTY")"
  --tool "tsc-rs=$TSC_RS --fast --checkers 4" --library "$(dirname "$TSC_RS")"
  --tool "tsrs=$TSRS_NATIVE --fast --checkers 4" --library "$(dirname "$TSRS_NATIVE")"
  --tool "aa=$RUSTY --fast --checkers 4"
  --tool "tsc=$TSC"
)
v8=(
  --tool "tsrs=$NODE $TSRS/bin/tsrs-wasm.js --fast"
  --tool "goose=$NODE tools/port/v8.mjs build/v8-small/o3.wasm"
  --tool "tsc-rs=$NODE $SPEED/bin/tsc-wasm.js --singleThreaded"
  --tool "small=$NODE $SIZE/bin/tsc-wasm.js --singleThreaded"
  --tool "aa=$NODE $TSRS/bin/tsrs-wasm.js --fast"
  --artifact "$SPEED" --artifact "$SIZE" --artifact "$TSRS"
  --library "$TSRS/tsrs.wasm" --library ../ts-rust/crates/ts_goport/libs --library build/v8-small/o3.wasm
)
"${chart[@]}" "${native[@]}" --seed 581039 --out build/readme-native.json
"${chart[@]}" "${v8[@]}" --seed 273161 --out build/readme-v8.json
python3 -B docs/speed/analyze.py build/readme-native.json goose rusty --balanced --control aa --same-inputs build/readme-v8.json
python3 -B docs/speed/analyze.py build/readme-v8.json goose tsrs --balanced --control aa --same-inputs build/readme-native.json
```

`record` requires the reference file order and an extra type error
in every project. Keep the labels and their order fixed. The seed
determines the order of the commands within each pair of rounds. The
second copy of a command (`aa`) measures noise and gets no bar.
Six rounds give only three pairs, too few for the 95% intervals.

To replace the published charts after both runs pass, update
`versions` in `docs/speed/results.json` for the packages and source
commits you measured. Several programs report the same TypeScript
version. Package versions cannot be inferred from that text.

```bash
for target in native v8
do
    gzip -n -c "build/readme-$target.json" > "docs/speed/evidence/readme-$target.json.gz"
done
python3 -B docs/speed/charts.py --reports
```

## Extended comparison

This longer design adds the original builds and other runtime
settings. Use the same shell and build the additional programs above.
Do not combine these measurements with the chart runs.

```bash
common=("${base[@]}" --project-error --require-order --warmups 2 --rounds 24)
native+=(
  --tool "rattle=$RATTLE --fast --checkers 4" --library "$(dirname "$RATTLE")"
  --tool "before=build/before/ts-goose" --library build/before/tsc.wasm
  --tool "default=$RATTLE"
)
v8+=(
  --tool "before=$NODE build/before-src/tools/port/v8.mjs build/before/v8.wasm --singleThreaded" --library build/before/v8.wasm
  --tool "wide=$NODE tools/port/v8.mjs build/v8/o3.wasm --singleThreaded" --library build/v8/o3.wasm
  --tool "wide-default=$NODE tools/port/v8.mjs build/v8/o3.wasm"
  --tool "tsrs-default=$NODE $TSRS/bin/tsrs-wasm.js"
  --tool "speed-default=$NODE $SPEED/bin/tsc-wasm.js"
)
check=(taskset -c 0-3 python3 -Bu docs/speed/compare.py)
"${check[@]}" ../t3code "${common[@]}" "${native[@]}" --seed 581039 --out build/final-native.json
"${check[@]}" ../t3code "${common[@]}" "${v8[@]}" --seed 273161 --out build/final-v8.json
```

## Check another project

Run the following separately in the same shell. Zod comes from the
frozen T3 installation. The copy keeps the config and error test
outside the package store. It checks declarations too. Keep this
project out of the six-project means.

```bash
mkdir ../heldout
cp -a ../t3code/node_modules/.pnpm/zod@4.6.5/node_modules/zod ../heldout/
printf '%s\n' '{"compilerOptions":{"module":"NodeNext","target":"ES2024","strict":true,"types":[],"skipLibCheck":false},"files":["src/index.ts"]}' > ../heldout/zod/tsconfig.bench.json
heldout=(../heldout --config zod/tsconfig.bench.json --seed 5211)
"${check[@]}" "${heldout[@]}" "${common[@]}" "${native[@]}" --out build/holdout-native.json
"${check[@]}" "${heldout[@]}" "${common[@]}" "${v8[@]}" --out build/holdout-v8.json
```

## Compare

Read times within each run. The two input audits compare workloads
across tracks. The intervals resample paired blocks separately within
each project. The command-line median table from `compare.py` uses
individual rounds. Use the following commands for the primary estimates.

```bash
for group in final holdout
do
    n=build/$group-native.json
    v=build/$group-v8.json
    python3 -B docs/speed/analyze.py "$n" goose rusty --balanced --control aa --same-inputs "$v" --simultaneous 1
    python3 -B docs/speed/analyze.py "$v" goose tsrs --balanced --control aa --same-inputs "$n" --simultaneous 1
done
```

See [reading the numbers](profile.md#reading-the-numbers) for noise
checks, other competitors and metrics. The raw report fingerprints the
executables actually run. Preparing a module can store different clock
values on each build. Compare the unprepared inputs and counters as
well as the final hashes.
