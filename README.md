# ts-goose

ts-goose is TypeScript 7.1.2 compiled through [Goose](https://github.com/mewhhaha/goose-to-wasm). `tools/port`
translates the source of TypeScript's Go compiler to Goose, `goosew` compiles that to WebAssembly and `wtime-aot` makes
a Linux x86-64 executable. It reports the same errors and writes the same files as `tsc`.

## Build it

You need Go, Python 3, and `goosew` and `wtime-aot` from the latest sibling checkouts.

```sh
git clone --depth 1 --branch v7.1.2 https://github.com/microsoft/TypeScript ../TypeScript-7.1.2
GOOSEW=../goose-to-wasm/build/bin/goosew WTIME_AOT=../wtime/build/wtime-aot \
  sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/port
```

The build takes about a minute and writes about 14 MB of Goose to `build/port/goose`. That source is not in the
repository, because the build derives it.

## Use it

`build/port/ts-goose` takes the arguments of `tsc`:

```sh
build/port/ts-goose -p path/to/tsconfig.json --noEmit
```

To check a project again and again, name a cache directory first:

```sh
build/port/ts-goose --check-cache ~/.cache/ts-goose -p path/to/tsconfig.json --noEmit
```

An unchanged project then repeats its result. After an edit, ts-goose checks only what the edit can affect and prints the
same errors as a full check. For that it keeps each project, with its parsed files, in an executable in that directory.
These take about 200 to 700 MB each, and it writes them after it has printed the result. Delete the directory to start over.

These parts of `tsc` are missing: `--build`, `--watch`, `--init`, `--help`, `--showConfig`, `--explainFiles`,
`--traceResolution` and the profiling options. They end with an error. Incremental and composite projects are checked in
full, without a `.tsbuildinfo` file, and there is no language server.

The executable runs in a sandbox. `ts-goose` is a script that gives it access to files, worker processes and the color
variables of the terminal. [`tools/port/build.sh`](tools/port/build.sh) shows how to give it less.

## Conformance

`tools/conform.py` compares exit code, diagnostics and stderr with TypeScript 7.1.2 on the test inputs of TypeScript
commit `c3bd12d888b86f676718b16e64d7d2abcb423514`.

| Inputs | Exact matches |
| --- | ---: |
| Standalone files | 10,893 of 10,893 |
| Multi-file tests | 3,337 of 3,337 |

In 18 of these the output names a library file. `tsc` prints the folder it is installed in and ts-goose prints
`bundled:///libs`, so the comparison leaves out that folder and the order it gives to those lines. It covers checking with `--noEmit`. Written files were
compared on 400 inputs and were identical. The five [T3 Code](https://github.com/pingdotgg/t3code) projects below also
give identical output.

## Speed

Seconds from start to exit with `--noEmit`, on 4 cores, December 25, 2026. `tsc` is the native one of TypeScript 7.1.2.
[tsc-rs](https://www.npmjs.com/package/tsc-rs) is version 0.9.0 with `--fast`. Both keep a `.tsbuildinfo` file, and
ts-goose its cache. The projects are those of T3 Code.

| Project | Check | `tsc` | tsc-rs | ts-goose |
| --- | --- | ---: | ---: | ---: |
| `packages/shared` | full | 1.02 | 0.34 | 0.32 |
| | unchanged | 0.200 | 0.060 | 0.014 |
| | after an edit | 0.246 | 0.072 | 0.028 |
| `packages/client-runtime` | full | 2.72 | 0.86 | 0.61 |
| | unchanged | 0.274 | 0.084 | 0.016 |
| | after an edit | 0.344 | 0.115 | 0.043 |
| `apps/mobile` | full | 4.26 | 1.09 | 1.05 |
| | unchanged | 0.795 | 0.213 | 0.042 |
| | after an edit | 1.40 | 0.844 | 0.127 |
| `apps/web` | full | 5.95 | 2.44 | 1.70 |
| | unchanged | 1.25 | 0.302 | 0.054 |
| | after an edit | 7.77 | 2.52 | 0.505 |

The edits add a declaration inside random functions, 12, 12, 8 and 7 in this order, and the numbers are medians. The
slowest edit took ts-goose 1.1 s, tsc-rs 2.9 s and `tsc` 11 s, all in `apps/web`. tsc-rs reported 3 errors there that
`tsc` does not. `tools/port/bench.py` measures this.

Full checks take about a quarter to a third as long as with `tsc`. Against tsc-rs, `apps/web` and
`packages/client-runtime` take 30% less time. `apps/mobile` and `packages/shared` take about 5% less, which is within what
the times vary. The processes of a check share all types ([how](tools/port/README.md#speed-of-a-run)). Small programs are
fast, because the executable starts with the standard library already parsed and checked: a two-line file takes 0.01 s, and
`tsc` needs 0.2 s. A full check that finds a circular type starts over without sharing and takes about a third longer.

ts-rattle has no release to run here. Its authors report full checks 3.5 times faster than TypeScript 7.1.2, and 6.5 times
with `--fast`, on 8 cores. ts-goose is slower than that.

## Releases

Releases are named after TypeScript's version and a counter: 7.1-1, 7.1-2 and so on. Each has the executable for Linux
x86-64 and the `ts-goose` script. It needs a processor with AVX2, which most have since 2013. By mistake, 7.1-1, 7.1-2,
7.1-4 and 7.1-6 to 7.1-8 also need AVX-512.

Do not use 7.1-14. Its processes share one checker, and one of them could use a type before another had finished it, so in
rare cases a check could miss an error. No run has shown this. 7.1-13 and the releases after 7.1-14 do not have the fault.

To make a release, run the conformance tests, then start the `Release` workflow on `main` with the next version. It
builds everything from source with pinned tools and runs the short checks before it publishes.

## Work on it

- [`tools/port/README.md`](tools/port/README.md) explains the translator, its memory model and the changes to upstream.
- [`docs/first-compiler.md`](docs/first-compiler.md) covers the earlier handwritten compiler in `src/`, which still
  provides ts-rust compatibility and Effect diagnostics.

## License

The code in this repository is under the [MIT license](LICENSE), except that `tools/port/upstream` contains parts of
TypeScript, which is under the [Apache License 2.0](tools/port/upstream/LICENSE). A built compiler contains TypeScript
and its library files. `build.sh` puts TypeScript's license and notices next to it, and they must stay with copies that
you pass on.
