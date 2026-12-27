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

Seconds from start to exit with `--noEmit`, on 4 cores, December 25, 2026, both measured in one session with release 7.1-16.
`tsc` is the native one of TypeScript 7.1.2. It keeps a `.tsbuildinfo` file, and ts-goose its cache. The projects are those
of T3 Code.

| Project | Check | `tsc` | ts-goose |
| --- | --- | ---: | ---: |
| `packages/shared` | full | 0.91 | 0.27 |
| | unchanged | 0.206 | 0.005 |
| | after an edit | 0.247 | 0.010 |
| `packages/client-runtime` | full | 1.95 | 0.52 |
| | unchanged | 0.264 | 0.006 |
| | after an edit | 0.409 | 0.018 |
| `apps/mobile` | full | 3.15 | 0.83 |
| | unchanged | 0.693 | 0.017 |
| | after an edit | 0.932 | 0.042 |
| `apps/web` | full | 5.07 | 1.46 |
| | unchanged | 1.059 | 0.019 |
| | after an edit | 6.40 | 0.045 |

Each edit adds a constant inside a random function, 12 per project, and the numbers are medians. Before each one, ts-goose
had the time to finish its work in the background. `tools/port/bench.py` measures this.

An earlier version of this page also compared ts-goose with [tsc-rs](https://www.npmjs.com/package/tsc-rs) and
[ts-rattle](https://github.com/pingdotgg/ts-rattle), and said that ts-goose is faster on all these projects. That was wrong:
on most of them tsc-rs also checked the rules of Effect, which ts-goose does not have. New times with the same work for all
will follow.

The processes of a check share all types ([how](tools/port/README.md#speed-of-a-run)). Small programs
are fast, because the executable starts with the standard library already parsed and checked: a two-line file takes 0.01 s,
and `tsc` needs 0.2 s. A full check that finds a circular type starts over without sharing and takes about a third longer.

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
