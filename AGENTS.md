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
