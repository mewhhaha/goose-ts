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
    ("a fragment without its factory", {"tsconfig.json": JSX, "r.d.ts": "declare global { namespace JSX { interface IntrinsicElements { [e: string]: any } } }\nexport function dom(): void;\n",
      "f.tsx": "/** @jsx dom */\nimport { dom } from './r';\n<><h></h></>;\n"}, {"r.d.ts": "declare global { namespace JSX { interface IntrinsicElements { p: any } } }\nexport function dom(): void;\n"}),
    ("a fragment whose factory goes", {"tsconfig.json": JSX, "r.ts": "export const createElement: any = 1, Fragment: any = 2;\ndeclare global { namespace JSX { interface IntrinsicElements { [e: string]: any } } }\n",
      "f.tsx": "import * as React from './r';\nexport const x = <><p /></>;\n"}, {"f.tsx": "import * as Other from './r';\nexport const x = <><p /></>;\n"}),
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


# Edits for the image with a checker. Each is a name, the files before, the edit, and whether this image must answer. None:
# it can. These are inside functions.
BODY = "export function f(x: string | number, y: string[]) {\n  const a = y.length;\n  return x;\n}\nexport const after = f(1, []);\n"
NEVER = "function fail(): never {\n  throw new Error();\n}\nfunction check(x: unknown): asserts x is string {}\nexport function f(x: string | number) {\n  void 0;\n  return x;\n}\nexport const after: string | number = f(1);\n"
GROWS = "export function f() {\n  const list = [];\n  list.push(1);\n  return list;\n}\nexport const after: number[] = f();\n"
SHAPE = "export function f(a: number) {\n  return { b: a + 1, c: [a], g: () => a };\n}\nexport const first: number = f(1).b;\nexport const second: number = f(1).g();\nexport const third: number[] = f(1).c;\n"
CIRCLE = "export function f(n: number) {\n  return 1 as number;\n}\nexport function g(n: number) {\n  return f(n);\n}\n"
METHODS = "export class C {\n  f(n: number) {\n    return 1;\n  }\n  g(n: number) {\n    return this.f(n);\n  }\n}\n"
INSIDE = [
    ("a new constant", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b = a + 1;\n  return")}, True),
    ("a new error", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b: string = a;\n  return")}, True),
    ("a new error that is only found late", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const b = () => { const c: string = a; };\n  return")}, True),
    ("a parameter that is assigned", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  y = [];\n  return")}, None),
    ("a parameter that is assigned after a function uses it", {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n}\n"},
     {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n  x = 1;\n}\n"}, True),
    ("a parameter that is no longer assigned", {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x);\n  }\n  x = 1;\n}\n"},
     {"a.ts": "export function f(x: string | number): void {\n  if (typeof x === 'string') {\n    [1].map(() => x.length);\n  }\n}\n"}, True),
    ("a predicate that a body implies", {"a.ts": "export const f = (x: string | null) => {\n  return x !== null;\n};\n", "b.ts": "import { f } from './a';\nconst all: string[] = ['', null].filter(f);\n"},
     {"a.ts": "export const f = (x: string | null) => {\n  return x !== '';\n};\n"}, True),
    ("another yield", {"a.ts": "export function* f() {\n  yield 1;\n}\n", "b.ts": "import { f } from './a';\nfor (const n of f()) { const m: number = n; }\n"},
     {"a.ts": "export function* f() {\n  yield 1;\n  yield '';\n}\n"}, True),
    ("a variable of the file", {"a.ts": "let x: string | undefined;\nexport function f(): void {\n  void 0;\n}\nx = '';\nf();\nx.length;\n"},
     {"a.ts": "let x: string | undefined;\nexport function f(): void {\n  x = undefined;\n}\nx = '';\nf();\nx.length;\n"}, None),
    ("an array of the file that evolves", {"a.ts": "let x;\nexport function f(): void {\n  void 0;\n}\nx = 1;\nexport const y: number = x;\n"},
     {"a.ts": "let x;\nexport function f(): void {\n  x = '';\n}\nx = 1;\nexport const y: number = x;\n"}, None),
    ("a type inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  type T = { [K in 'a' | 'b']: K };\n  const t: T = { a: 'a', b: 'b' };\n  return")}, True),
    ("a class inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  class C<T> { constructor(readonly t: T) {} }\n  new C(a).t.toFixed();\n  return")}, True),
    ("a function inside", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  function g(n: number): number { return n ? g(n - 1) : a; }\n  g(a);\n  return")}, True),
    ("a name that is declared twice", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const a = 1;\n  return")}, True),
    ("a name that hides an import", {"b.ts": "export const n = 1;\n", "a.ts": "import { n } from './b';\nexport function f(): void {\n  n.toFixed();\n}\n"},
     {"a.ts": "import { n } from './b';\nexport function f(): void {\n  const n = '';\n  n.length;\n}\n"}, True),
    ("a method", {"a.ts": "export class C {\n  private n = 1;\n  m(): number {\n    return this.n;\n  }\n}\n"}, {"a.ts": "export class C {\n  private n = 1;\n  m(): number {\n    const k = this.n;\n    return k + 1;\n  }\n}\n"}, True),
    ("a constructor", {"a.ts": "export class C {\n  n;\n  constructor() {\n    this.n = 1;\n  }\n}\nexport const k: number = new C().n;\n"},
     {"a.ts": "export class C {\n  n;\n  constructor() {\n    this.n = '';\n  }\n}\nexport const k: number = new C().n;\n"}, True),
    ("a comment that ignores errors", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  // @ts-expect-error\n  return")}, True),
    ("another import", {"b.ts": "export const n = 1;\n", "a.ts": BODY}, {"a.ts": BODY.replace("  return", "  void import('./missing');\n  return")}, True),
    ("an unreachable statement", {"tsconfig.json": REACHED, "a.ts": BODY}, {"a.ts": BODY.replace("  return x;", "  return x;\n  void 0;")}, True),
    ("a body that no longer returns", {"a.ts": "export function f(x: number): number {\n  if (x) return 1;\n  return 2;\n}\n"}, {"a.ts": "export function f(x: number): number {\n  if (x) return 1;\n}\n"}, True),
    ("a syntax error", {"a.ts": BODY}, {"a.ts": BODY.replace("  return", "  const (\n  return")}, True),
    ("a use of a later constant", {"a.ts": "export function f() {\n  return 1 as number;\n}\nexport const c = f();\n"}, {"a.ts": "export function f() {\n  c;\n  return 1 as number;\n}\nexport const c = f();\n"}, None),
    ("a call that never returns", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  fail();\n  void")}, True),
    ("a call that no longer never returns", {"a.ts": NEVER.replace("  void", "  fail();\n  void")}, {"a.ts": NEVER}, True),
    ("a call that narrows", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  check(x);\n  void")}, True),
    ("a call that does nothing", {"a.ts": NEVER}, {"a.ts": NEVER.replace("  void", "  String(x);\n  void")}, True),
    ("an array that grows", {"a.ts": GROWS}, {"a.ts": GROWS.replace("  return", "  list.push('');\n  return")}, True),
    ("an array that grows in a constant", {"a.ts": GROWS}, {"a.ts": GROWS.replace("  return", "  const n = list.push('');\n  return")}, True),
    ("another result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("a + 1", "`${a}`")}, True),
    ("another result of a function in the result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("() => a", "() => `${a}`")}, True),
    ("another name in the result", {"a.ts": SHAPE}, {"a.ts": SHAPE.replace("c: [", "d: [")}, True),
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

# A module walk visits each target on its first import. A swap or a new
# earlier occurrence reverses the order in which the two overloads merge.
ORDER = "import './b';\nimport './c';\n"
SWAP = "import './c';\nimport './b';\n"
GLOBAL = {"b.ts": "export {}; declare global { function fn(x: number): number; }\n",
          "c.ts": "export {}; declare global { function fn(x: number): string; }\n"}
MODULE = {"b.ts": "import './d'; declare module './d' { function fn(x: number): number; }\n",
          "c.ts": "import './d'; declare module './d' { function fn(x: number): string; }\n",
          "d.ts": "export function fn(x: unknown): any { return x; }\n"}
CALL = "import { fn } from './d';\nexport const answer: string = fn(0);\n"
IMPORT_ORDER = [
    ("a missed error after a swap", {**GLOBAL, "a.ts": ORDER + "export const answer: string = fn(0);\n"},
     {"a.ts": SWAP + "export const answer: string = fn(0);\n"}, False),
    ("a stale error after a duplicate import", {**GLOBAL, "a.ts": ORDER + "export const answer: number = fn(0);\n"},
     {"a.ts": "import './c';\n" + ORDER + "export const answer: number = fn(0);\n"}, False),
    ("a swap of module augmentations", {**MODULE, "a.ts": ORDER + CALL}, {"a.ts": SWAP + CALL}, False),
    ("a body edit with ordered imports", {**GLOBAL, "a.ts": ORDER + "export function f() { return fn(0); }\n"},
     {"a.ts": ORDER + "export function f() { const n: number = fn(0); return fn(0); }\n"}, True),
]

# Reductions of nestedGenericArrayAssignabilityAfterErrors and relationMaybeCheckOrder.
NESTED = """export {};
type Pair<T> = { one: Array<{ two: Array<T> }> };
type Triple<T> = { one: Array<{ two: Array<{ three: Array<T> }> }> };
let x: Triple<number> = { one: [{ two: [{ three: [true] }] }] };
let y: Pair<number> = { one: [{ two: [false] }] };
let a: Triple<number> = { one: [{ two: [{ three: [5] }] }] };
let b: Triple<boolean> = a;
let c: Pair<number> = { one: [{ two: [5] }] };
let d: Pair<boolean> = c;
"""
RELATION = """export {};
interface A { next: A; v: "a" }
interface B { next: B; v: string }
type M<T> = { [K in keyof T as B]: 1 };
declare const a: A;
declare function h(x: B): 1;
declare function h(x: unknown): 2;
function f<T>() {
    function g(x: keyof M<T>): 1;
    function g(x: unknown): 2;
    function g(x: unknown) { return 1 as any; }
    const r: 1 = g(a);
}
const w: 1 = h(a);
"""
# Without the earlier invalid literals, a full check initially misses the
# last assignment too. Fixing b exposes d, even in a previously clean file.
CLEAN = "".join(line for line in NESTED.splitlines(True) if not line.startswith(("let x:", "let y:")))
COMPARISONS = [
    ("recursive comparison after an unrelated addition", {"a.ts": RELATION},
     {"a.ts": RELATION + "export const added = 1;\n"}, False),
    ("nested arrays after errors", {"a.ts": NESTED},
     {"a.ts": NESTED.replace("b: Triple<boolean>", "b: Triple<number>")}, False),
    ("nested arrays without earlier literals", {"a.ts": CLEAN},
     {"a.ts": CLEAN.replace("b: Triple<boolean>", "b: Triple<number>")}, False),
]

# Here an edit changes the errors of statements that it does not reach. Only check_direct asks about these.
TYPES = """export {};
type Pair<T> = { one: Array<{ two: Array<T> }> };
type Triple<T> = { one: Array<{ two: Array<{ three: Array<T> }> }> };
type Run<T> = { run: Array<(x: Array<T>) => Array<T>> };
"""
PAIR = "declare let p: Pair<string>; const p1 = ((x: Pair<number>) => x)(p);\n"
TRIPLE = "declare let t: Triple<string>; const t1 = ((x: Triple<boolean>) => x)(t);\n"
RUN = "declare let r: Run<string>; const r1: Run<number> = r;\n"
UNREACHED = [
    ("a new comparison that others follow", {"a.ts": TYPES + PAIR + RUN},
     {"a.ts": TYPES + "type C = Triple<boolean> extends Triple<string> ? 1 : 2; const c: C = 1;\n" + RUN}, False),
    ("a comparison that goes away before others", {"a.ts": TYPES + RUN + TRIPLE + PAIR}, {"a.ts": TYPES + TRIPLE + PAIR}, False),
    ("comparisons in another order", {"a.ts": TYPES + PAIR + TRIPLE + RUN}, {"a.ts": TYPES + TRIPLE + RUN + PAIR}, False),
]

# These change what other statements see.
ADDS = {"lib.ts": "export interface Register {}\nexport type Router = Register extends { router: infer R } ? R : never;\nexport const path: Router = null!;\n",
        "index.ts": "export * from './lib';\n", "r.ts": "export const router = { path: '/' };\n",
        "app.ts": "import { router } from './r';\ndeclare module './index' {\n  interface Register { router: typeof router }\n}\n",
        "use.ts": "import { path } from './index';\nexport const p: string = path.path;\n"}
LOOP = "class A {\n  next: A | null = null;\n}\ndeclare const a: A;\nfunction f() {\n  let last = null;\n  while (Math.random()) { last = a; }\n  const b: A = last || a;\n}\nexport {};\n"
DECLARED = IMPORT_ORDER + COMPARISONS + [
    ("a class whose instances are assigned to a variable without a type in a loop", {"a.ts": LOOP},
     {"a.ts": LOOP.replace("  next:", "  [name: string]: unknown;\n  next:")}, True),
    ("a type assertion in a function that is looked at twice", {"a.ts": "export {};\nconst load = async () => {\n  const { U } = (null! as any) as { U: { themes: string[] } };\n  return U as typeof U & { init: () => void };\n};\nconst use = (f: () => void) => f();\nuse(async () => {\n  const U = await load();\n  U.themes.length;\n});\n"},
     {"a.ts": "export {};\nconst load = async () => {\n  const { U } = (null! as any) as { U: { same: string[] } };\n  return U as typeof U & { init: () => void };\n};\nconst use = (f: () => void) => f();\nuse(async () => {\n  const U = await load();\n  U.themes.length;\n});\n"}, True),
    ("a class that goes away below a new statement", {"a.ts": "declare class A {}\nfunction f(x: A) {\n  return x instanceof A;\n}\nexport {};\n"},
     {"a.ts": "const b = 1;\nfunction f(x: A) {\n  return x instanceof A;\n}\nexport {};\n"}, True),
    ("a name that a module only has as a type, used in a module before it", {"a.ts": "import * as all from './b';\nexport const x = [\n" + "  1,\n" * 25000 + "];\nall.c;\n", "b.ts": "import './a';\nexport type * from './c';\n", "c.ts": "export const c = 1;\n"},
     {"b.ts": "import './a';\nexport type * from './c';\nimport { c } from './c';\n"}, True),
    ("an import with an error in a file that also gets a new one", {"a.ts": "export class A { a!: string }\n", "b.ts": "import * as types from './a';\nexport { types as default };\n",
      "c.ts": "import types from './b';\nnew types.B();\nexport const a: types.A = {};\n"},
     {"b.ts": "export { types as default };\n", "c.ts": "import * as other from './b';\nimport types from './b';\nnew types.B();\nexport const a: types.A = {};\n"}, None),
    ("what a file adds to a module, by way of another one", ADDS, {"r.ts": "export const router = { path: 1 };\n"}, True),
    ("what a file adds to a module, in the module that has it", {**ADDS, "app.ts": ADDS["app.ts"].replace("./index", "./lib")}, {"r.ts": "export const router = { path: 1 };\n"}, True),
    ("what a file adds to a module, which stays the same", ADDS, {"r.ts": "export const router = { path: '/b' };\n"}, True),
    ("a member that is used through a variable", {"a.ts": "export class C { m = 1; }\n", "b.ts": "import { C } from './a';\nexport const c = new C();\n", "c.ts": "import { c } from './b';\nexport const n: number = c.m;\n"},
     {"a.ts": "export class C { m = ''; }\n"}, True),
    ("a member that a new class has", {"a.ts": "export class C { m = 1; }\n", "b.ts": "import { C } from './a';\nexport const f = () => new C();\n", "c.ts": "import { f } from './b';\nexport const n: number = f().k;\n"},
     {"a.ts": "export class C { k = 1; }\n"}, True),
    ("the value of a constant in an enum", {"a.ts": "export const one = 1;\n", "b.ts": "import { one } from './a';\nexport enum E { A = one, B = 2 }\n", "c.ts": "import { E } from './b';\nexport const x: E.A = 1;\n"},
     {"a.ts": "export const one = 3;\n"}, True),
    ("the value of an enum", {"a.ts": "export enum E { A = 1 }\n", "b.ts": "import { E } from './a';\nexport const t: `${E.A}` = '1';\n"}, {"a.ts": "export enum E { A = 2 }\n"}, True),
    ("a type parameter's variance", {"a.ts": "export interface Box<T> { f: () => T }\n", "b.ts": "import { Box } from './a';\nexport type B<T> = Box<T>;\n",
      "c.ts": "import { B } from './b';\nexport const f = (x: B<1>): B<number> => x;\n"}, {"a.ts": "export interface Box<T> { f: (x: T) => void }\n"}, True),
    ("a type through inferred results", {"a.ts": "export type T = { a: 1 };\n", "b.ts": "import { T } from './a';\nexport const f = () => null! as T;\n",
      "c.ts": "import { f } from './b';\nexport const g = () => [f()];\n", "d.ts": "import { g } from './c';\nexport const x: 1 = g()[0].a;\n"}, {"a.ts": "export type T = { a: 2 };\n"}, True),
    ("an overload", {"a.ts": "export function f(a: number): 1;\nexport function f(a: any) { return a; }\n", "b.ts": "import { f } from './a';\nf('');\n"},
     {"a.ts": "export function f(a: string): 2;\nexport function f(a: number): 1;\nexport function f(a: any) { return a; }\n"}, True),
    ("one of two interfaces", {"a.ts": "export interface I { a: 1 }\nexport interface I { b: 1 }\n", "b.ts": "import { I } from './a';\nexport const f = (i: I) => [i.a, i.b, i.c];\n"},
     {"a.ts": "export interface I { a: 1 }\nexport interface I { c: 1 }\n"}, True),
    ("two exports of one name", {"a.ts": "export const a = 1;\n", "b.ts": "export const b = 1;\n", "c.ts": "export * from './a';\nexport * from './b';\n", "d.ts": "import { a } from './c';\nexport const d = a;\n"},
     {"b.ts": "export const a = 1;\n"}, True),
    ("a name of a namespace", {"a.ts": "export const a = 1;\n", "b.ts": "export * as ns from './a';\n", "c.ts": "import { ns } from './b';\nexport const { a } = ns;\nexport const c = () => ns.b;\n"},
     {"a.ts": "export const b = 1;\n"}, True),
    ("an error that is expected in another file", {"a.ts": "export const a = 1;\n", "b.ts": "import { a } from './a';\n// @ts-expect-error\nexport const b: string = a;\n"}, {"a.ts": "export const a = '';\n"}, True),
    ("an error that goes away", {"a.ts": "export const a: string = 1;\nexport const b = 1;\n", "b.ts": "import { b } from './a';\nexport const c: string = b;\n"},
     {"a.ts": "export const a: string = '';\nexport const b = '';\n"}, True),
    ("an error that moves", {"a.ts": "export const a: string = 1;\n"}, {"a.ts": "export const b = 1;\n/** more */\nexport const a: string = 1;\n"}, True),
    ("a unique symbol", {"a.ts": "export const s: unique symbol = Symbol();\n", "b.ts": "import { s } from './a';\nexport interface I { [s]: 1 }\n", "c.ts": "import { I } from './b';\nimport { s } from './a';\nexport const f = (i: I): 1 => i[s];\n"},
     {"a.ts": "export const s: symbol = Symbol();\n"}, True),
    ("a private member", {"a.ts": "export class A { private x = 1; }\nexport class B { x = 1; }\n", "b.ts": "import { A, B } from './a';\nexport const f = (a: A): B => a;\n"},
     {"a.ts": "export class A { x = 1; }\nexport class B { x = 1; }\n"}, True),
    ("a condition in a constant", {"a.ts": "export const f = (x: string | number) => {\n  const is = typeof x === 'string';\n  return is ? x : 0;\n};\n", "b.ts": "import { f } from './a';\nexport const n: 0 = f(1);\n"},
     {"a.ts": "export const f = (x: string | number) => {\n  const is = typeof x === 'number';\n  return is ? 0 : x;\n};\n"}, True),
    ("a base class", {"a.ts": "export class A { m() { return 1; } }\n", "b.ts": "import { A } from './a';\nexport class B extends A { override m() { return 2; } }\n", "c.ts": "import { B } from './b';\nexport const n: number = new B().k;\n"},
     {"a.ts": "export class A { k = 1; m() { return ''; } }\n"}, True),
    ("a type that becomes a value", {"a.ts": "export type A = number;\n", "b.ts": "import { A } from './a';\nexport const b = A;\nexport const c: A = 1;\n"}, {"a.ts": "export const A = 1;\n"}, True),
    ("a circle of types", {"a.ts": "import { B } from './b';\nexport interface A { b: B }\n", "b.ts": "import { A } from './a';\nexport interface B { a: A; n: 1 }\n", "c.ts": "import { A } from './a';\nexport const f = (a: A): 1 => a.b.a.b.n;\n"},
     {"b.ts": "import { A } from './a';\nexport interface B { a: A; n: 2 }\n"}, True),
    ("a constant that others narrow", {"a.ts": "export const kinds = ['a', 'b'] as const;\n", "b.ts": "import { kinds } from './a';\nexport type K = (typeof kinds)[number];\n",
      "c.ts": "import { K } from './b';\nexport const f = (k: K) => {\n  switch (k) {\n    case 'a': return 1;\n    case 'b': return 2;\n    default: { const never: never = k; return never; }\n  }\n};\n"},
     {"a.ts": "export const kinds = ['a', 'b', 'c'] as const;\n"}, True),
    ("a call that ends a file", {"tsconfig.json": REACHED, "a.ts": "export function f(): void {}\n", "b.ts": "import { f } from './a';\nf();\nexport const b = 1;\n"}, {"a.ts": "export function f(): never { throw 1; }\n"}, None),
    ("a variable that a statement narrows", {"a.ts": "let x: string | number = 1 as string | number;\nx = 1;\nexport const n: number = x;\n"}, {"a.ts": "let x: string | number = 1 as string | number;\nx = '';\nexport const n: number = x;\n"}, True),
    ("a statement that ends the file", {"tsconfig.json": REACHED, "a.ts": "export const a = 1;\nexport const b = 1;\n"}, {"a.ts": "export const a = 1;\nthrow 1;\nexport const b = 1;\n"}, True),
    ("two files", {"a.ts": "export const a = 1;\n", "b.ts": "import { a } from './a';\nexport const b: number = a;\n", "c.ts": "import { b } from './b';\nexport const c: number = b;\n"},
     {"a.ts": "export const a = '';\n", "b.ts": "import { a } from './a';\nexport const b: string = a;\n"}, True),
    ("a declaration that moves", {"a.ts": "export const a = 1;\nexport const b = 2;\nexport const c: string = b;\n"}, {"a.ts": "export const b = 2;\nexport const c: string = b;\nexport const a = 1;\n"}, True),
    ("a list with a comma at its end", {"a.ts": "export const a = 1;\nexport function f(a: number, b: number, ) { return [a, b, ]; }\nf(1, 2, );\n"}, {"a.ts": "export const a = 10000;\nexport function f(a: number, b: number, ) { return [a, b, ]; }\nf(1, 2, );\n"}, True),
    ("an error in a function that another file asks for", {"a.ts": "export const f = <T,>(run: () => T): T => run();\nexport const g = f(() => {\n  const x: number = 1;\n  return x;\n});\n", "0.ts": "import { g } from './a';\nexport const n: number = g;\n"},
     {"a.ts": "export const f = <T,>(run: () => T): T => run();\nexport const g = f(() => {\n  const x: number = '';\n  return x;\n});\n"}, True),
    ("a property on a constant function", {"a.ts": "export const f = () => {};\nf.a = 1;\nf.b = f.a;\n", "b.ts": "import { f } from './a';\nexport const s: number = f.b;\n"},
     {"a.ts": "export const f = () => {};\nf.a = '';\nf.b = f.a;\n"}, True),
    ("a new property on a constant function", {"a.ts": "export const f = () => {};\n", "b.ts": "import { f } from './a';\nexport const s: string = f.b;\n"},
     {"a.ts": "export const f = () => {};\nf.b = 1;\n"}, True),
    ("a name that is gone and gets a property", {"a.ts": "export let b = 1;\n", "b.ts": "import * as x from './a';\nx.b = 1;\n"}, {"b.ts": "import * as y from './a';\nx.b = 1;\n"}, True),
    ("a new import", {"a.ts": "export const a = '';\n", "b.ts": "export const b: number = a;\n"}, {"b.ts": "import { a } from './a';\nexport const b: number = a;\n"}, True),
    ("a new import of a file that is missing", {"b.ts": "export const b: number = 1;\n"}, {"b.ts": "import { a } from './a';\nexport const b: number = a;\n"}, True),
    ("an import that is gone", {"a.ts": "export const a = '';\n", "b.ts": "import { a } from './a';\nexport const b: string = a;\n"}, {"b.ts": "export const b: string = a;\n"}, True),
    ("an import that is gone and led to a file", {"tsconfig.json": {**STRICT, "files": ["b.ts"]}, "a.ts": "export const a: string = 1;\n", "b.ts": "import { a } from './a';\nexport const b: string = a;\n"},
     {"b.ts": "export const b: string = '';\n"}, True),
    ("a new import that leads to a file", {"tsconfig.json": {**STRICT, "files": ["b.ts"]}, "a.ts": "export const a: string = 1;\n", "b.ts": "export const b: string = '';\n"},
     {"b.ts": "import { a } from './a';\nexport const b: string = a;\n"}, True),
    ("two files that lead to one", {"tsconfig.json": {**STRICT, "files": ["b.ts", "c.ts"]}, "a.ts": "export const a: string = 1;\n", "b.ts": "import { a } from './a';\nexport const b = a;\n", "c.ts": "import { a } from './a';\nexport const c = a;\n"},
     {"b.ts": "export const b = 1;\n", "c.ts": "export const c = 1;\n"}, True),
    ("a circle that no import leads to", {"tsconfig.json": {**STRICT, "files": ["b.ts"]}, "a.ts": "import './c';\nexport const a: string = 1;\n", "c.ts": "import './a';\nexport {};\n", "b.ts": "import { a } from './a';\nexport const b = a;\n"},
     {"b.ts": "export const b = 1;\n"}, True),
    ("an import that changes the order of global declarations", {"tsconfig.json": {**STRICT, "files": ["b.ts", "g.ts", "h.ts"]}, "b.ts": "export const b: 2 = (null! as G).m('');\n",
      "g.ts": "export {};\ndeclare global { interface G { m(x: string): 1 } }\n", "h.ts": "export {};\ndeclare global { interface G { m(x: string): 2 } }\n"},
     {"b.ts": "import './h';\nexport const b: 2 = (null! as G).m('');\n"}, False),
    ("a #private name in a class", {"a.ts": "export class A { #x = 1; f() { return this.#x; } }\n"}, {"a.ts": "export class A { #x = 1; static #y = 2; f() { return this.#x + A.#y; } }\n"}, True),
    ("an export beside export =", {"tsconfig.json": {"compilerOptions": {"noEmit": True, "module": "commonjs", "types": []}}, "a.ts": "const x = 1;\nexport = x;\nexport const y = 1;\n"},
     {"a.ts": "const x = 1;\nexport = x;\n"}, True),
    ("an import that hides a global value", {"tsconfig.json": {"compilerOptions": {**STRICT["compilerOptions"], "isolatedModules": True}}, "t.ts": "export interface Date { x: 1 }\n", "a.ts": "import { Date } from './t';\nexport const f = (d: Date) => d;\nexport const g = () => new Date();\n"},
     {"a.ts": "import { Date } from './t';\nexport const f = (d: Date) => d;\nexport const g = () => 1;\n"}, None),
    ("a helper that is missing", {"tsconfig.json": {"compilerOptions": {**STRICT["compilerOptions"], "importHelpers": True, "target": "es2015"}}, "a.ts": "export const f = ({ a, ...b }: { a: 1; b: 2 }) => b;\nexport const g = ({ a, ...b }: { a: 1; b: 2 }) => b;\n"},
     {"a.ts": "export const f = ({ a, b }: { a: 1; b: 2 }) => b;\nexport const g = ({ a, ...b }: { a: 1; b: 2 }) => b;\n"}, None),
    ("JSX that a namespace describes", {"tsconfig.json": {"compilerOptions": {**JSX["compilerOptions"], "jsxFactory": "lib.h"}}, "lib.ts": "export function h(): any {}\nnamespace JSX { export interface IntrinsicElements { [name: string]: {} } }\nexport { JSX };\n",
      "a.tsx": "import * as lib from './lib';\nexport const a = <div />;\n"},
     {"lib.ts": "export function h(): any {}\nnamespace JSX { export interface IntrinsicElements { p: {} } }\nexport { JSX };\n"}, True),
    ("a class with a member by a symbol", {"a.ts": "class C {\n  [Symbol.iterator] = 1;\n}\nexport const s: string = new C()[Symbol.iterator];\n"}, {"a.ts": "class C {\n  [Symbol.iterator] = 2 + 1;\n  added = 1;\n}\nexport const s: string = new C()[Symbol.iterator];\n"}, True),
    ("a member of an enum", {"a.ts": "enum E { A, B }\nexport const e: { 0: 1; 1: 1 } = { [E.A]: 1 };\n"}, {"a.ts": "enum E { A, B, C }\nexport const e: { 0: 1; 1: 1 } = { [E.A]: 1 };\n"}, True),
    ("a narrowing to a class", {"a.ts": "class A { x = 1; private y = 1; }\nexport function f(a: any) {\n  if (a instanceof A) { const b: A = a; }\n}\n"}, {"a.ts": "class A { x = ''; private y = 1; }\nexport function f(a: any) {\n  if (a instanceof A) { const b: A = a; }\n}\n"}, True),
    ("a member twice, once by its value", {"a.ts": "const x = 'x';\nexport interface I {\n  get [x](): number;\n  x: number;\n}\n"}, {"a.ts": "const x = 'x';\nexport interface I {\n  get [x](): number;\n  x: number;\n}\nexport const y = 1;\n"}, None),
    ("a function after an overload", {"a.ts": "function f(): void;\nfunction g() {}\nexport {};\n"}, {"a.ts": "function f(): void;\nfunction g() {}\nexport {};\nexport const a = 1;\n"}, None),
    ("a statement between overloads", {"a.ts": "function f(): void;\nfunction f(a?: number) {}\nexport {};\n"}, {"a.ts": "function f(): void;\nconst a = 1;\nfunction f(a?: number) {}\nexport {};\n"}, None),
    ("two private members with one name", {"a.ts": "export class C {\n  get #f() { return 0; }\n  static set #f(value: number) {}\n}\n"}, {"a.ts": "export class C {\n  get #f() { return 0; }\n  get #f() { return 0; }\n  static set #f(value: number) {}\n}\n"}, None),
    ("a promise that is none", {"a.ts": "const o = { [Symbol.asyncIterator]() { return { next() { return { then() {} }; } }; } };\nexport async function* g() {\n  yield* o;\n}\n"}, {"a.ts": "const o = { [Symbol.asyncIterator]() { return { next() { void 0; return { then() {} }; } }; } };\nexport async function* g() {\n  yield* o;\n}\n"}, None),
    ("an unused comment at the end", {"a.ts": "export const a = 1;\n"}, {"a.ts": "export const a = 1;\nconst b: number = '';\n// @ts-expect-error"}, True),
    ("another first use of a wrong iterator", {"a.ts": "class I {\n  next() { return ''; }\n  [Symbol.iterator]() { return this; }\n}\nexport const a = 1;\nfor (const v of new I) { }\n"}, {"a.ts": "class I {\n  next() { return ''; }\n  [Symbol.iterator]() { return this; }\n}\nexport const a = 1;\nfor (const v of new I) { a; }\n"}, None),
    ("a gone export of a module with a default", {"a.ts": "export default 1;\nexport const x = 1;\n", "b.ts": "import * as m from './a';\nif (Math.random()) { m.x; }\n"}, {"a.ts": "export default 1;\nconst x = 1;\n", "b.ts": "import { y } from './b';\nimport * as m from './a';\nif (Math.random()) { m.x; }\n"}, True),
    ("a gone export of a declaration file", {"a.d.ts": "declare var d: 1;\nexport default d;\nexport const x: 1;\n", "b.ts": "import * as m from './a';\nif (Math.random()) { m.x; }\n"}, {"a.d.ts": "declare var d: 1;\nexport default d;\ndeclare const x: 1;\n", "b.ts": "import { y } from './b';\nimport * as m from './a';\nif (Math.random()) { m.x; }\n"}, None),
    ("a namespace that becomes a value", {"a.ts": "declare namespace A { export { B }; }\ndeclare namespace B { export { A }; }\nexport {};\n"}, {"a.ts": "declare namespace A { declare { B }; }\ndeclare namespace B { export { A }; }\nexport {};\n"}, None),
    ("a narrowing in an index signature", {"a.ts": "declare let b: { c: string } | undefined;\nb = null! as { c: 'x' };\nexport const d: { [k: string]: typeof b.c } = {};\n"}, {"a.ts": "declare let b: { c: string } | undefined;\nb = missing;\nexport const d: { [k: string]: typeof b.c } = {};\n"}, None),
    ("another name of a module", {"index.ts": "export const i = 1;\n", "b.ts": "import { x } from '.';\n"}, {"b.ts": "import { i } from './index';\nimport { x } from '.';\n"}, None),
    ("an incomplete statement", {"a.ts": "const\nexport {};\n"}, {"a.ts": "const\nexport {};\nexport const a = 1;\n"}, None),
    ("a gone export with the name of a keyword", {"a.ts": "const x = 1;\nexport { x as await };\n", "b.ts": "import { await as y } from './a';\nexport const z = y;\n"}, {"a.ts": "const x = 1;\nexport { x as x };\n"}, None),
    ("a name that is declared twice and exported", {"a.ts": "import { x } from './b';\nexport import x = N.y;\nnamespace N { export const y = 1; }\n", "b.ts": "export const x = 1;\n"}, {"a.ts": "import { x } from './b';\n\nnamespace N { export const y = 1; }\n"}, None),
]


# The same for files that come, go or import other files than before. False means that the image must refuse the edit.
OVERLOADS = {"tsconfig.json": {**STRICT, "files": ["main.ts"]}, "m.ts": "export interface Box { x: number }\n",
             "one.ts": "import './m';\ndeclare module './m' { interface Box { get(): number } }\n",
             "two.ts": "import './m';\ndeclare module './m' { interface Box { get(): string } }\n",
             "main.ts": "import './one';\nimport './two';\nimport { Box } from './m';\nexport const n: number = (null! as Box).get();\n"}
UNION = {"tsconfig.json": {**STRICT, "files": ["main.ts"]}, "p.ts": "export interface P { p: 1 }\n", "q.ts": "export interface Q { q: 1 }\n",
         "u.ts": "import { P } from './p';\nimport { Q } from './q';\nexport declare const p: P, q: Q;\nexport const u = Math.random() ? p : q;\n"}
COMPOSITE = {"compilerOptions": {**STRICT["compilerOptions"], "composite": True}}
NAMED = {"tsconfig.json": COMPOSITE, "m.ts": "export interface T { t: 1 }\nexport const make = (): T => null!;\n", "b.ts": "import { make } from './m';\nexport const b = make();\n",
         "c.ts": "import { b } from './b';\nexport const c = [b];\n"}
PACKAGE = {"name": "lib", "version": "1.0.0", "exports": {"./a": "./a.ts"}}
LINKED = {"tsconfig.json": COMPOSITE, "node_modules/lib": Path("../../lib"), "../lib/package.json": PACKAGE, "../lib/a.ts": "import { d } from './d';\nexport const a = d;\n", "../lib/d.ts": "export const d = 1;\n",
          "d.ts": "import { a } from 'lib/a';\nexport const d: number = a;\n"}
FILES = [
    ("a declaration file stops exporting names implicitly",
     {"a.d.ts": "interface T {}\ninterface U { x: T }\nexport declare function fn(): U;\n",
      "b.ts": "import { fn } from './a';\nexport const v = fn();\n"},
     {"a.d.ts": "export {};\ninterface T {}\ninterface U { x: T }\nexport declare function fn(): U;\n"}, False),
    ("a new file and its import", {"a.ts": "export const a = 1;\n"}, {"b.ts": "export const b = '';\n", "a.ts": "import { b } from './b';\nexport const a: number = b;\n"}, True),
    ("a new file with an error", {"a.ts": "export const a = 1;\n"}, {"b.ts": "import { a } from './a';\nexport const b: string = a;\n"}, True),
    ("a new file that leads to another", {"a.ts": "export const a = 1;\n"},
     {"b.ts": "import { c } from './c';\nexport const b: string = c;\n", "c.ts": "import { a } from './a';\nexport const c = a;\n"}, True),
    ("new files that import each other", {"a.ts": "export const a = 1;\n"},
     {"b.ts": "import { c } from './c';\nexport const b = () => c;\n", "c.ts": "import { b } from './b';\nexport const c: number = b.x;\n"}, True),
    ("a new file outside of the project's directory", {"tsconfig.json": {**STRICT, "files": ["a.ts"]}, "a.ts": "export const a = 1;\n"},
     {"../b.ts": "export const b: string = 1;\n", "a.ts": "import { b } from '../b';\nexport const a: number = b;\n"}, True),
    ("a new file that nothing imports", {"tsconfig.json": {**STRICT, "files": ["a.ts"]}, "a.ts": "export const a: string = 1;\n"}, {"b.ts": "export const b: string = 1;\n"}, True),
    ("a new file that is not complete", {"a.ts": "export const a: string = 1;\n"}, {"b.ts": "export const b = ;\n"}, True),
    ("a new file of declarations", {"a.ts": "export const a = 1;\n"}, {"b.d.ts": "export const b: Missing;\nexport const c: string;\n", "a.ts": "import { c } from './b';\nexport const a: number = c;\n"}, True),
    ("a new file without a check", {"a.ts": "export const a = 1;\n"}, {"b.ts": "// @ts-nocheck\nexport const b: string = 1;\n", "a.ts": "import { b } from './b';\nexport const a: number = b;\n"}, True),
    ("a new file that a statement which stays uses", {"a.ts": "import { x } from './x';\nexport const a: number = x.y;\n", "x.ts": "export const x = { y: 1 };\n"},
     {"y.ts": "export const y = '';\n", "x.ts": "import { y } from './y';\nexport const x = { y };\n"}, True),
    ("a new file with the same name in other letters", {"a.ts": "export const a = 1;\n"}, {"A.ts": "export const b: string = 1;\n"}, False),
    ("a new file of global declarations", {"a.ts": "export const a: string = 1;\n"}, {"b.ts": "const b: string = 1;\n"}, False),
    ("a new file that adds to a module", {"m.ts": "export interface M { m: 1 }\n", "a.ts": "import { M } from './m';\nexport const a: M = { m: 1 };\n"},
     {"b.ts": "import './m';\ndeclare module './m' { interface M { b: 1 } }\n"}, False),
    ("a new file that resolves an import", {"a.ts": "import { x } from './x';\nexport const n: number = x;\n"}, {"x.ts": "export const x = '';\n"}, False),
    ("a new file that comes before another", {"a.ts": "import { x } from './x';\nexport const n: number = x;\n", "x.d.ts": "export const x: number;\n"}, {"x.ts": "export const x = '';\n"}, False),
    ("a removed file and its import", {"a.ts": "import { x } from './x';\nexport const n = x;\n", "x.ts": "export const x: string = 1;\n"}, {"x.ts": None, "a.ts": "export const n: string = 1;\n"}, True),
    ("a removed file that nothing imports", {"a.ts": "export const a: string = 1;\n", "x.ts": "import { a } from './a';\nexport const x: number = a;\n"}, {"x.ts": None}, True),
    ("a removed file that is still imported", {"a.ts": "import { x } from './x';\nexport const n: number = x;\n", "x.ts": "export const x = 1;\n"}, {"x.ts": None}, False),
    ("a removed file that an import resolved to but could not load", {
        "tsconfig.json": {"compilerOptions": {"noEmit": True, "module": "node20", "allowArbitraryExtensions": False}},
        "a.ts": "import x = require('./native.node');\nx.f();\n", "native.d.node.ts": "export function f(): void;\n",
    }, {"native.d.node.ts": None}, False),
    ("a removed file and a change of what it imported", {"a.ts": "export const a = 1;\n", "x.ts": "import { a } from './a';\nexport const x: number = a;\n"},
     {"x.ts": None, "a.ts": "export const a = '';\nexport const b: number = a;\n"}, True),
    ("a removed file of global declarations", {"a.ts": "export const a = g;\n", "g.ts": "const g = 1;\n"}, {"g.ts": None}, False),
    ("a file with another name", {"a.ts": "import { x } from './x';\nexport const n: string = x;\n", "x.ts": "export const x = 1;\n"},
     {"x.ts": None, "y.ts": "export const x = 1;\n", "a.ts": "import { x } from './y';\nexport const n: string = x;\n"}, True),
    ("a file that nothing leads to any more", {"tsconfig.json": {**STRICT, "files": ["a.ts"]}, "a.ts": "import { x } from './x';\nexport const n = x;\n", "x.ts": "import { y } from './y';\nexport const x: string = y;\n",
      "y.ts": "export const y: number = '';\n"}, {"a.ts": "export const n: string = 1;\n"}, True),
    ("a file that leads elsewhere and is changed", {"tsconfig.json": {**STRICT, "files": ["a.ts"]}, "a.ts": "import { x } from './x';\nexport const n = x;\n", "x.ts": "export const x = 1;\n"},
     {"a.ts": "export const n: string = 1;\n", "x.ts": "export const x: string = 1;\n"}, True),
    ("several files with other imports", {"a.ts": "export const a = 1;\n", "b.ts": "export const b = '';\n", "c.ts": "import { a } from './a';\nexport const c: number = a;\n", "d.ts": "import { b } from './b';\nexport const d: string = b;\n"},
     {"c.ts": "import { b } from './b';\nexport const c: number = b;\n", "d.ts": "import { a } from './a';\nexport const d: string = a;\n"}, True),
    ("another order of files that add to a type", OVERLOADS, {"main.ts": OVERLOADS["main.ts"].replace("one", "0").replace("two", "one").replace("0", "two")}, False),
    ("another order of files that add to different types", {**OVERLOADS, "two.ts": "import './m';\ndeclare module './m' { interface Other { get(): string } }\n"},
     {"main.ts": OVERLOADS["main.ts"].replace("one", "0").replace("two", "one").replace("0", "two").replace("n: number", "n: string")}, True),
    ("another order of the types in an error", {**UNION, "main.ts": "import './p';\nimport './q';\nimport { u } from './u';\nexport const n: number = 1;\n"},
     {"main.ts": "import './q';\nimport './p';\nimport { u } from './u';\nexport const n: number = u;\n"}, False),
    ("a new file's type in an error", {**UNION, "q.ts": "export {};\n", "u.ts": "export const u = 1;\n", "main.ts": "import { u } from './u';\nexport const n: number = u;\n"},
     {"o.ts": "export interface O { o: 1 }\n", "q.ts": "export interface Q { q: 1 }\n", "main.ts": "import { u } from './u';\nexport const n: number = u;\n",
      "u.ts": "import { O } from './o';\nimport { P } from './p';\nexport declare const p: P, o: O;\nexport const u = Math.random() ? p : o;\n"}, True),
    ("another export of a package", {"node_modules/lib/package.json": PACKAGE, "node_modules/lib/a.ts": "export const a = 1;\n", "a.ts": "import { a } from 'lib/a';\nexport const n: number = a;\n"},
     {"node_modules/lib/package.json": {**PACKAGE, "exports": {"./a": "./a.ts", "./b": "./b.ts"}}, "node_modules/lib/b.ts": "export const b = '';\n", "a.ts": "import { a } from 'lib/a';\nimport { b } from 'lib/b';\nexport const n: number = b;\n"}, True),
    ("a package whose name leads elsewhere", {"node_modules/lib/package.json": PACKAGE, "node_modules/lib/a.ts": "export const a = 1;\n", "node_modules/lib/b.ts": "export const a = '';\n", "a.ts": "import { a } from 'lib/a';\nexport const n: number = a;\n"},
     {"node_modules/lib/package.json": {**PACKAGE, "exports": {"./a": "./b.ts"}}}, False),
    ("a package of another kind", {"tsconfig.json": {"compilerOptions": {**STRICT["compilerOptions"], "module": "nodenext", "moduleResolution": "nodenext"}}, "package.json": {"name": "p", "type": "module"}, "a.ts": "export const a: string = 1;\n"},
     {"package.json": {"name": "p", "type": "commonjs"}}, False),
    ("a package with another script", {"package.json": {"name": "p"}, "a.ts": "export const a = 1;\n", "b.ts": "import { a } from './a';\nexport const b: string = a;\n"},
     {"package.json": {"name": "p", "scripts": {"x": "y"}}, "a.ts": "export const a = '';\n"}, True),
    ("a type that declarations name", NAMED, {"m.ts": NAMED["m.ts"].replace("t: 1", "t: 2")}, True),
    ("a type that declarations name, and an error", NAMED, {"m.ts": NAMED["m.ts"].replace("t: 1", "t: 2"), "c.ts": "import { b } from './b';\nexport const c: number = b;\n"}, True),
    ("a type that declarations cannot name any more", NAMED, {"m.ts": NAMED["m.ts"].replace("export interface", "interface")}, False),
    ("a type that declarations name through another file", NAMED, {"n.ts": "export interface T { t: 1 }\n", "m.ts": "import { T } from './n';\nexport const make = (): T => null!;\n"}, True),
    ("a new expression that cannot be declared", NAMED, {"c.ts": "export const c = class { private p = 1 };\n"}, False),
    ("a new file outside of a project that lists its files", {**NAMED, "tsconfig.json": {**COMPOSITE, "files": ["m.ts", "b.ts", "c.ts"]}}, {"d.ts": "export const d = 1;\n", "c.ts": "export { d as c } from './d';\n"}, False),
    ("a package's file by its path", LINKED, {"d.ts": "import { a } from '../lib/a';\nexport const d: number = a;\n"}, False),
    ("a package's file that names another by its path", LINKED, {"../lib/a.ts": "import { d } from './d';\nexport const a = [d];\n"}, True),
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

    def size(path):
        try:
            return path.stat().st_size
        except FileNotFoundError:
            return 0  # a temporary file that has its final name by now

    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        found = [path for path in cache.glob("*.image") if size(path) > 1_000_000]
        if found:
            return found
        time.sleep(0.01)
    return []


# Declarations that depend on themselves. Where the checker enters such a circle decides what it finds there.
CIRCLES = [
    ("a function that becomes a value which calls itself", {"m.ts": "export function f(q?: any): unknown { return q; }\n", "a.ts": "import { f } from './m';\nexport const a = f(1);\n"},
     {"m.ts": "export const f = { p: 1, h: () => f(1) };\n"}),
    ("a value that can be undefined and is called twice", {"m.ts": "export class c { static p = 1; }\n", "a.ts": "import { c } from './m';\nconst a: undefined | string = c(c(1));\n"},
     {"m.ts": "export const c = null! as undefined | string;\n"}),
    ("errors that wait for the end of a file", {"u.ts": "export const u = [1];\n", "m.ts": "export class c { static p = c; }\n", "a.ts": "import { c } from './m';\nexport const a = c.v;\n"},
     {"u.ts": "export const u = 1;\n", "m.ts": "export function c(q?: any) { const w = c.m; return w; }\n"}),
    ("an error in the text of another one", {"a.ts": "export function f(q?: any): number { const v = { h: () => ({ p: g(1) }) }; return v; }\nexport const g = { p: 1, h: () => g('t'), m: 't' };\n"},
     {"a.ts": "export function f(q?: any) { const w = f; return w; }\nexport const g = { p: 1, h: () => g('t'), m: 't' };\n"}),
]
ROUTE = {"m.ts": "export function make<T>(o: { component: T }) { return { o, use: () => ({ id: 1 }) }; }\n",
         "r.ts": "import { make } from './m';\nexport const Route = make({ component: Page });\nexport function Page() { const id = Route.use().id; return id > 0 ? 'a' : null; }\n",
         "a.ts": "import { Route } from './r';\nexport const a: string | null = Route.o.component();\n"}
TOGETHER = [
    ("a component and its route with the same types", ROUTE, {"r.ts": ROUTE["r.ts"].replace("id > 0", "id > 1")}, True),
    ("a component and its route with another type", ROUTE, {"r.ts": ROUTE["r.ts"].replace("'a'", "2")}, True),
    ("the module of a route with another type", ROUTE, {"m.ts": ROUTE["m.ts"].replace("id: 1", "id: ''")}, True),
    ("a component and its route that cannot be worked out any more", ROUTE, {"r.ts": ROUTE["r.ts"].replace("component: Page", "component: Page()")}, False),
    ("the same name in two functions", {"m.ts": "export function f() { const v = 1; return v; }\nexport function g() { const v = ''; return v; }\n", "a.ts": "import { g } from './m';\nexport const a: string = g();\n"},
     {"m.ts": "export function f() { const v = 2 > 1; return v; }\nexport function g() { const v = ''; return v; }\n"}, True),
]


def check_direct(compiler, before, after):
    """Asks both images of one program about another. Which of the two answers a run depends on how soon the one with a
    checker is there, so each has to be right. Returns what was wrong, or None."""
    with TemporaryDirectory(prefix="direct", ignore_cleanup_errors=True) as scratch:
        project, cache = Path(scratch) / "p", Path(scratch) / "cache"
        project.mkdir()
        (project / "tsconfig.json").write_text(json.dumps(STRICT))

        def run(*command):
            r = subprocess.run([*command, "--noEmit", "--pretty", "false"], cwd=project, capture_output=True, text=True)
            return r.returncode, r.stdout, r.stderr

        def write(files):
            for path, text in files.items():
                (project / path).write_text(text)

        write(before)
        if run(compiler, "--check-cache", cache) != run(compiler):
            return "first run"
        ready = images(cache)
        if not ready:
            return "no image"
        warm = settled(cache)
        write(after)
        expected = run(compiler)
        options = [*GRANTS, "--check-cache", cache, "--check-image", ready[0]]
        if warm:
            code, *output = run(warm, *options)
            if code not in (123, 124) and (code - 100, *output) != expected:
                return f"image with a checker: found {(code - 100, *output)}, expected {expected}"
        found = run(ready[0], *options)
        settled(cache)  # or a process would write there after the end
        if found != expected:
            return f"image without a checker: found {found}, expected {expected}"


def main():
    compiler = str(Path(sys.argv[1]).resolve() / "ts-goose")
    failed = 0
    for name, before, edit in [case[:3] for case in COMPARISONS + UNREACHED + CIRCLES + TOGETHER]:
        for step, first, second in ("edit", before, {**before, **edit}), ("taken back", {**before, **edit}, before):
            problem = check_direct(compiler, first, second)
            if problem:
                failed += 1
                print(f"{name}, {step}: {problem}")
    # Each edit is made while there is only the image without a checker, or perhaps both, and then when there are both.
    for name, before, edit, answers, wait in [(*case, None, wait) for case in CASES for wait in (False, True)] + [(*case, True) for case in INSIDE + DECLARED + TOGETHER + FILES]:
        with TemporaryDirectory(prefix="kept", ignore_cleanup_errors=True) as scratch:
            project, cache = Path(scratch).resolve() / "parent/project", Path(scratch) / "cache"
            project.mkdir(parents=True)

            def write(files):
                for path, text in files.items():
                    if text is None:
                        (project / path).unlink(missing_ok=True)
                    else:
                        (project / path).parent.mkdir(parents=True, exist_ok=True)
                        if isinstance(text, Path):
                            (project / path).symlink_to(text)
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
                    reply = subprocess.run(direct, cwd=project, capture_output=True, text=True)
                    if answers:
                        if (reply.returncode - 100, reply.stdout, reply.stderr) != run():
                            problem = f"wrong direct answer: {reply.returncode}, {reply.stdout!r}, {reply.stderr!r}"
                    elif reply.returncode not in (123, 124):
                        problem = f"expected refusal, got {reply.returncode}"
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
        for options, text, keeps in (STRICT, "const a: string = 1;\n", True), (COMPOSITE, "export const a = class { private p = 1 };\n", False):
            (project / "tsconfig.json").write_text(json.dumps(options))
            (project / "a.ts").write_text(text)
            if not keeps:
                cache = Path(scratch) / "other"  # or the image would be asked first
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
                # Errors about declarations are not in an image, so the result is stored.
                entries = [path for path in cache.iterdir() if path.suffix not in (".image", ".latest", ".state", ".warm") and path.stat().st_size]
                if not entries:
                    failed += 1
                    print("a result that cannot be kept is not stored")
    total = 2 * len(CASES) + len(INSIDE) + len(DECLARED) + len(TOGETHER) + len(CIRCLES) + len(FILES) + 16
    print(f"{failed} of {total} failed" if failed else f"All {total} matched")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
