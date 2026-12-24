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

Seconds from start to exit with `--noEmit`, on 4 cores, December 24, 2026. `tsc` is the native one of TypeScript 7.1.2.
[tsc-rs](https://www.npmjs.com/package/tsc-rs) is version 0.9.0 with `--fast`. Both keep a `.tsbuildinfo` file, and
ts-goose its cache. The projects are those of T3 Code.

| Project | Check | `tsc` | tsc-rs | ts-goose |
| --- | --- | ---: | ---: | ---: |
| `packages/shared` | full | 1.02 | 0.30 | 1.40 |
| | unchanged | 0.204 | 0.060 | 0.034 |
| | after an edit | 0.244 | 0.073 | 0.103 |
| `packages/client-runtime` | full | 2.05 | 0.67 | 2.48 |
| | unchanged | 0.272 | 0.087 | 0.049 |
| | after an edit | 0.654 | 0.180 | 0.234 |
| `apps/mobile` | full | 3.82 | 0.95 | 4.22 |
| | unchanged | 0.712 | 0.213 | 0.176 |
| | after an edit | 2.59 | 0.762 | 0.363 |
| `apps/web` | full | 5.41 | 1.98 | 6.20 |
| | unchanged | 1.10 | 0.299 | 0.201 |
| | after an edit | 5.94 | 1.99 | 0.346 |

The edits add a declaration inside random functions, 12, 10, 6 and 7 in this order, and the numbers are medians. The
slowest edit took ts-goose 2.2 s, tsc-rs 2.1 s and `tsc` 8.6 s, all in `apps/web`. tsc-rs reported 3 errors there that
`tsc` does not. `tools/port/bench.py` measures this.

Full checks are where ts-goose is behind: 1.1 to 1.4 times slower than `tsc`, and 3 to 5 times slower than tsc-rs.
Loading takes about as long as in `tsc`; the rest is checking. Small programs are fast, because the executable starts
with the standard library already parsed and checked: a two-line file takes 0.01 s, and `tsc` needs 0.2 s.

ts-rattle has no release to run here. Its authors report full checks 3.5 times faster than TypeScript 7.1.2, and 6.5 times
with `--fast`, on 8 cores. ts-goose is slower than that.

## Releases

Releases are named after TypeScript's version and a counter: 7.1-1, 7.1-2 and so on. Each has the executable for Linux
x86-64 and the `ts-goose` script. To make one, run the conformance tests, then start the `Release` workflow on `main`
with the next version. It builds everything from source with pinned tools and runs the short checks before it publishes.

## Work on it

- [`tools/port/README.md`](tools/port/README.md) explains the translator, its memory model and the changes to upstream.
- [`docs/first-compiler.md`](docs/first-compiler.md) covers the earlier handwritten compiler in `src/`, which still
  provides ts-rust compatibility and Effect diagnostics.

## License

The code in this repository is under the [MIT license](LICENSE), except that `tools/port/upstream` contains parts of
TypeScript, which is under the [Apache License 2.0](tools/port/upstream/LICENSE). A built compiler contains TypeScript
and its library files. `build.sh` puts TypeScript's license and notices next to it, and they must stay with copies that
you pass on.
