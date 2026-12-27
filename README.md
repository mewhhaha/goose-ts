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

An unchanged project then repeats its result. After an edit, ts-goose checks only what the edit can affect and prints
the same errors as a full check. For that it keeps each project, with its parsed files, in an executable in that
directory. In the background, it then checks the project once more and keeps the types as well, in a second executable.
Later runs start from that one, and check again only the statements that a change can reach. If an edit imports a file
that was not in the program or adds to the global scope, the first executable does the work, which takes longer. For the
projects below the two together take 430 MB to 1.8 GB on disk, and making the second one keeps one core busy for one to
five seconds. That happens again after four changed files, or when a check took more than 60 ms. Delete the directory to
start over.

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

Seconds from start to exit with `--noEmit`, on 4 cores, December 25, 2026, all measured in one session. `tsc` is the native
one of TypeScript 7.1.2. [tsc-rs](https://www.npmjs.com/package/tsc-rs) is version 0.9.0, and each number is the faster of
two modes: without options, and with `--fast --checkers 4`. ts-rattle is explained below. These three keep a `.tsbuildinfo`
file, and ts-goose its cache. The projects are those of T3 Code.

| Project | Check | `tsc` | tsc-rs | ts-rattle | ts-goose |
| --- | --- | ---: | ---: | ---: | ---: |
| `packages/shared` | full | 0.91 | 0.20 | 0.33 | 0.27 |
| | unchanged | 0.206 | 0.055 | 0.071 | 0.005 |
| | after an edit | 0.247 | 0.067 | 0.092 | 0.010 |
| `packages/client-runtime` | full | 1.95 | 0.45 | 0.75 | 0.52 |
| | unchanged | 0.264 | 0.083 | 0.096 | 0.006 |
| | after an edit | 0.409 | 0.113 | 0.148 | 0.018 |
| `apps/mobile` | full | 3.15 | 0.57 | 0.95 | 0.83 |
| | unchanged | 0.693 | 0.194 | 0.221 | 0.017 |
| | after an edit | 0.932 | 0.785 | 0.919 | 0.042 |
| `apps/web` | full | 5.07 | 2.02 | 2.08 | 1.46 |
| | unchanged | 1.059 | 0.272 | 0.334 | 0.019 |
| | after an edit | 6.40 | 2.08 | 2.33 | 0.045 |

Without a change, ts-goose is 11 to 14 times as fast as tsc-rs. After an edit it is 46 times as fast on `apps/web`, 19 times
on `apps/mobile` and 6 to 7 times on the two packages. Each edit adds a constant inside a random function, 12 per project,
and the numbers are medians. Before each one, ts-goose had the time to finish its work in the background. Edits that need the
slower way took up to 0.74 s, and up to 2.97 s with tsc-rs. These numbers are of release 7.1-16.
tsc-rs and ts-rattle report 3 errors in `apps/web` that `tsc` does not. `tools/port/bench.py` measures this.

Since then, edits that add an error or change what other files see are as quick. Medians of 12 edits each, in another session on
the same machine, with the longest in parentheses:

| Project | Edit | tsc-rs | ts-goose |
| --- | --- | ---: | ---: |
| `packages/shared` | a line with an error | 0.073 (0.09) | 0.010 (0.02) |
| | another member in an interface | 0.074 (0.10) | 0.012 (0.02) |
| `packages/client-runtime` | a line with an error | 0.116 (0.58) | 0.011 (0.03) |
| | another member in an interface | 0.304 (1.02) | 0.022 (0.37) |
| `apps/mobile` | a line with an error | 0.759 (0.78) | 0.021 (0.03) |
| | another member in an interface | 0.769 (0.97) | 0.035 (0.39) |
| `apps/web` | a line with an error | 2.451 (3.56) | 0.035 (0.24) |
| | another member in an interface | 2.334 (5.06) | 0.061 (0.47) |

Full checks are faster since then, and ts-goose now takes less time than tsc-rs on all five projects. Medians in seconds of the
code after release 7.1-22, with `--incremental false`, in turns on the same machine, December 27, 2026:

| Project | tsc-rs | ts-goose |
| --- | ---: | ---: |
| `packages/contracts` | 0.128 | 0.111 |
| `packages/shared` | 0.167 | 0.148 |
| `packages/client-runtime` | 0.367 | 0.253 |
| `apps/mobile` | 0.493 | 0.470 |
| `apps/web` | 1.443 | 0.766 |

On `apps/mobile` that is 5% less, in four sessions on this machine. On another one it was 8 to 9% less. Release 7.1-22 took
3 to 5% more than tsc-rs in the same sessions here. Again each number of tsc-rs is the faster of its two
modes, which is the one without options only on `apps/web`.

The processes of a check share all types ([how](tools/port/README.md#speed-of-a-run)). Small programs
are fast, because the executable starts with the standard library already parsed and checked: a two-line file takes 0.01 s,
and `tsc` needs 0.2 s. A full check that finds a circular type starts over without sharing and takes about a third longer.

[ts-rattle](https://github.com/pingdotgg/ts-rattle) has no release to run. The numbers are of its `rusty-rattle` branch,
the same program before it moved to its own language, built here with rustc and without the profile that its authors use. A
build of their own may be faster: they report full checks 3.5 times faster than TypeScript 7.1.2, and 6.5 times with
`--fast`, on 8 cores.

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
