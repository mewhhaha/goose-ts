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

Full checks of [T3 Code](https://github.com/pingdotgg/t3code), from process start to exit. Bars show the median of six
runs after one warmup. Lines span the middle 50% of times. Each shuffled round is followed by its reverse.
Close results can change order on this VM.

Every command matched TypeScript 7.1.2's file order, diagnostics and exit status, including the `TS2322` on Server.
The Effect plugin, emit, incremental and composite builds were off.

### Native

ts-goose uses `wtime-aot` and a prepared standard library. Both builds of ts-rattle, tsc-rs and tsrs use
`--fast --checkers 4`. The [Rust branch](https://github.com/pingdotgg/ts-rattle/tree/rusty-rattle) was trained on some of these projects.

<!-- speed:checks -->
<p>
<img width="49%" src="docs/speed/contracts.svg" alt="Native medians for packages/contracts: ts-rattle 0.27 s, ts-goose 0.29 s, ts-rattle (Rust) 0.30 s, tsc-rs 0.30 s, tsrs 0.48 s, tsc 2.83 s">
<img width="49%" src="docs/speed/shared.svg" alt="Native medians for packages/shared: ts-rattle 0.36 s, ts-rattle (Rust) 0.37 s, ts-goose 0.38 s, tsc-rs 0.43 s, tsrs 0.55 s, tsc 2.92 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Native medians for packages/client-runtime: tsc-rs 0.67 s, ts-rattle 0.71 s, ts-rattle (Rust) 0.71 s, ts-goose 0.77 s, tsrs 1.55 s, tsc 7.10 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Native medians for apps/mobile: ts-goose 1.30 s, ts-rattle 1.44 s, tsc-rs 1.53 s, ts-rattle (Rust) 1.58 s, tsrs 2.60 s, tsc 12.8 s">
<img width="49%" src="docs/speed/web.svg" alt="Native medians for apps/web: tsc-rs 2.37 s, ts-goose 2.42 s, ts-rattle 2.44 s, ts-rattle (Rust) 2.46 s, tsrs 3.78 s, tsc 18.3 s">
<img width="49%" src="docs/speed/server.svg" alt="Native medians for apps/server: ts-goose 5.11 s, ts-rattle 5.12 s, ts-rattle (Rust) 5.48 s, tsc-rs 5.94 s, tsrs 7.56 s, tsc 41.6 s">
</p>

<sub>ts-goose ed6277c, ts-rattle 7816fdb, ts-rattle (Rust) 8b3c354, tsc-rs 0.9.1, tsrs 7.1.0, tsc 7.1.2. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). INTEL(R) XEON(R) PLATINUM 8573C, 4 vCPUs. 2026-12-30.</sub>
<!-- /speed:checks -->

### WebAssembly on V8

Each run starts Node.js and compiles the module. ts-goose uses a [prepared wasm32 build](tools/port/README.md#running-in-v8).
It and both builds of [tsc-rs](https://github.com/pingdotgg/ts-rust/tree/main/npm/wasm) use `--singleThreaded`.
[tsrs](https://github.com/oxc-project/tsrs/tree/main/npm/tsrs-wasm) uses `--fast`. ts-rattle has no V8 target.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="V8 medians for packages/contracts: tsrs 2.37 s, tsc-rs (size) 2.41 s, ts-goose 2.49 s, tsc-rs (speed) 2.58 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="V8 medians for packages/shared: tsrs 3.01 s, tsc-rs (speed) 3.14 s, tsc-rs (size) 3.15 s, ts-goose 3.23 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="V8 medians for packages/client-runtime: tsc-rs (speed) 4.50 s, tsc-rs (size) 4.87 s, ts-goose 5.01 s, tsrs 5.25 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="V8 medians for apps/mobile: tsc-rs (speed) 7.46 s, tsc-rs (size) 8.48 s, tsrs 8.54 s, ts-goose 9.23 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="V8 medians for apps/web: tsc-rs (speed) 11.1 s, tsc-rs (size) 13.1 s, ts-goose 13.9 s, tsrs 14.2 s">
<img width="49%" src="docs/speed/wasm-server.svg" alt="V8 medians for apps/server: tsc-rs (speed) 15.9 s, tsc-rs (size) 18.9 s, tsrs 20.2 s, ts-goose 22.0 s">
</p>

<sub>ts-goose ed6277c, tsc-rs ab2e8c3, tsrs 7.1.0, V8 14.6.202.34-node.59 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). INTEL(R) XEON(R) PLATINUM 8573C, 4 vCPUs. 2026-12-30.</sub>
<!-- /speed:wasm -->

[Measurements and controls](docs/speed/experiments.md) · [Reproduce the charts](docs/speed/reproduce.md#readme-charts) ·
[Profiling tools](docs/speed/profile.md)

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
