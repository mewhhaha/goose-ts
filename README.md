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
<img width="49%" src="docs/speed/contracts.svg" alt="Full check of packages/contracts: tsc-rs 0.14 s, ts-rattle 0.15 s, ts-goose 0.17 s, tsrs 0.29 s, bun check 0.31 s, tsc 1.25 s">
<img width="49%" src="docs/speed/shared.svg" alt="Full check of packages/shared: tsc-rs 0.19 s, ts-rattle 0.20 s, ts-goose 0.22 s, tsrs 0.30 s, bun check 0.38 s, tsc 1.35 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Full check of packages/client-runtime: ts-goose 0.36 s, tsc-rs 0.39 s, ts-rattle 0.42 s, tsrs 0.67 s, bun check 1.09 s, tsc 3.06 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Full check of apps/mobile: ts-goose 0.64 s, tsc-rs 0.66 s, ts-rattle 0.69 s, tsrs 1.30 s, bun check 1.41 s, tsc 4.82 s">
<img width="49%" src="docs/speed/web.svg" alt="Full check of apps/web: tsc-rs 1.04 s, ts-goose 1.06 s, ts-rattle 1.08 s, tsrs 1.73 s, bun check 2.01 s, tsc 6.51 s">
<img width="49%" src="docs/speed/server.svg" alt="Full check of apps/server: tsc-rs 1.81 s, ts-rattle 1.87 s, ts-goose 1.96 s, tsrs 2.65 s, bun check 3.59 s, tsc 13.9 s">
</p>

<sub>tsc 7.1.2, ts-goose 7.1-29, tsc-rs 0.9.1, ts-rattle 8b3c354, tsrs 7.1.0, bun check 1.5.0. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.10GHz, 4 threads. 2026-12-28.</sub>
<!-- /speed:checks -->

All tools do the same work: the Effect plugin is off, because some rewrites also check its rules and `tsc` does not. `composite`,
which T3 Code sets in `apps/web`, is off too. With it on, a full check there takes 1.1 s with ts-goose, 1.2 s with tsc-rs, 1.3 s
with ts-rattle and 7.7 s with `tsc`. For tools with a `--fast` mode, the chart has the faster of their two modes. ts-rattle has no
release, so this is [its Rust version](https://github.com/pingdotgg/ts-rattle/tree/rusty-rattle), built here and optimized with runs
on some of these projects.
[tsz](https://github.com/tsz-org/tsz) 0.1.75 is not in the charts, because it did not finish the smallest project in two minutes.

## Speed as WebAssembly

The same checks by compilers that run as WebAssembly. V8 (in Node.js) can run all of them. `wtime-aot` compiles ts-goose ahead
of time, which is how it is released.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="WebAssembly on packages/contracts: ts-goose, release 0.16 s, ts-goose, wtime-aot 0.78 s, tsrs, V8 1.40 s, tsc-rs, V8 1.73 s, ts-goose, V8 2.51 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="WebAssembly on packages/shared: ts-goose, release 0.22 s, ts-goose, wtime-aot 0.88 s, tsrs, V8 1.82 s, tsc-rs, V8 1.90 s, ts-goose, V8 2.82 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="WebAssembly on packages/client-runtime: ts-goose, release 0.41 s, ts-goose, wtime-aot 2.36 s, tsrs, V8 3.25 s, tsc-rs, V8 4.02 s, ts-goose, V8 5.97 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="WebAssembly on apps/mobile: ts-goose, release 0.62 s, ts-goose, wtime-aot 3.97 s, tsrs, V8 4.90 s, tsc-rs, V8 6.05 s, ts-goose, V8 9.41 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="WebAssembly on apps/web: ts-goose, release 0.99 s, ts-goose, wtime-aot 5.59 s, tsrs, V8 7.85 s, tsc-rs, V8 8.33 s, ts-goose, V8 13.2 s">
</p>

<sub>ts-goose 7.1-29, tsrs 7.1.0, tsc-rs 0.9.1, V8 14.6.202.34 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). Intel(R) Xeon(R) Processor @ 2.10GHz, 4 threads. 2026-12-28.</sub>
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
