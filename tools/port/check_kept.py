"""Checks that a run from a kept program prints what a full check prints, for edits that once did or easily could go wrong.

python3 -B tools/port/check_kept.py DIRECTORY-OF-BUILD

check_edits.py does the same with random edits.
"""

import json
import subprocess
import sys
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from check_warm import GRANTS

STRICT = {"compilerOptions": {"noEmit": True, "strict": True, "module": "esnext", "moduleResolution": "bundler", "target": "es2022"}}
JSX = {"compilerOptions": {**STRICT["compilerOptions"], "jsx": "react"}}
UNUSED = {"compilerOptions": {**STRICT["compilerOptions"], "noUnusedLocals": True}}
REACHED = {"compilerOptions": {**STRICT["compilerOptions"], "allowUnreachableCode": False}}
# Enough importers that ts-goose compares declarations before it checks them.
MANY = {f"use{i}.ts": "import { size, a } from './m';\nexport const x = [\n" + "  size(1) + 1,\n" * 1500 + "];\nexport const y: number = a.x;\n" for i in range(3)}

PRIVATE = {"a.ts": "import { C } from './m';\nexport const x: C<number>[] = [\n" + "  new C<string>(),\n" * 1500 + "];\n"}

# A name, the files before, and what the edit writes..
CASES = [
    ("a function's result", {"a.ts": "export function f() { return 1; }\n", "b.ts": "import { f } from './a';\nconst n: number = f();\n"},
     {"a.ts": "export function f() { return ''; }\n"}),
    ("a name through two files", {"a.ts": "export type T = number;\n", "b.ts": "export * from './a';\n", "c.ts": "import { T } from './b';\nexport const t: T = 1;\n"},
     {"a.ts": "export type T = string;\n"}),
    ("a default export", {"a.ts": "const v = 1;\nexport default v;\n", "b.ts": "import v from './a';\nconst n: number = v;\n"}, {"a.ts": "const v = '';\nexport default v;\n"}),
    ("a narrowing before a return", {"a.ts": "export function f(x: string | number) {\n  return x;\n}\n", "b.ts": "import { f } from './a';\nconst n: string = f('');\n"},
     {"a.ts": "export function f(x: string | number) {\n  if (typeof x === 'number') throw 1;\n  return x;\n}\n"}),
    ("a new project file", {"../tsconfig.json": {"compilerOptions": {"noEmit": True, "strict": False}}, "tsconfig.json": None, "a.ts": "export function f(x) { return x; }\n"}, {"tsconfig.json": STRICT}),
    ("a removed base", {"base.json": STRICT, "tsconfig.json": {"extends": "./base.json", "compilerOptions": {"noEmit": True}}, "a.ts": "export function f(x: number) { return x; }\n"},
     {"base.json": None}),
    ("no longer ts-nocheck", {"a.ts": "// @ts-nocheck\nexport const a = 1;\nconst b: string = 2;\n"}, {"a.ts": "export const a = 1;\nconst b: string = 2;\n"}),
    ("an ignored error", {"a.ts": "export const a = 1;\n// @ts-ignore\nconst b: string = 2;\n"}, {"a.ts": "export const a = 1;\nconst b: string = 2;\n"}),
    ("two edits, one through the other", {"k.ts": "export interface Foo { x: number }\n",
      "m.ts": "import { Foo } from './k';\nexport const a: Foo = null!;\nexport const size = (n: number) => {\n  return n;\n};\n", **MANY},
     {"k.ts": "export interface Foo { x: string }\n", "m.ts": "import { Foo } from './k';\nexport const a: Foo = null!;\nexport const size = (n: number) => {\n  return n + 1;\n};\n"}),
    ("declarations that stay the same", {"m.ts": "export const a = { x: 1 };\nexport const size = (n: number) => {\n  return n;\n};\n", **MANY},
     {"m.ts": "export const a = { x: 2 };\nexport const size = (n: number) => {\n  return n + 1;\n};\nconst wrong: string = 1;\n"}),
    ("an augmentation of the changed module", {"g.ts": "export interface Foo { x: number }\n", "f.ts": "import './g';\ndeclare module './g' { interface Foo { x: number } }\n"},
     {"g.ts": "export interface Foo { x: string }\n"}),
    ("a name in an augmentation", {"g.ts": "export interface Foo { x: Bar }\nexport type Bar = number;\n",
      "f.ts": "import './g';\ndeclare module './g' { interface Foo { y: Bar } }\n", "h.ts": "import { Foo } from './g';\nexport const y: number = (null! as Foo).y;\n"},
     {"g.ts": "export interface Foo { x: Bar }\nexport type Bar = string;\n"}),
    ("a new augmentation", {"a.ts": "export {};\n", "b.ts": "export const n = [].added;\n"}, {"a.ts": "export {};\ndeclare global { interface Array<T> { added: T } }\n"}),
    ("the factory of a pragma", {"tsconfig.json": JSX, "h.ts": "export function h(): any {}\nexport namespace h { export namespace JSX { export interface Element { a: 1 } export interface IntrinsicElements { div: {} } } }\n",
      "f.tsx": "/** @jsx h */\nimport { h } from './h';\nexport const el = <div />;\n", "g.ts": "import { el } from './f';\nexport const one: 1 = el.a;\n"},
     {"h.ts": "export function h(): any {}\nexport namespace h { export namespace JSX { export interface Element { a: 2 } export interface IntrinsicElements { div: {} } } }\n"}),
    ("an unused name", {"tsconfig.json": UNUSED, "a.ts": "const a = 1;\nexport const b = a;\n"}, {"a.ts": "const a = 1;\nexport const b = 1;\n"}),
    ("a suggestion in another file's error", {"a.ts": "export const value = 1;\n", "b.ts": "import { valeu } from './a';\nvaleu;\n"}, {"a.ts": "export const other = 1;\n"}),
    ("a name that was not exported", {"a.ts": "export const value = 1;\n", "b.ts": "import { local } from './a';\nlocal;\n"}, {"a.ts": "export const value = 1;\nconst local = 1;\n"}),
    ("a circle", {"a.ts": "import { b } from './b';\nexport const a = () => 1;\n", "b.ts": "import { a } from './a';\nexport const b = () => a();\n"},
     {"a.ts": "import { b } from './b';\nexport const a = () => b();\n"}),
    ("a property on a function", {"a.ts": "export function f() {}\nf.x = 1;\n", "b.ts": "import { f } from './a';\nconst n: number = f.x;\n"}, {"a.ts": "export function f() {}\nf.x = '';\n"}),
    ("an overload without its function", {"a.ts": "export function f(a: 1): void;\nexport function f(a: any) {}\n"}, {"a.ts": "export function f(a: 1): void;\nexport function g(a: any) {}\n"}),
    ("a new file that resolves an import", {"a.ts": "import { x } from './x';\nconst n: number = x;\n"}, {"x.ts": "export const x = '';\n"}),
    ("a removed file", {"a.ts": "import { x } from './x';\nconst n: number = x;\n", "x.ts": "export const x = 1;\n"}, {"x.ts": None}),
    ("a function that decides an assertion", {"b.ts": "export declare const box: { value: unknown; infer<T>(f: () => T): asserts this is { value: T } };\n",
      "a.ts": "import { box } from './b';\nbox.infer(() => 1);\nexport const result: number = box.value;\n"},
     {"a.ts": "import { box } from './b';\nbox.infer(() => '');\nexport const result: number = box.value;\n"}),
    ("a name in a function that decides an assertion", {"b.ts": "export declare const box: { value: unknown; infer<T>(f: () => T): asserts this is { value: T } };\n", "c.ts": "export const c = 1;\n",
      "a.ts": "import { box } from './b';\nimport { c } from './c';\nbox.infer(() => c);\nexport const result: number = box.value;\n"},
     {"c.ts": "export const c = '';\n"}),
    ("a throw in a function called at once", {"tsconfig.json": REACHED, "a.ts": "const unused = (() => { return 1; })();\nexport const value = 1;\n"},
     {"a.ts": "const unused = (() => { throw new Error(); })();\nexport const value = 1;\n"}),
    ("a throw in a static block", {"tsconfig.json": REACHED, "a.ts": "class A { static { } }\nexport const value = 1;\n"},
     {"a.ts": "class A { static { throw new Error(); } }\nexport const value = 1;\n"}),
    ("a throw in a function called at once in a function", {"a.ts": "export const f = () => {\n  const a = (() => { return 1; })();\n};\n", "b.ts": "import { f } from './a';\nexport const n: undefined = f();\nf().x;\n"},
     {"a.ts": "export const f = () => {\n  const a = (() => { throw 1; })();\n};\n"}),
    ("a removed file that the project names", {"tsconfig.json": {**STRICT, "files": ["a.ts", "b.ts"]}, "a.ts": "export const a = 1;\n", "b.ts": "export const b = 1;\n"}, {"b.ts": None}),
    ("a new project file below another", {"../tsconfig.json": STRICT, "tsconfig.json": None, "a.ts": "export const value: number = null;\n"},
     {"tsconfig.json": {"extends": "../tsconfig.json", "compilerOptions": {"strictNullChecks": False}}}),
    ("an assertion of the console", {"c.d.ts": "interface Console { assert(condition: unknown): asserts condition; }\n",
      "a.ts": "export function f(x: string | number) {\n  console.assert(typeof x === 'string');\n  return x;\n}\n", "b.ts": "import { f } from './a';\nexport const s: string = f('');\n"},
     {"a.ts": "export function f(x: string | number) {\n  return x;\n}\n"}),
    ("a log that is an assertion", {"c.ts": "export {};\ndeclare global { interface Console { log(condition: boolean): asserts condition } }\n",
      "a.ts": "export function f(x: string | number) {\n  console.log(typeof x === 'string');\n  return x;\n}\n", "b.ts": "import { f } from './a';\nexport const s: string = f('');\n"},
     {"a.ts": "export function f(x: string | number) {\n  return x;\n}\n"}),
    ("a private type that decides the variance", {"m.ts": "export class C<T> { private value!: number; }\n", **PRIVATE}, {"m.ts": "export class C<T> { private value!: T; }\n"}),
    ("a #private type that decides the variance", {"m.ts": "export class C<T> { #value!: number; }\n", **PRIVATE}, {"m.ts": "export class C<T> { #value!: T; }\n"}),
    ("a private type behind a local name", {"m.ts": "type L<T> = number;\nexport class C<T> { private value!: L<T>; }\n", **PRIVATE}, {"m.ts": "type L<T> = T;\nexport class C<T> { private value!: L<T>; }\n"}),
    ("a private type through an index", {"m.ts": "export class C { private value = 1; }\n", "a.ts": "import { C } from './m';\nexport const x: number[] = [\n" + "  new C()['value'],\n" * 1500 + "];\n"},
     {"m.ts": "export class C { private value = ''; }\n"}),
    ("a circle of type imports", {"tsconfig.json": {"compilerOptions": {"types": [], "target": "es2015", "module": "commonjs", "noEmit": True}, "files": ["a.ts", "b.ts", "c.ts", "d.ts"]},
      "a.ts": "class A {}\nexport type { A };\n", "b.ts": "import { A } from './a';\ndeclare const a: A;\nnew A();\n", "c.ts": "import type { A } from './a';\nexport = A;\n",
      "d.ts": "import { A } from './a';\nexport = A;\n"},
     {"a.ts": "import type { A } from './a';\nexport = A;\n", "c.ts": "class A {}\nexport type { A };\n"}),
    ("errors that stay the same when a type moves", {"a.ts": "export interface A { a: 1 }\n", "b.ts": "import { A } from './a';\nexport const b: A = {};\n"}, {"a.ts": "\n\nexport interface A { a: 1 }\n"}),
]


# Edits inside functions that change errors elsewhere or could seem to. The image with a checker must not answer the
# first kind, and what it answers must be right. Each is a name, the files before, the edit, and whether it can answer.
BODY = "export function f(x: string | number, y: string[]) {\n  const a = y.length;\n  return x;\n}\nexport const after = f(1, []);\n"
NEVER = "function fail(): never {\n  throw new Error();\n}\nfunction check(x: unknown): asserts x is string {}\nexport function f(x: string | number) {\n  void 0;\n  return x;\n}\nexport const after: string | number = f(1);\n"
GROWS = "export function f() {\n  const list = [];\n  list.push(1);\n  return list;\n}\nexport const after: number[] = f();\n"
SHAPE = "export function f(a: number) {\n  return { b: a + 1, c: [a], g: () => a };\n}\nexport const first: number = f(1).b;\nexport const second: number = f(1).g();\nexport const third: number[] = f(1).c;\n"
CIRCLE = "export function f(n: number) {\n  return 1 as number;\n}\nexport function g(n: number) {\n  return f(n);\n}\n"
METHODS = "export class C {\n  f(n: number) {\n    return 1;\n  }\n  g(n: number) {\n    return this.f(n);\n  }\n}\n"
INSIDE = [
    ("a new constant", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b = a + 1;\n  return")}, True),
    ("a new error", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b: string = a;\n  return")}, False),
    ("a new error that is only found late", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b = () => { const c: string = a; };\n  return")}, False),
    ("a parameter that is assigned", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  y = [];\n  return")}, None),
    ("a parameter that is assigned after a function uses it", {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n}\n"},
     {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n  x = 1;\n}\n"}, False),
    ("a parameter that is no longer assigned", {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x);\n  }\n  x = 1;\n}\n"},
     {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n}\n"}, True),
    ("a predicate that a body implies", {"a.ts": "export const f = (x: string | null) => {\n  return x !== null;\n};\n", "b.ts": "import { f } from './a';\nconst all: string[] = ['', null].filter(f);\n"},
     {"a.ts": "export const f = (x: string | null) => {\n  return x !== '';\n};\n"}, False),
    ("another yield", {"a.ts": "export function* f() {\n  yield 1;\n}\n", "b.ts": "import { f } from './a';\nfor (const n of f()) { const m: number = n; }\n"},
     {"a.ts": "export function* f() {\n  yield 1;\n  yield '';\n}\n"}, False),
    ("a variable of the file", {"a.ts": "let x: string | undefined;\nexport function f(): void {\n  void 0;\n}\nx = '';\nf();\nx.length;\n"},
     {"a.ts": "let x: string | undefined;\nexport function f(): void {\n  x = undefined;\n}\nx = '';\nf();\nx.length;\n"}, None),
    ("an array of the file that evolves", {"a.ts": "let x;\nexport function f(): void {\n  void 0;\n}\nx = 1;\nexport const y: number = x;\n"},
     {"a.ts": "let x;\nexport function f(): void {\n  x = '';\n}\nx = 1;\nexport const y: number = x;\n"}, None),
    ("a type inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  type T = { [K in 'a' | 'b']: K };\n  const t: T = { a: 'a', b: 'b' };\n  return")}, True),
    ("a class inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  class C<T> { constructor(readonly t: T) {} }\n  new C(a).t.toFixed();\n  return")}, True),
    ("a function inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  function g(n: number): number { return n ? g(n - 1) : a; }\n  g(a);\n  return")}, True),
    ("a name that is declared twice", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const a = 1;\n  return")}, False),
    ("a name that hides an import", {"b.ts": "export const n = 1;\n", "a.ts": "import { n } from './b';\nexport function f(): void {\n  n.toFixed();\n}\n"},
     {"a.ts": "import { n } from './b';\nexport function f(): void {\n  const n = '';\n  n.length;\n}\n"}, True),
    ("a method", {"a.ts": "export class C {\n  private n = 1;\n  m(): number {\n    return this.n;\n  }\n}\n"}, {"a.ts": "export class C {\n  private n = 1;\n  m(): number {\n    const k = this.n;\n    return k + 1;\n  }\n}\n"}, True),
    ("a constructor", {"a.ts": "export class C {\n  n;\n  constructor() {\n    this.n = 1;\n  }\n}\nexport const k: number = new C().n;\n"},
     {"a.ts": "export class C {\n  n;\n  constructor() {\n    this.n = '';\n  }\n}\nexport const k: number = new C().n;\n"}, False),
    ("a comment that ignores errors", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  // @ts-expect-error\n  return")}, False),
    ("another import", {"b.ts": "export const n = 1;\n", "a.ts": BODY}, {"a.ts": BODY.replace("  return", "  void import('./missing');\n  return")}, False),
    ("an unreachable statement", {"tsconfig.json": REACHED, "a.ts": BODY}, {"a.ts": BODY.replace("  return x;", "  return x;\n  void 0;")}, False),
    ("a body that no longer returns", {"a.ts": "export function f(x: number): number {\n  if (x) return 1;\n  return 2;\n}\n"}, {"a.ts": "export function f(x: number): number {\n  if (x) return 1;\n}\n"}, False),
    ("a syntax error", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const (\n  return")}, False),
    ("a use of a later constant", {"a.ts": "export function f() {\n  return 1 as number;\n}\nexport const c = f();\n"}, {"a.ts": "export function f() {\n  c;\n  return 1 as number;\n}\nexport const c = f();\n"}, None),
    ("a call that never returns", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  fail();\n  void")}, False),
    ("a call that no longer never returns", {"a.ts": NEVER.replace("  void", "  fail();\n  void")}, {"a.ts": NEVER}, False),
    ("a call that narrows", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  check(x);\n  void")}, False),
    ("a call that does nothing", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  String(x);\n  void")}, True),
    ("an array that grows", {"a.ts": GROWS}, {"a.ts": GROWS.replace("  return", "  list.push('');\n  return")}, False),
    ("an array that grows in a constant", {"a.ts": GROWS}, {"a.ts": GROWS.replace("  return", "  const n = list.push('');\n  return")}, False),
    ("another result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("a + 1", "`${a}`")}, False),
    ("another result of a function in the result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("() => a", "() => `${a}`")}, False),
    ("another name in the result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("c: [", "d: [")}, False),
    ("an equal result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("a + 1", "a * 2").replace("[a]", "[a, 3]")}, True),
    ("an equal result with another path", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("  return", "  if (a > 3) return { b: 1, c: [1], g: () => 5 };\n  return")}, None),
    ("a circle through another function", {"a.ts": CIRCLE}, {"a.ts": CIRCLE.replace("  return 1", "  if (n) return g(n);\n  return 1")}, False),
    ("a function that calls itself", {"a.ts": CIRCLE}, {"a.ts": CIRCLE.replace("  return 1", "  if (n) return f(n - 1);\n  return 1")}, True),
    ("a circle through another file", {"a.ts": "import { g } from './b';\n" + CIRCLE.split("export function g")[0], "b.ts": "import { f } from './a';\nexport function g(n: number) {\n  return f(n);\n}\n"},
     {"a.ts": "import { g } from './b';\n" + CIRCLE.split("export function g")[0].replace("  return 1", "  if (n) return g(n);\n  return 1")}, False),
    ("a circle through a method", {"a.ts": METHODS}, {"a.ts": METHODS.replace("return 1", "return n ? this.g(n) : 1")}, False),
    ("two functions", {"a.ts": BODY + BODY.replace("f(", "g(").replace("after", "later")},
     {"a.ts": BODY.replace("  return", "  a.toFixed();\n  return") + BODY.replace("f(", "g(").replace("after", "later").replace("  return", "  const z = [a];\n  return")}, True),
]


def settled(cache):
    """Waits until no process makes an image with a checker, and returns that image if there is one."""
    deadline = time.monotonic() + 20
    time.sleep(0.02)
    while time.monotonic() < deadline and any(path.read_text().isdigit() for path in cache.glob("*.state")):
        time.sleep(0.01)
    return next((path for path in cache.glob("*.warm") if path.stat().st_size), None)


def images(cache):
    """Waits for a whole image, which is written after the run that it is of."""
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        found = [path for path in cache.glob("*.image") if path.stat().st_size > 1_000_000]
        if found:
            return found
        time.sleep(0.01)
    return []


def main():
    compiler = str(Path(sys.argv[1]).resolve() / "ts-goose")
    failed = 0
    # Each edit is made while there is only the image without a checker, or perhaps both, and then when there are both.
    for name, before, edit, answers, wait in [(*case, None, wait) for case in CASES for wait in (False, True)] + [(*case, True) for case in INSIDE]:
        with TemporaryDirectory(prefix="kept", ignore_cleanup_errors=True) as scratch:
            project, cache = Path(scratch).resolve() / "parent/project", Path(scratch) / "cache"
            project.mkdir(parents=True)

            def write(files):
                for path, text in files.items():
                    if text is None:
                        (project / path).unlink(missing_ok=True)
                    else:
                        (project / path).write_text(text if isinstance(text, str) else json.dumps(text))

            def run(*more):
                result = subprocess.run([compiler, *more, "--noEmit", "--pretty", "false"], cwd=project, capture_output=True, text=True)
                return result.returncode, result.stdout, result.stderr

            def kept():
                return run("--check-cache", str(cache))

            write({"tsconfig.json": STRICT, **before})
            problem = None if kept() == run() else "first run"
            if not images(cache):
                problem = "no image"
            old = run()
            warm = settled(cache) if wait else None
            write(edit)
            if answers is not None:
                if not warm:
                    problem = "no image with a checker"
                else:
                    direct = [str(warm), *GRANTS, "--check-cache", str(cache), "--check-image", str(warm)[:-len(".warm")], "--noEmit", "--pretty", "false"]
                    if (subprocess.run(direct, cwd=project, capture_output=True).returncode != 124) != answers:
                        problem = f"the image with a checker {'gives no' if answers else 'gives an'} answer"
            found, expected = kept(), run()
            if old == expected and "stay the same" not in name and (name, before, edit) in CASES:
                problem = "the edit does not change the output"
            if found != expected:
                problem = f"found {found}, expected {expected}"
            # Later runs start from what the last one left. Take the edit back, repeat that, and make the edit again.
            undo = {path: before.get(path, STRICT if path == "tsconfig.json" else None) for path in edit}
            for step, files, expected in ("taken back", undo, old), ("unchanged", {}, old), ("made again", edit, expected):
                write(files)
                if wait:
                    settled(cache)
                found = kept()
                if not problem and found != expected:
                    problem = f"{step}: found {found}, expected {expected}"
            if problem:
                failed += 1
                print(f"{name}{' (settled)' if wait else ''}: {problem}")

    # An error suggests the extension of a file that exists. The question stays while other files change, and when the edit
    # that led to it was in an earlier run.
    with TemporaryDirectory(prefix="kept", ignore_cleanup_errors=True) as scratch:
        project, cache = Path(scratch) / "project", Path(scratch) / "cache"
        project.mkdir()
        (project / "tsconfig.json").write_text(json.dumps({"compilerOptions": {"noEmit": True, "strict": True, "module": "nodenext"}}))
        (project / "package.json").write_text('{ "type": "module" }')
        (project / "a.ts").write_text("import { x } from './missing';\nexport const a = x;\n")
        (project / "b.ts").write_text("// @ts-nocheck\nimport { y } from './absent';\nexport const b = y;\n")
        command = [compiler, "--check-cache", str(cache), "--noEmit", "--pretty", "false"]
        subprocess.run(command, cwd=project, capture_output=True)
        images(cache)
        for name, path, text in (
            ("another new file", "other.ts", "export const other = 1;\n"),
            ("a new question", "b.ts", "import { y } from './absent';\nexport const b = y;\n"),
            ("an edit elsewhere", "other.ts", "export const other = 2;\n"),
            ("a file for the suggestion", "missing.ts", "export const x = 1;\n"),
            ("a file for the new question", "absent.json", "{}"),
        ):
            (project / path).write_text(text)
            found = subprocess.run(command, cwd=project, capture_output=True).stdout
            expected = subprocess.run([compiler, *command[3:]], cwd=project, capture_output=True).stdout
            if found != expected:
                failed += 1
                print(f"{name}: found {found}, expected {expected}")

    # While a directory is the same, nothing asks again for the files that it did not have. That is only known of one that
    # was last changed well before the first run.
    with TemporaryDirectory(prefix="kept", ignore_cleanup_errors=True) as scratch:
        scratch = Path(scratch)
        project, cache = scratch / "project", scratch / "cache"
        (project / "d").mkdir(parents=True)
        (scratch / "other").mkdir()
        (scratch / "other/e.ts").write_text("export const e = '';\n")
        (project / "tsconfig.json").write_text(json.dumps({**STRICT, "files": ["a.ts"]}))
        (project / "a.ts").write_text("import { x } from './x';\nimport { l } from './link';\nimport { e } from './d/e';\nconst all: number[] = [x, l, e];\n")
        (project / "link.ts").symlink_to(scratch / "target.ts")
        time.sleep(2.1)
        command = [compiler, "--check-cache", str(cache), "--noEmit", "--pretty", "false"]
        last = subprocess.run(command, cwd=project, capture_output=True).stdout
        images(cache)
        for name, change in (
            ("the target of a link", lambda: (scratch / "target.ts").write_text("export const l = '';\n")),
            ("a file in a directory", lambda: (project / "d/e.ts").write_text("export const e = 1;\n")),
            ("a file in the project", lambda: (project / "x.ts").write_text("export const x = '';\n")),
            ("another directory", lambda: ((project / "d").rename(scratch / "old"), (project / "d").symlink_to(scratch / "other"))),
        ):
            change()
            found = subprocess.run(command, cwd=project, capture_output=True).stdout
            expected = subprocess.run([compiler, *command[3:]], cwd=project, capture_output=True).stdout
            if found != expected or found == last:
                failed += 1
                print(f"{name}: found {found}, expected {expected}, before {last}")
            last = found

    # An image that a crash left empty or cut off is replaced, and what an ended process left behind goes away.
    with TemporaryDirectory(prefix="kept", ignore_cleanup_errors=True) as scratch:
        project, cache = Path(scratch) / "project", Path(scratch) / "cache"
        project.mkdir()
        (project / "a.ts").write_text("const a: string = 1;\n")
        for options, keeps in (STRICT, True), ({"compilerOptions": {**STRICT["compilerOptions"], "declaration": True}}, False):
            (project / "tsconfig.json").write_text(json.dumps(options))
            command = [compiler, "--check-cache", str(cache), "--noEmit", "--pretty", "false"]
            expected = subprocess.run(command, cwd=project, capture_output=True)
            if keeps:
                image = images(cache)[0]
                for text in "", "damaged":
                    Path(f"{image}.latest").write_text(text)
                    found = subprocess.run(command, cwd=project, capture_output=True)
                    if (found.returncode, found.stdout) != (expected.returncode, expected.stdout):
                        failed += 1
                        print(f"damaged errors of the last run: {found}")
                for size in 0, 100, 1_000_000:
                    warm = settled(cache)
                    for damaged in filter(None, (image, warm)):
                        with open(damaged, "r+b") as file:
                            file.truncate(size)
                    found = subprocess.run(command, cwd=project, capture_output=True)
                    if (found.returncode, found.stdout) != (expected.returncode, expected.stdout) or not images(cache):
                        failed += 1
                        print(f"an image of {size} bytes: {found}")
            else:
                # It has no image, so its result is stored.
                entries = [path for path in cache.iterdir() if path.suffix not in (".image", ".latest", ".state", ".warm") and path.stat().st_size]
                if not entries:
                    failed += 1
                    print("a project that cannot be kept has no stored result")
    total = 2 * len(CASES) + len(INSIDE) + 15
    print(f"{failed} of {total} failed" if failed else f"All {total} matched")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
