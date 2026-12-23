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

To repeat the result of an unchanged project, name a cache directory first:

```sh
build/port/ts-goose --check-cache ~/.cache/ts-goose -p path/to/tsconfig.json --noEmit
```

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

Seconds from start to exit with `--noEmit`, on 4 cores, against the native `tsc` of TypeScript 7.1.2. December 23, 2026,
medians, or the better of two runs for the last three projects.

| Input | `tsc` | ts-goose | ts-goose, unchanged repeat |
| --- | ---: | ---: | ---: |
| A two-line file | 0.206 | 0.012 | 0.003 |
| T3 `packages/shared` | 1.41 | 2.33 | 0.027 |
| T3 `packages/client-runtime` | 2.92 | 5.13 | 0.038 |
| T3 `apps/mobile` | 4.31 | 7.67 | 0.115 |
| T3 `apps/web` | 6.29 | 10.6 | 0.117 |
| T3 `apps/server` | 14.2 | 20.8 | 0.110 |

Small programs are fast because the executable starts with the standard library already parsed and checked. A repeat is
fast because it only confirms that no input changed. After any change the whole project is checked again, and there
ts-goose is about 1.5 to 1.8 times slower than `tsc`.

## Work on it

- [`tools/port/README.md`](tools/port/README.md) explains the translator, its memory model and the changes to upstream.
- [`docs/first-compiler.md`](docs/first-compiler.md) covers the earlier handwritten compiler in `src/`, which still
  provides ts-rust compatibility and Effect diagnostics.

## License

The code in this repository is under the [MIT license](LICENSE), except that `tools/port/upstream` contains parts of
TypeScript, which is under the [Apache License 2.0](tools/port/upstream/LICENSE). A built compiler contains TypeScript
and its library files. `build.sh` puts TypeScript's license and notices next to it, and they must stay with copies that
you pass on.
