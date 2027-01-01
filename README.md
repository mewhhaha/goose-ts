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
<img width="49%" src="docs/speed/contracts.svg" alt="Native medians for packages/contracts: ts-goose 0.16 s, tsc-rs 0.16 s, ts-rattle (Rust) 0.21 s, tsrs 0.36 s, tsc 1.53 s">
<img width="49%" src="docs/speed/shared.svg" alt="Native medians for packages/shared: ts-goose 0.20 s, tsc-rs 0.22 s, ts-rattle (Rust) 0.28 s, tsrs 0.38 s, tsc 1.57 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Native medians for packages/client-runtime: ts-goose 0.36 s, tsc-rs 0.45 s, ts-rattle (Rust) 0.55 s, tsrs 0.91 s, tsc 3.47 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Native medians for apps/mobile: ts-goose 0.69 s, tsc-rs 0.82 s, ts-rattle (Rust) 1.01 s, tsrs 1.69 s, tsc 6.19 s">
<img width="49%" src="docs/speed/web.svg" alt="Native medians for apps/web: ts-goose 1.12 s, tsc-rs 1.28 s, ts-rattle (Rust) 1.60 s, tsrs 2.42 s, tsc 8.39 s">
<img width="49%" src="docs/speed/server.svg" alt="Native medians for apps/server: ts-goose 1.93 s, tsc-rs 2.18 s, ts-rattle (Rust) 2.71 s, tsrs 3.41 s, tsc 18.1 s">
</p>

<sub>ts-goose 7881e79, ts-rattle (Rust) 8b3c354, tsc-rs 0.9.1, tsrs 7.1.0, tsc 7.1.2. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). AMD EPYC 7763 64-Core Processor, 4 vCPUs. 2027-01-01.</sub>
<!-- /speed:checks -->

### WebAssembly on V8

Each run starts Node.js and compiles the module. ts-goose uses a [prepared wasm32 build](tools/port/README.md#running-in-v8).
It and both builds of [tsc-rs](https://github.com/pingdotgg/ts-rust/tree/main/npm/wasm) use `--singleThreaded`.
[tsrs](https://github.com/oxc-project/tsrs/tree/main/npm/tsrs-wasm) uses `--fast`. ts-rattle has no V8 target.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="V8 medians for packages/contracts: ts-goose 1.24 s, tsc-rs (speed) 1.42 s, tsrs 1.61 s, tsc-rs (size) 1.64 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="V8 medians for packages/shared: ts-goose 1.57 s, tsc-rs (speed) 1.75 s, tsrs 2.09 s, tsc-rs (size) 2.13 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="V8 medians for packages/client-runtime: ts-goose 2.38 s, tsc-rs (speed) 2.62 s, tsc-rs (size) 3.30 s, tsrs 3.45 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="V8 medians for apps/mobile: ts-goose 4.11 s, tsc-rs (speed) 4.39 s, tsc-rs (size) 5.53 s, tsrs 5.71 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="V8 medians for apps/web: ts-goose 6.32 s, tsc-rs (speed) 6.51 s, tsc-rs (size) 8.20 s, tsrs 9.40 s">
<img width="49%" src="docs/speed/wasm-server.svg" alt="V8 medians for apps/server: tsc-rs (speed) 9.46 s, ts-goose 9.83 s, tsc-rs (size) 12.0 s, tsrs 13.7 s">
</p>

<sub>ts-goose 7881e79, tsc-rs ab2e8c3, tsrs 7.1.0, V8 14.6.202.34-node.59 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). AMD EPYC 7763 64-Core Processor, 4 vCPUs. 2027-01-01.</sub>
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
