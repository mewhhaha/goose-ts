# ts-goose

**A faster `tsc`, written in [Goose](https://github.com/aardappel/goose) and compiled through WebAssembly.**

How fast can TypeScript 7 get when its own compiler, written in Go, is translated to Goose?
[`tools/port`](tools/port/README.md) translates it, [`goosew`](https://github.com/mewhhaha/goose-to-wasm) compiles the result
to WebAssembly, and [`wtime-aot`](https://github.com/mewhhaha/wtime) turns that into a Linux executable. It should report
exactly what `tsc` reports, and it matches TypeScript 7.1.2 on [all 14,230 of its test programs](docs/usage.md#conformance).

## Use it

Download the [latest release](https://github.com/mewhhaha/goose-ts/releases/latest) for Linux x86-64. It takes the same arguments as `tsc`.

```sh
ts-goose -p path/to/tsconfig.json --noEmit
```

Add `--check-cache DIR` in front, and later runs check only what an edit can affect.
[More on that, on what is missing, and how to build it](docs/usage.md)

## Speed

Across six [T3 Code](https://github.com/pingdotgg/t3code) projects, ts-goose ran **1.18–1.35× as fast as
ts-rattle (Rust)** natively and **1.43–1.84× as fast as tsc-rs (speed)** on V8.

Bars show the median time for a full check from process start to exit, over six runs after one warmup.
Lines span the middle 50% of times. Each shuffled round is followed by its reverse. Close results can change order on this VM.

Every command matched TypeScript 7.1.2's file order, diagnostics and exit status, including the `TS2322` on Server.
The Effect plugin, emit, incremental and composite builds were off.

### Native

ts-goose uses `wtime-aot` and a prepared standard library. ts-rattle, tsc-rs and tsrs use
`--fast --checkers 4`. The [Rust branch](https://github.com/pingdotgg/ts-rattle/tree/rusty-rattle) was trained on some of these projects.

<!-- speed:checks -->
<p>
<img width="49%" src="docs/speed/contracts.svg" alt="Native medians for packages/contracts: ts-goose 0.10 s, tsc-rs 0.10 s, ts-rattle (Rust) 0.11 s, tsrs 0.23 s, tsc 0.89 s">
<img width="49%" src="docs/speed/shared.svg" alt="Native medians for packages/shared: ts-goose 0.12 s, tsc-rs 0.13 s, ts-rattle (Rust) 0.15 s, tsrs 0.24 s, tsc 0.92 s">
<img width="49%" src="docs/speed/client-runtime.svg" alt="Native medians for packages/client-runtime: ts-goose 0.24 s, tsc-rs 0.29 s, ts-rattle (Rust) 0.32 s, tsrs 0.61 s, tsc 2.25 s">
<img width="49%" src="docs/speed/mobile.svg" alt="Native medians for apps/mobile: ts-goose 0.43 s, tsc-rs 0.50 s, ts-rattle (Rust) 0.54 s, tsrs 1.03 s, tsc 3.41 s">
<img width="49%" src="docs/speed/web.svg" alt="Native medians for apps/web: ts-goose 0.69 s, tsc-rs 0.79 s, ts-rattle (Rust) 0.86 s, tsrs 1.55 s, tsc 4.88 s">
<img width="49%" src="docs/speed/server.svg" alt="Native medians for apps/server: ts-goose 1.16 s, tsc-rs 1.33 s, ts-rattle (Rust) 1.44 s, tsrs 2.19 s, tsc 10.4 s">
</p>

<sub>ts-goose c7a0c3b, ts-rattle (Rust) 8b3c354, tsc-rs 0.9.1, tsrs 7.1.0, tsc 7.1.2. [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). AMD EPYC 9V45 96-Core Processor, 4 vCPUs. 2027-01-02.</sub>
<!-- /speed:checks -->

### WebAssembly on V8

Each run starts Node.js and compiles the module. ts-goose uses a [prepared wasm32 build](tools/port/README.md#running-in-v8)
with up to four workers. Both builds of [tsc-rs](https://github.com/pingdotgg/ts-rust/tree/main/npm/wasm) use `--singleThreaded`.
[tsrs](https://github.com/oxc-project/tsrs/tree/main/npm/tsrs-wasm) uses `--fast`. ts-rattle has no V8 target.

In a [separate comparison](docs/speed/experiments.md#before-and-after) with the previous single-threaded build,
parallel ts-goose cut elapsed time by **37.5%** across the six projects. On Server, reported peak memory tripled
to **3.95 GiB**. Shared pages can count more than once.

<!-- speed:wasm -->
<p>
<img width="49%" src="docs/speed/wasm-contracts.svg" alt="V8 medians for packages/contracts: ts-goose 0.61 s, tsc-rs (speed) 0.87 s, tsc-rs (size) 0.93 s, tsrs 0.99 s">
<img width="49%" src="docs/speed/wasm-shared.svg" alt="V8 medians for packages/shared: ts-goose 0.72 s, tsc-rs (speed) 1.10 s, tsc-rs (size) 1.19 s, tsrs 1.25 s">
<img width="49%" src="docs/speed/wasm-client-runtime.svg" alt="V8 medians for packages/client-runtime: ts-goose 0.98 s, tsc-rs (speed) 1.57 s, tsc-rs (size) 1.83 s, tsrs 1.98 s">
<img width="49%" src="docs/speed/wasm-mobile.svg" alt="V8 medians for apps/mobile: ts-goose 1.46 s, tsc-rs (speed) 2.54 s, tsc-rs (size) 3.02 s, tsrs 3.23 s">
<img width="49%" src="docs/speed/wasm-web.svg" alt="V8 medians for apps/web: ts-goose 2.10 s, tsc-rs (speed) 3.86 s, tsc-rs (size) 4.46 s, tsrs 5.21 s">
<img width="49%" src="docs/speed/wasm-server.svg" alt="V8 medians for apps/server: ts-goose 3.08 s, tsc-rs (speed) 5.51 s, tsc-rs (size) 6.64 s, tsrs 7.69 s">
</p>

<sub>ts-goose c7a0c3b, tsc-rs ab2e8c3, tsrs 7.1.0, V8 14.6.202.34-node.59 (Node.js 26.15.1). [T3 Code cd41c4a](https://github.com/pingdotgg/t3code/tree/cd41c4ada0c70cc2eec95ecd7266f3dab010c58c). AMD EPYC 9V45 96-Core Processor, 4 vCPUs. 2027-01-02.</sub>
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
