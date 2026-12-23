# Go to Goose translator

`port` loads a Go command with `go/packages`, copies every reachable function once per set of type arguments, and writes
Goose source. It was written for the tree that `upstream/derive.py` derives from the TypeScript compiler, but
`testdata/` holds ordinary Go programs.

```sh
go build -o /tmp/port .
/tmp/port -C /path/to/derived/tree -o /tmp/out ./cmd/goosetsc
goosew /tmp/out/main.goose --target wasm-direct -O2 --wasm-memory64 --wasm-sparse-stacks -o /tmp/tsc.wasm
wtime-aot /tmp/tsc.wasm -o /tmp/tsc --backend x64
/tmp/tsc --allow-files / -- -p tsconfig.json
```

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
- Structs that are cast to and from the struct at their start (`Node`, `Type`) form a family and share its position. See
  `family.go`.
- Ranges over functions, `defer`, labels and forward `goto` become closures, flags and loops. A panic ends the program
  without running deferred calls.
- Goose runs with one thread. Goroutines, channels, `select`, reflection and `recover` are not supported.
- `intrinsics.go` replaces standard functions that are assembly or slower than the runtime's. `overlay/` replaces
  standard files that need reflection.

Each array reserves 64 MB of addresses by default, and `wtime-aot` programs can reserve 256 GB. Raise
`--wasm-stack-reserve` for programs with more data in one array, as far as the number of arrays allows.
