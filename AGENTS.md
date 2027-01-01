# Working on ts-goose

The compiler is TypeScript 7.1.2 translated to Goose by `tools/port`. See [docs/usage.md](docs/usage.md) for the build and
[tools/port/README.md](tools/port/README.md) for the translator.

- Fix a wrong result in the translator, its runtime, `upstream/patches.py`, `upstream/common.patch` or
  `upstream/overlay/`. Never edit the generated Goose, and do not commit it.
- Take TypeScript 7.1.2 as the reference. If upstream has the behavior, make the translation keep it. Do not add rules.
- After a change, run `python3 tools/port/check.py`, then `python3 tools/conform.py build ../TypeScript-7.1.2/tsc` and
  `python3 tools/conform.py run`, and `python3 tools/port/check_cases.py BUILD`. Both suites must stay at 100%. Compare
  the five T3 projects before reporting speed.
- After a change to checks that start from a kept program, also run `tools/port/check_kept.py`, and
  `tools/port/check_edits.py` on multi-file programs of the corpus and on T3 projects. For changes to `recheck.go`
  or what it uses, also run `tools/port/check_warm.py` until it has compared ten thousand answers on the corpus and a
  thousand on T3 projects, and `tools/port/check_files.py` on multi-file programs of the corpus. Errors must be the same as those of a full check.
- After a change to the common checker (`common.patch`, `common.go`), read its rules in
  [tools/port/README.md](tools/port/README.md#speed-of-a-run), run the conformance cases with `minForkWeight` and `minAsideWeight` 0, and
  compare random edits with a build from before the change: `check_edits.py --against BUILD`.
- Build with `CHECKED=1` when a program crashes or prints garbage. The normal build has no index or memory checks,
  and uses `wtime-aot --optimize`. If only the normal build is wrong, build once without `--optimize`.
- Measure on an idle machine, with `tsc` and ts-goose taking turns. Timings here vary by 30% or more under load.
- Keep the README short: intent, prior art and the latest charts. It is not a log, so replace results and never add
  older ones. To renew the charts, run `docs/speed/bench.py` for all tools in one session, then `docs/speed/charts.py`.

## The first compiler in `src/`

These rules apply to the handwritten compiler, which [docs/first-compiler.md](docs/first-compiler.md) describes.

- Write the compiler in idiomatic Goose. Use `ts-rust` as the reference for diagnostics, exit status, emitted files, and performance.
- Read the exact source block immediately before drafting a small, focused patch. If a patch fails to apply, reread the affected block and check which edits landed before retrying.
- Default to medium reasoning effort when the effort is configurable. Use high effort selectively when a focused reproduction still shows the same semantic mismatch after a first fix.
- Use the latest `main` builds of `goose-to-wasm` and `wtime`. Check both sibling checkouts against their remotes before building, preserve local edits, and rebuild tools after updates. The commands below assume `../goose-to-wasm/build/bin` is on `PATH`.
- For a quick type and lifetime check, run `goosew --check src/main.goose`.
- Use Goose-to-WASM → wtime for `ts-goose` rebuilds, parity checks, and performance iteration. Do not rebuild or benchmark native `ts-goose` during this work. Build it only to measure native runtime after exhausting improvements in the WASM/wtime path. Continue using the pinned `tsc-rs` reference binary for parity checks and benchmark comparisons.
- On Linux x86-64, use the standalone `wtime-aot` build for routine parity checks. With the x64 backend built from the sibling checkout, run these commands from the repository root:

  ```sh
  mkdir -p build &&
  goosew src/main.goose --target wasm-direct -O2 --wasm-max-pages 65535 -o build/ts-goose.wasm &&
  ../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose.wasm -o build/ts-goose-aot --backend x64 --guard-pages &&
  python3 tests/compare_oracle.py --aot build/ts-goose-aot
  ```

  Use a `wtime-aot` build that provides the `gs_os_realpath` host import for package resolution.
  The 65535-page limit fits the parser's expression arena for the full oracle suite.
  Keep `build/oracle-reference.sqlite3` across rebuilds and agent sessions.
  Use the suite's default reference options for routine checks. Each run tests
  the rebuilt candidate and reuses cached `ts-rust` results where available.
  The suite fills missing entries automatically.

  Work toward parity and speed across the entire T3 workload. Compare diagnostics
  across all five projects with Effect enabled and disabled. Use those differences
  and benchmark profiles to address related and independent failures together.
  While iterating, add `--case 'fixture_glob'` to run relevant source or project
  cases through the same cache. Use `--list-cases` to find fixture names.
  Run the full oracle suite and validate the five T3 projects, including Mobile,
  before reporting project-wide parity or performance.

  For repeated project checks with the same compiler binary, use the WASM64
  build and `--parse-cache DIR` as shown in its document. Rebuilding the compiler
  refreshes those syntax entries.

  To run the standalone compiler directly, use
  `build/ts-goose-aot --allow-files "$PWD" -- --noEmit input.ts`.
  For larger projects that exhaust the default WASM data region, replace
  `--wasm-max-pages 65535` with `--wasm-memory64 --wasm-max-pages 65536` and omit `--guard-pages`.
  Use `--wasm-memory64 --wasm-max-pages 2097152` for the five-project T3
  benchmark so the same binary can check Server as well as Mobile.
  See the [benchmark commands](docs/first-compiler.md#benchmark-the-five-t3-projects) for
  the WASM64 build and the workload-profiled WASM32 build.

- For a quick rebuild and test cycle on wtime, build the Goose host once, then rebuild the WASM module as needed:

  ```sh
  (cd ../goose-to-wasm && cargo +1.99.1 install --offline --path host/wtime --root build/wtime-host --target-dir host/wtime/target --force)
  mkdir -p build
  goosew src/main.goose --target wasm-direct -O2 --wasm-max-pages 65535 -o build/ts-goose.wasm
  ```

  Run the WASM compiler directly or use the oracle suite's persistent worker, which loads the module once per suite:

  ```sh
  ../goose-to-wasm/host/wtime/target/release/goose-wtime build/ts-goose.wasm -- --noEmit input.ts
  python3 tests/compare_oracle.py --wtime ../goose-to-wasm/host/wtime/target/release/goose-wtime build/ts-goose.wasm
  ```

- Once improvements in the WASM/wtime path are exhausted, build native `ts-goose` from the repository root for the final runtime measurement:

  ```sh
  mkdir -p build
  goosew src/main.goose --target c -O2 -o build/compiler.c
  cc -O2 -pthread build/compiler.c -lm -ldl -o build/ts-goose
  ```

- Run `goosew guide` or `goosew guide --cheatsheet` for the syntax reference that matches the installed Goose version. Use `goosew guide --list` to list topics and `goosew guide <topic>` to open one section.

## Conformance runs

`tools/conform.py` runs every standalone and multi-file TypeScript input against
prepared TypeScript 7.1.2 results, in about two minutes on four cores. It needs
`goosew` and `wtime-aot` on `PATH`, or in `GOOSEW` and `WTIME_AOT`.
Set `CONFORM_STORE` to one directory shared by all worktrees and prepare it once.

```sh
export CONFORM_STORE="$HOME/conform"
python3 tools/conform.py prepare --corpus /path/to/TypeScript/tests/cases
python3 tools/conform.py build ../TypeScript-7.1.2/tsc
python3 tools/conform.py run --report "$CONFORM_STORE/baseline.jsonl"
```

When a new TypeScript version brings failures, several workers can share them. Each
one repeats this loop in its own worktree and branch:

1. `conform.py claim "$CONFORM_STORE/baseline.jsonl" --worker NAME` reserves the most
   common failure nobody else holds and lists its inputs.
2. Fix the cause. Do not match on the shape of one test.
3. `conform.py build`, then `conform.py run --baseline "$CONFORM_STORE/baseline.jsonl"`.
   It exits 1 if an input that matched before now differs.
4. Commit when nothing regressed, then `conform.py release CLAIM`.
