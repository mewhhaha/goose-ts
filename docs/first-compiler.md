# The first ts-goose compiler

`src/` holds the compiler that ts-goose started with. It is written by hand in idiomatic Goose and recognizes a subset
of TypeScript's type rules. The [translated compiler](../README.md) replaced it for checking and emitting. This one
remains because it is the only one with ts-rust 0.8.0 behavior (`--ts-rust`), including Effect diagnostics. On the
inputs of the [conformance table](usage.md#conformance) it matches TypeScript 7.1.2 on 10,676 of 10,893 standalone and 2,690 of
3,337 multi-file inputs. On the T3 projects it reported 3,184 false errors before its last round of fixes.

The commands run from the repository root.

## Build and run it

Use the latest `main` builds of `goosew` and `wtime-aot` from the sibling
checkouts on Linux x86-64. Use a 65,535-page WASM32 memory limit to
fit the parser's expression arena on the long binary expression tests.

```sh
mkdir -p build
../goose-to-wasm/build/bin/goosew src/main.goose --target wasm-direct -O2 --wasm-max-pages 65535 -o build/ts-goose.wasm
../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose.wasm -o build/ts-goose-aot --backend x64 --guard-pages
build/ts-goose-aot --allow-files "$PWD" -- input.ts output.js
build/ts-goose-aot --allow-files "$PWD" -- --noEmit input.ts
build/ts-goose-aot --allow-files "$PWD" -- --outDir build/js input.ts
build/ts-goose-aot --allow-files "$PWD" -- -p path/to/tsconfig.json --noEmit --pretty false
```

The default compatibility target is TypeScript 7.1.2. The existing
`--typescript` flag remains an alias for the default. To use ts-rust 0.8.0
behavior, including configured Effect diagnostics, put `--ts-rust` first
after the runtime separator.

```sh
build/ts-goose-aot --allow-files "$PWD" -- --ts-rust -p tsconfig.json --noEmit --pretty false
```

A successful check exits 0. A completed `--noEmit` check with type errors
exits 2, as does a project that emits JavaScript despite errors. If errors
prevent requested project output under `--noEmitOnError`, the status is 1.
Incremental projects can be checked, but ts-goose does not produce
TypeScript's `.tsbuildinfo` files.

Build native `ts-goose` only to measure native runtime after exhausting
improvements in the WASM/wtime path. See [AGENTS.md](AGENTS.md) for that build.

The current compiler accepts top-level variable declarations with optional
primitive type annotations, comma-separated declaration lists, and typed
`let` or `var` declarations without initializers. Initializers support decimal, quoted string, and
boolean literals, references to declarations in the same file,
parentheses, numeric arithmetic, string concatenation, unary operators, and
comparisons, conditional expressions, short-circuit operators, and `typeof`.
The `in` operator checks primitive operands and produces a boolean.
Object-shape narrowing through `in` is pending.
`instanceof` rejects known primitive operands and produces a boolean.
Class-based narrowing and structural constructor validation remain pending.
Property access, element access, and calls support optional chaining in
initializers and expression statements. The checker infers types for string
`.length` and numeric string indexing. Other property types and method
signatures are unresolved. The parser recognizes and emits regular expression
literals, with regular expression type checking pending.
Template literals check their substitutions and infer `string`. Tagged templates
preserve raw text and erase explicit type arguments. Tag signature checking
and return type inference are pending. Arrow functions
support expression and block bodies, optional and default parameters, and
primitive return annotations. Arrow function call signatures remain pending.
Named and anonymous function expressions use the same parameter and body
checker. Their call signatures and recursive-call checking remain partial.
Nested declarations bind their names in the enclosing block and check their
bodies. Call-signature checking for nested functions remains pending.
Object methods can be async. The `delete` operator checks for property access,
with structural checks for required and readonly properties pending.
Arrow parameters support nested array and object bindings and resolve bound
names from inline tuple and object annotations. Contextual destructuring types
remain pending.
Object literals support named, computed, shorthand, and spread properties.
Local object bindings support shorthand, renamed, nested, and rest properties.
Local array bindings support holes, nesting, and rest elements. Primitive
bindings can be inferred from inline literal initializers and annotations.
The same patterns and primitive inference work at module scope, including
exported bindings. Each top-level pattern emits one initializer.
Object and array binding elements can supply default expressions.
The checker visits keys and values. Structural object types and the narrowing
effects of `as const` are pending.
Array literals support spreads and holes. Array type inference is pending.
Postfix non-null assertions remove `null` and `undefined` from the expression
type and disappear in JavaScript.
Typed variables and class fields accept definite assignment assertions, which
also disappear in JavaScript.
The checker narrows local bindings and parameters through common
`null`, `undefined`, and `typeof` guards. Annotations can combine primitive and literal types with `|` and refer to
type aliases elsewhere in the same file. Numeric literal types can be negative.
Non-generic aliases declared in a block support forward references and
shadowing. They are erased from JavaScript output.
The checker widens literal types to their primitives.
The checker recognizes a subset of standard ECMAScript and DOM type and
value names from the configured `lib` or target defaults. It does not yet
load the full library declarations or check their member signatures.
Annotations support grouped types, generic arguments, array types, and indexed
access syntax. The checker evaluates primitive `NonNullable<T>` and numeric
indexed access on inline primitive arrays. General generic instantiation and
structural indexed access are pending.
Inline object types support property annotations and literal-key indexing.
String and numeric index signatures also supply value types for indexed
access on inline objects and non-generic local object aliases and interfaces.
Bracket reads use those index signatures, with `undefined` included when
`noUncheckedIndexedAccess` is enabled. Explicitly declared properties retain
their own types.
Writes through index signatures check the declared value type and report
readonly violations. Narrowing subsequent reads after a write is pending.
The checker compares primitive property types and numeric index value types
against applicable index signatures in the same declaration.
Template literal type annotations support nested substitutions and resolve to
`string` in the primitive checker. String pattern assignability is pending.
Mapped type annotations support key remapping and readonly and optional
modifiers. Their key names are scoped within the mapped type. Structural
evaluation of mapped types is pending.
Conditional types parse nested branches and can select a branch for primitive
tests. Local aliases substitute primitive arguments across multiple parameters,
including defaults that refer to earlier parameters. Conditionals distribute
over primitive unions when they test a parameter directly. The checker
validates argument counts and direct primitive constraints. `infer` names are
scoped to the true branch, and direct primitive inference supports primitive
constraints. Conditional patterns can also infer primitive array elements and
return types from parameterless functions, including those passed to local
generic aliases. General structural inference and substitution remain pending.
Primitive intersections are evaluated before unions. Structural intersection
checking is pending.
Readonly arrays of primitive and inline object types parse in annotations.
Function types parse in annotations, including nested
callbacks and methods in interfaces and object types. Function type
assignability remains pending.
Inline function annotations supply contextual parameters for arrow
initializers and callbacks. Primitive callback parameter types carry through
named and namespace imports and re-exports. Project `strict` and
`noImplicitAny` settings control implicit parameter diagnostics. Callback
parameters get context from function types and non-generic aliases in
declarations, assignments, calls, assertions, and `satisfies` expressions.
The standard `Promise` constructor provides context for executor parameters.
Known promises also provide callback context for `then` and `catch`.
Common array methods supply contextual element and index types when the
receiver has a supported array annotation or is a literal array. This includes
nested properties declared in inline object types and non-generic local
interfaces and object type aliases. Context also follows array spreads, method
chains, and annotated return types from local functions and callable
properties, including arrays wrapped in an awaited `Promise`. Named and namespace imports
also carry declared array types and array return types through re-exports.
Cross-module overload return inference is pending. `Array.from` supplies
mapper parameter types and propagates explicit result types. Chains from
`Object.keys` and string `split` carry string element types. `sort` and `toSorted` give both comparator parameters the
element type, and explicit `map` type arguments carry through to later calls.
`reduce` and `reduceRight` also infer primitive accumulator types from the
element type, initial value, or explicit type argument.
Interfaces and object types also parse non-generic call and construct
signatures. Structural checking of those signatures is pending.
Generic arrows and function expressions accept constraints and defaults and
erase their type parameters during emit. In TSX, use `<T,>` for an
unconstrained single-parameter generic arrow.
Named functions and arrows support type predicates. Direct calls to local
predicates can narrow primitive arguments. Predicate assignability and cross-module narrowing
remain pending.
Type queries resolve some primitive value types and qualified object properties.
Type queries accept explicit type arguments. `ReturnType` resolves some local
function return annotations, including direct substitutions of a type parameter.
`satisfies` checks primitive compatibility, retains the operand type, and
disappears in JavaScript. Structural constraint checking remains pending.
`keyof typeof` infers primitive key categories for inline object literals.
Exact key unions and general `keyof` evaluation are pending.
TSX parses JSX elements, fragments, attributes, and embedded expressions.
Opening tags accept line and block comments between attributes.
Explicit JSX type arguments are checked for known type names and erased on
emit. Component type argument inference and prop compatibility are pending.
Project builds with `jsx: preserve` emit `.jsx` files. Project checking for
`react-jsx` and `react-jsxdev` resolves the configured `jsxImportSource` runtime
and reports a missing runtime at the first JSX expression in a file.
JSX runtime transforms, per-file JSX pragmas, and prop type checking are pending.
Project discovery honors `allowJs` and `checkJs`. Leading `@ts-check` and
`@ts-nocheck` comments control per-file checking. Checked JavaScript resolves
literal CommonJS `require` calls, including relative JavaScript dependencies.
CommonJS export inference and JSDoc type checking are pending.
Checker diagnostics support `@ts-ignore` and `@ts-expect-error` comments.
An unused `@ts-expect-error` reports `TS2578`.
Class override checking diagnoses members without a usable base and checks
members against named base classes from the same file or resolved imports and
re-exports. It honors `noImplicitOverride` for instance members, static
members, and constructor parameter properties in those hierarchies.
Mixin return types and dynamic heritage expressions remain pending.
Circular aliases report `TS2456`. The checker also reports using values before
declaration or assignment and cycles in inferred initializer types. It emits strict-mode JavaScript with modern variable declarations
and suppresses output when it reports a type mismatch, unresolved name, or circular alias. Unsupported syntax stops
compilation.

Named functions support typed, optional, and default parameters, blocks, conditional statements,
expression statements, block-scoped `let` and `const`, and returns. The checker validates direct calls across
imports and re-exports, infers return types, and reports missing return paths.
Named functions also accept object and array parameter bindings and can
resolve bound names from inline annotations.
Named functions, function expressions, and arrows support rest parameters.
Top-level overload signatures are erased at emit. Local calls can select
overloads by arity and primitive argument types. Cross-module overload
selection, implementation compatibility, and overload failure diagnostics
are incomplete.
Calls accept spread arguments. The checker validates direct arguments to
primitive-array rest signatures, while tuple spread checking remains pending.
Async function declarations, expressions, and arrows support `await` and check primitive return values
against `Promise<T>` annotations. Top-level `await` is supported in modules
with compatible project settings. Promise values outside direct calls and
async return paths remain partially checked. Dynamic import expressions emit
as written, with dependency resolution pending.
Generator declarations and expressions preserve `yield` and `yield*`.
Yielded values, delegation, and iterator types remain partially checked.
Blocks and control-flow statements also work at the top level. The parser and
emitter handle `throw` and constructor expressions. Constructor type checking
is partial.
Calls and constructors accept explicit type arguments and erase them during
emit. Functions, interfaces, and aliases accept scoped type parameters with
constraints and defaults. Generic inference and instantiation remain pending.
Class declarations support factory calls in `extends`, `implements` clauses,
initialized fields, and methods.
Classes can appear inside blocks and support get and set accessors. Checking
of local class bodies remains pending.
Named and anonymous class expressions and object-literal methods and
accessors are parsed and emitted. Their bodies still need checker integration.
Class member lookup, inheritance checking, and constructor typing are partial.
Constructor parameter properties emit class fields and initialization
assignments. Derived constructors with a direct `super(...)` statement
initialize those properties after that call.
`try`, `catch`, and `finally` carry assignment and return flow through their
normal paths. Flow through exceptional exits and loop jumps is partial.
The checker tracks assignment and reachability across `switch` cases,
fallthrough, and `break`. Literal cases narrow the subject to the primitive
type of the case expression.
Assignments in functions track definite assignment and primitive narrowing
across branches and loops. Classic `for`, `while`, and `do...while` support
`break`, `continue`, and loop-carried types. Arithmetic compound assignments
and standalone increment and decrement work in function statements and
`for` headers. `for...of` accepts identifier, nested array, and object bindings with
partial inference for string and array literals. Function-scoped `var`, `for...in`, and first-class
function values are pending.
Assignments and updates can target dot and bracket expressions. The checker
diagnoses optional chains and writes to supported read-only string properties.
Logical assignments, chained assignment expressions, and prefix and postfix
updates are supported. Flow tracking for nested assignments in conditional
branches and across loop iterations is pending.
Exponentiation supports right-associative `**` and compound assignment
`**=`, with diagnostics for invalid operands and unparenthesized unary bases.
Numeric bitwise and shift operators support binary and compound assignment
forms. BigInt literals, annotations, and arithmetic use a separate primitive
type. BigInt literal-specific typing and some mixed-operand diagnostics remain
incomplete.
Flow tracking for side effects inside expressions remains partial.

Single-file ES modules support exported variable lists, exported type aliases,
and local named export lists with renames and type-only entries. Type-only modules retain an empty export in JavaScript.
Default exports support expressions and named or anonymous functions. Relative
imports can combine a default binding with named bindings.
Namespace imports can appear alone or alongside a default binding. Dot access
to known exports carries their primitive types and function signatures.
Braced and dotted TypeScript namespaces emit JavaScript that initializes the
namespace and assigns its exported values. Imports can access exported members
of merged namespaces, including nested namespaces and primitive type aliases.
Inline `import("…").Type` and `typeof import("…").value` annotations resolve
primitive, object, and array types through the module graph without emitting a
runtime import. Qualified type names can refer to members of nested namespaces.
Shorthand ambient modules can supply exact names or single-wildcard patterns
for imports that have no source file.
Ambient module bodies can declare constants and default exports. Primitive
default types flow to matching imports. Imports inside ambient bodies are
recognized during name checking, with cross-module type resolution pending.
Top-level enums support numeric and string members, ambient declarations,
and imported members. Emitted numeric enums include reverse mappings.
Const enum references are inlined, and `preserveConstEnums` retains their
runtime declarations. Block-local and merged enum declarations remain pending.
Top-level `declare global` blocks in modules expose declared names to the
project and carry primitive annotations across files. Their declarations are
erased during emit. Structural merging and global overload checking are pending.
Interface properties and readonly tuples parse in source files and ambient
module bodies. Tuple annotations support labels, optional elements, and rest
elements. Numeric indexed access resolves primitive elements of inline tuples.
Object types and interfaces parse computed names written as literals or
identifier paths. Literal computed names participate in inline object indexed
access. Module augmentations merge primitive fields into existing interfaces,
including interfaces inside nested namespaces. Resolving symbolic computed keys,
general interface shape checking, tuple inference, and non-primitive augmentation
fields are pending.
Relative side-effect imports check their reachable dependencies once per run.
Project `paths` mappings support exact and wildcard aliases, inherited
configuration, and ordered fallback targets. The emitted imports retain
their original specifiers.
The explicit output path receives only the entry file's JavaScript. With
`--outDir`, the compiler emits every reachable file relative to their common
source directory after checking the graph. Use an absolute entry path if the
relative graph spans the working directory and its parent. Relative named
imports support renames and type-only bindings, and unused named imports are
erased. Named re-exports can forward values and types directly from relative
modules. Wildcard re-exports support explicit overrides and type-only forwarding.
Named import cycles publish export types before checking the files in the
cycle. The checker diagnoses circular named aliases and direct cycles in
unannotated initializers across imports.
Bare imports search ancestor `node_modules` directories, using package
`exports` conditions for ES imports and import assignments, legacy
`types` and `typings` entries, and `@types`
fallbacks. Ambient variables and function signatures with primitive types
are available from declaration files. Local calls can select among ambient
overload declarations. Imported overload selection and richer declaration
syntax are pending.

## Project configuration

Pass `-p` or `--project` a config file or a directory containing
`tsconfig.json`. Project loading accepts comments, trailing commas, relative
`extends` (including arrays), and `files`, `include`, and `exclude`. It resolves
inherited paths relative to the configs that define them. Supported project
options include `noEmit`, `noEmitOnError`, `rootDir`, and `outDir`.
The checker supports `noUnusedLocals` and `noUnusedParameters` in projects
and on the check-only command line. Both default to false, including under
`strict`. Detection of unused imports and members is partial.
Check-only projects also support `allowImportingTsExtensions`. Project emission
uses the compiler's existing modern JavaScript target. Declaration files are
checked without emitting JavaScript.

Standard class decorators and auto-accessors can be emitted with
`target: "esnext"`. Check-only mode also accepts `experimentalDecorators`
for legacy decorator placement, including parameter decorators. Decorator
type checking is partial. Legacy and downlevel decorator emission are pending.

Package-based inheritance resolves installed configs through `node_modules`,
and inherited paths can use `${configDir}`. Project references, standard
library loading, and remaining compiler options are pending. The checker still applies
the supported syntax and type rules described above.

For repeated project checks with the same compiler build, pass
`--parse-cache DIR`. Use a WASM64 build for AOT so the compiler can load the
cached syntax and fingerprint its executable. For example, with the project
and compiler in the current directory tree:

```sh
mkdir -p build
goosew src/main.goose --target wasm-direct --wasm-memory64 --wasm-max-pages 262144 -O2 -o build/ts-goose-memory64.wasm
../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose-memory64.wasm -o build/ts-goose-memory64 --backend x64
build/ts-goose-memory64 --allow-files "$PWD" -- -p tsconfig.json --noEmit --parse-cache build/parse-cache
```

The cache reuses syntax for files with identical contents and parser options.
Each check resolves imports and checks types against the current project.
Rebuilding the compiler invalidates older entries. With AOT, grant access to
the compiler executable and cache directory as well as the project's inputs.
For the T3 Web project, pass `--output-limit 536870912` before the AOT
executable's `--`. Its cold syntax cache writes about 345 MB, exceeding
wtime's default 256 MiB output budget.

## Build and run the scanner probe

```sh
mkdir -p build
../goose-to-wasm/build/bin/goosew src/scan_main.goose --target wasm-direct -O2 --wasm-max-pages 512 -o build/ts-goose-scan.wasm
../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose-scan.wasm -o build/ts-goose-scan-aot --backend x64
build/ts-goose-scan-aot --allow-files "$PWD" -- path/to/source.ts
```

## Run the reference compiler

Install the pinned `tsc-rs` release under `build/oracle`:

```sh
npm --cache build/npm-cache install --prefix build/oracle \
  --ignore-scripts --no-audit --no-fund --no-save tsc-rs@0.8.0
build/oracle/node_modules/.bin/tsc-rs --pretty false --noEmit -p path/to/tsconfig.json
```

After building `ts-goose-aot` and installing the oracle, run
`python3 tests/compare_oracle.py --aot build/ts-goose-aot` to compare exit status,
diagnostic streams, and emitted JavaScript on the current fixtures in
single-file emit, output-tree emit, check-only, and project modes.

To test the same fixtures against TypeScript 7.1.2, install the reference
separately. Both comparison scripts use the default compiler mode when
passed `--typescript PATH`. Without it they pass `--ts-rust` to the candidate
and use the pinned ts-rust oracle. TypeScript results use a separate cache
in `build/typescript-reference.sqlite3`.

```sh
npm --cache build/npm-cache install --prefix build/compat \
  --ignore-scripts --no-audit --no-fund --no-save typescript@7.1.2
python3 tests/compare_oracle.py --aot build/ts-goose-aot \
  --typescript build/compat/node_modules/.bin/tsc
```

The suite resolves the npm package's `tsc-rs` binary once and caches its
results in `build/oracle-reference.sqlite3`. Changes to the reference binary,
standard libraries, flags, or fixture files invalidate the affected results.
Every run still executes the candidate. Pass `--no-reference-cache` to run the
reference fresh for every case.

The reference uses `--skipLibCheck` by default. Types from declaration files
still inform source checking. Use `--full-lib-check` to include diagnostics
from declaration files, including the standard library.

Use `--list-cases` to find fixture names and repeat `--case PATTERN` to run
just those source or project cases through the same reference cache.
For standalone AOT comparisons, `--jobs 2` runs two workers in parallel.
Each worker opens its own cache connection and runs all modes of each
assigned fixture in order. The default is one worker. Count both sets
of workers when running the two reference suites together.

For a broader check-only comparison, point the conformance runner at the
`tests/cases` directory of TypeScript commit `c3bd12d888b86f676718b16e64d7d2abcb423514`,
the revision pinned by ts-rust 0.8.0.

```sh
python3 tests/compare_conformance.py --corpus /path/to/TypeScript/tests/cases \
  --aot build/ts-goose-aot --report build/typescript-conformance.jsonl --sample-per-directory 3
```

Omit `--sample-per-directory` to check every eligible standalone input.
The runner lists excluded inputs by harness setting, including virtual file
layouts and references to other source files. The `exact_matches` total counts
equal exit codes, stdout and stderr across all configurations, including those
classified separately as reference configuration diagnostics.

To find related mismatches and nearby passing cases with identical flags, run
`python3 tests/rank_conformance.py build/typescript-conformance.jsonl`.
The report compares full diagnostic messages with their locations and
duplicate counts before grouping similar messages. A configuration with
several differences can appear in several groups. Use `--json` for every
group and its suggested regression cases. Verify any fix with the full suite.

## Benchmark callback checking

Use a larger memory limit for the callback benchmarks. The example uses
WASM32 with x64 guard pages. The WASM64 executable below also works.
The runner measures array callbacks, Promise callbacks, imported method
results and callbacks on two generic inputs.
Each case checks 1,000 calls in a file with 4,000 unrelated interfaces.
The imported case has another 4,000 interfaces in the declaration file.
Before timing, the runner inserts an invalid assignment in the last callback
and checks the exact diagnostics and exit code against each reference.
By default it then restores the valid callback and requires a clean run.
Pass `--diagnostics` to time the failing case instead. The runner rotates
compiler order and reports the median of nine fresh processes by default
after one warmup.

```sh
goosew src/main.goose --target wasm-direct -O2 --wasm-max-pages 65535 -o build/ts-goose-large.wasm
../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose-large.wasm --backend x64 --guard-pages -o build/ts-goose-large
python3 tools/benchmark_callbacks.py --aot build/ts-goose-large --samples 15 \
  --typescript build/compat/node_modules/.bin/tsc
```

Passing `--typescript` measures both ts-goose modes and both references.
Omit it to compare `--ts-rust` mode with the pinned ts-rust alone.

## Benchmark the five T3 projects

The performance target is ts-rust's [T3 Code benchmark](https://github.com/pingdotgg/ts-rust/blob/91f3d021c4f1f102cebee704ac285e85ae0c8ff5/README.md#benchmark-t3-code).
Run both compilers on the same machine with the same inputs and options after
confirming diagnostic parity, including Effect diagnostics for the Effect-enabled run.

Set `T3_ROOT` to an installed T3 Code checkout at `cd41c4ad`. From the
repository root, benchmark one WASM64 AOT build and the installed native
ts-rust oracle against all five projects.

```sh
goosew src/main.goose --target wasm-direct -O2 --wasm-memory64 --wasm-max-pages 2097152 -o build/ts-goose-t3.wasm &&
../wtime/tools/wtime-aot/target/release/wtime-aot build/ts-goose-t3.wasm --backend x64 -o build/ts-goose-t3 &&
python3 tools/benchmark_t3.py "$T3_ROOT" --aot build/ts-goose-t3 --json build/t3-timings.json
```

Add `--typescript build/compat/node_modules/.bin/tsc` to compare with
TypeScript 7.1.2 in either configuration. The runner resolves the native
executable before timing so the npm launcher adds no overhead.

The runner uses the checked-in Effect-enabled configs, fresh processes, one
warmup and three alternating measured samples per compiler and project. It
reports the sum of the five medians and exits with status 1 if stdout, stderr
or exit status differs between compilers or across repetitions. Pass
`--config tsconfig.noeffect.json` to run the plugin-free configs generated by
[the upstream benchmark setup](https://github.com/pingdotgg/ts-rust/blob/91f3d021c4f1f102cebee704ac285e85ae0c8ff5/scripts/bench-apps/t3code.sh).

On Linux x86-64, the optional profile-guided build sizes a single WASM32
compiler for one or more projects. The helper snapshots the Goose source,
runs each project with an instrumented WASM64 build, and takes the largest
observed allocation in each region. It uses GDB, WABT's `wasm-objdump`, and
wtime's x64 guard pages. It rechecks every training project with both builds
and publishes the executable only when their exit statuses and output streams
match. The command below also trains wtime's x64 code generator on the Web
project with Effect disabled. The helper verifies that configuration against
WASM64 before and after applying the call profile.

```sh
python3 tools/build_profiled_aot.py \
  "$T3_ROOT/apps/server/tsconfig.json" "$T3_ROOT/apps/web/tsconfig.json" \
  "$T3_ROOT/apps/mobile/tsconfig.json" "$T3_ROOT/packages/client-runtime/tsconfig.json" \
  "$T3_ROOT/packages/shared/tsconfig.json" --allow-files "$T3_ROOT" \
  --pgo-train "$T3_ROOT/apps/web/tsconfig.noeffect.json" -o build/ts-goose-t3-profiled &&
python3 tools/benchmark_t3.py "$T3_ROOT" --aot build/ts-goose-t3-profiled
```

For a checkout with only the checked-in configs, use
`$T3_ROOT/apps/web/tsconfig.json` for `--pgo-train`. To train for Mobile
alone, use its config as both the positional project and the training input.
Rerun the helper after compiler or workload changes. Use the WASM64 build for
larger projects that exhaust the profiled regions.
