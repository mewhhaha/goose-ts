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
    for name, before, edit in CASES:
        with TemporaryDirectory(prefix="kept") as scratch:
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
            write(edit)
            found, expected = kept(), run()
            if old == expected and "stay the same" not in name:
                problem = "the edit does not change the output"
            if found != expected:
                problem = f"found {found}, expected {expected}"
            # Later runs start from what the last one left. Take the edit back, repeat that, and make the edit again.
            undo = {path: before.get(path, STRICT if path == "tsconfig.json" else None) for path in edit}
            for step, files, expected in ("taken back", undo, old), ("unchanged", {}, old), ("made again", edit, expected):
                write(files)
                found = kept()
                if not problem and found != expected:
                    problem = f"{step}: found {found}, expected {expected}"
            if problem:
                failed += 1
                print(f"{name}: {problem}")

    # An error suggests the extension of a file that exists. The question stays while other files change, and when the edit
    # that led to it was in an earlier run.
    with TemporaryDirectory(prefix="kept") as scratch:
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
    with TemporaryDirectory(prefix="kept") as scratch:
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
    with TemporaryDirectory(prefix="kept") as scratch:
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
                    with open(image, "r+b") as file:
                        file.truncate(size)
                    found = subprocess.run(command, cwd=project, capture_output=True)
                    if (found.returncode, found.stdout) != (expected.returncode, expected.stdout) or not images(cache):
                        failed += 1
                        print(f"an image of {size} bytes: {found}")
            else:
                # It has no image, so its result is stored.
                entries = [path for path in cache.iterdir() if path.suffix not in (".image", ".latest") and path.stat().st_size]
                if not entries:
                    failed += 1
                    print("a project that cannot be kept has no stored result")
    print(f"{failed} of {len(CASES) + 15} failed" if failed else f"All {len(CASES) + 15} matched")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
