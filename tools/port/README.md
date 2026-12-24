# Go to Goose translator

`port` loads a Go command with `go/packages`, copies every reachable function once per set of type arguments, and writes
Goose source. It was written for the tree that `upstream/derive.py` derives from the TypeScript compiler, but
`testdata/` holds ordinary Go programs.

`build.sh` derives the tree, translates it, compiles it and writes the finished program:

```sh
sh build.sh /path/to/typescript/tsc /tmp/build
/tmp/build/ts-goose -p tsconfig.json
```

It needs `goosew` and `wtime-aot` on `PATH`, or named by `GOOSEW` and `WTIME_AOT`.

`-check` makes the program stop when it reads through a nil pointer. Without it such a read returns a zero value. An
unsupported construct is listed with its position, and the command fails.

`python3 check.py` runs the test programs in Go and in Goose and compares what they print. `--parser TREE FILE...`
compares the syntax trees that the TypeScript parser builds.

## Memory

Every type has a global array, and a pointer is a `u32` position in it. Position 0 is nil and holds the zero value.
Nothing is freed.

| Go | Goose |
| --- | --- |
| `*T` | position in `T_` |
| `[]T` | `Slice { p, n, c }`: first position in `T_`, length, capacity |
| `string` | `Str { p, n }` in the byte array `HEAP`, which `[]byte` shares |
| interface | `Iface { tag, id }`: dynamic type, and a small value or a position |
| `func` | `Func { tag, env }`: which function, and its captured variables in `Env_<name>_` |
| `map[K]V` | position in `Map_heads`; entries keep insertion order in `Map_K_V` |

- Calls through interfaces and function values go through a generated `match` in `go_dispatch.goose`.
- A variable or field whose address is taken gets an element of its own, and the owner holds the position. The set of
  these grows until a whole pass finds no new one.
- Structs that are cast to and from the struct at their start (`Node`, `Type`) form a family and share its position. An embedded
  struct with no fields of its own is stored in the struct at its start. See `family.go`.
- Ranges over functions, `defer`, labels and forward `goto` become closures, flags and loops. A panic ends the program
  without running deferred calls.
- Goose runs with one thread. Goroutines, channels, `select`, reflection and `recover` are not supported.
- `intrinsics.go` replaces standard functions that are assembly or slower than the runtime's. `overlay/` replaces
  standard files that need reflection.

Each array reserves 64 MB of addresses by default, and `wtime-aot` programs can reserve 256 GB. Raise
`--wasm-stack-reserve` for programs with more data in one array, as far as the number of arrays allows.

## Speed of a run

- **Prepared library.** The last build step runs the program with `--write-image`. It parses and binds every library
  file, checks the usual library sets, and writes an executable that starts from that memory (`wt_snapshot` in
  wtime-aot). A project whose own files declare no global that the library has, and no global augmentation, does not
  check the library again. `overlay/internal/compiler/prepared.go` has the conditions.
- **Loading.** With `--allow-fork` and at least 48 files that are not in the starting image, three more processes read,
  parse and bind ahead of the one that resolves imports. They fill the program's own arrays in memory that all share, so
  the trees need no copy (`wt_lanes_open` in wtime-aot, `host.OpenLanes` here). The order of files stays upstream's.
  Everything that a parser writes for others must be in such an array or in the message about the file. See
  `overlay/internal/compiler/parsers.go`.
- **Processes.** With `--allow-fork` the program forks after parsing, and each process owns some of upstream's checkers.
  The number of checkers and the files of each are upstream's. Processes exchange diagnostics wherever upstream waits
  for all checkers, and the first one prints. Small programs stay in one process. See `workers.go` there.
- **Repeated checks.** `tsc ... -- --check-cache DIR ARGUMENTS`, with `--check-cache` first, repeats the output of an
  earlier run if every file, failed lookup, directory listing and symbolic link that it looked at is the same. Runs that
  write files are never repeated. `check_cache.py BINARY` tests this.
- **Checks after an edit.** With `--check-image FILE` as well, which the `ts-goose` script adds, a full check leaves an
  executable that has the program in its memory, without types. A process forked before the first checker writes it after
  the result is printed. The next run starts from that file and parses only what changed. A quick run then leaves no new
  executable but a small file with the changed texts and the errors, and the run after it continues from there
  (`latest.go`). Exit code 125 says that the executable was made for something else, and the script then runs `tsc`. See
  `overlay/internal/compiler/incremental.go`.
  - `checkcache.Settle` finds the questions about files that need not be asked while a directory has the same inode and
    times. A directory that changed less than two seconds before the first run does not count.
  - `reach.go` follows a change by name, first within the file and then through imports, and leaves a list of statements
    to check. Files with errors, comment directives or `noUnusedLocals` are checked whole.
  - `alike.go` finds that a change inside a function cannot alter its result.
  - If too much is left, the declarations of the changed files are compared as upstream's incremental builds do.
  - A change to the global scope, or to a module from outside it, checks everything.
  - `check_kept.py BUILD` has edits that once went wrong. `check_edits.py BUILD PROGRAMS...` edits programs at random and
    compares with full checks. Run it after any change here: these rules are not upstream's, so the conformance tests
    alone do not cover them.
