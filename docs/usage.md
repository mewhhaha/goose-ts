# Use and build ts-goose

## Check a project again and again

Name a cache directory first:

```sh
build/port/ts-goose --check-cache ~/.cache/ts-goose -p path/to/tsconfig.json --noEmit
```

An unchanged project then repeats its result. After an edit, ts-goose checks only what the edit can affect and prints
the same errors as a full check. For that it keeps each project, with its parsed files, in an executable in that
directory. In the background, it then checks the project once more and keeps the types as well, in a second executable.
Later runs start from that one, and check again only the statements that a change can reach. If an edit imports a file
that was not in the program or adds to the global scope, the first executable does the work, which takes longer. For the
T3 Code projects the two together take 430 MB to 1.8 GB on disk, and making the second one keeps one core busy for one to
five seconds. That happens again after four changed files, or when a check took more than 60 ms. Delete the directory to
start over.

A check needs about a third longer when it finds a circular type, because it starts over without sharing types between its
processes. [How a run works](../tools/port/README.md#speed-of-a-run)

## What is missing

These parts of `tsc` are missing: `--build`, `--watch`, `--init`, `--help`, `--showConfig`, `--explainFiles`,
`--traceResolution` and the profiling options. They end with an error. Incremental and composite projects are checked in
full, without a `.tsbuildinfo` file, and there is no language server.

The executable runs in a sandbox. `ts-goose` is a script that gives it access to files, worker processes and the color
variables of the terminal. [`tools/port/build.sh`](../tools/port/build.sh) shows how to give it less.

## Build it

You need Go, Python 3, and `goosew` and `wtime-aot` from the latest sibling checkouts.

```sh
git clone --depth 1 --branch v7.1.2 https://github.com/microsoft/TypeScript ../TypeScript-7.1.2
GOOSEW=../goose-to-wasm/build/bin/goosew WTIME_AOT=../wtime/build/wtime-aot \
  sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/port
```

The build takes about a minute and writes about 14 MB of Goose to `build/port/goose`. That source is not in the
repository, because the build derives it.

See [running in V8](../tools/port/README.md#running-in-v8) for the Node.js build and
[measuring full checks](speed/profile.md) for native and V8 benchmarks and profiles.

## Conformance

`tools/conform.py` compares exit code, diagnostics and stderr with TypeScript 7.1.2 on the test inputs of TypeScript
commit `c3bd12d888b86f676718b16e64d7d2abcb423514`.

| Inputs | Exact matches |
| --- | ---: |
| Standalone files | 10,893 of 10,893 |
| Multi-file tests | 3,337 of 3,337 |

In 18 of these the output names a library file. `tsc` prints the folder it is installed in and ts-goose prints
`bundled:///libs`, so the comparison leaves out that folder and the order it gives to those lines. It covers checking with `--noEmit`. Written files were
compared on 400 inputs and were identical. Five projects of
[T3 Code](https://github.com/pingdotgg/t3code) also give identical output.
