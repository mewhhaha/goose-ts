# Measuring full checks

`compare.py` times a fresh CLI process for each check of T3 Code. Use Linux, Python 3.10+
and an idle machine. `bench.py` still builds the README charts. Keep the two sets of
results separate. See [measurements and build inputs](experiments.md)
or [repeat the two full comparisons](reproduce.md).

## Comparing commands

Use the T3 checkout and lockfile from the experiment and the **native** TypeScript
7.1.2 `tsc` binary as the oracle. Install dependencies with the project's pinned
pnpm, `pnpm install --frozen-lockfile --ignore-scripts`. Make a copy of the compiler
before rebuilding, including the `tsc` next to `ts-goose`. Run from the repository root.

```sh
python3 -B docs/speed/compare.py ../t3code --reference "$TSC" \
    --tool "rattle=$RATTLE --fast --checkers 4" \
    --tool "before=build/before/ts-goose" --tool "now=build/port/ts-goose" \
    --tool "aa=$RATTLE --fast --checkers 4" \
    --library "$(dirname "$TSC")" --library "$(dirname "$RATTLE")" \
    --library build/before/tsc.wasm --library build/port/tsc.wasm \
    --project-error --require-order --rounds 24 --warmups 2 --seed 41 --out build/native.json

python3 -B docs/speed/compare.py ../t3code --reference "$TSC" \
    --tool "tsrs=$NODE $TSRS/bin/tsrs-wasm.js --fast" --artifact "$TSRS" \
    --tool "goose=$NODE tools/port/v8.mjs build/v8/tsc.wasm --singleThreaded" \
    --tool "aa=$NODE $TSRS/bin/tsrs-wasm.js --fast" \
    --library "$(dirname "$TSC")" --library "$TSRS/tsrs.wasm" --library build/v8/tsc.wasm \
    --project-error --require-order --rounds 24 --warmups 2 --seed 41 --out build/v8.json
```

- `$RATTLE` is the actual executable. Record which branch, commit and build it came
  from. The Rust port and the Rattle implementation are different baselines.
  `$NODE` is the same Node executable throughout the V8 track. `$TSRS` is the
  directory of `@tsrs/wasm`. V8 runs Wasm. Native runs a Linux executable.
- Commands are shell-split once, then executed directly in the project directory.
  Supply unique names for different modes, including default and fast. Existing
  file arguments are made absolute. Use `--artifact PATH` for files loaded
  indirectly, or a package directory to include its worker scripts and modules.
  The harness hashes those files, executables, scripts, modules
  and the compiler next to each `ts-goose` before and after the experiment.
  It records the output of `--version` separately. Also record package versions.
  For instance several ports identify themselves by their upstream TypeScript
  version. The harness rejects known project-cache and profiling flags. Check
  any wrapper scripts and environment variables for the same settings. Unset
  `GOPORT_FAST`, `TSRS_FAST` and `NODE_OPTIONS`, and pass explicit flags in
  the command. The report also records launch mode and common thread and
  Go garbage collection overrides when present.
- All six projects run by default. Repeat `--project packages/contracts` with
  other names for a subset. Add `--list-only` for a separate experiment timing
  file discovery and listing. The list includes work such as parsing and
  printing. Subtracting these medians cannot isolate checker time.
- Add `--require-order` to require the same listing order as TypeScript
  for every compiler, including the extra check with `--project-error`.
  The analyzer repeats this audit. By default the runner compares sorted
  listings including duplicate paths and records the order of each.
- For a different codebase, give its root as the first argument and one
  or more `--config packages/core/tsconfig.json` paths relative to it.
  The harness leaves these configs untouched. Each compiler starts in the
  config's own directory with the usual command-line overrides. Use a root
  containing every project input, including dependencies. Keep unsupported
  plugins out of the config and record the revision or package checksum.
  The two profilers below accept the same `--config` option.
- Give an identical command two different names for an A/A control. Consider
  pinning the whole command with `taskset -c`, with the same CPU set for all
  contenders. Record CPU limits, Node version, build options, training data and
  ambient load. Compare independent runs if the differences are small.

To check that the native and V8 experiments used the same inputs, add
`--same-inputs build/native.json` when analyzing `build/v8.json`. This
audits both reports. It requires the same TypeScript executable digest,
reference flags, library hashes, project set, revision, effective settings,
file contents, reference file order and diagnostics. It also checks the
extra error test when present. Both runs need `--library`.
The comparison still uses paired times within the first report only.
New reports record how the order was drawn. Keep the command order in
the JSON and use the same Python version to replay the random choices
for warmups and measured rounds.

On Linux, check the candidate CPU sets before benchmarking. For example, on
a guest with CPUs 0 through 4, run the following on an otherwise idle machine.

```sh
python3 -B docs/speed/calibrate.py --group 0,1,2,4 --group 0,1,2,3 --out build/cpus.json
```

This builds a small program with `cc -O2`. Workers pin themselves to the
requested CPUs and start together. Each checks the same 320 million dependent
multiply-adds. The rows in `processes` contain the CPU number, elapsed ns, task
CPU ns and final value. A large spread may indicate contention or differences
between cores. Compare close results again with another CPU set. These
measurements cannot correct a compiler time.

## What must agree

1. A small project with a semantic error must match TypeScript's exit code,
   stdout and stderr byte for byte. It catches tools silently doing less work.
   The examples also use `--project-error` to test checking in each actual
   project. The harness briefly creates a source file next to a local root
   and a second config extending the first with the same roots plus that
   file. TypeScript must add exactly one TS2322 and keep every original
   diagnostic. Each tool must reproduce the result with and without
   `--listFiles` and list exactly one additional file. The report keeps
   the diagnostic and hashes. Both files
   use exclusive creation and are removed before warmups. Omit this option
   when sources must be read-only or when another process watches the tree.
2. All tools get copies of the configs in their original directories, without
   the Effect plugin. The harness uses `--noEmit --incremental false --composite
   false --pretty false`. It never uses a project cache. Exclusive creation
   keeps another experiment's temporary configs safe.
   The harness checks the effective `--showConfig` output against TypeScript's,
   including the root list and inherited options. It records `singleThreaded`
   and `checkers` separately. ts-goose explicitly rejects `--showConfig`.
   Its entry in `tool_configs` is null, so the file list and diagnostics are
   particularly important for this compiler. Other errors stop the run.
3. Before timing, each candidate must reproduce TypeScript's file list,
   including multiplicity. In full checks, `--listFiles` must produce the
   diagnostics and the list in the same process for every candidate and
   TypeScript itself. For listing experiments and the independent reference
   list we use `--listFilesOnly`. The report retains the hash of each CLI's
   normalized file order in `file_order_sha256` before comparing sorted paths.
   Bundled standard libraries are compared by name. Other paths
   are relative to the checkout. The hashes cover these names, both temporary
   configs and every listed non-library file. At the end of the project the
   harness rechecks the input contents and the oracle's file list in the
   same mode, including traversal order and, for full checks, diagnostics. The first
   `--library` names the directory with TypeScript's declarations. Each
   additional one verifies the same files by name and content in another
   directory, or finds every declaration's bytes in a binary. This establishes
   the presence of the files. A tool can still use them differently. For
   compressed libraries, pass their source directory and record how the tool
   packs them.
4. TypeScript must succeed silently or report a source diagnostic and exit
   with 2. Every full run, including warmups, must match that exact result.
   Listing runs must reproduce the tool's verified listing. The harness
   also records both output hashes per observation after timing ends.
   `analyze.py` checks these against the expected diagnostic text or
   the verified listing hash when present. A failed gate,
   timeout or changing input invalidates the run. Only use reports with
   `complete` set to true. A matching file list and one bad program are useful
   checks alongside conformance. They cannot prove two compilers equivalent.

## Reading the numbers

The first command is the denominator. A ratio below 1 means the row took less
time. Each measured round runs every tool once. Each random order is followed by
its reverse. No sample is dropped. The median wall time and quartiles describe
individual tools. The paired ratio is the exponential of the median log of the
within-round time ratios. It can differ from the ratio of medians. At 12 or more
rounds, the 95% percentile interval resamples whole forward/reverse pairs 10,000
times. Treat it as descriptive, especially with few pairs, VM contention or slow
drift. The overall geometric mean gives each project equal weight. Look at
individual projects before drawing conclusions.

Compare a different pair without rerunning anything. `analyze.py` accepts
JSON and gzipped JSON. It matches rounds by number, checks exit statuses and
order reversal, and verifies that the next CLI started after the previous
tree drained. It calculates a 95% interval for the geometric mean by
independently resampling the paired blocks within each project.
The interval describes the fixed project set. It does not account for
testing multiple hypotheses or generalize to other projects or machines.

```sh
python3 -B docs/speed/analyze.py build/native.json now before --noise
python3 -B docs/speed/analyze.py build/native.json now rattle --metric tree
python3 -B docs/speed/analyze.py build/native.json now rattle --metric cpu
python3 -B docs/speed/analyze.py build/native.json now rattle --balanced
python3 -B docs/speed/analyze.py build/native.json now rattle --balanced --json > build/pair.json
```

If `aa` repeats the `rattle` command, check all measured competitors at once.

```sh
python3 -B docs/speed/analyze.py build/native.json now rattle --balanced --control aa
```

This verifies the two labels have identical argument lists and version
replies. Each line compares the candidate to one command over the same
projects. A directional result requires its interval to exclude one,
the control interval to include one and the absolute log ratio to exceed
the control's. Inspect flagged comparisons on a second CPU set. These are
checks for noise. They do not adjust the confidence intervals or estimate
the effect of changing hardware. Use the pair commands for project details.

As an order check, `--balanced` first takes the geometric mean of the two
ratios from each order and its reverse. It takes the median on the log scale
across these blocks. The per-project interval uses binomial ranks for at least
95% coverage under independent blocks with a common median. With 12 rounds
there are only six blocks and this interval spans the full range. The overall
interval still uses a bootstrap of whole blocks within each project. Decide
which estimator is primary before a new experiment.

For a claim about the whole field, also check the uncertainty of the
comparisons together. These commands retain the individual intervals
and add **approximate simultaneous 95% bands** for the overall ratios.

```sh
python3 -B docs/speed/analyze.py build/native.json now rattle --balanced --control aa --simultaneous 1
python3 -B docs/speed/analyze.py build/native.json now rattle --balanced --control aa --simultaneous 2 --json
```

In each of 10,000 resamples every competitor uses the same block indices
within a project. This keeps the common candidate times and order effects
paired. The block draws for different projects are independent. Take the largest absolute
change in any overall log ratio, then use the 95th percentile of these
maxima as the half-width for all the log ratios. Exponentiate both ends.
The family includes every measured alternative to the candidate except
the identical-command control. Its noise check remains separate. These
bands cover one report and metric. They cannot correct for picking a
candidate after looking at its timings.

Use 1 to draw individual forward/reverse blocks. Use 2 to keep adjacent
blocks together as a sensitivity check for short-term drift. A draw can
wrap from the last block to the first. Both require at least six draws
per project, so the second needs at least 24 rounds. The final column
gives the range of point estimates after omitting one project at a time.
The JSON `without` field identifies the omitted project. If the range
crosses one, the ranking depends on the project mix.

For a second calculation, use [verify_intervals.py](verify_intervals.py)
with NumPy (tested with 2.3.5). It reconstructs the timing array from
the raw rounds, generates the same block indices from uniform draws and
checks the overall estimates, percentile intervals, simultaneous bands,
omissions and control. It does not import the runner or analyzer.

```sh
report=docs/speed/evidence/pilot-native.json.gz
python3 -B docs/speed/analyze.py "$report" dense rusty --balanced --control control \
    --simultaneous 1 --json > build/pilot-analysis.json
python3 -B docs/speed/verify_intervals.py "$report" build/pilot-analysis.json
```

`wall_ns` starts just before process creation and ends when the CLI exits. It
includes launcher, file I/O, JIT work, checking, diagnostics and normal shutdown.
Caches in the OS can be warm. The Linux subreaper waits for remaining workers
before the next process starts. `tree_ns` includes that cleanup. Neither uses a
polling loop to detect completion. Output goes to regular temporary files and
is compared outside the timer.

CPU, page faults and involuntary context switches come from `wait4` including
reaped descendants. `max_rss_kib` is the largest individual high-water mark.
It does not measure total memory across workers. `cpu_ticks` records guest busy,
idle plus I/O wait, and stolen ticks in the order of `cpus` from `/proc/stat`.
`steal_ticks` sums Linux steal time over the allowed CPUs. Guest process CPU
accounting can overlap reported steal time on a VM. These counters measure
different things and must not be added. Cgroup v2 counters apply to the entire group and
include the extra cleanup time. Inspect them for noise. Do not subtract them
from wall times or discard slow runs.

`--noise` reports stolen ticks as a fraction of available CPU time during
the whole process tree, runs with throttling, total major faults, total
adopted children and median time from CLI exit to the last worker's exit.
The CPU gap compares total cgroup CPU usage with the sum of user and
system CPU time for the measured children and their workers. A gap of
5% means the cgroup reported 1.05 CPU seconds per second of measured
process CPU. `peak @ round` gives the largest such fraction and its
zero-based round number, excluding warmups. A large gap can flag
interference from other work in this guest. The two counters cover
slightly different intervals and can update at different times, so
even a negative difference is possible. Neither changes the estimate.

The host can schedule other work on virtual CPUs, even if the guest looks
idle. An identical-command control spanning the apparent improvement
warrants more measurements.

### Exploring the paired runs

Make an offline report with one `--run` per experiment. The five arguments
are the title, input file, candidate, baseline and the label that repeats
the baseline. Try the two pilot reports on this branch.

```sh
d=docs/speed/evidence
python3 -B docs/speed/view.py --out build/pilots.html \
    --run 'Native pilot' "$d/pilot-native.json.gz" current rusty control \
    --run 'V8 settings' "$d/v8-checkers.json.gz" goose tsrs-fast aa
```

Open the HTML file locally. Choose a comparison and a metric, then open a
project row to inspect the launch order and times of the two commands
in each round. The control stays fixed as you change opponents. All
estimates come from `analyze.py --balanced`. With only six rounds the
V8 example shows three points per project and no interval.

Each experiment is separate. When the reports are meant to cover the
same projects and settings, add `--same-inputs` to require that before
writing the page. The file embeds the results, input digests and command
lines, including local paths. It needs no server or network connection.

## Replaying a training profile

The native release build trains on TypeScript's own sources with one checker
and then with the normal checker count. Scheduling can change which workers
do the work. To compare two wtime builds with training held fixed, run
the following from the repository root.

```sh
KEEP_BLOCKS=1 WTIME_AOT="$FIRST" sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/first
BLOCK_COUNTS="$PWD/build/first/blocks" WTIME_AOT="$SECOND" \
    sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/second
cmp build/first/tsc.wasm build/second/tsc.wasm
sha256sum build/first/blocks build/{first,second}/{tsc.wasm,tsc-plain,tsc}
```

Use separate output directories. Both options require optimized native
builds. wtime checks the hash and instruction count in the saved file.
Changing the translator, the Wasm compiler or even the Wasm name section
can require new training. Never use the counts from a measured T3 project
to build a contender. To study variability from training itself, repeat
the first command in a fresh directory. Compare `tsc-plain` before comparing
the prepared executables. The latter include the library image and a
build identity that can differ between runs.

To see what changed across independent training runs of the **same**
module, save a second set of counts and compare the completed files.

```sh
KEEP_BLOCKS=1 WTIME_AOT="$FIRST" sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/repeat
cmp build/first/tsc.wasm build/repeat/tsc.wasm
python3 -B docs/speed/training.py build/first/tsc.wasm \
    build/first/blocks build/repeat/blocks --wtime ../wtime > training.json
```

The helper uses the same wtime decoder as `blocks.py`. With a matching
reader already built, use `--reader PATH` in place of `--wtime`. It
accepts gzip files ending in `.gz`. Use `--names-from MODULE` to label
the functions in a stripped build. As with the profiler, the module
must match byte for byte outside its name section.

Each comparison uses the first profile as its reference. The report
counts original Wasm instructions by function index, including any
functions called in only one run. `absolute_deltas` sums the absolute
changes across functions so opposing changes cannot cancel out. These
are training workloads. They do not predict how long the optimized
binary will take to check a different project.

## Shared memory across workers

For a separate memory profile, run the same command under the Linux sampler.
For example, set `CONFIG` to an existing project config and run these commands
from the repository root.

```sh
cc -O2 docs/speed/sample.c -o build/sample
build/sample --resident build/memory.tsv 25000 build/port/ts-goose \
    -p "$CONFIG" --noEmit --incremental false --composite false --pretty false
python3 -B docs/speed/resident.py build/memory.tsv
```

The sampler follows the launched process and its forks. Every 25 ms on
average it reads `/proc/PID/smaps_rollup` for each one. The kernel divides
the cost of shared pages among their mappings for proportional set size
(PSS). Summing RSS would count each mapping at full size. The report
includes both sums **at the highest observed PSS**. The components can
differ from the total by a few KiB due to rounding.

The sweeps are sequential. A short-lived worker can escape a sweep,
and memory can change between reads. The report counts incomplete sweeps
and excludes them from the maximum. Check sweep duration and sample count,
especially for short commands. As a sensitivity check,
`highest_interior_pss` keeps only complete sweeps with the same set of
process IDs in the preceding and following complete sweeps. An incomplete
sweep on either side also disqualifies a sample. This can miss short
peaks but limits the effect of worker turnover on PSS. A null result
means no sweep qualified. The sampler follows `fork` events, counts
threads sharing an address space once, and does not follow `vfork`.
Use an ordinary run for timing.

For a second view of shared storage on Linux, run a fork-enabled native
build under `lanes.py`. Use a new log path for each run.

```sh
python3 -B docs/speed/lanes.py build/lanes.json build/port/ts-goose \
    -p "$CONFIG" --noEmit --incremental false --composite false --pretty false
```

In wtime `58a4d382` the parent keeps an open memory file named `l`
for the workers' shared allocations. The sampler follows that descriptor
in the launched process and records pairs of elapsed nanoseconds and
allocated bytes every 10 ms by default. It counts allocated blocks once,
even when workers map the same pages. It also sees blocks still in the
file after a worker exits. The file's logical size includes unused space.
Keep this measure separate from PSS and from private allocations.

An empty sample list and a null peak mean the sampler missed the file or
the program did not open one. Check the sample count before comparing
peaks. This command preserves the program's output and exit status.
Use it separately from timing.

## Locating hot code

Build separate copies with function names. The native build also emits a
`tsc-plain.map`. Keep that map, binary and Wasm module together.

```sh
PROFILE=1 sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/named
python3 -B docs/speed/hotspots.py ../t3code build/named \
    --project packages/contracts --reference "$TSC" --out build/native-contracts --runs 5

PROFILE=1 V8=1 sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/named-v8
"$NODE" tools/port/v8.mjs --prepare build/named-v8/tsc.wasm build/named-v8/library.wasm
python3 -B docs/speed/hotspots.py ../t3code build/named-v8 --node "$NODE" --single \
    --project packages/contracts --reference "$TSC" --out build/v8-contracts --prepared
```

The default native profile uses the library snapshot. Keep `tsc-plain` as
well. Before sampling, the profiler compares the entry points, virtual
addresses and SHA-256 digests of the executable load segments in the two
x86-64 ELF files. It also checks that all addresses in the map fall
inside executable code. A different build's map can still have plausible
addresses, so keep the map emitted by that exact compilation. The report
includes the map and executable hashes. Use `--plain` to sample
the native executable without the snapshot.

On V8, `--prepared` selects `library.wasm`
and omitting it selects `tsc.wasm`. For timing, build without `PROFILE=1`
and pass the desired module path explicitly. See [running in V8](../../tools/port/README.md#running-in-v8).

To sample the same stripped module used for timing, give `hotspots.py` or
`blocks.py` a second file with `--names-from`. The tool removes the Wasm
`name` section from that copy and compares every other byte before using
the function numbers. Both file digests go into the report. Build any
prepared library **once**. Preparing another copy can change the cache
identity in its data. For example, with Binaryen 134 and a named input
from the previous commands, use the following.

```sh
mkdir build/release-v8
input=build/named-v8/library.wasm
BINARYEN_CORES=1 PROFILE=0 "$NODE" tools/port/optimize.mjs "$input" build/release-v8/library.wasm
BINARYEN_CORES=1 PROFILE=1 "$NODE" tools/port/optimize.mjs "$input" build/release-v8/named.wasm
python3 -B docs/speed/hotspots.py ../t3code build/release-v8 --node "$NODE" --single \
    --project packages/contracts --reference "$TSC" --out build/v8-release-contracts \
    --prepared --names-from build/release-v8/named.wasm
```

For the bounded wasm32 build, use `STACK_RESERVE=256M WORD_RESERVE=2G`
when building the named input and pass `--wasm32` before `"$input"` on
**both** optimizer commands. For native PC sampling, a matching
`tsc-plain.map` from the exact AOT build is still required.

Use `--reference "$TSC"` to check the profile against TypeScript 7.1.2.
This is necessary on projects with diagnostics, including Server. It compares
file lists using separate `--listFilesOnly` commands, records the order of
each list and rechecks the input hashes and reference order afterwards.
Every profiled run must match the exit code and both output streams of a full
reference check. Without the option, the profiler only checks for a silent
successful exit. Use a fresh output directory.
Keep profiled results out of speed comparisons. The default sampling interval
is 1 ms. Use `--interval-us 500` to check a result at twice the sampling rate.

- On Linux x86-64, a small C sampler follows the launched binary and its
  forks via ptrace. It interrupts each process at jittered intervals around
  1 ms. The raw TSV retains each sampled instruction address, elapsed time,
  on-CPU nanoseconds since the preceding sample and syscall data. Samples
  are weighted by those CPU deltas. Intervals without a PC remain in the
  denominator. Stops can interrupt system calls and change scheduling.
  Each run's `timeline` gives the first and last observed stop and ten largest
  CPU weights for each process. Use these to tell parser and checker workers
  apart. Their lifetimes can overlap, and stops only approximate phase boundaries.
  This method is useful where hardware performance counters are unavailable.
- The function map lists starts. Shared labels, unlisted host helpers and
  inlined callees limit attribution. Inspect addresses and instructions
  before blaming a specific function. A syscall sample includes the CPU time
  leading up to that stop. Use an untraced A/B comparison for any proposed fix.
- On V8, `--cpu-prof` captures the launcher and the worker. The report counts
  samples at the top frame (`self`) and anywhere on the stack (`inclusive`)
  in the Wasm worker, including JS and engine frames. Recursive calls count
  once per sample. Inclusive counts overlap across functions. V8 does not
  sample background compiler threads. `TS_GOOSE_TRACE` records worker-side
  durations for reading, building the module, creating the instance and running
  the entry point. Lazy compilation and tiering overlap execution. For the entry
  point, subtract worker CPU from process CPU to estimate work on other threads,
  including background compilation and profiling. Both CPU fields have user
  and system time in microseconds. Older Node versions can omit worker CPU.
  `regionBytesAtExit` gives final cursor offsets. Compare with
  `regionCapacityBytes` for space left in each array. These numbers differ
  from peak usage, RSS and virtual memory reservation. A trap in the entry
  point also leaves a trace, with a null exit code.

To count transitions to JavaScript, run a separate check with a fresh trace path.
The extra wrappers perturb the timings, so keep them out of profiles and benchmarks.

```sh
TS_GOOSE_TRACE="$PWD/build/calls.json" TS_GOOSE_COUNT_IMPORTS=1 \
  "$NODE" tools/port/v8.mjs build/v8/tsc.wasm --singleThreaded --noEmit -p PATH_TO_CONFIG
```

## Tracking V8 compilation

The worker's CPU profile cannot show the optimizer running on other threads.
To check how much of a module V8 compiled, use a separate run. This mode also
accepts stripped modules, in which case functions have numeric indices.

```sh
python3 -B docs/speed/hotspots.py ../t3code build/v8 --node "$NODE" \
    --compilations --project packages/contracts --single --reference "$TSC" \
    --runs 3 --out build/contracts-compiled
```

The tool reads the output of Node 26's `--trace-wasm-compilation-times`.
It removes complete compilation records before checking the remaining bytes
against the expected diagnostics. Each `compilations.log` retains both.
`body_bytes` counts the input Wasm function bodies once per distinct function.
`tiers` counts events, distinct functions and generated machine code bytes
separately for the baseline compiler (Liftoff) and optimizer (TurboFan).
`wasm_to_js` counts the extra wrappers that call JavaScript from Wasm.
Recompiling a function adds to the generated bytes. The `self` table groups
those bytes by tier and name. Neither total is the amount of live code.
The times in the log can overlap each other and execution. Do not add them
to estimate startup time or use these traces to rank commands.

## Finding large allocations

Build a separate V8 module to see where the compiler requests storage in
`MEM`, its main array of 32-bit words. Use the plain module. It initializes
the library on each run so that the counters and the host start together.

```sh
V8=1 ALLOC_PROFILE=1 sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/alloc
python3 -B docs/speed/hotspots.py ../t3code build/alloc --node "$NODE" \
    --project apps/server --reference "$TSC" --single --allocations \
    --runs 3 --seed 41 --out build/server-words
```

`summary.json` reports the number of requests and words, including successful
in-place extensions and requests served from recycled blocks. This measures
allocation traffic. It excludes other arrays, reserved slack and host
allocations. Use the region trace for storage at exit and the benchmark
for process peak RSS.

The observer places one mark every 8,192 words (32 KiB). Each run starts
at a different random offset. The guest calls the host once per request
crossing a mark and gives the number of marks crossed. The host checks
the total against the word counter. Every allocation of at least 8,192
words is observed, so the sum of those requests (`large_words`) is exact.
Shares of marks by caller are estimates. Check how much they vary with
the offset, especially for regularly spaced allocations.

`self` charges the marks to the innermost Wasm function visible outside
the allocator. `inclusive` counts all visible callers once per stack.
Each run also gives the 20 most frequent allocation paths in
`allocations.top_paths`. These group by two frames, innermost first,
skipping the allocator and the three generic slice helpers. Look there
to see which operations allocate large slices. Divide `marks` by 32 for
estimated MiB and `large_words` by 262,144 for the MiB from large requests.
The host keeps up to 20 frames including the observer. Each `trace.json`
has the frame strings and an array of sites indexed by stack, starting
with the innermost frame. This build requires a trace and cannot be used
for timings. Use a normal build to test any change it suggests.

## Counting work separately

Use the checkout of wtime matching the `wtime-aot` on PATH. With the named
native module above, run a separate build that counts executed blocks.

```sh
python3 -B docs/speed/blocks.py ../t3code build/named --wtime ../wtime \
    --reference "$TSC" --project packages/contracts --single --verify --out build/work \
    --callers call_Node_to_bool --callers wt_word_cas
```

The reader is a small Goose program. It uses wtime's decoder, module hash
check and control-flow graph to match the counters to the original functions.
The output keeps each project's raw `WTCOUNT1` file and a JSON summary.
The same input and diagnostic checks apply. The candidate listing itself
increments counters, so the tool resets them before each counted run.
Use `--limit SECONDS` for slow instrumented runs. The directory form
above reads `tsc.wasm` without the library snapshot and includes initialization.
To count the work after preparation, pass the exact prepared Wasm file instead.
This still uses wtime's x64 counting backend, even for an optimized module
built for V8. It measures the Wasm the checker executes with this host.
It cannot measure V8 compilation, machine instructions or time in JS imports.
Never feed these counts back to an
optimized build that will be benchmarked on the same projects.
`--verify` repeats a single-checker run from zero and requires every raw
counter to match. Multiple processes can schedule a different amount of
work on different runs.

Run this again with another build and output directory, then compare the
verified counts. `workdiff.py` checks the project, inputs, reference executable,
exit status, diagnostics, both file orders and flags. It adds counts for
duplicate function names. Changes in
inlining or names can move work between rows. Check the total too.

```sh
python3 -B docs/speed/workdiff.py build/work/packages/contracts/summary.json \
    build/work-after/packages/contracts/summary.json --metric instructions
python3 -B docs/speed/workdiff.py build/work/packages/contracts/summary.json \
    build/work-after/packages/contracts/summary.json --metric opcodes
```

- `entries` and `visits` count function entries and basic block visits.
  `instructions` weights the decoded Wasm spans, including control
  instructions, by the number of visits. `memory` counts scalar loads and
  stores in those spans. These are estimates of work before wtime optimization.
- `opcodes` groups the same counts by wtime's hexadecimal opcode. For
  example, `0x20` is `local.get`, `0xa7` is `i32.wrap_i64` and `0xfc0a`
  is `memory.copy`. A bulk operation counts once regardless of length.
  The reader checks the breakdown against the totals by body, the scalar
  memory operations and the direct calls. Compare the total when
  inlining changes how often each function appears.
- `direct_calls` counts call sites executed in instrumented bodies, including
  calls to imports. `callers` breaks that number down by calling function.
  Use `--callers NAME` to print the top ten. The JSON retains all callers.
- `coverage.gaps` lists defined functions with more direct calls than
  counted entries. `coverage.entry_deficit` sums those shortfalls. Imports
  have no Wasm bodies. Exports and indirect calls can add entries without
  direct calls. A clean report cannot detect a missing caller and callee
  together. Also check for traps, calls that never return and 32-bit
  counter wrap on unusually large jobs.
- wtime at `58a4d382` instruments only the register generator. The
  [x64 counter fix](https://github.com/mewhhaha/wtime/pull/146) in `47afe324` adds
  coverage in the stack generator for functions with a control-flow graph.
  `workdiff.py` rejects known gaps unless you pass `--allow-incomplete` to
  investigate. Profiles made with an older reader lack the coverage field
  and produce a warning. Rebuild the reader to check saved training counts.
- Neither counts nor samples predict a wall-time saving. Measure changes
  using uninstrumented builds with `compare.py`.

## Verification

Run the harness tests with `python3 -B -m unittest discover -s docs/speed`
and the V8 tests with `"$NODE" --test tools/port/*.test.mjs`.
After preparing the [conformance corpus](../../AGENTS.md#conformance-runs),
check the same V8 mode used for the timings. Leave out `--single` to check the
default mode.

```sh
python3 -B tools/conform.py run --node "$NODE" --v8 build/v8/tsc.wasm --single \
    --jobs 3 --report build/v8-conformance.jsonl
```
