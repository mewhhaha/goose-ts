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

The program is compiled twice. The first one counts how often each block of code runs while it checks two programs:
TypeScript's own sources in `packages/typescript/src`, next to `tsc`, and `training/`. The second one uses the counts
(`--block-counts` of `wtime-aot`) to decide which calls to inline, which code to keep together and which to put out of the
way. This takes 15% to 20% off the instructions of a full check.

`training/` is written for this. It has what the compiler's own sources lack and today's projects are full of: typed
effects, schemas, components and long inferred types. `expand.py` repeats its two features under other names, because a
large project mostly repeats its patterns. Do not add code of a project that is used to compare speeds: the numbers would
then say less about other projects.

For comparisons of native compilers, `KEEP_BLOCKS=1` leaves the counts in the output directory as `blocks`.
To repeat with the same counts, set `BLOCK_COUNTS` to that file instead. This skips training. It requires the
same Wasm module. See [replaying a profile](../../docs/speed/profile.md#replaying-a-training-profile).

`-check` makes the program stop when it reads through a nil pointer. Without it such a read returns a zero value. An
unsupported construct is listed with its position, and the command fails.

`python3 check_cases.py BUILD` checks small programs that a build once got wrong although the conformance cases passed.
`python3 check.py` runs the test programs in Go and in Goose and compares what they print. `--parser TREE FILE...`
compares the syntax trees that the TypeScript parser builds.

## Running in V8

From the repository root, with `goosew` on PATH, Node.js 24 or newer and Binaryen (tested with `wasm-opt` 134, which
`WASM_OPT` may name), build a Wasm module, save the prepared standard library in it, and optimize it. Use a fresh
output name each time.

```sh
V8=1 STACK_RESERVE=256M WORD_RESERVE=2G sh tools/port/build.sh ../TypeScript-7.1.2/tsc build/v8-small
node tools/port/v8.mjs --prepare build/v8-small/tsc.wasm build/v8-small/library.wasm
node tools/port/optimize.mjs --wasm32 build/v8-small/library.wasm build/v8-small/o3.wasm
node tools/port/v8.mjs build/v8-small/o3.wasm -p tsconfig.json --noEmit
```

Each step makes an ordinary Wasm module that `v8.mjs` can run. Preparation checks library combinations in independent
instances, saves live memory and changes the entry point to `wt_resume`. It reads no project.

On Linux with more than one processor, the optimized module forks as the native build does, and up to four threads
check. `fork.mjs` explains how. This relies on `--experimental-wasm-memory-control` of V8, which the launcher sets itself,
so another version of Node.js may not have it. If it is missing, if a thread fails or if the program needs more memory
than its part of the 4 GiB, one thread does all the work again with the same result. Nothing is printed before
that is clear. Threads use more memory than one: their snapshots of what the parent has are copies, because V8 cannot copy
pages on write. With `--singleThreaded`, or if the program emits after parsing, one thread checks. `--singleThreaded`
also makes the compiler use just one checker, which can affect which diagnostics it reports, so test and measure that mode
separately.

With `-v8` the translator keeps all that other processes may write in shared words, as for the native build, but
`wt_word_cas` can then also come from a host where one worker owns the memory. `optimize.mjs` puts the
instruction in its place.

Without `STACK_RESERVE` and `WORD_RESERVE` the build gives the main word array 10 GiB of address space and each other
region 512 MiB. Such a module keeps memory64, cannot fork, and is for programs that need more than 2 GiB of words with one
checker each. Leave out `--wasm32` to optimize it. `optimize.mjs` refuses to lower a module that reserves more than 4 GiB.
Compilers before `--wasm-word-reserve` use an equal 2728 MiB per array, and the launcher moves the last regions to fit in
V8. Set `PROFILE=1` for both build and optimization to retain function names.

Run `node --test tools/port/*.test.mjs` to check how the modules are written, read and given memory. See
[measuring full checks](../../docs/speed/profile.md) for profiling builds and how to verify the output.

After preparing the conformance store, check the exact file you plan to use.
For a prepared wasm32 build, run both the corpus and the worker tests.

```sh
python3 -B tools/conform.py run --v8 build/v8-small/o3.wasm \
    --v8-batch 1024 --jobs 2 --report build/v8-small/cases.jsonl
python3 -B tools/port/check_workers.py build/v8-small/o3.wasm
```

`--v8-batch N` compiles the module once per group of up to N cases. Each
case gets new imports, a fresh Wasm instance and its own working directory.
The runner records the exit code and byte boundaries of both output streams
before moving to the next directory. A worker fault or timeout stops the
group. Use `--case` to reproduce a failure and repeat the whole group.
Batch runs skip the fork launcher. The worker tests start the CLI on
programs large enough to fork and check both clean and erroneous code.
Omit `--v8-batch` to start Node for every case. Use `--node PATH` to
choose the runtime. Neither check measures startup performance.

## Memory

One global array of 32-bit words, `MEM`, holds every value except `bool` and numbers of 8 and 16 bits, which have an array
for each type. A pointer is the `u32` position of a value's first word. Position 0 is nil and holds the zero value.
Nothing is freed.

`main.goose` also declares an array `T_in_MEM` for each type. These hold nothing: with `goosew --wasm-word-views`,
`T_in_MEM[p]` is the `T` that starts at word `p` of `MEM`. Its byte address is the fixed base of `MEM` plus `4 * p`.
The base depends on the build. With the native 16 GiB stride, `HEAP` starts at 128 MiB and `MEM` at 32 GiB.
The V8 builds above put `MEM` at 1 GiB and 512 MiB respectively. These are offsets in the Wasm address space.
Only the pages touched need physical memory. `heap.go` has the sizes and `heap.goose` the allocator.

| Go | Goose |
| --- | --- |
| `*T` | position of its first word in `MEM` |
| `[]T` | `Slice { p, n, c }`: position of the first element, length, capacity |
| `string` | `Str { p, n }` in the byte array `HEAP`, which `[]byte` shares |
| interface | `Iface { tag, id }`: dynamic type, and a small value or a position |
| `func` | `Func { tag, env }`: which function, and the position of its captured variables |
| `map[K]V` | position of a `MapHead`; entries keep insertion order |

- Calls through interfaces and function values go through a generated `match` in `go_dispatch.goose`.
- A variable whose address is taken gets a place in `MEM`. A pointer to a field, or to the struct at the start of another
  (`Node`, `Type`), is the position of the outer value plus a constant.
- Ranges over functions, `defer`, labels and forward `goto` become closures, flags and loops. A panic ends the program
  without running deferred calls.
- Goose runs with one thread. Goroutines, channels, `select`, reflection and `recover` are not supported.
- `intrinsics.go` replaces standard functions that are assembly or slower than the runtime's. `overlay/` replaces
  standard files that need reflection.
- `upstream/patches.py` changes upstream's files, and `upstream/overlay/` replaces or adds some. `upstream/common.patch`
  holds what a checker for several processes needs. To change it, edit the derived tree and write the difference to a tree
  derived without it into the file, without the hunks for imports.

`build.sh` reserves 16 GB of addresses for each array, so `MEM` can use all positions that 32 bits can name. Only the
pages in use take memory.

## Speed of a run

- **Prepared library.** The last build step runs the program with `--write-image`. It parses and binds every library
  file, checks the usual library sets, and writes an executable that starts from that memory (`wt_snapshot` in
  wtime-aot). A project whose own files declare no global that the library has, and no global augmentation, does not
  check the library again. `overlay/internal/compiler/prepared.go` has the conditions.
- **Loading.** With `--allow-fork` and at least 16 root files or 16 queued files, three more processes read,
  parse and bind ahead of the one that resolves imports. They fill the program's own arrays in memory that all share, so
  the trees need no copy (`wt_lanes_open` in wtime-aot, `host.OpenLanes` here). The order of files stays upstream's.
  While the first process waits for a file, it finds the imports of others that have arrived (`loadArrived`), or parses
  the last file in the queue itself (`parseQueued`).
  - The names of files go to the parsers over a small table in shared memory (`board.go`), and what they found out comes
    back the same way. A process that waits there costs the others nothing.
  - Parsers without work make huge pages for the lanes in which the checkers will put their types (`wt_lanes_warm` in
    wtime-aot). Those come first in the checkers' own time otherwise.
  Everything that a parser writes for others must be in such an array or in the message about the file. See
  `overlay/internal/compiler/parsers.go`.
- **Comments.** Upstream parses a JSDoc comment when something asks for it, except in JavaScript and if it has `@see` or
  `@link`, because these can use an import. In a declaration file no import is reported as unused, so those comments
  wait there too. Such files then have a smaller `NodeCount`, and a few files go to other checkers than upstream's.
- **Between loading and checking.** Only one process has work then, and it would mostly wait for memory: files and
  resolved imports lie all over what the parsers made. So the first process notes what this step asks of a file while it
  loads that file, in lists that lie together (`programNotes` in `overlay/internal/compiler/notes.go`). The notes are
  about the files as they were loaded: a program that gets other files must set `notes` to nil. The tables of files by
  path are filled while files load as well (`early.go`). Paths that differ only in casing take upstream's way.
- **Processes.** With `--allow-fork` the program forks after parsing, and each process owns some of upstream's checkers.
  The number of checkers and the files of each are upstream's. Processes exchange diagnostics wherever upstream waits
  for all checkers, and the first one prints. Small programs stay in one process. See `workers.go` there.
- **One checker in all processes.** With `--noEmit`, the first process makes a checker in the shared memory before it
  forks, and all processes use it. A type, signature or relation that one of them has found is there for the others. This
  is what upstream's checkers, which share nothing, cannot do: they repeat much of the work.
  - Each process has its own copy of the `Checker` record at the same address, so its stacks, counters, errors and the
    memory for new values are its own. The maps and link stores in the record lead to the same tables.
    Type IDs come from a single counter because upstream uses their order to tell if a recursive type is growing.
  - Nothing locks while it checks. A process finishes a value and then stores its position with compare and swap
    (`words.Publish`, `Claim`, `Intern`). The first one counts, and the others go on with that. Only a change to a map
    locks that map. Reading never does. This relies on the order of stores that x86 guarantees.
  - Waiting for each other's locks costs time on large projects. So instantiations, unions, cached types and signatures
    and the results of relations are in one table that no process ever locks (`answers.go`). It has room for a large
    program before the fork, and further tables next to it if that is not enough. Other maps that all processes add to
    get room for many entries before the fork. A map that never leaves a process is marked with `words.Own` and needs no
    lock. Never mark one that another process can reach.
  - The trees and symbols that the parsers made stay common until the processes go on with checkers of their own
    (`ownTrees`). A checker may store there only the position of links that all agree on, or a value that is the same in
    each process. What others should find out about a node or symbol goes into a link store.
  - What is in progress never goes where others look, or they would take it for a circle or for the result. Upstream
    stores such marks in links and types. `common.patch` moves them into maps of the process, such as `partialTypes`.
  - What a process finds out by checking a node is its own, such as the type of an expression, a resolved call or the
    symbol of a name. Checking an expression also reports errors and leaves function bodies for later. A process that
    took the type from another one would skip both, and the file would seem to have no errors. The types of symbols,
    type nodes and signatures are common.
  - After the fork, no process may append to a list or change an object in place that is from before it, unless it
    belongs to a common table. `EnterCommon` makes new ones, also for pools.
  - Which process comes first differs between runs, and with it for example the order of a union's members. So only the
    answer that a file has no errors counts. Each file with an error is checked again by a new checker of the process
    that owns the file, as upstream does it. An error without a file, or one that leaves a type unknown because of a circle,
    makes every file be checked again.
  - With `declaration` or `composite`, upstream looks for errors in declarations after it found no others, with the
    checkers that checked the files. Here each process does that with the common checker, after each file that it checked
    (`declarer`), so that others can take the files that are left. If there is an error anywhere, the processes make
    checkers of their own, check their files again, and do it as upstream does (`declaresInCommon`). The list of modules
    that export something is made by all processes together (`checker/containers.go`).
  - One type can take a fifth of a whole check, and most files need it. The processes would all work it out at the same
    time, step by step together. So each tells the others which symbol or signature it is working on, and one that needs
    the same sets aside what it has begun and checks other files until the type is there (`aside.go`). It goes on from
    where it was afterwards. Whatever `Checker` keeps about something in progress must be in `begun` there. To test a
    change to this, set `minAsideWeight` to 0 together with `minForkWeight`.
  - The number of checkers is upstream's four on every machine, because what they report can depend on which files each
    one has. But a larger program (`minHelpedWeight`) is checked by as many processes as there are processors, up to
    eight. Those beyond the fourth own no files. They only find files without errors, so the output stays the same.
    With `--checkers`, there are as many processes as checkers. To test eight on a smaller machine, let `processesFor`
    return 8.
  - A program too large for the shared memory, or a run with more than eight checkers, gets separate checkers.
    `fitsInCommon` decides.
  - To test a change here, set `minForkWeight` to 0 and run the conformance cases several times: every case with several
    files then uses the common checker, and a fault may need a certain order. The cases are small, so also change real
    projects at random and compare each full check with that of a build without the change:
    `check_edits.py --against BUILD`. The worst fault is an error that nobody reports.
  - See `overlay/internal/checker/common.go` for the rules and `overlay/internal/compiler/common.go` for the runs.
- **Long files.** Upstream goes back over all earlier flow nodes for each reference and each statement, so the time grows
  with the square of a file's length. `ast.FlowSkip` lets a reference jump over declarations of other names, and
  `isReachableFlowNodeWorker` remembers its answer at some of the nodes. Both keep upstream's results.
- **Repeated questions.** Most unions and comparisons of types that a checker asks for were asked for before, and a third
  of the references in control flow are followed again when a call checks its arguments again. `memo.go` keeps the latest
  answers in small tables of each process. An answer that reported something or met a circle is not kept, because
  whoever asks again needs that too.
- **Instantiations that change nothing.** Half of all instantiations give back the type they were asked for. Types and
  mappers keep which type parameters they are about, in a few bits, so that this shows without a walk through the type.
  Inference skips types without the parameters that it looks for in the same way. See `variables.go`. When in doubt, a type
  must have the bit, or say that it does not know yet.
- **Large unions.** The types of a union are sorted already, so adding some to it is a merge (`sorted.go`), and not a new
  sort of all.
- **Mapped types on demand.** The properties of `{ [P in keyof T]: X }` are made when someone asks for them (`mapped.go`).
  Their order is that of the declarations in `T`.
- **Hidden errors.** A file whose errors are all behind `@ts-expect-error` or `@ts-ignore` is not checked a second time if
  none of them depends on the order of checks.
- **Separate checkers.** The next two points only matter for runs without the common checker.
- **Taking files over.** With `--noEmit`, a checker that is done early checks files of the one that has most left, from the
  end of its list, and near the end of the run the largest file that is left. Errors can depend on what a checker did before, so the result only counts if the file has no errors
  and both checkers met the same circles. Otherwise the file's own checker checks it, as upstream does. To test a change
  here, let every process take files over before its own, set `minForkWeight` to 0, give files to checkers in turn, and
  run the conformance cases. See `collectTakingOver` in `workers.go`.
- **Types from other processes.** A checker that has inferred the type of a module's variable describes it in memory
  that all processes share (`wt_memory_share`), and the other checkers build the type from that instead of checking the
  initializer again. The checker that owns the file always does its own work, so it reports the same errors. A type that
  the format cannot describe is inferred again. This includes types containing an inferred object literal. Making a
  second copy of the literal can turn one member of a union into two. See `overlay/internal/checker/share.go` and
  test the diagnostic with `python3 -B tools/port/check_workers.py build/port/tsc` from the repository root.
  The same test accepts `build/v8-small/o3.wasm` and also exercises inference and narrowing on shared types.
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
    A deep type expansion can hide errors in later statements. The workers send its file index alongside
    diagnostics. An empty entry in the baseline keeps the file marked even when there were no errors.
  - `alike.go` finds that a change inside a function cannot alter its result.
  - If too much is left, the declarations of the changed files are compared as upstream's incremental builds do. That needs
    a checker which works out most types of the program, so with several processes everything is checked instead, up to
    `fastWeight`. The common checker then gets the memory of the lanes anew (`wt_lanes_renew`), because the lanes of the
    process that made the executable hold its trees.
  - If no failed lookup or listing changed, the imports of new and changed files lead where they led before
    (`KeepResolutions`).
  - A change to the global scope, or to a module from outside it, checks everything.
  - **With a checker.** After that, the same process checks the whole program with one checker, compares the errors, and
    writes a second executable that also has this checker, `FILE.warm`. `ts-goose` asks it first. If an edit adds
    nothing to the global scope or another module, this executable usually has the answer. Exit 124 requests the
    parsed image. Exit 123 asks for a full check if only the warm
    checker saw a deep expansion, so the parsed image could skip an unchanged statement. The warm executable never becomes the parent
    of another executable, so nothing that it does has to be undone. Do not make it guess: a refusal costs some
    milliseconds, a wrong answer hides an error. `recheck.go` has the steps:
    - Statements with the same text stay, with all that the checker knows of them. `ast.Splice` puts the others into the old
      file. A symbol that both versions declare stays the same symbol and gets the new contents, so that whoever imports
      it finds them. Where two versions of a statement differ only in bodies of functions, `ast.Graft` replaces those.
    - `names.go` has an index of which top-level statement mentions, declares, imports and exports which name. It finds what
      can depend on a change, and an order for it. Such an order needs all places that a change may reach. If
      these are more than `minPlaces`, or a fifth of the statements in a large program, checking everything is faster and the
      change is refused. The files that most others import are looked at first, so that a refusal comes early.
    - `imports.go` deals with files that come, go or import others than before. `leadsTo` says which files the loader reaches
      from a file, and `walk` leaves them in its order. The image checks that this gives the order of its own program
      (`prepareWalk`), and otherwise refuses any such change. After an edit, the walk says which files the program has.
      A new file gets a place at the end of the list, and `PlaceFiles` tells the checker where it belongs. A file that
      nothing leads to stays in the list, but it is not checked and its errors go.
    - Refused are new files that do more than to declare a module of their own, removed files that others still import or that
      add to something, another order of files that add the same name to something, and a file that answers a question
      which had no answer before (`Unclear` in `checkcache.Changes`). If other files come in another order, so is any error whose
      text could tell (`tellsOrder`).
    - An edit of a `package.json` file counts if it only changes scripts, dependencies or `exports`, and every name that
      the program imports from the package leads where it led before (`takePackages`).
    - In this order, the checker forgets a statement (`forget.go`) and finds out anew what it declares. If that is the same as
      before, the change goes no further. `result.go` compares two versions of a type by describing the types that the
      statement itself makes. All other types are the same if they are the same object.
    - Statements that depend on each other, such as a component and its route, are forgotten together and then compared
      (`StayTogether`). An error that such a comparison meets in the statement itself is dropped, and the check finds it again.
    - Where the checker enters a circle of inferred types decides what it finds there. So a change is refused if the checker
      met one (`meetsCircle`), or one that a call hid and there are errors. No such circle is reported in code without errors.
    - An application that adds its own types to a library makes most of both depend on each other. So what a statement adds to
      another module only counts if it did change, and then the change is followed once more from there
      (`followJoined`).
    - `again.go` checks what was forgotten, from `parallelWeight` in several processes that each have a copy of the checker.
      The other errors are kept, and move with their statements.
    - With `declaration` or `composite`, a program without other errors can have some about its declaration files.
      `declares.go` asks for these in every file that the edit reached. Whether a declaration can name a type also depends on
      what other files export, so the checker notes what each file names (`checker/named.go`), and a file is asked again if
      one of those statements is gone. If there is such an error, the image without a checker checks everything.
      Errors about declarations are never kept in an image.
    - A symbol that another file adds to has a merged copy in the checker, so an edit of either is refused. So is an error that
      depends on the order of checks, as in a circle of inferred types.
    - `FILE.state` says whether this executable is there, being made (a number) or due for replacement. That is so
      after four changed files or a run of more than 60 ms: `ts-goose` then has a new one made in the background.
    - `check_warm.py BUILD PROGRAMS...` asks it about random edits and compares each answer with a full check.
      Edits of real projects find few mistakes. Edits of every conformance program with modules find most: write each
      into a directory of its own with a `tsconfig.json`, and add `export {};` to those with one file.
      A missing image fails by default. For large programs use a disk-backed temporary directory with space for
      both images, one job, and an explicit coverage floor. For example, from the repository root, with an
      installed T3 checkout alongside this one, run

          TMPDIR="$PWD/build" python3 -B tools/port/check_warm.py build/port ../t3code/apps/web --jobs 1 --edits 20 --seed 34 --min-answers 1 --keep build/wrong

      For mixed corpora use `--allow-missing`. A stuck numeric writer mark still fails after `--image-timeout`
      seconds (default 120). A mark alone cannot tell whether the writer is alive. Look for an empty warm file,
      a refusal reason in the state file, available disk space and process termination or memory pressure.
      The seed includes the program path as supplied. Replay with that spelling and the same original files, or
      use a clean copy of the project, overlay the saved `before/` files, prime the cache and overlay `after/` in
      one step. Each saved case has the attempted edit number, arguments, raw exit codes, stdout and stderr.
      Only codes 100 through 102 count as direct answers. The coverage floor applies to the run as a whole.
    - Some errors depend on the order in which TypeScript compares types: a comparison of nested types can stop and assume
      success, and which types count as nested depends on when they were made. The checker notes the nodes where another
      order could have stopped (`TakeDecided` in `memo.go`). If one is checked again, the errors of its statement must stay
      the same. In an edited file with such a node, no other code that goes away, is new or is checked again may compare
      types of the same origins. A file that did use the shortcut, or a recursive assumption and has errors, is refused as
      a whole. `check_kept.py` has reductions of `nestedGenericArrayAssignabilityAfterErrors.ts` and
      `relationMaybeCheckOrder.ts`. Orders that involve several files and cycles across modules can still cause differences.
  - `check_kept.py BUILD` has edits that once went wrong. `check_edits.py BUILD PROGRAMS...` edits programs at random and
    compares with full checks. `check_files.py BUILD PROGRAMS...` adds, removes, renames and reorders files. It works
    on temporary copies. Set `--jobs` to check several programs at once. Each program has its own random sequence.
    Set `--seconds` high enough for a full pass and check the number visited. Use `--reference BUILD` for full checks
    with an earlier compiler and `--keep DIRECTORY` to save a mismatched pair.
    `--report FILE` records the counts for every program in JSONL, with null counts if time ran out.
    An edit can leave all source paths and bytes unchanged. The tool still compares those replies and reports them
    separately. A pass requires at least one matching direct answer after a change.
    Run these tests after any change here. The conformance tests alone do not cover these rules.
