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
<img width="49%" src="docs/speed/contracts.svg" alt="Full check of packages/contracts: tsc-rs 0.11 s, ts-rattle 0.12 s, ts-goose 0.13 s, tsrs 0.24 s, bun check 0.26 s, tsc 1.05 s">
<img width="49%" src="docs/speed/shared.svg" alt="Full check of packages/shared: tsc-rs 0.14 s, ts-rattle 0.15 s, ts-goose 0.15 s, tsrs 0.22 s, bun check 0.33 s, tsc 1.09 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Full check of packages/client-runtime: ts-goose 0.27 s, ts-rattle 0.30 s, tsc-rs 0.31 s, tsrs 0.63 s, bun check 0.84 s, tsc 2.43 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Full check of apps/mobile: ts-goose 0.51 s, tsc-rs 0.53 s, ts-rattle 0.55 s, bun check 1.10 s, tsrs 1.21 s, tsc 4.10 s">
<img width="49%" src="docs/speed/web.svg" alt="Full check of apps/web: ts-rattle 0.77 s, tsc-rs 0.79 s, ts-goose 0.84 s, tsrs 1.40 s, bun check 1.51 s, tsc 5.37 s">
<img width="49%" src="docs/speed/server.svg" alt="Full check of apps/server: ts-rattle 1.30 s, tsc-rs 1.38 s, ts-goose 1.46 s, tsrs 2.03 s, bun check 2.73 s, tsc 10.6 s">
</p>

<sub>tsc 7.1.2, ts-goose 7.1-28, tsc-rs 0.9.1, ts-rattle 8b3c354, tsrs 7.1.0, bun check 1.5.0. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.30GHz, 4 threads. 2026-12-28.</sub>
<!-- /speed:checks -->

All tools do the same work: the Effect plugin is off, because some rewrites also check its rules and `tsc` does not. `composite`,
which T3 Code sets in `apps/web`, is off too. With it on, a full check there takes 1.2 s with ts-goose, 1.0 s with ts-rattle, 0.9 s
with tsc-rs and 6.2 s with `tsc`. For tools with a `--fast` mode, the chart has the faster of their two modes. ts-rattle has no
release, so this is [its Rust version](https://github.com/pingdotgg/ts-rattle/tree/rusty-rattle), built here and optimized with runs
on some of these projects.
[tsz](https://github.com/tsz-org/tsz) 0.1.75 is not in the charts, because it did not finish the smallest project in two minutes.

## Speed as WebAssembly

The same checks by compilers that run as WebAssembly. V8 (in Node.js) can run all of them. `wtime-aot` compiles ts-goose ahead
of time, which is how it is released.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="WebAssembly on packages/contracts: ts-goose, release 0.13 s, ts-goose, wtime-aot 0.64 s, tsrs, V8 1.14 s, tsc-rs, V8 1.43 s, ts-goose, V8 1.98 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="WebAssembly on packages/shared: ts-goose, release 0.18 s, ts-goose, wtime-aot 0.71 s, tsrs, V8 1.49 s, tsc-rs, V8 1.53 s, ts-goose, V8 2.25 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="WebAssembly on packages/client-runtime: ts-goose, release 0.29 s, ts-goose, wtime-aot 1.83 s, tsrs, V8 2.34 s, tsc-rs, V8 3.04 s, ts-goose, V8 4.50 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="WebAssembly on apps/mobile: ts-goose, release 0.54 s, ts-goose, wtime-aot 3.28 s, tsrs, V8 4.12 s, tsc-rs, V8 5.15 s, ts-goose, V8 7.85 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="WebAssembly on apps/web: ts-goose, release 0.98 s, ts-goose, wtime-aot 4.98 s, tsrs, V8 6.74 s, tsc-rs, V8 7.18 s, ts-goose, V8 11.0 s">
</p>

<sub>ts-goose 7.1-28, tsrs 7.1.0, tsc-rs 0.9.1, V8 14.6.202.34 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.30GHz, 4 threads. 2026-12-28.</sub>
<!-- /speed:wasm -->

All use one process, except for the release: it has four here, and starts with the standard library already checked. V8 compiles the
module during each run, and that time counts. [tsrs](https://github.com/oxc-project/tsrs/tree/main/npm/tsrs-wasm) is the faster of its two
modes, and [tsc-rs](https://github.com/pingdotgg/ts-rust/tree/main/npm/wasm) the faster of a small and a fast build. `apps/server` is
missing, because ts-goose needs more memory for it than V8 gives a module. TypeScript's own
[WebAssembly package](https://www.npmjs.com/package/@typescript/typescript-wasip1-wasm) is missing too: it takes 12 seconds for
`packages/contracts`. ts-rattle and `bun check` have no WebAssembly version to run.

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
