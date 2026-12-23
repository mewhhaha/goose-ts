# Working on ts-goose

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
  build and `--parse-cache DIR` as shown in the README. Rebuilding the compiler
  refreshes those syntax entries.

  To run the standalone compiler directly, use
  `build/ts-goose-aot --allow-files "$PWD" -- --noEmit input.ts`.
  For larger projects that exhaust the default WASM data region, replace
  `--wasm-max-pages 65535` with `--wasm-memory64 --wasm-max-pages 65536` and omit `--guard-pages`.
  Use `--wasm-memory64 --wasm-max-pages 2097152` for the five-project T3
  benchmark so the same binary can check Server as well as Mobile.
  See the [benchmark commands](README.md#benchmark-the-five-t3-projects) for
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

## Parallel conformance work

`tools/conform.py` runs every standalone and multi-file TypeScript input against
prepared TypeScript 7.1.2 results. It needs `goosew` and `wtime-aot` on `PATH`.
Set `CONFORM_STORE` to one directory shared by all worktrees and prepare it once.

```sh
export CONFORM_STORE="$HOME/conform"
python3 tools/conform.py prepare --corpus /path/to/TypeScript/tests/cases
python3 tools/conform.py build
python3 tools/conform.py run --report "$CONFORM_STORE/baseline.jsonl"
```

Each worker repeats this loop in its own worktree and branch:

1. `conform.py claim "$CONFORM_STORE/baseline.jsonl" --worker NAME` reserves the most
   common failure nobody else holds and lists its inputs.
2. Fix the missing type rule. Do not match on the shape of one test. Check the rule on
   a program that is not in the corpus.
3. `conform.py build`, then `conform.py run --baseline "$CONFORM_STORE/baseline.jsonl"`.
   It exits 1 if an input that matched before now differs.
4. Commit when nothing regressed, then `conform.py release CLAIM`.

The `single` suite has shaped the checker for a long time. Treat the `multi` suite and
the T3 projects as the better measure of how it handles code it has not seen.
