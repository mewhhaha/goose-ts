# ts-goose

**A faster `tsc`, written in [Goose](https://github.com/aardappel/goose) and compiled through WebAssembly.**

ts-goose is an experiment: how fast can TypeScript 7 get when its own compiler, written in Go, is translated to Goose?
[`tools/port`](tools/port/README.md) translates it, [`goosew`](https://github.com/mewhhaha/goose-to-wasm) compiles the result
to WebAssembly, and [`wtime-aot`](https://github.com/mewhhaha/wtime) turns that into a Linux executable. It should report
exactly what `tsc` reports, and it matches TypeScript 7.1.2 on [all 14,230 of its test programs](docs/usage.md#conformance).

## Use it

Download the [latest release](https://github.com/mewhhaha/ts-goose/releases/latest) for Linux x86-64. It takes the arguments of
`tsc`:

```sh
ts-goose -p path/to/tsconfig.json --noEmit
```

Add `--check-cache DIR` in front, and later runs check only what an edit can affect.
[More on that, on what is missing, and how to build it](docs/usage.md)

## Speed

Full checks of the projects in [T3 Code](https://github.com/pingdotgg/t3code), from start to exit.

<!-- speed:checks -->
<p>
<img width="49%" src="docs/speed/contracts.svg" alt="Full check of packages/contracts: tsc-rs 0.11 s, ts-rattle 0.12 s, ts-goose 0.14 s, tsrs 0.21 s, bun check 0.26 s, tsc 1.01 s">
<img width="49%" src="docs/speed/shared.svg" alt="Full check of packages/shared: tsc-rs 0.16 s, ts-rattle 0.16 s, ts-goose 0.17 s, tsrs 0.28 s, bun check 0.34 s, tsc 1.13 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Full check of packages/client-runtime: ts-goose 0.32 s, tsc-rs 0.32 s, ts-rattle 0.36 s, tsrs 0.67 s, bun check 0.84 s, tsc 2.87 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Full check of apps/mobile: tsc-rs 0.54 s, ts-goose 0.56 s, ts-rattle 0.58 s, tsrs 1.05 s, bun check 1.10 s, tsc 4.32 s">
<img width="49%" src="docs/speed/web.svg" alt="Full check of apps/web: ts-rattle 0.93 s, tsc-rs 0.97 s, ts-goose 1.04 s, tsrs 1.72 s, bun check 1.85 s, tsc 6.15 s">
<img width="49%" src="docs/speed/server.svg" alt="Full check of apps/server: ts-rattle 1.17 s, tsc-rs 1.20 s, ts-goose 1.34 s, tsrs 1.59 s, bun check 2.42 s, tsc 9.65 s">
</p>

<sub>tsc 7.1.2, ts-goose 7.1-23, tsc-rs 0.9.1, ts-rattle 8b3c354, tsrs 7.1.0, bun check 1.5.0. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.30GHz, 4 threads. 2026-12-27.</sub>
<!-- /speed:checks -->

All tools do the same work: the Effect plugin is off, because some rewrites also check its rules and `tsc` does not. For tools with a
`--fast` mode, the chart has the faster of their two modes. ts-rattle has no release, so this is
[its Rust version](https://github.com/pingdotgg/ts-rattle/tree/rusty-rattle), built here and optimized with runs on some of these projects.
[tsz](https://github.com/tsz-org/tsz) 0.1.75 is not in the charts, because it did not finish the smallest project in two minutes.

## WebAssembly in V8 and wtime-aot

The same check by the same WebAssembly, run by V8 in Node.js and compiled ahead of time by `wtime-aot`.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="ts-goose on packages/contracts: wtime-aot, release 0.15 s, wtime-aot, 1 process 0.64 s, V8, 1 process 1.99 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="ts-goose on packages/shared: wtime-aot, release 0.20 s, wtime-aot, 1 process 0.79 s, V8, 1 process 2.31 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="ts-goose on packages/client-runtime: wtime-aot, release 0.34 s, wtime-aot, 1 process 1.81 s, V8, 1 process 4.57 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="ts-goose on apps/mobile: wtime-aot, release 0.61 s, wtime-aot, 1 process 3.02 s, V8, 1 process 7.49 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="ts-goose on apps/web: wtime-aot, release 0.94 s, wtime-aot, 1 process 4.46 s, V8, 1 process 10.3 s">
</p>

<sub>ts-goose 7.1-23, V8 14.6.202.34 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.30GHz, 4 threads. 2026-12-27.</sub>
<!-- /speed:wasm -->

V8 compiles the module during each run, and that time counts. The release also uses four processes and starts with the
standard library already checked, which V8 can't do. `apps/server` is missing, because it needs more memory than V8 gives a module.

[How to measure this again](docs/speed/bench.py)

## Prior art

- [TypeScript 7](https://github.com/microsoft/TypeScript): Microsoft's own compiler in Go, which ts-goose is translated from.
- [tsc-rs](https://github.com/pingdotgg/ts-rust): a port of it to Rust.
- [ts-rattle](https://github.com/pingdotgg/ts-rattle): tsc-rs, ported on to Rattle.
- [tsrs](https://github.com/oxc-project/tsrs): another port to Rust, by the Oxc project.
- [`bun check`](https://bun.com): the type checker in Bun.
- [tsz](https://github.com/tsz-org/tsz): a compiler written anew in Rust.
- [Goose](https://github.com/aardappel/goose): the language that ts-goose is written in.

## More

[Use and build](docs/usage.md) · [Releases](docs/releases.md) · [How the translation works](tools/port/README.md) ·
[The earlier handwritten compiler](docs/first-compiler.md)

## License

[MIT](LICENSE), except that `tools/port/upstream` contains parts of TypeScript, which is under the
[Apache License 2.0](tools/port/upstream/LICENSE). A built compiler contains TypeScript and its library files, so keep the license
and notices that come with it when you pass it on.
