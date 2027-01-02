# Profiling full TypeScript checks

## README measurements

The [graphs](../../README.md#speed) show elapsed time for one full
check, including startup. Bars give the median of six launches after
a warmup. Lines span the middle 50% of launch times.

[One GitHub runner](https://github.com/mewhhaha/goose-ts/actions/runs/53323523150)
measured both tracks on T3 Code `cd41c4a`. The [chart commands](reproduce.md#readme-charts)
use ts-goose `c7a0c3b`, goose-to-wasm `b7933328`, wtime `bc65bc9e`,
Node 26.15.1 and Binaryen 134. The native comparison uses the Rust
branch of ts-rattle at `8b3c354`, with its prepared library and
`--fast --checkers 4`. Rattle has no V8 target. On V8, ts-goose uses
up to four workers and both tsc-rs builds use `--singleThreaded`.

The [native report](evidence/readme-native.json.gz) has 252 launches
and the [V8 report](evidence/readme-v8.json.gz) has 210, including
warmups. Each shuffled round is followed by its reverse. The table
uses [paired ratios](#inputs-and-comparison) and gives each project
equal weight. A value below 1 means the first command took less time.
The control repeats one command under two labels. Three pairs per
project give too little evidence to distinguish small differences.

| Comparison | Wall time | Through worker exit | CPU time |
|---|---:|---:|---:|
| Native ts-goose / ts-rattle (Rust) | 0.793 | 0.802 | 0.799 |
| Same ts-rattle command twice | 0.998 | 0.998 | 0.995 |
| Native ts-goose / tsc-rs | 0.884 | 0.897 | 0.869 |
| Native ts-goose / tsrs | 0.447 | 0.455 | 0.465 |
| Native ts-goose / TypeScript 7.1.2 | 0.120 | 0.122 | 0.129 |
| V8 ts-goose / tsrs | 0.480 | 0.480 | 1.016 |
| Same tsrs command twice | 1.004 | 1.004 | 1.006 |
| V8 ts-goose / tsc-rs speed | 0.607 | 0.607 | 1.082 |
| V8 ts-goose / tsc-rs size | 0.529 | 0.529 | 1.239 |

The native median speedups against Rust ts-rattle ranged from 1.18×
on Contracts to 1.35× on Client Runtime. None reached 2×. Against
the V8 speed build of tsc-rs the range was 1.43× to 1.84×. These
figures use the medians before rounding for display.

The reports passed `--same-inputs`. Every command matched TypeScript
7.1.2 on file order, diagnostics and exit code. The timed native
executable and V8 module also matched all 14,230 conformance cases
and all 40 regression checks. V8 conformance used batches of 1,024
with fresh instances. The [worker tests](../../tools/port/check_workers.py)
start the CLI separately to exercise parallel parsing and checking.

### Before and after

Two separate runs alternated builds on the same six projects. The
numbers here only compare tools within each run.

- [Native](evidence/native-workers.json.gz) took 0.997 times as long
  as `51ea88a`. The same command run twice gave 0.988. Moving to wtime
  `4333ad01` saved 0.5% on the candidate, so the build keeps its
  existing pin. The [Server trace](https://github.com/mewhhaha/goose-ts/actions/runs/53324141832)
  found only the file with a real error in 40 consecutive checks.
- [V8](evidence/v8-workers.json.gz) used the exact modules from both
  sets of charts. Against the previous single-threaded command,
  parallel checking used 37.5% less elapsed time and 30.8% more CPU
  time across the six projects. On Server the median went from 6.72 s
  to 3.51 s. Median peak resident memory rose from 1.29 to 3.95 GiB.
  Shared pages mapped into several workers can count more than once.
  A separate trial of `Buffer.copy` saved 0.6% overall and slowed Web
  and Server slightly, so the launcher keeps the original copy method.

To inspect the individual rounds and controls, run

```sh
d=docs/speed/evidence
python3 -B docs/speed/view.py --same-inputs \
    --run Native "$d/readme-native.json.gz" goose rusty aa \
    --run V8 "$d/readme-v8.json.gz" goose tsrs aa --out comparison.html
```

## Pilot results

These are exploratory runs. Lower ratios mean less elapsed time.
The native comparator here is the **Rust branch** used in the previous
README. The current Rattle implementation is a separate build.

| Comparison | Projects | Rounds | Paired time ratio | 95% resampling interval |
|---|---:|---:|---:|---:|
| Original native ts-goose / Rust ts-rattle, fast with 4 checkers | 6 | 12 | 0.947 | 0.910–1.006 |
| That ts-rattle command / itself | 6 | 12 | 0.991 | 0.968–1.040 |
| Prepared wasm32 ts-goose, one checker / tsrs Wasm fast | 2 | 6 | 0.888 | insufficient rounds |

The native interval includes a tie. The V8 pilot covers only Contracts and
Shared. It used the prepared library, the local word-update path and Binaryen
134 with memory64 lowering and `-O3`. Both pilots used one warmup, seed
249237, fresh processes and exact diagnostics. The native pilot checked file
membership with `--listFilesOnly`. The V8 pilot used `--listFiles`.
The harness now checks resolved settings on all tools that support it
and records file order too. Run the following from the repository root
to audit the raw times, order and worker cleanup.

```sh
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-native.json.gz current rusty --noise
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-native.json.gz control rusty
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-native.json.gz current rusty --balanced
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-native.json.gz dense rusty --balanced --control control
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-v8.json.gz wasm32 tsrs --balanced
```

Combining the two orders before taking the median gives 0.928
(0.864–1.002) on native. The identical-command check below motivates using
this estimate for fresh runs. Do not select an estimator by which tool wins.

The same exploratory session included a build with dense callback tags.
Its balanced ratio was 0.925 (0.839–0.978) against fast Rust ts-rattle,
0.942 (0.889–1.023) against tsc-rs and 0.971 (0.909–1.039) against
the original. Thus the pilot does not establish a lead over the field
or isolate the effect of this compiler change.

For the same dense build, I computed approximate simultaneous 95% bands
for all seven comparisons. Even against the Rust branch, the band
includes a tie (0.837–1.023). Omitting one project at a time leaves the
point estimate between 0.910 and 0.940. I independently checked every
bound and omission using the raw observations in arrays indexed by
project, round and command, drawing the same 10,000 resamples. The
common factor for the bands was 1.105501. With only six blocks this
is a sensitivity check.

```sh
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-native.json.gz dense rusty --balanced --control control --simultaneous 1
```

## What changed

- Dense function tags give the Wasm switch a shorter path. On Server,
  dispatch to a node predicate still ran 15,166,993 times. The corresponding
  block visits fell from 176,872,211 to 112,701,089. Total counted Wasm
  instructions fell 0.43%. I repeated the single-checker counts for the
  changed build on all six projects and compared the raw files byte for byte.
- One V8 worker owns its memory. It can update a word locally instead of
  invoking JavaScript for compare-and-swap. Native builds keep atomic operations.
- The previous memory layout overflowed on Server with default checker settings.
  At exit the working module used 2,880,495,088 bytes in its word array,
  19.1 MiB beyond the old usable capacity. The memory64 layout with 512 MiB
  strides and a 10 GiB word reservation reproduced the reference error in
  checked and release builds. The 2 GiB wasm32 variant needs the explicit
  single-checker mode on this project. A failed check is never a timing.

### Isolating the Server overflow

The [capacity evidence](evidence/regions.json.gz) uses a single translation
of ts-goose `00a312a` and the compiler from goose-to-wasm PR 123. For each
pair I changed only the reservation flags. Both release runs used the
original Node launcher from `00a312a`. Both checked runs used the launcher
from `4eb6871` with tracing enabled to capture the region cursors even
when the module trapped.

| Reservation | Word region used / usable, bytes | Checked | Release |
|---|---:|---|---|
| `--wasm-stack-reserve 2728M` | 2,860,343,436 / 2,860,449,792 | overflow, exit 70 | overflow, exit 70 |
| `--wasm-stack-reserve 512M --wasm-word-reserve 10G` | 2,880,495,088 / 10,737,352,704 | matched tsc | matched tsc |

Both successful checks exited 2 with exactly 1,741 bytes on stdout and
empty stderr. This isolates the capacity fix from the new launcher,
prepared image, callback dispatch and single-checker experiments.
The same evidence file includes a separate comparison of prepared
single-checker modules with three initial answer table sizes.

I also [checked the wasm32 limit](evidence/server-capacity.json.gz) with
the prepared, optimized release modules. At 256 MiB per ordinary region
and 2 GiB for words, the default checker count overflowed. The process
exited 70 with a null Wasm return code. Its word cursor had reached
2,147,031,584 of 2,147,418,112 usable bytes. With an experimental
128 MiB / 3 GiB split the default and single-checker runs matched the
reference. Their final word offsets were 2,888,996,464 and 1,568,154,808
bytes. These are final positions in the arrays. Keep them separate from
peak RAM. The smaller ordinary regions need a newer compiler and can
limit other programs. The regular V8 build retains memory64.

While testing the layout I found a separate correctness issue, fixed
in [goose-to-wasm PR 128](https://github.com/mewhhaha/goose-to-wasm/pull/128).
With 192 MiB of static data and a 257 MiB stride, alignment advanced
the first region's base to 258 MiB while the next region still began
at 514 MiB. A store of 11 in a byte array overwrote 77 in an unrelated
word view. Node and both Wasmtime hosts reproduced this with equal
strides and with a separate 512 MiB word stride. The test passed with
the correction. Both existing ts-goose layouts produced byte-identical
modules before and after the fix. The 128 MiB / 3 GiB experiment uses
the smaller minimum ordinary stride from that same PR.

## Inputs and comparison

All six projects come from [T3 Code at cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c).
I installed the frozen lockfile with pnpm 11.10.0 and disabled install scripts.
The [harness](profile.md) copies the project configs next to the originals,
removes Effect and passes `--noEmit --incremental false --composite false --pretty false`.
All six resolved configs have `skipLibCheck` on. No timed run reused a project
cache. Compiler builds may prepare the standard library. The V8 results
include launching Node and compiling and running the module in a fresh process.

| Project | Config roots | All files | TypeScript 7.1.2 |
|---|---:|---:|---|
| Contracts | 104 | 429 | clean |
| Shared | 178 | 781 | clean |
| Client Runtime | 317 | 1,398 | clean |
| Mobile | 952 | 3,893 | clean |
| Web | 1,392 | 5,396 | clean |
| Server | 1,384 | 3,107 | TS2322, exit 2, 1,741 bytes |

A tool must reproduce the real diagnostics including the exit status and
both byte streams. It must also fail the deliberate semantic error in a
separate test project. Bun 1.5.0 reported the right TS2322 with exit 1 and
extra timing output. It does not enter the matched results. I checked the
116 library declarations against the 7.1.2 originals. The same diagnostics
and file list on these projects do not imply that two versions of
TypeScript agree on all programs.

The tsc-rs **Wasm** builds use a different representation of those
declarations. I rebuilt the
[library pack](https://github.com/pingdotgg/ts-rust/blob/ab2e8c364a99f12d7638e897326073517b073402/crates/ts_goport/parts/goport_util/build.rs#L77-L181)
from matching source files. The 89,091-byte sequence occurs exactly once
in each module, at file offset 5,798,222 in the speed build and 2,178,142
in the size build. I decoded the 116 entries and independently reproduced
every byte by replacing 9,912 comments with whitespace. The byte lengths,
UTF-16 lengths and line counts match. The comments include 464 containing
`@deprecated`. Do not assume identical documentation or language-service
behavior from the matching type-check results.

The [library audit](evidence/tsc-rs-libraries.json.gz) has the per-file
hashes before and after unpacking, the module hashes, the pack hash and
the five small files used for the check. To repeat it, put the files from
`audit_files` in a new `audit/check/` directory next to a checkout of
`ts-rust` at the revision below. The expected layout has `audit/` and
`ts-rust/` as siblings. Put each module at
`audit/tsrust-wasm/{speed,small}/ts_rust.wasm`. In `audit/check/`, set
`TSC` to the absolute path of the TypeScript 7.1.2 native compiler with
its declarations beside it and run `bash verify-pack.sh`. Compare the
resulting `pack.json.gz` with the audit, excluding `audit_files` and
`toolchain`.

The guest reports an Intel Xeon Platinum 8573C, Linux 6.18.64 on KVM, a 16 GiB
memory limit and a four-CPU quota. Runs used logical CPUs 0, 1, 2 and 4
and `GOMAXPROCS=4`. Other build jobs were stopped for the timed comparisons.
Each block contains a random order of commands and the reverse order.
I used CLI wall time as the primary metric and `analyze.py --balanced` for
paired comparisons. Each project's estimate is the median on the log scale
after averaging the two log ratios in each block. Overall results give the
six projects equal weight using the geometric mean. The README shows
individual command medians and quartiles after one warmup, with six
measured rounds per project. These descriptive charts used a shorter
run than the following design for testing a lead.

### Criteria for claiming a lead

The [extended comparison](reproduce.md#extended-comparison) calls for
two warmups followed by 24 measured rounds. I stopped after the chart
comparison, without running the extended field or Zod. The separate
24-round checker experiments below compare variants of ts-goose.
Where available, 95% intervals describe repeatability on these projects
and this machine. Per-project intervals use binomial ranks. For the mean,
resample blocks independently within each project 10,000 times.

The planned seeds are 581039 for native and 273161 for V8. Check the
reports against each other with `--same-inputs`. Select one Goose command
per track before these runs and keep it for every project. Include an
identical competitor command under a second label. Report a lead on this
suite only if the upper interval bound for the mean is below one against
each competing tool. If the identical-command interval misses one, or the
control's point estimate moves as much as the apparent lead, treat close
comparisons as unresolved and repeat on the other CPU set. Report
individual projects too. A lead on the mean can hide losses, and the
individual intervals do not give simultaneous coverage.

As additional checks, use `--simultaneous 1` for the overall comparisons
together and `--simultaneous 2` to resample two adjacent blocks at a time.
Report when a lead depends on looking at one comparison in isolation,
on serial dependence or on including a particular project. These checks
keep the primary estimator and the project weights fixed.

For the last screen, compare the corrected build with two versions
of the checker. One replaces sparse leaf tables with short linked lists.
The other adds the context memo, a larger initial answer table and
an odd stride between groups of four probes. Use fresh release builds
with the same training commands on native, and prepared, optimized
wasm32 with one checker on V8. The native screen covers the six
projects. The V8 screen covers Contracts, Mobile and Server to include
both small and large heaps. Check memory as well as time. Prefer the
simpler implementation if the apparent saving is within the variation
between identical commands. Keep all screening rounds out of the final
comparison.

I reserved the source of Zod 4.6.5 for a separate check after selection
(seed 5211). Use the package from the frozen T3 install, with
`src/index.ts` as the sole root, `target: ES2024`, `module: NodeNext`,
`strict: true`, `types: []` and `skipLibCheck: false`. Keep it out of the
six-project mean. It exercises library checking with a different config.
Zod itself is a T3 dependency.

I chose this method before the final comparison because in an earlier
12-round trial the same command under two labels appeared 7.1% apart on
Server. Its six paired blocks are too few to distinguish a small change
from host noise. Keep the timings from that trial separate. For sensitivity,
remove `--balanced` to take the median across the original 24 log ratios, or
add `--metric tree` to include reaping workers that outlive the CLI.

I also ran a calibration, four repeats in permuted order. Each worker
performed 320 million dependent 64-bit multiply-adds from the same
seed and I checked the final value. With four concurrent workers pinned
to 0, 1, 2 and 4, median elapsed times were 836, 825, 755 and 425 ms.
On 0, 1, 2 and 3 they were 830, 831, 848 and 839 ms. For the latter group
the guest charged about 832 ms of task CPU per worker but also reported
432 ms of steal per logical CPU during the same interval. Treat steal as
a sign of contention. Subtracting it from wall time, or summing it with
task CPU time, gives a misleading estimate of performance.

I [repeated the calibration](evidence/cpu-calibration.json.gz) eight
times before the V8 checker settings trial. The corresponding medians
were 867, 918, 800 and 809 ms, and 835, 841, 832 and 831 ms. The large
advantage of logical CPU 4 in the first test did not persist. The
variation over time is why the timing experiments interleave commands.

I also checked CPU usage inside the guest. The table compares cgroup
CPU time with the sum of user and system time returned by `wait4` for
the commands and any adopted workers. It covers the measured rounds
only. The first percentage uses the totals. A much larger gap in a
single run can indicate interference. The accounting windows and
counter updates can differ too. I kept all runs and used the original
wall times throughout.

| Experiment | Launches | CPU gap | Largest individual gap | Project, label and round starting at zero |
|---|---:|---:|---:|---|
| Native pilot | 648 | 0.35% | 18.24% | Contracts, rusty, 10 |
| Native layouts | 792 | 0.38% | 19.41% | Client Runtime, wide, 3 |
| V8 checker settings | 120 | 1.09% | 13.17% | Contracts, tsrs-fast, 3 |
| V8 startup and Binaryen | 360 | 0.36% | 5.45% | Contracts, parallel, 0 |

For example, the Client Runtime launch accounted for 3,904,579 of
4,662,371 microseconds of group CPU time. Inspect that run with
`python3 -B docs/speed/analyze.py docs/speed/evidence/native-layouts.json.gz wide map --balanced --noise`.

## Build inputs

| Component | Input |
|---|---|
| Original ts-goose | `00a312a5a87ca114bf873140441c447a159ef283` |
| goose-to-wasm before the fix | `1fe852d4086bb53baea5d23bbefdb7d498078a5a` |
| goose-to-wasm with the extra word reserve | [PR 123](https://github.com/mewhhaha/goose-to-wasm/pull/123), merged as `d3e026e15f2d7a3c5148bbbe1359da486430d04b` |
| goose-to-wasm after the bootstrap updates | `773efac8cec90a5918d8075d1c3ff0b79ed0e096` |
| goose-to-wasm after the native line reader update | `471132699ef385745e6ddedfc88c4f72a2d6f1da` |
| goose-to-wasm after the file watcher test fix | `ad1e5a32f08e7df7f0f6bd29e8633ab9f014f90a` |
| wtime before the fix | `a922774326c8887908fd5cc28c7e7c88b0ef06fc` |
| wtime with corrected function maps | [PR 141](https://github.com/mewhhaha/wtime/pull/141), merged as `22972083b421f5ad67f64ed8a11c2a43d499eca6` |
| wtime after the x64 live range and atomic updates | `58a4d382990c6486fa8242afb79b741492a60a5a` |
| wtime after the paired benchmark update | `b4aae3c8cf0c6efe0cddacdef39f890dc6937c37` |
| wtime after the x64 sum and counter fixes | `47afe32494665893ec676c0fc2d19ba48904875c` |
| TypeScript sources | `715a8bf8d11b6ffac48be74167ea8caefa09e7a7`, tag v7.1.2 |
| TypeScript test inputs | `c3bd12d888b86f676718b16e64d7d2abcb423514` |
| ts-rattle, main | `7816fdbcce30d89ebb68157f62fccedd50874434`, Rattle `3237c1496bb7566637d2bacf51c67d8c984d4e56` |
| ts-rattle, rusty-rattle | `8b3c3541572c84c2cc52c5ad210a009c75c7e3d9`, rustc 1.95.0 |
| tsc-rs | 0.9.1 native, Wasm built from `ab2e8c364a99f12d7638e897326073517b073402` |
| tsrs | 7.1.0 native and `@tsrs/wasm` |
| Node | 26.15.1 with V8 14.6.202.34-node.59 |
| Other tools | Go 1.27.5, GCC 14.2.0, Python 3.12.14, Binaryen 134 |

The two PR builds (`aeb8e3e2` and `c03fc2ac`) have the same Git trees as
their respective merges. The original pilot timings used the earlier
toolchain. The corrected native profiles use the new function maps.

I repeated the verified GCC bootstrap with `773efac8`. It reached the
same fixed point as `d3e026e1`. Both release builds of `goosew` had
SHA-256 `3f5d2e3942c11c7c9de26a9b9915da6437d92c14a106102091e3fc194e48cb7b`.
The development compiler used earlier had the same generated C but a
different executable hash. Building wtime `58a4d382` with the release
compiler changed exactly 32 bytes in each of the two Wasm modules and
the two native executables. I recomputed both values using wtime's
`scripts/build.py`. They match the embedded `aot.id`, which includes
the compiler's executable hash. The launcher was identical.

With goose-to-wasm `47113269`, the first and second generated C files
differed in four copies of the native line reader. The second and third
generations matched. I checked the compiler's 68 source, runtime and
standard library digests against the Git tree and used the installed
compiler to emit the C again. Its SHA-256 was
`5b83275f87be624b981599d2d5b6eeac5fe7183910109ced2edd1e77e228b497`
in all three matching files. The verified GCC build of `goosew` had
SHA-256 `085fcfccd0177c57c3498d08e32c0ad15ccdf13d49e34268b2d87263e628c4fb`.
I rebuilt wtime and recomputed `aot.id` for both compilers. Replacing
the old 32-byte identifier with the new one reproduced both the Wasm
and ELF files of wtime-aot and its host byte for byte. The wrapper was
unchanged. The release workflow uses the bootstrap script's default
C compiler. Compare the module hashes separately from the hashes
of the tools used to build them.

I regenerated four modules with that compiler, from the original and
corrected native translations and the two V8 layouts. All four hashes
matched the earlier modules. I replayed the `before` and `trained`
[block counts](evidence/training) and got both unprepared native
executables back byte for byte. I checked the executable segments
and entry points against each prepared image. The [build record](evidence/tool-replay.json)
also includes the compiler inputs, wtime identifier offsets, function
maps and the exact positions of the clock values in the prepared Wasm
images. Both V8 layouts matched their earlier preparations when masking
only the clock values, including after Binaryen optimization.

I also changed the release used to **build** wtime from v0.18.52 to
v0.18.59. Both builds used wtime source at `58a4d382` and goosew at
`47113269`. I checked the [artifacts at each step](evidence/bootstrap.json).
The intermediate `wtime-aot.elf` changed. The wrapper and the executable
it selects, `wtime-aot.host.elf`, were identical. With the same modules
and saved training data, both native checker executables and both
function maps matched before library preparation.

The wtime update to `b4aae3c8` touched three files in the benchmark
suite and documentation. I rebuilt that revision with v0.18.59. All
five artifacts matched the earlier v0.18.59 build byte for byte. The two
checker executables and maps also matched when I replayed the counts.

I also rebuilt the original V8 module with `47113269`, using the
original translation and a 2,728 MiB stack reserve. Its SHA-256 was
`5bc01cf402f82514906e01d21cfdf3773ae506c00d5e56f2451a4898f380b96f`.
The original module, the rebuild and the module that reproduced the
overflow matched byte for byte. The baseline uses the launcher from
`00a312a5` and the explicit single-checker option.

The [file watcher fix](https://github.com/mewhhaha/goose-to-wasm/pull/129)
at `ad1e5a32` changed just one test. I compared the Git trees of the
PR and its merge, and checked that the bootstrapped compiler was
byte-identical to the one at `47113269`. I used it to rebuild wtime
after [the x64 sum fix](https://github.com/mewhhaha/wtime/pull/147)
and [the counter fix](https://github.com/mewhhaha/wtime/pull/146)
merged. The release pins these sources at `ad1e5a32` and `47afe324`.

The native Goose build uses the repository's `tools/port/build.sh`, including
the x86-64-v3 target, huge pages, unchecked release mode and a profile
from TypeScript's own source tree. No T3 project is in that training set.
The [Rust branch of ts-rattle](https://github.com/pingdotgg/ts-rattle/tree/8b3c3541572c84c2cc52c5ad210a009c75c7e3d9)
is the one named in the original ts-goose charts. I trained this build
on the same TypeScript files, in default, single-checker and fast
four-checker modes, and prepared its standard library. An explicit
`--fast --checkers 4` matters on this VM. With at most four CPUs, the
[Rattle scheduler](https://github.com/pingdotgg/ts-rattle/blob/7816fdbcce30d89ebb68157f62fccedd50874434/crates/goport_core/src/program.rt#L2830-L2849)
can use its shared store on eligible projects with that setting. With
`--fast` alone it falls back to default checking here. Both branches
use that rule. The Rattle repository
provides no V8 build. V8 comparisons use the competing Wasm CLIs from
tsrs and tsc-rs. The tsc-rs builds use `scripts/wasm/build.sh` with its defaults
and with `WASM_PROFILE=release WASM_OPT=-O3`. Its Wasm CLI rejects `--fast`.

### Building current ts-rattle

The [build record](evidence/rattle-builds.json) identifies the two different
executables that both report `Version 7.2.0-dev.20261208.1`. I built the
Rattle implementation from the main commit in the table above. I used
its pinned compiler source and built that compiler from AnTT on
x86-64 Linux. To finish stage 1 I grouped up to four adjacent batches
within a crate. I checked coverage of all 65,292 items in 1,956 batches,
kept the proof and both allowlist checks, and assembled all 418 pieces.
The last two optimized stages matched byte for byte across 837 files each.

I ran `THREADS=4 tools/release.sh` with that compiler, musl 1.2.5, the
checked-in profile and the normal layout optimizer. The release script
passes `--no-fallback`. The layout check reported 7,364 functions,
none changed since the profile, and verified 13,348 parts of functions.

The last build step [prepares startup tables](https://github.com/pingdotgg/ts-rattle/blob/7816fdbcce30d89ebb68157f62fccedd50874434/tools/prestart.py).
It compares the state of two processes at the start of `main`. On this
host the stack addresses differed across launches, and the verifier
rejected both attempts. I copied that exact input, the libraries and
the unmodified script and sample project into a fresh Linux guest for
this step. The script's memory and output checks passed. I repeated
this in two more guests, then ran the packaging commands at the end of
the release script. All performance tests ran directly on the host.

The first guest had two CPUs and the next two had four. Across the
three outputs, the entry point, executable segments and every byte
outside the two writable table segments matched. The preparation changed
the table contents even at the same CPU count. I fixed the first
four-CPU output (`2840eb1b…`) for the comparison before timing.

### Training with the merged wtime fixes

I ran the two training commands from `tools/port/build.sh` for the
original and updated ts-goose modules with wtime `47afe324`. I used
the release flags and requested a separate x64 function map. The last
training invocation in each build returned identical diagnostics
(17,607 bytes). I also passed each **previous** profile through that
same compiler to separate the effect of training from code generation.
Reusing those profiles reproduced the previous plain executables and
maps byte for byte. Replaying the new profiles reproduced the newly
trained executables and maps.

The [build and profile record](evidence/merged-tools.json.gz) links
each module, counter file, function map, executable and prepared image
by hash. The two releases use separate [training files](evidence/training)
because the modules differ. For each profile I compared direct calls to
defined functions with recorded function entries. A positive deficit
is a lower bound on calls the counters missed.

| Module | Previous profile | New profile | Previous functions with missing entries | Missing entries before | Missing entries now |
|---|---|---|---:|---:|---:|
| Original | `before` | `merged-before` | 12 | 80,786 | 0 |
| Updated | `trained` | `merged-trained` | 12 | 80,784 | 0 |

This fixes a measurement error. Counts also change when parallel
workers divide a check differently. The difference in the two totals
does not estimate the time saved by a compiler change. To replay the
updated build with its matching profile, use the toolchain pinned in
the release workflow.

```sh
mkdir -p build
d=docs/speed/evidence/training
gzip -dc "$d/merged-trained.wtcount.gz" > build/merged-training
BLOCK_COUNTS="$PWD/build/merged-training" sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/merged
python3 -B docs/speed/training.py build/merged/tsc.wasm \
    "$d/trained.wtcount.gz" "$d/merged-trained.wtcount.gz"
```

### Separating training variation from compiler changes

I retrained the exact same native module twice with wtime `58a4d382`,
using the source list and command in `tools/port/build.sh`. I saved the
block counters after each invocation. All four training invocations
returned exit 2 with byte-identical diagnostics. In each repeat the
second invocation added to the first set of counters.

| State | Counters with different values | Wasm instructions in repeat 1 | Repeat 2 |
|---|---:|---:|---:|
| One checker | 0 | 6,705,910,245 | 6,705,910,245 |
| After the default checker pass | 8,945 | 13,825,510,174 | 13,822,762,410 |

The final totals differ by just 0.020%, but 907 functions had different
instruction counts. The largest decreases in the second run were in
`host_CompareAndSwap` (3,781,376 instructions) and `lock_word` (2,084,904).
These calls include attempts to acquire a lock while another checker
holds it. A counting build adds an atomic increment at each block, so
the number of retries can itself depend on instrumentation.

The resulting executable segments were 6,384,574 and
6,386,618 bytes. Both the contents and the function maps differed. An
identical pair of commands measures timing noise for a given executable.
It cannot tell us how much variation a new training run introduces.

I then compiled three fixed modules with wtime `22972083` and `58a4d382`,
using the same saved profile for both revisions within each pair. The
modules were the original release, a build with symbols for the native
profiles and the updated release. In each pair the maps matched, and
only five bytes differed in the executable segment at the same five
addresses. The newer build includes an additional atomic alignment trap
message. These checks cover unprepared `tsc-plain` files. A separate
standard library preparation can change the final executable again.

The [training evidence](evidence/training.json.gz) has the input, counter,
binary and map hashes, the changed bytes and the largest differences by
function. The [raw counts](evidence/training) include the two repeats
(`1-blocks` and `2-blocks`), the identical first pass (`1-single`) and
the profile from the initial training of the updated module (`original`).
`before` belongs to the original ts-goose release at `00a312a5`. The
reader rejected that file when given the updated module.

Replaying `original` through the usual build produced the same
`tsc.wasm` and `tsc-plain` byte for byte. Their SHA-256 digests were
`8da9f447921bf60889421a8de5686c01057d9804c7d7b752d29825df5f3efd7a`
and `fc3cd765ff90bd7c79e3dc046aae9589f64ccc9385b814ce7449e2858ac3169f`.
The [image comparison](evidence/image-replay.json) explains why two
preparations of that same executable give different file hashes.
`checkcache.Identify` saves the current time in nanoseconds as the
compiler identity. I prepared each image twice at the same path,
first from the two identical native executables and then from the
same V8 input module. Each image contained exactly two copies of a
single 19-digit identity within a second of the preparation window.
Replacing just those digits with zeros in memory left zero other
differences in each pair (32,882,688 native bytes and 32,037,810 V8
bytes). I ran the unmodified files with `--version`.

The native snapshot also contains its output path. A third snapshot
at `build/port/tsc` matched the two at `build/slot/tsc` after also
masking that path with an equal number of underscores. The longer
path in the initial build moved other data. This test makes no claim
of equivalence after such a change. All benchmarks and profiles use
the actual file hashes.

I checked the [snapshots from the later rebuild](evidence/snapshots.json)
separately. The two batched V8 conformance runs used modules with the
same code as their respective rebuilt counterparts. Replacing the two
copies of the old compiler identity with the new one reproduced the
entire file, including the Binaryen output for wasm32. The earlier
fresh-process trial used different code. Three native snapshots from
the same training data had different file hashes but identical executable
segments at the same virtual addresses. The record includes the hashes
of each Wasm section and of the native executable segments.

To reproduce the training replay, run the following from the checkout
containing this evidence with the toolchain versions above.
The separate worktree fixes the port sources at `cedcf83`.
If the module differs, regenerate the training data for that module.
See [replaying a training profile](profile.md#replaying-a-training-profile)
for instructions.

```sh
d=$PWD/docs/speed/evidence/training
src=$(cd ../TypeScript-7.1.2/tsc && pwd)
wt=$(cd ../wtime && pwd)
git worktree add --detach ../goose-training cedcf83
cd ../goose-training
mkdir build
gzip -dc "$d/original.wtcount.gz" > build/saved
BLOCK_COUNTS="$PWD/build/saved" sh tools/port/build.sh "$src" build/port
sha256sum build/port/tsc.wasm build/port/tsc-plain
python3 -B docs/speed/training.py --wtime "$wt" build/port/tsc.wasm \
    "$d/1-blocks.wtcount.gz" "$d/2-blocks.wtcount.gz" "$d/original.wtcount.gz"
```

I also rebuilt the [two list experiments](#replacing-the-sparse-leaves)
from the archived source changes. The first builds kept Wasm names.
Removing the name section gave byte-for-byte matches with the ordinary
release modules, with 12,543 names in the list build and 12,544 in the
combined build. I trained the second pair again on the TypeScript sources.
The [binary comparisons](evidence/training-trials.json) show why the two
versions of each experiment have separate labels. The machine code inside
each native image matched its own unprepared executable. Across builds
the executable segment grew by 1,188 bytes in the list experiment and
shrank by 1,440 in the combined one. Timing differences between those
builds cannot be attributed to names alone.

The [saved counts](evidence/training) for these trials are `chain` and
`combo` for standard builds and `chain-named` and `combo-named` for
the builds with names. The wtime reader needs the exact module,
including the name section if present during training.

I retrained both variants and a third experiment that reuses local
records while resolving type members. All used wtime `47afe324`.
The [three build records](evidence/merged-trials.json.gz) include
the module and image hashes, the x64 map hash, decoded training
totals and the corresponding patch names in [the archive](evidence/trials.json.gz).
To reproduce a variant, apply its patch at the recorded commit, then use
the [same build commands](#training-with-the-merged-wtime-fixes) with
the matching profile.

| Experiment | Patch name | Profile | Missing entries |
|---|---|---|---:|
| Linked lists | `release-chain` | `merged-chain` | 0 |
| Lists, context memo, table size and probe stride | `release-combo` | `merged-combo` | 0 |
| Reuse local records | `release-members` | `merged-members` | 0 |

These are candidates for the timing screen. The fourth patch,
`release-recheck`, logs why a worker repeats a check. It changes
stderr and is only for profiling.

### Checking translation and diagnostics

The dense-tag native build passed the 12 translator cases and all 254
kept-program cases. In both default and single-checker mode the conformance
suite matched 10,893 single-file and 3,337 multi-file inputs. Of these,
6,563 and 2,132 respectively expected diagnostics. Both JSONL reports
had 14,230 unique case IDs and the same SHA-256 digest,
`5d169fcae32446fd017cb930a1dcf817633381c7c6ef69ccd6df72ff133baf40`.
The conformance suite normalizes project and library paths and accounts
for ordering changes when library paths differ. The timed T3 checks
require byte-for-byte matches with no such normalization of diagnostics.

After both cache fixes, all 256 kept-program cases passed. I repeated
the two native runs and checked every ID, suite, filename, option set
and expected-error classification against the prepared TypeScript 7.1.2
index. Both reports retained the digest above. The index SHA-256 was
`9e75f646bc6981f3924d1794297a5898fbb91712e0c4a9ff73b8dcf08bd1a8e7`.
With wtime `58a4d382`, the corrected native compiler in both checker
modes and the build using the saved counts in default mode all produced
the same report digest. Each run had zero crashes and zero timeouts.
The merged goose-to-wasm source also passed its own qualification,
including 11,787 general cases, 4,799 memory64 cases and 58 native checks.
One memory64 case passed on the suite's retry. All 10,885 baseline
outputs in the equivalence test matched byte for byte.

I checked a prepared, optimized wasm32 build with one checker on Node
26.15.1. In 63 groups of up to 192 source cases, each check had a fresh
Wasm instance and reused compiled code within its batch. All 14,230
results in input order reproduced the JSONL digest above. Two groups
initially stopped at the 30-second limit on a busy machine. I checked
`emptyAnonymousObjectNarrowing.ts` and `relationComplexityError.ts`
individually in fresh processes and repeated both whole groups, with
214 of 214 and 218 of 218 matches.

The [conformance record](evidence/conformance.json.gz) also covers
the default memory64 trial, a separate wasm32 trial with a new Node
process per check, and a native rebuild in a new directory. All three
V8 trials used distinct modules. The memory64 run had one timeout.
`enumAssignmentCompat7.ts` matched on its own and the full group
matched 214 of 214. With a fresh process per check, 14,225 matched
on the first pass. Five timed out in one group. Replaying all 147
cases in that group gave 147 matches. Each assembled report had the
same digest as the two native modes. The record includes module hashes,
original timeout IDs and digests for repeated groups.

I repeated both native modes with the [exact prepared executable](evidence/conformance-exact-native.json.gz)
from the `47113269` build. Its SHA-256 is
`45e070da8e55b2f01a57d6688bf11da49cbbde726acd431ec0319bb407c982cd`.
All 14,230 cases matched in each mode on the first attempt. I divided
the 11,946 source paths in index order into 21 groups of at most 576
paths. A source may have multiple sets of compiler options. I checked
each group by case ID and reassembled the rows in the original order.
The two reports were byte-identical to the earlier reference report.

The [exact prepared V8 modules](evidence/conformance-exact-targets.json.gz)
also matched all 14,230 cases on the first attempt. I used 42 groups
of up to 288 source paths and two workers, each reusing V8 compilation
for at most 144 checks. The wasm32 module used one checker. I ran
memory64 once with the default settings and again with one checker.

I then repeated all 14,230 checks with a **new Node process per check**
using the same prepared wasm32 module, `--singleThreaded` and the regular
`v8.mjs` launcher. All matched on the first pass, without timeouts.
Every group had the same digest as its batched counterpart. All four
V8 runs reproduced the ordered report digest above. The evidence includes
hashes of the modules, launchers, runners and Node executable as well
as each group's digest.

After both wtime fixes merged I repeated the two native modes with
the [newly trained executable](evidence/conformance-merged-native.json.gz)
(`2573c30e9ad87559a8d9449cd72d351a6f1a86454617a3741ac87a4d2dc465e0`).
Both matched 14,230 of 14,230 on the first attempt, with identical
ordered reports. I used the same groups of 576 source paths and two
workers per run.

A separate rebuild through `tools/conform.py build` with the saved
profile gave the same Wasm and native code. I checked the executable
segment of the new snapshot and reran all 14,230 cases in a single
invocation with two workers. All matched without timeouts or crashes.
The translator passed 12 of 12 checks. On the prepared executable used
for timing, all 256 kept-program checks passed, as did 32 two-worker
repetitions of the object type identity regression.

For the worker stress test I set both `minForkWeight` and
`minAsideWeight` to zero in a separate build. Under load,
`declarationEmitPrivatePromiseLikeInterface.ts` timed out once and
matched on three individual replays. With the other builds paused,
two complete runs produced the reference digest with no retries.
The timing runs use the normal thresholds and start a fresh process
for every command.

### Checking edits separately

The fresh-process timings never use `--check-cache`. The edit tests also
exercise the saved parser and saved checker directly. They exposed three
wrong results that I could reproduce on the original build.

- Deleting a `.d.node.ts` file or renaming a `.d.html.ts` file left
  a stale TS6263 in both images. TypeScript and a fresh check gave
  TS2307. The parser now invalidates its module lookups when a source
  disappears and the checker declines requests with an obsolete target.
- In a declaration file, adding `export {}` can turn implicitly exported
  interfaces into local declarations. The saved checker reported TS2304
  on a name that the file could still see. It now checks the binder's
  export context before reusing unchanged statements.

On all three reproductions and nine variations of the declaration edit,
the checker declined reuse and the parser image matched a fresh check
and TypeScript 7.1.2. The regression cases are in `tools/port/check_kept.py`.
Count declined answers separately when measuring reuse.

I ran `tools/port/check_warm.py` on Contracts, Shared and Client Runtime
with seed 521973, 490 edit attempts per project and the corrected native
compiler as its own fresh-check reference. Of the edits that produced
requests, 423, 429 and 423 received direct answers, respectively. All
1,275 matched the fresh exit code and both output streams. Another 7, 10
and 9 requests needed the fallback. No-op edits do not count as requests.

For the [corpus check](evidence/warm.json.gz) I used fresh checks from
the original build, seed 402184 and 64 attempts per eligible program.
I took the multi-file IDs in sorted order, in batches of 48, stopping
at the first complete batch with at least 10,000 direct answers in
total. Of 1,680 programs, 553 gave no warm image and another 383 had
no eligible file to edit. In the remaining 744 programs there were
10,073 direct answers, all identical to the fresh result, and 5,129
refusals. There were no faults or timeouts. This tests reuse against
the original compiler on edits. It does not independently check that
the original compiler matches TypeScript on every edit.

The archive records each batch's input digest, counts, case IDs and
missing-image messages. I rechecked the restored files against the
original corpus and the digests taken before the edits. For each
digest, concatenate the absolute path, a zero byte and the lowercase
hex SHA-256 of the file followed by a newline for each file, in Python
`Path` order within each case. Then take the SHA-256 of that stream.

I also replayed [two edit tests](evidence/edits.json.gz) on fresh copies
of the same corpus. Both used the original build as a fresh reference.
The archive includes the source manifests' digests, the replay scripts
and per-program counts for the file test.

| Test | Matches after a change | Other outcomes |
|---|---|---|
| `check_files.py`, two attempts per image, seed 441 | 1,093 direct answers on changed inputs | 510 direct answers with unchanged inputs and 1,605 declined requests |
| `check_edits.py`, one attempt per program, seed 238 | 2,715 programs | 483 inapplicable operations, 135 with identical bytes and four without a source |

The file test visited 2,502 eligible programs. Of those, 898 produced no
checker image. The other 1,604 yielded 3,208 requests. I replayed their
operations separately and verified the unchanged count for each program.
The second test exercises the cache including its fallback. All
3,337 programs matched the reference. An image was present for 2,160 attempts. Presence alone does not establish a cache hit.
I also checked 36 edits on Contracts, Shared and Client Runtime with
seed 612, twelve per project. All matched, with an image present each time.

### Repeating checks with several processes

A diagnostic discrepancy in the edit experiment was in the fresh check.
In a copy of Contracts with the benchmark config as `tsconfig.json`, I
removed `import * as Schema from "effect/Schema";` from `src/settings.ts`.
A TS2345 at `src/rpc.test.ts(45,45)` included `158 more` in TypeScript
7.1.2 and sometimes `159 more` in ts-goose. Both commands exited 2 with
57,553 bytes of output. Neither the status nor the length distinguishes
these results.

One checker described a variable's object type to a second checker. The
second made a new type for an object literal that it could also reach
through a local variable. Both identities could then appear in a union.
I forced the order of the rechecks in a separate build, allowing one
of five declarations to be read from the other worker in each trial.
Each added one member to the diagnostic. Allowing all five gave
`163 more`. The checker now infers types containing such a literal
locally, as it does for other types it cannot describe faithfully.
All six forced reproductions then matched.

The [unmodified scheduling replay](evidence/worker-replay.json.gz)
alternated two builds in 24 rounds in forward and reverse order. The
original (`base`) matched the TypeScript output in 19 rounds and the
corrected build (`identity`) in 24. The 5 different responses all had
the same one-byte difference. These observations measure agreement
only. A race can reproduce at a different rate on another machine.
The smaller test below failed on both the original and the build with
the cache fixes. On the corrected build I ran it four times, each with
16 forked checks and a check without forks.
The same build passed the 12 translator tests and 256 kept-program tests.
Both its default and single-checker native conformance runs matched
all 14,230 cases with the same report digest as the earlier runs.

```sh
python3 -B tools/port/check_workers.py build/port/tsc "$TSC"
```

## Where time goes

Hardware counters were unavailable on this machine. I sampled the native
executable and its forks four times per project and matched instruction
addresses to the compiler's function map. The original map attributed the
compare-and-swap instruction to the previous import. The corrected map puts
the instruction 39 bytes inside `wt_word_cas`. Results use this corrected map.
I checked the saved binary, module and map digests for all six projects,
then verified that the snapshot and its unprepared executable had the
same entry point and identical code at the same virtual addresses.
The [segment digest](evidence/image-replay.json) is under `native_profile`.

| Project | Start of checker workers | MADV_COLLAPSE | wt_word_cas |
|---|---:|---:|---:|
| Contracts | 21% | 11.7% | 2.1% |
| Shared | 25% | 7.1% | 2.3% |
| Client Runtime | 22% | 12.7% | 4.1% |
| Mobile | 34% | 15.3% | 1.6% |
| Web | 23% | 13.2% | 1.8% |
| Server | 12% | 10.9% | 1.6% |

The first column is the median fraction of traced elapsed time before
the first of three checker workers appeared. Each run also had three
earlier parser workers. I checked this grouping against samples in parser
and checker functions. The last two columns are shares of sampled CPU time
across all seven processes. Kernel samples include work since the preceding
stop, and fork timing changes under tracing. These values guide experiments.
They are unsuitable as estimates of the speedup from removing a function.

The [native profile summaries](evidence/native-map.json.gz) include CPU
nanoseconds by name, the individual worker timelines, the ten hottest names
per PID and the hashes of all 24 traces. The [work counts](evidence/counted-work.json.gz)
include totals, the 15 largest bodies by counted instructions and selected
functions with their ten largest direct callers. These are separate runs of
the counting compiler before library preparation. The two data sets have
different units and different checker counts.

### Checking which blocks the profiler missed

Two runs from zero gave identical raw counters. But the optimized
Contracts module showed 32,961 direct calls to
`Checker_inferFromMatchingTypes` and **zero function entries**. Ten
defined functions had this problem. The original wtime x64 profiler
skipped code emitted by its stack generator. Earlier work counts here
use that profiler and can undercount these functions.

I repeated the comparison with [wtime#146](https://github.com/mewhhaha/wtime/pull/146).
The input is the prepared memory64 module built with 256 MiB strides
and 2 GiB for words. The second version lowers that same module to
wasm32 and applies Binaryen `-O3`. Both run one checker under the x64
counting host. Each row uses two identical runs per module per profiler.

| Project | Entry deficit before fix, memory64 / wasm32 | Corrected memory64 work | Corrected wasm32 work | Change |
|---|---:|---:|---:|---:|
| Contracts | 70,568 / 43,879 | 7,106,072,885 | 6,030,178,088 | −15.14% |
| Mobile | 220,862 / 129,497 | 29,695,485,675 | 25,342,445,611 | −14.66% |
| Server | 945,174 / 577,460 | 89,758,941,694 | 76,645,959,755 | −14.61% |

Every previously nonzero counter stayed the same. The largest corrected
counter was 39,918,150. All six observed entry deficits fell to zero.
An independent reader using `wasmparser` matched all 242,140 rows for
function bodies, direct calls, caller edges and opcodes across twelve
profiles. Both readers weight decoded block spans by visits. An exit
inside a span can still leave trailing instructions in the estimate.

On Server the lowered module has 215 million fewer direct calls but
3.85 billion more `i32.wrap_i64` operations. This is a useful place to
inspect address generation. V8 may remove conversions, and it can inline
calls. Use independent wall times to assess the combined change.

The [coverage report](evidence/coverage/report.json.gz) includes the
independent reader's Rust source and dependency lock, module and symbol
hashes, opcode totals and the indices of recovered counters. Uncompress
the [raw profiles](evidence/coverage) to use them with the matching
modules. To reconstruct an original profile, clear the four bytes at
`4096 + 4 * index` for every `new_nonzero_indices` entry. The result must
match `before_sha256`. Keep these project counts out of training.

I also repeated the separate TypeScript training workload with one
checker. Native recovered 217 previously empty counters and wasm32
recovered 246. This increased estimated work by 0.116% and 0.027%
respectively. Recompiling with the same saved profile gave the same
native executable and function map. Feeding the new counters to the
compiler changed both. These training profiles let you check that
distinction with the exact native module.

```sh
python3 -B docs/speed/training.py build/port/tsc.wasm \
    docs/speed/evidence/training/1-single.wtcount.gz \
    docs/speed/evidence/coverage/train-native.wtcount.gz --wtime ../wtime
```

Reducing the counter problem exposed a separate
[x64 arithmetic bug](https://github.com/mewhhaha/wtime/pull/147).
Calling a function that returns six values twice and summing the
results could lose five values from the second call. The original
compiler failed 14 of 108 runs, three without instrumentation. The fix
passed all 108. V8 and Wasmtime agreed on each of the 54 inputs.
With the same saved training data, this fix left the native checker
and its map byte-identical.

### Native layout and page experiments

The largest sample was a useful optimization already in place. I tested
what would happen if the runtime skipped its three ways to prepare huge
pages for shared arrays (`lane_ahead`, `wt_lanes_warm` and `wt_lanes_fill`).
The result took **1.634 times as long** across the six projects. On Server,
the median number of minor page faults for the process tree went from
42,062 to 441,343. The median time between the CLI exit and the end of
worker cleanup also rose, from 13 to 150 ms. Over all six projects, the
ratio including cleanup was 1.660 (1.562–1.746). Skipping the system
calls made the rest of the check more expensive.

The [raw experiment](evidence/native-layouts.json.gz) has one warmup
and 12 measured rounds with 11 commands on six projects, seed 1094.
All 858 launches matched the reference diagnostics and exit code. The
separate full file listings matched in content and order. The guest
reported about 49% steal across the CPUs during the control runs.
These are balanced ratios. Only the wall-time column shows intervals.

| Candidate / baseline | Change | Wall time | 95% interval | CPU time |
|---|---|---:|---:|---:|
| `aa / map` | Identical command | 0.982 | 0.945–1.024 | 0.980 |
| `nohuge / current` | Skip shared huge-page preparation | 1.634 | 1.535–1.719 | 1.765 |
| `o3 / current` | Binaryen `-O3` before AOT | 0.975 | 0.933–1.018 | 0.976 |
| `map / current` | Correct wtime import addresses | 0.980 | 0.934–1.035 | 0.990 |
| `layout / map` | Emit frequently called functions together | 0.990 | 0.951–1.022 | 0.988 |
| `cluster / map` | Also group frequent callers with callees | 1.030 | 0.976–1.061 | 1.022 |
| `cas / map` | Pass compare-and-swap arguments in registers | 1.007 | 0.968–1.037 | 0.991 |
| `aligned / map` | Align large lanes to 2 MiB | 1.001 | 0.950–1.051 | 0.993 |
| `tight / map` | Lower the hot inlining limit from 600 to 256 | 1.015 | 0.961–1.052 | 1.016 |
| `wide / map` | Raise it to 1,024 | 1.015 | 0.980–1.051 | 1.014 |

These are experiments on the original translation with Wasm names.
`current` is wtime `a9227743` and `map` is `c03fc2ac`. Except for
`o3`, all the distinct builds used the same Wasm and the same training
counts. The rewritten module needed its own training run. No change
to the native optimization settings showed a clear overall win here.

```sh
data=docs/speed/evidence/native-layouts.json.gz
python3 -B docs/speed/analyze.py "$data" nohuge current --balanced --noise
python3 -B docs/speed/analyze.py "$data" nohuge current --balanced --metric tree
python3 -B docs/speed/analyze.py "$data" layout map --balanced --control aa
```

### Shared pages and process memory

I traced the page preparation calls in [separate runs](evidence/page-hints.json.gz).
Using two parsers or changing when they warm pages can affect how much
work the checking processes have to do later. On Web, starting at six
files instead of twelve increased successful 2 MiB `MADV_COLLAPSE`
calls from 575 to 1,004. Disabling parser warming reduced them to 485
and reduced `MADV_POPULATE_READ` calls from 444 to 30. On Server the
corresponding changes were 794 to 769 and 258 to 30. Across the 24
traces, no collapse request failed or repeated a start address within
one check. Fewer calls can mean more faults later. Only the untraced
comparison can tell us if this helps.

The [memory samples](evidence/resident.json.gz) include three separate
launches of each of eight commands per project, with the same files,
order and diagnostics as in the layout trial. The table gives the
median of the three highest sampled PSS values, in MiB, summed across
the process tree. `current` is the original Goose build. `identity`
includes the correctness changes, and `chain` is the experiment on
storage for links described below. The three Rust compilers used
`--fast --checkers 4`. Rattle here is still the Rust branch.

| Project | current | identity | chain | Rust Rattle | tsrs | tsc-rs |
|---|---:|---:|---:|---:|---:|---:|
| Contracts | 204 | 204 | 201 | 150 | 168 | 151 |
| Shared | 267 | 271 | 259 | 188 | 188 | 187 |
| Client Runtime | 412 | 404 | 384 | 275 | 318 | 281 |
| Mobile | 822 | 731 | 704 | 488 | 557 | 491 |
| Web | 1,125 | 1,133 | 1,069 | 715 | 729 | 714 |
| Server | 1,750 | 1,748 | 1,687 | 1,093 | 992 | 1,093 |

The sampler completed 12,394 sweeps and discarded 140 incomplete
ones. The median of the per-run median sweep durations was 8.1 ms.
Reading one worker at a time matters when workers exit. On Mobile
the highest of the three `identity` readings was 839 MiB. Restricting
the measurement to sweeps between two other complete sweeps with the
same processes lowered that to 768 MiB. The Server spikes survived
this check. For instance, the three `current` peaks were 1,734, 1,750
and 2,739 MiB. The last still reached 2,735 MiB under the restriction.
The links experiment also reached 2,745 MiB on one run. Three samples
do not establish the frequency of these spikes.

Summing RSS would give a misleading impression of the cost of sharing.
On Server, the median sum of RSS at the `identity` peaks was 6,107 MiB,
compared with 1,748 MiB of PSS. Each entry in `records[].runs[].log`
holds the original sweeps for [the memory reader](profile.md#shared-memory-across-workers).

## Which code to try next

The [source changes for the trials](evidence/trials.json.gz) include
the translator, runtime templates and wtime experiments. These are
separate patches, including changes I would leave out of a release.
For each trial, `base` is the Git revision to start from and `changed`
maps paths to SHA-256 digests before and after the patch. I applied each
patch to clean copies of the affected files and checked the resulting
bytes against the trial sources. The archive excludes generated Goose.
The host and build commands are separate from the translation changes.
For example, to inspect the proposed context memo, run the following.

```sh
python3 -B - <<'PY'
import gzip, json
with gzip.open("docs/speed/evidence/trials.json.gz") as f:
    trial = json.load(f)["goose-ts"]["custom-memo"]
print(trial["base"])
print(trial["patch"])
PY
```

I measured these candidates in separate copies of the translator. Each
starts from the dense callback build. Both runs of each candidate produced
identical counters. These changes in work exclude the cost of the V8 or
native optimizer, startup, page faults and contention.

| Candidate | Project | Change in counted instructions |
|---|---|---:|
| Memoize function context sensitivity | Server | −2.68% |
| Give the answer table room before checking | Contracts / Mobile / Server | −0.85% / −0.93% / −0.98% |
| Fast path for short ASCII tokens in the scanner | Contracts / Mobile | −0.31% / −0.34% |
| Walk the link tables only once when adding a record | Contracts / Mobile / Server | −0.05% / −0.10% / −0.09% |
| Context memo, larger table, single walk and fewer repeated type tests | Contracts / Mobile / Server | −1.23% / −1.48% / −3.54% |

On Server, inferring the context of a generator can require walking the
entire body for yields. A 4,096-entry table per checker keyed by node cut
`Node_ForEachChild` entries from 7,484,117 to 4,172,335. The table must
forget an edited node when the checker forgets its other answers.

The single-checker answer table starts at 1,024 places. On Server,
2,934,335 of 5,272,386 direct calls to `answers_place` came from
`answers_copy`. Starting at a power of two covering twice the weight of
non-declaration files, capped at 8,388,608 places, left 2,338,044 calls
in total. The weight here is the sum of each file's node count and its
byte length divided by 100. In the prepared V8 build this saved 13 MiB of
word storage on Contracts and 21 MiB on Mobile but used 43 MiB more on Server.
Counted work alone cannot justify a larger allocation.

I also tried starting with room for the weight itself, rounded up to a
power of two and capped at 4,194,304. That reduced memory on Mobile but
increased it sharply on Server. The table grows fourfold when a key runs
out of places to try. The old table remains in the word region.

| Word region at exit, MiB | Original size | Weight | Twice the weight |
|---|---:|---:|---:|
| Contracts | 170.4 | 169.4 | 157.4 |
| Mobile | 617.2 | 564.2 | 596.2 |
| Server | 1,495.5 | 1,730.2 | 1,538.2 |

These are cursors from prepared V8 checks, with the three variants named
`denseMemory`, `smallTable` and `tableMemory` in the capacity evidence.
They include retained and unused space in the word array and exclude
memory outside it. See [process memory](profile.md#shared-memory-across-workers) for a separate measure
of resident pages.

The two effects overlap. Even without a change to the answer table code,
the context memo experiment went from 2,934,335 to 835,836 calls from
`answers_copy`. Some keys include positions in the heap. Different
allocation patterns can change when a long probe triggers a resize.
Do not attribute the entire 2.68% reduction to fewer syntax walks or
add the two estimates.

To isolate that effect, I compared the larger table alone against the
same table with the context memo on Server. Neither build copied the
table. Both made 2,338,044 calls to `answers_place`. Counting instructions
gave 89,199,824,047 and 87,207,459,446 respectively, a 2.23% reduction.
The memo computed 41,948 of 125,926 requests. One repeat of the counting
run timed out under load. I discarded the partial file and repeated it
with a longer timeout. The complete files matched byte for byte.
I repeated both sides of this Server comparison with input hashing and
file listing enabled. The files, their order, the reference binary and
the exact diagnostics matched. Both new counter files for each side
matched the earlier ones byte for byte. Of the 1.99 billion fewer
instructions, 644 million came from `Node_ForEachChild`, 380 million
from the callback for finding yields and 321 million from dispatching
node predicates. The other early exploratory comparisons above checked
diagnostics and repeated counters before the profiler recorded input
hashes separately.

For example, to inspect the callers and check the arithmetic from the
repository root, use the following.

```sh
python3 -B - <<'PY'
import gzip, json
with gzip.open("docs/speed/evidence/counted-work.json.gz") as f:
    reports = json.load(f)
for label in ("single", "dense", "custom-memo", "table", "custom-memo-table"):
    data = reports[label]["apps/server"]
    print(label, data["instructions"])
    row = next(b for b in data["top_and_selected"] if b["name"] == "answers_place")
    print(row["direct_calls"], [(c["name"], c["calls"]) for c in row["top_callers"]])
PY
```

### How full are the tables?

I checked two other hypotheses in separate profiling builds. The
[table traces](evidence/table-occupancy.json.gz) include the module and
launcher hashes, exit status, output hashes and the histograms used
below. These are exploratory single-checker V8 checks. Each matched the
saved output of TypeScript. I used the original declarations and compiler
options in the T3 checkout. No timing in a trace enters a speed comparison.

A link store maps a syntax node, symbol or file to a record. In a plain
module, I recorded the root address each time `LinkStore.Prepare` or
`Renew` created one. At exit I walked all three levels in the word array.
The leaf counts include each allocated table of 16 word positions. On
every project fewer than two positions per table held a record on average.

| Project | Roots | Middle tables | Leaves | Records | Directory MiB |
|---|---:|---:|---:|---:|---:|
| Contracts | 21 | 599 | 60,460 | 101,213 | 10.99 |
| Shared | 23 | 1,146 | 126,503 | 205,522 | 19.55 |
| Client Runtime | 22 | 1,839 | 241,411 | 396,981 | 31.85 |
| Mobile | 27 | 3,927 | 474,833 | 754,451 | 63.04 |
| Web | 25 | 6,039 | 887,173 | 1,400,691 | 104.45 |
| Server | 27 | 7,498 | 1,312,838 | 2,160,204 | 142.08 |

The last column counts 32,768 words per root, 2,048 per middle table
and 16 per leaf, at four bytes per word. It excludes the records
themselves. The observed and ordinary builds had identical final
word cursors. The separate byte array differed by 55 bytes in each
pair. These builds predate the change to omit the build directory
from panic locations.

To check the counts, I traversed the occupied keys in increasing order.
The histogram `bits` counts the bit length of each key XOR the preceding
key, starting with all bits set. Summing the bins above 4 counts changes
of leaf. Above 15 it counts changes of middle table. Both totals match
the direct traversal for every root. This also lets us estimate the
memory cost of different level sizes on the same keys. Smaller leaves
can require many more middle tables.

For the answer table I recorded insertions, including those made during
a resize. I replayed their initial positions in order and required the
same histogram of probe counts in each table. With the smaller initial
allocation on Contracts, a 262,144-place table copied 168,121 records
into a new one with 1,048,576 places. Replaying all 231,130 insertions
in a 524,288-place table took at most 29 probes, below the limit of 64.
On Server, 4,194,304 places took up to 53 probes for 2,240,198 records.
These replays hold the keys fixed. Changing the allocation size in a
real build can also change the keys. The `proposed` histograms model
that fixed set only, and `atLimit` counts failed placements.

### Replacing the sparse leaves

I tried a short linked list in place of each 16-entry leaf. Each
record gets two more words for the key and the previous head. The
second experiment combines that change with the context memo and an
answer table sized for twice the file weight in single-checker mode
(more than 64 files, at most 4,194,304 places). It tries four places
per line and uses a key-dependent odd step between lines. The patches
are `custom-chain` and `custom-memo-table-stride-chain` in the
[trials archive](evidence/trials.json.gz).

I measured the word region at exit in prepared memory64 modules on
Node 26. All values are MiB. The first six rows use one checker.

| Project | Control | Lists | Combined |
|---|---:|---:|---:|
| Contracts | 170.42 | 168.03 | 154.35 |
| Shared | 213.74 | 207.05 | 202.06 |
| Client Runtime | 318.15 | 306.13 | 317.10 |
| Mobile | 617.18 | 530.34 | 572.86 |
| Web | 929.62 | 885.85 | 864.19 |
| Server | 1,495.51 | 1,431.05 | 1,409.01 |
| Server, default | 2,755.16 | 2,657.55 | 2,592.49 |

The [21 traces](evidence/link-memory.json.gz) agree on the file list
and order, input hashes, diagnostics and exit code with the reference.
For each row every import count matched across all three modules.
No check called `wt_word_cas`. One default Server check of the combined
build timed out under load at 1,200 seconds. I repeated it with a
3,600-second limit. Each cell represents one completed check.

The lists saved 86.85 MiB on Mobile but adding the other changes gave
back 42.52 MiB. Server used the least space with the combined changes.
Following a list adds dependent reads. These measurements tell us
which changes save word storage and leave their effect on time open.

### Timing the list and member experiments

I used the [three patches](#separating-training-variation-from-compiler-changes)
and a second copy of the unchanged command as a control. Every command
had to match the reference file order, original diagnostics and the
additional type error in each project. I kept one warmup outside the
timings. The [native run](evidence/screen-merged.json.gz) used six
projects, 12 rounds and seed 140094. The [V8 run](evidence/select-v8x.json.gz)
used Contracts, Mobile and Server, six rounds and seed 450109. Both
use the paired orders and equal project weights described above.

| Experiment / unchanged command | Native wall ratio | 95% resampling interval | V8 wall ratio |
|---|---:|---:|---:|
| Unchanged, second label | 1.004 | 0.969–1.068 | 0.972 |
| Lists | 1.037 | 0.975–1.099 | 0.940 |
| Combined | 0.970 | 0.914–1.009 | 0.992 |
| Member records | 1.014 | 0.958–1.077 | 0.980 |

V8 had just three blocks per project, too few for an interval. On
native, the combined experiment took less time on five projects, but
a tie remains plausible. The identical-command ratio on Shared was
1.180. On Server under V8, the list ratio was 0.923 and the identical
command gave 0.942. These measurements suggest what to repeat.

The [separate memory runs](evidence/memory-candidates.json.gz) cover
five native builds, three launches per project. There were 5,128 complete
process sweeps and 56 incomplete ones. Comparing the medians of the
largest complete PSS samples, the combined build used 819 MiB on Mobile
against 724 MiB for the unchanged build. On Web this was 1,090 against
1,229 MiB and on Server 1,672 against 1,732 MiB. Measuring only sweeps
with the same processes before and after the peak still showed the
same direction on those three projects. Three runs do not determine
how often a build will hit a peak.

I repeated the list and combined variants on [native](evidence/confirm-merged.json.gz)
(seed 812449, all six projects) and the lists on [V8](evidence/confirm-chain.json.gz)
(seed 528163, the same three projects). Each repeat used two warmups,
24 measured rounds and a second copy of the unchanged command.

| Repeat / unchanged command | Wall ratio | 95% resampling interval |
|---|---:|---:|
| Native, identical command | 1.029 | 0.981–1.087 |
| Native, lists | 1.009 | 0.963–1.047 |
| Native, combined | 0.983 | 0.945–1.039 |
| V8, identical command | 1.010 | 0.974–1.054 |
| V8, lists | 0.969 | 0.941–1.033 |

All five intervals include a tie. I kept the simpler build for both
targets. The [Rattle startup-table trial](evidence/rattle-images.json.gz)
used 12 rounds and seed 8927 across all six projects. Relative to the
first four-CPU image, preparing another on four CPUs gave 0.981
(0.923–1.049), preparing on two CPUs gave 0.974 (0.934–1.002) and
skipping startup tables gave 0.995 (0.935–1.043). Repeating the first
image itself gave 0.955 (0.909–1.002). I kept the image selected
before timing.

### Allocation traffic

The [allocation profiles](evidence/allocations.json.gz) count word
requests in the compiler and sample their stacks on V8. I checked the
raw traces again against the counters, the module hash and the seeded
offsets. Each project used three fresh processes with one checker,
the plain module and a different offset for each run. All three
agreed on both the request count and the total number of words.
This includes the work of initializing the standard library.

| Project | Requests | Requested MiB | Of which ≥32 KiB each | Estimated MiB under `answers_copy` |
|---|---:|---:|---:|---:|
| Contracts | 5,484,485 | 172.05 | 25.71 | 21.31 |
| Shared | 7,191,233 | 215.51 | 27.24 | 21.31 |
| Client Runtime | 11,635,810 | 324.36 | 29.95 | 21.32 |
| Mobile | 20,404,479 | 639.95 | 115.22 | 85.31 |
| Web | 32,272,304 | 981.14 | 116.72 | 85.31 |
| Server | 60,742,975 | 1,524.54 | 121.65 | 85.31 |

The last column counts all requests with a visible `answers_copy`
frame, using the sum of `inclusive.answers_copy` marks divided by
three runs and 32 marks per MiB. On Server, large requests alone
account for 65 MiB under `Checker_addInstantiation` and 20.25 MiB
under `Checker_setRelated` through that path. These totals count
reused space each time the allocator grants it. See
[allocation sampling](profile.md#finding-large-allocations) for which
requests are visible, and the difference between exact and sampled counts.

These traces predate the final compiler. The first two profiles collected
(Contracts and Server) checked diagnostics before the profiler recorded
input hashes. I repeated the first offset for each with the same observer,
checking the inputs and file order as well. In both `repeat_first` reports
the allocation counters, stack samples, region cursors and diagnostics
matched the original run. The other four projects recorded matching file
orders on the first pass. The instrumentation can change addresses. On
Server the final word cursor moved by 28,548 bytes compared with a
separate run without the observer.

### How much code does V8 compile?

In one set of traces on Contracts I ran the same single-checker CLI
arguments through four ts-goose modules. I also traced two other Wasm
CLIs with their usual settings, tsrs with `--fast` and the speed build
of tsc-rs. The [compilation records](evidence/v8-compilation.json.gz)
include the raw log, arguments and summaries for each run. All six
commands exited 0 with empty stderr and no diagnostics after removing
compilation records. These traces predate the final compiler. I took the
artifact hashes when packaging the logs.

| Module | Distinct functions | Wasm body bytes | Liftoff bytes | TurboFan bytes |
|---|---:|---:|---:|---:|
| Original (`legacy`) | 6,349 | 2,800,301 | 8,889,720 | 1,433,404 |
| Local word updates (`raw`) | 6,349 | 2,800,292 | 8,684,732 | 1,474,380 |
| Same build with prepared library (`pr`) | 3,908 | 1,776,132 | 5,695,700 | 1,360,084 |
| Prepared, optimized wasm32 (`lowered`) | 2,258 | 1,785,627 | 4,710,896 | 1,539,484 |
| tsrs | 2,826 | 2,005,904 | 6,110,920 | 2,622,460 |
| tsc-rs | 2,083 | 2,818,306 | 7,563,420 | 3,582,808 |

Preparing the library cut the number of distinct functions by 38%.
The tradeoff was a larger file, 32,048,247 bytes compared with 9,461,945.
The optimized wasm32 module had fewer functions than the prepared
memory64 module, but almost the same amount of input code. The table
counts a Wasm function's body only once across both tiers. The generated
byte counts include repeated compilations. For example, tsrs had 2,834
Liftoff events for 2,826 functions. These counts do not measure startup
time. To audit the distinction, run the following.

```sh
PYTHONPATH=docs/speed python3 -B - <<'PY'
import gzip, json, hotspots
with gzip.open("docs/speed/evidence/v8-compilation.json.gz") as f:
    for label, record in json.load(f).items():
        diagnostics, _, counts = hotspots.compilations(record["log"].encode(), {})
        assert not diagnostics
        assert all(record[name] == value for name, value in counts.items())
        print(label, counts["distinct_functions"], counts["tiers"])
PY
```

### The effect of checker settings on V8

Each Wasm CLI has one execution thread. A compiler can still divide
the work between several logical checkers on that thread. The extra
`--singleThreaded` flag matters for tsc-rs. The tsrs Wasm package
documents a single checker regardless of this flag.

The [settings trial](evidence/v8-checkers.json.gz) used six measured
rounds, one warmup, seed 750659 and the extra project error in each
preflight. The table shows median CLI times in milliseconds. Each
command gave the same files in the same order as TypeScript, both
with and without that error.

| Command | Contracts | Client Runtime |
|---|---:|---:|
| ts-goose optimized wasm32, `--singleThreaded` | 2,380 | 4,443 |
| tsc-rs speed | 3,407 | 7,200 |
| tsc-rs speed, `--singleThreaded` | 2,525 | 4,205 |
| tsc-rs size | 3,541 | 8,025 |
| tsc-rs size, `--singleThreaded` | 2,546 | 4,769 |
| tsrs | 2,689 | 4,788 |
| tsrs `--fast` | 2,690 | 4,951 |
| Same tsrs `--fast` command again | 2,507 | 4,897 |
| tsrs `--singleThreaded` | 2,500 | 5,032 |
| tsrs `--fast --singleThreaded` | 2,457 | 4,974 |

The balanced ratio for Goose relative to tsc-rs speed fell on opposite
sides of one across the two projects at the stronger setting, 0.921 and
1.042. The mean ratio of 0.979 is much closer to one than the 0.913
ratio between identical commands. Three paired blocks do not establish
a lead. Include the explicit one-checker tsc-rs builds in a fresh trial.

```sh
python3 -B docs/speed/analyze.py docs/speed/evidence/v8-checkers.json.gz goose speed-one --balanced --noise
python3 -B docs/speed/analyze.py docs/speed/evidence/v8-checkers.json.gz goose tsrs-fast --balanced --control aa
```

### Profiling an optimized module on V8

I kept the compiler's name section in a separate file and checked that
removing just that section produced the exact optimized wasm32 bytes
used by the `wasm32` command below. That supplied names for 4,622
functions. The small number of samples for unnamed function 4620 stay
in the totals, one on Web and two on Server.

The [worker profiles](evidence/v8-exact.json.gz) use three fresh processes
per project, a 1 ms requested interval, a prepared standard library and
`--singleThreaded`. Each check used the reference file order and gave
the reference output. The percentages count samples where the function
was at the top of the stack, including all worker samples in the
denominator. They do not measure other threads compiling Wasm, and the
profiled times do not enter the speed comparisons.

| Project | Samples | Most sampled function | Share | `answers_place` share |
|---|---:|---|---:|---:|
| Contracts | 4,038 | `answers_place` | 3.57% | 3.57% |
| Shared | 5,862 | `answers_place` | 2.51% | 2.51% |
| Client Runtime | 10,042 | `Checker_resolveStructuredTypeMembers` | 2.14% | 1.33% |
| Mobile | 20,927 | `answers_place` | 3.99% | 3.99% |
| Web | 34,577 | `answers_place` | 2.90% | 2.90% |
| Server | 58,377 | `Checker_checkExpressionEx` | 2.36% | 0.94% |

On Mobile the answer cache is worth investigating. The largest functions
on Server cover different work. Creating type references accounts for
2.26% of samples there and comparing types recursively for 2.21%.
Even removing every sample in one of these functions leaves most work
intact. Check the effect of changes on related functions and memory too.

```sh
python3 -B docs/speed/hotspots.py ../t3code build/profile-release32 \
    --project apps/mobile --out build/mobile-exact --runs 3 \
    --node "$NODE" --single --prepared --names-from build/v8-named32/tsc.wasm \
    --reference "$TSC" --limit 600
```

### File operations and page faults on V8

The checker settings run showed a difference in minor page faults.
On Contracts, the median was 96,426 for optimized wasm32 Goose, 63,670
for tsrs and 78,492 for tsc-rs speed with one checker. On Client Runtime
it was 145,646, 84,178 and 106,658 respectively. These counts cover the
whole process. They include Node, Wasm compilation and the compiler's data.

I also counted [system calls](evidence/syscalls.json.gz) in six new
processes, with `strace -qq -f -c` on Node 26.15.1. I used the prepared
wasm32 module and `--singleThreaded`, tsrs with `--fast`, and tsc-rs speed
with `--singleThreaded`. Each check matched TypeScript. I checked the sums
of calls and errors against the totals in the trace and discarded the
timings because of tracing overhead and concurrent work.

| Project | Compiler | `read` | `openat` | `statx` | `readlink` | Successful `readlink` |
|---|---|---:|---:|---:|---:|---:|
| Contracts | Goose | 432 | 405 | 1,484 | 751 | 52 |
| Contracts | tsrs | 447 | 415 | 1,513 | 746 | 52 |
| Contracts | tsc-rs | 471 | 412 | 1,500 | 746 | 52 |
| Mobile | Goose | 4,501 | 4,623 | 23,074 | 14,731 | 957 |
| Mobile | tsrs | 4,524 | 4,633 | 23,170 | 13,245 | 957 |
| Mobile | tsc-rs | 4,555 | 4,630 | 23,090 | 13,245 | 957 |

Goose made 1,486 extra unsuccessful `readlink` calls on Mobile.
Path resolution can call `readlink` on a file that is not a symlink.
The counts give little reason to start by optimizing file reads.
They tell us neither the bytes read nor the cost per call.

### Can Linux use larger pages for the Wasm heap?

In [12 diagnostic checks](evidence/page-probe.json.gz), I tried
`MADV_HUGEPAGE` on whole pages of the Wasm memory visible to JavaScript.
This needs a native Node-API helper on Linux. I loaded the same code in
the control, including the call into the helper, and skipped the advice
there. The main V8 comparison runs without this platform-specific helper.

| Project | Compiler | Minor faults, control | Minor faults, advice | Huge pages with advice, MiB |
|---|---|---:|---:|---:|
| Contracts | Goose | 95,334 | 52,756 | 170 |
| Contracts | tsrs | 60,155 | 58,333 | 22 |
| Contracts | tsc-rs | 80,322 | 70,060 | 24 |
| Mobile | Goose | 276,015 | 57,188 | 650 |
| Mobile | tsrs | 126,590 | 106,802 | 116 |
| Mobile | tsc-rs | 161,575 | 128,078 | 126 |

These are individual observations. All 12 processes matched the expected
output and recorded zero major faults. I read `AnonHugePages` for the whole
process from `smaps_rollup` at worker exit. The controls all reported
zero. The maximum RSS of Goose on Mobile rose from 849,132 to 871,620 KiB.
The host allowed transparent huge pages on advice. A different kernel or
memory pressure could change both results.

The helper looks at the size whenever JavaScript requests the buffer and
advises it on the first request and after growth. Goose exposed the whole
4,027,056,128-byte memory in one request. This is a virtual reservation.
On Mobile I observed 574 distinct buffer lengths for tsrs and 34 for
tsc-rs. A page may be in use before JavaScript sees a new length.
The tsc-rs launcher normally clears worker arguments. I passed the
parent's arguments through in a separate copy for both halves of the
pair. This was the only file change in that package. Its Wasm was
identical. The archive includes the helper sources and build command.
These observations under load establish a change in faults only.

### Can a profile guide V8's branch decisions?

I instrumented the exact prepared and optimized wasm32 module with
wtime, using only the single-checker pass of the native training workload.
Two independent passes gave identical [block counts](evidence/training/wasm32.wtcount.gz).
This keeps the six timed projects out of the training data.

I checked the [training inputs](evidence/training-inputs.json.gz)
with TypeScript 7.1.2, both native Goose builds, Rust ts-rattle and Goose
on V8. With the same one-checker flags they listed the same 217 files in
order after normalizing the library location. Of these, 100 were standard
libraries, 62 were explicit roots and 55 were additional TypeScript
project files. I checked the contents of all of them. The training command
sets `--types ""`, so missing Node types are among the expected diagnostics.
TypeScript, both counting runs and Node all exited 2 with the same 17,607
bytes on stdout and empty stderr.

The [experiment](evidence/branch-hints.json.gz) added a standard
`metadata.code.branch_hint` custom section before the code. Removing
that one section recovered the original bytes. I used the counter on
the instruction immediately after each conditional. It counts the true
path for `if` and the false path for `br_if`. A branch target can have
other predecessors, so the count at the target itself is unreliable.
I checked both directions with a small module that took the true path
three times in four for `if` and once in four for `br_if`. I decoded the
result with wtime and checked every function, offset and direction.

| Selection | Observed sites | Hinted sites | Visits to hinted sites | Section bytes |
|---|---:|---:|---:|---:|
| At least 100 visits and 95% in one direction | 22,035 | 9,869 | 161,822,435 | 41,451 |
| At least 5,000 visits and 99% in one direction | 22,035 | 2,488 | 124,845,229 | 10,895 |

Did V8 use the information? For this diagnostic I forced TurboFan and
disabled inlining with `--no-liftoff --no-wasm-inlining`. On `--version`
V8 compiled the same 84 bodies. For the two selections the generated
code changed size in 34 and 14 functions respectively. All of these
functions had hints. Repeating the original module or disabling branch
hinting on the first variant restored every original function size.
I checked the full training output again with both variants. The archive
includes the reader, encoder and test case. The timing runs use normal
V8 tiering and inlining unless explicitly labeled.

### Testing V8 startup and Binaryen options

Launching a worker while the main thread loads the Wasm module might hide
some startup time. A [small error case](evidence/worker-screen.json.gz)
gave a balanced ratio of 0.853 (0.766–1.047) over 24 rounds with two
warmups. Identical launches gave 0.921 (0.792–1.298). System noise made
this inconclusive.

I compared the launchers and Binaryen passes on Contracts and Client
Runtime with [12 new rounds](evidence/v8-combine.json.gz), one warmup
and seed 418604. The [build inputs](evidence/v8-options.json.gz) include
the launcher patches, test case, optimizer flags and input and output
hashes. The reference is the existing launcher with the prepared wasm32
module optimized at `-O3` and one checker. The ratios combine forward and
reverse order as above.

| Change | Contracts | Client Runtime | Overall | 95% resampling interval |
|---|---:|---:|---:|---:|
| Start worker while compiling on the main thread (`overlap`) | 0.992 | 0.994 | 0.993 | 0.835–1.054 |
| Also use asynchronous compilation (`parallel`) | 0.979 | 0.966 | 0.972 | 0.891–1.041 |
| `-O4` with global effect analysis (`effect32`) | 0.940 | 1.034 | 0.986 | 0.899–1.063 |
| Also tune inlining of loops and conditionals (`loop32`) | 0.961 | 1.044 | 1.002 | 0.932–1.048 |
| Optimize for size with `-Os` (`32small`) | 0.962 | 1.034 | 0.997 | 0.850–1.131 |
| Keep memory64 (`optimized`) | 1.179 | 1.100 | 1.139 | 0.987–1.192 |
| Identical reference command (`aa`) | 1.017 | 1.005 | 1.011 | 0.943–1.036 |

The settings that helped Contracts often cost time on Client Runtime.
I kept the simpler launcher and `-O3`. These screens cannot establish a
lead over the other compilers.

```sh
python3 -B docs/speed/analyze.py docs/speed/evidence/v8-combine.json.gz parallel wasm32 --balanced --control aa
python3 -B docs/speed/analyze.py docs/speed/evidence/v8-combine.json.gz effect32 wasm32 --balanced
```
