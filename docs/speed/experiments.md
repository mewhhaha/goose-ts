# Profiling full TypeScript checks

## Pilot results

These are exploratory runs. Lower ratios mean less elapsed time.
The native comparator here is the **Rust branch** used in the existing
charts. The current Rattle implementation is a separate build.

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
python3 -B docs/speed/analyze.py docs/speed/evidence/pilot-v8.json.gz wasm32 tsrs --balanced
```

Combining the two orders before taking the median gives 0.928
(0.864–1.002) on native. The identical-command check below motivates using
this estimate for fresh runs. Do not select an estimator by which tool wins.

## What changed

- Dense function tags give the Wasm switch a shorter path. On Server,
  dispatch to a node predicate still ran 15,166,993 times. The corresponding
  block visits fell from 176,872,211 to 112,701,089. Total counted Wasm
  instructions fell 0.43%. These are repeated single-checker counts.
- One V8 worker owns its memory. It can update a word locally instead of
  invoking JavaScript for compare-and-swap. Native builds keep atomic operations.
- The previous memory layout overflowed on Server with default checker settings.
  At exit the working module used 2,880,495,088 bytes in its word array,
  19.1 MiB beyond the old usable capacity. The memory64 layout with 512 MiB
  strides and a 10 GiB word reservation reproduced the reference error in
  checked and release builds. The 2 GiB wasm32 variant needs the explicit
  single-checker mode on this project. A failed check is never a timing.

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
116 library declarations against the 7.1.2 originals. For the compressed
tsc-rs Wasm builds I checked the source declarations used by the build.
The same diagnostics and file list on these projects do not imply that
two versions of TypeScript agree on all programs.

The guest reports an Intel Xeon Platinum 8573C, Linux 6.18.64 on KVM, a 16 GiB
memory limit and a four-CPU quota. Runs used logical CPUs 0, 1, 2 and 4
and `GOMAXPROCS=4`. Other build jobs were stopped for the timed comparisons.
Each block contains a random order of commands and the reverse order.
For the final comparisons I specified two warmups followed by 24 measured
rounds, CLI wall time as the primary metric and `analyze.py --balanced` as
the primary estimate. Each project's estimate is the median on the log scale
after averaging the two log ratios in each block. Overall results give the
six projects equal weight using the geometric mean. The 95% intervals
describe repeatability on these projects and this machine. The per-project
intervals use binomial ranks. For the mean the plan is to resample 12 blocks
independently within each project 10,000 times.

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

## Build inputs

| Component | Input |
|---|---|
| Original ts-goose | `00a312a5a87ca114bf873140441c447a159ef283` |
| goose-to-wasm main | `1fe852d4086bb53baea5d23bbefdb7d498078a5a` |
| wtime main | `a922774326c8887908fd5cc28c7e7c88b0ef06fc` |
| wtime for native profiling | [PR 141](https://github.com/mewhhaha/wtime/pull/141), `c03fc2ac40ce50ad01ee8ecfb55795c41303fe09` |
| TypeScript sources | `715a8bf8d11b6ffac48be74167ea8caefa09e7a7`, tag v7.1.2 |
| TypeScript test inputs | `c3bd12d888b86f676718b16e64d7d2abcb423514` |
| ts-rattle, main | `7816fdbcce30d89ebb68157f62fccedd50874434`, Rattle `3237c1496bb7566637d2bacf51c67d8c984d4e56` |
| ts-rattle, rusty-rattle | `8b3c3541572c84c2cc52c5ad210a009c75c7e3d9`, rustc 1.95.0 |
| tsc-rs | 0.9.1 native, Wasm built from `ab2e8c364a99f12d7638e897326073517b073402` |
| tsrs | 7.1.0 native and `@tsrs/wasm` |
| Node | 26.15.1 with V8 14.6.202.34-node.59 |
| Other tools | Go 1.27.5, GCC 14.2.0, Python 3.12.14, Binaryen 134 |

The native Goose build uses the repository's `tools/port/build.sh`, including
the x86-64-v3 target, huge pages, unchecked release mode and a profile
from TypeScript's own source tree. No T3 project is in that training set.
The [Rust branch of ts-rattle](https://github.com/pingdotgg/ts-rattle/tree/8b3c3541572c84c2cc52c5ad210a009c75c7e3d9)
is the one named in the original ts-goose charts. I trained this build
on the same TypeScript files, in default, single-checker and fast
four-checker modes, and prepared its standard library. The Rattle repository
provides no V8 build. V8 comparisons use the competing Wasm CLIs from
tsrs and tsc-rs. The tsc-rs builds use `scripts/wasm/build.sh` with its defaults
and with `WASM_PROFILE=release WASM_OPT=-O3`. Its Wasm CLI rejects `--fast`.

## Where time goes

Hardware counters were unavailable on this machine. I sampled the native
executable and its forks four times per project and matched instruction
addresses to the compiler's function map. The original map attributed the
compare-and-swap instruction to the previous import. The corrected map puts
the instruction 39 bytes inside `wt_word_cas`. Results use this corrected map.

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
