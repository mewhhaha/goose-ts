"""Compare supported compiler cases with the pinned ts-rust CLI or TypeScript."""

import argparse
from contextlib import contextmanager
from fnmatch import fnmatchcase
import json
import os
from pathlib import Path
from struct import pack, unpack
import subprocess
from tempfile import TemporaryDirectory

from diagnostic_projects import DIAGNOSTIC_PROJECTS
from oracle_cache import Oracle


ROOT = Path(__file__).resolve().parents[1]
CANDIDATE = ROOT / "build/ts-goose"
ORACLE = ROOT / "build/oracle/node_modules/.bin/tsc-rs"
PNPM_FIXTURE = {
    "main.ts": 'import { label } from "tools";\nconst result: number = label;\n',
    "node_modules/tools": Path(".pnpm/tools@1/node_modules/tools"),
    "node_modules/.pnpm/tools@1/node_modules/tools/index.d.ts": 'export * from "test-peer";\n',
    "node_modules/.pnpm/tools@1/node_modules/test-peer": Path("../../peer@1/node_modules/test-peer"),
    "node_modules/.pnpm/peer@1/node_modules/test-peer/index.d.ts": "export declare const label: string;\n",
}
DUPLICATE_TYPE_LIBRARY_FIXTURE = {
    "global.d.ts": "type GlobalToken = number;\ntype GlobalToken = string;\n",
    "library.d.ts": "export type Token = number;\nexport type Token = string;\n"
                    "export declare const value: Token;\n",
    "main.ts": '/// <reference path="./global.d.ts" />\n'
               'import { value, type Token } from "./library";\n'
               'const wrong: string = value;\n'
               'const token: Token = "wrong";\n'
               'const globalToken: GlobalToken = "wrong";\n',
}
CASES = {
    "misplaced_module_dependencies": (
        '{ import "side-effect"; import * as unknown from "unresolved"; }\n'
        '{ export * from "ambient"; import local = require("ambient"); }\n'
        '{ declare module "ambient" {} }\n'
        '{ declare module "virtual-*" {} import value from "virtual-data"; }\n'
        '{ import {} from "another"; }\n'
    ),
    "misplaced_module_scopes": (
        'function run() { import entry from "absent"; export * from "dep"; }\n'
        'namespace N { { import alias = require("pkg"); } }\n'
        'const nested = () => { import { a } from "not-present"; };\n'
        'class C { static { import b from "not-present"; } }\n'
        'function hidden() { declare module "private-name" {} }\n'
        '{ import value from "private-name"; }\n'
    ),
    "assignment_rest_positions": (
        "let head: any, tail: any, other: any;\n"
        "declare const list: number[], obj: { head: number };\n"
        "[...tail, head] = list;\n"
        "({...tail, head} = obj);\n"
        "[...tail, ...other, head] = list;\n"
        "[[...tail, head]] = [list];\n"
        "[...tail = list] = list;\n"
        "[...tail /* end */,] = list;\n"
        "({...tail,} = obj);\n"
        "[head, ...tail] = list; ({head, ...tail} = obj);\n"
    ),
    "assignment_rest_errors": (
        "let head: any, tail: any;\n"
        "[...tail, head] = absent;\n"
        "[...tail = [], head] = [1];\n"
        "[...tail, head, ...tail] = [1];\n"
        "[...tail, head, ...tail] = [1] as const;\n"
        "const [...first, second] = [1];\n"
        "[...tail = [],] = [2];\n"
        "const copy = [...tail, head];\n"
    ),
    "invalid_invocation_construct": (
        "const base = 2, power = 3;\n"
        "new (base ** power);\n"
        "new `count=${base}`(missing);\n"
        "new true; new null(); new undefined();\n"
        "new []; new [1, false]; new {};\n"
        "declare const mixed: string | number; new mixed();\n"
        "class C {} new C();\n"
    ),
    "invalid_invocation_array_tags": (
        "const entries = [`first`\n`second`, 'third'`fourth`];\n"
        "const grouped = [(`first` `second`)];\n"
        "const valid = [`first`, `second`];\n"
    ),
    "invalid_invocation_template": (
        "const prefix = 'label';\n"
        "prefix`name=${missing}`;\n"
        "`a${prefix}` `b`;\n"
        "(1 + 2)`abc`; true`ok`;\n"
        "declare function tag(parts: TemplateStringsArray): string; tag`ok`;\n"
    ),
    "direct_recursive_returns": (
        "function count(n: number) { if (!n) return 0; return count(n - 1); }\n"
        "function forever<T>(n: T) { return (forever(n)); }\n"
        "async function retry() { return await retry(); }\n"
        "function fall(n: number) { if (n) return fall(n - 1); }\n"
        "function bad(n: number) { return bad('wrong'); }\n"
        "function nested(n: number) { return n * nested(n - 1); }\n"
        "function shadow(shadow: () => number) { return shadow(); }\n"
        "const s: string = count(3), t: never = forever(1), v: string = fall(0);\n"
        "const wrong: string = shadow(() => 1);\n"
    ),
    "inferred_class_method_calls": (
        "class Values {\n"
        "  static flag() { return true; }\n"
        "  label() { return 'hello'; }\n"
        "  size() { return 1; }\n"
        "  static loose(): any { return false; }\n"
        "}\n"
        "const values = new Values();\n"
        "++Values.flag(); values.label()--; values.size()++;\n"
        "const num: number = Values.flag(), ok: number = Values.loose();\n"
        "const bad: string = values.size(), label: string = values.label();\n"
    ),
    "compound_numeric_operands": (
        "declare let loose: any, text: string, value: {}, count: number;\n"
        "let numbers: number[] = [1], tuple: [number] = [2];\n"
        "text *= loose; value **= null; count %= value; value >>= {};\n"
        "++numbers; numbers--; --tuple; numbers[0]++; tuple[0] *= 3;\n"
        "loose *= count; loose |= numbers; count *= loose;\n"
        "declare const fixed: {}; fixed *= {}; fixed++;\n"
        "let inferred = [1]; if (typeof inferred === 'number') inferred * 2; else inferred++;\n"
    ),
    "object_arithmetic_operands": (
        "declare const record: { n: number }, boxed: Object, free: any;\n"
        "const product = record * 2, power = 2 ** boxed;\n"
        "const mask = boxed & record, shift = record >> 1;\n"
        "const either = free | boxed, ok = free * record.n;\n"
        "const flags = true & false;\n"
        "if (typeof boxed === 'number') boxed ** 2;\n"
        "if (typeof record === 'number') record * 2;\n"
    ),
    "computed_index_assignment": (
        "interface Flags { [key: string]: boolean; [key: number]: boolean }\n"
        "interface Counts { [key: number]: number }\n"
        "const words: Flags = { ['a' + 'b']: 'x', ['c' + 'd']: 3 };\n"
        "const numbers: Flags = { [+'first']: 1, [+'second']: 'y' };\n"
        "const count: Counts = { [+'missing']: 'x' };\n"
        "const valid: Flags = { ['a' + 'b']: false };\n"
        "const fixed: Flags = { ['known']: 3 };\n"
    ),
    "contextual_keyword_of": (
        "for (var of of) {}\n"
        "for (let of /* separator */ of) {}\n"
        "for (const of of) {}\n"
        "for (const of of [1]) { of.toFixed(); }\n"
        "for (let of in { n: 1 }) {}\n"
    ),
    "contextual_keyword_interface": (
        "var interface: number, Flag: string;\n"
        "interface\nFlag\n{}\n"
        "namespace Scope { interface /*\n*/ Flag\n{} }\n"
        "interface State\n{ ready: boolean }\n"
    ),
    "contextual_keyword_interface_unknown": "interface\nUnknown\n{}\n",
    "bare_async_for_of_target": (
        "var async: any, obj: { async: any } = { async: 0 };\n"
        "for (async of [1]) {}\n"
        "for (async in { key: 1 }) {}\n"
        "for ((async) of [1]) {}\n"
        "for (obj.async of [1]) {}\n"
        "for (let async of [1]) {}\n"
        "for (\\u0061sync of [1]) {}\n"
        "async function run() { for await (async of [1]) {} }\n"
    ),
    "merged_interface_conflicts_with_abstract_base": (
        "abstract class Base { abstract p: number; abstract q: string; abstract r: number }\n"
        "interface Bad { p: string; q: number }\n"
        "class Both extends Base { r = 1 }\n"
        "interface Both extends Bad {}\n"
        "class Missing extends Base {}\n"
        "interface Missing extends Bad {}\n"
        "class Own extends Base { r = 1; p = 1 }\n"
        "interface Own extends Bad {}\n"
        "abstract class Middle extends Base {}\n"
        "class Indirect extends Middle { r = 2 }\n"
        "interface Indirect extends Bad {}\n"
        "abstract class Single { abstract p: number }\n"
        "interface OptionalProp { p?: number }\n"
        "class OptionalMerge extends Single {}\n"
        "interface OptionalMerge extends OptionalProp {}\n"
        "interface ReadOnlyProp { readonly p: number }\n"
        "class ReadOnlyMerge extends Single {}\n"
        "interface ReadOnlyMerge extends ReadOnlyProp {}\n"
        "abstract class Protected { protected abstract p: number }\n"
        "interface PublicProp { p: number }\n"
        "class VisibilityMerge extends Protected {}\n"
        "interface VisibilityMerge extends PublicProp {}\n"
        "class Unrelated extends Base { r = 2 }\n"
        "namespace Shadow { export interface Unrelated extends Bad {} }\n"
    ),
    "merged_interface_satisfies_abstract_property": (
        "abstract class Base { abstract p: number; abstract q: number }\n"
        "interface Props { p: number }\n"
        "interface InheritedProps extends Props {}\n"
        "class Inherited extends Base { q = 1 }\n"
        "interface Inherited extends InheritedProps {}\n"
        "class Direct extends Base { q = 1 }\n"
        "interface Direct { p: number }\n"
        "class Missing extends Base {}\n"
        "interface Missing extends Props {}\n"
        "abstract class Intermediate extends Base { q = 2 }\n"
        "interface Intermediate extends Props {}\n"
        "class Descendant extends Intermediate {}\n"
        "namespace Shadow { export interface NoMerge { p: number } }\n"
        "class NoMerge extends Base { q = 1 }\n"
    ),
    "invalid_own_abstract_members_are_not_inherited": (
        "abstract class Base {\n"
        "  abstract prop: string;\n"
        "  abstract second: number;\n"
        "  abstract method(): string;\n"
        "  abstract get label(): string;\n"
        "}\n"
        "class InvalidOwn extends Base {\n"
        "  abstract extra: string;\n"
        "  abstract unrelated(): number;\n"
        "  abstract get accessory(): string;\n"
        "}\n"
        "class InvalidOverride extends Base {\n"
        "  abstract prop: string;\n"
        "  abstract method(): string;\n"
        "  abstract get label(): string;\n"
        "}\n"
        "class Unrelated {\n"
        "  abstract one: string;\n"
        "  abstract method(): string;\n"
        "  abstract get label(): string;\n"
        "}\n"
        "class Descendant extends InvalidOverride {}\n"
        "abstract class Defer extends Base {\n"
        "  abstract next: string;\n"
        "}\n"
        "class DeferredChild extends Defer {}\n"
    ),
    "unrecognized_export_class_prefix": (
        "declare namespace Box {\n"
        "  export extension class Item {}\n"
        "  export typo class Other {}\n"
        "  export class Valid {}\n"
        "}\n"
        "export typo class Top {}\n"
        "export\n"
        "typo class Next {}\n"
        "export abstract class ValidAbstract {}\n"
        "export type Alias = number;\n"
    ),
    "invalid_auto_accessor_modifiers": (
        "abstract class Example {\n"
        "  declare accessor first: number;\n"
        "  accessor declare second: number;\n"
        "  accessor abstract third: number;\n"
        "  accessor fourth?: any;\n"
        "  accessor normal = 1;\n"
        "}\n"
        "accessor class InvalidClass {}\n"
        "accessor namespace Space { export interface Member {} }\n"
        "accessor import Alias = Space.Member;\n"
        "accessor export { Example };\n"
        "let accessor = 1;\n"
        "accessor;\n"
        "accessor\nclass AfterNewline {}\n"
        "let member = { accessor: 1 };\n"
    ),
    "export_import_equals_with_class_modifiers": (
        "namespace X { interface Member {} }\n"
        "export public import A = X.Member;\n"
        "export private import B = X.Member;\n"
        "export protected import C = X.Member;\n"
        "export static import D = X.Member;\n"
        "var used: A;\n"
    ),
    "abstract_property_access_in_class_expression_constructor": (
        "let Foo = class {\n"
        "    constructor() { this.bar++; this['bar']; const later = () => this.bar; (() => this.bar)(); }\n"
        "    abstract bar;\n"
        "    read() { return this.bar; }\n"
        "};\n"
        "let Alias = (class Inner {\n"
        "    constructor() { this.value; this.read(); }\n"
        "    abstract value: number;\n"
        "    abstract read(): number;\n"
        "});\n"
        "let Concrete = class {\n"
        "    value = 0;\n"
        "    constructor() { this.value++; }\n"
        "};\n"
    ),
    "abstract_properties_in_annotated_and_prototype_bindings": (
        "interface Plain { prop: string; toString: () => string }\n"
        "abstract class A {\n"
        "  abstract prop: string;\n"
        "  abstract toString: () => string;\n"
        "  constructor(other: A) {\n"
        "    this.toString;\n"
        "    const { prop: own, toString: ownFn }: A = this;\n"
        "    const { prop: inferred, toString: inferredFn } = this;\n"
        "    let target: () => string; ({ toString: target } = this);\n"
        "    const { prop: asPlain, toString: fn }: Plain = this;\n"
        "    const { prop: asAny, toString: fn2 }: any = this;\n"
        "    const { prop: away, toString: otherFn }: A = other;\n"
        "    const { prop: viaAssert } = this as A;\n"
        "    let prop: string;\n"
        "    ({ prop } = this as Plain);\n"
        "    ({ prop } = this as A);\n"
        "  }\n"
        "}\n"
        "class C extends A {\n"
        "  prop = 'ok'; toString = () => 'ok';\n"
        "  constructor(other: A) {\n"
        "    super(other);\n"
        "    let {prop, toString}: A = this;\n"
        "    let {prop: own}: C = this;\n"
        "    this.toString;\n"
        "  }\n"
        "}\n"
        "class NoOverride {\n"
        "  constructor() { this.toString(); let { toString } = this; }\n"
        "}\n"
    ),
    "abstract_properties_during_instance_initialization": (
        "abstract class Base {\n"
        "  abstract prop: string;\n"
        "  abstract cb: (v: string) => void;\n"
        "  abstract get label(): string;\n"
        "  abstract method(): void;\n"
        "  constructor(other: Base, p = this.prop) {\n"
        "    this.prop = p; this.cb(this.label); this.method();\n"
        "    other.cb(other.prop); this['prop'];\n"
        "    const later = () => this.prop; (() => this.prop)();\n"
        "    let {prop, ['label']: label} = this; ({ prop, 'label': label } = this);\n"
        "  }\n"
        "  field = this.prop;\n"
        "  later = () => this.prop;\n"
        "  read() { return this.prop; }\n"
        "}\n"
        "abstract class Child extends Base {\n"
        "  cb = (v: string) => {};\n"
        "  constructor(other: Base) { super(other); this.cb(this.prop); }\n"
        "}\n"
        "class Concrete extends Child {\n"
        "  prop = ''; get label() { return ''; } method() {}\n"
        "  constructor(other: Base) { super(other); this.cb(this.prop); }\n"
        "}\n"
    ),
    "missing_import_equals_preserves_declaration": (
        "export default abstract class PublicBase {}\n"
        "default abstract class HiddenBase {}\n"
        "import abstract class FollowingClass {}\n"
        "import LostFunction function followingFunction() {}\n"
        "import LostConst const followingValue = 2;\n"
        "import LostQualifier Named.Other;\n"
    ),
    "abstract_class_to_queried_constructor_interface": (
        "interface Entry { value: number; }\n"
        "interface Maker { new (): Entry; prototype: Entry; label: string; }\n"
        "declare var factory: Maker;\n"
        "abstract class AbstractEntry { value = 1; static label = 'a'; }\n"
        "class ConcreteEntry { value = 1; static label = 'c'; }\n"
        "abstract class ProtectedEntry { protected constructor() {} value = 1; static label = 'p'; }\n"
        "let target: typeof factory;\n"
        "target = AbstractEntry;\n"
        "target = ConcreteEntry;\n"
        "target = ProtectedEntry;\n"
        "const fromAbstract: typeof factory = AbstractEntry;\n"
        "let abstractTarget: typeof AbstractEntry;\n"
        "abstractTarget = factory;\n"
        "function shadow(factory: any, input: typeof factory) { input = AbstractEntry; }\n"
    ),
    "abstract_generic_class_diagnostic": (
        "abstract class Base<A, B> { abstract first(): A; abstract second(): B; }\n"
        "class Missing<T extends string = string, U = number> extends Base<T,U> {}\n"
        "class PartlyImplemented extends Base<number,string> { first() { return 1; } }\n"
        "class Complete extends Base<number,string> { first() { return 1; } second() { return 'ok'; } }\n"
    ),
    "abstract_class_member_line_break": (
        "class Split {\n"
        "    abstract\n"
        "    work() { return 1; }\n"
        "}\n"
        "class FromComment {\n"
        "    abstract /* newline\n"
        "    */ work() { return 2; }\n"
        "}\n"
        "abstract class Stacked {\n"
        "    public abstract\n"
        "    work() {}\n"
        "}\n"
        "class Computed {\n"
        "    abstract\n"
        "    ['work']() {}\n"
        "}\n"
        "abstract class SameLine { abstract work(): void; }\n"
        "class Invalid { abstract work(): void; }\n"
    ),
    "abstract_class_line_break": (
        "abstract /* inline */ class SameLine {}\n"
        "new SameLine();\n"
        "abstract\n"
        "class Ordinary {}\n"
        "new Ordinary();\n"
        "abstract /* newline\n"
        "*/ class FromComment {}\n"
        "new FromComment();\n"
        "function local() {\n"
        "    abstract\n"
        "    class Local {}\n"
        "    new Local();\n"
        "}\n"
        "function bound(abstract: number) {\n"
        "    abstract\n"
        "    class Bound {}\n"
        "    return new Bound();\n"
        "}\n"
    ),
    "abstract_missing_direct_member_list": (
        "abstract class Base5 { abstract m1(): void; abstract m2(): void; abstract m3(): void; abstract m4(): void; abstract m5(): void; }\n"
        "class Child5 extends Base5 {}\n"
        "const expr5 = class extends Base5 {};\n"
        "abstract class Base6 { abstract m1(): void; abstract m2(): void; abstract m3(): void; abstract m4(): void; abstract m5(): void; abstract m6(): void; }\n"
        "class Child6 extends Base6 {}\n"
        "const expr6 = class extends Base6 {};\n"
        "abstract class Base8 { abstract m1(): void; abstract m2(): void; abstract m3(): void; abstract m4(): void; abstract m5(): void; abstract m6(): void; abstract m7(): void; abstract m8(): void; }\n"
        "class Child8 extends Base8 {}\n"
        "const expr8 = class extends Base8 {};\n"
        "class ImplementsOne extends Base6 { m1() {} }\n"
        "const implementsOne = class extends Base6 { m1() {} };\n"
    ),
    "assign_abstract_constructor_bindings": (
        "class Concrete {}\n"
        "abstract class Abstract {}\n"
        "declare const ambient: typeof Abstract;\n"
        "let named: typeof Abstract = Abstract;\n"
        "var repeated: typeof Abstract = Abstract;\n"
        "const badAmbient: typeof Concrete = ambient;\n"
        "const badNamed: typeof Concrete = named;\n"
        "const badRepeated: typeof Concrete = repeated;\n"
        "var repeated = Abstract;\n"
        "const same: typeof Abstract = named;\n"
        "const regular: typeof Concrete = Concrete;\n"
        "const concrete: typeof Concrete = regular;\n"
        "declare const untyped: any;\n"
        "const good: typeof Concrete = untyped;\n"
        "function local(named: typeof Concrete) { const ok: typeof Concrete = named; }\n"
    ),
    "assign_asserted_constructor_binding": (
        "abstract class Wide {}\n"
        "class Narrow extends Wide {}\n"
        "declare let refined: typeof Wide;\n"
        "declare function assertNarrow(x: unknown): asserts x is typeof Narrow;\n"
        "assertNarrow(refined);\n"
        "const ok: typeof Narrow = refined;\n"
    ),
    "construct_abstract_factory_parameter": (
        "abstract class Base { abstract method(): number; }\n"
        "class Concrete extends Base { method() { return 1; } }\n"
        "function bad(Factory: typeof Base) { new Factory(); }\n"
        "function good(Factory: typeof Concrete) { new Factory(); }\n"
        "function anyFactory(Factory: any) { new Factory(); }\n"
        "function explicit<T>(Factory: new () => T) { new Factory(); }\n"
        "function shadow(Base: typeof Concrete, Factory: typeof Base) { new Factory(); }\n"
        "declare function isCtor(x: unknown): x is typeof Concrete;\n"
        "function narrowed(Factory: typeof Base) { if (isCtor(Factory)) new Factory(); }\n"
    ),
    "construct_declared_class_instances": (
        "abstract class Abstract {}\n"
        "class Concrete {}\n"
        "declare const a: Abstract;\n"
        "declare const b: Concrete;\n"
        "declare const ctor: typeof Concrete;\n"
        "declare const typed: {new(): Abstract};\n"
        "declare const untyped: any;\n"
        "new a();\n"
        "new b();\n"
        "new ctor();\n"
        "new typed();\n"
        "new untyped();\n"
        "new Abstract();\n"
        "function local(a: any) { new a(); }\n"
        "\ninterface Merged { new (): Concrete }\n"
        "class Merged {}\n"
        "declare const merged: Merged; new merged();\n"
        "declare function isCtor(x: unknown): x is {new(): Concrete};\n"
        "if (isCtor(b)) new b();\n"
    ),
    "abstract_method_overload_groups": (
        "abstract class Methods {\n"
        "  abstract regular(x: number): void;\n"
        "  regular(x: string): void;\n"
        "  abstract regular(x: boolean): void;\n"
        "  regular(x: unknown): void {}\n"
        "  abstract tail(): void;\n"
        "  tail(x: number): void;\n"
        "  head(x: number): void;\n"
        "  abstract head(): void;\n"
        "  abstract split(): void;\n"
        "  intervening = 0;\n"
        "  abstract split(x: number): void;\n"
        "  abstract ['computed'](x: number): void;\n"
        "  ['computed'](x: string): void;\n"
        "  ['computed'](x: unknown): void {}\n"
        "  abstract separate(): void;\n"
        "  static separate(): void {}\n"
        "  ordinary(x: number): void;\n"
        "}\n"
        "abstract class SeparateClass { abstract ordinary(x: number): void; }\n"
    ),
    "abstract_members_in_nonabstract_base": (
        "class Malformed {\n"
        "  abstract foo(): void;\n"
        "  abstract value: number;\n"
        "}\n"
        "class Direct extends Malformed {}\n"
        "class Transitive extends Direct {}\n"
        "abstract class Intermediate extends Malformed {}\n"
        "class Concrete extends Intermediate { foo() {} value = 0; }\n"
        "class Override extends Malformed { foo() {} value = 0; }\n"
        "class AlreadyImplemented extends Override {}\n"
        "class WithBody { abstract ready(): boolean { return true; } }\n"
        "class MustImplement extends WithBody {}\n"
    ),
    "abstract_accessor_implementation": (
        "abstract class Sample {\n"
        "  abstract get legal(): number;\n"
        "  abstract set allowed(value: number);\n"
        "  abstract get invalid(): number { return 1; }\n"
        "  abstract set invalidSet(value: number) {}\n"
        "  abstract get ['computed'](): number { return 1; }\n"
        "  abstract method(): number { return 1; }\n"
        "  abstract value = 2;\n"
        "  private abstract get privateAccessor(): number { return 1; }\n"
        "  static abstract set staticAccessor(value: number) {}\n"
        "}\n"
        "class Concrete {\n"
        "  abstract get invalid(): number { return 1; }\n"
        "  get legal(): number { return 2; }\n"
        "}\n"
        "const Expression = class { abstract get value(): number { return 1; } };\n"
    ),
    "abstract_constructor_explicit_variable_type": (
        "class Concrete {}\n"
        "abstract class Abstract extends Concrete {}\n"
        "class Derived extends Abstract {}\n"
        "var typed: typeof Abstract = Concrete;\n"
        "let changing: typeof Abstract = Derived;\n"
        "const fixed: typeof Abstract = Concrete;\n"
        "declare let ambient: typeof Abstract;\n"
        "const plain: typeof Concrete = Abstract;\n"
        "new typed; new changing(); new fixed(); new ambient(); new plain();\n"
        "typed = Derived; new typed();\n"
        "function local(typed: typeof Concrete) { return new typed(); }\n"
        "function shadow() { const typed = Concrete; return new typed(); }\n"
    ),
    "abstract_constructor_predicate_controls": (
        "class Concrete {}\n"
        "abstract class Abstract {}\n"
        "declare function concrete(x: typeof Abstract): x is typeof Concrete;\n"
        "declare function assertConcrete(x: typeof Abstract): asserts x is typeof Concrete;\n"
        "var typed: typeof Abstract = Concrete;\n"
        "if (concrete(typed)) { new typed(); }\n"
        "if (!concrete(typed)) throw Error();\n"
        "new typed();\n"
        "var asserted: typeof Abstract = Concrete;\n"
        "assertConcrete(asserted);\n"
        "new asserted();\n"
    ),
    "abstract_constructor_annotation_unions": (
        "class ConcreteA { a = 0 }\n"
        "class ConcreteB { b = 0 }\n"
        "abstract class AbstractA { x = 0 }\n"
        "abstract class AbstractB { y = 0 }\n"
        "type Concrete = typeof ConcreteA | typeof ConcreteB;\n"
        "type Abstract = typeof AbstractA | typeof AbstractB;\n"
        "type Mixed = Concrete | Abstract;\n"
        "declare const a: Mixed;\n"
        "declare const b: Abstract;\n"
        "declare const c: Concrete;\n"
        "new a();\n"
        "new b();\n"
        "new c();\n"
        "function local(a: typeof ConcreteA) { return new a(); }\n"
        "[ConcreteA, AbstractA, AbstractB].map(cls => new cls());\n"
        "[AbstractA, ConcreteA].map(cls => new cls());\n"
        "[AbstractA, AbstractB].map(cls => new cls());\n"
        "[ConcreteA, ConcreteB].map(cls => new cls());\n"
        "[ConcreteA, AbstractA].map((cls: abstract new () => object) => cls);\n"
        "const custom = { map(fn: (c: typeof ConcreteA) => ConcreteA) { return fn(ConcreteA) } };\n"
        "custom.map(cls => new cls());\n"
    ),
    "abstract_mixin_factory_result": (
        "interface Extra { x(): void }\n"
        "function make<T extends abstract new (...args: any[]) => object>(base: T): T & (abstract new (...args: any[]) => Extra) {\n"
        "  abstract class Mixed extends base { x() {} }\n"
        "  return Mixed;\n"
        "}\n"
        "class Concrete {}\n"
        "abstract class AbstractBase { abstract method(): void; }\n"
        "const MC = make(Concrete);\n"
        "const MA = make(AbstractBase);\n"
        "new MC();\n"
        "new MA();\n"
        "class DoesNotImplement extends MA {}\n"
        "class Implements extends MA { method() {} }\n"
        "abstract class AbstractDerived extends MA {}\n"
        "new Implements();\n"
        "interface Override { method(): void }\n"
        "declare function implementsMethod<T extends abstract new (...args: any[]) => object>(base: T): T & (abstract new (...args: any[]) => Override);\n"
        "const MM = implementsMethod(AbstractBase);\n"
        "class AlreadyProvided extends MM {}\n"
    ),
    "abstract_mixin_type_parameter": (
        "function invalid<T extends abstract new (...args: any[]) => object>(base: T) {\n"
        "    class Derived extends base {}\n"
        "    return Derived;\n"
        "}\n"
        "function allowed<T extends abstract new (...args: any[]) => object>(base: T) {\n"
        "    abstract class Derived extends base {}\n"
        "    return Derived;\n"
        "}\n"
        "function concrete<T extends new (...args: any[]) => object>(base: T) {\n"
        "    class Derived extends base {}\n"
        "    return Derived;\n"
        "}\n"
        "function expr<T extends abstract new (...args: any[]) => object>(base: T) {\n"
        "    return class extends base {};\n"
        "}\n"
        "function named<T extends abstract new (...args: any[]) => object>(base: T) {\n"
        "    return class Named extends base {};\n"
        "}\n"
        "function shadowed<T extends abstract new (...args: any[]) => object>(base: T) {\n"
        "    class Concrete {}\n"
        "    {\n"
        "        const base = Concrete;\n"
        "        class Derived extends base {}\n"
        "    }\n"
        "}\n"
        "function direct(base: abstract new (...args: any[]) => object) {\n"
        "    class Derived extends base {}\n"
        "    return Derived;\n"
        "}\n"
    ),
    "constructor_overload_visibility": (
        "export {};\n"
        "class PrivateImplementation {\n"
        "  public constructor(a: boolean);\n"
        "  protected constructor(a: number);\n"
        "  private constructor(a: string);\n"
        "  private constructor() {}\n"
        "}\n"
        "class PublicImplementation {\n"
        "  protected constructor(a: number);\n"
        "  constructor(a: string);\n"
        "  public constructor() {}\n"
        "}\n"
        "declare class Ambient {\n"
        "  protected constructor(a: number);\n"
        "  constructor(a: string);\n"
        "  protected constructor(a: boolean);\n"
        "}\n"
        "class Uniform {\n"
        "  protected constructor(a: number);\n"
        "  protected constructor(a: string);\n"
        "  protected constructor() {}\n"
        "}\n"
    ),
    "mixin_intersection_accessor_forms": (
        "export {};\n"
        "function getMixin<T extends { new (...args: any[]): {} }>(base: T) {\n"
        '  return class extends base { get prop(): string { return ""; } };\n'
        "}\n"
        "function setMixin<T extends { new (...args: any[]): {} }>(base: T) {\n"
        "  return class extends base { set prop(v: string) {} };\n"
        "}\n"
        'class Get { get prop(): string { return ""; } }\n'
        "class SetBase { set prop(v: string) {} }\n"
        'class Pair { get prop(): string { return ""; } set prop(v: string) {} }\n'
        'class A extends getMixin(SetBase) { get prop(): string { return ""; } }\n'
        'class B extends setMixin(Get) { get prop(): string { return ""; } }\n'
        'class C extends getMixin(Get) { get prop(): string { return ""; } }\n'
        'class D extends getMixin(Pair) { get prop(): string { return ""; } }\n'
        'class E extends getMixin(SetBase) { get prop(): string { return ""; } set prop(v: string) {} }\n'
    ),
    "base_factory_constructor_return_types": (
        "export {};\n"
        "interface Box<T> { value: T }\n"
        "interface Empty<T> {}\n"
        "interface Same { new (s: string): Box<number>; new (n: number): Box<number>; }\n"
        "interface Mixed { new (s: string): Box<string>; new (n: number): Box<number>; }\n"
        "interface Unused { new (s: string): Empty<string>; new (n: number): Empty<number>; }\n"
        "interface Generic { new <T>(s: T): Box<T>; new (s: string): Box<string>; }\n"
        "declare function same(): Same;\n"
        "declare function mixed(): Mixed;\n"
        "declare function unused(): Unused;\n"
        "declare function generic(): Generic;\n"
        "class SameResults extends same() {}\n"
        "class MixedResults extends mixed() {}\n"
        "class UnusedResults extends unused() {}\n"
        "class GenericResults extends generic() {}\n"
        "declare function literal(): { new (s: string): Box<string>; new (n: number): Box<number> };\n"
        "class LiteralResults extends literal() {}\n"
    ),
    "base_factory_constructor_type_arity": (
        "export {};\n"
        "interface Base<T, U> { x: T; y: U }\n"
        "interface Variants {\n"
        "    new (x: string, y: string): Base<string, string>;\n"
        "    new <T>(x: T): Base<T,T>;\n"
        "    new <T, U = number>(x: T, y: U): Base<T,U>;\n"
        "}\n"
        "declare function create(): Variants;\n"
        "class Good0 extends create() {}\n"
        "class Good1 extends create()<number> {}\n"
        "class Good2 extends create()<string, number> {}\n"
        "class Wrong3 extends create()<string, number, boolean> {}\n"
        "declare function defaulted(): { new <T, U=number>(): Base<T,U> };\n"
        "class Defaulted extends defaulted()<string> {}\n"
        "declare function noGenerics(): { new (): Base<string,string> };\n"
        "class WrongPlain extends noGenerics()<string> {}\n"
        "declare function parameterized<T>(): Variants;\n"
        "class WrongFactory extends parameterized<number>()<string, number, boolean> {}\n"
    ),
    "generic_namespace_constructor_access": (
        "export {};\n"
        "namespace Scope {\n"
        "    class Hide<T> {\n"
        "        private constructor(x: T) {}\n"
        "        static own() { new Hide(0); }\n"
        "    }\n"
        "    class Keep<T, U> {\n"
        "        protected constructor(x: T, y: U) {}\n"
        '        static own() { new Keep(0, ""); }\n'
        "    }\n"
        "    class Child extends Keep<number, string> {\n"
        '        constructor() { super(0, ""); }\n'
        '        static inside() { new Keep(1, ""); }\n'
        "    }\n"
        "    class Pub<T> { constructor(x: T) {} }\n"
        "    new Hide(0);\n"
        '    new Keep(1, "");\n'
        "    new Pub(0);\n"
        "    new Hide();\n"
        "}\n"
    ),
    "instance_constructor_has_no_typed_call_signature": (
        "export {};\n"
        "class Plain {}\n"
        "declare const p: Plain;\n"
        "const none: () => void = p.constructor;\n"
        "const one: (x: number) => void = p.constructor;\n"
        "const broad: Function = p.constructor;\n"
        'const bracket: () => void = p["constructor"];\n'
        "p.constructor();\n"
        'class Own { ["constructor"] = () => {}; }\n'
        "const own: () => void = new Own().constructor;\n"
        "class Derived extends Own {}\n"
        "const inherited: () => void = new Derived().constructor;\n"
    ),
    "constructor_visibility_precedes_arguments": (
        "export {};\n"
        "class A { private constructor(x: number) {} static make() { new A(1); } }\n"
        "class B { protected constructor(x: number) {} static make() { new B(1); } }\n"
        "class D extends B { static make() { new B(2); } }\n"
        "new A(1);\n"
        "new B(2);\n"
        "new A(\"wrong\");\n"
        "new B();\n"
        "new A(missing);\n"
        "class Hidden {\n"
        "  private constructor(x: number);\n"
        "  private constructor(x: any) {}\n"
        "}\n"
        "new Hidden();\n"
        "new Hidden(missing);\n"
    ),
    "private_constructor_access": (
        "export {};\n"
        "class Hidden {\n"
        "  private constructor() {}\n"
        "  static own() { new Hidden(); }\n"
        "  method() {\n"
        "    class Nested { m() { new Hidden(); } }\n"
        "  }\n"
        "}\n"
        "class Other {\n"
        "  static fail() { new Hidden(); }\n"
        "}\n"
        "new Hidden();\n"
        "class Open { constructor() {} }\n"
        "new Open();\n"
    ),
    "protected_constructor_access": (
        "export {};\n"
        "class Base {\n"
        "  protected constructor() {}\n"
        "  static own() { new Base(); }\n"
        "  method() {\n"
        "    class Nested { m() { new Base(); } }\n"
        "  }\n"
        "}\n"
        "class Derived extends Base {\n"
        "  public constructor() { super(); }\n"
        "  static make() { new Base(); }\n"
        "}\n"
        "class Foreign {\n"
        "  static fail() { new Base(); }\n"
        "}\n"
        "new Base();\n"
        "new Derived();\n"
    ),
    "explicit_empty_record_class_base": (
        "export {};\n"
        "let missing: {};\n"
        "class BeforeAssignment extends missing {}\n"
        "const initialized: {} = {};\n"
        "class Initialized extends initialized {}\n"
        "let boxed: {} = class {};\n"
        "class Annotated extends boxed {}\n"
        "const Factory: new () => object = class {};\n"
        "class Valid extends Factory {}\n"
    ),
    "void_function_class_base": (
        "export {};\n"
        "function Legacy() { this.x = 1; }\n"
        "new Legacy();\n"
        "class Invalid extends Legacy {}\n"
        "function Empty() {}\n"
        "class InvalidEmpty extends Empty {}\n"
        "function Explicit(): void {}\n"
        "class InvalidExplicit extends Explicit {}\n"
        "function Factory() { return class {}; }\n"
        "class ValidFactory extends Factory() {}\n"
    ),
    "private_heritage_constructor": (
        "export {};\n"
        "declare namespace A {\n"
        "  namespace B {\n"
        "    class Hidden { private constructor(); }\n"
        "    class Scoped { protected constructor(); }\n"
        "    class Open { constructor(); }\n"
        "  }\n"
        "}\n"
        "class Bad extends A . B . Hidden {}\n"
        "class Good extends A.B.Scoped {}\n"
        "class AlsoGood extends A.B.Open {}\n"
        "class Local { private constructor() {} make() { class Allowed extends Local {} } }\n"
        "class BadLocal extends Local {}\n"
    ),
    "utility_keys_partial": (
        'interface Fields { value: number; label?: string }\n'
        'declare const partial: Partial<Fields>; delete partial.value; delete partial.missing;\n'
        'declare const indexed: Partial<{ [key: string]: number }>; delete indexed.other;\n'
        'if ("extra" in partial) { partial.extra; }\n'
    ),
    "utility_keys_modifiers": (
        'interface Item { amount: number; label?: string }\n'
        'declare const frozen: Readonly<Item>; frozen.amount; frozen.extra;\n'
        'declare const required: Required<Item>; required.label; required.extra = 1;\n'
        'declare const nested: Partial<Readonly<Item>>; nested.missing;\n'
    ),
    "signature_array_inference": (
        'declare let id: { <T>(x: T): T }; declare let empty: { <S>(): S[] };\n'
        'id = empty;\n'
        'declare const wrap: <S>(value: S) => Array<S>; id = wrap;\n'
        'const valid: <T>(x: T) => T[] = wrap;\n'
    ),
    "signature_array_constructor": (
        'declare const nested: new <S extends string>() => S[][];\n'
        'const bad: new <T>() => T = nested;\n'
        'declare const wrap: new <S>(s: S) => S[];\n'
        'const other: new <T>(x: number) => T = wrap;\n'
    ),
    "signature_record_repeated": (
        'declare let tied: <T>(value: { a: T; b: T }) => T[];\n'
        'declare let separate: <U, V>(pair: { a: U; b: V }) => U[];\n'
        'separate = tied; tied = separate;\n'
        'const valid: <U, V extends U>(pair: { a: U; b: V }) => U[] = tied;\n'
    ),
    "signature_record_constructor": (
        'declare const same: new <T>(x: { a: T }, y: { a: T; b: T }) => string;\n'
        'const bad: new <T, U>(x: { a: T }, y: { a: U; b: U }) => string = same;\n'
        'const good: new <A>(x: { a: A }, y: { a: A; b: A }) => string = same;\n'
    ),
    "signature_record_constraint": (
        'class Base { value!: string; }\n'
        'declare const bounded: <T extends Base>(item: { a: T; b: T }) => T[];\n'
        'const bad: <T>(item: { a: T; b: T }) => T[] = bounded;\n'
        'const good: <U extends Base>(item: { a: U; b: U }) => U[] = bounded;\n'
    ),
    "signature_record_order": (
        'declare const same: <T>(pair: { a: T; b: T }) => void;\n'
        'const reordered: <A, B>(p: { b: B; a: A }) => void = same;\n'
        'const independent: <A, B>(p: { a: B; b: A }) => void = same;\n'
    ),
    "signature_record_bounds": (
        'type Numeric = number; type Top = unknown;\n'
        'declare const bounded: <T extends Numeric>(x: { a: T }) => void;\n'
        'declare const broad: <T extends Top>(x: { a: T }) => void;\n'
        'declare const dependent: <S, T extends S>(x: { a: S; b: T }) => void;\n'
        'const bad: <U>(x: { a: U }) => void = bounded;\n'
        'const valid: <U>(x: { a: U }) => void = broad;\n'
        'const linked: <U>(x: { a: U; b: U }) => void = dependent;\n'
    ),
    "signature_object_call": (
        'interface Apply { (value: number): string; }\n'
        'declare const obj: Object; declare let apply: Apply; apply = obj;\n'
        'declare const fn: Function; const invalid: <T>(x: T) => T = fn;\n'
        'const valid: Object = apply;\n'
    ),
    "signature_object_construct": (
        'interface Factory { new (x: number): string; }\n'
        'declare const obj: Object; declare let make: Factory; make = obj;\n'
        'declare function use(factory: new () => any): void; use(obj);\n'
        'declare const other: object; const invalid: { new(): any } = other;\n'
    ),
    "signature_object_narrowing": (
        'declare let x: Object; declare let e: Error;\n'
        'if (typeof x === "function") { const f: () => void = x; }\n'
        'if (typeof e === "function") { const f: () => void = e; }\n'
        'declare function g(a: () => void): string; declare function g(a: any): number;\n'
        'const c: number = g(x);\n'
    ),
    "symbol_relation_optional": (
        'declare class Box { [Symbol.iterator]: { x: string }; }\n'
        'interface Maybe { [Symbol.iterator]?: { x: string }; }\n'
        'declare const maybe: Maybe; const box: Box = maybe;\n'
        'const valid: Maybe = new Box();\n'
    ),
    "symbol_relation_overload": (
        'declare const key: unique symbol;\n'
        'declare class Box { [key]: { x: string; y: number }; }\n'
        'interface Narrow { [key]: { x: string }; }\n'
        'declare function read(value: Box): number;\n'
        'declare function read(value: any): string;\n'
        'declare const narrow: Narrow; const text: string = read(narrow);\n'
        'const num: number = read(new Box());\n'
    ),
    "symbol_relation_object": (
        'declare class Box { [Symbol.iterator]: { x: string; y: number }; }\n'
        'interface Narrow { [Symbol.iterator]: { x: string }; }\n'
        'declare const narrow: Narrow; const box: Box = narrow;\n'
        'const valid: Narrow = new Box();\n'
    ),
    "symbol_relation_visibility": (
        'declare class Box { private [Symbol.iterator]: { x: number }; }\n'
        'interface Visible { [Symbol.iterator]: { x: number }; }\n'
        'declare const visible: Visible; const box: Box = visible;\n'
        'const invalid: Visible = new Box();\n'
    ),
    "override_callback_query": (
        'declare const basic: { x: string };\n'
        'declare const specific: { x: string; y: number };\n'
        'declare class Base { protected cb: (input: typeof basic) => void; }\n'
        'declare class Child extends Base { cb: (arg: typeof specific) => void; }\n'
        'declare class Valid extends Child { cb: (arg: typeof basic) => void; }\n'
    ),
    "override_callback_object": (
        'declare class Base { cb: (a: { x: number }) => number; }\n'
        'declare class Bad extends Base { cb: (b: { x: number; y: string; z: boolean }) => number; }\n'
        'declare class Optional extends Base { cb: (b: { x: number; y?: string }) => number; }\n'
    ),
    "override_method_arity": (
        'class Base { run() { return 1; } }\n'
        'class Extra extends Base { run(input: string) { return 2; } }\n'
        'class Optional extends Base { run(input?: string) { return 2; } }\n'
        'const invalid: Base = new Extra();\n'
    ),
    "override_method_parameter": (
        'class Base { run(x: number) {} }\n'
        'class Child extends Base { run(input?: string) {} }\n'
        'declare const child: Child; const base: Base = child;\n'
    ),
    "private_setter_access": (
        'class Box {\n'
        '  set #value(v: number) {}\n'
        '  set #pair(v: number) {} get #pair() { return 1; }\n'
        '  test() {\n'
        '    this.#value = 1; this.#value ??= 2; this.#pair++;\n'
        '    [this.#value] = [2]; ({ n: this.#value } = { n: 1 });\n'
        '    const copy = this.#value; this.#value++; this.#value += 2;\n'
        '  }\n'
        '}\n'
    ),
    "private_setter_expression": (
        'const Box = class {\n'
        '  set #value(v: number) {}\n'
        '  test() { this.#value = 2; this.#value -= 1; return this.#value; }\n'
        '};\n'
    ),
    "class_method_assignment_optional": (
        'class Base { run(value: number) {} }\n'
        'class Mid extends Base { run() {} }\n'
        'class Derived extends Mid { run(item?: string) {} }\n'
        'declare let base: Base, derived: Derived; base = derived;\n'
        'const valid: Mid = derived;\n'
    ),
    "class_method_assignment_second": (
        'class Base { protected run(x: number, y: number) {} }\n'
        'class Mid extends Base { protected run(x: number) {} }\n'
        'class Derived extends Mid { run(x: number, y?: string) {} }\n'
        'declare const derived: Derived; const base: Base = derived;\n'
    ),
    "class_method_assignment_generic": (
        'class Base<T> { run(x: T, y: T) {} }\n'
        'class Mid<T> extends Base<T> { run(x: T) {} }\n'
        'class Derived<T> extends Mid<T> { run(x: T, y?: number) {} }\n'
        'declare let base: Base<string>, derived: Derived<string>; base = derived;\n'
        'declare const numeric: Derived<number>; const valid: Base<number> = numeric;\n'
    ),
    "class_method_assignment_result": (
        'declare class Box<T> { update(value: T): T; }\n'
        'declare class Item<U> { update(input?: U): U; }\n'
        'declare let box: Box<number>, item: Item<string>; box = item;\n'
    ),
    "inherited_accessor_method": (
        'class Base { get value() { return 1; } set value(v: number) {} }\n'
        'class Derived extends Base { value() { return 1; } }\n'
    ),
    "inherited_accessor_callable": (
        'class Base { get fn() { return () => 1; } static get other() { return 1; } }\n'
        'class Mid extends Base {}\n'
        'class Child extends Mid { override fn() { return 1; } other() { return 1; } }\n'
    ),
    "inherited_accessor_computed": (
        'const key = "read";\n'
        'class Base { get [key]() { return () => 1; } }\n'
        'class Child extends Base { ["read"]() { return 1; } }\n'
    ),
    "inherited_member_form": (
        'export {};\n'
        'class Base { m() { return 1; } p!: () => number; static s() { return 1; } }\n'
        'class Mid extends Base {}\n'
        'class Child extends Mid {\n'
        '  get m() { return () => 1; }\n'
        '  set m(value: () => number) {}\n'
        '  p(): number;\n'
        '  p() { return 1; }\n'
        '  static get s() { return () => 1; }\n'
        '}\n'
        'class Valid extends Base { m = () => 1; p = () => 1; }\n'
        'class WithParameter { constructor(public apply: () => number) {} }\n'
        'class Method extends WithParameter { apply() { return 1; } }\n'
    ),
    "recursive_interface_call_specialization": (
        'export {};\n'
        'interface Callable<T> { (value: T): T; child: Callable<boolean>; }\n'
        'function check() {\n'
        '  let text!: Callable<string>;\n'
        '  const value: string = text("ok");\n'
        '  text(true);\n'
        '  let flag!: Callable<boolean>;\n'
        '  flag(true);\n'
        '  flag("no");\n'
        '}\n'
    ),
    "asserted_single_record_array": (
        'export {};\n'
        '<{ id: number; }[]>[{ foo: "s" }];\n'
        '<{ id: number; }[]>[{ foo: "s" }, {}];\n'
        '<{ id: number; }[]>[{ foo: "s" }, { id: 1 }];\n'
        '<{ id: number; }[]>[{ id: 1, foo: "s" }];\n'
        '<{ id: number; count: number }[]>[{ id: 1, foo: "s" }];\n'
        '<{ id: number; }[]>[{ id: 1 }];\n'
        '[{ foo: "s" }] as { id: number; }[];\n'
    ),
    "instanceof_empty_class_instance": (
        'export {};\n'
        'class Plain {}\n'
        'declare const plain: Plain;\n'
        'const wrong = {} instanceof plain;\n'
        'const grouped = {} instanceof (plain);\n'
        'const ctor = {} instanceof Plain;\n'
        'declare const dynamic: any;\n'
        'const allowedAny = {} instanceof dynamic;\n'
        'class Custom {\n'
        '    [Symbol.hasInstance](value: unknown) { return true; }\n'
        '}\n'
        'declare const custom: Custom;\n'
        'const allowedCustom = {} instanceof custom;\n'
        'class Inherited extends Custom {}\n'
        'declare const inherited: Inherited;\n'
        'const allowedInherited = {} instanceof inherited;\n'
        'class Merged {}\n'
        'interface Merged { [Symbol.hasInstance](value: unknown): boolean; }\n'
        'declare const merged: Merged;\n'
        'const allowedMerged = {} instanceof merged;\n'
        'namespace N {\n'
        '    class Scoped {}\n'
        '    declare const scoped: Scoped;\n'
        '    const scopedWrong = {} instanceof scoped;\n'
        '    const scopedOK = {} instanceof Scoped;\n'
        '}\n'
    ),
    "boxed_number_addition": (
        'export {};\n'
        'declare const a: Number;\n'
        'declare const b: Number;\n'
        'const wrong = a + b;\n'
        'const grouped = (a) + b;\n'
        'const concatenated = a + " kg";\n'
        'const primitive = 1 + 2;\n'
        'function shadow() {\n'
        '    type Number = number;\n'
        '    const a: Number = 1;\n'
        '    const b: Number = 2;\n'
        '    return a + b;\n'
        '}\n'
    ),
    "class_parameters_in_base_call": (
        'export {};\n'
        'declare function base<T, U = T>(): new () => {};\n'
        'class Real<T> {}\n'
        'class Valid<T> extends Real<T> {}\n'
        'class Bad<T> extends base<T>() {}\n'
        'class BadBoth<T, U> extends base<T, U>() {}\n'
        'type Outer = string;\n'
        'class ValidOuter<T> extends base<Outer>() {}\n'
        'class ValidConcrete<T> extends base<string>() {}\n'
    ),
    "array_spread_before_overload_rest": (
        'export {};\n'
        'declare const nums: number[];\n'
        'declare const tuple: [number, number];\n'
        'declare const bad: {\n'
        '    (a: number, b: number, c: number): void;\n'
        '    (a: readonly number[]): void;\n'
        '    (a: number, b: number, ...rest: number[]): void;\n'
        '};\n'
        'bad(1, ...nums, 1, ...nums);\n'
        'bad(1, ...nums);\n'
        'bad(1, ...tuple);\n'
        'bad(1, 1, ...nums);\n'
        'declare const good: {\n'
        '    (a: number, b: number, c: number): void;\n'
        '    (a: number, ...rest: number[]): void;\n'
        '};\n'
        'good(1, ...nums, 1, ...nums);\n'
        'declare const mixed: {\n'
        '    (a: number, ...rest: number[]): void;\n'
        '    (a: number, b: number, ...rest: number[]): void;\n'
        '};\n'
        'mixed(1, ...nums);\n'
        'declare const opt: {\n'
        '    (a: number, b: number, c: number): void;\n'
        '    (a: number, b?: number, ...rest: number[]): void;\n'
        '};\n'
        'opt(1, ...nums);\n'
    ),
    "explicit_arguments_on_function_interface": (
        'export {};\n'
        'interface SubFunc extends Function { prop: number; method(): void; }\n'
        'declare var invoke: SubFunc;\n'
        'invoke(1);\n'
        'invoke<number>(1);\n'
        'invoke<string>();\n'
        'interface GenericCall extends Function { <T>(x: T): T }\n'
        'declare const generic: GenericCall;\n'
        'generic<number>(1);\n'
        'interface Merged extends Function { label: string }\n'
        'interface Merged { <T>(x: T): T }\n'
        'declare const merged: Merged;\n'
        'merged<string>("");\n'
        'namespace Local {\n'
        '    interface Function { <T>(x: T): T }\n'
        '    interface Child extends Function { label: string }\n'
        '    declare const child: Child;\n'
        '    child<number>(1);\n'
        '}\n'
    ),
    "missing_builtin_function_members": (
        'export {};\n'
        'class Empty implements Function {}\n'
        'class Partial implements Function {\n'
        '    prototype: any;\n'
        '    length = 1;\n'
        '    arguments: any;\n'
        '    caller = () => {};\n'
        '    static bind() {}\n'
        '}\n'
        'namespace Local {\n'
        '    interface Function { property: string }\n'
        '    class Control implements Function { property = ""; }\n'
        '}\n'
        'class HasSymbol implements Function {\n'
        '    apply: any; call: any; bind: any; prototype: any; length = 1; arguments: any; caller: any; name = "";\n'
        '    [Symbol.hasInstance](v: unknown) { return false; }\n'
        '}\n'
    ),
    "explicit_arguments_on_function_subclass": (
        'export {};\n'
        'class Extended extends Function {}\n'
        'declare const fn: Extended;\n'
        'fn(123);\n'
        'fn<number>(123);\n'
        'interface Merged extends Function { <T>(x: T): T }\n'
        'class Merged extends Function {}\n'
        'declare const merged: Merged;\n'
        'merged<number>(123);\n'
        'function shadow<Extended extends <T>(x: T) => T>(f: Extended) {\n'
        '    f<number>(1);\n'
        '}\n'
    ),
    "explicit_arguments_on_global_function": (
        'export {};\n'
        'declare var invoke: Function;\n'
        'invoke<string>();\n'
        'invoke(1, "x");\n'
        'function caller(f: Function) {\n'
        '    f<number>();\n'
        '    f(1);\n'
        '}\n'
        'function shadow<Function extends <T>(x: T) => T>(f: Function) {\n'
        '    f<number>(1);\n'
        '}\n'
        'declare const unknown: unknown;\n'
        'unknown<string>();\n'
    ),
    "nongeneric_call_signature_on_generic_interface": (
        'interface Invoke<T> { label: string; (value: T): T; }\n'
        'declare var invoke: Invoke<number>;\n'
        'invoke<string>(1);\n'
        'invoke(1);\n'
        'declare const invokeAgain: Invoke<string>;\n'
        'invokeAgain<number>("");\n'
        'interface Generic<T> { <U>(value: U): U; }\n'
        'declare const generic: Generic<number>;\n'
        'generic<string>("");\n'
        'interface Overloaded<T> { (value: T): T; <U>(value: U): U; }\n'
        'declare const overloaded: Overloaded<number>;\n'
        'overloaded<string>("");\n'
        'interface Joined<T> { (value: T): T; }\n'
        'interface Joined<T> { <U>(value: U): U; }\n'
        'declare const joined: Joined<number>;\n'
        'joined<string>("");\n'
        'interface Parent { <U>(value: U): U; }\n'
        'interface Child<T> extends Parent { (value: T): T; }\n'
        'declare const child: Child<number>;\n'
        'child<string>("");\n'
        'interface Hybrid<T> { new <U>(value: U): object; (value: T): T; }\n'
        'declare const hybrid: Hybrid<number>;\n'
        'new hybrid<string>("");\n'
        'function shadow(invoke: <T>(x: T) => T) { invoke<string>(""); }\n'
    ),
    "non_generic_and_ambient_call_type_arity": (
        'var inferred = (x: number) => { return null; };\n'
        'inferred<string>(1);\n'
        'inferred = <T>(x: number) => { return null; };\n'
        'inferred<string>(1);\n'
        'let second = (x: number) => x;\n'
        'second<string>(1);\n'
        'let typed: <T>(x: T) => T = (x) => x;\n'
        'typed<number>(1);\n'
        'function shadow(inferred: <T>(x: T) => T) { inferred<number>(1); }\n'
        'declare var ambient;\n'
        'ambient<number>();\n'
        'declare var dynamic: any;\n'
        'dynamic<number>();\n'
    ),
    "explicit_interface_method_type_arity": (
        'interface GenericMethod { unrelated: string; f<T, U>(x: T, y: U): void; }\n'
        'declare var g: GenericMethod;\n'
        'g.f<number>(1, "");\n'
        'g.f<number, string, boolean>(1, "");\n'
        'g.f<number, string>(1, "");\n'
        'interface Container<T, U> { f(x: T, y: U): void; optional<K = number>(k: K): void; }\n'
        'declare const c: Container<number, string>;\n'
        'c.f<number>(1, "");\n'
        'c.f<number, string>(1, "");\n'
        'c.optional<number, string>(1);\n'
        'c.optional<number>(1);\n'
        'interface Overloads {\n'
        '  call<T>(x: T): void;\n'
        '  other: boolean;\n'
        '  call<T, U>(x: T, y: U): void;\n'
        '}\n'
        'declare var o: Overloads;\n'
        'o.call<number, string>(1, "");\n'
        'interface Merged { call<T>(x: T): void; }\n'
        'interface Merged { call<T, U>(x: T, y: U): void; }\n'
        'declare var m: Merged;\n'
        'm.call<number, string>(1, "");\n'
        'interface Base { f<T, U>(x: T, y: U): void; }\n'
        'interface Derived extends Base { f<T>(x: T): void; }\n'
        'declare var d: Derived;\n'
        'd.f<number>(1);\n'
    ),
    "explicit_constructed_method_type_arity": (
        'class Concrete {\n'
        '  method<T, U>(x: T, y: U): void {}\n'
        '  optional<T, U = number>(x: T, y: U): void {}\n'
        '  plain(x: number): void {}\n'
        '  overloaded<T>(x: T): void;\n'
        '  overloaded<T, U>(x: T, y: U): void;\n'
        '  overloaded(x: unknown, y?: unknown): void {}\n'
        '}\n'
        '(new Concrete()).method<number>(1, "");\n'
        '(new Concrete()).method<number, string, boolean>(1, "");\n'
        '(new Concrete()).method<number, string>(1, "");\n'
        '(new Concrete()).optional<string>("", 2);\n'
        '(new Concrete()).optional<string, number, boolean>("", 2);\n'
        '(new Concrete()).plain<number>(1);\n'
        '(new Concrete()).overloaded<number, string>(1, "");\n'
        'class Generic<T, U> { method(x: T, y: U): void {} }\n'
        '(new Generic()).method<number>(1, "");\n'
    ),
    "single_generic_object_call_arity": (
        'declare var f: { <T, U>(x: T, y: U): T; };\n'
        'f<number>(1, "");\n'
        'f<number, string, boolean>(1, "");\n'
        'f<number, string>(1, "");\n'
        'declare const g: { <T, U = number>(x: T, y: U): T; label: string };\n'
        'g<string>("", 2);\n'
        'g<string, number, boolean>("", 2);\n'
        'declare const both: { <T>(x: T): T; <T, U>(x: T, y: U): T };\n'
        'both<number, string>(1, "");\n'
    ),
    "mutable_module_generic_call_arity": (
        'var g = <T>() => {};\n'
        'g<number, number>();\n'
        'g<number>();\n'
        'g = <A, B>() => {};\n'
        'g<number, number>();\n'
        'let h = <T = string>() => {};\n'
        'h<number, number>();\n'
        'h<string>();\n'
        'h = () => {};\n'
        'h<number, number>();\n'
        'let exact: <T, U>() => void = <T>() => {};\n'
        'exact<number>();\n'
        'function body() { const g = <T, U>() => {}; g<number, number>(); }\n'
        'function captured() { g<number, number>(); }\n'
    ),
    "new_call_only_type_arity": (
        'declare function Make(): void;\n'
        'declare function Make<T>(value: T): void;\n'
        'declare function Make<T, U>(value: T): void;\n'
        'new Make<number, string, boolean>(0);\n'
        'new Make<number, string>(0);\n'
        'declare const callable: { (): void };\n'
        'new callable<number>();\n'
        'declare const actual: { new <T>(): T; (): void };\n'
        'new actual<number>();\n'
    ),
    "reserved_global_script_namespace": (
        'namespace globalThis { export const value = 0; }\n'
        'namespace Outer { export namespace globalThis { export const value = 0; } }\n'
    ),
    "reserved_global_script_undefined": 'var undefined = void 0;\n',
    "reserved_global_module_shadows": (
        'export {};\nconst globalThis = 0;\nconst undefined = 0;\n'
        'declare global { interface globalThis {} }\n'
    ),
    "debugger_statement": "debugger;\nfunction pause(flag: boolean) { if (flag) debugger; }\n",
    "declare_as_value": "function declare(x: number) { return x; }\nconst n = declare(1);\ndeclare(2);\n",
    "import_duplicate_identifier": 'import { x, y as x } from "./absent";\n',
    "import_duplicate_namespace": 'import * as C from "./absent";\nimport * as C from "./absent";\n',
    "import_reserved_binding": 'import { default, class as name, x as const } from "./absent";\n',
    "import_keyword_alias": 'import { default as name, class as cls } from "./absent";\n',
    "merge_enum_bindings":
        'enum Status { Ok = 2 }\nconst before = 1;\nenum Status { Later = Ok + 1 }\n'
        'const val: Status = Status.Later;\n',
    "merge_enum_implicit": 'enum E { A }\nenum E { B = 2 }\nenum E { C }\n',
    "merge_enum_duplicate": 'enum E { A }\nenum E { A }\n',
    "merge_enum_conflicts": 'const enum E { A }\nenum E { B }\nenum F { X }\ninterface F {}\n',
    "merge_enum_variable": 'enum E { A }\nvar E = 1;\n',
    "merge_class_function": 'class C {}\nfunction C() {}\n',
    "merge_ambient_class_function": 'declare class C {}\nfunction C() { return 1; }\n',
    "merge_duplicate_function": 'function f() {}\nfunction f() {}\n',
    "merge_exported_function": 'export function f() {}\nexport function f() {}\n',
    "merge_function_ambient": 'declare function f(): void;\nfunction f() {}\n',
    "merge_duplicate_class": 'class X {}\nclass X {}\n',
    "merge_value_class": 'let X = 1;\nclass X {}\n',
    "generic_field_primitive": 'class C<T extends Date> { value: T = null; other: T = 1; }\n',
    "generic_field_standard": 'class C<T extends Date> { value: T = new Date(); }\n',
    "generic_assignment_constraint":
        'function f<T extends string>(x: T, b: string) { const i: T = 1; const k: T = "x";\n'
        '  const n: T = null; const p: T = b; const q: T = x; }\n',
    "generic_assignment_local":
        'function f<T>(a: T, b: T) { let x: T = true; x = 1; a = "x"; a = b; return x; }\n',
    "generic_assignment_return": 'function f<T extends number>(x: T = 1): T { return 1; }\n',
    "generic_assignment_object": 'class C<T extends object> { x: T = {}; y: T = null; z: T = undefined; }\n',
    "generic_assignment_valid": 'function f<T extends string>(a: T): T { const copy: T = a; return copy; }\n',
    "generic_assignment_distinct": 'function f<T,U>(x:T, y:U):T { x=y; const a:U=x; return y; }\n',
    "generic_assignment_ancestry": 'function f<T extends string,U extends T,V extends U>(x:T,y:U,z:V) { x=z; y=z; z=x; }\n',
    "generic_assignment_peers": 'function f<T extends Date,U extends Date>(x:T,y:U) { x=y; y=x; }\n',
    "generic_assignment_union_bound": 'function f<T extends number|string>(x:T) { const a:Object=x; const b:{}=x; }\n',
    "generic_assignment_primitives": 'function f<T,U extends number>(x:T,y:U) { const a:object=x; const b:string=y; const c:number=y; }\n',
    "object_type_required": (
        'declare function take(o:object):void;\n'
        'take(42); take(false); take("x"); take({}); take([]);\n'
        'const v:{value:object}={value:"no"}; const arr:object[]=[{},1];\n'
        'let o:object = "s"; o=2; const boxed:Object=2;\n'
    ),
    "in_operator_generic_object": (
        'function f<T,U extends object,V extends string>(x:T,y:U,z:V,a:unknown){\n'
        '  "k" in x; "k" in y; "k" in z; "k" in a;\n'
        '}\n'
    ),
    "grammar_empty_getters":
        'class View { get text() {} }\n'
        'const obj = { get key() {} };\n',
    "grammar_ambient_accessor_body": 'declare class C { get count(): number { return 1; } }\n',
    "grammar_object_modifier": 'const thing = { public get value() {} };\n',
    "grammar_rest_order": 'function f(...values: number[], last: number) {}\n',
    "grammar_ambient_initializer": 'declare class C { foo(a = 1): void; }\n',
    "grammar_module_modifiers": 'public interface I {}\nprotected class D {}\nstatic const x = 1;\n',
    "grammar_class_modifiers": 'class C { export run() {} declare constructor() {} static public f() {} }\n',
    "grammar_modifier_as_key": 'class C { export = 2; static() {} declare() {} }\n',
    "grammar_keyword_field": 'class C { var\n public = 1; }\n',
    "implicit_any_private_ambient_signatures": (
        "declare class Library {\n"
        "  private constructor(x); private run({x}, ...rest); #hidden(arg);\n"
        "  private static check(arg: Missing): void; protected hook(x); public go(y);\n"
        "}\n"
        "class Implementation { private f(x); private f(x: any) {} private g(y) {} }\n"
    ),
    "implicit_any_class_fields":
        'class C { missing; optional?; static shared; assigned; conditional;\n'
        '  constructor(ok: boolean) { this.assigned = 1; if (ok) this.conditional = "done"; }\n'
        '}\ndeclare class D { ambient; private erased; protected visible; }\n',
    "grammar_repeated_static": 'class C { static static f() {} }\n',
    "grammar_constructor_annotation": 'class C { constructor(): number {} }\n',
    "grammar_rest_trailing_comma":
        'function f(...values: number[],) {}\n'
        'declare function allowed(...values: number[],): void;\n',
    "grammar_computed_enum": 'enum E { [key] = 1 }\n',
    "grammar_suppressed": '// @ts-expect-error\nclass C { get foo() {} }\n',
    "syntax_unterminated_regex": "foo(/unfinished);\n",
    "syntax_unterminated_template": 'const message = `first\n${1} more',
    "syntax_unterminated_tagged_template": 'tag`escaped\\`',
    "syntax_unterminated_template_type": 'type Key = `prefix-${string}',
    "syntax_unterminated_strings": 'let s = "one\nlet t = "two',
    "syntax_unterminated_comment": 'const x = 1; /* unfinished\n',
    "syntax_number_exponent": 'const n = 1e+;\n',
    "syntax_missing_member_eof": 'const value = window.  \n',
    "expression_recovery_unary_eof": "const value = 2 % !!!\r\n",
    "expression_recovery_template_open": "tag`value=${1} left=${",
    "expression_recovery_template_empty": "tag`value=${ } left=${  ",
    "expression_recovery_template_operand": "const text = `value=${1 + // end\n",
    "expression_recovery_conflict": "const value = 1 +\n<<<<<<< HEAD",
    "expression_recovery_assignment_eof": "[a, b] = // missing input\n",
    "expression_recovery_invalid_assignment": (
        "let a: any, b: any;\n"
        "'key' in a = b;\n"
        "a + b *= 1;\n"
        "!a = 1; a as any = b;\n"
        "a + b\n= 2;\n"
    ),
    "expression_recovery_parenthesized_assignment": (
        "let x: number = 0;\n"
        "(x as any) = false;\n"
        "(x + 1) = 2;\n"
    ),
    "syntax_missing_query_member": 'let x: typeof A.;\n',
    "syntax_missing_rest_name": 'function f(...  ) {}\n',
    "syntax_missing_arrow_rest_name": 'const f = (...) => true;\n',
    "syntax_missing_shift_operand": '1 >>/**/= 2;\n',
    "syntax_keyword_declarations": 'asynd function run() {}\nclasd Point {}\nconsd next = 1;\n',
    "syntax_keyword_compound": 'declareconst value;\ninterfaceLongName {}\n',
    "syntax_keyword_modifiers": 'declare constd a: 1;\ndeclared constd b: 2;\n',
    "syntax_keyword_function": 'function function() {}\n',
    "syntax_keyword_interface": 'interface {}\ninterface void {}\n',
    "syntax_keyword_imports": 'import x = 1;\nimport y = "bad";\nimport z = null;\n',
    "syntax_keyword_qualified": 'import Name = Lib.default;\n',
    "syntax_keyword_expression": 'interface {}\ninterface & {};\ninterface void {}\n',
    "syntax_keyword_return": 'function f() { retrun 1; }\n',
    "syntax_keyword_generic": 'interface Service { request(): Promise<',
    "syntax_keyword_generic_nested": 'type T = Outer<Inner<string>',
    "syntax_keyword_generic_comma": 'type T = Map<string,\n',
    "syntax_binary_token": '\ufffd\x04\x04\ufffd',
    "syntax_binary_after_invalid": '// input\nword@\x04\ufffd\x04',
    "syntax_binary_initializer": 'let x = \ufffdrest;',
    "syntax_binary_literal": 'const value = "\ufffd"; // \ufffd\nconst text = `\ufffd`;\n',
    "syntax_binary_comments": 'let x: number = 1;   // keep\r\nconst y = 2, z = 3; // last',
    "syntax_recovery_predicate": 'if (<value is string>(value === undefined)) { work(); }\n'
                                 'if ((value === undefined) as value is string) {}\n',
    "syntax_recovery_assertion": 'const first = <value is T>(expr); const other = <A B>expr;\n',
    "syntax_recovery_block": 'a < b {\n  name static try',
    "syntax_recovery_try": 'function f() { try action(); }\n',
    "syntax_member_variable": 'class C { public const var export field = 1; var constructor() {} }\n',
    "syntax_member_arrow": 'var first(x: number) { return x; }\nclass C { let next() { } }\n',
    "syntax_member_receiver": 'class C { constructor() { public this.value = 1; } }\n'
                              'class D { constructor() { private this["key"] = 2; } }\n',
    "syntax_declaration_for_header": 'for (let x: T) { use(x); }\n',
    "syntax_declaration_for_empty": 'for (var index = 0) {}\n',
    "syntax_declaration_parens": 'var(first); label: var(--second);\n',
    "syntax_declaration_call": 'function run() { f(value: var(--a-${n}-b)`, `name: var(--c-${x}-d)`; }\n',
    "syntax_declaration_template": 'function run() { f(value: var(--a-${n}-b)`, `name: var size`; }\n',
    "syntax_operand_sequence": '(one, ); (, two); (three,,four); (,);\n',
    "syntax_operand_delimiters": 'var first = value + ; var second = +; let third = ;\n'
                                  'if (one + ) use(); const list = [two + , three + ];\n',
    "syntax_operand_arguments": 'fn(, a); fn(a,,b); fn(a,); fn(,,);\n',
    "syntax_lists_invalid_argument_eof": 'fn(value, \\',
    "syntax_lists_missing_argument_commas": 'f(first second() {}); g(a b c);\n',
    "syntax_lists_generator_commas": 'const c = { get\n *x() {} }; const d = { set\n *y() {} };\n',
    "syntax_lists_optional_type_arguments": 'fn?.<number>; obj.f?.<string>; f?.<number>(1);\n',
    "syntax_lists_type_assertion_boundary": 'const a = f<number><number>; const b = f?.<string>;\n',
    "syntax_lists_statement_boundary": 'function f() { g(a, b\nreturn; }\n',
    "syntax_group_missing_arrow": 'const { value } = (input: any).value; const count = (x?: string)?.length;\n',
    "syntax_group_unclosed_arrow": '(arg: number, x: string => { }',
    "syntax_group_binary_after_block": 'f = (() => {} || g); const z = (() => {} + 1);\n',
    "syntax_group_array_statement": 'let x = [1, 2; 3, 4];\n',
    "syntax_group_valid": 'const f = (arg: number) => arg + 1; const value = (f(1) || 2);\n',
    "syntax_operand_type_arguments": 'fn<A,,B>(); fn<,B>(); tag<T,,U> ``;\n',
    "syntax_operand_unmatched": 'x = a >> ); const y = b + );\n',
    "syntax_operand_await_decorator": 'class C { @await ["key"]() {} } export {};\n',
    "syntax_operand_statement": 'if (a) ¬ * bar; if (b) *x;\n',
    "syntax_missing_relational_operand": '1 >\n> 2;\n',
    "syntax_invalid_unicode_name": r'var \u0031x = 0;',
    "syntax_invalid_unicode_suffix": r'var x\u003',
    "syntax_radix_digits": 'const b = 0b2, o = 0o9, x = 0x;\n',
    "syntax_missing_tuple_type": 'let v: [number,,];\n',
    "syntax_missing_arrow_type": 'const f = (a: ) => {};\n',
    "syntax_class_statements": 'class Foo { var a = 1; }\nclass Bar { function f() {} }\n',
    "syntax_recover_missing_commas": "const points = [1 2 3];\nconst other = { a: 1 b: 2 };\n",
    "syntax_recover_closing_braces": "function f() {} }\nclass C {} }\n",
    "syntax_optional_shorthand": "const x = 1, y = 2; const obj = { x?, y? };\n",
    "syntax_missing_property_value": 'const obj = { "key" };\n',
    "syntax_missing_argument": "function f() { call(1,\n return; }\n",
    "syntax_missing_array_comma": "const points = [1, 2\n  3];\n",
    "syntax_missing_object_comma": "const item = { a: 1 b: 2 };\n",
    "syntax_object_recover_keyword": "const obj = { key: 1\nreturn;",
    "syntax_object_recover_keyword_value": "const obj = { key:\nthrow;",
    "syntax_object_recover_keyword_comma": "const obj = { key,\ncontinue;",
    "syntax_object_recover_keyword_closed": "const obj = { key: 1, return; };\n",
    "syntax_object_recover_keyword_valid": "const obj = { return: true, throw: null, if: () => false };\n",
    "syntax_missing_argument_close": "function f() { call(; }\n",
    "syntax_missing_default_expression": "function f(value: number = ) {}\n",
    "syntax_missing_import_attributes": 'import * as f from "./mod" with {',
    "syntax_empty_declarations": "var ;\n",
    "syntax_async_modifier": "async class Bad {}\n",
    "syntax_await_expression": "async function f() { const item = { [await]: 0 }; }\n",
    "syntax_invalid_character": "function f() { ¬ return; }\n",
    "conditional_infer_extends_precedence":
        'type Constrained<T> = T extends infer U extends number ? U : never;\n'
        'type Nested<T> = T extends (infer U extends number ? 1 : 0) ? 2 : 3;\n'
        'type Parenthesized<T> = T extends (infer U extends number) ? U : never;\n'
        'const marker = 1;\n',
    "indexed_record_array_context":
        'interface Editor { id: "x" | "y"; label: string }\n'
        'const names: Partial<Record<Editor["id"], ReadonlyArray<string>>> = { x: ["hey"] };\n'
        'function run(editor: Editor) {\n'
        '    const choices = names[editor.id] ?? [editor.label];\n'
        '    return choices.some(x => { const wrong: number = x; return true; });\n'
        '}\n',
    "nullable_conditional_array_members":
        'interface Settings { values: string[] }\n'
        'declare function read(): Settings;\n'
        'function run(flag: boolean) {\n'
        '    const first = flag ? null : read();\n'
        '    const last = flag ? read() : undefined;\n'
        '    first?.values.map(s => { const wrong: number = s; });\n'
        '    last?.values.map(s => { const wrong: number = s; });\n'
        '}\n',
    "found_and_flat_mapped_array_members":
        'interface Row { items: string[] }\n'
        'declare const rows: readonly Row[];\n'
        'rows.find(row => true)?.items.map(x => { const wrong: number = x; });\n'
        'rows.at(0)?.items.map(x => { const wrong: number = x; });\n'
        'rows.flatMap(row => row.items).map(x => { const wrong: number = x; });\n',
    "common_union_string_property":
        'type Data = { tag: "a"; text: string } | { tag: "b"; text: string };\n'
        'function run(data: Data) {\n'
        '    data.text.split(",").map(x => { const wrong: number = x; });\n'
        '}\n',
    "string_concatenation_array_callbacks":
        'declare const input: any;\n'
        'declare const opaque: unknown;\n'
        'function read(text: string) {\n'
        '    const combined = input + text;\n'
        '    const rows = combined.split(",");\n'
        '    rows.map(row => { const wrong: number = row; });\n'
        '    (text + input).split(",").map(value => { const wrong: number = value; });\n'
        '}\n'
        'const numeric: number = opaque + "suffix";\n'
        '(opaque + "text").split(" ").forEach(word => { const wrong: boolean = word; });\n',
    "implicit_any_type_signatures":
        'interface Keys {\n'
        '    field;\n'
        '    "parse"<T>();\n'
        '    1?();\n'
        '    ();\n'
        '    new();\n'
        '}\n'
        'type Visit = (first, optional?, ...more) => void;\n'
        'type Maker = new (item) => object;\n'
        'interface Visitor { call(input); test(value): boolean; }\n'
        'type Options = { first\n'
        '    second };\n'
        'declare function lookup(key: string);\n'
        'function run();\n'
        'function run() {}\n'
        'declare namespace MathUtils { function compute(); }\n',
    "optional_class_method_signature":
        'class Model {\n'
        '    label?(): string;\n'
        '    score?(value: number) { return value; }\n'
        '}\n',
    "sequence_expression_emit":
        'let value = 0;\n'
        'function step(input: number): number { value += input; return value; }\n'
        'function compute() {\n'
        '    step(1), step(2);\n'
        '    if (step(3), value > 0) step(4);\n'
        '    const entries = [value];\n'
        '    return step(5), entries[step(0), 0];\n'
        '}\n'
        '(0, Math.abs)(-1);\n',
    "sequence_unused_operand":
        'const value = 1;\n'
        '(value + 1), Math.abs(-1);\n'
        '(0, eval)("1");\n',
    "array_context_union_record_and_constructors":
        'export function read(input: { entries: number[] } | { entries: readonly string[] } | undefined,\n'
        '    key: "a" | "b", store: Partial<Record<"a" | "b", ReadonlyArray<{ score: number }>>>) {\n'
        '    input?.entries.map((entry) => { const wrong: boolean = entry; return entry; });\n'
        '    (store[key] ?? []).map((entry) => { const wrong: string = entry.score; return entry.score; });\n'
        '    Array<number>(3).map((value) => { const wrong: string = value; return value; });\n'
        '    new Array<{ name: string }>().map((value) => { const wrong: boolean = value.name; return value.name; });\n'
        '    Array.of<number>(1, 2).map((value) => value);\n'
        '}\n',
    "runtime_namespace_emit":
        'export namespace Config {\n'
        '    const hidden = 2;\n'
        '    export const Config = hidden, count = Config + 1;\n'
        '    export function read(Config: number) { return { Config, count }; }\n'
        '    export class Item { size = count; }\n'
        '    export enum Mode { Enabled }\n'
        '}\n'
        'export namespace Config.Extras {\n'
        '    export const { value, fallback = value, ...rest } = { value: 3, fallback: undefined, other: true };\n'
        '    export const [head,, tail = head, ...remaining] = [1, 2, undefined, 4];\n'
        '    export namespace Nested { export const { x, y } = { x: 1, y: 2 } }\n'
        '}\n'
        'export namespace Config {\n'
        '    export const again = read(count);\n'
        '}\n'
        'export namespace TypesOnly { export type Unit = string; }\n',
    "duplicate_type_alias_recovery":
        'export {};\n'
        'type Datum = number;\n'
        'const unrelated: string = 12;\n'
        'type Datum = string;\n'
        'type Datum = boolean;\n'
        'const selected: Datum = "second";\n'
        'type Container = number;\n'
        'interface Container {}\n'
        'interface Group {}\n'
        'type Group = number;\n'
        'type Earlier = number;\n'
        'class Earlier {}\n'
        'const target: Earlier = "earlier";\n'
        'interface WithClass {}\n'
        'class WithClass {}\n'
        'type WithClass = number;\n'
        'interface Several {}\n'
        'interface Several {}\n'
        'type Several = string;\n',
    "unicode_identifiers":
        'interface Dictionary { é: string; }\n'
        'type Find = (τ?: Dictionary) => string;\n'
        'const cherche: Find = (τ) => τ ? τ.é : "";\n'
        'const 𐐀 = cherche({ é: "text" });\n'
        'const e\u0301 = 𐐀;\n'
        'const a\u200cb\u200dc = e\u0301;\n'
        'const wrong: number = a\u200cb\u200dc;\n',
    "interface_getter_and_method_named_get":
        'interface Sensor { get value(): number; get(): string; }\n'
        'declare const sensor: Sensor;\n'
        'const wrong: string = sensor.value;\n'
        'const call: number = sensor.get();\n',
    "accessor_flow_ambient_body":
        'declare class Box { get x() { return 1; } set x(v) {} static get y() { return true; } }\n'
        'declare class Signatures { get value(); set other(v); }\n',
    "accessor_flow_setter_annotation":
        'class Box { set value(v: number): number {} set other(v: number): string { return 1; } }\n',
    "accessor_flow_paired_getter":
        'class Box { get value() { if (Math.random()) return 1; } set value(v: number) {} }\n'
        'class Optional { set value(v: number | undefined) {} get value() { if (Math.random()) return 1; } }\n',
    "accessor_flow_ambient_method":
        'declare class Box { size(): number {} label(): string { return 1; } }\n',
    "intersection_write_field_setter":
        'declare class Field { value: number; }\n'
        'declare class Box { get value(): string; set value(v: string | 42); }\n'
        'declare const item: Field & Box;\n'
        'item.value = 42; item.value = 5; item["value"] = "str";\n',
    "intersection_write_three_setters":
        'declare class A { get value(): string; set value(v: string | number); }\n'
        'declare class B { get value(): "yes"; set value(v: "yes" | number); }\n'
        'declare class C { get value(): "yes"; set value(v: boolean | "yes"); }\n'
        'declare const pair: A & B; declare const triple: A & B & C;\n'
        'pair.value = 1; pair.value = "no"; triple.value = 1; triple["value"] = "yes";\n',
    "intersection_write_signatures":
        'interface A { get value(): string; set value(x: string | number); }\n'
        'interface B { get value(): string; set value(x: string | boolean); }\n'
        'declare const obj: A & B;\n'
        'obj.value = "ok"; obj.value = 42; obj["value"] = true;\n',
    "interface_setters":
        'interface Sensor {\n'
        '    set value(input: number);\n'
        '    get value(): string;\n'
        '    get active(): boolean;\n'
        '    set active(input: string);\n'
        '    set count(input: number);\n'
        '    set(): string;\n'
        '}\n'
        'declare const sensor: Sensor;\n'
        'sensor.value = 42;\n'
        'sensor.value = "wrong";\n'
        'sensor.active = "yes";\n'
        'sensor.active = false;\n'
        'sensor.count = 1;\n'
        'sensor.count = "wrong";\n'
        'const a: number = sensor.value;\n'
        'const b: number = sensor.active;\n'
        'const c: string = sensor.count;\n'
        'const d: number = sensor.set();\n',
    "inherited_interface_property_diagnostics":
        'import type { MissingBase } from "missing-base";\n'
        'interface Empty {}\n'
        'interface Base extends MissingBase { inherited: number }\n'
        'interface Other { extra: string }\n'
        'interface Derived extends Empty, Base, Other { own: boolean }\n'
        'interface Indexed { [name: string]: unknown }\n'
        'interface WithIndex extends Derived, Indexed {}\n'
        'function test(value: Derived, empty: Empty, indexed: WithIndex) {\n'
        '    value.inherited; value.extra; value.own;\n'
        '    value.missing; empty.absent; indexed.custom;\n'
        '}\n',
    "contextual_record_values":
        'const words: Record<string, string> = { label: 1 };\n'
        'type Fixed = Record<"first" | "second", number>;\n'
        'const fixed: Fixed = { first: 1, second: "wrong" };\n'
        'const callbacks: Record<string, (value: number) => number> = {\n'
        '    load: value => { const wrong: string = value; return value; },\n'
        '};\n'
        'function use(options: Record<number, boolean>) {}\n'
        'use({ 1: "wrong", "-2": true });\n',
    "contextual_object_property_assignments":
        'interface Options { label: string; count?: number; }\n'
        'function make(input: string | undefined): Options {\n'
        '    return { label: input, count: "wrong" };\n'
        '}\n'
        'const local: Options = { label: 1 };\n'
        'const valid: Options = { label: "ok", count: undefined };\n'
        'function use(options: Options) {}\n'
        'use({ label: 2 });\n',
    "promise_chain_return_types":
        'export async function run() {\n'
        '    const chain = Promise.resolve(1).then(value => value).then(() => "text");\n'
        '    const wrong: number = await chain;\n'
        '    chain.then(value => { const wrong: number = value; return value; });\n'
        '    const union: number = await Promise.resolve(1).catch(() => "failed");\n'
        '    const explicit: string = await Promise.resolve(1).then<boolean>(() => true);\n'
        '    const recovered: number = await Promise.resolve(1).then(() => 1, () => "failed");\n'
        '    const valid: number = await Promise.resolve(1).then();\n'
        '    const absentHandler: number = await Promise.resolve(1).then<string>();\n'
        '}\n',
    "await_local_promise_types":
        'function local(): Promise<number> { return Promise.resolve(1); }\n'
        'export async function run(load: () => Promise<string>, pending: Promise<boolean>) {\n'
        '    const first: string = await local();\n'
        '    const second: number = await load();\n'
        '    const third: string = await pending;\n'
        '    const fourth: number = await Promise.resolve("word");\n'
        '    const valid: number = await local();\n'
        '}\n',
    "array_guard_callback_context":
        'export function collect(input: unknown) {\n'
        '    const rows = Array.isArray(input) ? input : [input];\n'
        '    const reversed = !Array.isArray(input) ? [] : input;\n'
        '    rows.flatMap(row => [row]).find((row, index) => {\n'
        '        const wrong: string = index;\n'
        '        return row && wrong;\n'
        '    });\n'
        '    return reversed.map(value => value);\n'
        '}\n',
    "array_guard_flow_callback_context":
        'export function guarded(input: unknown) {\n'
        '    if (!Array.isArray(input)) return [];\n'
        '    return input.filter((value, index) => { const wrong: string = index; return value; });\n'
        '}\n'
        'export function conditional(input: unknown) {\n'
        '    return Array.isArray(input) ? input.map(value => value) : [];\n'
        '}\n'
        'export function reassigned(input: any, flag: boolean) {\n'
        '    if (Array.isArray(input)) {\n'
        '        if (flag) input = {};\n'
        '        return input.map(value => value);\n'
        '    }\n'
        '}\n'
        'export function shadowed(input: any, Array: { isArray(value: any): boolean }) {\n'
        '    return Array.isArray(input) && input.map(value => value);\n'
        '}\n',
    "array_guard_module_property_paths":
        'declare const input: {items?: unknown} | undefined;\n'
        'declare const other: {items: any};\n'
        'const rows = Array.isArray(input?.items) ? input["items"] : [];\n'
        'const wrongRoot = Array.isArray(input?.items) ? other.items : [];\n'
        'rows.map((row, i) => { const wrong: string = i; return row; });\n'
        'wrongRoot.map(row => row);\n',
    "array_guard_member_callback_context":
        'export function visit(obj: {root: {rows: any, flag: boolean}}, test: boolean) {\n'
        '    if (Array.isArray(obj.root.rows)) {\n'
        '        obj.root.flag = true;\n'
        '        obj.root["rows"].map((row, index) => { const wrong: string = index; return row.name; });\n'
        '        const capture = () => obj.root.rows.map(row => row);\n'
        '        if (test) obj.root.rows = {};\n'
        '        obj.root.rows.map(row => row);\n'
        '    }\n'
        '}\n'
        'export function union(obj: {rows: number[] | string}) {\n'
        '    return Array.isArray(obj.rows) && obj.rows.map(n => { const wrong: string = n; return n; });\n'
        '}\n'
        'export function ternary(obj: {rows: any}) {\n'
        '    const values = Array.isArray(obj.rows) ? obj.rows : [];\n'
        '    return values.map((v, i) => { const wrong: string = i; return v; });\n'
        '}\n'
        'export function branches(obj: {rows: any, other: any}, flag: boolean) {\n'
        '    if (flag) { if (!Array.isArray(obj.rows)) return; }\n'
        '    else if (!Array.isArray(obj["rows"])) return;\n'
        '    obj.rows.map((v, i) => { const bad: string = i; return v; });\n'
        '    obj.other.map(v => v);\n'
        '    const deferred = () => {\n'
        '        if (Array.isArray(obj.other)) return obj.other.map((v, i) => { const bad: string = i; return v; });\n'
        '    };\n'
        '    (() => obj.rows.map((v, i) => { const wrong: string = i; return v; }))();\n'
        '    obj.rows = {};\n'
        '    return obj.rows.map(v => v);\n'
        '}\n'
        'export function different(obj: {rows: any}, other: {rows: any}) {\n'
        '   if (Array.isArray(obj.rows)) return other.rows.map(v => v);\n'
        '}\n'
        'export function shadowed(obj: {rows: any}, Array: {isArray(x: any): boolean}) {\n'
        '   if (Array.isArray(obj.rows)) return obj.rows.map(v => v);\n'
        '}\n'
        'export function readonlyUnion(obj: {rows: readonly number[] | string[]}) {\n'
        '    if (Array.isArray(obj.rows)) obj.rows.map(v => { const wrong: number = v; });\n'
        '}\n'
        'export function mutation(obj: {rows?: any}, flag: boolean) {\n'
        '    if (!Array.isArray(obj.rows)) return;\n'
        '    while (flag) { obj.rows.map(v => v); delete obj.rows; }\n'
        '    obj.rows.map(v => v);\n'
        '    if (!Array.isArray(obj.rows)) return;\n'
        '    flag && (obj.rows = {});\n'
        '    obj.rows.map(v => v);\n'
        '}\n',
    "map_lookup_types":
        'type Table = ReadonlyMap<string, readonly number[]>;\n'
        'export function collect(table: Table, key: string) {\n'
        '    const rows = table.get(key) ?? [];\n'
        '    return rows.filter((row, index) => { const wrong: string = row; return index > row; });\n'
        '}\n'
        'const lookup = new Map<string, string[][]>();\n'
        'const alias = lookup;\n'
        'export const nested = (alias.get("key") ?? []).map(row => row.map(cell => { const wrong: number = cell; }));\n'
        'export function scalar(table: Map<string, number>) {\n'
        '    const wrong: number = table.get("key");\n'
        '    const fallback: number = table.get("key") ?? 0;\n'
        '    table.get(1);\n'
        '    table.get();\n'
        '    table.get("key", "extra");\n'
        '    return fallback;\n'
        '}\n',
    "map_lookup_through_loop_binding":
        'interface TreeNode { children: Map<string, TreeNode> }\n'
        'declare function create(): TreeNode;\n'
        'export function descend(path: readonly string[], invalidKey: number) {\n'
        '    const root = create();\n'
        '    let current = root;\n'
        '    for (const name of path) {\n'
        '        let child = current.children.get(name);\n'
        '        if (!child) child = create();\n'
        '        current = child;\n'
        '    }\n'
        '    return current.children.get(invalidKey);\n'
        '}\n',
    "map_lookup_shadowed_type":
        'type Map<K, V> = { get: (key: K) => any };\n'
        'export function shadowed(table: Map<string, number[]>) {\n'
        '    return table.get("key").map(value => value);\n'
        '}\n',
    "collection_iteration_context":
        'type Item = { values: readonly number[] };\n'
        'export function read(rows: ReadonlyMap<string, Item>, numbers: ReadonlySet<number>) {\n'
        '    for (const [key, row] of rows) {\n'
        '        const wrongKey: number = key;\n'
        '        row.values.map(value => { const wrong: string = value; });\n'
        '    }\n'
        '    for (const [, value] of numbers.entries()) { const wrong: string = value; }\n'
        '    const copy = [...numbers];\n'
        '    copy.map(value => { const wrong: string = value; });\n'
        '    Array.from(rows.keys()).map(key => { const wrong: number = key; });\n'
        '    const values = rows.values();\n'
        '    Array.from(values, row => row.values.map(value => { const wrong: string = value; }));\n'
        '    Array.from(numbers.values(), value => { const wrong: string = value; return value; });\n'
        '    Array.from(rows, ([key, row], index) => {\n'
        '        const wrongKey: number = key;\n'
        '        const wrongIndex: string = index;\n'
        '        return row.values.map(value => { const wrong: string = value; });\n'
        '    });\n'
        '    Array.from(rows.entries()).map(([key, row]) => {\n'
        '        const wrongKey: boolean = key;\n'
        '        return row.values.map(value => { const wrong: string = value; });\n'
        '    });\n'
        '    Array.from(numbers.entries(), entry => { const wrong: string = entry[1]; });\n'
        '    rows.forEach((row, key) => { const wrong: number = key; row.values.map(value => value); });\n'
        '}\n'
        'const listeners = new Set<() => void>();\n'
        'listeners.forEach((listener, key, set) => { listener(); key(); void set; });\n',
    "object_enumeration_context":
        'import * as missing from "missing-values";\n'
        'export function collect(dictionary: Record<string, number>, source: any, mixed: {a: number; b: string}) {\n'
        '    Object.values(dictionary).map(value => { const wrong: string = value; });\n'
        '    Object.entries(mixed).map(entry => { const wrong: number = entry[0]; const wrongValue: boolean = entry[1]; });\n'
        '    Object.values(source).forEach(value => { value.field; if (value) value.field; });\n'
        '    Object.entries(missing.read() ?? {}).filter(([key]) => key !== "skip").map(([key, value]) => {\n'
        '        const wrong: number = key; value.field; value?.field;\n'
        '    });\n'
        '    for (const [key, value] of Object.entries(source)) { const wrong: number = key; value.field; }\n'
        '}\n',
    "unknown_array_selection_and_flow":
        'declare const registry: any;\n'
        'export function lookup(values: readonly unknown[], map: Map<string, unknown>, index: number, id: string) {\n'
        '    const kept = Object.values(registry).flat().find(item => item.id === id);\n'
        '    kept.id;\n'
        '    if (kept) kept.id;\n'
        '    const indexed = values[index];\n'
        '    if (indexed != null) indexed.name;\n'
        '    const located = map.get(id);\n'
        '    if (located) located.name;\n'
        '    values.at(0).name;\n'
        '    values[0]?.name;\n'
        '    values.find(() => true)?.name;\n'
        '    const text = values.find(value => typeof value === "string");\n'
        '    text?.length;\n'
        '    const number = values.find((value): value is number => typeof value === "number");\n'
        '    number?.toFixed();\n'
        '}\n',
    "unknown_iterable_elements":
        'declare function loose(): any;\n'
        'export function check(items: unknown[], unchecked: any[]) {\n'
        '    Array.from(loose()).map(item => item.field);\n'
        '    Array.from(items).map(item => item.field);\n'
        '    Array.from<unknown>(loose()).map(item => item.field);\n'
        '    Array.from<any>(loose()).map(item => item.field);\n'
        '    Array.from(unchecked).map(item => item.field);\n'
        '    Object.values(loose()).slice().map(item => item.field);\n'
        '    Object.entries(loose()).slice().map(([key, item]) => { const wrong: number = key; item.field; });\n'
        '    for (const [index, item] of Array.from(loose()).entries()) { const wrong: string = index; item.field; }\n'
        '    for (const [index, item] of items.entries()) { item.field; }\n'
        '    for (const item of new Set<unknown>()) { item.field; }\n'
        '    [...new Set(loose())].sort((left, right) => left - right);\n'
        '    [...new Set<any>(loose())].sort((left, right) => left - right);\n'
        '}\n',
    "literal_overload_callback_types":
        'interface Events<T> {\n'
        '  on(key: string, cb: (...args: any[]) => void): void;\n'
        '  on(key: "data", cb: (row: T) => void): void;\n'
        '  on(key: "text", cb: (msg: string) => void): void;\n'
        '}\n'
        'interface Child<T> extends Events<T> {}\n'
        'declare const events: Child<number>; const key = "data";\n'
        'events.on(key, x => { const bad: string = x; });\n'
        'events["on"]("text", x => { const bad: number = x; });\n'
        'declare class Log<T> {\n'
        '  read(k: "data", cb: (x: T) => void): void;\n'
        '  read(k: "text", cb: (x: string) => void): void;\n'
        '}\n'
        'declare const log: Log<number>; log.read("data", x => { const bad: boolean = x; });\n'
        'type Hooks<T> = { on: { (k: "data", cb: (x: T) => void): void; (k: "text", cb: (x: string) => void): void; } };\n'
        'declare const hooks: Hooks<number>; hooks.on("data", x => { const bad: boolean = x; });\n',
    "aliased_typeof_assignment":
        'function stable(x: unknown) {\n'
        '  const isString = typeof x === "string";\n'
        '  if (isString) { const ok: string = x; const bad: number = x; }\n'
        '}\n'
        'function reassigned(x: unknown) {\n'
        '  const isString = "string" === typeof x; x = 5;\n'
        '  if (isString) { const bad: string = x; }\n'
        '}\n',
    "local_generic_callback_parameters":
        'interface Box<T> { act(cb: { (x: T): void }): void; }\n'
        'declare const items: Box<{ id: number }>; declare const names: Box<string[]>;\n'
        'items.act(({ id }) => { const bad: boolean = id; });\n'
        'names.act(xs => xs.map(x => { const bad: number = x; }));\n'
        'class Channel<T> { subscribe(cb: (x: T) => void) {} }\n'
        'declare const channel: Channel<string>; channel.subscribe(x => { const bad: number = x; });\n'
        'declare function run<T>(cb: (x: T) => void): void;\n'
        'run<number>(x => { const bad: boolean = x; });\n',
    "generic_callback_unknown_and_arity":
        'interface Box<T> { act(cb: ((x: T) => void) | undefined): void; }\n'
        'declare const a: Box<number>, b: Box<unknown>, c: Box<any>;\n'
        'a.act((x, y) => { const bad: boolean = x; });\n'
        'b.act(x => { const bad: boolean = x; if (typeof x === "boolean") { const ok: boolean = x; } });\n'
        'c.act(x => { const ok: boolean = x; });\n',
    "unknown_bindings_and_collection_context":
        'import type { Handler } from "unavailable";\n'
        'type Arguments = Parameters<Handler<string>>;\n'
        'type Payload = Arguments[1];\n'
        'declare function untyped(): any;\n'
        'export function run(value: unknown, payload: Payload, items: unknown[], loose: any) {\n'
        '    let local: unknown = 1;\n'
        '    local.toFixed();\n'
        '    local = {};\n'
        '    local.field;\n'
        '    value.field; value?.field; value(); value?.();\n'
        '    if (typeof value === "string") value.length; else value.toString();\n'
        '    if (value instanceof Error) value.message;\n'
        '    if (typeof value === "object" && value !== null && "field" in value) value.field;\n'
        '    if (value != null) value.field;\n'
        '    payload.field;\n'
        '    const invalid = { ...payload };\n'
        '    const read = (item: unknown) => item instanceof Error ? item.message : item;\n'
        '    items.find(item => Array.isArray(item) && item[0] === "yes");\n'
        '    items.sort((a, b) => a - b);\n'
        '    items.forEach(item => { item = 1; item.toFixed(); });\n'
        '    for (const item of items) item.field;\n'
        '    Array.from(untyped(), (item, index) => item.field + index);\n'
        '    new Set(loose).forEach((item, key) => { item.field; key.field; });\n'
        '    const text = "" + value;\n'
        '    const equal = value === 42;\n'
        '    const unchecked = value + loose;\n'
        '}\n',
    "callback_context_through_generic_and_index":
        'const invoke = <T>(callback: (value: number) => T) => callback(1);\n'
        'invoke(value => { const wrong: string = value; return value; });\n'
        'interface Style { native: boolean }\n'
        'interface Output { platforms: Record<string, { styles: Record<string, Style[] | undefined> }> }\n'
        'export function check(output: Output, platform: string) {\n'
        '    const styles = output.platforms[platform]?.styles;\n'
        '    styles?.["active"]?.every(style => { const wrong: number = style.native; return style.native; });\n'
        '    for (const key of ["ios", "android"]) {\n'
        '        output.platforms[key]?.styles["active"]?.every(style => style.native);\n'
        '    }\n'
        '}\n',
    "uninferred_generic_callback_parameters":
        'import * as missing from "missing-effect";\n'
        'declare function decode<T, U>(options: {\n'
        '    decode: (raw: string) => missing.Effect<T>;\n'
        '    select: (value: T, other: U) => missing.Effect<U>;\n'
        '}): missing.Effect<U>;\n'
        'decode({ decode: missing.decoder, select: (value, other) => value.field + other.name });\n'
        'declare function visit<T>(handler: (value: T) => void): void;\n'
        'visit(value => { value.field; if (typeof value === "string") value.length; });\n'
        'visit((value: { field: string }) => value.field);\n'
        'visit<{ field: number }>(value => value.field);\n'
        'declare function withValue<T>(value: T, handler: (value: T) => void): void;\n'
        'withValue({ field: 1 }, value => value.field);\n'
        'withValue(missing.input, value => value.field);\n'
        'declare function withFactory<T>(factory: () => T, handler: (value: T) => void): void;\n'
        'withFactory(() => ({ field: 1 }), value => value.field);\n'
        'declare function constrained<T extends { field: string }>(handler: (value: T) => void): void;\n'
        'constrained(value => value.field);\n'
        'declare function defaulted<T = { field: string }>(handler: (value: T) => void): void;\n'
        'defaulted(value => value.field);\n',
    "array_fallback_and_iteration_callback_context":
        'type Rows = ReadonlyArray<ReadonlyArray<number>>;\n'
        'export function collect(rows: Rows, props: { actions?: ReadonlyArray<string> }) {\n'
        '    const actions = props.actions ?? [];\n'
        '    actions.slice(1).map((action, index) => {\n'
        '        const wrong: boolean = action;\n'
        '        return action.length + index;\n'
        '    });\n'
        '    for (const row of rows) {\n'
        '        row.reduce((total, value) => total + value, 0);\n'
        '        row.map((value) => { const wrong: string = value; return wrong; });\n'
        '    }\n'
        '}\n'
        'function nullable(values: number[] | undefined) {\n'
        '    return (values ?? []).map(value => value + 1);\n'
        '}\n',
    "spread_nonobject_constraints":
        'function invalid<T extends string | number[]>(x: T) { return { ...x }; }\n'
        'function valid<T extends object | undefined>(x: T) { return { ...x }; }\n'
        'function mixed<T>(x: T & undefined, y: T | T & undefined) { return { ...x, ...y }; }\n'
        'function indexed<T extends { key: string }>(x: T["key"], k: keyof T) { return { ...x, ...k }; }\n',
    "spread_nonobject_values":
        'enum E { first }\n'
        'declare const e: E, count: number, flag: boolean, maybe: object | false;\n'
        'const value = { ...count, ...e, ...flag, ...maybe, ...null, ...undefined, ...[1] };\n'
        'type Digit = `${number}`;\n'
        '(["4"] as Digit[]).map(function (item) { return { ...item }; });\n',
    "spread_nonobject_flow":
        'function narrowed(a: { p: unknown }) {\n'
        '    if (typeof a.p === "object") return { ...a.p };\n'
        '    if (typeof a.p === "string") return { ...a.p };\n'
        '}\n'
        'function copy(input: { item?: string | { n: number } }) {\n'
        '    return typeof input.item === "object" && input.item !== null ? { ...input.item } : {};\n'
        '}\n'
        'function check(x: unknown, y: object | number) {\n'
        '    if (x && typeof x === "object") { const narrowed = { ...x }; }\n'
        '    if (typeof y === "number") return { ...y };\n'
        '    return { ...y };\n'
        '}\n'
        'let value: object | number = 1; value = {}; const first = { ...value };\n'
        'value = 2; const second = { ...value };\n',
    "spread_nonobject_rest_target":
        'let record = { count: 1 };\n'
        '({ ...record.count + record.count } = record);\n'
        'function f() { let x: any = 0; return { ...x }; }\n',
    "spread_nonobject_rest_patterns":
        '({ ...{} } = {}); ({ ...([]) } = {}); ({ ...[] } = {});\n'
        'let box: any; ({ ...box?.key } = {});\n',
    "spread_collection_callback_context":
        'type Row = { label: string };\n'
        'export function check(groups: ReadonlyMap<string, Row[]>, rows: Set<Row>) {\n'
        '    [...groups].map(([key, members]) => {\n'
        '        const wrong: number = key;\n'
        '        members.map(member => { const label: number = member.label; });\n'
        '    });\n'
        '    const values = groups.values();\n'
        '    [...values].forEach(members => members.map(member => { const label: number = member.label; }));\n'
        '    [...rows].map(row => { const label: number = row.label; });\n'
        '    const annotated: Map<string, Row[]> = new Map();\n'
        '    [...annotated.entries()].forEach(([key, members]) => {\n'
        '        members.map(member => { const label: number = member.label; });\n'
        '    });\n'
        '}\n',
    "array_callback_iteration_properties":
        'type Rows = ReadonlyArray<{ message: string; names: readonly string[] }>;\n'
        'export function run(rows: Rows, names: string[], groups: { labels: string[] }[]) {\n'
        '    for (const row of rows) {\n'
        '        row.names.map(value => { const wrong: number = value; });\n'
        '        row.message.slice(1).split(",").map(value => { const wrong: number = value; });\n'
        '    }\n'
        '    for (const { names: labels } of rows) {\n'
        '        labels.map(label => { const wrong: boolean = label; });\n'
        '    }\n'
        '    for (const group of groups) {\n'
        '        group.labels.map(label => { const wrong: number = label; });\n'
        '    }\n'
        '    for (const name of names) {\n'
        '        const wrong: number = name;\n'
        '        name.split(",").map(part => { const wrong: number = part; });\n'
        '    }\n'
        '}\n',
    "array_callback_indexed_properties":
        'type Row = { values: string[] };\n'
        'declare function read(): readonly Row[];\n'
        'export function run(rows: ReadonlyArray<Row>, index: number, tuple: readonly [Row, ...Row[]]) {\n'
        '    rows[index]?.values.map(value => { const wrong: number = value; });\n'
        '    read()[0]?.values.map(value => { const wrong: number = value; });\n'
        '    rows["0"]!["values"].map(value => { const wrong: number = value; });\n'
        '    tuple[0].values.map(value => { const wrong: number = value; });\n'
        '    tuple[1].values.map(value => { const wrong: number = value; });\n'
        '}\n',
    "missing_pick_properties":
        'import type { Remote } from "missing-types";\n'
        'interface Local { z: string; a: number; opt?: boolean }\n'
        'declare function run(value: Pick<Remote, "z" | "a">): void;\n'
        'run({ z: "yes" });\n'
        'run({});\n'
        'declare function status(value: Pick<Remote, "name" | "state" | "id" | "required">): void;\n'
        'const base = { name: "old", state: "ready" as const, id: "id" as never };\n'
        'status({ ...base, name: "new" });\n'
        'status({ ...base, required: true });\n'
        'status(base);\n'
        'status({ ...base, name: "x".repeat(10) });\n'
        'const missing: Pick<Local, "z" | "a"> = { z: "yes" };\n'
        'export function nested() {\n'
        '    const missing: { x: Pick<Local, "a" | "opt"> } = { x: { opt: true } };\n'
        '    const valid: Pick<Local, "a" | "opt"> = { a: 1 };\n'
        '}\n',
    "projected_object_property_context":
        'interface Base { count: number; title: string; onPick: (value: boolean) => void; }\n'
        'type Selected = Readonly<Pick<Base, "count" | "onPick">>;\n'
        'type WithoutTitle = Omit<Base, "title">;\n'
        'export function inspect(value: Selected, omitted: WithoutTitle) {\n'
        '    const wrong: string = value.count;\n'
        '    const wrongOmitted: string = omitted["count"];\n'
        '    const local: Selected = { count: 1, onPick: value => { const wrongCallback: number = value; } };\n'
        '}\n',
    "discriminated_utility_properties":
        'type Raw = { kind: "one"; tag: string } | { kind: "two"; tag: number };\n'
        'type Choice = Extract<Raw, { kind: "one" | "two" }> | { readonly kind: "rows"; readonly rows: readonly number[] };\n'
        'type Decorated = Choice & { active: boolean };\n'
        'type Rows = Readonly<Extract<Decorated, { readonly kind: "rows" }>>;\n'
        'type Other = Exclude<{ kind: "one"; count: number } | { kind: "two"; labels: string[] }, { kind: "one" }>;\n'
        'type Combined = Extract<{ kind: "one" | "two"; values: number[] } | { kind: "three"; values: string[] }, { kind: "two" | "three" }>;\n'
        'export function inspect(rows: Rows, other: Other, combined: Combined) {\n'
        '    rows.rows.map(value => { const wrong: string = value; });\n'
        '    const wrongFlag: number = rows.active;\n'
        '    other["labels"].map(value => { const wrong: number = value; });\n'
        '    combined.values.map(value => { const wrong: number = value; });\n'
        '}\n',
    "discriminated_array_callback_context":
        'type Row = { kind: "count"; values: number[] } | { kind: "label"; labels: string[] };\n'
        'type Extended = Row & { readonly active?: boolean };\n'
        'type View = Exclude<Extended | { kind: "hidden" }, { kind: "hidden" }>;\n'
        'export function read(row: View, rows: readonly View[]) {\n'
        '    if ("count" === row.kind) row.values.map(value => { const wrong: string = value; });\n'
        '    else row["labels"].map(value => { const wrong: number = value; });\n'
        '    switch (row.kind) {\n'
        '        case "count": row.values.map(value => { const wrong: string = value; }); break;\n'
        '        case "label": row.labels.map(value => { const wrong: number = value; }); break;\n'
        '    }\n'
        '    return rows.slice().map(row => row.kind !== "count" ? row.labels.find(value => { const wrong: number = value; })\n'
        '        : row["values"].find(value => { const wrong: string = value; }));\n'
        '}\n'
        'const cache = new WeakMap<object, Extract<View, { kind: "count" }>>();\n'
        'export function fromCache(key: object) {\n'
        '    const cached = cache.get(key);\n'
        '    return cached?.values.some(value => { const wrong: boolean = value; return value > 0; });\n'
        '}\n',
    "asserted_readonly_record_receivers":
        'type Key = "first" | "second";\n'
        'declare const source: any;\n'
        'const rows = source as Readonly<Record<Key, { rate: number; names: string[] }>>;\n'
        'export function read(key: Key) {\n'
        '    const wrongRate: string = rows[key].rate;\n'
        '    rows[key].names.map(name => { const wrong: number = name; });\n'
        '    rows.first.names.map(name => { const wrong: number = name; });\n'
        '    rows["second"].names.map(name => { const wrong: number = name; });\n'
        '}\n',
    "generic_arrow_arguments":
        'const convert = <T, U = string>(value: T, label: U): T => value;\n'
        'convert();\n'
        'convert<number, string, boolean>(1, "x");\n'
        'convert<number>("x", "y");\n'
        'convert<number>(1, 2);\n'
        'const wrong: string = convert<number>(1, "x");\n'
        'const only = <T, U>(value: T, label: U) => value;\n'
        'only<number>(1, "x");\n',
    "url_string_receivers":
        'const address = new URL("https://example.com");\n'
        'const wrong: number = address["pathname"];\n'
        'export function inspect(url: URL) {\n'
        '    const hostname = url.hostname.replace(/^www\\./, "");\n'
        '    hostname.split(".").map(part => { const wrong: number = part; });\n'
        '}\n'
        'export function shadow(URL: any) {\n'
        '    new URL("https://example.com").hostname.split(".").map(part => part);\n'
        '}\n',
    "error_stack_callback_context":
        'export function format(error: Error) {\n'
        '    const text = error.stack ?? `${error.name}: ${error.message}`;\n'
        '    text.split("\\n").map(line => { const wrong: number = line; });\n'
        '    error.stack?.split("\\n").filter(line => line.length > 0);\n'
        '    const required: string = error["stack"];\n'
        '    error.stack.split("\\n");\n'
        '    if (error.stack !== undefined) {\n'
        '        const narrowed: string = error.stack;\n'
        '        error.stack.split("\\n");\n'
        '    }\n'
        '}\n'
        'export function shadow<Error extends { stack: number[] }>(error: Error) {\n'
        '    const valid: number[] = error.stack;\n'
        '}\n',
    "dom_event_listener_context":
        'const input = document.createElement("textarea");\n'
        'const another = input;\n'
        'another.addEventListener("keydown", event => {\n'
        '    const wrongKey: number = event.key;\n'
        '    const wrongRepeat: string = event["repeat"];\n'
        '});\n'
        'another.addEventListener("pointerdown", event => {\n'
        '    const wrongPosition: string = event.clientX;\n'
        '    const wrongPointer: number = event.pointerType;\n'
        '});\n'
        'new EventTarget().addEventListener("test", event => {\n'
        '    const wrongType: number = event.type;\n'
        '    const wrongFlag: string = event["defaultPrevented"];\n'
        '    const wrongTime: boolean = event.timeStamp;\n'
        '    const shadow = (event: { type: number }) => { const valid: number = event.type; };\n'
        '});\n'
        'export function listen(node: Element | null) {\n'
        '    node?.removeEventListener("change", event => event.type);\n'
        '}\n'
        'export function shadow(document: any) {\n'
        '    const input = document.createElement("input");\n'
        '    input.addEventListener("click", event => event.type);\n'
        '}\n',
    "generic_arrow_return_inference":
        'const id = <T>(value: T): T => value;\n'
        'const other = <T>(label: string, value: T) => value;\n'
        'const keep = <T extends string>(value: T): T => value;\n'
        'const wrong: string = id(1);\n'
        'const wrongSecond: number = other("label", true);\n'
        'const wrongExplicit: number = other<boolean>("label", true);\n'
        'const wrongConstraint: boolean = keep(2);\n'
        'const valid: string = keep("text");\n'
        'declare const value: any;\n'
        'const allowed: boolean = keep(value);\n',
    "generic_arrow_constraints":
        'const text = <T extends string>(value: T): T => value;\n'
        'const choose = <T extends string | number>(value: T): T => value;\n'
        'const wrong: string = text<number>("bad");\n'
        'text<number>();\n'
        'text(1);\n'
        'choose<boolean>(true);\n'
        'const valid: number = choose<number>(1);\n',
    "inferred_arrow_arguments":
        'const f = (x: number, label = "demo") => label;\n'
        'f();\n'
        'f(1, "x", true);\n'
        'f("bad");\n'
        'f(1, 2);\n'
        '((x: number) => x)();\n'
        '(() => 1)(true);\n'
        'export function run() {\n'
        '    const rest = (base: string, ...values: number[]) => base;\n'
        '    rest("example", "bad");\n'
        '}\n',
    "callable_annotation_arguments":
        'type Handler = (value: number, label?: string) => string;\n'
        'export function run(f: Handler, obj: { method(x: number): boolean },\n'
        '                    variadic: (first: number, ...words: string[]) => void) {\n'
        '    f();\n'
        '    f(1, "x", true);\n'
        '    f("bad");\n'
        '    obj.method();\n'
        '    obj.method("bad");\n'
        '    variadic();\n'
        '    variadic(1, 2);\n'
        '    const wrong: number = f(1, undefined);\n'
        '}\n',
    "unknown_expression_receivers":
        'type Input = unknown;\n'
        'declare const value: any;\n'
        'declare function read(): Input;\n'
        'declare function load(): Promise<unknown>;\n'
        '(value as Input).property;\n'
        '(value as unknown)[0];\n'
        '(value as unknown)();\n'
        'new (value as unknown)();\n'
        'read().property;\n'
        'export async function run() { (await load()).property; }\n'
        '(value as any).property;\n',
    "untyped_generic_calls":
        'import { api } from "missing-api";\n'
        'declare const anyCall: any;\n'
        'declare const typed: { callback: any; factory(): any };\n'
        'api.unresolved<string>();\n'
        'anyCall<number>();\n'
        'typed.callback<string>();\n'
        'typed.factory().call<number>();\n'
        'new anyCall<number>();\n'
        'function named(inferred) { inferred<number>(); }\n'
        'api.mock("fixture", async (importOriginal) => {\n'
        '    const original = await importOriginal<number>();\n'
        '    original.callback<number>();\n'
        '});\n'
        'export function* delegated(): Generator<unknown, void, unknown> {\n'
        '    const dynamic = yield* api.createIterator();\n'
        '    dynamic.callback<number>();\n'
        '}\n',
    "global_this_computed_keys":
        'declare let text: string;\n'
        'declare let numeric: number;\n'
        'declare let symbolic: symbol;\n'
        'declare let uncertain: unknown;\n'
        'declare let unchecked: any;\n'
        'declare let union: string | number;\n'
        'const literal = "absent";\n'
        'globalThis[text]; globalThis[numeric]; globalThis[symbolic];\n'
        'globalThis[uncertain]; globalThis[unchecked]; globalThis[union];\n'
        'globalThis[literal]; globalThis[`absent`]; globalThis[0x1] = 2;\n'
        'globalThis[true]; globalThis[null]; globalThis[undefined];\n',
    "global_this_properties":
        'var present = 1;\n'
        'let lexical = 1;\n'
        'function declared() {}\n'
        'globalThis.present = "wrong";\n'
        'globalThis.lexical;\n'
        'globalThis.declared();\n'
        'globalThis.missing = 0;\n'
        'globalThis["missing"];\n'
        'type GlobalLookup = typeof globalThis.missing;\n'
        'globalThis.missing = undefined as unknown as typeof globalThis.missing;\n'
        'globalThis.requestIdleCallback(() => {});\n'
        'type GlobalObject = typeof globalThis;\n'
        'function shadow(globalThis: { missing: number }) { globalThis.missing; }\n',
    "lexical_type_queries":
        'export function check(argument: string): typeof argument {\n'
        '    type Before = typeof later;\n'
        '    const later = 1;\n'
        '    const arrow = (input: number): typeof input => { input = 2; input = "wrong"; return input; };\n'
        '    const nested = () => { type Captured = typeof later; };\n'
        '    { let inner = 1; type Visible = typeof inner; }\n'
        '    type Hidden = typeof inner;\n'
        '    for (let item = 0; item < 1; item++) { type Loop = typeof item; }\n'
        '    type OutsideLoop = typeof item;\n'
        '    return argument;\n'
        '}\n',
    "closure_local_initialization":
        'function outer() {\n'
        '    const capture = () => late;\n'
        '    const recursive = (): number => recursive();\n'
        '    const immediate = (() => late)();\n'
        '    const inner = () => { console.log(local); let local = 1; };\n'
        '    const assign = () => { later = 2; };\n'
        '    const immediateWrite = (() => { later = 3; })();\n'
        '    const nested = () => { (() => late)(); };\n'
        '    let late = 1;\n'
        '    let later: number;\n'
        '    const reader = () => later;\n'
        '}\n'
        'const captureGlobal = () => globalLater;\n'
        'const immediateGlobal = (() => globalLater)();\n'
        'let globalLater = 1;\n',
    "class_this_members":
        'import { MissingBase } from "missing-base";\n'
        'class Parent extends MissingBase {\n'
        '    static count = 1;\n'
        '    constructor(public count: number) { super(); }\n'
        '}\n'
        'class Child<T> extends Parent {\n'
        '    static field = this.count + this.missing;\n'
        '    arrow = () => this.notThere;\n'
        '    method() { this.other(); return this.count; }\n'
        '    message = "error";\n'
        '    description = () => this.messageId;\n'
        '}\n',
    "class_constructor_arguments":
        'import { factory } from "missing-factory";\n'
        'class Empty {}\n'
        'class UnknownBase extends factory() {}\n'
        'class Required { constructor(count: number) {} }\n'
        'class Inherited extends Required {}\n'
        'new Empty(1);\n'
        'new UnknownBase({});\n'
        'new Required();\n'
        'new Required("wrong");\n'
        'new Inherited("wrong");\n'
        'new Inherited(1);\n',
    "class_default_declaration": 'export default class Example { value = 1; }\n',
    "class_default_local_binding":
        'export default class Example { constructor(value: number) {} }\n'
        'const valid: Example = new Example(1);\n'
        'const invalid = new Example("bad");\n',
    "class_override_without_base":
        'import { Missing } from "unavailable";\n'
        'export class Plain {\n'
        '    override value = 1;\n'
        '    static override get count() { return 1; }\n'
        '    constructor(public override field: number) {}\n'
        '}\n'
        'export class Broken extends Missing { override value = 1; }\n'
        'export class Root extends null { override value = 1; }\n'
        'export class Child extends Plain { override value = 2; }\n',
    "node_missing_types":
        'import { readFile } from "node:fs/promises";\n'
        'import { join } from "path";\n'
        'import { test } from "node:test";\n'
        'import { fake } from "node:imaginary";\n'
        'import "node:path";\n'
        'export type System = import("node:os").System;\n'
        'export type ByteBuffer = Buffer;\n'
        'export const missing = [process, module, require("fs"), __dirname];\n'
        'export function local(process: string) { return process; }\n',
    "conditional_infer_scope": 'export type Element<T> = T extends Array<infer Item> ? Item : never;\n'
                                'export type Result<T> = T extends () => infer Value ? Value : never;\n'
                                'export type Invalid<T> = T extends Array<infer Item> ? Item : Item;\n'
                                'export type Outside = infer InvalidName;\n',
    "conditional_primitive_infer": 'type Copy<T> = T extends infer Value ? Value : never;\n'
                                   'type Numeric<T> = T extends infer Value extends number ? Value : boolean;\n'
                                   'export const numberValue: Copy<number> = 2;\n'
                                   'export const numberOrBoolean: Numeric<number | string> = false;\n'
                                   'export const wrong: Copy<number> = "wrong";\n',
    "conditional_structural_infer":
        'type Element<T> = T extends ReadonlyArray<infer Item> ? Item : boolean;\n'
        'type Mutable<T> = T extends (infer Item)[] ? Item : boolean;\n'
        'type Result<T> = T extends (() => infer Value extends number) ? Value : boolean;\n'
        'type Default<T = string[]> = Element<T>;\n'
        'type Inline = (number | string)[] extends Array<infer Item> ? Item : never;\n'
        'export const a: Element<number[]> = "wrong";\n'
        'export const b: Mutable<readonly number[]> = 1;\n'
        'export const c: Result<() => number> = "wrong";\n'
        'export const d: Result<() => string> = 1;\n'
        'export const e: Default = 1;\n'
        'export const f: Inline = false;\n'
        'export const g: Element<number> = false;\n',
    "generic_alias_argument_diagnostics": 'type Pair<A extends number | string, B extends boolean> = A | B;\n'
                                          'type Optional<A, B = string> = A | B;\n'
                                          'type Default<T = number> = T;\n'
                                          'type Plain = number;\n'
                                          'export type Missing = Pair;\n'
                                          'export type Partial = Pair<number>;\n'
                                          'export type Invalid = Pair<number | string, number>;\n'
                                          'export type TooFew = Optional;\n'
                                          'export type TooMany = Default<number, number>;\n'
                                          'export type NotGeneric = Plain<string>;\n',
    "adjacent_generic_closing_angles": 'type Box<T>={value:T};\n'
                                       'type Nested<T=Box<number>>=Box<T>;\n'
                                       'export const box:Box<number>={value:1};\n'
                                       'export const make=(n:number):Box<number>=>({value:n});\n'
                                       'export const deep:Nested<Box<number>>={value:box};\n'
                                       'export const compare=box.value>=1;\n',
    "multiple_generic_alias_parameters": 'type Select<A, B = A> = A extends number ? B : boolean;\n'
                                         'type Wrapped<T> = Select<T, string | number>;\n'
                                         'export const inherited: Select<number> = 3;\n'
                                         'export const unionArgument: Select<string | number, string | number> = "ready";\n'
                                         'export const wrapped: Wrapped<number> = "ready";\n'
                                         'export const nested: Select<Select<number>, boolean> = true;\n'
                                         'export const wrong: Select<number, boolean> = 3;\n',
    "generic_alias_constraints_and_defaults": 'type Scalar<T extends string | number = number> = T;\n'
                                              'type Choice<T extends number = number> = T extends number ? string : boolean;\n'
                                              'export const value: Scalar = 42;\n'
                                              'export const label: Scalar<string> = "ready";\n'
                                              'export const invalidDefault: Choice = 42;\n'
                                              'export const invalidArgument: Choice<string> = "ready";\n'
                                              'export type InvalidDefault<T extends number = string> = T;\n',
    "generic_primitive_aliases": 'type Identity<T> = T;\n'
                                 'type Choice<T> = T extends number ? string : boolean;\n'
                                 'type Wrapped<T> = Identity<Choice<T>>;\n'
                                 'export const numeric: Identity<number> = 3;\n'
                                 'export const yes: Wrapped<number | string> = "yes";\n'
                                 'export const no: Wrapped<number | string> = false;\n',
    "generic_primitive_alias_type_errors": 'type Choice<T> = T extends number ? string : boolean;\n'
                                           'export const wrong: Choice<number> = 1;\n'
                                           'export function neverValue(value: boolean): Choice<never> { return value; }\n',
    "conditional_type_branches": 'type Choice = string extends number ? boolean : number;\n'
                                  'type Nested = string extends string ? (number extends string ? string : number) : boolean;\n'
                                  'export type Generic<T> = T extends number ? string : boolean;\n'
                                  'export const selected: Choice = 3;\n'
                                  'export const nested: Nested = 4;\n',
    "conditional_type_branch_error": 'export const wrong: string | number extends string ? string : boolean = "wrong";\n',
    "index_signature_member_compatibility": 'type Text = string;\n'
                                            'export interface Invalid {\n'
                                            '    count?: number;\n'
                                            '    0: boolean;\n'
                                            '    [position: number]: number;\n'
                                            '    [key: string]: Text;\n'
                                            '}\n'
                                            'export type Valid = { [key: string]: string | number; [position: number]: number; count: number };\n',
    "duplicate_index_signatures": 'export interface Duplicate {\n'
                                  '    readonly [first: number | string | symbol]: unknown;\n'
                                  '    nested: { [key: string]: number };\n'
                                  '    [second: string | symbol | number]: unknown;\n'
                                  '    [third: string]: unknown;\n'
                                  '}\n'
                                  'export type Independent = { [key: string]: number };\n',
    "index_signature_key_diagnostics": 'export interface Invalid {\n'
                                       '    [flag: boolean]: number;\n'
                                       '    [tag: "single"]: string;\n'
                                       '}\n'
                                       'export type BooleanLiteral = { [enabled: true]: string };\n'
                                       'export type Generic<T> = { [key: T]: number };\n'
                                       'export type Valid = { [key: string | "single" | never]: number };\n'
                                       'export type AlsoValid = { [key: symbol | number]: number };\n',
    "class_index_write_static":
        'class C { static [s: string]: number; static [n: number]: 42; }\n'
        'C.a = 2; C[1] = 42; C[2] = 2; C["1"] = 3;\n',
    "class_index_write_readonly":
        'class C { static readonly [s: string]: number; static readonly [n: number]: 42 | 23; static value = 1; }\n'
        'C.value = 2; C.foo = 2; C["text"] = "str"; C[1] = 2; C[2] = 42;\n',
    "class_index_write_instance":
        'class C { readonly [s: string]: number; readonly [n: number]: 42; value = 1; }\n'
        'const c = new C(); c.value = 2; c.foo = 2; c[1] = 2; c[2] = 42;\n',
    "class_index_write_computed":
        'const key = "foo"; class C { static readonly [s: string]: number; static [key] = 1; }\n'
        'C.foo = 2; C["foo"] = 3; C[key] = 4; C.other = 5;\n',
    "class_index_write_modifiers":
        'interface I { static readonly [key: string]: number; static x: number; }\n'
        'type T = { public [i: number]: string };\n',
    "index_signature_writes": 'interface Labels { [key: string]: string; }\n'
                              'interface ReadonlyLabels { readonly [key: string]: string; }\n'
                              'export function update(labels: Labels, ro: ReadonlyLabels, key: string): void {\n'
                              '    labels[key] = "valid";\n'
                              '    labels[key] = 3;\n'
                              '    labels.label = 3;\n'
                              '    ro[key] = "invalid";\n'
                              '    ro.label = "invalid";\n'
                              '}\n',
    "index_signature_expression": 'interface Numbers { [key: string]: number; }\n'
                                  'export function read(values: Numbers, key: string): string { return values[key]; }\n',
    "object_index_signatures": 'export interface Dictionary { readonly [name: string]: number; }\n'
                               'export const fromString: { [key: string]: number }["missing"] = 1;\n'
                               'export const fromNumber: { [key: string]: string | number; [key: number]: number }[number] = 2;\n'
                               'export const named: { [key: string]: string | number; count: number }["count"] = 3;\n',
    "object_index_signature_type_error": 'interface Numbers { [key: string]: number; }\n'
                                         'type Labels = { [key: number]: string };\n'
                                         'export const value: { [key: string]: number }[string] = "wrong";\n'
                                         'export const named: Numbers["key"] = "wrong";\n'
                                         'export const indexed: Labels[0] = 42;\n',
    "array_reduce_context": 'export const sum = [1, 2].reduce((total, value) => total + value);\n'
                            'export const text = [1, 2].reduceRight<string>((total, value) => total + value, "");\n',
    "array_reduce_context_error": 'export function collect(values: readonly number[]): void {\n'
                                  '    values.reduce((total, value, index) => {\n'
                                  '        const wrongTotal: number = total;\n'
                                  '        const wrongValue: string = value;\n'
                                  '        const wrongIndex: string = index;\n'
                                  '        return total;\n'
                                  '    }, "");\n'
                                  '}\n',
    "multiline_bitwise_diagnostic_locations": 'export const prefix = "🌱", result = true <<\r\n'
                                              '    missing;\r\n',
    "array_property_callback_context": 'interface Options { nested: { items: ReadonlyArray<number> }; }\n'
                                       'export function run(options: Options): void {\n'
                                       '    options.nested.items.forEach((item, index) => {\n'
                                       '        const wrong: string = item + index;\n'
                                       '    });\n'
                                       '}\n',
    "array_callback_context": 'export function sum(values: readonly number[]) {\n'
                              '    return values.map((value, index) => value + index);\n'
                              '}\n'
                              'const labels: ReadonlyArray<string> = ["goose"];\n'
                              'export const long = labels.filter(label => label.length > 2);\n'
                              'export const doubled = [1, 2].map(value => value * 2);\n',
    "array_callback_chains":
        'export function chain(values: string[]) {\n'
        '    const copied = [...values].slice().sort((left, right) => left.localeCompare(right));\n'
        '    return copied.filter(value => value.length > 0).map(value => value.length).map((size, index) => size + index);\n'
        '}\n',
    "array_callback_chain_type_error":
        'export function chain(values: string[]) {\n'
        '    values.slice().sort((left, right) => {\n'
        '        const wrong: number = right;\n'
        '        return left.localeCompare(right);\n'
        '    }).map<number>(value => value.length).forEach(value => {\n'
        '        const wrong: string = value;\n'
        '    });\n'
        '}\n',
    "array_callback_from_returns":
        'type Names = readonly string[];\n'
        'interface Provider { names(): Names; }\n'
        'type Source = Provider;\n'
        'declare function list(): number[];\n'
        'declare function load(): Promise<Names>;\n'
        'export async function run(provider: Source, read: () => Names) {\n'
        '    list().forEach(value => { const wrong: string = value; });\n'
        '    provider.names().forEach(value => { const wrong: number = value; });\n'
        '    read().forEach(value => { const wrong: number = value; });\n'
        '    (await load()).forEach(value => { const wrong: number = value; });\n'
        '}\n',
    "array_callback_from_returned_object_fields":
        'import type { Unavailable } from "missing-schema";\n'
        'function entries() { const values = [1, 2]; return { rows: values }; }\n'
        'export function run(flag: boolean) {\n'
        '    function build() {\n'
        '        if (flag) return { rows: [3] };\n'
        '        return entries();\n'
        '    }\n'
        '    const { rows: numbers } = build();\n'
        '    numbers.forEach(value => { const wrong: string = value; });\n'
        '    const view = build();\n'
        '    view["rows"].forEach(value => { const wrong: string = value; });\n'
        '    const labels = () => ({ items: ["start"] });\n'
        '    labels().items.map(value => { const wrong: number = value; });\n'
        '    const opaque = { rows: [1] } satisfies Unavailable;\n'
        '    opaque.rows.map(value => value);\n'
        '}\n'
        'async function fetchRows() { return { rows: [true] }; }\n'
        'async function check() {\n'
        '    const { rows } = await fetchRows();\n'
        '    rows.forEach(value => { const wrong: string = value; });\n'
        '}\n'
        'const cycle = { rows: cycle.rows };\n'
        'cycle.rows.map(value => value);\n'
        'function forward() { return recursive(); }\n'
        'function recursive() { return { rows: forward().rows }; }\n'
        'forward().rows.map(value => value);\n',
    "array_callback_standard_factories":
        'export function run(text: string) {\n'
        '    Array.from(text, (character, index) => {\n'
        '        const wrongCharacter: number = character;\n'
        '        const wrongIndex: string = index;\n'
        '        return character;\n'
        '    });\n'
        '    Array.from<number, string>([1], value => String(value)).forEach(value => {\n'
        '        const wrongResult: number = value;\n'
        '    });\n'
        '    Object.keys({ a: 1 }).forEach(key => { const wrong: number = key; });\n'
        '    text.split(",").forEach(part => { const wrong: number = part; });\n'
        '}\n'
        'export function shadow(Array: any) { Array.from("s", value => value); }\n',
    "array_callback_string_results":
        'export function run(entry: { message: string; optional?: string }, unchecked: any) {\n'
        '    const body = entry.message.slice(1).trim();\n'
        '    const lines = body.split("\\n");\n'
        '    lines.forEach(line => { const wrong: number = line; });\n'
        '    (entry.message.match(/x+/g) ?? []).map(match => { const wrong: number = match; });\n'
        '    entry.optional?.trim().split(",").map(part => { const wrong: number = part; });\n'
        '    body.replace(/(x)/, (whole, capture, offset, input) => {\n'
        '        const wrong: number = whole;\n'
        '        const allowed: number = capture;\n'
        '        return input + offset;\n'
        '    });\n'
        '    unchecked.slice(1).split(",").map(part => part);\n'
        '}\n',
    "string_uri_functions":
        'export const wrong: number = encodeURIComponent(1);\n'
        'decodeURIComponent("%20").replace(/x/g, match => {const bad: boolean = match; return match;});\n'
        'encodeURI("a b").split("/").forEach(part => {const bad: number = part;});\n'
        'const escaped = escape("a b"); const wrongEscape: number = unescape(escaped);\n'
        'const wrongGlobal: number = globalThis["encodeURIComponent"](false);\n'
        'globalThis.decodeURI("x").replace(/x/, match => {const bad: number = match; return match;});\n'
        'export function edit(text: string) {\n'
        '  let value = text.replace(/x/g, "");\n'
        '  value = value.replace(/y/g, match=>{const bad: number=match; return match;});\n'
        '  const wrong: boolean=value;\n'
        '}\n'
        'decodeURI(3); encodeURI(); encodeURIComponent<string>("a");\n'
        'export function shadow(encodeURIComponent: any) {encodeURIComponent(1).replace(/x/, v=>v);}\n'
        'export function fake(globalThis: { decodeURI(v: string): number }) {const bad: boolean=globalThis.decodeURI("x");}\n',
    "array_callback_assertions_and_conditionals":
        'declare const flag: boolean;\n'
        'const names = ["one"] as const;\n'
        'const numbers = [1, 2] satisfies number[];\n'
        'names.forEach(name => { const wrong: number = name; });\n'
        'numbers.forEach(number => { const wrong: string = number; });\n'
        '(flag ? names : ["three"]).forEach(name => { const wrong: number = name; });\n'
        'const optional = flag ? undefined : names;\n'
        'optional?.forEach(word => { const wrong: number = word; });\n'
        'export function nullable(again: boolean, mixed: any) {\n'
        '    const values = flag ? numbers : again ? [4] : null;\n'
        '    if (values === null) return;\n'
        '    values.map(item => item).forEach(item => { const wrong: string = item; });\n'
        '    (flag ? mixed : numbers).map(untyped => untyped);\n'
        '}\n'
        'export function shadow(undefined: any) { (flag ? undefined : numbers).map(untyped => untyped); }\n'
        'const pairs = [["name", 1], ["title", 2]] as const;\n'
        'export const result = pairs.map(([name, count]) => name + count);\n',
    "array_callback_inferred_mapper_results":
        'export function run(values: string[]) {\n'
        '    values.map(value => value).forEach(value => { const wrong: number = value; });\n'
        '    values.map((value, index) => index).forEach(value => { const wrong: string = value; });\n'
        '    values.map(() => 1).forEach(value => { const wrong: string = value; });\n'
        '    values.map((value): boolean => value.length > 0).forEach(value => { const wrong: string = value; });\n'
        '}\n',
    "array_callback_context_error": 'export function wrong(values: number[]): void {\n'
                                    '    values.forEach((value, index) => {\n'
                                    '        const wrongValue: string = value;\n'
                                    '        const wrongIndex: string = index;\n'
                                    '    });\n'
                                    '}\n',
    "generic_method_context_collection":
        'interface Box<T> { value: T }\n'
        'interface Ops {\n'
        '    map<T, U>(box: Box<T>, cb: (v: T) => U): Box<U>;\n'
        '    map<T>(box: Box<T>, cb: (v: T) => any): Box<any>;\n'
        '}\n'
        'declare const ops: Ops, box: Box<number>;\n'
        'ops.map(box, n => n.toFixed());\n'
        'ops.map(box, n => n.toUpperCase());\n',
    "generic_method_context_chain":
        'class Box<T> { value!: T }\n'
        'interface Ops { chain<T, U, V>(box: Box<T>, f: (x: T) => U, g: (y: U) => V): V }\n'
        'declare const ops: Ops;\n'
        'const box = new Box<string>();\n'
        'ops.chain(box, s => { return 1 }, n => n.toFixed());\n'
        'ops.chain(box, s => 2, n => n.toUpperCase());\n',
    "generic_method_context_array":
        'interface Ops {\n'
        '    map<T, U>(a: T[], cb: (v: T) => U): U[];\n'
        '    fold<T, U>(a?: Array<T>, cb?: (x: T) => U): U;\n'
        '}\n'
        'declare const ops: Ops;\n'
        'ops.map([1], n => n.toFixed()); ops.map([1], n => n.toUpperCase());\n'
        'ops.map(null, n => 1); ops.fold(null); ops.fold(); ops.map();\n',
    "tuple_argument_binding_lengths":
        'function f([x, [y]]) {}\n'
        'f([1, ["ok"]]); f([1, ["extra"], true]); f([1]); f([1, 2]);\n'
        'function g([x, [[y]], ...rest]) {}\n'
        'g([1, [[2]], 3]); g([1]); g([1, 2, 3]);\n',
    "tuple_argument_annotation_lengths":
        'function f([x, [[y]]]: [number, string[][]]) {}\n'
        'f([1, [["ok"]]]); f([1, [["extra"]], true]); f([1]);\n'
        'function g(pair: [number, boolean]) {}\n'
        'g([1, true, false]); g([1]); g(["bad", false, 1]);\n',
    "tuple_argument_default_array":
        'function f(values = [null, undefined]) {}\n'
        'f([1, 2]); f([undefined]); f();\n'
        'function g(values = [1, "two"]) {}\n'
        'g([1, true, "three"]); g(["ok"]);\n',
    "tuple_argument_binding_defaults":
        'function f([x, y] = [1, "two"]) {}\n'
        'f(["wrong", 2]); f([1, "ok"]); f();\n'
        'function g([[x], y, [[z, w]]] = [[undefined], undefined, [[undefined, undefined]]]) {}\n'
        'g([["wrong"], 1, [[true, false]]]);\n',
    "destructured_parameter_annotation_aliases":
        'interface Inner { value: number; }\n'
        'type Outer = { nested: Inner };\n'
        'type Pair = readonly [string, number];\n'
        'export function read({ nested: { value } }: Outer) {\n'
        '    const wrong: string = value;\n'
        '}\n'
        'declare function use(callback: (value: Pair) => void): void;\n'
        'use(([, second]) => { const wrong: string = second; });\n',
    "implicit_any_rest_parameters":
        'export function named(...args) {}\n'
        'export const arrow = (...args) => 0;\n'
        'export const destructured = (...[first, second]) => 0;\n'
        'declare function use(callback: (first: number, second: string) => void): void;\n'
        'use((...args) => {});\n'
        'use((first, second, ...rest) => {});\n'
        'declare function empty(callback: () => void): void;\n'
        'empty((...args) => {});\n',
    "implicit_any_destructured_parameters":
        'export const object = ({ a, original: renamed, b = 1, nested: { c }, ...rest }) => 0;\n'
        'export const array = ([a,, b = 1, ...rest]) => 0;\n'
        'export const inferred = ({ a, b = 1 } = { a: 0 }) => 0;\n'
        'export const nested = ({ pair: { a, b = 1 } = { a: 5 }, value: [x] }) => 0;\n'
        'export function named({ a, b = 1, ...rest }) { return 0; }\n'
        'declare function context(callback: (value: { n: number }) => number): number;\n'
        'export const result = context(({ n }) => n);\n',
    "named_object_missing_properties":
        'interface RecordType { value: number; }\n'
        'type ThroughAlias = RecordType;\n'
        'type Payload = { valid: boolean };\n'
        'interface Open { [key: string]: number; }\n'
        'export function read(record: ThroughAlias, payload: Payload, open: Open) {\n'
        '    record.absent;\n'
        '    payload.missing;\n'
        '    record.toString();\n'
        '    open.dynamic;\n'
        '}\n'
        'type List = { names: string[] };\n'
        'export function nested({ names }: List) { return names.map(name => name.length); }\n',
    "readonly_annotated_object_writes":
        'interface Base { readonly count: number; }\n'
        'interface Value extends Base { readonly label?: string; active: boolean; }\n'
        'export function set(value: Value) {\n'
        '    value.count = 1;\n'
        '    value["label"] = "bad";\n'
        '    value.active = true;\n'
        '}\n',
    "numeric_strings_in_object_indices":
        'interface Table { [key: number]: number; [key: string]: string | number; }\n'
        'type Entry = Table["0"];\n'
        'export const wrong: Entry = "bad";\n'
        'export function run(value: Table) {\n'
        '    const integer: string = value["0"];\n'
        '    const fraction: string = value["1.5"];\n'
        '    value["-1"] = "bad";\n'
        '    value["01"] = "valid string key";\n'
        '    value["1.50"] = "valid string key";\n'
        '}\n',
    "inherited_index_signature_precedence":
        'interface Base { readonly exact: number; [i: number]: number; }\n'
        'interface Derived extends Base { [key: string]: number | string; }\n'
        'type Named = Derived["exact"]; type Numeric = Derived[number];\n'
        'export const a: Named = "bad";\n'
        'export const b: Numeric = "bad";\n'
        'export function check(value: Derived, index: number) {\n'
        '    const x: string = value[index];\n'
        '    value[index] = "bad";\n'
        '}\n',
    "inherited_interface_property_types":
        'interface Root { count: number; names: readonly string[]; }\n'
        'interface Other { label: string; }\n'
        'interface Middle extends Root, Other { own: boolean; }\n'
        'interface Leaf extends Middle {}\n'
        'export function run(value: Leaf) {\n'
        '    const wrongCount: string = value.count;\n'
        '    const wrongLabel: number = value.label;\n'
        '    value.names.forEach(name => { const wrongName: number = name; });\n'
        '}\n',
    "annotated_object_property_reads":
        'interface Child { count: number; label: string; }\n'
        'type Parent = { child: Child };\n'
        'export function run(value: Parent) {\n'
        '    const wrong: string = value.child.count;\n'
        '    const wrongLabel: number = value.child.label;\n'
        '}\n',
    "contextual_object_callbacks":
        'interface Options { nested: { run: (input: { value: number }) => number }; }\n'
        'declare function use(options: Options): void;\n'
        'export let assigned: Options = { nested: { run: ({ value }) => value } };\n'
        'assigned = { nested: { run: ({ value }) => value + 1 } };\n'
        'export const checked = ({ nested: { "run": ({ value }) => value } } satisfies Options);\n'
        'use({ nested: { run: ({ value }) => { const wrong: string = value; return value; } } });\n'
        'export function make(): Options { return { nested: { run: ({ value }) => value } }; }\n',
    "contextual_callback_parameters": 'declare function apply(callback: (value: number, label: string) => string): string;\n'
                                      'export const result = apply((value, label) => label + value);\n'
                                      'export const double: (value: number) => number = value => value * 2;\n',
    "contextual_callback_parameter_type_error": 'declare function apply(callback: (value: number) => void): void;\n'
                                               'apply(value => { const wrong: string = value; });\n',
    "contextual_callback_aliases":
        'type Mapper = (value: number) => number;\n'
        'type Transform = (Mapper);\n'
        'type Values = ReadonlyArray<number>;\n'
        'declare const flag: boolean;\n'
        'declare function apply(callback: Transform): number;\n'
        'export const result = apply(value => value * 2);\n'
        'export let transform: Transform = flag ? value => value * 2 : value => value + 1;\n'
        'transform = value => value - 1;\n'
        'export const checked = (value => value * 2) satisfies Transform;\n'
        'export const cast = (value => value * 2) as Transform;\n'
        'export function run(values: Values) {\n'
        '    type Local = Transform;\n'
        '    const mapper: Local = value => value + 1;\n'
        '    return values.map(value => value * 2);\n'
        '}\n',
    "contextual_callback_alias_type_error":
        'type Callback = (value: number) => void;\n'
        'declare function apply(callback: Callback): void;\n'
        'apply(value => { const wrong: string = value; });\n',
    "contextual_nullable_callbacks":
        'type Callback = (value: number) => void;\n'
        'export let callback: Callback | null | undefined = null;\n'
        'callback = value => { const wrong: string = value; };\n'
        'export const inline: null | ((value: string) => void) = value => { const wrong: number = value; };\n'
        'export const ambiguous: Callback | ((value: string) => void) | null = value => {};\n',
    "contextual_promise_callbacks":
        'type Count = Promise<number>;\n'
        'declare function load(): Count;\n'
        'export function run(pending: Count) {\n'
        '    pending.then(value => { const wrong: string = value; });\n'
        '    load().catch(error => { const ignored: string = error; }).then(value => value);\n'
        '    const built = new Promise<string>(resolve => resolve("ok"));\n'
        '    built.then(value => { const wrong: number = value; }, error => error);\n'
        '    Promise.resolve(1).then(value => { const wrong: string = value; });\n'
        '}\n'
        'export function shadow(Promise: any) { Promise.resolve(1).then(value => value); }\n',
    "contextual_local_promise_returns":
        'async function moduleAsync(value: number) { return value; }\n'
        'function moduleForward(flag: boolean, value: number) {\n'
        '    if (flag) return Promise.reject("failed");\n'
        '    return moduleAsync(value);\n'
        '}\n'
        'export function run(flag: boolean, count: number, text: string) {\n'
        '    moduleForward(flag, count).then(value => { const wrong: string = value; });\n'
        '    async function load() { if (flag) return count; return text; }\n'
        '    function forward() {\n'
        '        if (flag) return Promise.resolve(false);\n'
        '        return load();\n'
        '    }\n'
        '    forward().then(value => { const wrong: null = value; });\n'
        '    const tagged = async (): Promise<string> => text;\n'
        '    const alias = tagged;\n'
        '    alias().then(value => { const wrong: number = value; });\n'
        '    (async () => count)().then(value => { const wrong: string = value; });\n'
        '    const direct = () => Promise.resolve(alias());\n'
        '    direct().finally(() => {}).then(value => { const wrong: number = value; });\n'
        '    function recover() {\n'
        '        try { return Promise.resolve(count); }\n'
        '        finally { return Promise.resolve(text); }\n'
        '    }\n'
        '    recover().then(value => { const wrong: number = value; });\n'
        '    function fromSwitch() {\n'
        '        switch (count) {\n'
        '            case 0: return Promise.resolve("zero");\n'
        '            default: return Promise.resolve(count);\n'
        '        }\n'
        '    }\n'
        '    fromSwitch().then(value => { const wrong: boolean = value; });\n'
        '}\n',
    "evolving_nullish_initializers":
        'declare const count: number, text: string;\n'
        'let moduleValue = null;\n'
        'moduleValue = count;\n'
        'export function run(flag: boolean) {\n'
        '    let value = null;\n'
        '    value = count;\n'
        '    const afterFirstWrite: number = value;\n'
        '    if (flag) value = text;\n'
        '    const afterJoin: string | number = value;\n'
        '    const wrong: boolean = value;\n'
        '    let optional = undefined;\n'
        '    optional = text;\n'
        '    const assigned: string = optional;\n'
        '    let declared: null = null;\n'
        '    declared = count;\n'
        '    let asserted = null as null;\n'
        '    asserted = count;\n'
        '}\n',
    "contextual_promise_executor":
        'export const value = new Promise<number>((resolve, reject) => {\n'
        '    if (true) { resolve(1); } else { reject("error"); }\n'
        '});\n'
        'export function local(Promise: any) {\n'
        '    return new Promise(resolve => resolve(1));\n'
        '}\n',
    "standard_library_names": 'type Options = Pick<{ name: string; count: number }, "name">;\n'
                              'export const roots: ReadonlyArray<number> = [Math.sqrt(4)];\n'
                              'export const unique: ReadonlySet<number> = new Set(roots);\n'
                              'export const signal: AbortSignal = new AbortController().signal;\n'
                              'export const parsed: unknown = JSON.parse("{}");\n',
    "closure_binding_ownership": 'export function run(): number {\n'
                                  '    const first = () => { const value = 1; return value; };\n'
                                  '    const second = () => { const value = 2; return value; };\n'
                                  '    const { third = (): number => { const value = 3; return value; } }: { third?: () => number } = {};\n'
                                  '    return first() + second() + third();\n'
                                  '}\n',
    "closure_binding_does_not_escape": 'export function run(): number {\n'
                                        '    const nested = () => { const privateValue = 1; return privateValue; };\n'
                                        '    return privateValue;\n'
                                        '}\n',
    "top_level_await": 'async function ready(): Promise<number> { return 2; }\n'
                        'export const result: number = await ready();\n'
                        'export const value: number = await (1 + 2);\n',
    "top_level_await_in_script": 'const ready = await 1;\n',
    "bigint_literals_and_operators": 'type Negative = -1n;\n'
                                    'export const literal: Negative = -1n;\n'
                                    'export const mask: bigint = 0xffn & 0b1010n;\n'
                                    'export const power: bigint = 2n ** 10n;\n'
                                    'export function update(value: bigint): bigint {\n'
                                    '    value += 1_000n;\n'
                                    '    value <<= 1n;\n'
                                    '    value |= BigInt(3) << 1n;\n'
                                    '    value |= globalThis.BigInt(4);\n'
                                    '    return value++;\n'
                                    '}\n',
    "mixed_literal_overlap":
        'type Flag = "active" | 2 | true;\n'
        'function check(x: Flag, y: string | 1) {\n'
        '  x === "unknown"; 0 === x; x !== false; y === 0;\n'
        '  x === "active"; 2 === x; x !== true; y === 1; y === "unknown";\n'
        '}\n',
    "union_operator_compatibility":
        'type Key = string | number;\n'
        'function check(key: Key, a: string | number, b: boolean | number, n: number | bigint) {\n'
        '  key > 0; a > 0; a < b; a === false; key !== true; a + 0; a + ""; n > 1; n + 1;\n'
        '  if (typeof a === "number") { a > 0; a + 0; }\n'
        '}\n',
    "bigint_operator_errors": 'export const mixed = 1n + 2;\n'
                              'export const unsigned = 1n >>> 2n;\n'
                              'export const conversion: number = BigInt(false);\n'
                              'BigInt(null);\n'
                              'BigInt();\n'
                              'export const unary = +1n;\n',
    "top_level_destructuring": 'const { first: label, nested: { count } } = { first: "ready", nested: { count: 2 } };\n'
                               'export const [head, , tail = 3] = [1, 2], copy: number = count;\n'
                               'let { flag }: { flag: boolean } = { flag: true };\n'
                               'export const summary: string = label + head + tail + flag;\n',
    "top_level_destructuring_inferred_type": 'const { value } = { value: 42 };\n'
                                             'export const wrong: string = value;\n',
    "mapped_types": 'type Source = { alpha: number; beta: string };\n'
                    'export type Copy<T> = { readonly [Key in keyof T]?: T[Key] };\n'
                    'export type Renamed = { -readonly [Key in keyof Source as `field_${Key}`]-?: Source[Key] };\n'
                    'export type Nested<T> = { [Outer in keyof T]: { [Inner in Outer]: T[Outer] } };\n'
                    'export const answer: number = 42;\n',
    "mapped_type_key_scope": 'export type Scoped = { [Key in "a" | "b"]: Key } | Key;\n',
    "global_augmentation_in_script": 'declare global { interface Window { demo: string } }\n',
    "object_call_and_construct_signatures": 'export interface Factory {\n'
                                            '    (value: number): string;\n'
                                            '    new (value: number): { value: number };\n'
                                            '    readonly label: string;\n'
                                            '}\n'
                                            'type Handler = { (value: number): void; label: string };\n'
                                            'export const label: { (): void; label: string }["label"] = "ready";\n',
    "object_call_signature_unknown_type": 'export interface Handler { (value: Missing): void; }\n',
    "bitwise_and_shift_operators": 'type Nested = Readonly<Readonly<number>>;\n'
                                   'export const mask: number = 1 | 2 ^ 3 & 4;\n'
                                   'export const shift: number = 1 + 2 << 3;\n'
                                   'export const unsigned: number = -1 >>> 30;\n'
                                   'export const equality: number = 1 & (2 === 2 ? 1 : 0);\n'
                                   'export function update(value: number): number {\n'
                                   '    value &= 7;\n'
                                   '    value |= 8;\n'
                                   '    value ^= 2;\n'
                                   '    value <<= 2;\n'
                                   '    value >>= 1;\n'
                                   '    return (value >>>= 1);\n'
                                   '}\n',
    "bitwise_and_shift_operand_errors": 'export const bits = true & false;\n'
                                        'export const shift = true << false;\n'
                                        'export function update(value: boolean): void { value ^= false; }\n',
    "block_type_aliases": 'type Item = string;\n'
                          'export function read(): number {\n'
                          '    const value: Item = 3;\n'
                          '    type Item = NumberAlias;\n'
                          '    type NumberAlias = number;\n'
                          '    {\n'
                          '        type Item = boolean;\n'
                          '        const shadow: Item = true;\n'
                          '    }\n'
                          '    return value;\n'
                          '}\n'
                          'export const outside: Item = "text";\n',
    "block_type_alias_errors": 'export function read(): number {\n'
                               '    type Circle = Circle;\n'
                               '    type Duplicate = string;\n'
                               '    type Duplicate = number;\n'
                               '    { type Private = number; }\n'
                               '    const value: Private = 1;\n'
                               '    return value;\n'
                               '}\n',
    "generic_function_expressions": 'export const identity = function named<T>(value: T): T { return value; };\n'
                                    'export const generate = function* <T>(value: T) { yield value; };\n',
    "inline_import_type_missing_module": 'export type Missing = import("./absent").Label;\n',
    "function_overloads": 'export function identity(value: string): string;\n'
                          'export function identity(value: number): number;\n'
                          'export function identity(value: string | number): string | number { return value; }\n'
                          'export const text: string = identity("hello");\n'
                          'export const count: number = identity(3);\n',
    "function_overload_missing_implementation": 'export function missing(value: string): string;\n',
    "tagged_templates": 'declare function tag<T>(strings: readonly string[], value: T): T;\n'
                        'export const raw = String.raw`line\\n${1 + 2}`;\n'
                        'export const value = tag<number>`value=${1}`;\n'
                        'export const chained = String.raw`abc`.length;\n',
    "optional_tagged_template": 'declare const tag: any;\n'
                                'export const result = tag?.raw`literal`;\n',
    "template_literal_types": 'type Shade<T extends string> = `theme-${T}`;\n'
                              'type Palette = `${Shade<"dark">}-${1 | 2}`;\n'
                              'export const palette: Palette = "theme-dark-1";\n'
                              'export const escaped: `\\${literal}` = "${literal}";\n'
                              'export const nested: `${`outer-${"inner"}`}` = "outer-inner";\n',
    "template_literal_type_unknown_name": 'export type Invalid = `theme-${MissingShade}`;\n',
    "exponentiation": 'export const rightAssociative: number = 2 ** 3 ** 2;\n'
                      'export const precedence: number = 2 * 3 ** 2 + (-2) ** -3;\n'
                      'export function square(value: number): number {\n'
                      '    value **= 2;\n'
                      '    return (value **= 2);\n'
                      '}\n',
    "exponentiation_unary_base": 'export const invalid = -2 ** 2;\n'
                                 'export const invalidAwait = async () => await 2 ** 2;\n',
    "exponentiation_operand_errors": 'export const invalid = "text" ** true;\n'
                                     'export const nullish = null ** undefined;\n',
    "generic_arrow_functions": 'export const identity = <T>(value: T): T => value;\n'
                               'export const pair = <T extends number, U = string>(first: T, second: U) => ({ first, second });\n'
                               'export const nested = <T>(first: T) => <U>(second: U) => ({ first, second });\n'
                               'export const promised = async <T,>(value: T): Promise<T> => value;\n',
    "generic_arrow_scope_error": 'export const identity = <T>(value: T): T => value;\n'
                                 'export const outside: T = 1;\n',
    "constructor_parameter_properties": 'export class Base {\n'
                                        '    first = 1;\n'
                                        '    constructor(readonly uri: string, private count: number) {\n'
                                        '        "use strict";\n'
                                        '        this.count += 1;\n'
                                        '    }\n'
                                        '}\n'
                                        'export class Derived extends Base {\n'
                                        '    constructor(public label: string) {\n'
                                        '        const value = label;\n'
                                        '        super(value, 0);\n'
                                        '    }\n'
                                        '}\n'
                                        'export const File = class {\n'
                                        '    constructor(protected readonly uri: string) {}\n'
                                        '};\n',
    "assignment_expressions": 'export function fill(cache: { value?: number }): number {\n'
                              '    return (cache.value ??= 1);\n'
                              '}\n'
                              'export function update(): number {\n'
                              '    let first: number, second: number;\n'
                              '    const result = first = second = 2;\n'
                              '    return first + second + result;\n'
                              '}\n',
    "computed_type_properties": 'const name = "title";\n'
                                'type Shape = { [name]?: number; ["count"]: number; [Symbol.iterator](): void };\n'
                                'export const count: Shape["count"] = 3;\n'
                                'export function marked(value: unknown) {\n'
                                '    const key = Symbol("mark");\n'
                                '    return (item: unknown): item is { [key]: string } => item === value;\n'
                                '}\n',
    "computed_type_property_index_error": 'export const count: { ["count"]: number }["count"] = "wrong";\n',
    "declarations": 'const answer: number = 42;\nlet label: string = "ok"\nvar flag = true\n',
    "definite_assignment_assertions": 'let globalCount!: number;\n'
                                      'const result: number = globalCount;\n'
                                      'class Store { value!: string; }\n'
                                      'function read(): number {\n'
                                      '    let localCount!: number;\n'
                                      '    let finish!: () => void;\n'
                                      '    finish();\n'
                                      '    return localCount;\n'
                                      '}\n',
    "definite_assignment_assertion_errors": 'const missing!: number;\n'
                                            'let initialized!: number = 1;\n'
                                            'function test(): void { let untyped!; }\n',
    "references": "const seed: number = 1;\n"
                  + "".join(f"const value{i}: number = seed;\n" for i in range(40))
                  + "const last: number = value39;\n",
    "reference_errors": "const seed: number = 1;\n"
                        "const wrong: string = seed;\n"
                        "const unknown = missingName;\n",
    "expressions": "const base = 2;\n"
                   "const result: number = (base+3)*4-2%3;\n"
                   'const label: string = "total="+result;\n',
    "expression_errors": 'const bad: number = "value=" + 3;\n'
                         "const unknown = (firstMissing + secondMissing) * 2;\n",
    "operators": "let seed: number = 2;\n"
                 "const flag: boolean = - -seed + 3 >= +seed * 2;\n"
                 "const same: boolean = !flag === false;\n"
                 "const bits: number = ~true;\n",
    "operator_result_types": "let seed: number = 2;\n"
                             "const wrong: number = seed <= 3;\n"
                             "const alsoWrong: string = !seed;\n",
    "numeric_literal_forms": 'const decimal: number = 30_000;\n'
                             'const hex = 0xA_B, binary = 0b1_0, octal = 0o7_1;\n'
                             'const fractional = 1_2.3_4e-5_6;\n'
                             'const formatted = 1_000 .toString();\n'
                             'const sum: number = 1_0 + 2_0;\n'
                             'const zero: number = 0x0 && "unused";\n'
                             'const second: [string, number][0b1] = 3;\n',
    "negative_literal_types": 'type Direction = -1 | 1;\n'
                              'function step(value: number, direction: Direction): number { return value + direction; }\n'
                              'const result = step(3, -1);\n'
                              'function identity<T>(value: T): T { return value; }\n'
                              'const offset = identity<-0x10>(-0x10);\n',
    "void_operator": 'function effect(): number { return 9; }\n'
                     'void effect();\n'
                     'const ignored: undefined = void (effect() + 1);\n',
    "in_operator": 'const entry = { present: true };\n'
                   'const exists: boolean = "present" in entry;\n'
                   'const indexed: boolean = 0 in [42];\n'
                   'const result: boolean = "present" in entry === true;\n',
    "instanceof_operator": 'const items = [1, 2];\n'
                           'const result: boolean = items instanceof Array === true;\n'
                           'try { throw new Error("failed"); } catch (cause) {\n'
                           '    const known: boolean = cause instanceof Error;\n'
                           '}\n',
    "instanceof_operand_errors": 'const primitive = 1 instanceof Error;\n'
                                 'const invalid = {} instanceof null;\n'
                                 'function check(Array: number): boolean { return [] instanceof Array; }\n',
    "in_operator_errors": 'const wrongKey = true in {};\n'
                          'const wrongObject = "x" in 1;\n'
                          'const nullKey = null in {};\n'
                          'function check(key: string | undefined, value: number | undefined, '
                          'other: string | boolean): boolean {\n'
                          '    return key in value || other in {};\n'
                          '}\n',
    "conditionals": 'let n: number = 2;\n'
                    'const choice: number | string = n > 3 ? "high" : n > 1 ? n : 0;\n'
                    'const alias: string | number = choice;\n'
                    'const selected: string | number = "only";\n'
                    'const text: string = selected;\n',
    "conditional_type_error": 'let n: number = 2;\n'
                              'const wrong: boolean = n > 3 ? "high" : 0;\n',
    "aliases": "const Flag: boolean = true;\n"
               'const value: Choice = Flag ? 42 : "off";\n'
               "type Choice = Numeric | LabelText;\n"
               "type Flag = boolean;\n"
               "type Numeric = number;\n"
               "type LabelText = string;\n"
               "const selected: Flag = Flag;\n",
    "literal_type_syntax": 'type AppVariant = "development" | "preview" | "production";\n'
                           'const variant: AppVariant = "preview";\n'
                           'const responseCode: 200 | 404 = 200;\n'
                           'const enabled: true | false = false;\n',
    "property_access": 'const label = "goose";\n'
                       'const width: number = label . length;\n'
                       'label.toUpperCase().toLowerCase();\n'
                       'function size(text: string): number { return text.length; }\n',
    "property_receiver_error": 'missingReceiver.property();\n'
                               'const wrong: string = "goose".length;\n',
    "optional_chaining": 'function width(text: string | undefined): number | undefined {\n'
                         '  return text?.length;\n'
                         '}\n'
                         'const first: string = "goose"[0];\n'
                         'const method = "goose"?.trim?.();\n'
                         'const element = "goose"?.[0];\n'
                         'const fraction = true?.5:0;\n',
    "regexp_literals": r'const regexMatch = /[a-z/]+\/end/gi.test("abc/end");' "\n"
                       'const startsWithEquals = /=/;\n'
                       'const quotient = 12 / 3;\n',
    "arrows_and_templates": 'const prefix = "../";\n'
                            'const resolve = (prefix: string, name: string) => `${prefix}${name}`;\n'
                            'const factory = () => (name: string) => `${prefix}${`/${name}`}`;\n'
                            'const value: string = `sum: ${1+2}`;\n',
    "arrow_errors": 'const implicit = item => item;\n'
                    'const invalid = (item: MissingType) => `${item}${missingValue}`;\n',
    "arrow_blocks_and_defaults": 'const format = (base: number, suffix?: string, offset = 1): string => {\n'
                                '    const value: number = base + offset;\n'
                                '    if (suffix === undefined) return `${value}`;\n'
                                '    return `${value}${suffix}`;\n'
                                '};\n'
                                'const converted: number = (1 as number) + 2;\n'
                                'const displayed = (1 as number).toString();\n',
    "arrow_block_return_error": 'const read = (input: number): string => { return input; };\n',
    "function_expressions": 'const walk = function again({ count }: { count: number }): number {\n'
                            '    if (count > 0) return again({ count: count - 1 });\n'
                            '    return count;\n'
                            '};\n'
                            'const get = (function (value: number): number { return value; })(1);\n',
    "nested_function_declarations": 'function outer(seed: number): number {\n'
                                    '    const first = add(1);\n'
                                    '    function add(offset: number): number { return seed + offset; }\n'
                                    '    async function load(value: number): Promise<number> { return await value; }\n'
                                    '    load(first);\n'
                                    '    return first;\n'
                                    '}\n',
    "async_methods_and_delete": 'const store: { value?: number } = { value: 1 };\n'
                                'const removed: boolean = delete store.value;\n'
                                'const tools = {\n'
                                '    async read(): Promise<number> { return await 1; },\n'
                                '};\n',
    "delete_property_references":
        'declare const item: { required: string; optional?: string; maybe: string | undefined; readonly locked?: string };\n'
        'declare const indexed: { [key: string]: string | undefined };\n'
        'delete item.required;\n'
        'delete (item["required"]);\n'
        'delete item.optional;\n'
        'delete item.maybe;\n'
        'delete item.locked;\n'
        'delete indexed.implicit;\n'
        'delete (item);\n',
    "nested_function_scope_errors": 'function outer(): void {\n'
                                    '    function inside(): number { return "wrong"; }\n'
                                    '}\n'
                                    'inside();\n',
    "function_expression_errors": 'const read = function inside(value: number): string { return value; };\n'
                                  'inside(1);\n',
    "named_default_parameters": 'import { read } from "./dep";\n'
                                'function local(seed = 1, suffix?: string): number { return seed; }\n'
                                'export const one: number = read();\n'
                                'export const two: number = local(undefined, "ok");\n',
    "named_default_parameter_errors": 'function check(value: number = "wrong", label?: string): void {}\n'
                                      'check(1, "ok", 2);\n',
    "rest_parameters_and_spread": 'import { sum } from "./dep";\n'
                                  'export const direct: number = sum(1, 2, 3);\n'
                                  'export const spread = (...values: number[]) => sum(0, ...values);\n'
                                  'export const forwarded = function (...values: number[]) { return sum(0, ...values); };\n',
    "rest_parameter_errors": 'function sum(seed: number, ...values: number[]): number { return seed; }\n'
                             'sum();\n'
                             'let wrong: string = "wrong";\n'
                             'sum(0, 1, wrong);\n',
    "named_destructured_parameters": 'function read({ item: [label], ...rest }: { item: [string]; extra: number }, '
                                     '[count]: [number]): string {\n'
                                     '    const size: number = count + label.length;\n'
                                     '    return label + size;\n'
                                     '}\n',
    "named_destructured_parameter_errors": 'function check({ value }: { value: number }): string { return value; }\n'
                                           'function missing([item]): void { item; }\n',
    "arrow_array_bindings": 'const display = ([name, , [light, dark]]: [string, number, [string, string]]): string =>\n'
                            '    `${name}:${light}/${dark}`;\n'
                            'const first = ([head, ...tail]: number[]): number => head;\n',
    "arrow_array_binding_error": 'const read = ([[numberValue]]: [[number]]): string => { return numberValue; };\n',
    "arrow_object_bindings": 'const render = ({ title: name, pair: [left, right], ...rest }: '
                             '{ title: string; pair: [number, number] }): string => '
                             '`${name}: ${left + right}`;\n',
    "arrow_object_binding_error": 'const read = ({ info: { count } }: { info: { count: number } }): string => '
                                   '{ return count; };\n',
    "top_level_control": 'const enabled: boolean = true;\n'
                         'if (enabled) {\n'
                         '    const message: string = "unavailable";\n'
                         '    throw new Error(message);\n'
                         '}\n'
                         'function fail(): number { throw new Error("failure"); }\n'
                         'const problem = new Error;\n',
    "throw_operand_error": 'if (true) { throw new Error(missingMessage); }\n',
    "generic_constructor_arguments": 'const nested = new Map<string, Map<string, string>>();\n'
                                     'const ordered: boolean = 1 < 2 && 3 > 2;\n',
    "explicit_type_argument_errors": 'function id(value: number): number { return value; }\n'
                                      'const value = id<number>(1);\n'
                                      'const map = new Map<string>();\n'
                                      'const unknown = id<MissingType>(1);\n',
    "generic_declarations": 'type Pair<T, U = T> = readonly [T, U];\n'
                            'interface Box<T> { value: T; }\n'
                            'export function identity<T extends string | number>(value: T): T { return value; }\n'
                            'export const result = identity<number>(1);\n',
    "generic_declaration_scope": 'function check<T extends MissingType>(value: T): T { return value; }\n'
                                 'type Outside = T;\n',
    "class_declarations": 'class Base<T> {}\n'
                          'export class Child extends Base<number> {\n'
                          '    private readonly value: number = 2;\n'
                          '    static getValue(): number { return 3; }\n'
                          '    read({ offset }: { offset: number }): number { return this.value + offset; }\n'
                          '}\n',
    "class_member_errors": 'class Reader {\n'
                           '    private value: number = "wrong";\n'
                           '    read(): number { return "wrong"; }\n'
                           '}\n',
    "class_factory_heritage": 'class Base { read(): number { return 1; } }\n'
                              'interface Readable { read(): number; }\n'
                              'function factory<T>(): (name: string) => typeof Base {\n'
                              '    return (name: string) => Base;\n'
                              '}\n'
                              'export class Derived extends factory<Derived>()("derived") implements Readable {}\n'
                              'declare function configure(run: (name: string) => string): typeof Base;\n'
                              'export class Configured extends configure(name => { const label = name; return label; }) {}\n',
    "polymorphic_this_type": 'interface Model { key: string; reference: this["key"]; self(): this; '
                             'nested: { value: this }; callback: (x: this) => this }\n'
                             'class Item { identity(): this { return this; } static invalid(): this { throw 1; } }\n'
                             'type Invalid = this;\n',
    "class_invalid_heritage": 'const base: number = 1;\nclass Child extends base {}\n',
    "block_class_declarations": 'function factory() {\n'
                                '    class Local {\n'
                                '        private current: number = 1;\n'
                                '        get value(): number { return this.current; }\n'
                                '        set value(next: number) { this.current = next; }\n'
                                '    }\n'
                                '    return Local;\n'
                                '}\n',
    "block_class_type_scope":
        'type Shadowed = number;\n'
        'function factory() {\n'
        '    const before: Local[] = [];\n'
        '    class Local {}\n'
        '    class Shadowed { value = 1; }\n'
        '    const typed: Shadowed = new Shadowed();\n'
        '    { class Inner {} const inside: Inner[] = []; }\n'
        '    const outside: Inner[] = [];\n'
        '}\n'
        'const outside: Local[] = [];\n',
    "block_class_scope": 'function factory(): void { class Local {} }\n'
                         'const missing = Local;\n',
    "class_expressions_and_object_accessors": 'class Base {}\n'
                                              'export const fixture = {\n'
                                              '    File: class extends Base {\n'
                                              '        readonly uri: string = "test";\n'
                                              '        read(): string { return this.uri; }\n'
                                              '    },\n'
                                              '    get document(): string { return "cache"; },\n'
                                              '    set document(value: string) { value; },\n'
                                              '    ready(): boolean { return true; },\n'
                                              '};\n'
                                              'const Named = class Internal {};\n',
    "try_statements": 'function read(input: number): number {\n'
                      '    let result: number = 0;\n'
                      '    try {\n'
                      '        if (input < 0) throw input;\n'
                      '        result = input;\n'
                      '    } catch (caught: unknown) {\n'
                      '        result = typeof caught === "number" ? 1 : 0;\n'
                      '    } finally {\n'
                      '        result += 1;\n'
                      '    }\n'
                      '    return result;\n'
                      '}\n'
                      'try { throw 1; } catch { }\n',
    "catch_annotation_error": 'try { throw 1; } catch (error: number) { error; }\n',
    "catch_binding_patterns": (
        'try {} catch (error) { console.log(error.message); }\n'
        'try {} catch (error) { if (error instanceof Error === false || error.message) {} }\n'
        'try {} catch (error) { if (true === (error instanceof Error)) { error.message; } }\n'
        'try {} catch (error) { if (error instanceof Error === false) { error.message; } }\n'
        'try {} catch ({a: x, ...rest}) { x; rest; }\n'
        'try {} catch ([a, b]) { a; b; }\n'
        'try {} catch ({}) {}\n'
        'try {} catch ({a}: number) { a; }\n'
        'try {} catch ({nested: [x]}: any) { x; }\n'
    ),
    "setter_signature_binding_patterns": (
        "interface Named { name: string }\n"
        "interface Access {\n"
        "  get entry(): Named; set entry({ name: alias }: Named);\n"
        "  set source({ name: used }: Named & { saved: typeof used });\n"
        "  set pair([x, y]: [string]); set other({ missing }: Named);\n"
        "  set implicit({ value }); set optional([item]);\n"
        "}\n"
        "type Extra = { set ['key']({ name: renamed }: Named) };\n"
    ),
    "ambient_binding_patterns": (
        'declare var [a,b]; declare var {c,d};\n'
        'declare const {label}: {label:string};\n'
        'declare const [x,y]: [number,string];\n'
        'const wrong: number = label; const bad: string = x;\n'
    ),
    "empty_binding_patterns": (
        'function run(value: any) { var {} = value, [] = value; let {} = value; const { x: {} } = value; }\n'
    ),
    "default_interface_optional_call": (
        'export default interface Example { (a: number): typeof a\n    <T>(): T; }\n'
        'declare const example: Example | undefined;\n'
        'example<string>?.();\n'
    ),
    "finally_definite_assignment": 'function read(): number {\n'
                                   '    let result: number;\n'
                                   '    try { result = 1; } finally { result += 1; }\n'
                                   '    return result;\n'
                                   '}\n',
    "top_level_return_error": 'if (true) { return 1; }\n',
    "object_literals": 'const count = 5;\n'
                       'const key = "computed";\n'
                       'const base = { count, "name": "goose", 2: true, };\n'
                       'const config = {\n'
                       '    ...base,\n'
                       '    [key]: { active: true },\n'
                       '} as const;\n'
                       'const mixed = { count,\n'
                       '    nested: { value: true } };\n'
                       'function check(flag: boolean): void {\n'
                       '    const local = {\n'
                       '        flag,\n'
                       '        config\n'
                       '    };\n'
                       '}\n',
    "object_expression_errors": 'const invalid = { [missingKey]: missingValue };\n',
    "local_object_bindings": 'function label(): string {\n'
                             '    const { text, pair: { key: nested }, ...rest } = '
                             '{ text: "goose", pair: { key: "compiler" }, extra: 1 };\n'
                             '    return text + nested;\n'
                             '}\n',
    "local_object_binding_errors": 'function check(): void {\n'
                                    '    const { score: bound } = { score: 1 };\n'
                                    '    const invalid: string = bound;\n'
                                    '    bound = 2;\n'
                                    '}\n',
    "local_array_bindings": 'function collect(): string {\n'
                            '    const [first, , { name: last }, ...rest]: [string, number, { name: string }, number] = '
                            '["goose", 1, { name: "compiler" }, 2];\n'
                            '    for (let [count] = [0]; count < 1; count++) {}\n'
                            '    return first + last;\n'
                            '}\n',
    "local_array_binding_error": 'function check(): void {\n'
                                  '    const [value] = [42];\n'
                                  '    const wrong: string = value;\n'
                                  '}\n',
    "binding_defaults": 'function read({ value = 1, label: text = "x" }: '
                        '{ value?: number; label?: string }): string { return text + value; }\n'
                        'function fallback(): string { const [value = "ok"] = [undefined]; return value; }\n'
                        'const arrow = ({ value = 2 }: { value?: number }): number => value;\n',
    "binding_default_name_error": 'function read({ value = missingValue }: { value?: number }): number { return value; }\n',
    "property_assignments": 'const counter = { value: 1 };\n'
                            'counter.value = 2;\n'
                            'counter["value"] += 3;\n'
                            '++counter.value;\n'
                            'counter["value"]--;\n',
    "logical_assignments_and_postfix": 'let nextKey = 1;\n'
                                       'const ref = { current: undefined as number | undefined };\n'
                                       'ref.current ??= nextKey++;\n'
                                       'let label: string = "";\n'
                                       'label ||= "goose";\n'
                                       'label &&= "compiler";\n'
                                       'const old: number = nextKey++;\n',
    "postfix_update_errors": 'const fixed: number = 1;\n'
                             'const old = fixed++;\n'
                             'let label: string = "goose";\n'
                             'const invalid = label++;\n',
    "prefix_update_expressions": 'let sequence: number = 0;\n'
                                 'function format(value: number): number { return value; }\n'
                                 'const label = `item-${format(++sequence)}`;\n'
                                 'const next: number = + ++sequence;\n'
                                 'const value: number = --sequence + 1;\n',
    "prefix_update_errors": 'const fixed: number = 1;\n'
                            'const updated = ++fixed;\n'
                            'let label: string = "goose";\n'
                            'const invalid = --label;\n',
    "property_assignment_errors": 'let text = "goose";\n'
                                  'text.length = 2;\n'
                                  'text[0] = "g";\n'
                                  'text?.length = 2;\n'
                                  '++text?.length;\n'
                                  'missingReceiver[missingKey] = missingValue;\n',
    "non_null_assertions": 'function width(text: string | undefined): number {\n'
                           '    return text!.length;\n'
                           '}\n'
                           'const rendered = 1!.toString();\n'
                           'const measured = width!(undefined);\n',
    "non_null_assertion_scope": 'function read(text: string | undefined): string {\n'
                                '    const valid: string = text!;\n'
                                '    const invalid: string = text;\n'
                                '    return valid;\n'
                                '}\n',
    "array_literals": 'const values = [1,, 2,];\n'
                      'const all = [0, ...values];\n'
                      'const mixed = [1,\n'
                      '    { key: "value" },\n'
                      '];\n'
                      'const holes = [,,];\n',
    "array_expression_error": 'const values = [...missingValues];\n',
    "compound_type_annotations": 'type Entry = (number | string)[][number];\n'
                                 'type LabelText = NonNullable<NonNullable<string | null> | undefined>;\n'
                                 'type Nested = Nested[];\n'
                                 'const label: LabelText = "goose";\n'
                                 'const entry: Entry = 1;\n'
                                 'const nested: Nested = [[]];\n',
    "compound_type_errors": 'const item: number[][number] = "wrong";\n'
                            'const label: NonNullable<string | undefined> = 42;\n'
                            'type MissingIndex = NonNullable<MissingType["field"]>[number];\n',
    "type_queries": 'let baseline: number = 1;\n'
                    'let copy: typeof baseline = 2;\n'
                    'const catalog = { group: { active: true }, 1: "one" };\n'
                    'const groupKey: keyof typeof catalog = "group";\n'
                    'const numericKey: keyof typeof catalog = 1;\n'
                    'const enabled: typeof catalog.group.active = true;\n',
    "type_query_errors": 'let baseline: number = 1;\n'
                         'const wrong: typeof baseline = "wrong";\n'
                         'type Missing = typeof missingValue;\n',
    "instantiated_type_queries": 'function identity<T>(value: T): T { return value; }\n'
                                 'function read(): number { return 1; }\n'
                                 'const valid: ReturnType<typeof identity<number>> = 1;\n'
                                 'const other: ReturnType<typeof read> = 2;\n',
    "instantiated_type_query_errors": 'function identity<T>(value: T): T { return value; }\n'
                                      'const wrong: ReturnType<typeof identity<number>> = "wrong";\n'
                                      'type Missing = ReturnType<typeof identity<MissingType>>;\n',
    "interfaces_and_tuples": 'interface Base { readonly active: boolean; }\n'
                             'export interface Options extends Base {\n'
                             '    name?: string;\n'
                             '    themes: readonly ["light", "dark"];\n'
                             '    self?: Options;\n'
                             '}\n'
                             'export const dimensions: [number, number] = [20, 40];\n',
    "interface_type_errors": 'interface Options { value: [MissingType, string]; }\n',
    "function_types_readonly_arrays": 'type Options = {\n'
                                      '    values: readonly (number | string)[];\n'
                                      '    action: (open: () => void, label?: string) => number | string;\n'
                                      '};\n'
                                      'export const options: Options = { values: [1], action: () => 1 };\n',
    "function_type_name_errors": 'type Handler = (...items: readonly MissingItem[]) => MissingResult;\n',
    "readonly_object_arrays": 'interface Options<T extends string | number> {\n'
                              '    items: readonly { value: T; label?: string }[];\n'
                              '}\n'
                              'export const options: Options<number> = { items: [{ value: 1 }] };\n',
    "readonly_modifier_errors": 'type Invalid = readonly { value: number };\n'
                                'type InvalidIndex = readonly number[][number];\n',
    "method_signatures": 'interface Module { dismiss?(identifier: string): Promise<void>; }\n'
                         'type Native = Readonly<{ present(path: string, label?: string): Promise<void> }>;\n'
                         'function accept(value: Native): void {}\n'
                         'accept({ present: async () => {} });\n',
    "method_signature_errors": 'interface Module { run(...items: MissingItem[]): MissingResult; }\n',
    "labeled_tuple_types": 'const palette: Readonly<Record<string, readonly [light: string, dark: string]>> = {\n'
                           '    primary: ["white", "black"],\n'
                           '};\n'
                           'const label: [id: number, text: string][1] = "goose";\n'
                           'const absent: [text?: string][0] = undefined;\n'
                           'const rest: [name: string, ...values: number[]][number] = 42;\n',
    "tuple_index_errors": 'const wrong: [id: number, label: string][0] = "wrong";\n'
                          'type Invalid = readonly [id: number][0];\n',
    "object_and_intersection_types": 'interface Base { name: string; }\n'
                                     'type Options = Base & { readonly active?: boolean };\n'
                                     'const settings: Options = { name: "goose", active: true };\n'
                                     'const id: { payload: number }["payload"] = 2;\n'
                                     'const label: number & string | boolean = true;\n',
    "satisfies_operator": 'const count = 1 satisfies number | string;\n'
                          'const exact: number = count;\n'
                          'const labels = { first: "goose" } satisfies Partial<Record<string, string>>;\n'
                          'type Keys =\n    | keyof typeof labels\n    | number;\n'
                          'const key: Keys = "first";\n',
    "satisfies_errors": 'const bad = 1 satisfies string;\n'
                        'const missing = "ok" satisfies MissingType;\n',
    "angle_bracket_assertions":
        'const text: string = <string>"goose";\n'
        'const selected = text ? < | string | number >text : 0;\n'
        'const matrix = <Array<Array<string>>>[[text]];\n'
        'const tuple = <const>[text, 1];\n'
        'const sum = <number>-tuple[1] + 1;\n'
        'const power = (<number>2) ** 3;\n',
    "angle_bracket_assertion_exponent_error": 'const power = <number>2 ** 3;\n',
    "new_target":
        'function getTarget() {\n'
        '    return () => new.target;\n'
        '}\n'
        'class Derived extends Error {\n'
        '    constructor() {\n'
        '        super();\n'
        '        Object.setPrototypeOf(this, new.target.prototype);\n'
        '    }\n'
        '}\n',
    "new_target_scope_error": 'const invalid = () => new.target;\n',
    "type_as_value_and_alias":
        'type Value<T> = T;\n'
        'let type: Value<string> = "first";\n'
        'type = "second";\n'
        'function replace(type: string): string {\n'
        '    type Alias = string;\n'
        '    const replacement: Alias = "third";\n'
        '    if (type) type = replacement;\n'
        '    return type;\n'
        '}\n',
    "type_predicates": 'function isString(value: string | number): value is string {\n'
                       '    return typeof value === "string";\n'
                       '}\n'
                       'function width(value: string | number): number {\n'
                       '    if (isString(value)) return value.length;\n'
                       '    return value;\n'
                       '}\n',
    "type_predicate_errors": 'function bad(value: string | number): missing is string { return true; }\n'
                             'function wrong(value: string | number): value is string { return 1; }\n',
    "arrow_type_predicates": 'const isString = (value: string | number): value is string => typeof value === "string";\n'
                             'function width(value: string | number): number {\n'
                             '    if (isString(value)) return value.length;\n'
                             '    return value;\n'
                             '}\n',
    "arrow_type_predicate_errors": 'const bad = (value: string | number): missing is string => true;\n'
                                   'const wrong = (value: string | number): value is string => 1;\n',
    "intersection_type_errors": 'let value: number = 1;\n'
                                'const impossible: number & string = value;\n'
                                'const wrong: { payload: number }["payload"] = "wrong";\n'
                                'type Options = { field: MissingType } & { active?: boolean };\n',
    "switch_control": 'function variant(value: string | undefined): string {\n'
                      '    switch (value) {\n'
                      '        case "development":\n'
                      '        case "preview": return value;\n'
                      '        default: return "production";\n'
                      '    }\n'
                      '}\n'
                      'function select(value: number): number {\n'
                      '    let result: number;\n'
                      '    switch (value) {\n'
                      '        case 1:\n'
                      '            result = 2;\n'
                      '            break;\n'
                      '        default: result = 0;\n'
                      '    }\n'
                      '    return result;\n'
                      '}\n',
    "switch_exhaustive_literal_types":
        'type Label = "start" | "stop";\n'
        'type Value = { kind: Label } | { kind: "pause"; duration: number };\n'
        'function complete(value: Value): number {\n'
        '    switch (value["kind"]) {\n'
        '        case "start": case "stop": return 0;\n'
        '        case "pause": return value.duration;\n'
        '    }\n'
        '}\n'
        'function partial(value: Value): number {\n'
        '    switch (value.kind) { case "start": case "stop": return 0; }\n'
        '}\n'
        'function canBreak(value: Label): number {\n'
        '    switch (value) { case "start": break; case "stop": return 0; }\n'
        '}\n'
        'function assignments(value: Label): number {\n'
        '    let result: number;\n'
        '    switch (value) { case "start": result = 1; break; case "stop": result = 2; }\n'
        '    return result;\n'
        '}\n'
        'function optional(value?: Label): number {\n'
        '    switch (value) { case "start": case "stop": return 0; }\n'
        '}\n'
        'function coversOptional(value?: Label): number {\n'
        '    switch (value) { case "start": case "stop": case undefined: return 0; }\n'
        '}\n'
        'function coversBoolean(value: { flag?: boolean }): number {\n'
        '    switch (value.flag) { case true: case false: case undefined: return 0; }\n'
        '}\n'
        'function shadow(value: "start" | undefined, undefined: string): number {\n'
        '    switch (value) { case "start": case undefined: return 0; }\n'
        '}\n',
    "switch_annotated_function_results":
        'type Mode = "ready" | "waiting";\n'
        'declare function mode(): Mode | undefined;\n'
        'declare function record(): { kind: Mode };\n'
        'function complete(): number {\n'
        '    switch (mode()) { case "ready": case "waiting": case undefined: return 1; }\n'
        '}\n'
        'function discriminate(): number {\n'
        '    switch (record()["kind"]) { case "ready": case "waiting": return 1; }\n'
        '}\n'
        'function incomplete(): number {\n'
        '    switch (mode()) { case "ready": case "waiting": return 1; }\n'
        '}\n'
        'function shadows(mode: () => string): number {\n'
        '    switch (mode()) { case "ready": case "waiting": case undefined: return 1; }\n'
        '}\n',
    "switch_inferred_bindings_and_class_properties":
        'type Mode = "ready" | "waiting";\n'
        'declare function configured(): { mode: Mode };\n'
        'function read(): number {\n'
        '    const record = configured();\n'
        '    switch (record.mode) { case "ready": case "waiting": return 1; }\n'
        '}\n'
        'function asserted(value: unknown): number {\n'
        '    const mode = value as Mode;\n'
        '    switch (mode) { case "ready": case "waiting": return 0; }\n'
        '}\n'
        'class Settings {\n'
        '    mode: Mode = "ready";\n'
        '    optional?: Mode;\n'
        '    get status(): number {\n'
        '        switch (this.mode) { case "ready": case "waiting": return 1; }\n'
        '    }\n'
        '    get incomplete(): number {\n'
        '        switch (this.optional) { case "ready": case "waiting": return 1; }\n'
        '    }\n'
        '}\n',
    "switch_indexed_literals":
        'declare function unreachable(value: never): never;\n'
        'function select(i: number) {\n'
        '    const value = ["start" as const, "stop" as const][i];\n'
        '    switch (value) { case "start": case "stop": return; default: unreachable(value); }\n'
        '}\n'
        'function widened(i: number): number {\n'
        '    const value = ["start"][i];\n'
        '    switch (value) { case "start": return 1; }\n'
        '}\n',
    "switch_exhaustive_const_tuple":
        'const modes = ["start", "stop"] as const;\n'
        'type Mode = (typeof modes)[number];\n'
        'function complete(mode: Mode): { ok: boolean } {\n'
        '    switch (mode) { case "start": case "stop": return { ok: true }; }\n'
        '}\n'
        'function partial(mode: Mode): { ok: boolean } {\n'
        '    switch (mode) { case "start": return { ok: true }; }\n'
        '}\n'
        'const options = ["start", "stop"] as const;\n'
        'function shadowed(options: string[], mode: (typeof options)[number]): number {\n'
        '    switch (mode) { case "start": case "stop": return 0; }\n'
        '}\n',
    "switch_loop_jumps": 'function count(initial: number): number {\n'
                         '    let n: number = initial;\n'
                         '    while (n > 0) {\n'
                         '        switch (n) {\n'
                         '            case 1:\n'
                         '                n--;\n'
                         '                continue;\n'
                         '            default: break;\n'
                         '        }\n'
                         '        n--;\n'
                         '    }\n'
                         '    return n;\n'
                         '}\n',
    "for_of_loops": 'for (const [label,, count,] of [["first", true, 1], ["other", false, 2]] as const) {\n'
                    '    const width: number = label.length;\n'
                    '    const sum: number = count + width;\n'
                    '    if (sum > 3) continue;\n'
                    '    break;\n'
                    '}\n'
                    'for (let value of "goose") { value += "!"; }\n',
    "for_of_binding_errors": 'for (const value of [1, 2]) {\n'
                             '    const invalid: string = value;\n'
                             '    value = 0;\n'
                             '}\n',
    "for_of_object_bindings": 'for (const { key: label, pair: [left, right] } of '
                              '[{ key: "name", pair: [1, 2] }] as const) {\n'
                              '    const result: string = label + (left + right);\n'
                              '}\n'
                              'for (let { count } = { count: 0 }; count < 1; count++) {}\n',
    "for_of_object_binding_error": 'for (const { count } of [{ count: 1 }, { count: 2 }]) {\n'
                                   '    const wrong: string = count;\n'
                                   '}\n',
    "alias_errors": "type Choice = Missing | number;\n"
                    "const value: Choice = 1;\n"
                    "const other: MissingAgain = 2;\n",
    "circular_aliases": "type Entry = Alpha;\n"
                        "type Alpha = Beta | Gamma;\n"
                        "type Beta = Alpha;\n"
                        "type Gamma = Beta;\n"
                        "type Self = Self | number;\n"
                        "type Broken = Missing | Broken;\n"
                        "const example: Entry = 1;\n",
    "circular_alias_resolution_order": "type Alpha = Beta | Gamma;\n"
                                       "type Beta = Alpha;\n"
                                       "type Gamma = Beta;\n",
    "forward_values": "const early = later;\n"
                      "const later = 2;\n"
                      "var before = future;\n"
                      "var future = 5;\n"
                      "const wrong: string = typed;\n"
                      "let typed: number = 1;\n",
    "circular_values": "const mine = mine;\n"
                       "let other: number = other;\n"
                       "var third = third;\n"
                       "const first = second;\n"
                       "const second = first;\n",
    "declaration_lists": "const a: number = 1, b = a + 2;\n"
                         "let pending: number, ready: number = b,\n current = ready;\n"
                         "var untouched: string;\n",
    "declaration_list_errors": "let pending: number, readPending = pending;\n"
                               "const early = later, later = 1;\n"
                               "var untouched: string, readUntouched = untouched;\n",
    "module_exports": "export {};\n"
                      "export const count: number = 2, next = count + 1;\n"
                      "export type Count = number;\n"
                      "const kept: Count = next;\n",
    "type_only_module": "export type Count = number;\n"
                        "const kept: Count = 2;\n",
    "explicit_empty_export": "export {};\nconst kept = 2;\n",
    "named_exports": "export { found as publicName, Hidden, type Hidden as TypeOnly, };\n"
                     "type Hidden = number;\n"
                     "const found: Hidden = 2;\n"
                     "export { found as found };\n",
    "type_export_lists": "const found = 2;\n"
                         "type Hidden = number;\n"
                         "export type { Hidden as Public, found };\n"
                         "export { type Hidden };\n",
    "missing_exports": "export { missing as publicName };\n"
                       "export type { MissingType };\n",
    "export_conflicts": "export const first = 1;\n"
                        "const second = 2;\n"
                        "export { first, second as first };\n"
                        "type Shape = number;\n"
                        "export type { Shape as second };\n"
                        "export { second };\n"
                        "export { second as collision };\n"
                        "export type { Shape as collision };\n",
    "export_conflict_order": 'export const n: number = "x";\n'
                             'export { type missing as n };\n',
    "module_errors": 'export const bad: number = "text";\n',
    "side_effect_imports": 'import "./dep.js";\nimport "./nested";\n'
                           'import "./dep.ts";\nexport const entry = 1;\n',
    "side_effect_import_errors": 'import "./dep.js";\nimport "./missing";\n'
                                 'import "././dep";\n',
    "default_imports": 'import identity, { salt } from "./dep";\n'
                       'export default identity(salt);\n',
    "default_export_reference": 'import identity from "./dep";\n'
                                'export default identity;\n',
    "default_export_anonymous": 'export default function (value: number): number { return value; }\n',
    "default_export_duplicate": 'export default 1;\nexport default 2;\n',
    "namespace_imports": 'import seed, * as helpers from "./dep";\n'
                         'export const result: number = helpers.add(seed, helpers.offset);\n'
                         'function shadow(helpers: string): number { return helpers.length; }\n',
    "namespace_import_errors": 'import * as helpers from "./dep";\n'
                               'const wrong: string = helpers.offset;\n'
                               'const invalid = helpers.add("invalid", 2);\n',
    "namespace_import_type_only": 'import type * as helpers from "./dep";\n'
                                  'const invalid = helpers.offset;\n',
    "qualified_type_names": 'import type * as types from "./dep";\n'
                            'export const result: types.Count = 2;\n',
    "qualified_type_errors": 'import * as types from "./dep";\n'
                             'const wrong: types.Count = "wrong";\n'
                             'type Missing = Absent.Type;\n',
    "async_functions": 'import source from "./dep";\n'
                       'export async function read(): Promise<number> {\n'
                       '    const loaded: number = await source(2);\n'
                       '    return await (loaded + 1);\n'
                       '}\n'
                       'export async function forward(): Promise<number> { return read(); }\n',
    "async_function_errors": 'async function wrong(): number { return 1; }\n'
                             'async function payload(): Promise<string> { return 1; }\n'
                             'async function unwrapped(): Promise<string> { return await wrong(); }\n',
    "async_arrow_functions": 'async function source(): Promise<number> { return 2; }\n'
                             'const read = async (): Promise<number> => source();\n'
                             'const forward = async (): Promise<number> => { return await source(); };\n'
                             'const expression = async function named(): Promise<number> { return await source(); };\n',
    "async_arrow_errors": 'const wrong = async (): number => 1;\n'
                          'const payload = async (): Promise<string> => { return 1; };\n',
    "generator_functions": 'export function* values(seed: number): Generator<number, void, unknown> {\n'
                           '    yield seed + 1;\n'
                           '    yield* [2, 3];\n'
                           '}\n'
                           'const empty = function* () { yield; };\n'
                           'const asyncValues = async function* () { yield await 1; };\n',
    "generator_yield_error": 'function* values(): Generator<number, void, unknown> { yield missingValue; }\n',
    "generator_yield_class_values":
        'class Item { x = 1; }\n'
        'class Good extends Item {}\n'
        'class Bad { other = 1; }\n'
        'function* values(items: Bad[]): IterableIterator<Item> {\n'
        '    yield new Good();\n'
        '    yield new Bad();\n'
        '    yield {} as Bad;\n'
        '    yield* [new Bad(), new Bad()];\n'
        '    yield* items;\n'
        '}\n'
        'class Ready { then(resolve: (x: Item) => void) { resolve(new Item()); } }\n'
        'class ReadyField { then = (resolve: (x: Item) => void) => resolve(new Item()); }\n'
        'class Wrong { then(resolve: (x: Bad) => void) { resolve(new Bad()); } }\n'
        'async function* more(): AsyncGenerator<Item> {\n'
        '    const bad = new Bad();\n'
        '    yield bad;\n'
        '    yield new Ready();\n'
        '    yield new ReadyField();\n'
        '    yield* [new Wrong()];\n'
        '}\n',
    "generator_yield_return_annotations":
        'type V = void;\n'
        'function* empty(): void {}\n'
        'async function* asyncValues(): V { yield 1; }\n'
        'async function* wrong(): number { yield 1; }\n',
    "generator_iteration_operand_errors":
        'import * as remote from "./remote";\n'
        'import * as missing from "./missing";\n'
        'class Plain {}\n'
        'class Derived extends missing.Base {}\n'
        'class Readable extends Array<number> {}\n'
        'const Alias = remote.Box;\n'
        'function* values(value: unknown, count: number, instance: Plain, readable: Readable) {\n'
        '    if (Array.isArray(value)) yield* value;\n'
        '    yield* readable;\n'
        '    yield* Derived; yield* instance; yield* new Plain();\n'
        '    yield* Alias; yield* new remote.Box<number>();\n'
        '    yield* value; yield* count; yield* (1);\n'
        '    for (const item of value) {}\n'
        '    for (const item of (value)) {}\n'
        '    for (const item of Plain) {}\n'
        '}\n'
        'const asyncValues = async function* () { yield* Plain; yield* [1, 2]; };\n',
    "named_imports": 'import { p as value, other, type Count } from "./dep.js";\n'
                     'import type { Count as Alias } from "./dep.ts";\n'
                     'const used: Alias = value;\n',
    "transitive_named_imports": 'import { publicValue, type Count } from "./forward";\n'
                                'export const value: Count = publicValue;\n',
    "named_import_errors": 'import { absent as local } from "./dep";\n'
                           'import { p } from "./missing";\n',
    "named_import_type_errors": 'import type { p } from "./dep";\n'
                                'import { Count, other } from "./dep.js";\n'
                                'const bad = p;\nconst wrong = Count;\n'
                                'const invalid: other = 2;\n',
    "named_import_dependency_error": 'import { p } from "./dep";\nconst used = p;\n',
    "named_import_extension_error": 'import { p } from "./dep.ts";\nconst used = p;\n',
    "direct_reexports": 'import { publicValue, type Alias } from "./forward";\n'
                        'export const used: Alias = publicValue;\n',
    "type_only_reexports": 'export type { Count as Alias } from "./dep.ts";\n'
                           'export { type Count } from "./dep";\n',
    "missing_reexports": 'export { absent as missing } from "./dep";\n'
                         'export { other } from "./missing";\n',
    "reexport_has_no_local_binding": 'export { p as visible } from "./dep";\n'
                                    'const a = visible;\n',
    "reexport_conflict": 'export const p = 1;\nexport { p } from "./dep";\n',
    "reexport_restricted_value": 'import { p } from "./forward";\nconst used = p;\n',
    "star_reexports": 'import { publicValue, type Count } from "./barrel";\n'
                      'export const result: Count = publicValue;\n',
    "star_export_ambiguity": 'export * from "./first";\n'
                             'export * from "./second";\n'
                             'export * from "./third";\n',
    "star_explicit_override": 'export * from "./first";\n'
                               'export * from "./second";\n'
                               'export { p } from "./second";\n',
    "type_only_star": 'import { p, type Count } from "./barrel";\n'
                       'const valid: Count = 2;\nconst invalid = p;\n',
    "star_omits_default": 'import { default as value } from "./barrel";\n'
                           'const used = value;\n',
    "star_missing_module": 'export * from "./missing";\n',
    "functions": "const total: number = add(3, negate(2));\n"
                 "type Count = number;\n"
                 "function add(left: Count, right: number): number { return left + right; }\n"
                 "function negate(n: number) {\n    return -n;\n}\n"
                 "function countdown(n: number): number { return n < 1 ? 0 : countdown(n - 1); }\n"
                 "const start = countdown(3);\n",
    "function_errors": "function sum(a: number, b: number): number { return a + b; }\n"
                       'const bad = sum("a", 2);\n'
                       "const few = sum(1);\nconst many = sum(1, 2, 3);\n"
                       "function wrongReturn(a: number): string { return a; }\n"
                       "const n = 1;\nconst wrong = n();\n",
    "function_recursive_inference_error":
        "function recur(n: number) { return n > 0 ? recur(n - 1) : 0; }\n",
    "function_control_flow":
        "function abs(n: number): number { if (n < 0) return -n; return n; }\n"
        "function select(n: number): number {\n"
        "    if (n < 0) { return -n; } else if (n > 0) { return n; }\n"
        "    { return 0; }\n"
        "}\n"
        "function observe(n: number): void { abs(n); if (n < 0) return; }\n"
        "function optional(n: number): number | undefined { if (n > 0) return n; }\n"
        "function empty(): void { }\n"
        "const a: number = select(abs(-3));\n"
        "const b: number | undefined = optional(a);\n"
        "const c: void = observe(a);\n",
    "function_flow_errors":
        "function missing(flag: boolean): number { if (flag) return 0; }\n"
        "function empty(): number {}\n"
        "function unreachable(): number { if (false) return 1; }\n"
        'function wrong(flag: boolean): number { if (flag) return "bad"; else return 1; }\n'
        "function absent(): number { return; }\n"
        "function f(flag: boolean) { if (flag) return 1; }\n"
        "const value: number = f(true);\n"
        "function noValue(): void { return 2; }\n",
    "function_structural_return_flow":
        'interface Row { id: number }\n'
        'type Result = Row | null;\n'
        'function partial(flag: boolean): Result { if (flag) return { id: 1 }; }\n'
        'function empty(): { id: number } {}\n'
        'function optional(flag: boolean): Row | undefined { if (flag) return { id: 1 }; }\n'
        'function emptyOptional(): Row | undefined {}\n'
        'function anything(): any {}\n'
        'function anythingUnknown(): unknown {}\n'
        'function bottom(): never {}\n'
        'function generic<T>(flag: boolean, value: T): T { if (flag) return value; }\n'
        'async function awaited(flag: boolean): Promise<Row> { if (flag) return { id: 1 }; }\n'
        'const arrow = (flag: boolean): Row[] => { if (flag) return []; };\n',
    "local_bindings":
        "type Numeric = number;\n"
        "function subtotal(n: Numeric): Numeric { return n * 2; }\n"
        "function total(n: Numeric): Numeric {\n"
        "    const start: Numeric = n + 1, next = subtotal(start);\n"
        "    if (start > 0) {\n"
        "        const n = next + 1;\n"
        "        const subtotal = n * 3;\n"
        "        return subtotal;\n"
        "    }\n"
        "    return next + n;\n"
        "}\n"
        "const result: Numeric = total(2);\n",
    "local_diagnostics":
        "function check(a: number): number {\n"
        "    const before = later;\n"
        "    let later: number;\n"
        "    const wrong: string = a;\n"
        "    const recursive = recursive;\n"
        "    return later;\n"
        "}\n"
        "function duplicate(a: number) { let item = a; const item = 2; return item; }\n"
        "function parameter(a: number) { const a = 1; return a; }\n",
    "local_scope_diagnostics":
        "const shared = 2;\n"
        "function check() {\n"
        "    { const first = shared; const shared = 3; }\n"
        "    { const inner = shared; }\n"
        "    return inner;\n"
        "}\n",
    "local_non_recursive_inference":
        "function infer() { const unused = infer(); return 3; }\n"
        "const valid: number = infer();\n",
    "definite_assignment_module":
        'let title: string; title = "ready"; const label = title;\n'
        'let data: string[]; const before = data.length; data = []; const after = data.length;\n'
        'let maybe: string | undefined; const optional = maybe;\n',
    "definite_assignment_dynamic":
        'var dynamicValue: any; dynamicValue = 10; dynamicValue(); dynamicValue.fn();\n'
        'let value: unknown; if (typeof value === "number") { const bad: string = value; }\n',
    "definite_assignment_constructors":
        'interface Ctor { new (): object; }\n'
        'let ctor: Ctor; new ctor(); ctor(); new ctor!();\n'
        'function build() { let make: new () => object; new make(); if (make) new make(); }\n',
    "definite_assignment_non_null":
        'let label: string; const invalid: number = label!; label;\n'
        'function check() { let x: string; if (x!) { x; } (x)!; x!; return x; }\n',
    "definite_assignment_binding_order":
        'const { a = 1, b = a, c = d, d = d } = {} as any;\n'
        'function check() { const [{ x }, y = x] = [] as any; }\n'
        'const { first: { id = 1, next = id } = {}, last = id } = {} as any;\n',
    "definite_assignment_guards":
        'let value: string | number;\n'
        'if (typeof value === "number") { const bad: string = value; } else { value; }\n'
        'function check(label: string) {\n'
        '  let x: string | number;\n'
        '  if (typeof x === "string") { const ok: string = x; } else { const bad: number = x; }\n'
        '  if (x === label) { const same: string = x; }\n'
        '  if (x !== null) { x; }\n'
        '  if (Array.isArray(x)) { x; }\n'
        '  if (ArrayBuffer.isView(x)) { x; }\n'
        '  return x;\n'
        '}\n',
    "definite_assignment_expression_paths":
        'declare const ready: boolean;\n'
        'let item: string | number; ready ? item = 1 : item = 2;\n'
        'const ok: number = item; const bad: string = item;\n'
        'function choose(b: boolean) {\n'
        '  let x: number; b ? x = 1 : 0; x;\n'
        '  let y: number; y || (y = 1); y;\n'
        '  let z: number; z === undefined ? z = 2 : 0; z;\n'
        '  let w: number; w && (w = 3); w;\n'
        '}\n',
    "dom_script_redeclaration": 'let name: string; name = "ready"; const label = name;\n',
    "dom_script_primitives": 'let status = 1; status = 2; const bad: string = innerWidth;\n',
    "dom_module_shadow": 'export {}; let name: string; name = "ready"; const label: string = name;\n',
    "definite_assignment_shapes":
        'interface Item { value: number }\n'
        'function check<T>(flag: boolean) { let item: Item; let result: T; let fn: () => void;\n'
        '  if (flag) item = {value: 1}; fn(); const value = item.value; return result; }\n',
    "definite_assignment_module_branches":
        'declare const ready: boolean;\n'
        'let a: number[]; if (ready) a = []; else a = [1]; const n = a.length;\n'
        'let b: number[]; if (ready) b = []; const m = b.length;\n',
    "definite_assignment":
        "function choose(flag: boolean): number {\n"
        "    let value: number;\n"
        "    if (flag) value = 3;\n"
        "    else { value = 5; }\n"
        "    return value;\n"
        "}\n"
        "function nested(a: boolean, b: boolean): number {\n"
        "    let x: number;\n"
        "    if (a) { if (b) x = 1; else x = 2; }\n"
        "    else { x = 3; }\n"
        "    return x;\n"
        "}\n"
        "function onlyFallThrough(flag: boolean): number {\n"
        "    let value: number;\n"
        "    if (flag) return 0; else value = 10;\n"
        "    return value;\n"
        "}\n",
    "assignment_narrowing":
        "function preserve(flag: boolean, n: string | number): number {\n"
        "    n = 1;\n"
        "    const saved = n;\n"
        '    if (flag) n = "other"; else n = "different";\n'
        "    n = 2;\n"
        "    return saved + n;\n"
        "}\n"
        "function join(flag: boolean, n: string | number): number {\n"
        "    if (flag) n = 1; else n = 2;\n"
        "    return n;\n"
        "}\n",
    "assignment_diagnostics":
        "function partial(flag: boolean): number {\n"
        "    let x: number;\n"
        "    if (flag) x = 1;\n"
        "    return x;\n"
        "}\n"
        "function bad(x: number) {\n"
        "    frozen = 1;\n"
        "    const frozen = 2;\n"
        '    x = "bad";\n'
        "    missing = 0;\n"
        "    before = 3;\n"
        "    let before: number;\n"
        "    return before;\n"
        "}\n",
    "assignment_return_inference":
        "function unused() { let n: number; n = unused(); return 1; }\n"
        "function overwritten() { let n: number; n = overwritten(); n = 2; return n; }\n"
        "function recursive() { let n: number; n = recursive(); return n; }\n",
    "import_assignment":
        'import { mutable } from "./dep";\n'
        "function bad(): void { mutable = 3; }\n",
    "short_circuit_operators":
        "function fallback(x: number | undefined, y: number | null): number {\n"
        "    return x ?? y ?? 0;\n"
        "}\n"
        'function label(x: string | undefined): string { return x || "unknown"; }\n'
        "function positive(x: number | undefined): boolean { return x !== undefined && x > 0; }\n"
        "function grouped(x: number | undefined, y: number): number { return (x ?? y) || 5; }\n"
        "const first: number = true && 2;\n"
        "const second: number = false || 2;\n"
        "const third: string = 0 || 'fallback';\n",
    "guard_narrowing":
        "function total(x: number | undefined, y: number | null): number {\n"
        "    if (x === undefined || y == null) return 0;\n"
        "    return x + y;\n"
        "}\n"
        "function normalize(x: string | number): number {\n"
        '    if ("number" !== typeof x) return 0;\n'
        "    return x * 2;\n"
        "}\n"
        "function narrowAfterWrite(x: number | undefined): number {\n"
        "    if (!(x !== undefined)) x = 2;\n"
        "    return x;\n"
        "}\n",
    "guarded_initializer_flow":
        "function init(x: number | undefined): number {\n"
        "    const doubled = x === undefined ? 0 : x * 2;\n"
        "    let result: number;\n"
        "    result = x !== undefined ? x + doubled : doubled;\n"
        "    x = undefined;\n"
        "    return result;\n"
        "}\n",
    "nullish_union_diagnostics":
        "function bad(x: string | number | null | undefined): boolean { return x; }\n"
        "function narrow(x: number | void): number { if (x === undefined) return 0; return x; }\n"
        "function wrong(x: number | void): number { if (x === null) return 0; return x; }\n",
    "logical_operator_errors":
        "const nonnullish = (1 + 2) ?? 3;\n"
        "const nullish = null ?? 3;\n"
        "function mixed(x: number | undefined, y: number, z: number) {\n"
        "    const a = x ?? y || z;\n"
        "    const b = x || y ?? z;\n"
        "    const c = x ?? y && z;\n"
        "    const d = x && y ?? z;\n"
        "}\n",
    "loop_control_flow":
        "function fromBreak(flag: boolean): number {\n"
        "    let x: number;\n"
        "    while (true) { if (flag) { x = 1; break; } continue; }\n"
        "    return x;\n"
        "}\n"
        "function fromDo(flag: boolean): number {\n"
        "    let x: number;\n"
        "    do { x = 1; if (flag) continue; x = 2; } while (false);\n"
        "    return x;\n"
        "}\n"
        "function fromGuard(x: number | undefined): undefined {\n"
        "    while (x !== undefined) { x = undefined; continue; }\n"
        "    return x;\n"
        "}\n"
        "function endless(): number { while (true) {} }\n"
        "function inline(flag: boolean): void { while (flag) break; do continue; while (false); }\n",
    "loop_backedge_types":
        "function loopHead(flag: boolean): void {\n"
        "    let state: number | string = 0;\n"
        "    while (flag) {\n"
        "        const numeric: number = state;\n"
        '        state = "later";\n'
        "    }\n"
        "}\n"
        "function swap(flag: boolean): string {\n"
        '    let a: number | string = 0, b: number | string = "x";\n'
        "    while (flag) {\n"
        "        const oldA = a;\n"
        "        a = b;\n"
        "        b = oldA;\n"
        "    }\n"
        "    return a;\n"
        "}\n"
        "function binarySearch(rows: readonly number[], target: number) {\n"
        "    let low = 0;\n"
        "    let high = rows.length - 1;\n"
        "    while (low <= high) {\n"
        "        const middle = Math.floor((low + high) / 2);\n"
        "        const wrong: string = middle;\n"
        "        if (rows[middle] === target) return middle;\n"
        "        if (rows[middle] < target) low = middle + 1;\n"
        "        else high = middle - 1;\n"
        "    }\n"
        "    return -1;\n"
        "}\n"
        "declare function normalize(cursor: string): string | null;\n"
        "function advance(start: string | null) {\n"
        "    let cursor = start;\n"
        "    while (cursor !== null) {\n"
        "        const next = normalize(cursor);\n"
        "        cursor = next;\n"
        "    }\n"
        "}\n",
    "loop_assignment_errors":
        "function zeroPasses(flag: boolean): number {\n"
        "    let value: number;\n"
        "    while (flag) { value = 1; break; }\n"
        "    return value;\n"
        "}\n"
        "function skippedWrite(flag: boolean): number {\n"
        "    let value: number;\n"
        "    do { if (flag) continue; value = 1; } while (false);\n"
        "    return value;\n"
        "}\n"
        "function stray(): void { break; continue; }\n",
    "nested_loop_exits":
        "function nested(flag: boolean): number {\n"
        "    let value: number;\n"
        "    while (true) {\n"
        "        do { if (!flag) break; value = 1; } while (false);\n"
        "        if (flag) { value = 2; break; }\n"
        "        value = 3;\n"
        "        break;\n"
        "    }\n"
        "    return value;\n"
        "}\n",
    "for_loops":
        "function sum(n: number): number {\n"
        "    let total = 0;\n"
        "    for (let i = 0, j: number = 1; i < n; i++, j += 2) {\n"
        "        if (i === 1) continue;\n"
        "        total += j;\n"
        "    }\n"
        "    return total;\n"
        "}\n"
        "function once(): number { let x: number; for (;;) { x = 4; break; } return x; }\n"
        "function clauses(): number {\n"
        "    let i: number, j: number;\n"
        "    for (i = 0, j = 3; i < 2; ++i, --j) {}\n"
        "    for (; j > 0;) j--;\n"
        "    return i + j;\n"
        "}\n",
    "for_continue_flow":
        "function count(flag: boolean): number {\n"
        "    let step: number;\n"
        "    let i = 0;\n"
        "    for (; i < 4; i += step) {\n"
        "        if (flag) { step = 2; continue; }\n"
        "        step = 1;\n"
        "    }\n"
        "    return i;\n"
        "}\n",
    "for_loop_errors":
        "function skipped(flag: boolean): number {\n"
        "    let step: number, result: number;\n"
        "    for (let i = 0; i < 4; i += step) {\n"
        "        if (flag) continue;\n"
        "        step = 1;\n"
        "        result = i;\n"
        "    }\n"
        "    return result;\n"
        "}\n"
        "function scope(): number { for (let hidden = 0; hidden < 2; ++hidden) {} return hidden; }\n",
    "compound_assignment_errors":
        "function invalid(): void {\n"
        "    let x: number;\n"
        "    x += 1;\n"
        "    const frozen = 2;\n"
        "    frozen++;\n"
        '    let text = "x";\n'
        "    ++text;\n"
        '    x += "t";\n'
        "    text *= 2;\n"
        "}\n"
        "function operands(n: number | undefined, u: number | string, a: boolean, b: string) {\n"
        "    n++;\n"
        "    n *= 2;\n"
        "    u += 1;\n"
        '    u += "suffix";\n'
        "    a += true;\n"
        "    a -= b;\n"
        "    a += b;\n"
        "    absent++;\n"
        "}\n",
    "compound_narrowed_targets":
        "function check(): void {\n"
        "    let flag: boolean; flag += true;\n"
        "    let maybe: number | null; maybe++;\n"
        "}\n"
        "function after(x: number | string): number {\n"
        '    x = 1; x += "z"; return x;\n'
        "}\n"
        "function union(a: number | undefined, b: string | number | null): void {\n"
        '    a += "text";\n'
        "    b += true;\n"
        "}\n",
    "cross_file_functions": 'import { double, negate, type Numeric } from "./barrel";\n'
                            'export const output: Numeric = double(negate(3));\n',
    "cross_file_function_errors": 'import { double } from "./dep";\n'
                                  'const wrong = double("text");\n',
    "ambient_declarations":
        "declare const factor: number;\n"
        "declare function scale(value: number): number;\n"
        "const answer: number = scale(factor);\n",
    "relative_declaration_import":
        'import { scale } from "./api.js";\n'
        "export const answer = scale(2);\n",
    "nested_entry": 'import "../shared/dep";\nimport "./local";\n',
    "decimal": "const value = 0.005;\n",
    "type_errors": '/* 🌲 */ const first: number = "x";\r\n'
                   'let second: boolean = 3; var third: string = false;\n',
}


NAMED_DEPENDENCY = "export const p: number = 2, other = 3;\nexport type Count = number;\n"


FUNCTION_DEPENDENCY = (
    "export type Numeric = number;\n"
    "export function double(x: Numeric): Numeric { return x * 2; }\n"
    "export function negate(x: number) {\n    return -x;\n}\n"
)


NAMESPACE_DEPENDENCY = ('export const offset: number = 1;\n'
                        'export default 2;\n'
                        'export function add(a: number, b: number): number { return a + b; }\n')

DEPENDENCIES = {
    "generator_iteration_operand_errors": {"remote.ts": "export class Box<T> {}\n"},
    "rest_parameters_and_spread": {"dep.ts": 'export function sum(seed: number, ...values: number[]): number { return seed; }\n'},
    "named_default_parameters": {"dep.ts": 'export function read(seed: number = 1): number { return seed; }\n'},
    "qualified_type_names": {"dep.ts": "export type Count = number;\n"},
    "qualified_type_errors": {"dep.ts": "export type Count = number;\n"},
    "async_functions": {"dep.ts": 'export default async function source(seed: number): Promise<number> { return seed; }\n'},
    "namespace_imports": {"dep.ts": NAMESPACE_DEPENDENCY},
    "namespace_import_errors": {"dep.ts": NAMESPACE_DEPENDENCY},
    "namespace_import_type_only": {"dep.ts": NAMESPACE_DEPENDENCY},
    "side_effect_imports": {
        "dep.ts": 'import "./input";\nexport const dependency = 2;\n',
        "nested/index.ts": 'import "../dep";\nexport type Nested = number;\n',
    },
    "side_effect_import_errors": {
        "dep.ts": 'export const dependency: number = "wrong";\n',
    },
    "default_imports": {"dep.ts": 'export const salt = 1;\n'
                                  'export default function identity(value: number): number { return value; }\n'},
    "default_export_reference": {"dep.ts": 'function identity(value: number): number { return value; }\n'
                                           'export default identity;\n'},
    "named_imports": {"dep.ts": NAMED_DEPENDENCY},
    "transitive_named_imports": {
        "dep.ts": NAMED_DEPENDENCY,
        "forward.ts": 'import { p, type Count } from "./dep";\n'
                      'export { p as publicValue, type Count };\n',
    },
    "named_import_errors": {"dep.ts": NAMED_DEPENDENCY},
    "named_import_type_errors": {"dep.ts": NAMED_DEPENDENCY},
    "named_import_dependency_error": {"dep.ts": 'export const p: number = "wrong";\n'},
    "named_import_extension_error": {"dep.ts": NAMED_DEPENDENCY},
    "direct_reexports": {
        "dep.ts": NAMED_DEPENDENCY,
        "forward.ts": 'export { p as publicValue, Count, } from "./dep.js";\n'
                      'export type { Count as Alias } from "./dep.ts";\n',
    },
    "type_only_reexports": {"dep.ts": NAMED_DEPENDENCY},
    "missing_reexports": {"dep.ts": NAMED_DEPENDENCY},
    "reexport_has_no_local_binding": {"dep.ts": NAMED_DEPENDENCY},
    "reexport_conflict": {"dep.ts": NAMED_DEPENDENCY},
    "reexport_restricted_value": {
        "dep.ts": NAMED_DEPENDENCY,
        "forward.ts": 'export type { p } from "./dep";\n',
    },
    "star_reexports": {
        "dep.ts": NAMED_DEPENDENCY,
        "forward.ts": 'export { p as publicValue, Count } from "./dep";\n',
        "alias.ts": 'export { p as publicValue } from "./dep";\n',
        "barrel.ts": 'export type * from "./forward";\n'
                     'export * from "./alias";\n'
                     'export * from "./forward";\n',
    },
    "star_export_ambiguity": {
        "first.ts": "export const z = 1, a = 2;\n",
        "second.ts": "export const z = 2, a = 3, b = 4;\n",
        "third.ts": "export const b = 5, z = 6;\n",
    },
    "star_explicit_override": {
        "first.ts": "export const p = 1;\n",
        "second.ts": "export const p = 2;\n",
    },
    "type_only_star": {
        "dep.ts": NAMED_DEPENDENCY,
        "barrel.ts": 'export type * from "./dep.ts";\n',
    },
    "star_omits_default": {
        "dep.ts": NAMED_DEPENDENCY,
        "forward.ts": 'export { p as default } from "./dep";\n',
        "barrel.ts": 'export * from "./forward";\n',
    },
    "import_assignment": {"dep.ts": "export let mutable = 2;\n"},
    "cross_file_functions": {
        "dep.ts": FUNCTION_DEPENDENCY,
        "barrel.ts": 'export * from "./dep";\n',
    },
    "cross_file_function_errors": {"dep.ts": FUNCTION_DEPENDENCY},
    "relative_declaration_import": {
        "api.d.ts": "export function scale(value: number): number;\n",
    },
    "nested_entry": {
        "app/local.ts": 'export type Local = number;\n',
        "shared/dep.ts": 'export const dependency = 2;\n',
    },
}

STANDARD_LIBRARY_AVAILABILITY = (
    "export type Browser = [RequestInfo, BodyInit, PointerEvent, MediaStream, File];\n"
    "export type Modern = [ErrorOptions, PromiseRejectedResult, AggregateError];\n"
    "export const globals = [Intl, PointerEvent, ResizeObserver, HTMLVideoElement, crypto, AggregateError];\n"
)


PROJECT_CASES = {
    **DIAGNOSTIC_PROJECTS,
    **{
        f"circular_local_initializers_{mode}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": {
                    "strict": True, "noImplicitAny": enabled, "target": "es2015",
                }, "files": ["main.ts"]}),
                "main.ts": (
                    "function run() { const local = local; return local; }\n"
                    "for (let i = i; ; ) { break; }\n"
                    "function* gen() { var value = yield `x${value}`; }\n"
                ),
            },
        )
        for mode, enabled in (("off", False), ("on", True))
    },
    "nested_ambient_module_scopes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"commonjs","target":"es2015"},"files":["main.ts"]}',
            "main.ts": (
                'declare module "dep" { export interface Item {} }\n'
                'declare module "outer" {\n'
                '  namespace N {\n'
                '    import A = require("unreferenced");\n'
                '    namespace Child {\n'
                '      import A = require("dep");\n'
                '      export const ok: A.Item; export const missing: A.Missing;\n'
                '      export const bad: A;\n'
                '    }\n'
                '  }\n'
                '  module "inner" { module "deeper" {} }\n'
                '}\n'
            ),
        },
    ),
    "nested_ambient_module_aliases": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"commonjs","target":"es2015"},"files":["main.ts"]}',
            "main.ts": (
                'namespace Lib { export class Item {} }\n'
                'namespace Alias { export class Other {} }\n'
                'declare module "outer" {\n'
                '  import Alias = Lib;\n'
                '  export const item: Alias.Item; export const value: typeof Alias;\n'
                '  export const bad: Alias; export const missing: Alias.Unknown;\n'
                '}\n'
                'declare let original: Alias.Other;\n'
            ),
        },
    ),
    "nested_ambient_module_imports": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"commonjs","target":"es2015","strict":false},"files":["main.ts"]}',
            "main.ts": (
                'declare module "outer" {\n'
                '  namespace N {\n'
                '    export declare module "nested" {}\n'
                '    module "inner" {}\n'
                '    import unused = require("unresolved");\n'
                '    import used = require("missing");\n'
                '    export const item: typeof used;\n'
                '    export const entry: used.Entry;\n'
                '  }\n'
                '  namespace Other { import unused = require("./relative"); }\n'
                '}\n'
            ),
        },
    ),
    "inferred_class_method_calls_loose": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": (
                "enum E { first, second }\n"
                "class C {\n"
                "  static recurse() { return C.recurse(); }\n"
                "  static empty() {}\n"
                "  static absent() { return null; }\n"
                "  static loose() { var x: any = undefined; return x; }\n"
                "}\n"
                "const n: number = C.recurse(); +C.absent(); +C.loose();\n"
                "E.first + C.empty(); C.empty() + E.second;\n"
            ),
        },
    ),
    **{
        f"class_object_name_{module}": (
            ["-p", "tsconfig.json"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": {
                    "module": module, "target": "es2015", "noEmit": True,
                }, "files": ["main.ts"]}),
                "main.ts": (
                    'class Object {}\n'
                    'export {};\n'
                    'namespace A { class Object {} }\n'
                    'namespace B { export class Object {} }\n'
                    'namespace C { export namespace N { export class Object {} } }\n'
                    'namespace D { export declare class Object {} }\n'
                    'declare namespace Ambient { export class Object {} }\n'
                    'function f(){ class Object {} return class Object {}; }\n'
                    'let x = class Object {};\n'
                ),
            },
        )
        for module in ("commonjs", "esnext")
    },
    "nonnull_static_predicate_and_typeof_member": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "guards.ts": """\
export interface Item<T> { value: T }
export class Guards {
    static present<T>(value: unknown): value is Item<T> { return value !== undefined; }
    static maybe<T>(value: unknown): value is Item<T> | undefined { return true; }
}
""",
            "main.ts": """\
import { Guards, type Item } from "./guards";
type Constructor = new () => object;
export function read(value: Item<string> | undefined, options: { type?: Constructor }) {
    if (Guards.present(value)) value.value;
    if (Guards.maybe(value)) value.value;
    if (typeof options.type === "function" && options.type.prototype) return;
    options.type.prototype;
}
""",
        },
    ),
    "homogeneous_array_binding_context": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
interface Row {
    id: number;
    names: string[];
}
declare const rows: Promise<Row[][]>;
declare const readonlyRows: ReadonlyArray<readonly Row[]>;
export async function check() {
    const [left, , [first]]: Row[][] = await rows;
    left.map(row => { const wrong: string = row.id; return wrong; });
    first.names.forEach(name => { const wrong: number = name; });
    const [right] = readonlyRows;
    right.find(row => row.id > 0);
}
class Table {
    rows: Row[] = [];
    clone(): Table { return this; }
}
export function copy(table: Table) {
    let cloned = table.clone();
    return cloned.rows.map(row => { const wrong: string = row.id; return wrong; });
}
""",
        },
    ),
    "implicit_class_overload_returns_and_arguments": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
export class Counter {
    constructor(id: number);
    constructor(public id: number) {}
    static print(input: number);
    static print(input: number) { return String(input); }
    read(index: number);
    read(index: number) { return this.id + index + arguments.length; }
    optional?(text: string);
}
export declare class Remote {
    preview(name: string);
    get length();
    constructor(value: string);
}
export abstract class Base { abstract read(key: string); }
export function plain() {
    const arrow = () => arguments.length;
    return arguments.length + arrow();
}
export const object = { invoke() { return arguments.length; } };
export const stored = function () { return arguments.length; };
export const arrow = () => arguments.length;
""",
        },
    ),
    "fluent_indexed_generic_callback_context": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "repository.ts": """\
export class Entry {
    id: number = 1;
    children: Entry[] = [];
}
type Constructor<T> = { new(): T } | Function;
type Target<T> = Constructor<T> | string;
export class Repository<T> {
    join(field: string): this { return this; }
    async descendants(root: T): Promise<T> { return root; }
}
export class Manager {
    tree<T>(target: Target<T>, key: string): Repository<T> { return new Repository<T>(); }
}
""",
            "main.ts": """\
import { Entry, type Manager, type Repository } from "./repository";
declare const typed: Repository<Entry>;
declare const manager: Manager;
export async function check(root: Entry) {
    root.children[0].children.sort((a, b) => a.id - b.id);
    const direct = await typed.join("children").descendants(root);
    direct.children[0].children.sort((a, b) => a.id - b.id);
    const explicit = await manager.tree<Entry>(Entry, "root").descendants(root);
    explicit.children[0].children.sort((a, b) => a.id - b.id);
    const inferred = await manager.tree(Entry, "root").join("children").descendants(root);
    inferred.children[0].children.map(entry => { const wrong: string = entry.id; return wrong; });
}
""",
        },
    ),
    "class_predicate_conditional_callback": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "table.ts": """\
export interface Index { readonly names: string[] }
export class Table {
    indices: Index[] = [];
    clone(): Table { return this; }
}
export class Predicates {
    static isTable(this: typeof Predicates, value: unknown): value is Table {
        return value instanceof Table;
    }
}
export class Base {
    protected async load(name: string): Promise<Table> { return new Table(); }
}
""",
            "main.ts": """\
import { Table, Base, Predicates } from "./table";
export class Child extends Base {
    same(left: Table, right: Table, flag: boolean) {
        const table = flag ? left : right;
        return table.clone().indices.map(index => index.names.map(name => name.length));
    }
    direct(value: Table | string) {
        if (Predicates.isTable(value)) {
            return value.indices.map(index => index.names.map(name => name.length));
        }
        return [];
    }
    async resolved(value: Table | string) {
        const table = Predicates.isTable(value) ? value : await this.load(value);
        const copy = table.clone();
        return copy.indices.map(index => index.names.map(name => name.length));
    }
}
""",
        },
    ),
    "strict_property_initialization": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts"]}',
            "main.ts": """\
type Maybe = number | undefined;
export class Fields {
    missing: string;
    initialized = 1;
    optional?: boolean;
    asserted!: string;
    maybe: Maybe;
    unknownValue: unknown;
    static count: number;
    readonly both: string;
    sometimes: boolean;
    constructor(flag: boolean) {
        if (flag) { this.both = "yes"; this.sometimes = true; }
        else { this.both = "no"; }
    }
}
export class Throws {
    safe: number;
    constructor(flag: boolean) {
        if (!flag) throw new Error();
        this.safe = 1;
    }
}
export class Early {
    value: number;
    constructor(flag: boolean) {
        if (!flag) return;
        this.value = 1;
    }
}
""",
        },
    ),
    "strict_property_initialization_disabled": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"strict":true,"strictPropertyInitialization":true}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"strictPropertyInitialization":false,'
                             '"noEmit":true},"files":["main.ts"]}',
            "main.ts": "export class Deferred { value: number; }\n",
        },
    ),
    "grammar_options_precedence": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES5","noEmit":true},"files":["main.ts"]}',
            "main.ts": "async class Bad {}\n",
        },
    ),
    "syntax_options_precedence": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES5","noEmit":true},"files":["main.ts"]}',
            "main.ts": "const broken = ;\n",
        },
    ),
    "strict_property_initialization_requires_null_checks": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false,"strictPropertyInitialization":true,'
                             '"noEmit":true},"files":["main.ts"]}',
            "main.ts": "export class Deferred { value: number; }\n",
        },
    ),
    "destructured_parameter_default_literals": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
export function untyped({ alpha, beta = 1 } = {}) {}
export function nonempty({ alpha, beta = 1, gamma } = { alpha: 1 }) {}
export function tuple([alpha, beta = 1] = []) {}
export const methods = { method({ alpha, beta = 1 } = {}) {} };
export const typed: { method(opts?: { alpha?: number }): void } = { method({ alpha } = {}) {} };
export const arrow: (opts?: { alpha?: number }) => void = ({ alpha } = {}) => {};
export function annotated({ alpha }: { alpha?: number } = {}) {}
export function renamed({ missing: local, z = true, a = "ok" } = {}) {}
""",
        },
    ),
    "tagged_factory_rest_callback_context": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"noEmit":true},"files":["main.ts"]}',
            "vendor.d.ts": """\
export interface Theme { gap: number }
export interface Props { tone: string }
type Interpolation<T> = string | ((props: T) => string);
type Intrinsic = { div: { id: string } };
interface Tag {
    (template: TemplateStringsArray, ...styles: Interpolation<{ theme: Theme }>[]): string;
    <Extra extends {}>(template: TemplateStringsArray, ...styles: Interpolation<Extra & { theme: Theme }>[]): string;
    <Extra extends {}>(...styles: Interpolation<Extra & { theme: Theme }>[]): string;
}
interface Maker {
    <C extends object>(component: C): (template: TemplateStringsArray, render: (props: Props) => string) => string;
    <Name extends keyof Intrinsic>(name: Name): Tag;
}
export declare const make: Maker;
export declare function direct(template: TemplateStringsArray, render: (props: Theme) => string): string;
""",
            "main.ts": """\
import { make, direct, type Props } from "./vendor";
const first = direct`${row => { const wrong: string = row.gap; return ""; }}`;
const plain = make("div")`
    ${row => { const wrong: string = row.theme.gap; return ""; }}
    ${row => { const wrong: boolean = row.theme.gap; return ""; }}
`;
const generic = make("div")<Props>`${row => { const wrong: number = row.tone; return ""; }}`;
const untagged = `${(row => row)}`;
""",
        },
    ),
    "delegated_object_array_callback_context": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["main.ts"]}',
            "job.d.ts": """\
export interface Job<T> { [Symbol.iterator](): Generator<never, T, undefined> }
export declare function job<T>(run: () => Generator<never, T, undefined>): Job<T>;
""",
            "main.ts": """\
import { job, type Job } from "./job";
interface Service {
    rows(): readonly { label: string }[];
    optional?: readonly { count: number }[];
}
declare const ready: Job<Service>;
export const run = job(function* () {
    const service = yield* ready;
    service.rows().map(row => { const wrong: number = row.label; });
    (service.optional ?? []).map(row => { const wrong: string = row.count; });
});
""",
        },
    ),
    "asserted_assignment_targets": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
export function update(record: { readonly count: number; value: number }, input: number) {
    (record.count as any) = null!;
    (record.value as any) = "yes";
    (record.value as string) = 4;
    (record.value satisfies number) = 2;
    (input as any) = "yes";
    return input;
}
""",
        },
    ),
    "json_module_comments": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"Preserve","strict":true,'
                             '"resolveJsonModule":true,"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": 'import data from "./data.json";\nexport const wrong: string = data.b;\n',
            "data.json": """\
// before
{ /* open */ "a": /* after colon */ [
  // before item
  1 /* before comma */, // comma suffix
  /* block item */ 2 /* after final */,
  // before close
], "b" /* key suffix */ : -3, /* between */ "c": [4, /* inline */ 5] /* after value */,
"d": {/* empty */},
"e": [/* empty */]
} // after
""",
        },
    ),
    "generic_constructor_without_parentheses": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
export class Watcher {
    private readonly entries = new Map<string, Set<number>>;
}
""",
        },
    ),
    "local_enum_scope_and_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
export function count() {
    const enum Flag { None, Ready = 1 << 2, Mask = Flag.Ready + 1 }
    let value = Flag.Mask;
    {
        const enum Flag { Mask = 13 }
        value += Flag.Mask;
    }
    {
        enum State { Idle, Active = 2, Closed }
        value += State.Closed;
    }
    return value;
}
""",
        },
    ),
    "local_overload_signatures_erase": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
export function wrapper() {
    function read(value: string): string;
    function read(value: number): number;
    function read(value: string | number) { return value; }
    const text: string = read("ready");
    const count: number = read(1);
    return { text, count };
}
""",
        },
    ),
    "local_overloaded_destructured_export": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts"]}',
            "main.ts": """\
export const { read } = (() => {
    function read(value: string): string;
    function read(value: number): number;
    function read(value: string | number) { return value; }
    return { read };
})();
const text: string = read("ready");
const count: number = read(8);
const wrong: string = read(8);
""",
        },
    ),
    "global_namespace_values_from_types_package": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"types":["tools"]},'
                             '"files":["main.ts","augmented.ts"]}',
            "node_modules/@types/tools/index.d.ts":
                'declare namespace Tools { namespace Runtime { function run(): void; } }\n'
                'declare namespace TypesOnly { interface Config {} }\n',
            "augmented.ts": 'export {};\n'
                            'declare global { namespace Augmented { function run(): void; } }\n',
            "main.ts": 'export {};\nTools.Runtime.run();\nAugmented.run();\nconst shape: TypesOnly.Config = {};\n',
        },
    ),
    "ambient_default_forwarding_imported_function": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"Preserve","moduleResolution":"Bundler","strict":true,'
                             '"noEmit":true},"files":["main.ts","vendors.d.ts"]}',
            "vendors.d.ts": """\
declare module "family" {
    export function measure(message: string): number;
}
declare module "family/measure" {
    import { measure } from "family";
    export default measure;
}
""",
            "main.ts": 'import measure from "family/measure";\n'
                       'const right: number = measure("ready");\n'
                       'const wrong: string = measure("ready");\n',
        },
    ),
    "class_function_and_namespace_merge": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts","vendors.d.ts"]}',
            "widget.d.ts": """\
export default Widget;
export namespace Widget { export type Input = number; }
export declare class Widget {
    constructor(value: string);
    readonly label: string;
    static readonly version: string;
}
export declare function Widget(value: Widget.Input): Widget;
""",
            "vendors.d.ts": """\
declare module "factory" {
    function Factory(value: number): string;
    class Factory { constructor(value: string); }
    export { Factory };
    export default Factory;
}
declare module "reverse" {
    class Instance { constructor(value: string); }
    function Instance(value: number): string;
    export { Instance };
}
""",
            "main.ts": """\
import Widget, { Widget as NamedWidget } from "./widget";
import Factory, { Factory as NamedFactory } from "factory";
import { Instance } from "reverse";
const input: NamedWidget.Input = 1;
const called: string = Widget(input).label;
const made: string = new Widget("value").label;
const wrongStatic: number = Widget.version;
const factory: string = Factory(input);
const wrongArg = NamedFactory("value");
const wrongConstructor = new NamedFactory(1);
const reversed: number = Instance(1);
const reversedMade = new Instance("value");
""",
        },
    ),
    "ambient_interop_callbacks_and_statics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"Preserve","target":"ES2022",'
                             '"strict":true,"noEmit":true},"files":["vendors.d.ts","main.ts"]}',
            "vendors.d.ts": """\
declare module "listener" {
    type Callback<T> = (value: T) => void;
    function listen(callback?: Callback<string>): void;
    function listen(options: { backlog: number }, callback?: Callback<string>): void;
}
declare module "engine" {
    class Engine {
        static readonly workers: number;
        static run(callback: (size: number) => void): void;
    }
    namespace Engine {
        const version: string;
    }
    export = Engine;
}
declare module "vendor-engine" {
    import Engine = require("engine");
    export = Engine;
}
""",
            "bridge.ts": 'export { default as bridged } from "listener";\n',
            "main.ts": """\
import listener from "listener";
import { run, version, workers } from "vendor-engine";
import { bridged } from "./bridge";
listener.listen(value => {
    const wrong: number = value;
});
bridged.listen(value => {
    const wrong: number = value;
});
run(size => {
    const wrong: string = size;
});
const text: string = version;
const count: number = workers;
""",
        },
    ),
    "class_array_field_callback_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022",'
                             '"strict":true,"noEmit":true},"files":["main.ts"]}',
            "socket.ts": """\
export class Socket {
    readonly errors: string[] = [];
    constructor(readonly received: number[]) {}
}
""",
            "main.ts": """\
import { Socket } from "./socket";
class LiveSocket extends Socket {
    readonly sent: string[] = [];
}
function check(socket: LiveSocket) {
    const first = socket.sent.map(value => {
        const wrong: number = value;
    });
    const second = socket.received.map(value => {
        const wrong: string = value;
    });
    const third = socket.errors.map(value => {
        const wrong: number = value;
    });
}
""",
        },
    ),
    "resource_management_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"lib":["es2022","esnext.disposable"],"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
declare const resource: any;
using outer = resource;
export const retained = () => outer;
await using deferred = resource;
export async function disposeEach() {
    const env_2 = 0;
    for (using env of [resource]) {
        await using inner = resource;
        if (env_2)
            break;
    }
}
""",
        },
    ),
    "resource_management_checks": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,'
                             '"lib":["es2022","esnext.disposable"],"noEmit":true},"files":["main.ts"]}',
            "main.ts": """\
export {};
using resource;
resource = null;
using empty = {};
async function check(record: any) {
    await using unexpected = 1;
    for (using value in record) {
        value;
    }
    switch (record) {
        case 0:
            using misplaced = null;
    }
}
""",
        },
    ),
    "local_generic_type_and_iteration_assignment": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext",'
                             '"strict":true,"outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
export async function read<T>() {
    type Matches<U> = (<V>() => V extends T ? 1 : 2) extends <V>() => V extends U ? 1 : 2 ? true : false;
    const result: Matches<T> = true;
    let value: number;
    for await (value of [1, 2]) {
        const next: number = value;
    }
    return result;
}
""",
        },
    ),
    "ambient_default_function_and_class_overloads": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["types.d.ts","main.ts"]}',
            "types.d.ts": """\
declare module "formatters" {
    export default function format(value: number): string;
}
""",
            "main.ts": """\
import format from "formatters";

export class Box<T> {
    constructor(value: T);
    constructor(value: T) {}
    inspect<U extends T>(value: U): T {
        return value;
    }
}

export const label: string = format(1);
""",
        },
    ),
    "explicit_receiver_call_and_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","module":"esnext","strict":true,"outDir":"dist"},'
                             '"files":["main.ts"]}',
            "api.ts": """\
export function hook<T>(this: unknown, handle: () => T, timeout?: number): void {}
export function value(this: unknown, n: number): number { return n; }
export const other = function (this: unknown, n: number) { return n; };
""",
            "main.ts": """\
import { hook, other, value } from "./api";
hook(() => 1);
hook(() => true, 100);
value(1);
other(2);
function local(this: string, suffix: string): string { return this + suffix; }
const obj = { local };
const format = function (this: unknown, n: number): number { return n; };
format(1);
value("wrong");
""",
        },
    ),
    "standard_decorator_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"esnext","module":"esnext","strict":true,"outDir":"dist"},'
                             '"files":["main.ts"]}',
            "decorate.ts": 'export declare const decorate: any;\n',
            "main.ts": """\
import { decorate } from "./decorate";
@decorate
export class Model {
    @decorate accessor value: number = 2;
    @decorate ["run"](): void {}
    @decorate static initialize(): void {}
}
export default @decorate class Other {}
const expression = @decorate class {};
""",
        },
    ),
    "decorator_placement_diagnostics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"esnext","strict":true},"files":["main.ts"]}',
            "main.ts": """\
declare const decorate: any;
declare const number: number;
@missing class Unbound {
    @decorate method(@decorate input: number) {}
    @number field = 1;
}
@decorate export @decorate class Duplicate {}
@(() => {})
@((a: any, b: any, c: any) => {})
class BadArity {}
""",
        },
    ),
    "parameter_check_constructor_key": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015","experimentalDecorators":true,"strict":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
declare function member(target: Function, key: string | symbol, index: number): void;
declare function ctor(target: Function, key: undefined, index: number): void;
declare function both(target: object, key: string | symbol | undefined, index: number): void;
class Model {
    constructor(@member x: number, @ctor y: string, @both z: number) {}
    static create(@member x: number) {}
}
""",
        },
    ),
    "parameter_check_decorator_separator": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015","experimentalDecorators":true,"strict":false},'
                             '"files":["main.ts"]}',
            "main.ts": 'declare const dec: any;\nclass C { constructor(public @dec p: number) {} }\n'
                       'class D { f(a: number @dec x: number) {} }\n',
        },
    ),
    "parameter_check_rest": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015","experimentalDecorators":true,"strict":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
declare const dec: any;
class C { constructor(public ...args) {} }
class D { constructor(@dec readonly ...values) {} }
class E { constructor(@dec private field) {} }
function f(...values: (string | number)[]) {}
function g(...values: Array<string | number>) {}
f(1, "two"); f(1, "two", false); g(true);
""",
        },
    ),
    "legacy_decorator_member_arity": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","experimentalDecorators":true,"strict":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
declare function one(target: any): void;
declare function two(target: any, key: any): void;
declare function three(target: any, key: any, desc: any): void;
declare function four(a: any, b: any, c: any, d: any): void;
class Model {
    @three accessor name = "";
    @three static accessor count = 0;
    @two accessor wrong = 0;
    @four accessor extra = false;
    @two field = 1;
    @one short = 2;
    @three long = 3;
    @two get value() { return this.field; }
    @two method(@two input: number) { return input; }
    @one missingKey() {}
    @three complete() {}
}
""",
        },
    ),
    "legacy_decorator_member_receiver": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015","experimentalDecorators":true,"strict":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
declare function onClass(target: Function, key: string): void;
declare function withDescriptor(target: Function, key: string, desc: PropertyDescriptor): void;
class Model {
    @onClass static method() {}
    @onClass method() {}
    @onClass field = 1;
    @withDescriptor accessor value = 0;
    @withDescriptor static accessor count = 0;
}
class Derived extends Model {
    name = "";
    @onClass get text() { return this.name; }
}
class Computed {
    ["call"]() {}
    @onClass ["read"]() {}
}
""",
        },
    ),
    "legacy_decorator_project_check": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","experimentalDecorators":true,"strict":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
declare const decoratedClass: ClassDecorator;
declare const decoratedField: PropertyDecorator;
declare const decoratedParam: ParameterDecorator;
@decoratedClass
class Model {
    @decoratedField count = 1;
    method(@decoratedParam input: number): number { return input; }
}
""",
        },
    ),
    "wildcard_extension_priority": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"allowJs":true,"checkJs":true,"jsx":"preserve"},'
                             '"files":["forced.tsx"],"include":["*"]}',
            "screen.ts": 'export const screen: number = "selected";\n',
            "screen.tsx": 'export const screen: number = "shadowed";\n',
            "screen.js": 'export const screen = missing;\n',
            "forced.ts": 'export const primary: number = "selected";\n',
            "forced.tsx": 'export const explicit: string = 1;\n',
            "lib.d.ts": 'export declare const value: string;\n',
            "lib.js": 'export const value = missing;\n',
            "module.cts": 'export const selected: string = 12;\n',
            "module.cjs": 'exports.extra = missing;\n',
            "module.mts": 'export const modern: boolean = 1;\n',
            "module.mjs": 'export const extra = missing;\n',
        },
    ),
    **{
        f"effect_runner_context_v{major}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","moduleResolution":"bundler",'
                                 '"plugins":[{"name":"@effect/language-service"}]},"files":["main.ts"]}',
                "node_modules/effect/package.json":
                    '{"name":"effect","version":"' + str(major) + '.0.1","exports":{"./*":{"types":"./dist/*.d.ts"}}}',
                "node_modules/effect/dist/Effect.d.ts": (
                    'export interface Effect<A> { readonly "~effect/Effect": { _A: (_:never)=>A; _E: (_:never)=>never; _R: (_:never)=>never }; '
                    '[Symbol.iterator](): Generator<never,A>; }\n'
                    'export declare function succeed<A>(a:A):Effect<A>;\n'
                    'export declare function gen<A>(cb:()=>Generator<never,A,unknown>):Effect<A>;\n'
                    'export declare function runPromise<A>(task:Effect<A>):Promise<A>;\n'
                    'export declare function runFork<A>(task:Effect<A>):unknown;\n'
                    'export declare function runSyncExit<A>(task:Effect<A>):unknown;\n'
                ),
                "main.ts": (
                    'import * as E from "effect/Effect";\n'
                    'const child = E.succeed(3);\n'
                    'const run = E.runPromise;\n'
                    'export const program = E.gen(function* () {\n'
                    '    E.runPromise(child);\n'
                    '    const later = () => run(child);\n'
                    '    const fork = () => E.runFork(child);\n'
                    '    try { yield* child; } catch {} finally {}\n'
                    '    try { yield* child; } finally {}\n'
                    '    const inner = () => { try {} catch {} };\n'
                    '    const controller = new AbortController();\n'
                    '    const scope = globalThis;\n'
                    '    let Controller = scope.AbortController;\n'
                    '    const alias = new Controller();\n'
                    '    const deferred = () => new AbortController();\n'
                    '    const exit = () => E.runSyncExit(child);\n'
                    '    const local = (E: {runPromise(x: unknown): void}) => E.runPromise(child);\n'
                    '    return yield* child;\n'
                    '});\n'
                    'export const separate = () => E.runPromise(child);\n'
                    'const gen = E.gen;\n'
                    'export const alias = gen(function* () { try {} catch {} return 1; });\n'
                    'export function* separateGenerator() { try { yield* child; } catch {} }\n'
                    'export function scoped(AbortController: new () => object) {\n'
                    '    return gen(function* () { return new AbortController(); });\n'
                    '}\n'
                ),
            },
        ) for major in (3, 4)
    },
    **{
        f"effect_flatmap_v{major}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": {
                    "strict": True, "target": "es2022", "module": "esnext", "moduleResolution": "bundler",
                    "plugins": [{"name": "@effect/language-service", "diagnosticSeverity": {
                        "flatMapConditionalToFilterOrFail": "error" if major == 3 else "suggestion",
                        "flatMapIgnoredParamToAndThen": "off" if major == 3 else "warning",
                    }}],
                }, "files": ["main.ts"]}),
                "node_modules/effect/package.json": json.dumps({
                    "name": "effect", "version": f"{major}.0.1", "exports": {"./*": {"types": "./dist/*.d.ts"}},
                }),
                "node_modules/effect/dist/Effect.d.ts": (
                    'export interface Effect<A> {readonly "~effect/Effect": '
                    '{_A: (_:never)=>A; _E: (_:never)=>never; _R: (_:never)=>never}}\n'
                    'export declare function succeed<A>(value:A):Effect<A>;\n'
                    'export declare function fail(error:string):Effect<never>;\n'
                    'export declare function flatMap(f:(n:number)=>Effect<number>):(v:Effect<number>)=>Effect<number>;\n'
                    'export declare function flatMap(v:Effect<number>,f:(n:number)=>Effect<number>):Effect<number>;\n'
                ),
                "main.ts": (
                    'import * as E from "effect/Effect";\n'
                    'import {flatMap as chain, succeed as ok} from "effect/Effect";\n'
                    'declare const action:E.Effect<number>, enabled:boolean, untyped:any;\n'
                    'const fallback = ok(1);\n'
                    'let mutable = fallback;\n'
                    'export const validate = chain(action, n=>n ? ok(n) : E.fail("bad"));\n'
                    'export const recover = chain(action, function(n){if(enabled)return fallback;return ok(n)});\n'
                    'export const sequence = chain(action, ()=>fallback);\n'
                    'export const applied = chain(()=>{return fallback})(action);\n'
                    'export const independent = chain(action, ()=>action);\n'
                    'export const changing = chain(action, ()=>mutable);\n'
                    'export const both = chain(action, n=>n ? ok(n) : ok(n));\n'
                    'export const typed = chain(action, n=>n ? ok<number>(n) : fallback);\n'
                    'export const foreign = chain(action, n=>n ? ok(n) : untyped);\n'
                    'export const deferred = chain(n=>n ? ok(n) : fallback);\n'
                    'export function shadow(fallback:E.Effect<number>) {return chain(action, ()=>fallback)}\n'
                ),
            },
        ) for major in (3, 4)
    },
    "effect_unnecessary_fail_yieldable_error": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": json.dumps({
                "compilerOptions": {
                    "strict": True, "target": "es2022", "module": "esnext", "moduleResolution": "bundler",
                    "plugins": [{"name": "@effect/language-service",
                                 "diagnosticSeverity": {"unnecessaryFailYieldableError": "warning"}}],
                },
                "files": ["main.ts", "errors.ts"],
            }),
            "node_modules/effect/package.json": '{"name":"effect","version":"4.0.1",'
                '"exports":{"./*":{"types":"./dist/*.d.ts"}}}',
            "node_modules/effect/dist/Cause.d.ts": """\
export interface Cause<E> { readonly error: E; }
export declare class YieldableError extends Error {
    readonly yieldable: true;
    [Symbol.iterator](): Generator<never, never, unknown>;
}
""",
            "node_modules/effect/dist/Effect.d.ts": """\
export interface Effect<A> {
    readonly "~effect/Effect": { _A: (_: never) => A; _E: (_: never) => never; _R: (_: never) => never };
    [Symbol.iterator](): Generator<never, A, unknown>;
}
export declare function fail<E>(error: E): Effect<never>;
""",
            "node_modules/effect/dist/Schema.d.ts": """\
import type { YieldableError } from "./Cause";
export declare function TaggedError<Self>(): (tag: string, fields: object) => new () => YieldableError;
""",
            "node_modules/effect/dist/Data.d.ts": """\
import type { YieldableError } from "./Cause";
export declare const Error: new () => YieldableError;
export declare const TaggedError: (tag: string) => new () => YieldableError;
""",
            "errors.ts": """\
import * as Schema from "effect/Schema";
export class Bad extends Schema.TaggedError<Bad>()("Bad", {}) {}
export class Plain extends Error {
    *[Symbol.iterator](): Generator<never, never, unknown> { throw this; }
}
""",
            "main.ts": """\
import {fail as failEffect} from "effect/Effect";
import {TaggedError as taggedData} from "effect/Data";
import type {YieldableError} from "effect/Cause";
import {Bad, Plain} from "./errors";
class Worse extends Bad {}
class DataFailure extends taggedData("DataFailure") {}
declare const known: YieldableError;
declare const unknownFailure: any;
export function* run(override: { fail(error: Error): Generator<never, never, unknown> }) {
    const inferred = new Bad();
    const erased: any = new Bad();
    yield* failEffect(new Bad());
    yield* failEffect(new Worse());
    yield* failEffect(new DataFailure());
    yield* failEffect(known);
    yield* failEffect(inferred);
    yield* failEffect(erased);
    yield* failEffect(unknownFailure);
    yield* failEffect(new Plain());
    yield* override.fail(new Bad());
    // @effect-diagnostics-next-line unnecessaryFailYieldableError:off
    yield* failEffect(new Bad());
}
""",
        },
    ),
    "effect_return_value_in_generator": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": json.dumps({"compilerOptions": {
                "strict": True, "target": "es2022", "module": "esnext", "moduleResolution": "bundler",
                "plugins": [{"name": "@effect/language-service", "diagnosticSeverity": {"returnEffectInGen": "warning"}}],
            }, "files": ["main.ts"]}),
            "node_modules/effect/package.json": '{"name":"effect","version":"4.0.1",'
                '"exports":{"./*":{"types":"./dist/*.d.ts"}}}',
            "node_modules/effect/dist/Effect.d.ts": """\
export interface Effect<A> {
    readonly "~effect/Effect": { _A: (_:never)=>A; _E: (_:never)=>never; _R: (_:never)=>never };
    [Symbol.iterator](): Generator<never, A, unknown>;
}
export declare function succeed<A>(a: A): Effect<A>;
export declare function sync<A>(f: () => A): Effect<A>;
export declare function gen<A>(f: () => Generator<never, A, unknown>): Effect<A>;
declare const empty: Effect<void>;
export {empty as void};
""",
            "main.ts": """\
import * as Effect from "effect/Effect";
import type { Effect as Task } from "effect/Effect";
declare const control: boolean;
declare const task: Task<number>;
declare const foreign: { succeed: (n: number) => number };
interface Holder { readonly task?: Task<number> }
declare const holder: Holder;
export const program = Effect.gen(function* () {
    if (control) return Effect.void;
    if (control) return task;
    if (control) return Effect.succeed(1);
    if (control) return foreign.succeed(1);
    if (control) return holder.task;
    const nested = () => { return Effect.succeed(1); };
    return yield* task;
});
export const deliberate = Effect.gen(function* () {
    // @effect-diagnostics-next-line returnEffectInGen:off
    return Effect.sync(() => { const timestamp = Date.now(); return timestamp; });
});
""",
        },
    ),
    "effect_option_success_combinators": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"module":"esnext","moduleResolution":"bundler","target":"es2022",'
                             '"plugins":[{"name":"@effect/language-service","diagnosticSeverity":{"effectSucceedWithVoid":"  WARN "},'
                             '"ignoreEffectWarningsInTscExitCode":true,"allowedUnstableApis":["effect",12]}]},"files":["main.ts"]}',
            "node_modules/effect/package.json":
                '{"name":"effect","version":"4.0.1","exports":{"./*":{"types":"./dist/*.d.ts"}}}',
            "node_modules/effect/dist/Effect.d.ts":
                'export interface Effect<A, E=never, R=never> {readonly "~effect/Effect": '
                '{_A: (_:never)=>A; _E: (_:never)=>E; _R: (_:never)=>R}}\n'
                'export declare function map(f: (x:number)=>unknown): (x:number)=>unknown;\n'
                'export declare function map(x:number, f:(x:number)=>unknown): unknown;\n'
                'export declare function succeed<T>(x:T):Effect<T>;\n'
                'declare function recover(action:Effect<number,string>, handler:(e:string)=>Effect<number>):Effect<number>;\n'
                'declare function recover(handler:(e:string)=>Effect<number>):(action:Effect<number,string>)=>Effect<number>;\n'
                'export {recover as catch};\n'
                'export declare function fail(e:string):Effect<never>;\n'
                'export declare function failCause(e:string):Effect<never>;\n'
                'export declare function catchCause(f:(e:string)=>Effect<number>):(x:Effect<number,string>)=>Effect<number>;\n'
                'export declare function catchAll(handler:(e:string)=>Effect<number>):(action:Effect<number,string>)=>Effect<number>;\n',
            "node_modules/effect/dist/Option.d.ts":
                'export type Option<T> = {value:T}|null;\n'
                'export declare function some<T>(x:T): {value:T};\n'
                'export declare function none<T=never>(): null;\n'
                'export declare function isOption(x:unknown): boolean;\n',
            "node_modules/effect/dist/Lookalike.d.ts":
                'export interface Effect {readonly "~effect/Effect": string}\n'
                'export declare function succeed(x:unknown):unknown;\n',
            "node_modules/effect/dist/Function.d.ts":
                'export declare function pipe<A,B>(a:A, f:(a:A)=>B):B;\n'
                'export declare function pipe<A,B,C>(a:A, f:(a:A)=>B, g:(b:B)=>C):C;\n',
            "main.ts":
                'import * as Effect from "effect/Effect";\nimport * as Option from "effect/Option";\n'
                'import {map, succeed as ok} from "effect/Effect";\nimport {some} from "effect/Option";\n'
                'declare const box: {pipe(f:(x:number)=>unknown): unknown};\n'
                'declare const action: Effect.Effect<number,string>;\n'
                'import { catch as recover } from "effect/Effect";\n'
                '// @effect-diagnostics-next-line EFFECTSUCCEEDWITHVOID:off\n'
                'export const suppressed = Effect.succeed(undefined);\n'
                '// @effect-diagnostics effectSucceedWithVoid:error\n'
                'export const raised = Effect.succeed(undefined);\n'
                '// @effect-diagnostics-next-line *:message\n'
                'export const message = Effect.succeed(undefined);\n'
                '// @effect-diagnostics-next-line effectSucceedWithVoid:off\n'
                'export const unrelated = 1;\n'
                '// @effect-diagnostics effectSucceedWithVoid:warn\n'
                'export const catchAlone = Effect.catch(()=>ok(1));\n'
                'export const catchDirect = Effect.catch(action,()=>ok(1));\n'
                'export const catchAlias = recover(action,function(){return ok(1);});\n'
                'export const catchAll = apply(action,Effect.catchAll(()=>ok(3)));\n'
                'export const unpaired = Effect.catchAll(()=>ok(3))(action);\n'
                'export function shadow(ok:(n:number)=>Effect.Effect<number>) {return Effect.catch(action,()=>ok(1));}\n'
                'export const catchApplied = Effect.catch(()=>ok(2))(action);\n'
                'export const catchPipe = apply(action,Effect.catch(()=>ok(1)));\n'
                'export const catchParam = apply(action,Effect.catch(err=>ok(err.length)));\n'
                'import {fail as reject} from "effect/Effect";\n'
                'declare const enabled:boolean;\n'
                'export const refail = recover(action,e=>e.length ? reject(e) : ok(1));\n'
                'export const refailCause = apply(action, Effect.catchCause(e=>{if(e.length)return ok(1);return Effect.failCause(e);}));\n'
                'export const bothFail = recover(action,e=>e.length ? reject(e) : reject(e));\n'
                'export const replaced = recover(action,e=>e.length ? reject("other") : ok(1));\n'
                'export const independent = recover(action,e=>enabled ? reject(e) : ok(1));\n'
                'export const deferred = recover(e=>e.length ? reject(e) : ok(1));\n'
                'export const catchStatements = apply(action,Effect.catch(()=>{const n=1;return ok(n);}));\n'
                'export const standalone = Effect.map(Option.some);\n'
                'export const direct = Effect.map(1, Option.some);\n'
                'export const forward = map(1, x => some(x));\n'
                'export const typed = map(1, (x:number) => some(x));\n'
                'export const curried = map(some)(2);\n'
                'export const piped = box.pipe(Effect.map(Option.some));\n'
                'export const empty = Effect.succeed((void 0));\n'
                'export const explicit = ok<undefined>(undefined);\n'
                'export const keep = ok(void 1);\n'
                'export const one = ok(Option.some<number>(1));\n'
                'export const none = ok(Option.none());\n'
                'export const typedNone = ok(Option.none<number>());\n'
                'import {pipe as apply} from "effect/Function";\nimport * as Fake from "effect/Lookalike";\n'
                'export const fake = Fake.succeed(undefined);\n'
                'export const pipelineSome = apply(1, some, ok);\n'
                'export const pipelineNone = apply(Option.none(), ok);\n'
                'export const pipelineMap = apply(3, Effect.map(some));\n'
                'export function local(Effect:{succeed(x:unknown):unknown}) { return Effect.succeed(undefined); }\n',
        },
    ),
    "effect_unstable_imports": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"esnext","moduleResolution":"bundler","target":"es2022",'
                             '"plugins":[{"name":"@effect/language-service","diagnosticSeverity":{"unstableApiUsage":"error"},'
                             '"allowedUnstableApis":["effect/tools#allowed"]}]},"files":["main.ts"]}',
            "node_modules/effect/package.json":
                '{"name":"effect","version":"4.0.1","exports":{".":{"types":"./dist/index.d.ts"},'
                '"./tools":{"types":"./dist/tools.d.ts"}}}',
            "node_modules/effect/dist/index.d.ts":
                'export * as Tools from "./tools.js";\n'
                'export { /** @stability unstable */ run as execute } from "./tools.js";\n',
            "node_modules/effect/dist/tools.d.ts":
                '/**\n * @stability unstable\n */\nexport declare const run: () => number;\n'
                '/** @stability unstable */\nexport declare const allowed: number;\n'
                '/** @stability unstable */\nexport interface Report { value: number }\n'
                'export declare class Service {\n'
                '    /** @stability unstable */\n    static readonly count: number;\n}\n'
                'export declare const stable: number;\n',
            "main.ts":
                'import { Tools, execute } from "effect";\n'
                'import { run as alias } from "effect/tools";\n'
                'export const wrong: string = Tools.run();\n'
                'export const values = [alias(), Tools.allowed, Tools.stable];\n'
                'export type Runner = typeof Tools.run;\n'
                'export function report(input: Tools.Report) { return input.value + Tools.Service.count; }\n'
                'export const value = execute();\n'
                'export function local(Tools: {run(): void}) { Tools.run(); }\n'
                'export const methods = { convert<T>(report: Tools.Report, x: T): T { return x; },\n'
                '    missing(input: UnresolvedMethodParameter): void {} };\n'
                'export async function load() {\n'
                '    const {Tools: remote} = await import("effect");\n'
                '    const wrong: string = remote.run();\n'
                '    return remote.stable;\n}\n',
        },
    ),
    "jsx_namespace_component_alias": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve"},"files":["entry.tsx"]}',
            "root.d.ts":
                'export declare function Dialog<T>(props: Dialog.Props<T>): null;\n'
                'export interface RootProps<U> { open?: boolean; onChange?: (open: boolean) => void; '
                'value?: U; onValue?: (input: U) => void }\n'
                'export declare namespace Dialog { type Props<T> = RootProps<T> }\n',
            "parts.ts": 'export { Dialog as Root } from "./root";\n',
            "pkg.ts": 'export * as Primitive from "./parts";\n',
            "ui.ts": 'import { Primitive } from "./pkg";\nconst Dialog = Primitive.Root;\nexport {Dialog};\n',
            "entry.tsx":
                'import {Dialog} from "./ui";\nimport {Dialog as Direct} from "./root";\n'
                'export const view = <Dialog value="s" onChange={open => { const wrong: number = open; }} '
                'onValue={item => item} />;\n'
                'export const direct = <Direct value="s" onChange={open => { const wrong: number = open; }} />;\n',
        },
    ),
    "jsx_type_query_component_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve"},"files":["screen.tsx"]}',
            "access.ts":
                'type Base = Readonly<{ label?: string; version?: number }>;\n'
                'type Action = Readonly<{ action?: (name: string) => void }>;\n'
                'export interface Access extends Readonly<Omit<Base, keyof Action | "version"> & Omit<Action, keyof {}>> {}\n',
            "view.d.ts":
                'import type {Access} from "./access";\n'
                'type Layout = Readonly<{ onLayout?: (event: {width: number}) => void; action?: (id: number) => void }>;\n'
                'interface Props extends Readonly<Omit<Layout, keyof Access | keyof {}> & Omit<Access, keyof {}>> {}\n'
                'declare function View(props: Omit<Props, "ref"> & {ref?: unknown}): null;\n'
                'declare const NativeView: typeof View;\nexport default NativeView;\n'
                'declare const Button: (props: {click: (pressed: boolean) => void}) => null;\n'
                'declare const Memo: typeof Button;\nexport declare const Wrapped: typeof Memo;\n',
            "screen.tsx":
                'import View, * as Controls from "./view";\n'
                'export const view = <View onLayout={event => { const wrong: string = event.width; }} />;\n'
                'export const action = <View action={name => { const wrong: number = name; }} />;\n'
                'export const button = <Controls.Wrapped click={pressed => { const wrong: number = pressed; }} />;\n'
                'declare function Local(props: {change: (value: number) => void}): null;\n'
                'declare const Wrapper: typeof Local;\n'
                'export const local = <Wrapper change={value => { const wrong: boolean = value; }} />;\n',
        },
    ),
    "default_class_identifier_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","jsx":"preserve","outDir":"dist"},'
                             '"files":["screen.tsx"]}',
            "list.d.ts": 'declare class List<T> { constructor(props: {rows: T[]}); row: T }\nexport default List;\n',
            "barrel.ts": 'export {default as List} from "./list";\n',
            "field.ts": 'interface Field { name: string }\nexport default Field;\n',
            "group.ts": 'import List from "./list";\nexport default (List);\n',
            "screen.tsx":
                'import {List} from "./barrel";\nimport Field from "./field";\nimport Group from "./group";\n'
                'export const list: List<string> = new List<string>({rows: []});\n'
                'export const view = <List<string> rows={["one"]} />;\n'
                'export function field(value: Field) { const wrong: number = value.name; }\n'
                'export type Invalid = Group<string>;\n',
        },
    ),
    "value_imports_and_library_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "dep.ts": 'export const value = 1;\nexport interface Fields { custom: boolean }\n',
            "main.ts":
                'import * as Array from "./dep";\n'
                'import {value as ReadonlyArray, value as Pick, Fields as Omit} from "./dep";\n'
                'const Record = 1;\n'
                'export function use(values: Array<number>, names: ReadonlyArray<string>,\n'
                '    table: Record<"size", number>, selected: Pick<{label: string}, "label">, custom: Omit) {\n'
                '    values.map(value => { const wrong: string = value; });\n'
                '    names.map(name => { const wrong: boolean = name; });\n'
                '    const wrongSize: string = table.size;\n'
                '    const wrongLabel: number = selected.label;\n'
                '    const wrongCustom: string = custom.custom;\n'
                '}\n',
        },
    ),
    "node_url_string_receivers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2023",'
                             '"lib":["ES2023"],"types":["node"]},"files":["main.ts"]}',
            "node_modules/@types/node/index.d.ts": 'import "./url";\n',
            "node_modules/@types/node/url.d.ts":
                'declare class NodeURL { constructor(input: string); pathname: string; hostname: string }\n'
                'declare global { interface URL extends NodeURL {} var URL: typeof NodeURL }\n'
                'export {};\n',
            "main.ts":
                'export function parse(input: string, typed: URL) {\n'
                '    const address = new URL(input);\n'
                '    address.pathname.split("/").filter(part => { const wrong: number = part; return part.length > 0; });\n'
                '    new URL(input).hostname.split(".").findLast(part => { const wrong: number = part; return part.length > 0; });\n'
                '    const wrong: number = typed["pathname"];\n'
                '}\n'
                'export function shadow(URL: any) {\n'
                '    new URL("https://example.com").pathname.split("/").map(part => part);\n'
                '}\n',
        },
    ),
    "static_block_await_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2022"},"files":["main.ts"]}',
            "main.ts": """\
declare const source: any;
let await: any;
class Scope {
    static { let await = 1; }
    static { const { await } = source; }
    static { let { await: alias } = source; }
    static { function await() {} }
    static { async function await() {} }
    static { class await {} }
    static { (function await() {}); (class await {}); }
    static { try {} catch (await) {} }
    static { for (const await of source) {} }
    static {
        function nested(await) { return await; }
        class Inner { await = 1; x = await; read() { return await; } }
        (() => await)();
        ({await: 1, method() { return await; }});
    }
}
""",
        },
    ),
    "static_block_await_expressions": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2022"},"files":["main.ts"]}',
            "main.ts": """\
class Scope {
    static { await; }
    static { ({ [await]: 1 }); }
    static { class Inner { [await] = 2; } }
    static { ({ await }); }
    static { await: while (true) { break await; } }
    static { const f = (await) => 1; const g = await => 2; }
    static { const h = (await: string) => 1; }
    static { enum await {} }
    static { interface await {} }
    static { type await = string; }
    static { call(await, 1); }
}
""",
        },
    ),
    "catch_binding_without_strict_null_checks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015","strictNullChecks":false,'
                             '"useUnknownInCatchVariables":true},"files":["main.ts"]}',
            "main.ts":
                'try {} catch ({}) {}\n'
                'try {} catch ({ toString, constructor: ctor }) { toString; ctor; }\n'
                'try {} catch ({ message, valueOf, ...rest }) { message; valueOf; rest; }\n'
                'try {} catch ({ nested: { x } }: unknown) { x; }\n'
                'try {} catch ({ ["key"]: alias, code = 123 }) { alias; code; }\n'
                'declare const key: string, marker: unique symbol;\n'
                'try {} catch ({ [key]: a, [marker]: b }) { a; b; }\n'
                'try {} catch ({ message }: any) { message; }\n'
                'try {} catch ([value]: unknown) { value; }\n',
        },
    ),
    "computed_class_writes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
const key = Symbol();
const fixed = Symbol();
class Slots {
    get [Symbol.hasInstance]() { return ""; }
    set [Symbol.hasInstance](value) {}
    get [key]() { return ""; }
    set [key](value: number) {}
    readonly [fixed] = 1;
    static set ["size"](value: number) {}
    get ["count"]() { return 1; }
    update() { this[key] = ""; }
}
(new Slots)[Symbol.hasInstance] = 0;
(new Slots)[Symbol.hasInstance] = "";
const slots = new Slots();
slots[key] = "";
slots[key] = 0;
slots[fixed] = 1;
slots.count = 2;
Slots.size = "";
Slots["size"] = 0;
""",
        },
    ),
    "computed_class_indexes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
declare let text: string, count: number;
class Slots {
    [text]: number;
    [count] = count;
    [+text]: typeof text;
    [text + count] = 2;
}
class Mixed {
    [text]: number;
    [count]: boolean;
    [count + 1] = "bad";
}
class Named {
    [text] = 1;
    label = "";
    [+text] = "ok";
}
class Declared {
    [key: string]: number;
    [position: number]: number;
    [+text] = "bad";
}
declare let either: string | number;
class UnionKey {
    [either]: number;
    [+text] = false;
}
class NumericFields {
    [key: string]: number;
    [count] = "bad";
}
""",
        },
    ),
    "computed_key_boxed_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
declare const key: String;
class Keys {
    static get [<String>"a"]() { return 1; }
    [1 as Number]() {}
    [key]() {}
    ["" as string]() {}
    ["" as String | any]() {}
    [new Date()]() {}
    [[0] as const]() {}
    [Symbol()]() {}
}
const record = { [new String()]: 1, [<unknown>0]: 2, ["a" as string | String]: 3, [0 as any]: 4 };
""",
        },
    ),
    "computed_key_type_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
declare function nameOf<A, B = number>(): string;
class Keys<T, U> {
    [nameOf<T>()]() {}
    static [nameOf<T, U>()]() {}
    [nameOf<Array<U>>()]() {}
    [nameOf<string>()]() {}
    [nameOf<V>()]<V>() {}
    ["" as T]() {}
    read() { return { [nameOf<T>()]: 1 }; }
}
function outer<A>() {
    class Local<B> {
        [nameOf<A>()]() {}
        [nameOf<B>()]() {}
    }
}
""",
        },
    ),
    "computed_key_super_calls": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
class Base { key = "name"; }
class Keys extends Base {
    constructor() {
        super();
        () => ({ [(super(), "key")]() {} });
    }
    read() { return { [super.key]: 0, [(super(), "other")]: 1 }; }
    [(() => { super(); return "name"; })()]() {}
}
""",
        },
    ),
    "rest_call_arity_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
function rows(...[[a, b], [c, d]]) {}
function tail(...[a, b, ...rest]) {}
function pair(first, ...[second, third = 0]) {}
function typed(...[a, b]: number[]) {}
function fixed(...items: [number, number]) {}
function gap(...[a, , b = 1]) {}
function returns(...items: [number, void]) {}
function messages(...items: [number, ...string[]]) {}
rows([[1, 2]]);
rows([1, 2], [3, 4]);
rows([1, 2], [3, 4], [5, 6]);
tail(1);
tail(1, 2, 3);
pair(1);
pair(1, 2);
pair(1, 2, 3, 4);
typed();
fixed();
fixed(1, 2, 3);
gap();
gap(1);
returns();
returns(1);
returns(1, 2);
messages();
messages(1, "ok", 3);
const values: number[] = [];
tail(...values);
fixed(...values);
""",
        },
    ),
    "rest_call_arity_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
declare function invoke<T extends unknown[]>(handler: (...args: T) => void, ...args: T): void;
declare function forward<F extends (...args: any[]) => any>(fn: F, ...args: Parameters<F>): void;
declare function independent<T extends unknown[]>(handler: (...args: T) => void, ...args: unknown[]): void;
invoke((x: number, y: number) => x + y);
invoke((x: number, y: number) => x + y, 1, 2);
invoke((x: number, y: number) => x + y, 1, 2, 3);
invoke((x: number, ...others: number[]) => x);
forward(function* (x: string) {});
forward((x: string, y?: string) => x);
forward((x: string, y?: string) => x, "ok");
forward(() => 1, "extra");
independent((x: number) => x);
""",
        },
    ),
    "argument_map_entries": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
function rows(...[[k, v], second]: [string, number][]) {}
function pairs(...args: [number, boolean][]) {}
function names(...args: ([string])[]) {}
rows(new Map([["name", 1]]));
rows(...new Map([["name", 1]]));
rows(...new Map([["name", false]]));
rows(...new Map<boolean, number>());
rows(...new Map());
rows(new Map());
pairs(...new Map<number, boolean>());
pairs(...new Map<number, string>());
names(...new Map<string, number>());
""",
        },
    ),
    "argument_map_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
function pair([a, b]) {}
function first([a, ...tail]) {}
function collect([...entries]) {}
function rows(...[[a, b], [c, d]]) {}
pair(new Map<string, number>());
first(new Map([[1, true]]));
collect(new Map([[1, true]]));
rows(new Map(), new Map());
rows(new Map());
""",
        },
    ),
    "argument_iterator_instances": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
class Item { id = 1; }
class Sequence {
    next() { return { value: new Item(), done: false as const }; }
    [Symbol.iterator]() { return this; }
}
class Stream {
    next() { return { value: new Sequence(), done: false }; }
    [Symbol.iterator]() { return this; }
}
function pair([a, b]) {}
function tail([a, ...b]) {}
function whole([...items]) {}
function list([a, b]: Item[]) {}
function matrix([[a], b]: Item[][]) {}
function rest(...[a, b]: Item[]) {}
function pairs(...items: [Item, Item][]) {}
const seq = new Sequence();
pair(seq);
tail(new Sequence());
whole(new Sequence());
list(new Sequence());
matrix(new Stream());
rest(new Sequence());
rest(...new Sequence());
pairs(...new Stream());
pairs([new Item(), new Item()]);
""",
        },
    ),
    "argument_iterator_instances_typed": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts": """\
class Entry { key = "k"; }
class Sized { length = 2; }
class Entries extends Array<Entry> {}
function array(values: readonly Entry[]) {}
function tuple(values: [Entry, Entry]) {}
function batch(...values: Entry[]) {}
array(new Entries());
array(new Sized());
tuple(new Entry());
batch(new Entry());
batch(new Sized(), new Sized());
""",
        },
    ),
    "assignment_iterator_instances": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015"},"files":["main.ts"]}',
            "main.ts":
                'class Base { id = 1; }\n'
                'class Item extends Base { label = ""; }\n'
                'class Sequence {\n'
                '    next() { return { value: new Item(), done: false }; }\n'
                '    [Symbol.iterator]() { return this; }\n'
                '}\n'
                'let base: Base, item: Item, items: Item[], text: string, words: string[];\n'
                '[base, item, ...items] = new Sequence();\n'
                '[text, ...words] = new Sequence();\n'
                '[words, ...text] = new Sequence();\n'
                'type Words = string[]; let alias: Words;\n'
                '[alias] = new Sequence();\n'
                'class Strings extends Array<string> {}\n'
                'class Lists {\n'
                '    next() { return { value: new Strings(), done: false }; }\n'
                '    [Symbol.iterator]() { return this; }\n'
                '}\n'
                '[words, alias] = new Lists();\n'
                'const fixed: string = ""; [fixed] = new Sequence();\n'
                'function read(local: number, rest: readonly boolean[]) {\n'
                '    [, local, ...rest] = new Sequence();\n'
                '}\n',
        },
    ),
    "assignment_iterator_instances_unchecked": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2015",'
                             '"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts":
                'class Entry { data = 1; }\n'
                'class Entries {\n'
                '    next() { return { value: new Entry(), done: false }; }\n'
                '    [Symbol.iterator]() { return this; }\n'
                '}\n'
                'type Words = string[]; let alias: Words;\n'
                'let text: string, words: string[], entry: Entry, entries: Entry[];\n'
                '[text, alias, entry, ...words] = new Entries();\n'
                '[...entries] = new Entries();\n',
        },
    ),
    "switch_indexed_literals_unchecked": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022",'
                             '"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts":
                'declare function unreachable(value: never): never;\n'
                'function select() {\n'
                '    const value = ["start" as const][Math.random()];\n'
                '    switch (value) { case "start": case undefined: return; default: unreachable(value); }\n'
                '}\n'
                'function numeric(i: number) {\n'
                '    const next = ([1, 2] as const)[i];\n'
                '    switch (next) { case 1: case 2: case undefined: return; default: unreachable(next); }\n'
                '}\n'
                'function partial(i: number): number {\n'
                '    const value = ["start" as const][i];\n'
                '    switch (value) { case "start": return 1; }\n'
                '}\n',
        },
    ),
    "indexed_string_array_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022",'
                             '"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts":
                'export function pathParts(repository: string | null | undefined, index: number, fallback: string) {\n'
                '    const query = (repository ?? "").split(/[?#]/)[0]?.trim() ?? "";\n'
                '    const path = query.slice(query.indexOf("://") + 3);\n'
                '    path.split("/").filter(part => { const wrong: number = part; return part.length > 0; });\n'
                '    const paths = repository?.split("/") ?? [];\n'
                '    (paths[index] ?? fallback).split("/").map(part => { const wrong: number = part; });\n'
                '    const first: string = path.split("/")[0];\n'
                '    return first;\n'
                '}\n'
                'export function guarded(value: string): string {\n'
                '    const parts = value.split("/");\n'
                '    if (!parts[0] || !parts[1]) return "";\n'
                '    const first: string = parts[0];\n'
                '    const second: string = parts[1];\n'
                '    const wrong: string = parts[2];\n'
                '    return first + second + wrong;\n'
                '}\n',
        },
    ),
    "delete_index_signature_effect": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","files":["main.ts","dictionary.d.ts","global.d.ts"]}',
            "base.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true,"skipLibCheck":true,'
                         '"plugins":[{"name":"@effect/language-service"}]}}',
            "dictionary.d.ts":
                'declare namespace Host { interface Dictionary<T> { [key: string]: T | undefined } }\n',
            "global.d.ts":
                'export {};\n'
                'declare global {\n'
                '    var host: Host.Process;\n'
                '    namespace Host {\n'
                '        interface Env extends Dictionary<string> { OPTIONAL?: string }\n'
                '        interface Process { env: Env }\n'
                '    }\n'
                '}\n',
            "main.ts":
                'export function clear(env: Host.Env) {\n'
                '    delete host.env.UNKNOWN;\n'
                '    delete env.UNKNOWN;\n'
                '    delete env["UNKNOWN"];\n'
                '    delete env.OPTIONAL;\n'
                '    const local: { required: string | undefined; optional?: string } = { required: undefined };\n'
                '    delete local.required;\n'
                '    delete local.optional;\n'
                '}\n',
        },
    ),
    "delete_dom_dataset_entries": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true,'
                             '"plugins":[{"name":"@effect/language-service"}]},"files":["app.ts","shadow.ts"]}',
            "app.ts":
                'declare global { interface Document { transitionReady?: boolean } }\n'
                'type TransitionDoc = Document & { transition?: () => void };\n'
                'export function clear({ node }: { node: HTMLDivElement }, maybe: DOMStringMap | undefined) {\n'
                '    const reset = () => { delete node.dataset.active; };\n'
                '    const root = document.documentElement;\n'
                '    delete root.dataset.current;\n'
                '    const doc = document as TransitionDoc;\n'
                '    delete doc.documentElement.dataset.transition;\n'
                '    delete node.dataset["active"];\n'
                '    delete node.dataset["toString"];\n'
                '    delete maybe?.active;\n'
                '    delete node.dataset;\n'
                '    reset();\n}\n',
            "shadow.ts":
                'type HTMLElement = { dataset: { flag?: string } };\n'
                'export function clear(node: HTMLElement, document: { documentElement: HTMLElement }) {\n'
                '    delete node.dataset.flag;\n'
                '    delete document.documentElement.dataset.flag;\n}\n',
        },
    ),
    "imported_class_predicate_unions": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["main.ts"]}',
            "main.ts": (
                'import * as M from "./models";\n'
                'import * as S from "./sdk";\n'
                'const label = S.match(M.Label);\n'
                'const messages = S.match(M.messages);\n'
                'const maybe = S.match(M.maybe);\n'
                'export function single(input: unknown) {\n'
                '  if (label(input)) { const wrong: number = input.message; }\n'
                '}\n'
                'export function both(input: unknown) {\n'
                '  if (messages(input)) { const wrong: number = input.message; }\n'
                '}\n'
                'export function partial(input: unknown) {\n'
                '  if (maybe(input)) { const valid: object = input; }\n'
                '}\n'
                'export function outside(input: unknown) { return input.message; }\n'
            ),
            "models.ts": (
                'import * as S from "./sdk";\n'
                'export class Label extends S.model<Label>()("label") { get message(): string { return "ok"; } }\n'
                'export class Count extends S.model<Count>()("count") { get message(): string { return "one"; } }\n'
                'export class Marker extends S.model<Marker>()("marker") {}\n'
                'export const messages = S.union([Label, Count]);\n'
                'export const maybe = S.union([Label, Marker]);\n'
            ),
            "sdk.d.ts": (
                'export interface Schema<T> { readonly value: T }\n'
                'export declare function match<S extends Schema<unknown>>(schema: S): <I>(input: I) => input is I & S["value"];\n'
                'interface Model<S> { readonly value: S; new(): object }\n'
                'export declare const model: <S = never>() => {\n'
                '  (tag: string): [S] extends [never] ? never : Model<S>;\n'
                '  (tag: number): [S] extends [never] ? never : Model<S>;\n'
                '};\n'
                'export declare function union<const S extends readonly Schema<unknown>[]>(schemas: S): Schema<{ [K in keyof S]: S[K]["value"] }[number]>;\n'
            ),
        },
    ),
    "returned_indexed_type_predicates": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["app.ts"]}',
            "schema.d.ts":
                'export interface Schema<T> { readonly Type: T }\n'
                'export declare const count: Schema<number>;\n'
                'export declare const row: Schema<{ label: string }>;\n'
                'export declare const opaque: Schema<unknown>;\n'
                'export declare function record<F extends Record<string, Schema<unknown>>>(fields: F):\n'
                '    Schema<{ [K in keyof F]: F[K]["Type"] }>;\n'
                'export declare function predicate<S extends Schema<unknown>>(schema: S):\n'
                '    <I>(input: I) => input is I & S["Type"];\n'
                'interface Model<Self> { readonly Type: Self; new (): object }\n'
                'export declare const model: <Self = never>() => {\n'
                '    (name: string): [Self] extends [never] ? never : Model<Self>;\n'
                '    (name: number): [Self] extends [never] ? never : Model<Self>;\n'
                '};\n',
            "api.d.ts":
                'import * as Schema from "./schema";\n'
                'export declare const predicate: typeof Schema.predicate;\n'
                'export { count, row, opaque, model, record } from "./schema";\n',
            "guards.ts":
                'import * as S from "./api";\n'
                'class Job extends S.model<Job>()("job") { total: number = 1; }\n'
                'export const isJob = S.predicate(Job);\n'
                'export const isNumber = S.predicate(S.count);\n'
                'export const isRow = S.predicate(S.row);\n'
                'export const isOpaque = S.predicate(S.opaque);\n'
                'const isMapped = S.predicate(S.record({ count: S.count }));\n'
                'const local: { Type: number } = S.count;\n'
                'const isLocal = S.predicate(local);\n'
                'export function checkLocal(input: unknown) {\n'
                '    if (isMapped(input)) { const wrong: string = input.count; }\n'
                '    if (isLocal(input)) { const wrong: string = input; }\n'
                '}\n',
            "app.ts":
                'import * as Guards from "./guards";\n'
                'import { isNumber, isRow, isOpaque } from "./guards";\n'
                'export function check(input: unknown) {\n'
                '    if (Guards.isJob(input)) { const wrong: string = input.total; }\n'
                '    if (isNumber(input)) { const wrong: string = input; }\n'
                '    if (isRow(input)) { const wrong: number = input.label; }\n'
                '    else { input.label; }\n'
                '    if (isOpaque(input)) { input.label; }\n'
                '    input.label;\n'
                '}\n',
        },
    ),
    "imported_predicate_class_members": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"module":"esnext","moduleResolution":"bundler",'
                             '"plugins":[{"name":"@effect/language-service","diagnosticSeverity":'
                             '{"unstableApiUsage":"error"}}]},"files":["app.ts"]}',
            "node_modules/effect/package.json":
                '{"name":"effect","version":"4.0.1","exports":{"./http":{"types":"./dist/http.d.ts"}}}',
            "node_modules/effect/dist/http.d.ts":
                'export declare class ClientError {\n'
                '    /** @stability unstable */\n    get response(): string;\n'
                '}\n'
                'export declare const isClientError: (value: unknown) => value is ClientError;\n'
                'declare const brand: unique symbol;\n'
                'export declare class Branded {\n    readonly [brand]: true;\n'
                '    /** @stability unstable */\n    get label(): string;\n}\n'
                'export declare function isBranded(value: unknown): value is Branded;\n',
            "guards.ts":
                'import type { ClientError } from "effect/http";\n'
                'export declare function matches(value: unknown): value is ClientError;\n',
            "app.ts":
                'import * as Http from "effect/http";\n'
                'import { matches } from "./guards";\n'
                'const failureOf = (x: unknown): Http.ClientError | undefined => matches(x) ? x : undefined;\n'
                'export function status(x: unknown) { const failure = failureOf(x); return failure?.response; }\n'
                'export function run(value: unknown, enabled: boolean) {\n'
                '    if (Http.isClientError(value) && value.response) {\n'
                '        const response: string = value.response;\n'
                '        const copy = response; copy.length;\n'
                '        let mutable = response; mutable.length;\n'
                '        value.missing;\n    }\n'
                '    if (matches(value)) {\n'
                '        if (enabled) { value.response; }\n'
                '        value = 0;\n    }\n'
                '    if (Http.isBranded(value)) { value.label; }\n'
                '    value.response;\n}\n',
        },
    ),
    "imported_predicate_object_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["app.ts"]}',
            "models.d.ts":
                'export interface Group { items: readonly { count: number }[] }\n',
            "guards.d.ts":
                'import type { Group } from "./models";\n'
                'interface List { entries: readonly string[]; label: string | number }\n'
                'export declare const isList: (input: unknown) => input is List;\n'
                'export declare function isGroup(input: unknown): input is Group;\n',
            "app.ts":
                'import * as Guards from "./guards";\n'
                'import { isGroup } from "./guards";\n'
                'export function check(value: unknown) {\n'
                '    const list = Guards.isList(value)\n'
                '        ? value.entries.map(entry => { const wrong: number = entry; })\n'
                '        : [];\n'
                '    if (isGroup(value)) {\n'
                '        value.items.map(item => { const wrong: string = item.count; });\n'
                '    } else { value.items; }\n'
                '    if (Guards.isList(value) && typeof value.label === "string") {\n'
                '        const label: string = value.label;\n'
                '        const wrong: number = value.label;\n'
                '    }\n'
                '    return list;\n'
                '}\n',
        },
    ),
    "jsx_inferred_properties_and_presence_guards": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsx"},"files":["view.tsx"]}',
            "model.ts":
                'export type Choice =\n'
                '    | { items: string[]; label?: string; amount: number }\n'
                '    | { label: string; amount: string };\n'
                'export function sizing(count: number) {\n'
                '    return { label: `item:${count}`, count };\n'
                '}\n',
            "view.tsx":
                'import { sizing, type Choice } from "./model";\n'
                'function Label(props: { text?: string }) { return null; }\n'
                'export function view(props: { sizing: ReturnType<typeof sizing>; choice: Choice }) {\n'
                '    const wrong: number = props.sizing.label;\n'
                '    const choice = props.choice;\n'
                '    return "items" in choice\n'
                '        ? <Label key={props.sizing.label} text={choice.label} />\n'
                '        : <Label key={choice.amount} text={choice.label} />;\n'
                '}\n'
                'type Local = { value: number; extra: number } | { value: string };\n'
                'export function local(input: Local) {\n'
                '    if ("extra" in input) { const wrong: string = input.value; }\n'
                '    else { const wrong: number = input.value; }\n'
                '}\n'
                'type Maybe = { value: number; extra?: number } | { value: string };\n'
                'export function maybe(input: Maybe) {\n'
                '    if ("extra" in input) { const wrong: string = input.value; }\n'
                '    else { const valid: number | string = input.value; }\n'
                '}\n',
        },
    ),
    "arity_of_imported_factory_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "factory.ts":
                'import type { Command } from "missing-types";\n'
                'export declare function make<W>(command: Command<W>): (value: W) => Promise<string>;\n'
                'export declare function withRest(): (seed: number, ...values: number[]) => void;\n'
                'export declare function withVoid(): (value: void) => void;\n',
            "api.ts":
                'import { make } from "./factory";\n'
                'export function init() {\n'
                '  const run = make({});\n'
                '  const save = (label: string, urgent?: boolean) => label;\n'
                '  return { run, save, ignored: 1 };\n'
                '}\n',
            "main.ts":
                'import { init } from "./api";\n'
                'import { make, withRest, withVoid } from "./factory";\n'
                'export function exercise() {\n'
                '  const direct = make({});\n'
                '  direct();\n'
                '  make({})();\n'
                '  const team = init();\n'
                '  team.run();\n'
                '  team["run"]();\n'
                '  const { run: job, save } = team;\n'
                '  job();\n'
                '  save();\n'
                '  team.save("name", true, 1);\n'
                '  team.run("ok");\n'
                '  withRest()();\n'
                '  withRest()(1, 2);\n'
                '  withVoid()();\n'
                '}\n'
                'const { run: top } = init();\n'
                'top();\n',
        },
    ),
    "imported_discriminated_union_array_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022"},"files":["input.ts"]}',
            "provider.ts":
                'type Raw = { kind: "message"; text: string } | { kind: "skip"; ignored: string };\n'
                'type Content = Extract<Raw, { kind: "message" }>\n'
                '    | { kind: "rows"; values: number[] } | { kind: "labels"; values: string[] };\n'
                'export type Entry = Content & { active?: boolean };\n'
                'export declare function feed(): readonly Entry[];\n'
                'type Opaque = { kind: "opaque"; values: any };\n'
                'export declare function opaque(): Array<Opaque & { values: number[] }>;\n',
            "input.ts":
                'import { feed, opaque, type Entry } from "./provider";\n'
                'feed().forEach(entry => {\n'
                '    if (entry.kind === "rows") entry.values.forEach(value => { const wrong: string = value; });\n'
                '    if (entry.kind === "labels") entry.values.map(value => { const wrong: number = value; });\n'
                '});\n'
                'export function run(entries: ReadonlyArray<Entry>, entry: Entry) {\n'
                '    entries.forEach(item => item["kind"] === "rows" && item.values.map(n => n + 1));\n'
                '    if (entry.kind === "rows") entry.values.forEach(value => { const wrong: string = value; });\n'
                '}\n'
                'const picked = feed().filter(entry => "rows" === entry["kind"]).slice(0).map(entry => entry);\n'
                'picked.forEach(entry => entry.values.map(value => { const wrong: string = value; }));\n'
                'const flattened = feed().flatMap(entry => entry.kind === "labels" && entry.active ? [entry] : []);\n'
                'flattened[0]?.values.map(value => { const wrong: number = value; });\n'
                'const first = picked.at(0);\n'
                'first?.values.map(value => { const wrong: string = value; });\n'
                'const found = feed().find(entry => entry.kind === "labels");\n'
                'found?.values.map(value => { const wrong: number = value; });\n'
                'opaque().forEach(entry => entry.values.map(value => value));\n',
        },
    ),
    "callback_context_from_imported_return_type": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["input.ts"]}',
            "provider.ts":
                'export interface Result { items: { name: string }[] }\n'
                'export declare function make(): Result;\n'
                'export declare function list(): number[];\n'
                'export declare function count(): number;\n',
            "input.ts":
                'import * as provider from "./provider";\n'
                'import { count, make } from "./provider";\n'
                'const wrong: ReturnType<typeof count> = "wrong";\n'
                'export function check(result: ReturnType<typeof make>, rows: ReturnType<typeof provider.list>) {\n'
                '    result.items.forEach(item => { const wrong: number = item.name; });\n'
                '    rows.map(row => { const wrong: string = row; });\n'
                '}\n',
        },
    ),
    "callback_context_from_imported_parameter_intersection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["input.ts"]}',
            "provider.ts":
                'export declare function base(props: { onRefresh(): void }): void;\n'
                'export declare function list(): { items: readonly { title: string }[] };\n',
            "wrapper.ts":
                'import type { base } from "./provider";\n'
                'export declare function wrap(props: Parameters<typeof base>[0]): void;\n',
            "input.ts":
                'import * as provider from "./provider";\n'
                'import { wrap } from "./wrapper";\n'
                'type Extra = { section: ReturnType<typeof provider.list> };\n'
                'export function direct(props: Parameters<typeof provider.base>[0] & Extra) {\n'
                '    props.section.items.map(row => { const wrong: number = row.title; });\n'
                '}\n'
                'export function forwarded(props: Parameters<typeof wrap>[0] & Extra) {\n'
                '    props.section.items.map(row => { const valid: string = row.title; });\n'
                '}\n',
        },
    ),
    "contextual_object_arguments_of_imported_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "session.ts":
                'interface Input { write(data: string): Promise<boolean>; ready?(nested: Session): void }\n'
                'export interface Session {\n'
                '    paste: (input: Input) => Promise<void>;\n'
                '    send(id: number, input: Input): void;\n'
                '}\n'
                'export declare function create(): Session;\n',
            "main.ts":
                'import { create } from "./session";\n'
                'const session = create();\n'
                'session.paste({ write: async data => { const bad: number = data; return true; } });\n'
                'session["send"](1, { async write(data) { return data.length > 0; } });\n'
                'const { paste: writeClipboard } = session;\n'
                'writeClipboard({ write: async data => data.length > 0, ready: nested => {\n'
                '    nested.paste({ write: async data => { const bad: number = data; return true; } });\n'
                '} });\n',
        },
    ),
    "narrow_module_const_discriminants": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "source.ts":
                'export type Result = { kind: "rows"; rows: { title: string }[] } | { kind: "empty" };\n'
                'export declare function load(): Result;\n',
            "main.ts":
                'import { load } from "./source";\n'
                'const result = load();\n'
                'export const run = () => {\n'
                '    if (result.kind !== "rows") throw new Error("empty");\n'
                '    result.rows.map(row => { const bad: number = row.title; });\n'
                '    return () => result.rows.map(row => row.title);\n'
                '};\n'
                'export function shadow(result: { kind: "rows"; rows: number[] }) {\n'
                '    if (result.kind === "rows") return result.rows.map(row => row + 1);\n'
                '}\n',
        },
    ),
    "computed_record_key_from_mapped_spread_iteration": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "source.ts":
                'export interface Row { id: string }\n'
                'export interface Token { content: string }\n'
                'export interface Result { tokens: Record<string, readonly Token[]> }\n'
                'export declare function load(): Promise<Result>;\n',
            "main.ts":
                'import { load, type Row } from "./source";\n'
                'function row(id: string): Row { return { id }; }\n'
                'export async function check() {\n'
                '    const line = (i: number) => row(String(i));\n'
                '    const opening = line(0);\n'
                '    const body = Array.from({ length: 2 }, (_, index) => line(index + 1));\n'
                '    const result = await load();\n'
                '    for (const item of [opening, ...body, line(3)]) {\n'
                '        result.tokens[item.id]?.map(token => { const bad: number = token.content; });\n'
                '    }\n'
                '    body.forEach(item => { const bad: number = item.id; });\n'
                '}\n',
        },
    ),
    "contextual_arrays_after_object_rest": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "source.ts":
                'export interface State { removed: string; items: readonly { name: string }[] }\n'
                'export declare function load(): State;\n',
            "main.ts":
                'import { load } from "./source";\n'
                'interface Draft { removed: string; rows: readonly { id: string }[] }\n'
                'declare function draft(): Draft;\n'
                'const { removed, ...moduleRest } = load();\n'
                'moduleRest.items.map(item => { const bad: number = item.name; });\n'
                'export function run() {\n'
                '    const { removed, ...localRest } = draft();\n'
                '    localRest.rows.map(row => { const bad: number = row.id; });\n'
                '}\n',
        },
    ),
    "narrow_mutable_module_primitive": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts":
                'let identity: string | null = null;\n'
                'declare function register(value: string): void;\n'
                'export function check(enabled: boolean) {\n'
                '    if (enabled && identity) {\n'
                '        register(identity);\n'
                '        const bad: number = identity;\n'
                '        identity = null;\n'
                '        register(identity);\n'
                '    }\n'
                '    identity = "new";\n'
                '    register(identity);\n'
                '    if (identity) return () => register(identity);\n'
                '}\n'
                'export function reset(mode: number) {\n'
                '    switch (mode) {\n'
                '        case 1: identity = "one"; break;\n'
                '        default: identity = "other";\n'
                '    }\n'
                '    register(identity);\n'
                '}\n',
        },
    ),
    "function_structural_return_flow_imports": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["input.ts"]}',
            "model.ts":
                'export interface Row { id: number }\n'
                'export interface Entry { kind: "success" | "failure"; status?: "done" }\n'
                'export type OptionalRow = Row | undefined;\n'
                'export type Result = Row | null;\n',
            "public.ts": 'export type { Entry, OptionalRow, Result } from "./model";\n',
            "input.ts":
                'import type { Result } from "./public";\n'
                'import type * as model from "./public";\n'
                'export function partial(b: boolean): Result { if (b) return { id: 1 }; }\n'
                'export function optional(b: boolean): model.OptionalRow { if (b) return { id: 1 }; }\n'
                'export function empty(): model.OptionalRow {}\n'
                'export function complete(kind: model.Entry["kind"]): Result {\n'
                '    switch (kind) { case "success": case "failure": return { id: 1 }; }\n'
                '}\n'
                'export function optionalProperty(entry: model.Entry): Result {\n'
                '    switch (entry.status) { case "done": return { id: 1 }; }\n'
                '}\n',
        },
    ),
    "union_operator_loose_nulls": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false},"files":["input.ts"]}',
            "input.ts":
                'type Key = number | string | null;\n'
                'function check(key: Key, a: string | number | undefined) {\n'
                '  key > 0; a !== false; a + null; a > undefined; key + ""; a > "";\n'
                '}\n',
        },
    ),
    "function_structural_return_flow_nonstrict": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false},"files":["input.ts"]}',
            "input.ts":
                'function partial(b: boolean): { id: number } { if (b) return { id: 1 }; }\n'
                'function primitive(b: boolean): number { if (b) return 1; }\n'
                'function empty(): { id: number } {}\n',
        },
    ),
    **{
        f"standard_library_availability_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": options, "files": ["index.ts"]}),
                "index.ts": STANDARD_LIBRARY_AVAILABILITY,
            },
        )
        for name, options in (
            ("es2020", {"lib": ["ES2020"]}),
            ("es2021_target", {"target": "ES2021"}),
            ("es2022_dom", {"lib": ["ES2022", "DOM"]}),
            ("error_only", {"lib": ["ES5", "ES2022.Error"]}),
        )
    },
    **{
        f"ecmascript_global_names_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": {"lib": libs, "strict": True}, "files": ["main.ts"]}),
                "main.ts": 'export const reflection = Reflect;\n'
                           'export const constructors = [Proxy, WeakRef, FinalizationRegistry];\n'
                           'export type Base = [NoInfer<string>, CallableFunction, RegExpExecArray];\n'
                           'export type Fragments = [ProxyHandler<object>, IteratorResult<string>, RegExpIndicesArray];\n'
                           'export type Resolver = PromiseWithResolvers<number>;\n'
                           'export type Namespace = Reflect;\n'
                           'export type ValueOnly = Reflect.ownKeys;\n'
                           'export type Missing = Reflect.DoesNotExist;\n',
            },
        )
        for name, libs in (
            ("es5", ["ES5"]),
            ("selected_fragments", ["ES5", "ES2015.Reflect", "ES2015.Proxy", "ES2015.Iterable", "ES2021.WeakRef"]),
            ("es2022", ["ES2022"]),
            ("es2024", ["ES2024"]),
        )
    },
    **{
        f"dom_global_names_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": {"lib": libs, "strict": True}, "files": ["main.ts"]}),
                "main.ts": 'export type Types = [VideoDecoderConfig, CanvasImageSource, IDBDatabase, Node];\n'
                           'export const values = [VideoDecoder, IDBDatabase, Node, createImageBitmap, WebAssembly];\n'
                           'export const onlyType = VideoDecoderConfig;\n'
                           'export type OnlyValue = createImageBitmap;\n'
                           'export type Module = WebAssembly.Module;\n'
                           'export type Misspelled = WebAssembly.Modul;\n'
                           'export type FunctionValue = WebAssembly.instantiate;\n'
                           'export type CSSFunction = CSS.escape;\n'
                           'export const missing = _missingDomName;\n',
            },
        )
        for name, libs in (("with_dom", ["ES2022", "DOM"]), ("without_dom", ["ES2022"]))
    },
    **{
        f"intl_namespace_types_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": json.dumps({"compilerOptions": options, "files": ["index.ts"]}),
                "index.ts": 'export type Base = [Intl.DateTimeFormat, Intl.DateTimeFormatOptions];\n'
                            'export type Parts = [Intl.DateTimeFormatPart, Intl.NumberFormatPart];\n'
                            'export type Modern = [Intl.RelativeTimeFormat, Intl.ListFormat, Intl.SegmentIterator<number>];\n'
                            'export type Future = Intl.DurationFormat;\n'
                            'export type Missing = Intl.DoesNotExist;\n'
                            'export type ValueOnly = Intl.getCanonicalLocales;\n'
                            'export type Nested = Intl.DateTimeFormat.DoesNotExist;\n',
            },
        )
        for name, options in (
            ("es5", {"lib": ["ES5"]}),
            ("intl_fragment", {"lib": ["ES5", "ES2020.Intl"]}),
            ("es2022_target", {"target": "ES2022"}),
            ("esnext", {"lib": ["ESNext"]}),
        )
    },
    "import_meta_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","lib":["ES2022","DOM"]},"files":["index.mts"]}',
            "index.mts": 'export const url: string = import.meta.url;\n'
                         'export const wrong: number = import.meta.url;\n'
                         'export const resolved = import.meta.resolve("./index.mjs");\n'
                         'export const directory = import.meta.dirname;\n',
        },
    ),
    "dynamic_import_static_back_reference": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext"},"files":["index.mts"]}',
            "index.mts": 'export const count: number = 1;\n'
                         'export const later = () => import("./dependency.mjs");\n',
            "dependency.mts": 'import { count } from "./index.mjs";\n'
                              'export const copied: number = count;\n',
        },
    ),
    "resolved_dynamic_import_namespace": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true},"files":["index.mts"]}',
            "dep.mts":
                'export const count: number = 1;\n'
                'export type Only = { count: number };\n'
                'export function greet(name: string): number { return 1; }\n',
            "index.mts":
                'const module = await import("./dep.mjs");\n'
                'const alias = module;\n'
                'const wrong: string = alias.count;\n'
                'module.absent; module.Only;\n'
                'module.greet(2);\n'
                '(await import("./dep.mjs")).absent;\n'
                'const { count: renamed, greet, Only: typeOnly } = alias;\n'
                'const badNumber: string = renamed;\n'
                'greet(3);\n'
                'const narrowed = (name?: string) => { if (name) greet(name); greet(name); };\n'
                'async function nested() {\n'
                '    const { count = 0, greet: call, missing: absent } = await import("./dep.mjs");\n'
                '    const bad: string = count;\n'
                '    call(4);\n'
                '}\n',
        },
    ),
    "forwarded_imported_returns": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true,"target":"ES2022"},"files":["index.ts"]}',
            "source.ts": 'export declare function getRows(): Promise<{ rows: Record<string, readonly string[]> }>;\n'
                         'export declare function getNumbers(): Promise<readonly number[]>;\n'
                         'export declare function getNumber(): Promise<number>;\n',
            "wrapper.ts": 'import { getRows, getNumbers } from "./source";\n'
                          'export function named() { return getRows(); }\n'
                          'export const arrow = async () => { const result = await named(); return result; };\n'
                          'export async function array() { return getNumbers(); }\n',
            "index.ts": 'import { arrow, array } from "./wrapper";\n'
                        'import { getNumber } from "./source";\n'
                        'function local() { return arrow(); }\n'
                        'export async function read(key: string, flag: boolean) {\n'
                        '    const nested = () => local();\n'
                        '    const forwarded = nested;\n'
                        '    const result = await forwarded();\n'
                        '    result.rows[key]?.forEach(value => { const wrong: number = value; });\n'
                        '    const numbers = await array();\n'
                        '    numbers.map(value => { const wrong: string = value; });\n'
                        '    const conditional = flag ? getNumber() : (async (): Promise<number> => 1)();\n'
                        '    conditional.then(value => { const wrong: string = value; });\n'
                        '}\n',
        },
    ),
    "array_members_through_intersections_and_fallbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "source.ts": 'export interface Group { readonly rows: readonly number[] }\n'
                         'export interface Settings { readonly groups?: readonly Group[] }\n',
            "index.ts": 'import type { Group, Settings } from "./source";\n'
                        'type GroupProps = { readonly groups: readonly Group[] };\n'
                        'export function render(props: GroupProps & { mode: string }) {\n'
                        '    props.groups.some(group => group.rows.some(row => { const wrong: string = row; return false; }));\n'
                        '}\n'
                        'export function fallbacks(props: Settings, show: boolean) {\n'
                        '    const groups = props.groups ?? [{ rows: [], label: "first" }, { rows: [] }];\n'
                        '    const visible = show ? groups : [];\n'
                        '    visible.forEach(group => group.rows.map(row => { const wrong: string = row; }));\n'
                        '    const mixed = props.groups ?? [{ rows: ["fallback"] }];\n'
                        '    mixed.forEach(group => group.rows.map(row => { const wrong: boolean = row; }));\n'
                        '}\n',
        },
    ),
    "imported_array_fields_and_indexes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["index.ts"]}',
            "source.ts": 'export function load() {\n'
                         '    const rows: ReadonlyArray<{ label: string }> = [{ label: "start" }];\n'
                         '    return { rows };\n'
                         '}\n'
                         'export interface Text { content: string; detail: number; }\n'
                         'export declare function indexed(): {\n'
                         '    readonly rows: Record<string, readonly number[]>;\n'
                         '    readonly pages: { [page: number]: readonly string[] };\n'
                         '};\n',
            "index.ts": 'import { load, indexed, type Text } from "./source";\n'
                        'export function inspect(key: string, page: number, wrapped: ReturnType<typeof load>, text: Pick<Text, "content">) {\n'
                        '    load().rows.map(row => { const wrong: number = row.label; });\n'
                        '    wrapped.rows.forEach(({ label }) => { const wrong: boolean = label; });\n'
                        '    const result = indexed();\n'
                        '    result.rows[key]?.map(row => { const wrong: string = row; });\n'
                        '    result.pages[page]?.map(row => { const wrong: number = row; });\n'
                        '    const normalized = (key ? text.content : "").trim().split(" ");\n'
                        '    normalized.forEach(word => { const wrong: number = word; });\n'
                        '}\n',
        },
    ),
    "imported_any_values_and_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "wrapper.ts": 'import * as external from "missing-data";\n'
                          'export const registry = external.make();\n'
                          'export function read() { return external.read(); }\n'
                          'export function record() { const rows = external.read(); return { rows, count: 1 }; }\n'
                          'export declare function declared(): any;\n'
                          'export declare const explicit: any;\n'
                          'export const annotated: () => any = declared;\n'
                          'export const arrow = () => external.read();\n'
                          'export function typed(): Record<string, number> { return external.read(); }\n',
            "index.ts": 'import { registry, read, record, annotated, typed, explicit } from "./wrapper";\n'
                        'import * as namespace from "./barrel";\n'
                        'export function check() {\n'
                        '    registry.read<number>();\n'
                        '    explicit.read<number>();\n'
                        '    Object.values(registry.read()).map(item => item.field);\n'
                        '    Object.values(read()).forEach(item => item.field);\n'
                        '    Object.values(record()["rows"]).sort((left, right) => left - right);\n'
                        '    const { rows } = record();\n'
                        '    for (const [key, item] of Object.entries(rows)) { item.field; }\n'
                        '    Object.values(annotated()).map(item => item.field);\n'
                        '    Object.values(namespace.arrow()).map(item => item.field);\n'
                        '    Object.values(namespace.declared()).map(item => item.field);\n'
                        '    Object.values(typed()).map(item => item.toFixed());\n'
                        '    const spread = { ...registry, member: 1 };\n'
                        '    spread.read<number>();\n'
                        '    Object.values(spread).map(item => item.field);\n'
                        '}\n'
                        'export function fromDefault(rows = read()) {\n'
                        '    rows.read<number>();\n'
                        '    Object.values(rows).map(item => item.field);\n'
                        '}\n',
            "barrel.ts": 'export * from "./wrapper";\n',
        },
    ),
    "dynamic_import_untyped_calls": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"ESNext"},"files":["index.mts"]}',
            "dep.mts": 'export function load<T>(): void {}\n',
            "index.mts":
                'const { load: missing } = await import("missing-module");\n'
                'const namespace = await import("missing-module");\n'
                'const { load: rebound } = namespace;\n'
                'const { load: resolved } = await import("./dep.mjs");\n'
                'missing<number>(); namespace.load<string>(); rebound<number>(); resolved<number>();\n'
                '(await import("missing-module")).load<number>();\n'
                'import("missing-module").then<number>(() => 1);\n'
                'const specifier = "./dep.mjs";\n'
                'async function nested() {\n'
                '    const { load } = await import(specifier);\n'
                '    load<number>();\n'
                '}\n',
        },
    ),
    "qualified_import_export_assignment_chain": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","module":"CommonJS","noEmit":true},"files":["input.ts"]}',
            "input.ts":
                'namespace Src { export namespace N { export class C {} } }\n'
                'import A = Src.N;\n'
                'import B = A;\n'
                'export = B;\n',
        },
    ),
    "qualified_import_shadowed_namespace": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true},"files":["input.ts"]}',
            "input.ts":
                'namespace Src { export const field=1; export interface I {} export namespace N { export const n=1; } }\n'
                'namespace Types { export interface I {} }\n'
                'namespace Hidden { let Src=0; import Bare=Src; import V=Src.field; import T=Src.I; import X=Src.N; }\n'
                'namespace Missing { let Src=0; import M=Src.missing; }\n'
                'namespace Pure { let Types=0; import Bare=Types; import T=Types.I; }\n'
                'namespace Outer { let Src=0; export namespace Child { import V=Src.field; } }\n'
                'namespace Merged { export let Src=0; } namespace Merged { import V=Src.field; }\n'
                'namespace Private { let Src=0; } namespace Private { import V=Src.field; }\n'
                'namespace Separate { interface Src {} import V=Src.field; }\n'
                'namespace Resolved { class Src {} namespace Src { export const field=1; } import V=Src.field; }\n'
                'namespace Forward { import V=Src.field; let Src=0; }\n'
                'namespace ForwardClass { import V=Src.field; class Src {} }\n'
                'namespace Amb { declare var Src: number; import V=Src.field; }\n'
                'class C {} namespace C { export interface I {} }\n'
                'function F() {} namespace F { export interface I {} }\n'
                'enum E { Item } namespace E { export interface I {} }\n'
                'namespace MergeShadow { let C=0, F=0, E=0; import A=C; import B=F; import D=E; import V=E.Item; }\n',
        },
    ),
    "qualified_import_local_conflicts": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true},"files":["input.ts"]}',
            "input.ts":
                'namespace Src { export const v = 1; export interface I {} export class C {} }\n'
                'import V = Src.v; var V = 1;\n'
                'var Before = 1; import Before = Src.v;\n'
                'import T = Src.I; interface T {}\n'
                'import Class = Src.C; type Class = number;\n'
                'import TypeOnly = Src.I; var TypeOnly = 1;\n'
                'import ValueOnly = Src.v; interface ValueOnly {}\n'
                'var Outer = 1; namespace Inner { import Outer = Src.v; var A = 1; import A = Src.v; }\n'
                'namespace Merged { export var X = 1; var Y = 1; }\n'
                'namespace Merged { export import X = Src.v; export import Y = Src.v; }\n'
                'namespace Locals { export var X = 1; }\n'
                'namespace Locals { import X = Src.v; }\n'
                'namespace NS {} namespace NS { export var value = 1; }\n'
                'import Instantiated = NS; var Instantiated = 1;\n'
                'namespace Types { export interface I {} }\n'
                'import Uninstantiated = Types; var Uninstantiated = 1;\n',
        },
    ),
    "reserved_qualified_import_names": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true},"files":["input.ts"]}',
            "dep.ts": 'export interface T {} export namespace N { export interface U {} } export const V = 1;\n',
            "input.ts":
                'import * as S from "./dep";\n'
                'import type * as Only from "./dep";\n'
                'declare namespace Types { interface T {} class C {} enum E { A } namespace N {} var V: number; }\n'
                'declare namespace Merged { interface T {} namespace T {} import string = T; }\n'
                'declare namespace Escaped { import \\u0073tring = Types.T; }\n'
                'declare namespace Value { import string = Types.V; import number = Types.N; }\n'
                'interface OuterType {}\n'
                'declare namespace Shadow { namespace OuterType {} import string = OuterType; }\n'
                'declare namespace ShadowImport { namespace S { var T: number; } import string = S.T; }\n'
                'declare namespace Bare { interface T {} import string = T; }\n'
                'import number = Types.C;\n'
                'import string = Types.E;\n'
                'import bigint = S.N.U;\n'
                'import unknown = Only.T;\n'
                'import any = S.V;\n'
                'import boolean = S.N;\n'
                'import type object = Types.T;\n',
        },
    ),
    "dynamic_import_trailing_comma_commonjs": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"CommonJS"},"files":["input.ts"]}',
            "input.ts":
                'declare let path: string;\n'
                'declare let args: [string];\n'
                'declare function ordinary(x: string): void;\n'
                'import(path, /* comment */);\n'
                'import(path, {});\n'
                'import(path, {},);\n'
                'import(path, {}, 1,);\n'
                'import<string>(path,);\n'
                'import(...args,);\n'
                'ordinary(path,);\n',
        },
    ),
    "dynamic_import_trailing_comma_esnext": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"ESNext"},"files":["input.ts"]}',
            "input.ts":
                'declare let path: string;\n'
                'import(path, /* comment */);\n'
                'import(path, { with: { type: "json" } },);\n'
                'import(path, {}, 1,);\n',
        },
    ),
    "dynamic_import_modules": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"ESNext"},"files":["index.ts","ambient.d.ts"]}',
            "index.ts":
                'export const local = import("./dep");\n'
                'export const native = import("fixture-ambient");\n'
                'export const missing = import("fixture-missing");\n'
                'export const raw = import(`fixture-template`);\n'
                'export const interpolated = import(`fixture-${"dynamic"}`);\n'
                'import("fixture-statement", { with: { type: "json" } });\n',
            "dep.ts": 'export const value: number = "wrong";\n',
            "ambient.d.ts": 'declare module "fixture-ambient";\n',
        },
    ),
    "dynamic_import_callback_binding": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true},"files":["index.ts"]}',
            "index.ts": 'export const loaded = import("./dep").then(({ value }) => value);\n',
            "dep.ts": 'export const value = 1;\n',
        },
    ),
    "generic_class_instance_property_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "base.ts": 'export class Box<T, U> { active = true; }\n',
            "index.ts":
                'import { Box as Renamed } from "./base";\n'
                'import type * as library from "./base";\n'
                'type Alias = library.Box<string, number>;\n'
                'function inspect(value: Renamed<string, number>, aliased: Alias) {\n'
                '    value.active;\n'
                '    value.actve;\n'
                '    aliased.missing;\n'
                '}\n'
                'const constructed = new Renamed<string, number>();\n'
                'constructed.absent;\n',
        },
    ),
    "record_indexed_access_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                '"files":["index.ts"]}',
            "index.ts":
                'type Names = "first" | "second";\n'
                'type Scores = Record<Names, number>;\n'
                'type Score = Scores[Names];\n'
                'type RecordText = Record<string, string>[string | number];\n'
                'type Negative = Record<number, boolean>["-1"];\n'
                'type Value<K extends string> = Record<string, number>[K];\n'
                'const valid: Score = 1;\n'
                'const badScore: Score = "wrong";\n'
                'const badText: RecordText = 1;\n'
                'const badNegative: Negative = 1;\n'
                'const badValue: Value<"known"> = "wrong";\n',
        },
    ),
    "record_keyof_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "index.ts":
                'type Words = Record<string, boolean>;\n'
                'const a: keyof Words = 1;\n'
                'const b: keyof Record<number, boolean> = "1";\n'
                'type Scores = Record<"red" | "blue", number>;\n'
                'type Score = Scores[keyof Scores];\n'
                'const c: Score = "wrong";\n'
                'const valid: Score = 1;\n',
        },
    ),
    "record_context_with_const_tuple_keys": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "shared.ts":
                'const keys = ["remote", 2] as const;\n'
                'export type Keys = (typeof keys)[number];\n'
                'export type Callbacks = Record<Keys, (value: string) => string>;\n'
                'export function register(callbacks: Callbacks) {}\n',
            "index.ts":
                'import { register, type Keys } from "./shared";\n'
                'const keys = ["load", "save"] as const;\n'
                'type LocalKeys = (typeof keys)[number];\n'
                'const local: Record<LocalKeys, (value: number) => number> = {\n'
                '    load: value => { const wrong: string = value; return value; },\n'
                '    save: value => value + 1,\n'
                '};\n'
                'const remote = {\n'
                '    remote: value => { const wrong: number = value; return value; },\n'
                '    2: value => value.toUpperCase(),\n'
                '} satisfies Record<Keys, (value: string) => string>;\n'
                'register({\n'
                '    remote: value => value.trim(),\n'
                '    2: value => { const wrong: number = value; return value; },\n'
                '});\n'
                'const wrong: string = local.load(2);\n',
        },
    ),
    "record_property_indexing": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true,'
                '"noPropertyAccessFromIndexSignature":true},"files":["index.ts"]}',
            "index.ts":
                'declare const words: Record<string, string>;\n'
                'declare const values: Record<number, number>;\n'
                'declare const fixed: Record<"first" | "second", number>;\n'
                'declare const index: number;\n'
                'const a: string = words.missing;\n'
                'const b: string = words[index];\n'
                'const c: number = values["-1"];\n'
                'const d: number = values[index];\n'
                'const e: number = fixed.first;\n'
                'const f: string = fixed["second"];\n'
                'words.missing = 1;\n'
                'values[index] = "wrong";\n'
                'declare function needText(value: string): void;\n'
                'function run(fields: Record<string,string>, other: Record<string,string>) {\n'
                '  if (fields["label"]) { needText(fields["label"]); needText(other["label"]); }\n'
                '  fields["path"] ? needText(fields.path) : needText(fields["path"]);\n'
                '  if (fields["label"]) {fields={}; needText(fields["label"]);}\n'
                '}\n'
                'function mixed(fields: Record<string,string|number>) {\n'
                '  if (typeof fields["slot"] === "string") {needText(fields["slot"]); const wrong:number=fields["slot"];}\n'
                '  else {needText(fields["slot"]);}\n'
                '}\n',
        },
    ),
    "imported_function_promise_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "api.ts": 'export function load(): Promise<number> { return Promise.resolve(1); }\n',
            "barrel.ts": 'export { load as getValue } from "./api";\n',
            "index.ts": 'import { getValue } from "./barrel";\n'
                        'import * as api from "./api";\n'
                        'export async function check() {\n'
                        '    getValue().then(value => { const wrong: string = value; return value; });\n'
                        '    api.load().catch(error => error);\n'
                        '    const wrong: string = await api.load();\n'
                        '    return getValue();\n'
                        '}\n',
        },
    ),
    "imported_callable_promise_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "api.ts": 'export interface Loader { (key: string): Promise<number>; label?: string }\n'
                      'export type Other = () => Promise<string>;\n',
            "index.ts": 'import type { Loader, Other } from "./api";\n'
                        'function check(load: Loader, other: Other) {\n'
                        '    load("item").then(value => { const wrong: string = value; return value; })\n'
                        '        .catch(error => error);\n'
                        '    other().then(value => { const wrong: number = value; return value; });\n'
                        '}\n',
        },
    ),
    "imported_factory_promise_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "api.ts": 'type Loader = () => Promise<string>;\n'
                      'export function create(): Loader { return () => Promise.resolve("yes"); }\n'
                      'export default create;\n',
            "barrel.ts": 'export { default as make } from "./api";\n',
            "index.ts": 'import { make } from "./barrel";\n'
                        'import * as api from "./api";\n'
                        'export async function check() {\n'
                        '    const load = make();\n'
                        '    const alias = load;\n'
                        '    alias().then(value => { const wrong: number = value; return value; });\n'
                        '    api.create()().then(value => value).catch(error => error);\n'
                        '    const wrong: number = await alias();\n'
                        '    const erased: any = make();\n'
                        '    erased().then(value => value);\n'
                        '}\n',
        },
    ),
    "imported_uninferred_generic_result_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "source.ts": 'import type * as M from "missing-source";\n'
                         'interface Result<A> { data: A | null; refresh: () => void }\n'
                         'export declare function query<T>(input: M.Source<T> | null): Result<T>;\n'
                         'export declare function resolved<T>(input: { value: T }): { data: T };\n',
            "barrel.ts": 'import { query } from "./source";\n'
                         'export { query as get };\n'
                         'export function choose(flag: boolean) {\n'
                         '    const first = query(null), second = query(null);\n'
                         '    return flag ? first : second;\n'
                         '}\n',
            "index.ts": 'import { choose, get } from "./barrel";\n'
                        'import * as api from "./source";\n'
                        'export function use() {\n'
                        '    const result = get(null);\n'
                        '    const state = result.data;\n'
                        '    state?.first;\n'
                        '    state.first;\n'
                        '    if (state) state.second;\n'
                        '    if (typeof state === "string") state?.length;\n'
                        '    result.data?.third;\n'
                        '    const { data: direct } = api.query(null);\n'
                        '    direct?.fourth;\n'
                        '    const active = state?.enabled === true;\n'
                        '    if (active || state?.pending === true) state.label;\n'
                        '    if (!direct?.value) return;\n'
                        '    const callback = () => { direct.final; };\n'
                        '    const inferred = api.resolved({ value: 123 });\n'
                        '    inferred.data?.toFixed();\n'
                        '    api.query<number>(null).data?.toFixed();\n'
                        '    return callback;\n'
                        '}\n'
                        'export function guarded(flag: boolean) {\n'
                        '    const result = choose(flag);\n'
                        '    if (result.data) result.data.first;\n'
                        '    if (result.data !== null) result.data.second;\n'
                        '    if (result.data !== undefined) result.data.third;\n'
                        '    if (typeof result.data === "string") result.data.length;\n'
                        '    const alias = result.data;\n'
                        '    if (alias !== null) alias.fourth;\n'
                        '}\n',
        },
    ),
    "imported_annotated_object_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "source.ts": 'interface Row { label: string; values: readonly number[] }\n'
                         'interface View { rows: readonly Row[]; metrics: { values: readonly number[] } }\n'
                         'export declare const preset: View;\n'
                         'export declare function read(): View;\n'
                         'export declare function load(): Promise<View>;\n'
                         'export function select(key: number): View;\n'
                         'export function select(key: string): View;\n'
                         'export function select(key: number | string): View { return preset; }\n',
            "barrel.ts": 'export { read } from "./source";\n',
            "index.ts": 'import { read } from "./barrel";\n'
                        'import * as api from "./source";\n'
                        'export async function check() {\n'
                        '    const result = read();\n'
                        '    const alias = result;\n'
                        '    alias.rows.map(row => { const wrong: number = row.label; });\n'
                        '    const { rows } = alias;\n'
                        '    rows.map(({ label, values }) => { const wrong: boolean = label; values.map(value => value); });\n'
                        '    (await api.load()).metrics.values.map(value => { const wrong: string = value; });\n'
                        '    api.preset.rows[0].values.map(value => { const wrong: string = value; });\n'
                        '    api.select(0).rows.map(row => { const wrong: number = row.label; });\n'
                        '}\n',
        },
    ),
    "imported_class_constructor_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "source.ts": 'import * as unavailable from "missing-factory";\n'
                         'export default class Empty {}\n'
                         'export class Failed extends unavailable.create() {}\n'
                         'export class Required { constructor(value: number, suffix = "default") {} }\n'
                         'export class Inherited extends Required {}\n'
                         'export class Variadic { constructor(...values: number[]) {} }\n',
            "barrel.ts": 'import * as api from "./source";\n'
                         'export { default as Blank, Inherited as Renamed } from "./source";\n'
                         'export class CrossFile extends api.Required {}\n',
            "index.ts": 'import { Blank, Renamed, CrossFile } from "./barrel";\n'
                        'import { Failed, Variadic } from "./source";\n'
                        'import * as api from "./source";\n'
                        'new Blank(1);\n'
                        'new Failed({ label: "problem" });\n'
                        'new Renamed("wrong");\n'
                        'new api.Required();\n'
                        'new api.Required(1, undefined);\n'
                        'new CrossFile("wrong");\n'
                        'class Local extends CrossFile {}\n'
                        'new Local();\n'
                        'new Variadic(1, "wrong");\n'
                        'Renamed();\n'
                        'api.Required(1);\n'
                        'Local();\n',
        },
    ),
    "inferred_array_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "source.ts": 'export function list(include: boolean) {\n'
                         '    if (include) return [1, 2];\n'
                         '    return [];\n'
                         '}\n'
                         'export function optional(include: boolean) { return include ? list(true) : []; }\n'
                         'export const transform = (items: readonly number[]) => items.map(item => item);\n'
                         'export async function fetch() { return ["message"]; }\n'
                         'export const labels = ["message"];\n'
                         'export default [true];\n',
            "index.ts": 'import flags, { list, optional, transform, fetch, labels } from "./source";\n'
                        'export async function check() {\n'
                        '    const typed = (): readonly number[] => list(true);\n'
                        '    const wrapped = () => typed();\n'
                        '    wrapped().filter(value => { const wrong: string = value; return value > 0; });\n'
                        '    list(false).map(value => { const wrong: string = value; });\n'
                        '    optional(true).map(value => { const wrong: string = value; });\n'
                        '    transform([1]).map(value => { const wrong: boolean = value; });\n'
                        '    (await fetch()).map(value => { const wrong: number = value; });\n'
                        '    labels.map(value => { const wrong: number = value; });\n'
                        '    flags.map(value => { const wrong: number = value; });\n'
                        '}\n',
        },
    ),
    "readonly_mapped_arrays_and_tuples": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["index.ts","shadow.ts"]}',
            "shapes.ts": """export type Entries = Array<{ tags: number[] }>;
export type Labels = Readonly<Array<string>>;
""",
            "index.ts": """import type { Entries, Labels } from "./shapes";
type Byte = number;
type Frozen = Readonly<Readonly<string[]>>;
declare const bytes: Readonly<Array<Byte>>, entries: Readonly<Entries>, labels: Labels;
declare const maybe: Readonly<number[] | null>, pair: Readonly<[number, string]>, frozen: Frozen;
bytes.forEach((byte, index) => { const value: number = byte + index; });
entries.map(entry => entry.tags.map(tag => { const wrong: string = tag; }));
labels.map(label => { const wrong: number = label; });
maybe?.some(value => { const wrong: string = value; return value > 0; });
pair.map(value => { const wrong: boolean = value; });
pair[0] = 4;
frozen[0] = "changed";
frozen.sort((a, b) => a.localeCompare(b));
bytes.slice().push(42);
if (Array.isArray(frozen)) {
    frozen.sort((a, b) => { const flag: boolean = a; return 0; });
}
function guarded(box: { list: Readonly<string[]> }) {
    if (Array.isArray(box.list)) { box.list.push(42); }
    box.list.push("new");
}
""",
            "shadow.ts": """export {};
type Readonly<T> = { map: any };
declare const custom: Readonly<number[]>;
custom.map(value => value);
""",
        },
    ),
    "imported_array_alias_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "shapes.ts": 'export type Row = readonly number[];\n'
                         'export type Rows = ReadonlyArray<Row>;\n',
            "barrel.ts": 'export type { Rows as ExportedRows } from "./shapes";\n',
            "index.ts": 'import type * as shapes from "./shapes";\n'
                        'import type { ExportedRows as Rows } from "./barrel";\n'
                        'function collect(rows: Rows | null, row: shapes.Row) {\n'
                        '    row.map(value => { const wrong: string = value; return wrong; });\n'
                        '    if (rows) { for (const current of rows) {\n'
                        '        current.reduce((total, value) => total + value, 0);\n'
                        '        current.map(value => { const wrong: string = value; return wrong; });\n'
                        '    } }\n'
                        '}\n',
        },
    ),
    "class_instance_property_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "base.ts": 'export class Base { active = true; static count = 1; }\n',
            "index.ts":
                'import { Base as Renamed } from "./base";\n'
                'import type * as library from "./base";\n'
                'type Alias = library.Base;\n'
                'function inspect(value: Renamed, aliased: Alias) {\n'
                '    value.active;\n'
                '    value.actve;\n'
                '    aliased.count;\n'
                '}\n'
                'const constructed = new Renamed();\n'
                'constructed.absent;\n'
                '(new Renamed()).another;\n',
        },
    ),
    "diagnostic_positions_after_unicode_trivia": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "index.ts":
                'export {};\r\n'
                'const first: number = "wrong";\r\n'
                '// comment containing an em dash: \u2014\u2028'
                'const second: number = "bad";\u2029'
                '/* astral \U0001f31f */ const third: number = "no";\r\n'
                'const last: number = 2; // EOF comment',
        },
    ),
    "composite_object_property_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "model.ts":
                'import type { External } from "missing-shape";\n'
                'export interface Exported extends External { own: string; close(): void }\n',
            "index.ts":
                'import type { Exported as Renamed } from "./model";\n'
                'interface A { tag: "a"; left: number; optional?: string }\n'
                'interface B { tag: "b"; left: number; right: string }\n'
                'interface C { tag: "c"; other: string }\n'
                'type Union = A | B | C;\n'
                'type Trimmed = Omit<A, "left"> & { right?: string };\n'
                'export function inspect({ missing: alias, ...rest }: Renamed, union: Union, trimmed: Trimmed) {\n'
                '    union.right;\n'
                '    union.absent;\n'
                '    trimmed.left;\n'
                '    trimmed.optional;\n'
                '    const { neverThere, right: maybeRight } = trimmed;\n'
                '    if (union.tag !== "a" && union.tag !== "b") return;\n'
                '    union.left;\n'
                '}\n'
                'export function indexed(value: Renamed, values: readonly Renamed[]) {\n'
                '    value.missing;\n'
                '    value.close();\n'
                '    values.filter(entry => entry.missing);\n'
                '}\n'
                'type Missing = Renamed["bad"];\n'
                'type MissingFromUnion = Union["right"];\n'
                'type Payload = { base: number } & ({ uri: string } | { resource: string });\n'
                'function guarded(value: Payload) { return "uri" in value ? value.uri : value.resource; }\n',
        },
    ),
    "contextual_bindings_and_intersections": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","jsx":"preserve"},"files":["index.tsx"]}',
            "props.ts":
                'import type { External } from "missing";\n'
                'type Base = { readonly label: string; onValue(n: string): void };\n'
                'export declare function mapped(props: Omit<External<{ label: string }>, "onValue"> & '
                '{ onValue(n: number): void }): void;\n'
                'export declare function picked(props: Pick<Base, "label"> & { onValue(n: number): void }): void;\n'
                'export declare function loose(props: any & { onValue(n: number): void }): void;\n'
                'interface Parent { onValue(n: number): void }\n'
                'interface Child extends Parent { readonly label: string }\n'
                'export declare function inherited(props: Child & { readonly count: number }): void;\n',
            "index.tsx":
                'import { mapped, picked, loose, inherited } from "./props";\n'
                'mapped({ onValue: n => { const wrong: string = n; } });\n'
                'picked({ label: "", onValue: n => { const wrong: string = n; } });\n'
                'loose({ onValue: n => n });\n'
                'inherited({ label: "", count: 0, onValue: n => { const wrong: string = n; } });\n'
                'type Indexed = Omit<any, "hidden">;\n'
                'function read(value: Indexed) { return value.hidden; }\n'
                'function View(props: Omit<any, "children"> & { onChange(n: number): void }) { return null; }\n'
                '<View onChange={n => { const wrong: string = n; }} />;\n'
                'interface Row { count: number; next?: Row }\n'
                'function descend(row: Row): Row { const next = row.next; return next ? descend(next) : row; }\n'
                'function inspect(input: { rows: readonly Row[] }) {\n'
                '    const { rows } = input;\n'
                '    const { rows: typed }: { rows: readonly Row[] } = input;\n'
                '    rows.map(row => { const wrong: string = row.count; });\n'
                '    typed.map(row => { const wrong: string = row.count; });\n'
                '}\n',
        },
    ),
    "generic_result_member_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "factory.ts":
                'import type { Base } from "missing-base";\n'
                'interface Box<T> extends Base { read(): T; readonly count: number }\n'
                'interface Reader<T, E> { read(): T; onError(error: E): void }\n'
                'export declare function wrap<T, E>(options: { create: () => Reader<T, E>; '
                'onError(error: E): void }): Box<T>;\n'
                'export declare function empty<T>(): Box<T>;\n',
            "index.ts":
                'import { wrap, empty } from "./factory";\n'
                'import { fake } from "missing-spy";\n'
                'function reader() { return { read: fake(() => 5), onError(error: string) {} }; }\n'
                'function harness() {\n'
                '    const box = wrap({ create: () => { const value = reader(); return value; }, onError(error) {} });\n'
                '    return { box };\n'
                '}\n'
                'const { box } = harness();\n'
                'box.read();\n'
                'box.absent;\n'
                'harness().box.absent;\n'
                'empty().absent;\n'
                'empty<number>().absent;\n'
                'empty<"fixed">().absent;\n'
                'empty<number>().coutn;\n'
                'const checked = empty<number>();\n'
                'if ("absent" in checked) checked.absent;\n'
                'function readNumber(): number { return 1; }\n'
                'wrap({ create: () => ({ read: readNumber, onError(error: string) {} }), '
                'onError(error) {} }).absent;\n'
                'type Local<T> = { member: T };\n'
                'declare function local<T>(): Local<T>;\n'
                'local().absent;\n'
                'local<string>().member;\n'
                'const displayed: { present: number } = { present: 1 };\n'
                'displayed.present;\n',
        },
    ),
    "untyped_keys_on_closed_objects": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "tables.ts":
                'export const labels = { ready: "Ready", "not-ready": "Waiting" } as const;\n'
                'export interface Named { ready: number; waiting: number }\n',
            "index.ts":
                'import { labels, type Named } from "./tables";\n'
                'import { foreign, type Missing } from "missing-dependency";\n'
                'type Payload = Extract<Missing, { readonly kind: "row" }>;\n'
                'declare const opaque: any;\n'
                'const local = { ready: { value: 1 }, waiting: { value: 2 } } '
                'satisfies Record<string, { value: number }>;\n'
                'const open: Record<string, number> = { ready: 1 };\n'
                'open[opaque];\n'
                'labels[opaque];\n'
                'declare function getString(): string;\n'
                'declare function getNumber(): number;\n'
                'declare function getLiteral(): "ready";\n'
                'declare const named: Named;\n'
                'named[opaque];\n'
                'named[getString()];\n'
                'local[getNumber()];\n'
                'local[getLiteral()];\n'
                'function lookup(input: { key: Missing }, key: Payload["id"]) {\n'
                '    labels[input.key];\n'
                '    local[key] = { value: 3 };\n'
                '}\n'
                'const getKey = (): Payload["id"] => opaque;\n'
                'const computed = getKey();\n'
                'local[computed];\n'
                'foreign.properties.map(key => local[key]);\n'
                'const filtered = [opaque].filter((item): item is Missing => true);\n'
                'filtered.map(key => labels[key]);\n',
        },
    ),
    "contextual_indexed_arrays": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts","dynamic.ts"]}',
            "types.ts":
                'export interface Table { meta: { rows?: readonly { count: number }[] } }\n'
                'export async function read(): Promise<readonly { count: number }[]> { return []; }\n'
                'export function maybe(): { rows: readonly { count: number }[] } | null { return null; }\n',
            "index.ts":
                'import { maybe, type Table } from "./types";\n'
                'interface Local { rows: ReadonlyArray<string> | null }\n'
                'function check(value: Local | null | undefined, '
                'rows: NonNullable<Local["rows"]>, remote: NonNullable<Table["meta"]["rows"]>) {\n'
                '    value?.rows?.map(name => { const wrong: number = name; });\n'
                '    rows.filter(name => { const wrong: number = name; return true; });\n'
                '    remote.map(row => { const wrong: string = row.count; });\n'
                '    maybe()?.rows.map(row => { const wrong: string = row.count; });\n'
                '}\n'
                'type RowGroups = Local["rows"][];\n'
                'function nested(values: RowGroups) {\n'
                '    values.map(items => items?.map(item => { const wrong: number = item; }));\n'
                '}\n',
            "dynamic.ts":
                'export async function check() {\n'
                '    const { read: load } = await import("./types");\n'
                '    const entries = await load();\n'
                '    entries.map(entry => { const wrong: string = entry.count; });\n'
                '}\n',
        },
    ),
    "nullable_property_paths": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "guards.ts":
                'export interface Detail { id: string; tag: string }\n'
                'export function isDetail(detail: Detail | undefined): detail is Detail { return detail !== undefined; }\n',
            "index.ts":
                'import { isDetail, type Detail } from "./guards";\n'
                'interface Row { detail?: Detail; values?: string[]; version: number }\n'
                'declare function consume(row: string): void;\n'
                'export function inspect(row: Row, choice: boolean) {\n'
                '    consume(row.detail.id);\n'
                '    consume((row.detail).id);\n'
                '    consume(row["detail"].id);\n'
                '    if (row.detail === undefined) return;\n'
                '    row.version = 2;\n'
                '    consume(row["detail"].id);\n'
                '    row.detail = undefined;\n'
                '    consume(row.detail.id);\n'
                '    row.detail = { id: "a", tag: "b" };\n'
                '    consume(row.detail.id);\n'
                '    if (choice && Array.isArray(row.values)) consume(row.values.join());\n'
                '    consume(row.values.join());\n'
                '}\n'
                'export function entries(rows: Readonly<Record<string, Row>>, tag: string | undefined) {\n'
                '    return Object.entries(rows).filter(([, row]) => row.detail?.tag === tag && row.detail.id !== "");\n'
                '}\n'
                'export function guards(input: { row: Row }, choice: boolean) {\n'
                '    if (choice) { if (!input.row.detail) return; }\n'
                '    else { if (!isDetail(input.row.detail)) return; }\n'
                '    consume(input.row.detail.id);\n'
                '    input.row = { version: 0 };\n'
                '    consume(input.row.detail.id);\n'
                '}\n',
        },
    ),
    "nullable_member_receivers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts":
                'interface Row { tag: string; id: number }\n'
                'declare function read(): Row | null;\n'
                'function inspect(row: Row | null, tag: string, optional?: Row) {\n'
                '    row.id;\n'
                '    (row).id;\n'
                '    optional.id;\n'
                '    row?.id;\n'
                '    if (row?.tag === tag) row.id;\n'
                '    if (typeof row?.id === "number") row.id;\n'
                '    if (row?.tag !== undefined) row.id;\n'
                '    if (optional?.tag !== "a" && optional?.tag !== "b") return;\n'
                '    optional.id;\n'
                '    const selected = read();\n'
                '    const present = selected !== null && tag !== "";\n'
                '    if (present) selected.id;\n'
                '    const map = new Map<string, Row | null>();\n'
                '    map.get(tag).id;\n'
                '    const cached = map.get(tag);\n'
                '    if (cached === undefined) return;\n'
                '    cached.id;\n'
                '}\n',
        },
    ),
    "parameters_index_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "callbacks.ts":
                'export function choose(input: { run: (value: number) => void }): void;\n'
                'export function choose(input: { run: (value: string) => void }): void;\n'
                'export function choose(input: unknown): void {}\n'
                'export function accept(this: object, run: (value: number) => void): void {}\n'
                'export function configure<T>(input: { state: { run: (ready: boolean) => T } }): void {}\n',
            "index.ts":
                'import type { accept, choose } from "./callbacks";\n'
                'import type * as callbacks from "./callbacks";\n'
                'function local(this: object, options: { titles: string[]; run: (count: number) => void }) {}\n'
                'type Options = Parameters<typeof local>[0];\n'
                'function read(options: Options) {\n'
                '    return options.titles.map(title => { const bad: number = title; return bad; });\n'
                '}\n'
                'const localRun: Parameters<typeof local>[0]["run"] = count => { const bad: string = count; };\n'
                'const importedRun: Parameters<typeof accept>[0] = value => { const bad: string = value; };\n'
                'const lastOverload: Parameters<typeof choose>[0]["run"] = value => { const bad: number = value; };\n'
                'type Run = Parameters<typeof callbacks.configure>[0]["state"]["run"];\n'
                'const nested: Run = ready => { const bad: string = ready; return bad; };\n',
        },
    ),
    "class_member_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts":
                'interface Item { readonly id: number }\n'
                'interface Dependencies { readonly load: () => Promise<readonly Item[]> }\n'
                'class Base { protected readonly initial: readonly number[] = [1]; }\n'
                'class Store extends Base {\n'
                '    static names: readonly string[] = ["stock"];\n'
                '    constructor(private readonly dependencies: Dependencies) { super(); }\n'
                '    get labels(): readonly string[] { return ["one"]; }\n'
                '    static collect() {\n'
                '        return this.names.map(name => { const bad: number = name; return bad; });\n'
                '    }\n'
                '    async collect() {\n'
                '        const items = await this.dependencies.load();\n'
                '        const ids = items.map(item => { const bad: string = item.id; return bad; });\n'
                '        const counts = this["initial"].map(count => { const bad: string = count; return bad; });\n'
                '        const labels = this.labels.map(label => { const bad: number = label; return bad; });\n'
                '        const nested = function (this: { names: number[] }) {\n'
                '            return this.names.map(name => { const bad: string = name; return bad; });\n'
                '        };\n'
                '        return { ids, counts, labels, nested };\n'
                '    }\n'
                '}\n',
        },
    ),
    "contextual_function_this": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "plugin.d.ts":
                'interface Processor { count: number }\n'
                'export type Plugin<P extends unknown[] = []> = ((this: Processor, ...args: P) => void);\n',
            "main.ts":
                'import type { Plugin } from "./plugin";\n'
                'export function factory(): Plugin<[]> {\n'
                '    return function () { const bad: string = this.count; };\n}\n'
                'export function local() {\n'
                '    const plugin: Plugin<[]> = function () {\n'
                '        const lexical = () => this.count;\n'
                '        function reset() { return this.count; }\n'
                '    };\n    return plugin;\n}\n'
                'type Local = (this: { label: string }) => void;\n'
                'export const localThis: Local = function () { const bad: number = this.label; };\n'
                'export const plain: () => void = function () { this; return () => this; };\n'
                'export const obj = { run: function () { return () => this; } };\n'
                'export const arrow: Local = () => { const bad: string = this; this.label; };\n',
        },
    ),
    "explicit_no_implicit_this_option": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"noImplicitThis":false},"files":["app.ts"]}',
            "base.json": '{"compilerOptions":{"strict":true,"noImplicitThis":true}}',
            "app.ts": 'export function untyped() { return () => this.value; }\n'
                      'export function typed(this: { value: number }) { const wrong: string = this.value; }\n',
        },
    ),
    "annotated_constructor_instance_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "ctor.d.ts": (
                'export interface Factory<Name extends string, T> { new (_: never): Factory.Instance<Name, T>; }\n'
                'export declare namespace Factory { interface Instance<N, A> { readonly name:N; readonly client:A } }\n'
            ),
            "model.d.ts": (
                'import type { Client } from "./api";\n'
                'export type Request = Direct | Piped;\n'
                'interface Direct { readonly kind: "direct"; readonly attempts: number; readonly path: string; readonly owner?: Client }\n'
                'interface Piped { readonly kind: "pipe"; readonly attempts: number; readonly left: Request }\n'
            ),
            "api.d.ts": (
                'import * as C from "./ctor";\n'
                'import type { Request } from "./model";\n'
                'export declare const make: (run: Client["client"]["run"]) => void;\n'
                'declare const Base: C.Factory<"process", { run(request: Request, id: number): boolean }>;\n'
                'export declare class Client extends Base {}\n'
                'declare const AlternateBase: C.Factory<"other", { run(id: string): void }>;\n'
                'export declare class Alternate extends AlternateBase {}\n'
                'export declare function register(handler: Alternate["client"]["run"]): void;\n'
                'export declare function loose(handler: any): void;\n'
            ),
            "main.ts": (
                'import * as Api from "./api";\n'
                'Api.make((request, id) => {\n'
                '    const wrongTag: number = request.kind;\n'
                '    const wrongCount: string = request.attempts;\n'
                '    if (request.kind === "direct") {\n'
                '        const wrongPath: number = request.path;\n'
                '        const narrowedTag: number = request.kind;\n'
                '        const good: string = request.path;\n'
                '    }\n'
                '    const wrongId: string = id;\n'
                '    return true;\n'
                '});\n'
                'Api.register(id => { const wrong: number = id; });\n'
                'Api.loose(untyped => untyped);\n'
            ),
        },
    ),
    "class_indexed_tuple_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "runtime.d.ts":
                'type Status = "active" | "background";\n'
                'type Events = { change: [Status]; report: [message: string, count: number]; idle: [] };\n'
                'type EventName = keyof Events;\n'
                'declare class Runtime { listen<K extends EventName>(event: K, handler: (...args: Events[K]) => void): void; }\n'
                'declare const instance: Runtime;\n'
                'declare const exported: typeof instance;\n'
                'export default exported;\n',
            "index.d.ts": 'export { default as runtime } from "./runtime";\n',
            "main.ts":
                'import { runtime } from "./index";\n'
                'const event = "change";\n'
                'runtime.listen(event, status => { const wrong: string = status.length; });\n'
                'runtime["listen"]("report", (message, count) => { const wrong: string = count; });\n'
                'runtime.listen("idle", () => {});\n',
        },
    ),
    "class_indexed_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "classes.ts":
                'import * as missing from "missing-base";\n'
                'class Base { constructor(public count: number) {} }\n'
                'export class Child extends Base { ready = true; static service = 1; }\n'
                'export class Dynamic extends missing.factory()() { name = "dynamic"; }\n'
                'export class Box<T> { field!: T; }\n',
            "index.ts":
                'import type { Box, Child as Renamed } from "./classes";\n'
                'import type * as classes from "./classes";\n'
                'type Inherited = (classes.Child)["count" | "ready" | "toString"];\n'
                'type Missing = Renamed["wrong" | "absent" | "wrong"];\n'
                'type StaticOnly = Renamed["service"];\n'
                'type Numeric = Renamed[0];\n'
                'type DynamicField = classes.Dynamic["name"];\n'
                'type MissingDynamicField = classes.Dynamic["Service"]["get"];\n'
                'type StringBox = Box<string>;\n'
                'type Generic = Box<string>["absent"];\n'
                'type ViaAlias = StringBox["absent"];\n',
        },
    ),
    "class_static_property_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "base.ts":
                'import { Missing } from "missing-base";\n'
                'export class Base extends Missing { static status = 1; instance = 2; }\n',
            "index.ts":
                'import { Base as Renamed } from "./base";\n'
                'import * as library from "./base";\n'
                'class Child extends Renamed {}\n'
                'Child.status;\n'
                'Child.instance;\n'
                'Renamed.statu;\n'
                'library.Base.absent();\n'
                'function shadow(Renamed: { present: number }) { return Renamed.present; }\n',
        },
    ),
    "class_imported_inheritance_override": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noImplicitOverride":true},"files":["index.ts"]}',
            "root.ts": 'export default class Root { constructor(public count: number) {} }\n',
            "base.ts": 'import Root from "./root";\n'
                       'export class Original extends Root { static item = 1; }\n',
            "barrel.ts": 'export { Original as Renamed } from "./base";\n',
            "index.ts": 'import * as bases from "./barrel";\n'
                        'export class Child extends bases.Renamed {\n'
                        '    override absent = 1;\n'
                        '    static item = 2;\n'
                        '    constructor(public count: number) { super(count); }\n'
                        '}\n',
        },
    ),
    "class_override_member_names": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noImplicitOverride":true},"files":["index.ts"]}',
            "index.ts":
                'const key = Symbol();\n'
                'const other = Symbol();\n'
                'let dynamic = "method";\n'
                'class Base { doSomething() {} [key]() {} static createInstance() {} }\n'
                'class Middle extends Base {}\n'
                'class Child extends Middle {\n'
                '    override doSomethang() {}\n'
                '    static override createInstanc() {}\n'
                '    override [other]() {}\n'
                '    [key]() {}\n'
                '    override [dynamic]() {}\n'
                '}\n'
                'class Correct extends Base { override [key]() {} override ["doSomething"]() {} }\n'
                'class Standalone { override [dynamic]() {} }\n'
                'enum Keys { method = "doSomething" }\n'
                'declare const method: "doSomething";\n'
                'class ByEnum extends Base { override [Keys.method]() {} }\n'
                'class ByLiteral extends Base { override [method]() {} }\n'
                'declare class AmbientChild extends Base { doSomething(): void; override missing(): void; }\n',
        },
    ),
    "class_local_inheritance_override": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","files":["index.ts"]}',
            "base.json": '{"compilerOptions":{"target":"ES2022","noImplicitOverride":true}}',
            "index.ts":
                'class Base { value = 1; static item = 1; constructor(public count: number) {} }\n'
                'class Middle extends Base {\n'
                '    override absent = 1;\n'
                '    value = 2;\n'
                '    static item = 2;\n'
                '    constructor(public count: number) { super(count); }\n'
                '}\n'
                'export class Leaf extends Middle {\n'
                '    override value = 2;\n'
                '    override missing() {}\n'
                '    constructor(public override count: number) { super(count); }\n'
                '}\n',
        },
    ),
    "unchecked_index_signature_reads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "index.ts": 'export function read(values: { [key: string]: number; known: number }, key: string): number {\n'
                        '    const known: number = values["known"];\n'
                        '    return values[key];\n'
                        '}\n'
                        'export function write(values: { [key: string]: number }, key: string): void {\n'
                        '    values[key] = undefined;\n'
                        '}\n',
        },
    ),
    "project_path_aliases": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./config/base.json","compilerOptions":{"outDir":"dist","rootDir":"."},'
                             '"files":["src/index.ts"]}',
            "config/base.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","moduleResolution":"bundler",'
                                '"paths":{"@app/*":["../absent/*","../src/*"],"@app/value":["../src/selected"]}}}',
            "src/index.ts": 'import { label } from "@app/value";\n'
                            'import { count } from "@app/count";\n'
                            'export const result: string = label + count;\n',
            "src/value.ts": 'export const label: number = 1;\n',
            "src/selected.ts": 'export const label: string = "ready";\n',
            "src/count.ts": 'export const count: number = 2;\n',
        },
    ),
    "package_directory_shadowing": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","moduleResolution":"bundler"},'
                             '"files":["app/a/index.ts","app/b/index.ts","app/c/index.ts"]}',
            "app/a/index.ts": 'import { value } from "fixture";\nexport const a: string = value;\n',
            "app/b/index.ts": 'import { value } from "fixture";\nexport const b: number = value;\n',
            "app/c/index.ts": 'import { value } from "fixture";\nexport const c: string = value;\n',
            "node_modules/fixture/index.d.ts": "export declare const value: string;\n",
            "app/b/node_modules/fixture/index.d.ts": "export declare const value: number;\n",
        },
    ),
    "inherited_index_signature_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,'
                             '"noPropertyAccessFromIndexSignature":true},"files":["index.ts"]}',
            "index.ts": 'interface Base { readonly [key: string]: number; }\n'
                        'interface Middle extends Base {}\n'
                        'interface Final extends Middle { exact: number; }\n'
                        'type Count = Final[string];\n'
                        'type Named = Final["other"];\n'
                        'export const wrongCount: Count = "bad";\n'
                        'export const wrongNamed: Named = "bad";\n'
                        'export function run(values: Final, key: string) {\n'
                        '    const wrong: string = values[key];\n'
                        '    values[key] = 2;\n'
                        '    const dot: number = values.missing;\n'
                        '    values.exact = 1;\n'
                        '}\n',
        },
    ),
    "dot_index_signature_options": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","files":["index.ts"]}',
            "base.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true,'
                         '"noPropertyAccessFromIndexSignature":true}}',
            "index.ts": 'interface Base { readonly inherited: number; }\n'
                        'interface Counts extends Base { known: number; [key: string]: number; }\n'
                        'export function run(values: Counts) {\n'
                        '    const known: number = values.known;\n'
                        '    const direct: number = values["inherited"];\n'
                        '    values["inherited"] = 1;\n'
                        '    const indexed: number = values.count;\n'
                        '    values.total = 1;\n'
                        '    const bracket: number | undefined = values["count"];\n'
                        '}\n',
        },
    ),
    "string_and_dynamic_collection_indices": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "index.ts": 'export function run(text: string, values: number[], pair: [string], i: number, key: string) {\n'
                        '    const first: string = text[i];\n'
                        '    const second: string = text["0"];\n'
                        '    const array = values[key];\n'
                        '    const tuple = pair[key];\n'
                        '    const invalid = text[key];\n'
                        '    const length: number = values["length"];\n'
                        '}\n',
        },
    ),
    "nested_imported_array_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'export interface Data { items?: ReadonlyArray<{ id: string }> }\n'
                           'export function getMenu(items: { title: string }[]) { return { items }; }\n',
            "index.ts": 'import type { Data, getMenu } from "./provider";\n'
                        'type Extended = Data & { title: string };\n'
                        'export function fromProperty(props: { menu: ReturnType<typeof getMenu> }) {\n'
                        '    return props.menu.items.map(({ title }) => { const wrong: number = title; return wrong; });\n'
                        '}\n'
                        'export function fromBinding({ items: results = [] }: Data) {\n'
                        '    return results.find(item => { const wrong: number = item.id; return wrong; });\n'
                        '}\n'
                        'export function fromIntersection(props: Extended) {\n'
                        '    return props.items?.find(item => { const wrong: number = item.id; return wrong; });\n'
                        '}\n'
                        'export function fromRest({ title, ...rest }: Extended) {\n'
                        '    return rest.items?.find(item => { const wrong: number = item.id; return wrong; });\n'
                        '}\n'
                        'export function noContext(props: { items: any }) {\n'
                        '    return props.items.map(item => item.id);\n'
                        '}\n',
        },
    ),
    "imported_boolean_literal_narrowing": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'type Ready = true | string;\n'
                           'export declare function open(): Promise<Ready>;\n'
                           'export declare function close(): Promise<false | string>;\n'
                           'export declare function either(): Promise<boolean | string>;\n',
            "index.ts": 'import { open, close, either } from "./provider";\n'
                        'export async function once(check: boolean) {\n'
                        '    const status = check ? await open() : "unavailable";\n'
                        '    if (status === true) return;\n'
                        '    const message: string = status;\n'
                        '    const result = await close();\n'
                        '    if (result !== false) { const message: string = result; }\n'
                        '    const broad = await either();\n'
                        '    if (broad === true) return;\n'
                        '    const messageOrFalse: boolean | string = broad;\n'
                        '}\n',
        },
    ),
    "imported_callable_object_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"jsx":"react-jsx"},"files":["index.tsx"]}',
            "provider.ts": 'import type { External } from "./missing";\n'
                           'export interface Entry { size: number }\n'
                           'export interface Draft { attachments: ReadonlyArray<Entry> }\n'
                           'export interface LooseDraft { attachments: ReadonlyArray<External> }\n'
                           'export interface Repository {\n'
                           '    open(id: string): Draft | null;\n'
                           '    load: () => Promise<Draft>;\n'
                           '}\n'
                           'export declare function getRepository(): Repository;\n'
                           'export type FeedEntry = { kind: "draft"; draft: Draft } | { kind: "empty" }\n'
                           '    | { kind: "loose"; draft: LooseDraft };\n'
                           'export declare function getEntry(): FeedEntry;\n',
            "index.tsx": 'import { getEntry, getRepository, type Repository } from "./provider";\n'
                        'declare function EntryView(props: { name: string }): null;\n'
                        'export function selected(flag: boolean) {\n'
                        '    const { open } = getRepository();\n'
                        '    const draft = flag ? open("first") : null;\n'
                        '    return draft?.attachments.map(attachment => { const wrong: string = attachment.size; });\n'
                        '}\n'
                        'export async function saved(options: { repo: Repository }) {\n'
                        '    const result = await options.repo.load();\n'
                        '    return result.attachments.filter(attachment => { const wrong: string = attachment.size; return true; });\n'
                        '}\n'
                        'export function fromUnion() {\n'
                        '    const entry = getEntry();\n'
                        '    if (entry.kind !== "draft") return;\n'
                        '    const { draft } = entry;\n'
                        '    draft.attachments.forEach(attachment => { const wrong: string = attachment.size; });\n'
                        '}\n'
                        'export function fromLoose() {\n'
                        '    const entry = getEntry();\n'
                        '    if (entry.kind !== "loose") return;\n'
                        '    const { draft } = entry;\n'
                        '    const visible = draft.attachments.filter(() => true);\n'
                        '    return visible.map(item => <EntryView key={item.id} name={item.name} />);\n'
                        '}\n',
        },
    ),
    "nullish_lookup_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "provider.ts": 'import type { Missing } from "./missing";\n'
                           'export type Key = Missing;\n'
                           'export type Item = { end: number; name: string };\n'
                           'declare const items: Readonly<Record<Missing, Item>>;\n'
                           'export function lookup(key: Missing) { return items[key]; }\n'
                           'export declare function optional(): Item | undefined;\n',
            "barrel.ts": 'export { lookup, optional as default, type Key, type Item } from "./provider";\n',
            "index.ts": 'import optional, { lookup, type Item, type Key } from "./barrel";\n'
                        'declare const table: Readonly<Record<Key, Item>>;\n'
                        'declare function fallback(): Item;\n'
                        'export function run(items: Item[], unknowns: unknown[], values: any[], key: Key, useTable: boolean) {\n'
                        '    const found = items.find(item => item.end === 0);\n'
                        '    found.name;\n'
                        '    const nullable: (Item | null)[] = items;\n'
                        '    const filtered = nullable.find((item): item is Item => item !== null);\n'
                        '    filtered.name;\n'
                        '    const previous = items.at(-1);\n'
                        '    let offset = 0;\n'
                        '    const start = offset;\n'
                        '    if (previous?.end === start && previous.name) { previous.name; }\n'
                        '    previous.name;\n'
                        '    const unknown = unknowns.at(0);\n'
                        '    unknown.name;\n'
                        '    values.find(() => true).name;\n'
                        '    const imported = lookup(key);\n'
                        '    imported.name;\n'
                        '    const declared = optional();\n'
                        '    declared.name;\n'
                        '    const selected = useTable ? table[key] : fallback();\n'
                        '    selected.name;\n'
                        '}\n',
        },
    ),
    "array_and_tuple_indexed_writes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "index.ts": 'type Pair = readonly [string, number];\n'
                        'type Counts = ReadonlyArray<number>;\n'
                        'export function write(values: number[], a: readonly number[], b: Pair, c: Counts, i: number) {\n'
                        '    values[i] = "bad";\n'
                        '    values[i] = undefined;\n'
                        '    a[0] = "bad";\n'
                        '    b["1"] = "bad";\n'
                        '    b[i] = 1;\n'
                        '    c[i] = 1;\n'
                        '    b[4] = 1;\n'
                        '    b[-1] = "bad";\n'
                        '    b[i] = true;\n'
                        '}\n',
        },
    ),
    "variadic_tuple_indexed_reads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "provider.ts": 'export declare function tuple(callback: (value: [string, ...number[]]) => void): void;\n',
            "index.ts": 'import { tuple } from "./provider";\n'
                        'type Tail = number[];\n'
                        'type Values = [string, ...Tail];\n'
                        'type Member = [string, ...Tail][4];\n'
                        'export function run(values: Values) {\n'
                        '    const prefix: number = values[0];\n'
                        '    const tail: number = values[3];\n'
                        '}\n'
                        'export const wrong: Member = "text";\n'
                        'export function binding([, first, second = 1]: Values) {\n'
                        '    const missing: number = first; const wrong: string = second;\n'
                        '}\n'
                        'tuple(([, first, second = 1]) => { const missing: number = first; const wrong: string = second; });\n',
        },
    ),
    "array_and_tuple_indexed_reads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "index.ts": 'type Pair = readonly [string, number];\n'
                        'export function run(pair: Pair, values: number[], index: number) {\n'
                        '    const first: number = pair["0"];\n'
                        '    const second: string = pair[1];\n'
                        '    const checked: number = values[index];\n'
                        '    const variable: string | number = pair[index];\n'
                        '    const negative = pair[-1];\n'
                        '    const negativeString = pair["-1"];\n'
                        '    const outside = pair["3"];\n'
                        '}\n'
                        'export function inline(pair: [string, number]) { return pair[2]; }\n',
        },
    ),
    "destructured_array_indexed_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noUncheckedIndexedAccess":true},'
                             '"files":["index.ts"]}',
            "provider.ts": 'type Counts = ReadonlyArray<number>;\n'
                           'export declare function use(callback: (values: Counts) => void): void;\n',
            "index.ts": 'import { use } from "./provider";\n'
                        'export function run([first, second = 1]: number[]) {\n'
                        '    const missing: number = first;\n'
                        '    const wrong: string = second;\n'
                        '}\n'
                        'use(([first, second = 1]) => { const missing: number = first; const wrong: string = second; });\n',
        },
    ),
    "variadic_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'export declare function remote(callback: (label: string, ...values: number[]) => void): void;\n',
            "index.ts": 'import { remote } from "./provider";\n'
                        'declare function local(callback: (...values: number[]) => void): void;\n'
                        'local((first, second) => { const wrong: string = second; });\n'
                        'remote((label, first, second) => { const wrong: string = second; });\n',
        },
    ),
    "imported_empty_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'export declare function empty(callback: () => void): void;\n'
                           'export declare function options(config: { run: () => void }): void;\n'
                           'export declare function loose(callback: any): void;\n',
            "index.ts": 'import { empty, options, loose } from "./provider";\n'
                        'empty(((...args) => {}));\n'
                        'options({ run: (...args) => {} });\n'
                        'loose((...args) => {});\n',
        },
    ),
    "imported_object_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'interface Options { nested: { run: (value: number) => void; read: (input: { data: { value: number } }) => void; tuple: (input: readonly [string, { count: number }]) => void }; }\n'
                           'declare function use(options: Options): void;\n'
                           'export { use as named };\n'
                           'export default use;\n',
            "index.ts": 'import use, { named } from "./provider";\n'
                        'named({ nested: { run: value => { const wrong: string = value; }, read: () => {}, tuple: () => {} } });\n'
                        'use({ nested: { run: value => { const wrong: string = value; },\n'
                        '    read: ({ data: { value } }) => { const wrong: string = value; },\n'
                        '    tuple: ([, { count }]) => { const wrong: string = count; } } });\n',
        },
    ),
    "contextual_mapped_objects_and_promises": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ESNext","jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "provider.ts": (
                'export interface Options { run: (input: { value: number }) => void; label: string; }\n'
                'export interface Storage { load: () => Promise<number>; }\n'
                'export declare function use(options: Partial<Options>): void;\n'
                'export declare function View(props: Omit<Options, "label"> & { active: boolean }): null;\n'
            ),
            "index.tsx": (
                'import { use, View, type Options, type Storage } from "./provider";\n'
                'declare function local(options: Partial<Options>): void;\n'
                'local({ run: ({ value }) => { const wrong: string = value; } });\n'
                'use({ run: ({ value }) => { const wrong: string = value; } });\n'
                'export const view = <View active run={({ value }) => { const wrong: string = value; }} />;\n'
                'export function check(storage: Storage) {\n'
                '    storage.load().then(value => { const wrong: string = value; }).catch(error => error);\n'
                '    const pending = Promise.withResolvers<number>();\n'
                '    const forwarded = pending;\n'
                '    forwarded.promise.then(value => { const wrong: string = value; });\n'
                '}\n'
                'export function shadow(Promise: any) {\n'
                '    Promise.withResolvers().promise.then(value => value);\n'
                '}\n'
            ),
        },
    ),
    "imported_array_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "provider.ts": 'type Names = readonly string[];\n'
                           'export declare const names: Names;\n'
                           'export declare function list(): number[];\n'
                           'export declare function load(): Promise<Names>;\n',
            "barrel.ts": 'export { names, list, load } from "./provider";\n',
            "index.ts": 'import { names, list } from "./barrel";\n'
                        'import * as source from "./barrel";\n'
                        'export async function run() {\n'
                        '    names.forEach(name => { const wrong: number = name; });\n'
                        '    list().forEach(value => { const wrong: string = value; });\n'
                        '    (await source.load()).forEach(name => { const wrong: number = name; });\n'
                        '}\n'
                        'export function shadow(list: any) { list().forEach(value => value); }\n',
        },
    ),
    "imported_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.ts": 'export function visit(callback: (value: number) => void): void { callback(1); }\n',
            "relay.ts": 'export { visit } from "./values";\n',
            "index.ts": 'import { visit } from "./relay";\n'
                        'import * as values from "./values";\n'
                        'visit(value => { const wrong: string = value; });\n'
                        'values.visit(value => { const right: number = value; });\n',
        },
    ),
    "array_callback_context_from_normalization": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts": 'function preserve<T>(value: T, delay: number): T { return value; }\n'
                        'export function normalize(source: string | readonly string[], query: string | null) {\n'
                        '    const values = typeof source === "string" ? [source] : source;\n'
                        '    values.map(value => { const wrong: number = value; });\n'
                        '    const all = "string" !== typeof source ? source : [source];\n'
                        '    all.every(value => { const wrong: number = value; return true; });\n'
                        '    const words = (preserve(query, 1) ?? "").trim().split(" ");\n'
                        '    words.forEach(word => { const wrong: number = word; });\n'
                        '    preserve(values, 1).map(value => { const wrong: number = value; });\n'
                        '    const groups: Record<string, number[]> = {};\n'
                        '    for (const group of Object.values(groups)) {\n'
                        '        group.sort((left, right) => { const wrong: string = left; return left - right; });\n'
                        '    }\n'
                        '}\n'
                        'export async function gather(promises: Promise<number>[], untyped: any) {\n'
                        '    const settled = await Promise.allSettled([Promise.resolve(1)]);\n'
                        '    settled.find(result => result.status === "fulfilled");\n'
                        '    (await Promise.all(promises)).forEach(value => { const wrong: string = value; });\n'
                        '    (await Promise.all([Promise.resolve(1), 2])).map(value => { const wrong: string = value; });\n'
                        '    (await Promise.all(untyped)).map(value => value);\n'
                        '}\n',
        },
    ),
    "imported_union_property_diagnostics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.ts": 'import type { Imported } from "./missing";\n'
                         'export interface Left extends Omit<Imported, "value"> { value: string }\n'
                         'export interface Right { kind: "right"; id: number }\n'
                         'export type Open = Left | Right;\n'
                         'export type Closed = { kind: "left"; value: string } | Right;\n',
            "relay.ts": 'export type { Closed, Open } from "./values";\n',
            "index.ts": 'import type { Closed, Open } from "./relay";\n'
                        'export function access(value: Open) {\n'
                        '    value.value;\n'
                        '    if (value.kind === "left") value.value;\n'
                        '    if (value.kind === "right") value.value;\n'
                        '    if ("value" in value) value.value;\n'
                        '}\n'
                        'export function closed(value: Closed) {\n'
                        '    value.value;\n'
                        '    if (value.kind === "left") value.value;\n'
                        '    if (value.kind === "right") value.value;\n'
                        '    if (value.kind == "left") value.value;\n'
                        '}\n'
                        'export function afterInnerBranch(value: Closed) {\n'
                        '    if (value.kind !== "right") {\n'
                        '        if (value.value === "special") { const ok: string = value.value; }\n'
                        '        const wrong: number = value.value;\n'
                        '    }\n'
                        '    value.value;\n'
                        '}\n'
                        'export function items(values: Open[]) {\n'
                        '    return values.map(value => value.kind === "left" ? value.value : "");\n'
                        '}\n'
                        'export const fromBinding = ({ value }: { value: Closed }) => {\n'
                        '    if (value.kind === "left") return () => value.value;\n'
                        '    value.value;\n'
                        '    return () => "";\n'
                        '};\n'
                        'export const fromClosure = (value: Closed) => {\n'
                        '    if (value.kind === "left") return () => value.value;\n'
                        '    return () => "";\n'
                        '};\n',
        },
    ),
    "imported_nested_union_discriminants": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.d.ts": (
                'export type Init = { kind: "system"; phase: "init"; label: string; detail: { status: "on" | "off" } };\n'
                'export type Ready = { kind: "system"; phase: "ready"; online: boolean };\n'
                'export type Task = { kind: "task"; phase: "init"; label: number };\n'
                'export type Log = { kind: "log"; text: string };\n'
                'export type Success = { kind: "result"; phase: "success"; result: number };\n'
                'export type Failure = { kind: "result"; phase: "error"; message: string };\n'
                'export type Result = Success | Failure;\n'
                'export type Message = Init | Ready | Task | Log | Result;\n'
            ),
            "index.ts": (
                'import type { Message } from "./values";\n'
                'export function read(value: Message) {\n'
                '    if (value.kind === "system" && value.phase === "init") {\n'
                '        const wrong: number = value.label;\n'
                '        value.online;\n'
                '        if (value.detail.status === "on") { const nested: number = value.label; }\n'
                '    }\n'
                '    if (value.kind === "result" && value.phase === "error") {\n'
                '        const wrong: number = value.message;\n'
                '    }\n'
                '    if (value.kind === "log") {\n'
                '        const wrong: number = value.text;\n'
                '    }\n'
                '}\n'
            ),
        },
    ),
    "aliased_imported_discriminants": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.d.ts": (
                'export type Ready = { kind: "live"; phase: "ready"; name: string };\n'
                'export type Waiting = { kind: "live"; phase: "waiting" };\n'
                'export type Idle = { kind: "idle" };\n'
                'export type State = Ready | Idle | Waiting;\n'
            ),
            "index.ts": (
                'import type { State } from "./values";\n'
                'export function run(input: State) {\n'
                '    const state = input;\n'
                '    const ready = state.kind === "live" && state.phase === "ready";\n'
                '    const active = ready;\n'
                '    if (active) { const wrong: number = state.name; }\n'
                '    if (false !== active) { const wrong: number = state.name; }\n'
                '    const isIdle = input.kind === "idle";\n'
                '    if (isIdle) input.name;\n'
                '}\n'
                'export function assign(state: State, next: State) {\n'
                '    const ready = state.kind === "live" && state.phase === "ready";\n'
                '    if (ready) state.name;\n'
                '    ({ state } = { state: next });\n'
                '}\n'
                'export function explicit(state: State) {\n'
                '    const ready: boolean = state.kind === "live" && state.phase === "ready";\n'
                '    if (ready) state.name;\n'
                '}\n'
            ),
        },
    ),
    "jsx_imported_discriminant_paths": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"jsx":"react-jsx"},"files":["index.tsx"]}',
            "values.ts": 'export interface Single { kind: "single"; label: string; run: () => void }\n'
                         'export type Multiple = { kind: "multiple"; name: string } & ({ first: number } | { last: number });\n'
                         'export interface Empty { kind: "empty" }\n'
                         'export type Selection = Single | Multiple | Empty;\n',
            "index.tsx": 'import type { Selection, Single, Multiple } from "./values";\n'
                         'declare function SingleView(props: { state: Single }): null;\n'
                         'declare function MultipleView(props: { state: Multiple }): null;\n'
                         'declare function Label(props: { label: string; role: "button" | "link"; onPress?: () => void }): null;\n'
                         'export function preview(props: { state: Selection | null }) {\n'
                         '    const { state } = props;\n'
                         '    if (state === null || state.kind === "empty") return null;\n'
                         '    return state.kind === "single" ? <SingleView key="a" state={state} /> : <MultipleView key="b" state={state} />;\n'
                         '}\n'
                         'export function labels(props: { state: Selection }) {\n'
                         '    if (props.state.kind === "empty") return null;\n'
                         '    if (props.state.kind === "multiple") return null;\n'
                         '    return <Label key="c" label={props.state.label} role="button" onPress={props.state.run} />;\n'
                         '}\n',
        },
    ),
    "intersection_property_diagnostics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.ts": 'import type { State } from "./missingState";\n'
                         'export declare function load(): State;\n',
            "relay.ts": 'import { load } from "./values";\n'
                        'export function forward() { return load(); }\n',
            "index.ts": 'import type { Base } from "./missingBase";\n'
                        'import type { forward } from "./relay";\n'
                        'type NamedBase = Base<{ id: string }>;\n'
                        'interface Params extends NamedBase { readonly count: number }\n'
                        'export function simple(input: Params) {\n'
                        '    input.count;\n'
                        '    input.missing;\n'
                        '}\n'
                        'export function composed(input: Params & { readonly state: ReturnType<typeof forward> }) {\n'
                        '    input.count;\n'
                        '    input.state;\n'
                        '    input.missing;\n'
                        '    if ("other" in input) { input.other; }\n'
                        '}\n',
        },
    ),
    "imported_arrow_and_union_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "values.ts": 'type Value = { count: number };\n'
                         'const visit = (callback: (value: number) => void, repeat = 1): number => repeat;\n'
                         'export { visit };\n'
                         'export function update(change: Value | null | ((current: Value | null) => void)): void {}\n'
                         'export interface Result { write: (data: string) => void }\n'
                         'export default (format: (value: number) => string): string => format(1);\n',
            "relay.ts": 'export { visit, default } from "./values";\n',
            "index.ts": 'import format, { visit } from "./relay";\n'
                        'import { update, type Result } from "./values";\n'
                        'visit(value => { const wrong: string = value; }, undefined);\n'
                        'visit();\n'
                        'new visit();\n'
                        'const fromDefault: number = format(value => value.toFixed(0));\n'
                        'update(current => { if (current) { const wrong: string = current.count; } });\n'
                        'export async function make(): Promise<Result | null> {\n'
                        '    return { write: data => { const wrong: number = data; } };\n'
                        '}\n'
                        'export const makeArrow = async (): Promise<Result | null> =>\n'
                        '    ({ write: data => { const wrong: number = data; } });\n',
        },
    ),
    "imported_generic_arrow_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.ts": (
                'type P = string;\n'
                'export const bind = <P, R>(cb: (params: P, count: number) => R) => (params: P) => cb(params, 1);\n'
                'export const apply = <P>(value: P, cb: (input: P, index?: number) => void) => cb(value);\n'
            ),
            "main.ts": (
                'import { bind } from "./api";\n'
                'import * as api from "./api";\n'
                'bind((value, count) => { const wrong: string = count; return value; });\n'
                'bind<number, number>((value, count) => { const wrong: string = value; return value + count; });\n'
                'api.apply<boolean>(true, (value, index) => { const wrong: number = value; const other: boolean = index; });\n'
            ),
        },
    ),
    "annotated_callable_export_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'type T = string;\n'
                'type Project = (callback: (item: { count: number }) => void) => number;\n'
                'export declare const project: Project;\n'
                'export declare const visit: <T>(item: T, callback: (value: T, label: string) => void) => boolean;\n'
                'export declare const load: () => Promise<number>;\n'
            ),
            "main.ts": (
                'import { project } from "./api";\n'
                'import * as api from "./api";\n'
                'const result: string = project(item => { const wrong: string = item.count; });\n'
                'const ok: boolean = api.visit(1, (value, label) => { const wrong: boolean = label; });\n'
                'api.visit(1);\n'
                'export async function read() { const wrong: string = await api.load(); }\n'
            ),
        },
    ),
    "imported_callable_overload_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export declare const visit: {\n'
                '    (fn: (item: { count: number }) => void): number;\n'
                '    (text: string, fn: (item: { label: string }) => void): boolean;\n'
                '};\n'
                'export declare const convert:\n'
                '    ((input: string, fn: (item: string) => string) => string) &\n'
                '    ((input: number, fn: (item: number) => number) => number);\n'
            ),
            "main.ts": (
                'import { visit, convert } from "./api";\n'
                'import * as api from "./api";\n'
                'const wrongResult: string = visit(({ count }) => { const wrong: string = count; });\n'
                'const ok: boolean = api.visit("source", item => { const wrong: number = item.label; });\n'
                'const converted: string = convert(1, item => { const wrong: string = item; return item; });\n'
            ),
        },
    ),
    "overloaded_options_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export declare const run: {\n'
                '    <T>(attempt: (signal: number) => T): T;\n'
                '    <T, E>(options: { try: (signal: number) => T; catch: (error: unknown) => E }): T | E;\n'
                '};\n'
                'export declare const read: {\n'
                '    <T>(options: { load: (key: string) => T }): T;\n'
                '    <T>(load: (key: number) => T): T;\n'
                '};\n'
                'export declare const route: {\n'
                '    <T>(options: { byId: (id: number) => T }): T;\n'
                '    <T>(options: { byName: (name: string) => T }): T;\n'
                '};\n'
            ),
            "main.ts": (
                'import { read, route, run } from "./api";\n'
                'run({\n'
                '    try: signal => { const wrong: string = signal; return signal; },\n'
                '    catch: error => error.message,\n'
                '});\n'
                'read(key => { const wrong: string = key; return key; });\n'
                'read({ load(key) { const wrong: number = key; return key; } });\n'
                'route({ byName: name => { const wrong: number = name; return name; } });\n'
            ),
        },
    ),
    "imported_overloaded_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "index.d.ts": 'export * as Factory from "./factory";\n',
            "factory.d.ts": (
                'interface Context { count: number }\n'
                'export declare const make: {\n'
                '    <T>(read: (context: Context) => string, optional?: boolean): string;\n'
                '    <T>(read: (context: Context) => T): T;\n'
                '    <T>(initialValue: T): T;\n'
                '};\n'
                'export declare const run: {\n'
                '    (label: string, count: number): number;\n'
                '    (label: number, read: (value: string) => void): void;\n'
                '    (label: number, read: (value: number) => void): void;\n'
                '    (label: number, read: (value: string, extra: boolean) => void): void;\n'
                '};\n'
                'export declare const fallback: {\n'
                '    <T>(initialValue: T): T;\n'
                '    <T>(read: (value: number) => T): T;\n'
                '};\n'
            ),
            "main.ts": (
                'import { Factory } from "./index";\n'
                'import { fallback, run } from "./factory";\n'
                'Factory.make((context) => { const wrong: string = context.count; return 1; });\n'
                'Factory.make(({ count }) => { const wrong: string = count; return count; });\n'
                'run(0, value => { const wrong: number = value; });\n'
                'run(0, (value, extra) => {});\n'
                'run(0, (value, extra = true) => { const wrong: number = value; });\n'
                'fallback(value => value);\n'
            ),
        },
    ),
    "imported_function_overloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export function use<T>(initial: T | (() => T)): number;\n'
                'export function use<T = undefined>(): string;\n'
                'export function run(callback: (value: number) => void): number;\n'
                'export function run(label: string, flag: boolean, callback: (value: string) => void): string;\n'
                'type Options = { onRead: (value: number) => void };\n'
                'export function setup(options: Options & { disabled: true }): boolean;\n'
                'export function setup(options: Options): string;\n'
            ),
            "service.d.ts": (
                'declare namespace Service {\n'
                '    function read(): string;\n'
                '    function read(key: string): number;\n'
                '}\n'
                'export = Service;\n'
            ),
            "implemented.ts": (
                'function format(input: number): string;\n'
                'function format(input?: number): string { return ""; }\n'
                'export { format };\n'
            ),
            "main.ts": (
                'import { use, run, setup } from "./api";\n'
                'import * as api from "./api";\n'
                'import service = require("./service");\n'
                'import { format } from "./implemented";\n'
                'const one: string = use(1);\n'
                'const zero: number = api.use();\n'
                'const member: string = service.read("a");\n'
                'run(n => { const wrong: string = n; });\n'
                'run("x", false, x => { const wrong: number = x; });\n'
                'run("x", false);\n'
                'use(1, 2);\n'
                'format();\n'
                'setup({ onRead: value => { const wrong: string = value; } });\n'
            ),
        },
    ),
    "mapped_fields_from_generic_member_spreads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["app.ts"]}',
            "schema.d.ts": (
                'export interface Atom<T> { readonly view: T }\n'
                'export declare const text: Atom<string>;\n'
                'export declare const number: Atom<number>;\n'
                'type Fields = Record<string, Atom<unknown>>;\n'
                'type Values<F extends Fields> = { readonly [K in keyof F]: F[K]["view"] };\n'
                'interface Struct<F extends Fields> extends Atom<Values<F>> { readonly items: F }\n'
                'export declare function struct<const F extends Fields>(fields: F): Struct<F>;\n'
                'export declare function list<S extends Atom<unknown>>(item: S): Atom<ReadonlyArray<S["view"]>>;\n'
                'export declare function swapped<F extends Fields>(input: F): { readonly items: any };\n'
            ),
            "model.ts": (
                'import { struct, list, text, number, swapped } from "./schema";\n'
                'const base = struct({ carried: list(text), replace: list(number) });\n'
                'export type Base = typeof base.view;\n'
                'const result = struct({ ...base.items, appended: list(number), replace: list(text) });\n'
                'export type Result = typeof result.view;\n'
                'const other = swapped({ carried: list(text) });\n'
                'const different = struct({ ...other.items, last: list(text) });\n'
                'export type Different = typeof different.view;\n'
            ),
            "app.ts": (
                'import type { Base, Result, Different } from "./model";\n'
                'export function check(base: Base, input: Result, different: Different) {\n'
                '  base.carried.map(value => { const wrong: number = value; });\n'
                '  input.carried.map(value => { const wrong: number = value; });\n'
                '  input.appended.find(value => { const wrong: string = value; return true; });\n'
                '  input.replace.filter(value => { const wrong: number = value; return true; });\n'
                '  different.carried.some(value => value === 1);\n'
                '}\n'
            ),
        },
    ),
    "indexed_method_schema_primitives": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","moduleResolution":"bundler","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Chain { pipe<A>(this: A): A; pipe<A, B = never>(this: A, next: (value: A) => B): B }\n'
                'interface Carrier<T, Self> extends Chain { readonly view: T; readonly again: Self; refine(rule: string): this["again"] }\n'
                'interface Atom<T> extends Carrier<T, Atom<T>> {}\n'
                'export declare const text: Atom<string>;\n'
                'export declare const count: Atom<number>;\n'
                'export declare const loose: Atom<any>;\n'
                'interface As<To extends Atom<unknown>> extends Carrier<To["view"], As<To>> { readonly view: To["view"] }\n'
                'export declare function convert<To extends Atom<unknown>>(to: To): <From>(from: From) => As<To>;\n'
                'interface Change<T> extends Carrier<T, Atom<boolean>> {}\n'
                'export declare const changing: Change<number>;\n'
                'type Fields = Record<string, {readonly view: unknown}>;\n'
                'type Values<F extends Fields> = { [K in keyof F]: F[K]["view"] };\n'
                'export declare function fields<F extends Fields>(items: F): Atom<Values<F>>;\n'
                'interface Mixed extends Carrier<number, Atom<number>> { choose(rule: number): this["again"]; choose(rule: string): Atom<boolean> }\n'
                'export declare const mixed: Mixed;\n'
                'interface Key<K> { readonly token: K }\n'
                'interface Mark<S extends Atom<unknown>, K> { readonly view: S["view"] & Key<K>; }\n'
                'export declare function tag<K extends string>(key: K): <S extends { again: Atom<unknown> }>(schema:S) => Mark<S["again"], K>;\n'
                'interface Misleading extends Carrier<string, Atom<any>> {}\n'
                'export declare const misleading: Misleading;\n'
            ),
            "identities.ts": (
                'import {text, count, loose, misleading, convert, tag} from "./schema";\n'
                'export const str = count.pipe(convert(text)).refine("valid");\n'
                'const identity = <K extends string>(name: K) => {\n'
                '    return str.pipe(tag<K>(name));\n'
                '};\n'
                'export const primary = identity("primary");\n'
                'export type Id = typeof primary.view;\n'
                'const unverified = loose.pipe(tag("unverified"));\n'
                'export type LooseId = typeof unverified.view;\n'
                'export type MaybeId = Id | undefined;\n'
                'export type UnknownId = unknown;\n'
                'const changed = misleading.pipe(tag("changed"));\n'
                'export type ChangedId = typeof changed.view;\n'
            ),
            "atoms.ts": (
                'import {text, count, convert, changing, loose, mixed} from "./schema";\n'
                'export const transformed = text.pipe(convert(count));\n'
                'export const checked = transformed.refine("rule");\n'
                'export const different = changing.refine("rule");\n'
                'export const unchecked = loose.refine("rule");\n'
                'export const selected = mixed.choose("text");\n'
            ),
            "model.ts": (
                'import {fields} from "./schema";\n'
                'import {transformed, checked, different, unchecked, selected} from "./atoms";\n'
                'const schema = fields({transformed, checked, different, unchecked, selected});\n'
                'export type Row = typeof schema.view;\n'
            ),
            "main.ts": (
                'import type {Row} from "./model";\n'
                'export function render(row: Row) {\n'
                '  const wrongResult: string = row.transformed;\n'
                '  const wrongCheck: boolean = row.checked;\n'
                '  const wrongChange: number = row.different;\n'
                '  const okay: boolean = row.different;\n'
                '  const overloaded: boolean = row.selected;\n'
                '  row.unchecked.map(value => value);\n'
                '}\n'
                'import type {Id, MaybeId, UnknownId, LooseId, ChangedId} from "./identities";\n'
                'interface Run { id: string; extra: string }\n'
                'export function sure(run: Run | undefined, request: {id: Id}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
                'export function maybe(run: Run | undefined, request: {id: MaybeId}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
                'export function optional(run: Run | undefined, request: {id?: Id}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
                'export function opaque(run: Run | undefined, request: {id: UnknownId}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
                'export function loose(run: Run | undefined, request: {id: LooseId}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
                'export function changed(run: Run | undefined, request: {id: ChangedId}) {\n'
                '    if (run?.id !== request.id) return;\n'
                '    return run.extra;\n'
                '}\n'
            ),
        },
    ),
    "jsx_projected_function_parameter": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve","noEmit":true,"target":"ES2022"},"files":["use.tsx"]}',
            "props.d.ts": (
                'export type PropsOf<T> = T extends (p: infer P) => unknown ? P : never;\n'
                'type Component<P> = ((props: P) => string) | (new (props: P, context: any) => object);\n'
                'interface Tags { input: { onChange(n: number): void } }\n'
                'export type Chosen<T> = T extends Component<infer P> ? P : T extends keyof Tags ? Tags[T] : {};\n'
                'export declare function Row(props: { label: string; select: (flag: boolean) => void; children?: null }): null;\n'
                'export type Loose<T> = T extends ((p: infer U) => string) ? U : { change: any };\n'
                'export type Second<T> = T extends ((p: number, q: infer U) => unknown) ? U : { change: any };\n'
                'export declare function Overloaded(x: { label: string }): null;\n'
                'export declare function Overloaded(x: { change: any }): null;\n'
            ),
            "switch.tsx": (
                'import type { PropsOf, Chosen, Loose, Second } from "./props";\n'
                'import { Row, Overloaded } from "./props";\n'
                'export function Switch(props: Omit<PropsOf<typeof Row>, "children"> & { change: (value: boolean) => void }) { return null; }\n'
                'export function Special(props: Omit<Chosen<typeof Row>, "children"> & { change: (value: boolean) => void }) { return null; }\n'
                'declare function Local(props: { label: string; select: (n: string) => void }): null;\n'
                'export function Here(props: PropsOf<typeof Local> & { change: (value: boolean) => void }) { return null; }\n'
                'type Own<T> = T extends (p: infer U) => void ? U : never;\n'
                'export function OwnSwitch(props: Omit<Own<typeof Row>, "children"> & { enabled?: number }) { return null; }\n'
                'export declare const LooseSwitch: (p: Loose<typeof Row>) => null;\n'
                'export declare const Over: (p: PropsOf<typeof Overloaded>) => null;\n'
                'export declare const Slot: (p: Second<typeof Row>) => null;\n'
            ),
            "use.tsx": (
                'import { Switch, Special, Here, OwnSwitch, LooseSwitch, Over, Slot } from "./switch";\n'
                'const a = <Switch label="x" select={x => { const bad: string = x; }} change={v => { const bad: number = v; }} />;\n'
                'const b = <Special change={v => { const bad: number = v; }} />;\n'
                'const c = <Here label="x" select={s => { const bad: number = s; }} change={v => { const bad: number = v; }} />;\n'
                'const d = <OwnSwitch label="x" select={x => { const bad: string = x; }} />;\n'
                'const e = <LooseSwitch change={n => { const bad: number = n; }} />;\n'
                'const f = <Over change={n => { const bad: number = n; }} />;\n'
                'const g = <Slot change={n => { const bad: number = n; }} />;\n'
            ),
        },
    ),
    "jsx_imported_noncallable_union": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve","target":"ES2022"},"files":["use.tsx"]}',
            "view.d.ts": (
                'export interface Properties { opacity: number }\n'
                'export type Choice<T> = null | false | T | ReadonlyArray<Choice<T>>;\n'
                'export type Style = Choice<Readonly<Partial<Properties>>>;\n'
                'export type Forward<T> = Choice<T>;\n'
                'export interface View { ref?: string; style?: Style }\n'
            ),
            "pressable.d.ts": (
                'import type { View, Style, Choice, Forward, Properties } from "./view";\n'
                'interface State { readonly pressed: boolean }\n'
                'type Base = Readonly<{ style?: Style | ((state: State) => Style) | undefined }>;\n'
                'interface Props extends Readonly<Omit<View, keyof Base> & Base> {}\n'
                'declare const component: (props: Omit<Props, "ref"> & { ref?: string }) => null;\n'
                'export default component;\n'
                'export declare const Plain: (p: { x: Forward<Properties> | ((s: State) => void) }) => null;\n'
                'export declare const Ambiguous: (p: { x: Choice<(s: string) => void> | ((s: State) => void) }) => null;\n'
                'export declare const Dynamic: (p: { x: Choice<any> | ((s: State) => void) }) => null;\n'
                'export declare const Unknown: (p: { x: Choice<unknown> | ((s: State) => void) }) => null;\n'
            ),
            "index.d.ts": 'export { default as Pressable, Plain, Ambiguous, Dynamic, Unknown } from "./pressable";\n',
            "use.tsx": (
                'import { Pressable, Plain, Ambiguous, Dynamic, Unknown } from "./index";\n'
                'const button = <Pressable style={({ pressed }) => { const bad: number = pressed; return null; }} />;\n'
                'const plain = <Plain x={s => { const bad: string = s.pressed; }} />;\n'
                'const ambiguous = <Ambiguous x={s => {}} />;\n'
                'const dynamic = <Dynamic x={s => {}} />;\n'
                'const unknown = <Unknown x={s => {}} />;\n'
                'type Local<T> = false | T | ReadonlyArray<Local<T>>;\n'
                'declare const Box: (p: { x: Local<{ opacity: number }> | ((s: boolean) => void) }) => null;\n'
                'const box = <Box x={s => { const bad: number = s; }} />;\n'
                'type Shadow = { opacity: number };\n'
                'declare function inspect<Shadow>(x: Shadow | ((s: boolean) => void)): void;\n'
                'function call<Shadow>() { inspect<Shadow>(s => { const bad: string = s; }); }\n'
            ),
        },
    ),
    "mapped_nested_array_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["source.ts"]}',
            "rows.d.ts": (
                'export interface Cell { label: string }\n'
                'export declare function cells(n: number): ReadonlyArray<Cell>;\n'
            ),
            "source.ts": (
                'interface Link { linkedAt: string; }\n'
                'interface Chain { readonly layers: ReadonlyArray<Link>; }\n'
                'declare function links(): ReadonlyArray<Chain>;\n'
                'declare function visible(link: Link): boolean;\n'
                'const chains = links()\n'
                '  .map(chain => [...chain.layers].reverse().filter(visible))\n'
                '  .filter(layers => layers.length > 0)\n'
                '  .sort((left, right) =>\n'
                '    Math.max(...right.map(link => { const bad: number = link.linkedAt; return Date.parse(link.linkedAt); })) -\n'
                '    Math.max(...left.map(link => Date.parse(link.linkedAt)))\n'
                '  );\n'
                'const single = links().map(chain => chain.layers);\n'
                'single.forEach(layer => layer.forEach(item => { const bad: boolean = item.linkedAt; }));\n'
                'const words = links().map(chain => [chain.layers.length]);\n'
                'words.forEach((numbers, position) => {\n'
                '  numbers.map(number => { const bad: boolean = number; });\n'
                '  const badPosition: boolean = position;\n'
                '});\n'
                'const explicit = links().map((chain): readonly Link[] => chain.layers);\n'
                'explicit.forEach(layer => layer.map(item => { const bad: number = item.linkedAt; }));\n'
                'const asynchronous = links().map(async chain => chain.layers);\n'
                'asynchronous.forEach(layer => { const task: Promise<readonly Link[]> = layer; });\n'
                'const shadow = links().map(chain => chain.layers);\n'
                'shadow.forEach(layer => {\n'
                '  const inner = (layer: { map(cb: (n: number) => void): void }) =>\n'
                '    layer.map(n => { const bad: boolean = n; });\n'
                '});\n'
                'links().map(() => [1, 2]).forEach(list => list.map(value => { const bad: boolean = value; }));\n'
                'links().map(chain => [chain.layers[0]!]).forEach(list => list.map(value => { const bad: number = value.linkedAt; }));\n'
                '\n'
                'declare function layers(chain: Chain): readonly Link[];\n'
                'links().map(layers).forEach(group => group.map(link => { const bad: number = link.linkedAt; }));\n'
                'single.forEach(group => { group.length = 0; });\n'
                'links().map(chain => [...chain.layers]).forEach(group => { group.length = 0; });\n'
                'import { cells } from "./rows";\n'
                '[1, 2].map(cells).forEach(group => group.map(cell => { const bad: boolean = cell.label; }));\n'
            ),
        },
    ),
    "conditional_schema_property_extraction": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["source.ts"]}',
            "schema.d.ts": (
                'export interface Schema<T> { readonly Type: T }\n'
                'export type Output<S> = S extends { readonly "Type": infer A } ? A : never;\n'
                'export declare const Text: Schema<string>;\n'
                'export declare function list<S extends Schema<unknown>>(element: S): Schema<ReadonlyArray<Output<S>>>;\n'
                'export declare function fields<F extends Record<string, Schema<unknown>>>(fields: F): Schema<{ readonly [K in keyof F]: Output<F[K]> }>;\n'
                'interface Empty extends Schema<null> {}\n'
                'type Values<M extends readonly Schema<unknown>[]> = { [K in keyof M]: M[K]["Type"] }[number];\n'
                'interface Nullable<S extends Schema<unknown>> extends Schema<Values<readonly [Empty, S]>> {}\n'
                'export declare function nullable<S extends Schema<unknown>>(schema: S): Nullable<S>;\n'
                'export declare const MaybeField: { readonly Type?: string };\n'
                'export declare const Variant: { Type: number } | { other: string };\n'
            ),
            "contracts.ts": (
                'import { fields, list, Text } from "./schema";\n'
                'export const Person = fields({ name: Text });\n'
                'export const Review = fields({ reviewers: list(Person) });\n'
                'export type Review = typeof Review.Type;\n'
                'import { nullable } from "./schema";\n'
                'export const MaybeReview = fields({ reviewers: nullable(list(Person)) });\n'
            ),
            "source.ts": (
                'import { type Output } from "./schema";\n'
                'import { Review } from "./contracts";\n'
                'export function users(input: Review) {\n'
                '  return input.reviewers.map(row => { const bad: boolean = row.name; return row.name });\n'
                '}\n'
                'export function request(input: Output<typeof Review>) {\n'
                '  return input.reviewers.flatMap(row => { const bad: number = row.name; return [row.name] });\n'
                '}\n'
                'import * as Models from "./contracts";\n'
                'import * as S from "./schema";\n'
                'type Payload<X> = S.Output<X>;\n'
                'export function viaNamespace(input: S.Output<typeof Models.Review>) {\n'
                '  return input.reviewers.map(row => { const wrong: boolean = row.name; return row.name });\n'
                '}\n'
                'export function viaAlias(input: Payload<typeof Models.Person>) {\n'
                '  const wrong: number = input.name;\n'
                '}\n'
                'export function scalar(input: S.Output<typeof S.Text>) {\n'
                '  const wrong: boolean = input;\n'
                '}\n'
                'export function shadow(Review: { Type: number }, input: S.Output<typeof Review>) {\n'
                '  const correct: number = input;\n'
                '}\n'
                'export function maybe(input: S.Output<typeof Models.MaybeReview>) {\n'
                '  return (input.reviewers ?? []).map(row => { const wrong: number = row.name; return row.name });\n'
                '}\n'
                'type Other<X> = X extends { readonly Other: infer A } ? A : number;\n'
                'export function unrelated(input: Other<typeof Review>) {\n'
                '  const correct: number = input;\n'
                '}\n'
                'export function missing(input: S.Output<typeof S.MaybeField>) {\n'
                '  const fine: boolean = input;\n'
                '}\n'
                'export function variant(input: S.Output<typeof S.Variant>) {\n'
                '  const wrong: string = input;\n'
                '}\n'
            ),
        },
    ),
    "schema_constructor_type_queries": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'interface Schema<T> { readonly Type: T; }\n'
                'interface Label extends Schema<string> {}\n'
                'export declare const label: Label;\n'
                'export declare function box<T>(value: T): Schema<T>;\n'
                'interface ListResult<S extends Schema<unknown>> { readonly Type: ReadonlyArray<S["Type"]>; }\n'
                'interface ListConstructor { <S extends Schema<unknown>>(item: S): ListResult<S>; }\n'
                'declare const List: ListConstructor;\n'
                'export { List };\n'
                'type Fields = Record<string, Schema<unknown>>;\n'
                'declare namespace Shape {\n'
                '    type Project<F extends Fields, P extends "Type"> = { readonly [K in keyof F]: F[K][P] };\n'
                '}\n'
                'export declare function struct<F extends Fields>(fields: F): Schema<Shape.Project<F, "Type">>;\n'
            ),
            "index.ts": 'export * as Schema from "./schema";\n',
            "model.ts": (
                'import { Schema } from "./index";\n'
                'import type { label } from "./schema";\n'
                'export type Label = typeof label.Type;\n'
                'const counts = Schema.List(Schema.box(1));\n'
                'export type Counts = typeof counts.Type;\n'
                'const schema = Schema.struct({ label: Schema.label, counts });\n'
                'export type Model = typeof schema.Type;\n'
            ),
            "main.ts": (
                'import type { Counts, Label, Model } from "./model";\n'
                'export function render(model: Model, counts: Counts, label: Label) {\n'
                '    const wrongStandaloneLabel: number = label;\n'
                '    const wrongLabel: number = model.label;\n'
                '    model.counts.map(count => { const wrongCount: string = count; });\n'
                '    counts.map(count => { const wrongCount: string = count; });\n'
                '}\n'
            ),
        },
    ),
    "schema_conditional_field_modifiers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "types.d.ts": 'export type Normalize<T> = { [K in keyof T]: T[K] } & {};\n',
            "schema.d.ts": (
                'import type { Normalize } from "./types";\n'
                'interface Schema<T, Presence extends string = "required", Access extends string = "readonly"> {\n'
                '    readonly Type: T; readonly presence: Presence; readonly access: Access;\n'
                '}\n'
                'export declare const text: Schema<string>;\n'
                'export declare const count: Schema<number>;\n'
                'interface Input { readonly Type: unknown; readonly presence: string; readonly access: string; }\n'
                'export declare function optional<S extends Input>(schema: S): Schema<S["Type"], "optional", S["access"]>;\n'
                'export declare function mutable<S extends Input>(schema: S): Schema<S["Type"], S["presence"], "mutable">;\n'
                'export declare function list<S extends Input>(schema: S): Schema<ReadonlyArray<S["Type"]>>;\n'
                'type Fields = Record<string, Input>;\n'
                'type OptionalKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly presence: "optional" } ? K : never }[keyof F];\n'
                'type MutableKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly access: "mutable" } ? K : never }[keyof F];\n'
                'type SideKeys<F extends Fields, S extends "read" | "write"> = S extends "write" ? never : OptionalKeys<F>;\n'
                'type SetOptional<A, K extends keyof A> = Omit<A, K> & Partial<Pick<A, K>>;\n'
                'type Writable<A> = { -readonly [K in keyof A]: A[K] };\n'
                'type SetMutable<A, K extends keyof A> = Omit<A, K> & Writable<Pick<A, K>>;\n'
                'type Base<F extends Fields> = { readonly [K in keyof F]: F[K]["Type"] };\n'
                'type View<F extends Fields, O extends keyof F = SideKeys<F, "read">, M extends keyof F = MutableKeys<F>> =\n'
                '    [O | M] extends [never] ? Normalize<Base<F>> :\n'
                '    [M] extends [never] ? Normalize<SetOptional<Base<F>, O>> :\n'
                '    [O] extends [never] ? Normalize<SetMutable<Base<F>, M>> :\n'
                '    Normalize<SetMutable<SetOptional<Base<F>, O>, Extract<keyof SetOptional<Base<F>, O>, M>>>;\n'
                'export declare function record<const F extends Fields>(fields: F): Schema<View<F>>;\n'
            ),
            "model.ts": (
                'import { count, list, mutable, optional, record, text } from "./schema";\n'
                'const schema = record({ label: text, detail: optional(text), total: mutable(count), rows: list(record({ id: count })) });\n'
                'export type Model = typeof schema.Type;\n'
            ),
            "api.ts": (
                'import type { Model } from "./model";\n'
                'export interface Box<A> { readonly value: A }\n'
                'export declare function wrap<A>(value: A): Box<A>;\n'
                'export declare function use<T extends Model>(data: {seed: T}, handlers: {decode: (input: Model) => Box<T>}): void;\n'
            ),
            "main.ts": (
                'import type { Model } from "./model";\n'
                'export function render(model: Model) {\n'
                '    const wrongLabel: number = model.label;\n'
                '    const missingDetail: string = model.detail;\n'
                '    const wrongTotal: string = model.total;\n'
                '    model.rows.map(row => { const wrongId: string = row.id; });\n'
                '}\n'
                'import { use, wrap } from "./api";\n'
                'const seed = {label: "ok", total: 1, rows: []};\n'
                'use({seed}, {decode: wrap});\n'
            ),
        },
    ),
    "projected_generic_array_alias": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "codec.d.ts":
                'type Presence = "required" | "optional";\n'
                'export interface Schema<T, P extends Presence = Presence> { readonly Type: T; readonly presence: P; }\n'
                'export interface Codec<T, E = T> extends Schema<T> { readonly Encoded: E; }\n'
                'type Fields = Record<string, Schema<unknown>>;\n'
                'type Decoded<F extends Fields> = { readonly [K in keyof F]: F[K]["Type"] };\n'
                'type Optional<F extends Fields> = { [K in keyof F]: F[K] extends { readonly presence: "optional" } ? K : never }[keyof F];\n'
                'type SetOptional<T, K extends keyof T> = Omit<T, K> & Partial<Pick<T, K>>;\n'
                'type View<F extends Fields> = [Optional<F>] extends [never] ? Decoded<F> : SetOptional<Decoded<F>, Optional<F>>;\n'
                'export declare function struct<const F extends Fields>(fields: F): Codec<View<F>>;\n'
                'export declare const text: Codec<string>;\n',
            "compat.ts":
                'import type { Codec, Schema } from "./codec";\n'
                'type Filtered<S extends Schema<unknown>> = Codec<ReadonlyArray<S["Type"]>>;\n'
                'export const list = <S extends Schema<unknown>>(item: S) => ({} as unknown as Filtered<S>);\n',
            "model.ts":
                'import { struct, text } from "./codec";\n'
                'import { list } from "./compat";\n'
                'const rows = list(struct({ label: text }));\n'
                'const model = struct({ rows });\n'
                'export type Rows = typeof rows.Type;\n'
                'export type Model = typeof model.Type;\n',
            "main.ts":
                'import type { Model, Rows } from "./model";\n'
                'interface Account { readonly data: Model; readonly rows: Rows }\n'
                'export function check(account: Account, rows: Rows) {\n'
                '    account.data.rows.find(row => { const wrong: number = row.label; return row.label === "x"; });\n'
                '    account.rows.map(row => { const wrong: number = row.label; });\n'
                '    rows.map(row => { const wrong: number = row.label; });\n'
                '}\n'
                'export function selected(input: { nested: Pick<Model, "rows"> }) {\n'
                '    input.nested.rows.map(row => { const wrong: number = row.label; });\n'
                '}\n'
                'export function omitted(input: { nested: Omit<Model, "rows"> & { rows: any } }) {\n'
                '    input.nested.rows.map(row => { const ok: number = row; });\n'
                '}\n',
        },
    ),
    "factory_result_through_delegated_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "jobs.d.ts": """export interface Job<T> {
    [Symbol.iterator](): Generator<never, T>;
    pipe<A, B>(this: A, f: (a: A) => B): B;
}
interface Key<T> extends Job<T> {
    new (_: never): object;
    accept(value: T): T;
    erase(value: T): any;
}
export declare const key: <Self, T>() => (name: string) => Key<T>;
export declare function build<T>(body: () => Generator<never, T>): Job<T>;
export declare const bind: {
    <A, B>(fn: (a: A) => Job<B>): (job: Job<A>) => Job<B>;
    <A, B>(job: Job<A>, fn: (a: A) => Job<B>): Job<B>;
};
export declare const configure: <A>(job: Job<A>, name: string) => Job<A>;
export declare const seed: Job<string>;
""",
            "catalog.ts": """import { build, key, type Job } from "./jobs";
interface Catalog { list(): Job<{ rows: readonly { title: string }[] }> }
declare const catalog: Catalog;
export class Store extends key<Store, Catalog>()("catalog") {}
export const ready = build(function* () { return Store.accept(catalog); });
export const unchecked = build(function* () { return Store.erase(catalog); });
""",
            "main.ts": """import { bind, configure, seed, type Job } from "./jobs";
import { ready, unchecked } from "./catalog";
function open(name: string) {
    return bind(seed, () => configure(ready, name));
}
function* use() {
    const direct = yield* ready;
    (yield* direct.list()).rows.map(row => { const bad: number = row.title; });
    const configured = yield* configure(ready, "test");
    (yield* configured.list()).rows.map(row => { const bad: number = row.title; });
    const service = yield* open("test");
    const page = yield* service.list();
    page.rows.map(row => { const bad: number = row.title; });
    const piped = yield* seed.pipe(bind(() => ready));
    (yield* piped.list()).rows.map(row => { const bad: number = row.title; });
    const label = yield* bind(seed, (): Job<string> => seed);
    const bad: number = label;
    const loose = yield* bind(seed, () => unchecked);
    loose.rows.map(row => row);
}
""",
        },
    ),
    **{
        f"source_encoding_{encoding}": (
            ["-p", "tsconfig.json"], "dist",
            {"tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},"files":["main.ts"]}',
             "main.ts": bom + 'export const 𐐀: string = "é";\nconst bad: number = 𐐀;\n'.encode(encoding)},
        ) for encoding, bom in (("utf-16-le", bytes.fromhex("fffe")), ("utf-16-be", bytes.fromhex("feff")),
                                ("utf-8", bytes.fromhex("efbbbf")))
    },
    **{
        f"explicit_files_strict_{strict}": (
            ["--strict", strict, "--noEmit", "--target", "ES2022", "global.d.ts", "main.ts"], "dist",
            {"global.d.ts": "declare const label: string;\n",
             "main.ts": "function use(value) { return value; }\nconst text: string = null;\nconst str: number = label;\n"},
        ) for strict in ("true", "false")
    },
    "global_qualified_types_and_readonly_suffixes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": """\
{"compilerOptions":{"strict":true,"lib":["ES2022","DOM"]},"files":["global.d.ts","use.ts"]}
""",
            "global.d.ts": """\
interface Domain { id: string }
type GlobalScalar = string;
declare namespace Outer { namespace Inner { type Value = number } }
""",
            "use.ts": """\
export {};
type A = globalThis.KeyboardEvent;
type B = globalThis.Domain;
type C = globalThis.Missing;
type D = globalThis.Outer.Inner.Value;
type E = globalThis.Outer.Nope;
const a: globalThis.GlobalScalar = 4;
const b: globalThis.Outer.Inner.Value = "x";
type P = readonly [boolean, number][];
type Q = readonly [string, number][0];
type R = readonly [string, number][][0];
type S = readonly [string, number][0][];
type T = globalThis.String;
type U = globalThis.setTimeout;
""",
        },
    ),
    "published_collection_lookup_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "provider.d.ts": """\
export interface Row { readonly label: string }
export interface Projection { readonly rows: readonly Row[] }
export interface Run {
    readonly projections: ReadonlyMap<string, Projection>;
    readonly lists: Map<string, readonly Row[]>;
    readonly zero: WeakMap<object, number>;
}
export declare function loadRun(): Run;
export declare const run: Run;
export interface Job<T> { [Symbol.iterator](): Generator<never, T, unknown> }
export interface Result<T, E> {
    [Symbol.iterator](): Generator<E, T, unknown>;
    pipe<S, A>(this: S, first: (self: S) => A): A;
    pipe<S, A, B>(this: S, first: (self: S) => A, second: (a: A) => B): B;
}
export declare function getResult<E>(error: E): Result<Run, E>;
export declare function getGenericResult<T>(value: T): Result<T, never>;
export declare const preserve: () => <T, E>(value: Result<T, E>) => Result<T, E>;
export declare function generate<A>(body: () => Generator<never, A, unknown>): Job<A>;
""",
            "wrapper.ts": """\
import { preserve, type Result } from "./provider";
export function prepare<T, E>(value: Result<T, E>, options = {}) {
    return value.pipe(preserve(), preserve());
}
""",
            "shadow.d.ts": """\
interface ReadonlyMap<K, V> { get(key: number): V }
export interface Run { readonly projections: ReadonlyMap<string, number> }
export declare const shadow: Run;
""",
            "main.ts": """\
import { generate, getGenericResult, getResult, loadRun, run, type Run } from "./provider";
import { prepare } from "./wrapper";
import { shadow } from "./shadow";
function parameter(r: Run) {
    r.projections.get("x")?.rows.map(row => { const wrong: number = row.label; });
}
const named = run.projections.get("x");
named?.rows.map(row => { const wrong: number = row.label; });
loadRun().projections.get("x")?.rows.map(row => { const wrong: number = row.label; });
run.lists.get("x")?.map(row => { const wrong: number = row.label; });
run.projections.get(1);
run.projections.get("x").rows;
const invalid: string = run.zero.get({})!;
const number: number = shadow.projections.get(1);
function* throughGenerator() {
    const generated = yield* generate(function* () { return loadRun(); });
    generated.projections.get("x")?.rows.map(row => { const wrong: number = row.label; });
    const fixed = yield* getResult("message");
    fixed.projections.get("x")?.rows.map(row => { const wrong: number = row.label; });
    const prepared = yield* getResult("message").pipe(prepare);
    prepared.projections.get("x")?.rows.map(row => { const wrong: number = row.label; });
    const generic = yield* getGenericResult({ rows: [1, 2] });
    generic.rows.map(row => { const correct: number = row; });
}
""",
        },
    ),
    "generic_factory_inferred_return_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Row { readonly title: string }
export interface Model { readonly rows: readonly Row[] }
export declare function read(): Model;
export declare function maybeRead(): Model | null;
export declare function list(): readonly Row[];
export declare function label(row: Row): { label: string };
export declare function memo<T>(factory: () => T, dependencies: readonly unknown[]): T;
""",
            "main.ts": """\
import { label, list, maybeRead, memo as remember, read, type Model } from "./api";
const direct = remember(() => read(), []);
direct.rows.map(row => { const wrong: number = row.title; });
const nullable = remember(() => maybeRead(), []);
if (nullable) nullable.rows.find(row => { const wrong: number = row.title; return false; });
const rows = remember(() => list(), []);
rows.map(row => { const wrong: number = row.title; });
const filtered = remember(() => list().filter(row => !!row.title), []);
filtered.map(row => { const wrong: number = row.title; });
const labels = remember(() => list().map(label), []);
labels.map(row => { const wrong: number = row.label; });
const onDemand = remember(() => { const loaded = read(); return loaded; }, []);
onDemand.rows.map(row => { const wrong: number = row.title; });
declare function discard(factory: () => Model): any;
discard(() => read()).rows.map(row => row);
""",
        },
    ),
    "memo_with_local_mapper_and_nullish_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Row { name: string }
export interface Card { title: string; rows: readonly Row[] }
export declare function list(): readonly Card[];
export declare function memo<T>(factory: () => T, deps: readonly unknown[]): T;
""",
            "main.ts": """\
import { list, memo, type Card } from "./api";
declare const flag: boolean;
function format(card: Card): { label: string; rows: Card["rows"] } {
    return {label: card.title, rows: card.rows};
}
function plain(card: Card) {
    return {label: card.title, rows: card.rows};
}
const named = memo(() => list().map(format), []);
named.map(card => { const wrong: number = card.label; });
const inferred = memo(() => list().map(plain), []);
inferred.map(card => { const wrong: number = card.label; });
const choice = memo(() => flag ? null : (list().find(card => card.title === "x") ?? null), []);
choice?.rows.map(row => { const wrong: number = row.name; });
function shadowed(format: (card: Card) => { label: number }) {
    const cards = memo(() => list().map(format), []);
    cards.map(card => { const correct: number = card.label; });
}
""",
        },
    ),
    "class_iterator_generator_return_shape": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Row { readonly title: string }
export interface Projection { readonly rows: readonly Row[] }
export declare function read(): Projection;
export interface Job<T> { [Symbol.iterator](): Generator<never, T, unknown> }
export declare function generate<T>(body: () => Generator<never, T, unknown>): Job<T>;
export declare class ProjectionError extends Error { [Symbol.iterator](): Generator<never, never, unknown> }
export declare class Reader {
    static [Symbol.iterator](): Generator<never, number, unknown>;
    [Symbol.iterator](): Generator<never, Projection, unknown>;
}
""",
            "main.ts": """\
import { generate, ProjectionError, Reader, read, type Projection } from "./api";
function* scenario(ready: boolean) {
    const staticResult: string = yield* Reader;
    const fromReader = yield* new Reader();
    fromReader.rows.map(row => { const bad: number = row.title; });
    const constructed = () => generate(function* () {
        let projection: Projection;
        if (ready) projection = read();
        else return yield* new ProjectionError();
        return projection;
    });
    const fromConstructed = yield* constructed();
    fromConstructed.rows.map(row => { const bad: number = row.title; });
}
""",
        },
    ),
    "overloaded_factory_instance_iterator_return": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "iterator.d.ts": """\
import type { Result } from "./carrier";
type Success<T> = T extends Result<infer A> ? A : never;
export interface Step<T> { next(): IteratorResult<T, Success<T>> }
""",
            "carrier.d.ts": """\
import type { Step } from "./iterator";
import type { FailureTag } from "./factory";
export interface Result<T> { readonly result: T }
export interface Failure {
    readonly tag: FailureTag;
    [Symbol.iterator](): Step<Result<never>>;
}
export interface Projection { rows: readonly { title: string }[] }
export interface Job<T> { [Symbol.iterator](): Generator<Result<never>, T, unknown> }
export declare function read(): Projection;
export declare function generate<T>(body: () => Generator<Result<never>, T, unknown>): Job<T>;
""",
            "factory.d.ts": """\
import type { Failure } from "./carrier";
export type FailureTag = "ProjectionError";
interface ErrorClass<I> { new(message: string): I }
interface MissingSelf { explanation: string }
export declare const fail: <Self = never>() => {
    (tag: string, fields: { message: string }): [Self] extends [never] ? MissingSelf : ErrorClass<Failure & { message: string }>;
    (tag: string, code: number): [Self] extends [never] ? MissingSelf : ErrorClass<Failure & { code: number }>;
};
""",
            "main.ts": """\
import { fail } from "./factory";
import { generate, read, type Projection } from "./carrier";
export class ProjectionError extends fail<ProjectionError>()("ProjectionError", { message: "" }) {}
function* use(ready: boolean) {
    const job = () => generate(function* () {
        let result: Projection;
        if (ready) result = read();
        else return yield* new ProjectionError("");
        return result;
    });
    (yield* job()).rows.map(item => { const wrong: number = item.title; });
    let current = yield* job();
    current.rows.map(item => { const wrong: number = item.title; });
    current = yield* job();
}
""",
        },
    ),
    "imported_generic_callback_factory_method": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Row { title: string }
export declare function list(): Row[];
export interface Drivers { make: <T>(factory: () => T) => T }
export declare const drivers: Drivers;
""",
            "main.ts": """\
import { drivers, list } from "./api";
const built = drivers.make(() => list());
built.map(row => { const bad: number = row.title; });
const boxed = drivers.make(() => ({ rows: list() }));
boxed.rows.map(row => { const bad: number = row.title; });
""",
        },
    ),
    "generic_decoder_delegated_indexed_return": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "decode.d.ts": """\
export interface Decoder<T> { readonly Output: T }
export interface Job<T> { [Symbol.iterator](): Generator<never, T, unknown> }
export declare function prepare<S extends Decoder<unknown>>(schema: S): (input: unknown) => Job<S["Output"]>;
export declare function array<S extends Decoder<unknown>>(schema: S): Decoder<ReadonlyArray<S["Output"]>>;
export declare function record<F extends Record<string, Decoder<unknown>>>(fields: F): Decoder<{ [K in keyof F]: F[K]["Output"] }>;
export declare const text: Decoder<string>;
""",
            "model.ts": """\
import { array, prepare, record, text } from "./decode";
export const model = record({ rows: array(record({ name: text })) });
export const read = prepare(model);
""",
            "main.ts": """\
import { prepare } from "./decode";
import { model, read } from "./model";
const local = prepare(model);
function* use() {
    const a = yield* read({});
    a.rows.map(row => { const wrong: number = row.name; });
    const b = yield* local({});
    b.rows.map(({name}) => { const wrong: number = name; });
    const inner = prepare(model);
    const c = yield* inner({});
    c.rows.map(row => { const wrong: number = row.name; });
}
""",
        },
    ),
    "typed_iterator_payload": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.ts": """\
export interface Row { path: string }
export interface Result { candidates: readonly Row[] }
export interface Task<Y, A> {
    [Symbol.iterator](): Generator<Y, A, unknown>;
    pipe<B>(stage: (self: this) => B): B;
}
export type Wrapped<R, Y> = Task<Y, R>;
export interface Scanner { readonly scan: Task<number, Result> }
export declare const foreign: Task<number, Result>;
export declare const scanner: Task<null, Scanner>;
export declare function gen<Y, A>(f: () => Generator<Y, A, unknown>): Task<Y, A>;
export declare const provide: {
    (name: string): <Y, A>(input: Task<Y, A>) => Task<Y, A>;
    (count: number, local?: boolean): <Y, A>(input: Task<Y, A>) => Task<Y, A>;
};
export declare const mixed: {
    (name: string): <Y, A>(input: Task<Y, A>) => Task<Y, A>;
    (count: number): <Y, A>(input: Task<Y, A>) => Task<Y, any>;
};
""",
            "main.ts": """\
import {foreign, scanner, gen, provide, mixed, type Task, type Result, type Wrapped} from "./api";
declare const local: Task<number, Result>;
declare const wrapped: Wrapped<Result, boolean>;
declare const unchecked: Task<number, any>;
const read = () => gen(function* () { return yield* local; });
const scan = () => gen(function* () { const api = yield* scanner; return yield* api.scan; });
export function* check(input: Task<number, Result>) {
    (yield* local).candidates.map(row => { const bad: number = row.path; });
    (yield* input).candidates.map(row => { const bad: number = row.path; });
    (yield* foreign).candidates.map(row => { const bad: number = row.path; });
    (yield* wrapped).candidates.map(row => { const bad: number = row.path; });
    const api = yield* scanner;
    (yield* api["scan"]).candidates.map(row => { const bad: number = row.path; });
    (yield* read()).candidates.map(row => { const bad: number = row.path; });
    (yield* scan()).candidates.map(row => { const bad: number = row.path; });
    const saved = yield* scan().pipe(provide("db"));
    saved.candidates.map(row => { const bad: number = row.path; });
    (yield* scan().pipe(mixed(2))).candidates.map(row => row.path);
    (yield* unchecked).candidates.map(row => row.path);
}
""",
        },
    ),
    "overloaded_callable_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "api.ts": """\
export interface Job<A> { readonly value: A; readonly tag: "job" }
export interface Stream<A> { readonly value: A; readonly tag: "stream" }
export interface Context { readonly label: string; read(key: string): number }
export interface Runtime<R> {
    readonly atom: {
        <A>(create: (ctx: Context) => Job<A>): Job<A>;
        <A>(job: Job<A>): Job<A>;
        <A>(create: (ctx: Context) => Stream<A>): Stream<A>;
        <A>(stream: Stream<A>): Stream<A>;
    };
}

export interface Ambiguous {
    readonly run: {
        (cb: (x: string) => void): void;
        (cb: (x: number) => void): void;
    };
}
export interface Named { (f: (k: string) => void): void; (n: number): void; readonly id: number }
export type Alias = { (f: (k: string) => void): void; (n: number): void };
export interface Base<T> { (run: (value: T) => void): number }
export interface More extends Base<string> { (n: number): void }
export interface Api {
    a: Named;
    b: Alias;
    c: { readonly tag: string; (f: (k: string) => void): void; (n: number): void; new(): object };
    d: More;
    e: Base<string>;
    f: { (kind: "str", f: (x: string) => void): void; (kind: "num", f: (x: number) => void): void };
}
export interface Source<T, K> { <A>(fn: (x: T, key: K, value: A) => A, value: A): A }
export interface Shadow<T> { <T>(value: T, f: (x: T) => void): void }
export interface Config {
  mixed: Source<{name: string}, number>;
  hide: Shadow<number>;
  choose: { (k: string, f: (x: string) => void): void; (k: "n", f: (x: number) => void): void };
}
export function local(runtime: Runtime<boolean>, api: Api) {
    runtime.atom(ctx => { const bad: number = ctx.label; return {tag: "job" as const, value: 2}; });
    api.e(k => { const bad: boolean = k; });
    api.f("num", k => { const bad: boolean = k; });
}
""",
            "main.ts": """\
import * as API from "./api";
declare const job: API.Job<number>;
declare const src: API.Stream<string>;
export function make(runtime: API.Runtime<string>, loose: any) {
    runtime.atom(ctx => { const bad: boolean = ctx.label; return job; });
    runtime.atom(ctx => { const bad: string = ctx.read("path"); return src; });
    runtime.atom(job);
    loose.atom(ctx => ctx);
}
declare const amb: API.Ambiguous;
amb.run(x => { const first: number = x; });
amb.run((x: number) => { const bad: boolean = x; });
declare const api: API.Api;
api.a(k => { const bad: boolean = k; });
api.b(k => { const bad: boolean = k; });
api.c(k => { const bad: boolean = k; });
api.d(k => { const bad: boolean = k; });
api.e(k => { const bad: boolean = k; });
api.f("str", k => { const bad: boolean = k; });
api.f("num", k => { const bad: boolean = k; });
declare const config: API.Config;
config.mixed((x, key, value) => { const a: number = x.name; const b: string = key; return value; }, true);
config.hide("text", x => { const b: number = x; });
config.choose("n", x => { const b: boolean = x; });
config.choose("q", x => { const b: number = x; });
declare const broad: string;
const specific = "n";
config.choose(broad, x => { const b: boolean = x; });
config.choose(specific, x => { const b: boolean = x; });
""",
        },
    ),
    "indexed_generic_member_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["use.ts"]}',
            "contracts.ts": """\
export interface Tasks<K, V> {
    queue: (key: K, value: V, attempt: number) => void;
    optional?: (value: V) => void;
    each: (values: readonly V[]) => void;
}
export interface Swap<A, B> extends Tasks<B, A> {}
export type Wrapped<X> = { child: Tasks<string, X> };
export interface Over<T> { work(x: T): void; work(x: number): void; }
export interface With<T> { readonly f: (x: T, maybe?: T) => void; readonly rest: (...xs: T[]) => void; }
export interface Defaults<K, T = {n: number}> { cb: (key: K, row: T) => void }
export interface Chain<K, A = K, B = A> { send(key: B): void; each(rows: readonly B[]): void }
""",
            "use.ts": """\
import type {Tasks as Jobs, Swap, Wrapped, Over, With, Defaults, Chain} from "./contracts";
type Row = {id: number};
const send: Jobs<string, Row>["queue"] = (key, value, attempt) => {
    const badKey: number = key;
    const badId: string = value.id;
    const badAttempt: string = attempt;
};
const swap: Swap<Row, string>["queue"] = (key, value) => {
    const badKey: number = key;
    const badId: string = value.id;
};
const nested: Wrapped<Row>["child"]["queue"] = (key, value) => {
    const badKey: number = key;
    const badId: string = value.id;
};
const optional: Jobs<string, Row>["optional"] = value => { const bad: string = value.id; };
const each: Jobs<string, Row>["each"] = values => values.forEach(value => { const bad: string = value.id; });

interface LocalJobs<K, V> {
    queue: (key: K, value: V) => void;
    drain: (key: K) => void;
    each: (values: readonly V[]) => void;
}
function make<K, V>(): LocalJobs<K, V> {
    const queue: LocalJobs<K, V>["queue"] = (key, value) => {};
    const drain: LocalJobs<K, V>["drain"] = key => {};
    const each: LocalJobs<K, V>["each"] = values => values.forEach(value => {});
    return {queue, drain, each};
}
const localEach: LocalJobs<string, Row>["each"] = values => values.map(value => { const bad: string = value.id; });
const local: LocalJobs<string, Row>["queue"] = (key, value) => {
    const bad: number = key;
    const badId: string = value.id;
};
const destructure: Jobs<string, Row>["optional"] = ({id}) => { const bad: string = id; };
const over: Over<string>["work"] = x => {
    const bad: boolean = x;
    if (typeof x === "string") { const wrong: number = x; }
};
const f: With<string>["f"] = (x, maybe) => { const bad: number = x; const bad2: boolean = maybe; };
const rest: With<string>["rest"] = (...items) => items.map(x => { const bad: number = x; });
const def: Defaults<string>["cb"] = (key, row) => { const bad: string = row.n; };
const viaChain: Chain<string>["send"] = key => { const bad: number = key; };
const override: Chain<string, {n: number}>["each"] = rows => rows.map(row => { const bad: string = row.n; });
""",
        },
    ),
    "contextual_generic_result_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["use.ts"]}',
            "api.ts": """\
export interface Filter<T> { run(input: T): boolean }
interface Group<T> { filters: readonly Filter<T>[] }
export type Check<T> = Filter<T> | Group<T>;
export declare function rule<T>(test: (input: T) => boolean): Filter<T>;
export declare const withInfo: <T>(test: (input: T, index: number) => boolean) => Filter<T>;
export interface Shape<T> {
    readonly output: T;
    check(...checks: readonly [Check<this["output"]>, ...Array<Check<this["output"]>>]): this;
}
""",
            "use.ts": """\
import {rule, withInfo, type Check, type Filter, type Shape} from "./api";
type Row = {id: string};
declare const collection: Shape<ReadonlyArray<Row>>;
declare function consume(check: Check<ReadonlyArray<Row>>): void;
declare function local<T>(test: (input: T) => boolean): Filter<T>;
collection.check(rule(rows => rows.every(row => row.id.length > 0)), withInfo((rows, index) => {
    const badIndex: string = index;
    return rows.every(row => { const bad: number = row.id; return true; });
}));
consume(local(rows => rows.every(row => { const bad: number = row.id; return true; })));
const selected: Filter<readonly Row[]> = rule(rows => rows.every(row => { const bad: number = row.id; return true; }));
function other(collection: {check(x: any): void}, rule: any) {
    collection.check(rule(rows => rows.map(row => row.id)));
}
declare function localInfo<T>(check: (input: T, index: number) => boolean): Filter<T>;
consume(localInfo((rows, index) => {
    const badIndex: string = index;
    return rows.every(row => { const bad: number = row.id; return true; });
}));
declare const loose: Shape<any>;
loose.check(rule(rows => rows.map(row => row.id)));
function differentReceiver(collection: {check(x: Filter<string>): void}) {
    collection.check(rule(row => { const bad: number = row; return true; }));
}
""",
        },
    ),
    "inferred_factory_result_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["use.ts"]}',
            "fields.d.ts": """\
export interface Field<T> { readonly value: T }
export interface Label extends Field<string> { trimmed(limit: number): this["rebuilt"]; readonly rebuilt: Label }
export declare const label: Label;
export declare function fields<F extends Record<string, Field<any>>>(specs: F): Field<{[K in keyof F]: F[K]["value"]}>;
""",
            "model.ts": """\
import {label, fields, type Field} from "./fields";
export const bounded = (limit: number) => label.trimmed(limit);
export function named(limit: number) { return label.trimmed(limit); }
export const forwarded = () => bounded(5);
export const viaDeclaration = () => named(7);
const erased: () => Field<any> = () => label.trimmed(1);
const shadowed = (label: any) => label.trimmed(1);
declare const arbitrary: any;
const bundle = fields({a: bounded(1), b: named(2), c: forwarded(), d: erased(), e: shadowed(arbitrary)});
export type Bundle = typeof bundle.value;
""",
            "use.ts": """\
import {bounded, named, forwarded, viaDeclaration, type Bundle} from "./model";
import {fields} from "./fields";
declare const bundle: Bundle;
const wrongArrow: number = bundle.a;
const wrongFunction: boolean = bundle.b;
const wrongForwarded: number = bundle.c;
const erased: number = bundle.d;
const shadowed: boolean = bundle.e;
const external = fields({one: bounded(2), two: named(3), three: forwarded(), four: viaDeclaration()});
export type External = typeof external.value;
declare const remote: External;
const wrongOne: boolean = remote.one;
const wrongTwo: number = remote.two;
const wrongThree: boolean = remote.three;
const wrongFour: number = remote.four;
const intermediate = remote.one;
const wrongIntermediate: number = intermediate;
""",
        },
    ),
    "discriminated_mapped_handler_inputs": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["index.ts"]}',
            "api.d.ts": """\
export interface Task<out A, out E> {
    pipe<B>(f: (self: this) => B): B;
    pipe<B, C>(f: (self: this) => B, g: (value: B) => C): C;
    readonly output: A;
    readonly error: E;
}
export declare const resetValue: <A, E>(task: Task<A, E>) => Task<number, E>;
export declare const resetError: <A, E>(task: Task<A, E>) => Task<A, unknown>;
export declare const handle: {
    <E, H extends { [K in Extract<E, {kind: string}>["kind"]]?: (input: Extract<E, {kind: K}>) => void }
        & (unknown extends E ? {} : { [K in Exclude<keyof H, Extract<E, {kind: string}>["kind"]>]: never })>
        (handlers: H): <A>(self: Task<A, E>) => void;
    <A, E, H extends { [K in Extract<E, {kind: string}>["kind"]]?: (input: Extract<E, {kind: K}>) => void }
        & (unknown extends E ? {} : { [K in Exclude<keyof H, Extract<E, {kind: string}>["kind"]>]: never })>
        (self: Task<A, E>, handlers: H): void;
};
declare const GoneBase: new () => Error & {readonly kind: "gone"};
export declare class Gone extends GoneBase { readonly message: string }
export interface Empty { readonly kind: "empty"; size: number }
""",
            "index.ts": """\
import {handle as recover, resetValue, resetError, type Task, type Empty, type Gone} from "./api";
interface Changed { readonly kind: "changed"; delta: number }
interface Renamed { readonly kind: "renamed"; name: string }
declare const job: Task<boolean, Changed | Renamed>;
job.pipe(recover({
    changed: item => { const bad: string = item.delta; },
    renamed: item => { const bad: boolean = item.name; },
}));
recover(job, { renamed: item => { const bad: number = item.name; } });
job.pipe(resetValue, recover({ changed: item => { const bad: string = item.delta; } }));
job.pipe(resetError, recover({ changed: item => { const bad: string = item.delta; } }));
declare const remote: Task<boolean, Gone | Empty>;
recover(remote, {
    gone: err => { const bad: number = err.message; },
    empty: err => { const bad: boolean = err.size; },
});
declare const anyJob: Task<boolean, any>;
recover(anyJob, { arbitrary: err => err.value });
function unrelated(recover: any) { recover(job, { changed: e => e }); }
""",
        },
    ),
    "generic_field_mapper_callback_and_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["index.ts","consumer.ts"]}',
            "kit.d.ts": """\
export interface Field<T> { readonly value: T }
export declare const amount: Field<number>;
export declare const label: Field<string>;
type Fields = Record<string, Field<unknown>>;
type View<F extends Fields> = { readonly [K in keyof F]: F[K]["value"] };
export interface Table<F extends Fields> {
    readonly value: View<F>;
    select<U extends Fields>(f: (fields: F) => U, options?: {strict: boolean}): Table<Readonly<U>>;
    untouched<U extends Fields>(f: (fields: F) => U): Table<F>;
}
export declare function table<const F extends Fields>(fields: F): Table<F>;
""",
            "model.ts": """\
import { amount, label, table } from "./kit";
export const row = table({ id: label, ordinal: amount });
const selected = row.select(({ id: text, ordinal }) => ({ title: text, rank: ordinal }));
export type Selected = typeof selected.value;
row.select(fields => { const wrong: number = fields.id.value; return fields; });
const local = table({ n: amount });
local.select(fields => { const badLocal: boolean = fields.n.value; return fields; });
const empty = table({});
const inserted = empty.select(() => ({ id: amount })).select(({ id }) => ({ value: id }));
export type Inserted = typeof inserted.value;
""",
            "index.ts": """\
import { row, type Selected } from "./model";
import { amount, label } from "./kit";
declare const selected: Selected;
const badTitle: number = selected.title;
const badRank: boolean = selected.rank;
const changed = row.select(fields => ({ ...fields, id: amount, title: fields.id, newKey: label }), {strict: true});
export type Changed = typeof changed.value;
row.select(fields => {
    const wrong: boolean = fields.ordinal.value;
    return { title: fields.id };
});
const untouched = row.untouched(({ id }) => ({ id: amount }));
export type Untouched = typeof untouched.value;
""",
            "consumer.ts": """\
import type { Changed, Untouched } from "./index";
declare const changed: Changed;
const badId: string = changed.id;
const badTitle: number = changed.title;
const badNew: number = changed.newKey;
const unchanged: number = changed.ordinal;
declare const untouched: Untouched;
const kept: string = untouched.id;
const badKept: number = untouched.id;
import type { Inserted } from "./model";
declare const inserted: Inserted;
const fromEmpty: boolean = inserted.value;
""",
        },
    ),
    "cyclic_class_factory_iterator_pipeline": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["index.ts"]}',
            "task.d.ts": """\
import type { Key } from "./factory";
export interface Task<T> {
    pipe<B>(f: (self: this) => B): B;
    pipe<B, C>(f: (self: this) => B, g: (b: B) => C): C;
    [Symbol.iterator](): Generator<unknown, T, unknown>;
}
export declare function fromKey<T>(key: Key<T>): Task<T>;
export declare const trace: <Args extends ReadonlyArray<unknown>>(name: string, extras?: Args) => <A>(input: Task<A>, ...args: Args) => Task<A>;
export declare const identity: () => <A>(input: Task<A>) => Task<A>;
""",
            "factory.d.ts": """\
import type { Task } from "./task";
export interface Key<Shape> extends Task<Shape> {
    of(value: Shape): Shape;
}
export interface ClassKey<Shape> extends Key<Shape> {
    new (_: never): { Service: Shape };
}
export declare const Service: {
    <Self, Shape>(): (key: string) => ClassKey<Shape>;
};
""",
            "service.ts": """\
import { Service } from "./factory";
import type { Task } from "./task";
interface Row { id: string }
interface Snapshot { runs: ReadonlyArray<Row> }
interface History { read(id: string): Task<Snapshot> }
export class HistoryKey extends Service<HistoryKey, History>()("history") {}
""",
            "index.ts": """\
import { trace, identity } from "./task";
import { HistoryKey } from "./service";
function* get() {
    const history = yield* HistoryKey;
    const snapshot = yield* history.read("today");
    const wrapped = yield* history.read("later").pipe(identity(), trace("lookup"));
    wrapped.runs.map(({ id }) => { const wrong: boolean = id; return id; });
    return snapshot.runs.map(row => { const wrong: number = row.id; return row.id; });
}
""",
        },
    ),
    "delegated_class_factory_service": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts":
                'export interface Task<T> { [Symbol.iterator](): Generator<unknown, T>; }\n'
                'interface ServiceKey<T> extends Task<T> {\n'
                '    of(this: void, value: T): T;\n'
                '    use<R>(callback: (service: T) => Task<R>): Task<R>;\n'
                '    useSync<R>(callback: (service: T) => R): Task<R>;\n'
                '}\n'
                'interface Key<Self, Name extends string, T> extends ServiceKey<T> {\n'
                '    new (_: never): { name: Name };\n'
                '}\n'
                'export declare const Service: {\n'
                '    <T>(name: string): Task<T>;\n'
                '    <Self, T>(): <const Name extends string, X = unknown>(name: Name, options?: X) =>\n'
                '        Key<Self, Name, T> & ([X] extends [never] ? unknown : { options?: X });\n'
                '    <Self>(): (name: string) => Key<Self, string, { other: boolean }>;\n'
                '};\n',
            "model.ts":
                'import { Service, type Task } from "./task";\n'
                'interface Payload { entries: ReadonlyArray<{ label: string }> }\n'
                'interface Reader {\n'
                '    rows: ReadonlyArray<{ count: number }>;\n'
                '    read: (limit: number) => Task<Payload>;\n'
                '    labels: () => Task<ReadonlyArray<string>>;\n'
                '    update: (build: (value: number) => number) => void;\n'
                '}\n'
                'export class Store extends Service<Store, Reader>()("store") {}\n'
                'interface LoggerShape { log: (value: number) => void }\n'
                'export class Logger extends Service<Logger, LoggerShape>()("logger") {}\n'
                'Logger.of({ log: value => { const wrong: string = value; } });\n'
                'Store.useSync(reader => reader.rows.map(row => { const wrong: string = row.count; }));\n'
                'interface LocalKey<T> extends Task<T> { new (): object }\n'
                'declare const local: <T>() => (name: string) => LocalKey<T>;\n'
                'class Labels extends local<{ readonly values: string[] }>()("labels") {}\n'
                'export function* current() {\n'
                '    (yield* Labels).values.map(value => { const wrong: number = value; });\n'
                '}\n',
            "main.ts":
                'import { Logger, Store } from "./model";\n'
                'Logger.of({ log: value => { const wrong: boolean = value; } });\n'
                'Store.use(reader => {\n'
                '    reader.rows.map(row => { const wrong: string = row.count; });\n'
                '    return reader.labels();\n'
                '});\n'
                'export function* run() {\n'
                '    const reader = yield* Store;\n'
                '    reader.rows.map(row => { const wrong: string = row.count; });\n'
                '    reader.update(value => { const wrong: string = value; return value; });\n'
                '    const payload = yield* reader.read(1);\n'
                '    payload.entries.filter(entry => { const wrong: number = entry.label; return true; });\n'
                '    (yield* reader.labels()).map(label => { const wrong: number = label; });\n'
                '}\n',
        },
    ),
    "overloaded_table_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts"]}',
            "shape.d.ts": (
                'interface Runner<T extends any[]> {\n'
                '  (label: string, fn: (...values: T) => void, timeout?: number): void;\n'
                '  (label: string, options: object, fn: (...values: T) => void): void;\n'
                '}\n'
                'interface Tables {\n'
                '  <T extends any[] | [any]>(rows: ReadonlyArray<T>): Runner<T>;\n'
                '  <T>(rows: ReadonlyArray<T>): Runner<T[]>;\n'
                '}\n'
                'type Chain<F, P> = F & { call: F } & P;\n'
                'type Base = Chain<() => void, { table: Tables }>;\n'
                'export type API = Base & { skip: boolean };\n'
                'export interface Direct { table: Tables; unrelated: (rows: unknown[]) => any; }\n'
            ),
            "api.d.ts": (
                'import type {API} from "./shape";\n'
                'export declare const run: API;\n'
                'import type {Direct} from "./shape";\n'
                'export declare const direct: Direct;\n'
            ),
            "main.ts": (
                'import {run} from "./api";\n'
                'run.table([1, 2])("numbers", n => { const bad: string = n; });\n'
                'run.table([[1, "one"], [2, "two"]])("tuples", (n, text) => { const bad: boolean = n; const bad2: number = text; });\n'
                'run.table([{count: 1}])("records", {}, ({count}) => { const bad: string = count; });\n'
                'import { direct } from "./api";\n'
                'direct.table([1, 2])("rest", (first, second) => { const bad: string = second; });\n'
                'direct.unrelated([1, 2])("untyped", value => value);\n'
                'const names = ["one", "two"];\n'
                'const alias = names;\n'
                'direct.table(alias)("names", n => { const bad: number = n; });\n'
                'const records = [{label:"one", count:1}] as const;\n'
                'direct.table(records)("records", ({count}) => { const bad:string = count; });\n'
                'const pairs = [[1, "one"], [2, "two"]];\n'
                'direct.table(pairs)("widened", (n, s) => { const bad:string = n; const bad2:number = s; });\n'
                'const frozen = [[1, "one"], [2, "two"]] as const;\n'
                'direct.table(frozen)("readonly", row => row.map(item => String(item)));\n'
                'direct.table([[1, "one"]] as const)("inline", (n, s) => { const bad:string = n; });\n'
                'const readonlyRow = [1, "one"] as const;\n'
                'direct.table([readonlyRow])("referenced", row => row.map(item => String(item)));\n'
                'direct.table([["a", [1]], ["b", [2], true]] as const)("ragged",\n'
                '  (key, nums, flag:boolean = false) => nums.map(n => { const bad:string = n; return n; }));\n'
                'declare const typed: ReadonlyArray<{ count:number }>;\n'
                'direct.table(typed)("typed", ({count}) => { const bad:string = count; });\n'
                'declare const columns: [number, string][];\n'
                'direct.table(columns)("columns", (n, s) => { const bad:number = s; });\n'
                'declare const optional: ReadonlyArray<[string, number?]>;\n'
                'direct.table(optional)("optional", (s, n) => { const bad:number = n; });\n'
                'const values = [1, 2] as const;\n'
                'direct.table(values)("frozen scalars", n => { const bad:string = n; });\n'
                'const numericAliases = [1, 0x1, 1.0] as const;\n'
                'numericAliases.map(n => { const bad:string = n; });\n'
                'values.map(n => { if (n === 1) { const bad:string = n; } });\n'
                'values.map(n => { if (n !== 1) { const bad:string = n; } });\n'
                '([1, 2, 3] as const).map(n => { if (n !== 1) { const bad:string = n; } });\n'
                'const mutable = [1, 2];\n'
                'direct.table([["n", mutable]] as const)("mutable array", (_, nums) => nums.map(n => { const bad:string = n; }));\n'
                'const labels = [{tag:"first"}, {tag:"second"}] as const;\n'
                'direct.table(labels)("frozen records", ({tag}) => { const bad:number = tag; });\n'
            ),
        },
    ),
    "tagged_handlers_from_imported_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"types":[],"strict":true,"target":"es2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A>(this: S, stage: (self: S) => A): A;
}
export interface Job<out A, out E> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
    readonly error: E;
}
export declare const recover: {
    <E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(cases: Cases): <A>(job: Job<A, E>) => Job<A, never>;
    <A, E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(job: Job<A, E>, cases: Cases): Job<A, never>;
};
type Error = { kind: "missing", path: string } | { kind: "denied", reason: number };
export declare function load(): Job<true, Error>;
export declare const methods: { load(): Job<true, Error> };
""",
            "main.ts": """\
import { load, methods, recover } from "./api";
load().pipe(recover({ missing: e => { const wrong: number = e.path; return 0; } }));
recover(load(), { denied: e => { const wrong: string = e.reason; return 0; } });
methods.load().pipe(recover({ missing: e => { const wrong: number = e.path; return 0; } }));
""",
        },
    ),
    "tagged_handlers_from_forwarding_arrow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"types":[],"strict":true,"target":"es2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A>(this: S, stage: (self: S) => A): A;
}
export interface Job<out A, out E> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
    readonly error: E;
}
export declare const recover: {
    <E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(cases: Cases): <A>(job: Job<A, E>) => Job<A, never>;
    <A, E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(job: Job<A, E>, cases: Cases): Job<A, never>;
};
type Error = { kind: "missing", path: string } | { kind: "denied", reason: number };
export declare function load(): Job<true, Error>;
export declare const methods: { load(): Job<true, Error>; one(): Job<true, { kind: "missing", path: string }> };
""",
            "main.ts": """\
import { load, methods, recover, type Job } from "./api";
const wrapper = () => methods.load();
const one = () => methods.one();
one().pipe(recover({ missing: e => { const wrong: number = e.path; return 0; } }));
wrapper().pipe(recover({ missing: e => { const wrong: number = e.path; return 0; } }));
recover(wrapper(), { denied: e => { const wrong: string = e.reason; return 0; } });
const numberError = (): Job<true, { kind: "denied", reason: number }> => load() as Job<true, { kind: "denied", reason: number }>;
numberError().pipe(recover({ denied: e => { const wrong: string = e.reason; return 0; } }));
""",
        },
    ),
    "tagged_option_callback_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "actions.ts":
                'type Policy<W> = { mode: "skip" } | { mode: "queue" | "latest"; key: (arg: W) => string } | { mode: "retry"; key: (attempt: number) => string };\n'
                'export function setup<T>(value:T, options: {policy?:Policy<{name:string; payload:NoInfer<T>}>}): void {}\n'
                'type Ambiguous<W> = { mode:"same"; key:(arg:W)=>void } | {mode:"same"; key:(arg:number)=>void};\n'
                'export declare function ambiguous(options:Ambiguous<string>):void;\n'
                'const local: Policy<{name:string}> = {mode:"queue", key: arg=>{const wrong:number=arg.name; return "";}};\n',
            "main.ts":
                'import {setup, ambiguous} from "./actions";\n'
                'setup(1, {policy:{mode:"queue", key: ({name}) => { const wrong:number=name; return name; }}});\n'
                'setup("x", {policy:{key: arg => { const wrong:boolean=arg.name; return ""; }, mode:"latest"}});\n'
                'setup(true, {policy:{mode:"retry", key: attempt => {const wrong:string=attempt; return "";}}});\n'
                'setup(true, {policy:{mode:"skip"}});\n'
                'ambiguous({mode:"same", key: arg=>arg});\n'
                'const retry = "retry" as const;\n'
                'setup(1, {policy:{mode:retry, key:n=>{const wrong:string=n;return "";}}});\n',
        },
    ),
    "middleware_forwarded_setter_overloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","moduleResolution":"bundler","noEmit":true},"files":["main.ts"]}',
            "base.d.ts": (
                'type Edit<S> = {\n'
                ' send(item: S | Partial<S> | { update(state:S):S | Partial<S> }["update"], force?:false): void;\n'
                ' send(item: S | { update(state:S):S }["update"], force:true): void;\n'
                '}["send"];\n'
                'export interface Api<S> { push: Edit<S>; inspect: () => S; }\n'
                'export interface Extensions<S,A> {}\n'
                'export type Key = keyof Extensions<unknown,unknown>;\n'
                'type Apply<S,L> = L extends [] ? S : L extends [[infer K,infer A], ...infer Rest] ? Apply<Extensions<S,A>[K & Key],Rest> : never;\n'
                'type Field<A,K,F> = K extends keyof A ? A[K] : F;\n'
                'export type Begin<S,L extends unknown[]=[], Tail extends unknown[]=[]> = ((push:Field<Apply<Api<S>,L>,"push",never>) => S) & {extras?:Tail};\n'
                'export declare const build: {<S>():<T extends unknown[]=[]>(factory:Begin<S,[],T>)=>S};\n'
            ),
            "plugins.d.ts": (
                'import type { Begin } from "./base";\n'
                'type Overlay<A, B> = Omit<A, keyof B> & B;\n'
                'type Tracked<S> = S extends {\n'
                ' inspect: () => infer Data;\n'
                ' push: {(...args: infer A): infer X; (...args:infer B): infer Y}\n'
                '} ? {push(...args:A): X | Promise<void>; push(...args:B):Y | Promise<void>; history:Data[]} : never;\n'
                'type Change<S,A> = Overlay<S,Tracked<S>>;\n'
                'type Erased<S> = S extends {push:{(...args: infer A):infer X; (...args: infer B):infer Y}}\n'
                ' ? {push(value:any):void; push(...args:B):Y} : never;\n'
                'type Loose<S,A> = Overlay<S,Erased<S>>;\n'
                'declare module "./base" {\n'
                ' interface Extensions<S,A> { "logging":Change<S,A>; "loose":Loose<S,A>; }\n'
                '}\n'
                'export declare const log: <S,L extends unknown[]=[],R extends unknown[]=[]>(factory:Begin<S,[...L,["logging",unknown]],R>, options:{})=>Begin<S,L,[["logging",unknown],...R]>;\n'
                'export declare const loose: <S,L extends unknown[]=[],R extends unknown[]=[]>(factory:Begin<S,[...L,["loose",unknown]],R>, options:{})=>Begin<S,L,[["loose",unknown],...R]>;\n'
            ),
            "main.ts": (
                'import {build} from "./base";\n'
                'import {log,loose} from "./plugins";\n'
                'interface State { count: number; names: readonly string[] }\n'
                'build<State>()(log(setBase => {\n'
                ' const push = setBase;\n'
                ' build<{count:string}>()(log(setBase => {\n'
                '  push(s => { const wrong: string = s.count; return s; });\n'
                '  return {count:""};\n'
                ' },{}));\n'
                ' const unchecked: any = push;\n'
                ' unchecked(value => value);\n'
                ' push(s => { const wrong: string = s.count; s.names.map(name => { const bad: number = name; }); return s; });\n'
                ' return {count: 0,names:[]};\n'
                '},{}));\n'
                'build<State>()(loose(push => {\n'
                ' push(s => s);\n'
                ' return {count: 0,names:[]};\n'
                '},{}));\n'
                'build<any>()(log(push => { push(s => s); return {}; },{}));\n'
            ),
        },
    ),
    "initializer_updater_overloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","moduleResolution":"bundler","noEmit":true},"files":["main.ts"]}',
            "store.d.ts": (
                'type Update<S> = {\n'
                '    run(change: S | Partial<S> | { update(state: S): S | Partial<S> }["update"], replace?: false): void;\n'
                '    run(change: S | { update(state: S): S }["update"], replace: true): void;\n'
                '}["run"];\n'
                'interface API<S> { write: Update<S> }\n'
                'type Lookup<V, K, F> = K extends keyof V ? V[K] : F;\n'
                'type Mutate<V, M> = M extends [] ? V : { write: (value: any) => void };\n'
                'type Start<S, M extends unknown[] = []> = (write: Lookup<Mutate<API<S>, M>, "write", never>) => S;\n'
                'export declare const make: {<S>(): (start:Start<S, []>) => S; <S>(start:Start<S, []>): S};\n'
                'export declare function changed<S>(start: Start<S, [1]>, options: {}): Start<S, []>;\n'
            ),
            "main.ts": (
                'import {make, changed} from "./store";\n'
                'interface Fields { count: number; }\n'
                'interface Model extends Fields { names: readonly string[]; }\n'
                'make<Model>()(write => {\n'
                '    write(state => { const bad: string = state.count; state.names.map(n => { const bad: boolean = n; }); return state; });\n'
                '    return {count: 0, names: []};\n'
                '});\n'
                'make<Model>(write => {\n'
                '    write(state => { const bad: boolean = state.count; return state; });\n'
                '    return {count: 0, names: []};\n'
                '});\n'
                'make<Model>()(changed(write => {\n'
                '    write(state => state);\n'
                '    return {count: 0, names: []};\n'
                '}, {}));\n'
                'make<any>()(write => { write(state => state); return {}; });\n'
            ),
        },
    ),
    "curried_initializer_object_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","moduleResolution":"bundler","noEmit":true},"files":["main.ts"]}',
            "base.d.ts": (
                'export type Init<S, Flags extends unknown[] = [], Out = S> = ((get: () => S, keep: S) => Out) & { tag?: Flags };\n'
            ),
            "api.d.ts": (
                'import type {Init} from "./base";\n'
                'type Create = {\n'
                '  <S>(init:Init<S>): S;\n'
                '  <S>(): <Flags extends unknown[]=[]>(init:Init<S,Flags>) => S;\n'
                '}\n'
                'export declare const create:Create;\n'
                'type Wrap = <S,F extends unknown[]=[]>(init:Init<S,F>, opts:{name:string})=>Init<S,F>;\n'
                'export declare const persist:Wrap;\n'
                'export declare const loose: <S>(init:(ignored:any)=>any, options:{name:string})=>Init<S>;\n'
                'export declare function independent<Want, Other>(init: Init<Other>, options:{name:string}): Init<Want>;\n'
            ),
            "main.ts": (
                'import {create,persist,loose,independent} from "./api";\n'
                'interface Model { write:(value:number)=>void; rename:(record:{title:string})=>string; }\n'
                'create<Model>()(persist((get,keep)=>({\n'
                '  write: value=>{const wrong:string=value;},\n'
                '  rename: ({title})=>{const wrong:number=title;return title;}\n'
                '}), {name:"one"}));\n'
                'create<Model>()(persist((get,keep)=>{return {write: value=>{const wrong:string=value;},rename: item=>item.title};}, {name:"two"}));\n'
                'create<Model>()(loose(_=>({write: value=>value}), {name:"loose"}));\n'
                'create<Model>((get, keep) => ({write: n=>{const wrong:boolean=n;}, rename: row=>row.title}));\n'
                'create<Model>()(persist(persist((_get,_keep)=>({write: n=>{const wrong:boolean=n;},rename: row=>row.title}), {name:"inner"}), {name:"outer"}));\n'
                'create<Model>()(independent(()=>({write: value=>value}), {name:"other"}));\n'
                'create<Model>()(persist((get,keep):Model=>({write: n=>{const wrong:string=n;},rename: row=>row.title}), {name:"explicit"}));\n'
            ),
        },
    ),
    "expanded_projected_diagnostic_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true,"noEmit":true},"files":["main.ts"]}',
            "types.d.ts": (
                'export type Normalize<T> = { [K in keyof T]: T[K] } & {};\n'
            ),
            "builder.d.ts": (
                'import type { Normalize } from "./types";\n'
                'interface Schema<T, Presence extends string = "required", Access extends string = "readonly"> {\n'
                '    readonly Type: T; readonly presence: Presence; readonly access: Access;\n'
                '}\n'
                'export declare const text: Schema<string>;\n'
                'export declare const count: Schema<number>;\n'
                'interface Input { readonly Type: unknown; readonly presence: string; readonly access: string; }\n'
                'export declare function optional<S extends Input>(schema: S): Schema<S["Type"], "optional", S["access"]>;\n'
                'export declare function mutable<S extends Input>(schema: S): Schema<S["Type"], S["presence"], "mutable">;\n'
                'export declare function list<S extends Input>(schema: S): Schema<ReadonlyArray<S["Type"]>>;\n'
                'type Fields = Record<string, Input>;\n'
                'type OptionalKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly presence: "optional" } ? K : never }[keyof F];\n'
                'type MutableKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly access: "mutable" } ? K : never }[keyof F];\n'
                'type SideKeys<F extends Fields, S extends "read" | "write"> = S extends "write" ? never : OptionalKeys<F>;\n'
                'type SetOptional<A, K extends keyof A> = Omit<A, K> & Partial<Pick<A, K>>;\n'
                'type Writable<A> = { -readonly [K in keyof A]: A[K] };\n'
                'type SetMutable<A, K extends keyof A> = Omit<A, K> & Writable<Pick<A, K>>;\n'
                'type Base<F extends Fields> = { readonly [K in keyof F]: F[K]["Type"] };\n'
                'type View<F extends Fields, O extends keyof F = SideKeys<F, "read">, M extends keyof F = MutableKeys<F>> =\n'
                '    [O | M] extends [never] ? Normalize<Base<F>> :\n'
                '    [M] extends [never] ? Normalize<SetOptional<Base<F>, O>> :\n'
                '    [O] extends [never] ? Normalize<SetMutable<Base<F>, M>> :\n'
                '    Normalize<SetMutable<SetOptional<Base<F>, O>, Extract<keyof SetOptional<Base<F>, O>, M>>>;\n'
                'export declare function record<const F extends Fields>(fields: F): Schema<View<F>>;\n'
                'export declare const anything: Schema<unknown>;\n'
                'export declare function literal<const S extends string>(s:S):Schema<S>;\n'
                'interface Alternatives<S extends readonly Input[]> extends Schema<{[K in keyof S]:S[K]["Type"]}[number],string> {}\n'
                'interface Nil extends Schema<undefined> {}\n'
                'interface Maybe<S extends Input> extends Alternatives<readonly [S,Nil]> { readonly presence:"optional" }\n'
                'interface Forward<S extends Input> extends Schema<S["Type"],S["presence"],S["access"]> {}\n'
                'export declare function maybe<S extends Input>(s:S):Forward<Maybe<S>>;\n'
                'export declare function choice<const Members extends ReadonlyArray<Input>>(s:Members):Schema<{[K in keyof Members]:Members[K]["Type"]}[number]>;\n'
                'export declare function dictionary<Keys extends Schema<PropertyKey>, V extends Input>(keys:Keys, value:V): Schema<{readonly [K in Keys["Type"]]:V["Type"]}>;\n'
            ),
            "model.ts": (
                'import {text, anything, literal, list, maybe, choice, record, dictionary} from "./builder";\n'
                'const option = choice([\n'
                ' record({kind:literal("entrée🪿_outbound"),label:maybe(text),body:anything}),\n'
                ' record({kind:literal("emit_inbound"),label:maybe(text),body:anything}),\n'
                ' record({kind:literal("runtime_exit"),label:maybe(text),body:anything})\n'
                ']);\n'
                'const wire = record({provider:text,protocol:text,version:text,scenario:text,metadata:maybe(dictionary(text,anything)),entries:list(option)});\n'
                'export type Wire = typeof wire.Type;\n'
            ),
            "api.ts": (
                'import type {Wire} from "./model";\n'
                'export interface Box<out A>{readonly value:A}\n'
                'export declare function wrap<A>(input:A):Box<A>;\n'
                'export declare function run<T extends Wire>(input:{data:T}, handlers:{read:(view:Wire)=>Box<T>}):void;\n'
            ),
            "main.ts": (
                'import {run,wrap} from "./api";\n'
                'const seed = {provider:"x",protocol:"y",version:"z",scenario:"j",entries:[]};\n'
                'run({data:seed},{read:wrap});\n'
            ),
        },
    ),
    "iterable_static_constructor_heritage": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "sdk.d.ts": (
                'export interface Task<S> { [Symbol.iterator](): Generator<unknown,S>; }\n'
                'export interface Static<S> extends Task<S> { new(arg: never): {}; }\n'
            ),
            "services.ts": (
                'import type {Static,Task} from "./sdk";\n'
                'declare const base: Static<{read(): Task<string>}>;\n'
                'export class Store extends base {}\n'
                'declare const baseNumber: Static<{read(): Task<number>}>;\n'
                'export class Counter extends baseNumber {}\n'
                'declare const numberBase: Static<number>;\n'
                'export class LiteralReader extends numberBase {\n'
                ' static *[Symbol.iterator](): Generator<unknown, 1> { return 1; }\n'
                '}\n'
            ),
            "main.ts": (
                'import {Store, Counter} from "./services";\n'
                'function* check() {\n'
                ' const store = yield* Store;\n'
                ' const text = yield* store.read();\n'
                ' const wrong: number = text;\n'
                ' const counter = yield* Counter;\n'
                ' const amount = yield* counter.read();\n'
                ' const bad: string = amount;\n'
                '}\n'
                'import {LiteralReader} from "./services";\n'
                'function* override() {\n'
                ' const number = yield* LiteralReader;\n'
                ' const one: 1 = number;\n'
                '}\n'
            ),
        },
    ),
    "projected_scalar_intersection_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"exactOptionalPropertyTypes":true,"noEmit":true},"files":["main.ts"]}',
            "schema.ts": (
                'declare const key = "~sample/Tag";\n'
                'export interface Tagged<B extends string> { readonly [key]: {readonly [K in B]: K} }\n'
                'export interface Chain { pipe<A>(this: A): A; pipe<A,B>(this:A, stage:(self:A)=>B): B }\n'
                'interface Schema<T,Self> extends Chain {\n'
                '  readonly value: T;\n'
                '  readonly rebuild: Self;\n'
                '  create(input: string): this["value"];\n'
                '  refine(rule: string): this["rebuild"];\n'
                '}\n'
                'interface Atom<T> extends Schema<T,Atom<T>> {}\n'
                'export declare const text: Atom<string>;\n'
                'interface Mark<S extends Atom<unknown>,K extends string> extends Schema<S["value"] & Tagged<K>, Mark<S,K>> {}\n'
                'export declare function mark<K extends string>(name: K): <S extends {rebuild: Atom<unknown>}>(schema:S) => Mark<S["rebuild"],K>;\n'
                'export declare function record<F extends Record<string,{value:unknown}>>(fields:F): {value:{[K in keyof F]:F[K]["value"]}};\n'
                'interface As<To extends Atom<unknown>> extends Schema<To["value"], As<To>> { readonly value: To["value"] }\n'
                'export declare function convert<To extends Atom<unknown>>(to: To): <From>(from: From) => As<To>;\n'
                'export interface OptionalTag<K extends string> { readonly [key]?: K; }\n'
                'interface Soft<S extends Atom<unknown>, K extends string> extends Schema<S["value"] & OptionalTag<K>, Soft<S,K>> {}\n'
                'export declare function soft<K extends string>(name: K): <S extends {rebuild: Atom<unknown>}>(schema:S) => Soft<S["rebuild"],K>;\n'
                'export declare function untyped<K extends string>(name): <S extends {rebuild: Atom<unknown>}>(schema:S) => Mark<S["rebuild"],K>;\n'
            ),
            "base.ts": (
                'import {text,convert} from "./schema";\n'
                'export const trimmed = text.pipe(convert(text));\n'
                'export const nonempty = trimmed.refine("check");\n'
            ),
            "id.ts": (
                'import {mark} from "./schema";\n'
                'import {nonempty} from "./base";\n'
                'const checked = nonempty.refine("required");\n'
                'const makeCode = <K extends string>(key: K) => nonempty.pipe(mark(key));\n'
                'export const Code = makeCode("Code");\n'
                'export const Label = checked.pipe(mark("Label"));\n'
                'export type Label = typeof Label.value;\n'
                'export const key = Label.create("ok");\n'
                'import {soft} from "./schema";\n'
                'export const Optional = checked.pipe(soft("Optional"));\n'
                'export type Optional = typeof Optional.value;\n'
                'export const optional = Optional.create("ok");\n'
            ),
            "records.ts": (
                'import type {Static, Task} from "./sdk";\n'
                'export const protocol = "origin";\n'
                'export declare const records: ReadonlyArray<{readonly name: string; readonly code: "fixed"}>;\n'
                'declare const base: Static<{read(): Task<string>}>;\n'
                'export class Store extends base {}\n'
            ),
            "sdk.d.ts": (
                'export interface Task<S> { [Symbol.iterator](): Generator<unknown,S>; }\n'
                'export interface Static<S> extends Task<S> { new(arg: never): {}; }\n'
                'export declare function gen<A>(f: () => Generator<unknown,A,any>): Task<A>;\n'
            ),
            "api.ts": (
                'export interface Box<out A> {readonly value: A}\n'
                'export interface Wire {readonly key: string; readonly meta?: unknown; readonly rows: ReadonlyArray<string>}\n'
                'export declare function wrap<A>(value: A): Box<A>;\n'
                'export declare function run<T extends Wire>(data: {seed:T}, hooks: {decode:(input:Wire)=>Box<T>}):void;\n'
                'interface ScalarWire { readonly key: string; readonly meta?: unknown }\n'
                'export declare function scalar<T extends ScalarWire>(data:{seed:T}, hooks:{decode:(input:ScalarWire)=>Box<T>}):void;\n'
                'export interface Details { readonly provider: string; readonly protocol: string; readonly version: string; readonly scenario: string; readonly meta?: unknown; readonly rows: readonly string[] }\n'
                'export declare function check<T extends Details>(data: {seed: T}, hooks: {read: (input: Details) => Box<T>}): void;\n'
            ),
            "main.ts": (
                'import {key} from "./id";\n'
                'import type {Keys} from "./keys";\n'
                'declare const rows: {id:string}[];\n'
                'function lookup(input: {code:Keys["code"]; optional:Keys["code"] | undefined}) {\n'
                '  const found = rows.find(r => r.id === "selected");\n'
                '  if (found?.id === input.code) found.id;\n'
                '  if (found?.id === input.optional) found.id;\n'
                '}\n'
                'import * as Api from "./api";\n'
                'const seed = {key, rows:[]} satisfies Api.Wire;\n'
                'Api.run({seed}, {decode:Api.wrap});\n'
                'import {optional} from "./id";\n'
                'const plain = {key: "free"};\n'
                'Api.scalar({seed:plain}, {decode:Api.wrap});\n'
                'const soft = {key: optional};\n'
                'Api.scalar({seed:soft}, {decode:Api.wrap});\n'
                'const strict = {key};\n'
                'Api.scalar({seed:strict}, {decode:Api.wrap});\n'
                'import {Store, protocol, records} from "./records";\n'
                'import {gen} from "./sdk";\n'
                'const entry = records.find(r=>r.name === "test");\n'
                'if (!entry) throw new Error();\n'
                'const readVersion = gen(function*() {\n'
                ' const service = yield* Store;\n'
                ' return (yield* service.read()).trim();\n'
                '});\n'
                'gen(function*() {\n'
                ' const version = yield* readVersion;\n'
                ' const seed = {provider:key, protocol, version, scenario:entry.name, rows:[]};\n'
                ' Api.check({seed}, {read:Api.wrap});\n'
                ' const wrong:number = version;\n'
                ' return version;\n'
                '});\n'
                'declare const custom: {trim():number};\n'
                'const ok:number=custom.trim();\n'
            ),
            "keys.ts": (
                'import {record} from "./schema";\n'
                'import {Code} from "./id";\n'
                'const fields = record({code:Code});\n'
                'export type Keys = typeof fields.value;\n'
            ),
        },
    ),
    "inferred_callable_container_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true,"noEmit":true},"files":["main.ts"]}',
            "models.d.ts": (
                'export interface Schema<A> {readonly Type: A}\n'
                'interface Model<Self> { readonly Type: Self; new (): object }\n'
                'export declare const model: <Self = never>() => {\n'
                '  (name: string): [Self] extends [never] ? never : Model<Self>;\n'
                '  (name: number): [Self] extends [never] ? never : Model<Self>;\n'
                '};\n'
                'export declare function choice<const Members extends ReadonlyArray<Schema<unknown>>>(s:Members):Schema<{[K in keyof Members]:Members[K]["Type"]}[number]>;\n'
                'export declare function predicate<S extends Schema<unknown>>(schema:S): <I>(data:I)=>data is I & S["Type"];\n'
            ),
            "fault.ts": (
                'import {model} from "./models";\n'
                'export class Fault extends model<Fault>()("x") { message:string = "error"; }\n'
            ),
            "api.ts": (
                'export interface Box<out A, out E = never, out R = never> { readonly value:A; readonly error:E; readonly dep:R }\n'
                'export interface Layer<out R, out E = never> extends Flow { readonly requirements:R; readonly error:E }\n'
                'export interface Wire { readonly key:string; readonly note?:string; readonly rows:readonly string[]; }\n'
                'import {Fault} from "./fault";\n'
                'import {choice} from "./models";\n'
                'export const Combined = choice([Fault]);\n'
                'export type Combined = typeof Combined.Type;\n'
                'export declare function wrap<A>(input:A):Box<A>;\n'
                'export declare function resource():Layer<boolean, Combined>;\n'
                'export declare function run<T extends Wire,E>(data:{seed:T}, handlers:{read:(input:Wire)=>Box<T,E>, provide:(input:T)=>Layer<boolean,E>}):void;\n'
                'export interface Flow {\n'
                '  pipe<A>(this:A): A;\n'
                '  pipe<A,B>(this:A, one:(a:A)=>B): B;\n'
                '  pipe<A,B,C>(this:A, one:(a:A)=>B, two:(b:B)=>C): C;\n'
                '}\n'
                'export declare const provide: {\n'
                '  <R,E>(dep: Layer<R,E>): <R2,E2>(self: Layer<R2,E2>) => Layer<R2,E|E2>;\n'
                '};\n'
                'export type Failure<T> = T extends Layer<infer R, infer E> ? E : never;\n'
                'export declare const merge: <Ls extends [Layer<any,any>,...Array<Layer<any,any>>]>(...xs:Ls)=>Layer<boolean,Failure<Ls[number]>>;\n'
                'export declare const base:Layer<string>;\n'
                'export declare const finish:<R,E>(self:Layer<R,E>)=>Layer<R,never>;\n'
                'export class OtherFault {readonly detail = "other";}\n'
                'export declare function other(): Layer<boolean,OtherFault>;\n'
                'export declare function repeated(): Layer<string,Fault>;\n'
                'export declare function reversed<E,T extends Wire>(data:{seed:T}, handlers:{read:(input:Wire)=>Box<T,E>, provide:(input:T)=>Layer<boolean,E>}):void;\n'
            ),
            "wrapper.ts": (
                'import * as A from "./api";\n'
                'export function combined<E>(input:{spawner:A.Layer<string,E>}) {\n'
                ' const clean = A.resource().pipe(A.finish);\n'
                ' return A.resource().pipe(A.provide(input.spawner),A.provide(A.merge(clean,A.base,A.base)));\n'
                '}\n'
                'export function clean() {\n'
                '  return A.resource().pipe(A.finish);\n'
                '}\n'
            ),
            "main.ts": (
                'import * as Api from "./api";\n'
                'import {combined, clean} from "./wrapper";\n'
                'const seed = {key:"id",rows:[]};\n'
                'Api.run({seed},{read:Api.wrap,provide:()=>combined({spawner:Api.base})});\n'
                'Api.run({seed},{read:Api.wrap,provide:()=>combined({spawner:Api.repeated()})});\n'
                'Api.run({seed},{read:Api.wrap,provide:()=>Api.other()});\n'
                'Api.run({seed},{read:Api.wrap,provide:()=>clean()});\n'
                'const broad: Api.Wire = seed;\n'
                'Api.run({seed:broad},{read:Api.wrap,provide:()=>Api.other()});\n'
                'Api.reversed({seed},{read:Api.wrap,provide:()=>Api.other()});\n'
            ),
        },
    ),
    "exact_optional_callable_container": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true},"files":["main.ts"]}',
            "keys.ts": (
                'export declare const marker: unique symbol;\n'
            ),
            "types.ts": (
                'import * as Keys from "./keys";\n'
                'export interface WithKey<A> {readonly value:A; readonly [Keys.marker]?: {}}\n'
                'export interface Permissive<A> {readonly value:A; readonly [Keys.marker]?: {} | undefined}\n'
                'export interface Raw {readonly tag:string; readonly rows:readonly string[]; readonly note?:string }\n'
                'export declare function wrap<A>(value:A):WithKey<A>;\n'
                'export declare function loose<A>(value:A):Permissive<A>;\n'
                'export declare function check<T extends Raw>(data:{seed:T},hooks:{read:(raw:Raw)=>WithKey<T>}):void;\n'
                'export declare function probe<T extends Raw>(data:{seed:T},hooks:{read:(raw:Raw)=>Permissive<T>}):void;\n'
            ),
            "main.ts": (
                'import {wrap,loose,check,probe} from "./types";\n'
                'const seed = {tag:"ok",rows:[]};\n'
                'check({seed},{read:wrap});\n'
                'probe({seed},{read:loose});\n'
            ),
        },
    ),
    "published_callable_result_assignability": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true},"files":["main.ts"]}',
            "api.ts": (
                'export interface Box<A> { readonly value: A }\n'
                'export interface Raw { readonly tag: string; readonly info?: unknown; readonly entries: ReadonlyArray<string> }\n'
                'interface Scenario<T> { readonly payload: T }\n'
                'interface Handlers<T> { readonly decode: (raw: Raw) => Box<T> }\n'
                'export declare function wrap<A>(value: A): Box<A>;\n'
                'export declare function test<T extends Raw>(config: Scenario<T>, handlers: Handlers<T>): void;\n'
                'export interface Phantom<A> { readonly id: number }\n'
                'export declare function phantom<A>(value: A): Phantom<A>;\n'
                'export declare function inspect<T extends Raw>(config: Scenario<T>, handlers: {decode:(raw:Raw) => Phantom<T>}): void;\n'
                'export interface Consumer<A> { readonly handle: (value: A) => void }\n'
                'export declare function consume<A>(value: A): Consumer<A>;\n'
                'export declare function visit<T extends Raw>(config: Scenario<T>, handlers: {decode:(raw:Raw) => Consumer<T>}): void;\n'
                'export declare function extra<T extends Raw>(input:Scenario<T>, h:Handlers<T>, additional:T):void;\n'
                'export declare function sibling<T extends Raw>(input:{payload:T,backup:T}, h:Handlers<T>):void;\n'
                'export declare function data<T extends Raw>(input:Scenario<T>, h:{decode:(raw:Raw)=>Box<T>,backup:T}):void;\n'
            ),
            "main.ts": (
                'import * as Api from "./api";\n'
                'const seed = {tag: "ok", entries: []};\n'
                'Api.test({payload:seed}, {decode: Api.wrap});\n'
                'Api.test({payload:{tag:"ok",entries:[]}}, {decode: Api.wrap});\n'
                'const broad: Api.Raw = seed;\n'
                'Api.test({payload:broad}, {decode: Api.wrap});\n'
                'Api.inspect({payload:seed}, {decode:Api.phantom});\n'
                'Api.visit({payload:seed}, {decode:Api.consume});\n'
                'declare const anything:any;\n'
                'Api.extra({payload:seed},{decode:Api.wrap},anything);\n'
                'Api.sibling({payload:seed,backup:anything},{decode:Api.wrap});\n'
                'Api.data({payload:seed},{decode:Api.wrap,backup:anything});\n'
            ),
        },
    ),
    "callable_result_assignability": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true},"files":["main.ts"]}',
            "main.ts": (
                'interface Brand { readonly key: unique symbol }\n'
                'type Key = string & Brand;\n'
                'interface Wire { readonly key: string; readonly metadata?: unknown }\n'
                'interface Box<A> { readonly value: A }\n'
                'interface Phantom<A> { readonly token: number }\n'
                'interface Narrow { key: "local" }\n'
                'declare const key: Key;\n'
                'declare function wrap<A>(input: A): Box<A>;\n'
                'declare function pass<A>(input: A): A;\n'
                'declare function copy(value: Wire): Wire;\n'
                'declare function run<T extends Wire>(first: { payload: T }, hooks: { read: (raw: Wire) => Box<T> }): void;\n'
                'const seed = { key } satisfies Wire;\n'
                'run({payload:seed}, {read:wrap});\n'
                'run({payload:{key}}, {read:wrap});\n'
                'declare function runBroad<T extends {key:string}>(first:{payload:T}, hooks:{read:(raw:{key:string})=>Box<T>}): void;\n'
                'runBroad({payload:seed}, {read:wrap});\n'
                'run<{key:Key}>({payload:seed}, {read:wrap});\n'
                'run<Narrow>({payload:{key:"local"}}, {read:wrap});\n'
                'run<Wire>({payload:seed}, {read:wrap});\n'
                'const narrow: { read: (raw: Wire) => Narrow } = { read: pass };\n'
                'const ordinary: { read: (raw: Wire) => Narrow } = { read: copy };\n'
                'const compatible: { read: (raw: Wire) => Wire } = { read: pass };\n'
                'const scalar: (input: string) => "tag" = pass;\n'
                'const widened: (input: string) => string = pass;\n'
                'declare function token<A>(input:A): Phantom<A>;\n'
                'const phantom: (raw: Wire) => Phantom<Narrow> = token;\n'
                'function local() { const view: (raw: Wire) => Box<Narrow> = wrap; }\n'
            ),
        },
    ),
    "generic_factory_selector_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "types.d.ts":
                'export interface Cell<X> { read(): X }\n'
                'export type Contents<C> = C extends { read: () => infer R } ? R : never;\n'
                'export type Layer<C, M> = M extends [] ? C : Cell<string>;\n'
                'export type Source<T, M> = (() => T) & { markers?: M };\n',
            "factory.d.ts":
                'import type { Cell, Contents, Layer, Source } from "./types";\n'
                'type Select<S> = { (): Contents<S>; <U>(select: (row: Contents<S>) => U): U; } & S;\n'
                'export declare const create: {\n'
                '  <T, M extends unknown[] = []>(start: Source<T, M>): Select<Layer<Cell<T>, M>>;\n'
                '  <T>(): <M extends unknown[] = []>(start: Source<T, M>) => Select<Layer<Cell<T>, M>>;\n'
                '};\n'
                'export declare function unrelated<T>(start: () => T): any;\n',
            "make.ts":
                'import { create, unrelated } from "./factory";\n'
                'interface Model { count: number; label: string }\n'
                'export const direct = create<Model>(() => ({count: 1, label: ""}));\n'
                'const inner = create<Model>()(() => ({count: 2, label: ""})); export const curried = inner;\n'
                'export const changed = create<Model, [1]>(() => ({count: 0, label: ""}));\n'
                'export const untyped = unrelated<number>(() => 0);\n',
            "main.ts":
                'import { direct, curried, changed, untyped } from "./make";\n'
                'direct(row => { const wrong: string = row.count; return row.label; });\n'
                'curried(({label}) => { const wrong: boolean = label; return label; });\n'
                'const wrong: string = direct(row => row.count);\n'
                'changed(row => { const ok: string = row; return row.length; });\n'
                'untyped(row => row);\n',
        },
    ),
    "imported_forwarded_callback_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "wrap.d.ts":
                'type Run = { <A, Args extends any[]>(fn: (...args: Args) => A): (...args: Args) => Promise<A> };\n'
                'export declare const wrap: Run & { (name: string): Run };\n'
                'export declare function discard<A, Args extends any[]>(fn: (...args: Args) => A): (...args: any[]) => void;\n',
            "api.ts":
                'import {wrap, discard} from "./wrap";\n'
                'interface Options { sink?: { write(value: {count: number}): void }; finish?: (code: string) => void; }\n'
                'export const named = wrap("read")(function* (options: Options) { yield 1; });\n'
                'export const direct = wrap((run: (flag: boolean) => void) => 1);\n'
                'export const unrelated = discard((opts: Options) => 0);\n',
            "main.ts":
                'import { named, direct, unrelated } from "./api";\n'
                'named({sink: {write: ({count}) => { const bad: string = count; }}, finish: code => { const bad: number = code; }});\n'
                'direct(flag => { const bad: string = flag; });\n'
                'unrelated({finish: code => code});\n',
        },
    ),
    "curried_transform_projected_array": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "lib.d.ts": (
                'interface Pipeable {\n'
                '  pipe<A, B = never>(this: A, stage: (value: A) => B): B;\n'
                '}\n'
                'export interface Box<T> extends Pipeable { readonly out: T }\n'
                'export declare const Num: Box<number>, Text: Box<string>, Loose: Box<any>;\n'
                'export declare function list<S extends Box<any>>(item:S): Box<ReadonlyArray<S["out"]>>;\n'
                'export declare function fields<F extends Record<string, Box<any>>>(input:F): Box<{[K in keyof F]: F[K]["out"]}>;\n'
                'interface Converted<To extends Box<any>, From extends Box<any>> extends Box<To["out"]> { readonly out: To["out"]; readonly source: From }\n'
                'export declare function convert<To extends Box<any>>(dest: To): <From extends Box<any>>(input: From) => Converted<To,From>;\n'
                'export declare function convert<To extends Box<any>, From extends Box<any>>(dest: To, witness: {format(x:NoInfer<To["out"]>):void}): (input: From) => Converted<To,From>;\n'
                'export interface Fixed { out: any; pipe(stage: unknown): Box<any>; }\n'
                'export declare function fixed<X>(value: X): Fixed;\n'
                'export declare function ambiguous<T extends Box<any>>(to: T, mode: string): (input: Box<any>) => Converted<T, Box<any>>;\n'
                'export declare function ambiguous<T extends Box<any>>(to: T, mode: boolean): (input: Box<any>) => Box<any>;\n'
            ),
            "wrappers.ts": (
                'import { list, Text, Num, Loose, convert, fixed, ambiguous, type Box } from "./lib";\n'
                'export const numbers = <X extends Box<any>>(value:X) =>\n'
                '  list(value).pipe(convert(list(Num), {format(x){}}));\n'
                'export const unsafe = <X extends Box<any>>(value:X) => list(value).pipe(convert(Loose));\n'
                'export const custom = <X extends Box<any>>(value: X) => fixed(value).pipe(convert(list(Num)));\n'
                'export const mixed = <X extends Box<any>>(value: X) => list(value).pipe(ambiguous(list(Num), false));\n'
            ),
            "api.ts": (
                'import {fields, list, convert, Num, Text, type Box} from "./lib";\n'
                'import {numbers,unsafe,custom,mixed} from "./wrappers";\n'
                'const forward = <X extends Box<any>>(value:X) => numbers(value);\n'
                'const input = list(Text);\n'
                'const alias = input;\n'
                'const converted = (alias).pipe(convert(list(Num)));\n'
                'const model = fields({numbers: forward(Text), converted, unchecked:unsafe(Text), custom:custom(Text), mixed:mixed(Text)});\n'
                'export type Model = typeof model.out;\n'
            ),
            "main.ts": (
                'import type {Model} from "./api";\n'
                'declare const row:Model;\n'
                'row.numbers.map(value=>{const bad:string=value;});\n'
                'row.converted.map(value=>{const bad:string=value;});\n'
                'row.unchecked.map(value=>value);\n'
                'row.custom.map(value=>value);\n'
                'row.mixed.map(value=>value);\n'
            ),
        },
    ),
    "optional_method_truthiness": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "main.ts": (
                'export function contact(email:string | undefined, phone:string | undefined, enabled:boolean) {\n'
                '  if (enabled && email?.trim()) { const good:string=email; const bad:string=phone; }\n'
                '  if (!email?.trim()) { const bad:string=email; }\n'
                '  if (email?.trim() || enabled) { const bad:string=email; }\n'
                '  if (email?.trim()) { email=undefined; const bad:string=email; }\n'
                '}\n'
            ),
        },
    ),
    "projected_index_argument_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Cell<T> { readonly value:T }\n'
                'export declare const Word:Cell<string>, Qty:Cell<number>, One:Cell<1>;\n'
                'type Dict<K extends Cell<PropertyKey>, V extends Cell<any>> = V extends {mode:"sparse"} ? '
                '{readonly [P in K["value"]]?:V["value"]} : {[P in K["value"]]:V["value"]};\n'
                'interface Numeric extends Cell<number> {mode:"dense"} export declare const dense:Numeric; interface Sparse extends Cell<boolean> {mode:"sparse"} export declare const sparse:Sparse;\n'
                'export declare function dict<K extends Cell<PropertyKey>,V extends Cell<any>>(k:K,v:V):Cell<Dict<K,V>>;\n'
                'export declare function fields<F extends Record<string,Cell<any>>>(f:F):Cell<{[P in keyof F]:F[P]["value"]}>;\n'
                'interface Alternatives<T extends readonly Cell<any>[]> extends Cell<{[K in keyof T]:T[K]["value"]}[number]> {}\n'
                'interface Nil extends Cell<undefined> {} interface Maybe<S extends Cell<any>> extends Alternatives<readonly [S,Nil]> {}\n'
                'interface Forward<S extends Cell<any>> extends Cell<S["value"]> {} export declare function maybe<S extends Cell<any>>(s:S):Forward<Maybe<S>>;\n'
            ),
            "api.ts": (
                'import {dict,fields,maybe,Word,Qty,One,dense,sparse} from "./schema";\n'
                'export const row=fields({words:dict(Word,dense), ids:dict(Qty,dense), finite:dict(One,dense), optional:maybe(dict(Word,dense)), flags:dict(Word,sparse)});\n'
                'export type Row=typeof row.value;\n'
            ),
            "main.ts": (
                'import type {Row} from "./api";\n'
                'export function check(row:Row, key:string, index:number) {\n'
                '  const a:string=row.words[key]; const b:boolean=row.ids[index];\n'
                '  const ok:number=row.words[key]; const one:number=row.finite[1];\n'
                '  if (row.optional) { const bad:string=row.optional[key]; } const okFlag:boolean | undefined=row.flags[key]; const risky:boolean=row.flags[key];\n'
                '}\n'
            ),
        },
    ),
    "projected_union_forwards_const_argument": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Value<A> { readonly output: A }\n'
                'export declare function tag<const S extends string>(value:S): Value<S>;\n'
                'export declare function record<F extends Record<string, Value<any>>>(fields:F): Value<{[K in keyof F]: F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F): Value<{[K in keyof F]: F[K]["output"]}[number]>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union,type Value} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'const extra = record({kind:tag("extra")});\n'
                'function forward<const T extends ReadonlyArray<Value<any>>>(input:T) { return union([...input,extra]); }\n'
                'const left = forward([one]);\n'
                'const right = forward([two]);\n'
                'export type Left = typeof left.output;\n'
                'export type Right = typeof right.output;\n'
            ),
            "main.ts": (
                'import type {Left,Right} from "./shapes";\n'
                'function allLeft(kind:Left["kind"]): boolean {\n'
                '  switch (kind) { case "one": return true; case "extra": return false; }\n'
                '}\n'
                'function allRight(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "two": return true; case "extra": return false; }\n'
                '}\n'
                'function missing(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "extra": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_union_forwards_second_const_argument": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Value<A> { readonly output: A }\n'
                'export declare function tag<const S extends string>(value:S): Value<S>;\n'
                'export declare function record<F extends Record<string, Value<any>>>(fields:F): Value<{[K in keyof F]: F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F): Value<{[K in keyof F]: F[K]["output"]}[number]>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union,type Value} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'const extra = record({kind:tag("extra")});\n'
                'function forward<N, const T extends ReadonlyArray<Value<any>>>(label:N, input:T, strict:boolean) { return union([...input,extra]); }\n'
                'const left = forward("left",[one],true);\n'
                'const right = forward(2,[two],false);\n'
                'export type Left = typeof left.output;\n'
                'export type Right = typeof right.output;\n'
            ),
            "main.ts": (
                'import type {Left,Right} from "./shapes";\n'
                'function allLeft(kind:Left["kind"]): boolean {\n'
                '  switch (kind) { case "one": return true; case "extra": return false; }\n'
                '}\n'
                'function allRight(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "two": return true; case "extra": return false; }\n'
                '}\n'
                'function missing(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "extra": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_union_forwards_after_const_declarations": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Value<A> { readonly output: A }\n'
                'export declare function tag<const S extends string>(value:S): Value<S>;\n'
                'export declare function record<F extends Record<string, Value<any>>>(fields:F): Value<{[K in keyof F]: F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F): Value<{[K in keyof F]: F[K]["output"]}[number]>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union,type Value} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'function forward<N, const T extends ReadonlyArray<Value<any>>>(label:N, input:T, strict:boolean) { const extra = record({kind:tag("extra")}); const unused = label; return union([...input,extra]); }\n'
                'const left = forward("left",[one],true);\n'
                'const right = forward(2,[two],false);\n'
                'export type Left = typeof left.output;\n'
                'export type Right = typeof right.output;\n'
            ),
            "main.ts": (
                'import type {Left,Right} from "./shapes";\n'
                'function allLeft(kind:Left["kind"]): boolean {\n'
                '  switch (kind) { case "one": return true; case "extra": return false; }\n'
                '}\n'
                'function allRight(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "two": return true; case "extra": return false; }\n'
                '}\n'
                'function missing(kind:Right["kind"]): boolean {\n'
                '  switch (kind) { case "extra": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_union_forwards_through_pipe": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'interface Pipeable { pipe<A,B=never>(this:A, stage:(value:A)=>B):B }\n'
                'export interface Value<A> extends Pipeable { readonly output:A }\n'
                'export declare function tag<const S extends string>(value:S):Value<S>;\n'
                'export declare function record<F extends Record<string,Value<any>>>(fields:F):Value<{[K in keyof F]:F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F):Value<{[K in keyof F]:F[K]["output"]}[number]>;\n'
                'interface Converted<To extends Value<any>,From extends Value<any>> extends Value<To["output"]> { readonly output:To["output"]; readonly input:From }\n'
                'export declare function convert<To extends Value<any>>(to:To):<From extends Value<any>>(from:From)=>Converted<To,From>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union,convert,type Value} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'const extra = record({kind:tag("extra")});\n'
                'function forward<const T extends ReadonlyArray<Value<any>>>(input:T) {\n'
                '  const mapped = extra.pipe(convert(union(input)));\n'
                '  return union([...input,mapped,extra]);\n'
                '}\n'
                'const value = forward([one,two]);\n'
                'export type Result = typeof value.output;\n'
            ),
            "main.ts": (
                'import type {Result} from "./shapes";\n'
                'function all(kind:Result["kind"]):boolean {\n'
                '  switch (kind) { case "one": return true; case "two": return false; case "extra": return true; }\n'
                '}\n'
                'function missing(kind:Result["kind"]):boolean {\n'
                '  switch (kind) { case "one": return true; case "two": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_union_uses_formal_pipe_bound": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'interface Pipeable { pipe<A,B=never>(this:A, stage:(value:A)=>B):B }\n'
                'export interface Value<A> extends Pipeable { readonly output:A }\n'
                'export declare function tag<const S extends string>(value:S):Value<S>;\n'
                'export declare function record<F extends Record<string,Value<any>>>(fields:F):Value<{[K in keyof F]:F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F):Value<{[K in keyof F]:F[K]["output"]}[number]>;\n'
                'interface Converted<To extends Value<any>,From extends Value<any>> extends Value<To["output"]> { readonly output:To["output"]; readonly input:From }\n'
                'export declare function convert<To extends Value<any>>(to:To):<From extends Value<any>>(from:From)=>Converted<To,From>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union,convert,type Value} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'const extra = record({kind:tag("extra")});\n'
                'function forward<const T extends ReadonlyArray<Value<any>>, R extends Value<any>>(input:T, create:()=>R) {\n'
                '  const mapped = create().pipe(convert(union(input)));\n'
                '  return union([...input,mapped]);\n'
                '}\n'
                'const value = forward([one,two],()=>extra);\n'
                'export type Result = typeof value.output;\n'
                'interface Custom { pipe(callback:unknown):typeof extra }\n'
                'declare const custom:Custom;\n'
                'function unrelated<const T extends ReadonlyArray<Value<any>>>(input:T, create:()=>Custom) {\n'
                '  const mapped = create().pipe(convert(union(input)));\n'
                '  return union([...input,mapped]);\n'
                '}\n'
                'const other = unrelated([one,two],()=>custom);\n'
                'export type CustomResult = typeof other.output;\n'
            ),
            "main.ts": (
                'import type {Result,CustomResult} from "./shapes";\n'
                'function all(kind:Result["kind"]):boolean {\n'
                '  switch (kind) { case "one": return true; case "two": return false; }\n'
                '}\n'
                'function missing(kind:Result["kind"]):boolean {\n'
                '  switch (kind) { case "one": return true; }\n'
                '}\n'
                'function customMissing(kind:CustomResult["kind"]):boolean {\n'
                '  switch (kind) { case "one": return true; case "two": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_union_spreads_const_tuples": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Value<A> { readonly output: A }\n'
                'export declare function tag<const S extends string>(value:S): Value<S>;\n'
                'export declare function record<F extends Record<string, Value<any>>>(fields:F): Value<{[K in keyof F]: F[K]["output"]}>;\n'
                'export declare function union<const F extends readonly Value<any>[]>(values:F): Value<{[K in keyof F]: F[K]["output"]}[number]>;\n'
            ),
            "shapes.ts": (
                'import {tag,record,union} from "./schema";\n'
                'const one = record({kind:tag("one")});\n'
                'const two = record({kind:tag("two")});\n'
                'const three = record({kind:tag("three")});\n'
                'const known = [one,two] as const;\n'
                'const selection = union([...known,three]);\n'
                'export type Selection = typeof selection.output;\n'
            ),
            "main.ts": (
                'import type {Selection} from "./shapes";\n'
                'function all(kind:Selection["kind"]): boolean {\n'
                '  switch (kind) { case "one": return true; case "two": return false; case "three": return true; }\n'
                '}\n'
                'function missing(kind:Selection["kind"]): boolean {\n'
                '  switch (kind) { case "one": return true; case "three": return false; }\n'
                '}\n'
            ),
        },
    ),
    "projected_spread_union_array_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "schema.d.ts": (
                'export interface Value<A> { readonly output: A }\n'
                'export declare const Num: Value<number>, Text: Value<string>, Loose: Value<any>;\n'
                'export declare function tag<const S extends string>(value: S): Value<S>;\n'
                'export declare function list<S extends Value<any>>(value: S): Value<ReadonlyArray<S["output"]>>;\n'
                'export declare function record<F extends Record<string,Value<any>>>(fields:F): Value<{[K in keyof F]: F[K]["output"]}>;\n'
                'export declare function union<const F extends ReadonlyArray<Value<any>>>(values:F): Value<{[K in keyof F]: F[K]["output"]}[number]>;\n'
            ),
            "api.ts": (
                'import {Num,Text,Loose,tag,list,record,union} from "./schema";\n'
                'const empty = {};\n'
                'const keys = {label:Text, cells:Loose} as const;\n'
                'export const First = record({...empty, ...keys, type:tag("first"), cells:list(record({count: Num}))});\n'
                'export type First = typeof First.output;\n'
                'const overwrite = {cells:Loose};\n'
                'const words = {cells:list(Text)};\n'
                'export const Last = record({...words, ...overwrite, type:tag("last")});\n'
                'export type Last = typeof Last.output;\n'
                'export const Combined = union([First, Last]);\n'
                'export type Combined = typeof Combined.output;\n'
            ),
            "main.ts": (
                'import type {First, Last, Combined} from "./api";\n'
                'export function a(v: First) { v.cells.map(cell => { const wrong: string = cell.count; }); }\n'
                'export function b(v: Last) { v.cells.map(cell => cell); }\n'
                'export function c(v: Extract<Combined, {type:"first"}>) { v.cells.map(cell => { const wrong: string = cell.count; }); }\n'
                'export function d(v: Combined) { if (v.type === "first") v.cells.map(cell => { const wrong: string = cell.count; }); }\n'
            ),
        },
    ),
    "destructured_imported_array_elements": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export interface Row { cells: readonly { count: number }[] }\n'
                'export interface Pool { rows: readonly Row[]; names: string[] }\n'
                'export declare function collect(): readonly Pool[];\n'
                'export declare function loose(): any[];\n'
            ),
            "main.ts": (
                'import {collect, loose} from "./api";\n'
                'export function use() {\n'
                '  const [pool] = collect();\n'
                '  pool?.names.map(n => { const wrong: number = n; });\n'
                '  const [, , row] = pool!.rows;\n'
                '  row?.cells.find(c => { const wrong: string = c.count; return false; });\n'
                '  const [untyped] = loose();\n'
                '  untyped.cells.map(c => c);\n'
                '}\n'
                'const render = (pool: ReturnType<typeof collect>[number]) => pool.rows.map(row => row.cells.some(c => { const wrong: boolean = c.count; return true; }));\n'
            ),
        },
    ),
    "array_object_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "library.ts": (
                'export interface Handler<Value, Environment> {\n'
                '  match?: (value: Value) => boolean;\n'
                '  render: (value: Value, environment: Environment) => void;\n'
                '}\n'
                'export declare function register<Item, Ctx>(options: {\n'
                '  handlers: ReadonlyArray<Handler<Ctx, Item>>;\n'
                '}): void;\n'
                'export declare function fixed(options: { handlers: readonly { run: (n: number) => void }[] }): void;\n'
                'export declare function ignored<T>(options: { handlers: readonly unknown[] }): void;\n'
                'export declare function mixed(options: { handlers: { run: (s:string)=>void }[] | { run: (n:number)=>void }[] }): void;\n'
                'export declare function localArg<T>(options: { handlers: readonly { run: (entry:T)=>void }[] }): void;\n'
            ),
            "main.ts": (
                'import {fixed, register} from "./library";\n'
                'register<string, number>({handlers:[{\n'
                '    match: value => { const bad: string = value; return true; },\n'
                '    render: (value, env) => { const bad: string = value; const wrong: number = env; }\n'
                '}]});\n'
                'fixed({handlers:[{run: n=>{const bad: string = n;}}]});\n'
                'import {ignored, mixed, localArg} from "./library";\n'
                'interface Info { label:string }\n'
                'localArg<Info>({handlers:[{run: info=>{const wrong: number=info.label;}}]});\n'
                'ignored<number>({handlers:[{run: n=>n}]});\n'
                'mixed({handlers:[{run: arg=>arg}]});\n'
            ),
        },
    ),
    "constrained_callback_objects": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}',
            "app.ts": (
                'import {use,other} from "./library";\n'
                'use({run: value => { const bad: number = value; }, extra: value => value});\n'
                'use<{run: (value: any) => void}>({run: value => { const acceptsAny: number = value; }});\n'
                'other({run: value => { const bad: string = value; }});\n'
            ),
            "library.d.ts": (
                'export interface Model { run: (value: string) => void }\n'
                'export declare function use<H extends Model>(handlers: H): H;\n'
                'export declare function other<H extends Model>(handlers: { run: (value: number) => void }): void;\n'
            ),
        },
    ),
    "tag_remapped_factory_handlers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import { api, wrapped, tags } from "./model";\n'
                'api.of({[tags.get]: (p, {requestId}) => { const bad: number = p.id; const wrong: number = requestId; }, [tags.count]: p => { const bad: string = p; }});\n'
                'api.of({get: p => {}, count: p => {}, extra: unexpected => unexpected});\n'
                'api.fresh().of({ other: (n: number) => {}, get: unexpected => unexpected });\n'
                'declare const lookalike: { of<H>(options: H): H };\n'
                'lookalike.of({ [tags.get]: value => value });\n'
                'wrapped.of({[tags.get]: (input, { requestId }) => { const wrong: number = input.active; const bad: boolean = requestId; }});\n'
                'wrapped.of({[tags.get]: input => {}, count: extra => extra});\n'
            ),
            "model.ts": (
                'import {make,op} from "./registry";\n'
                'export const tags = { get: "get", count: "count" } as const;\n'
                'export const api = make(op(tags.get, {id: ""}), op(tags.count, 0)).middleware("trace");\n'
                'const entry = <const Tag extends string>(kind: Tag) => op(kind, { active: true });\n'
                'export const wrapped = make(entry(tags.get)).middleware("trace");\n'
            ),
            "registry.d.ts": (
                'export interface Op<K extends string, A> { readonly _tag: K; readonly payload: A }\n'
                'export declare function op<K extends string, A>(tag: K, value: A): Op<K,A>;\n'
                'type AnyOp = Op<string, unknown>;\n'
                'type Handler<O extends AnyOp> = (payload: O["payload"], metadata: { readonly requestId: string }) => void;\n'
                'export type Handlers<R extends AnyOp> = { [Current in R as Current["_tag"]]: Handler<Current> };\n'
                'export interface Group<R extends AnyOp> {\n'
                '  of<const H extends Handlers<R>>(handlers: H): H;\n'
                '  fresh(): Group<Op<"other", number>>;\n'
                '  middleware<M>(service: M): Group<R>;\n'
                '}\n'
                'export declare function make<const Ops extends readonly AnyOp[]>(...ops: Ops): Group<Ops[number]>;\n'
            ),
        },
    ),
    "primitive_intersection_callback_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import {observe} from "./library";\n'
                'observe(({ticket, single, ordinary}) => {\n'
                '    const stringOnly: string = ticket;\n'
                '    const numberOnly: number = ticket;\n'
                '    const neither: boolean = ticket;\n'
                '    const yes: number | string = ticket;\n'
                '    const wrong: boolean = single;\n'
                '    const plain: string = ordinary;\n'
                '});\n'
                'import {probe} from "./library";\n'
                'probe(({flag, order}) => { const a: number = flag; const b: boolean = order; });\n'
            ),
            "library.d.ts": (
                'import type {Ticket, Single} from "./id";\n'
                'export declare function observe(fn: (context: {ticket: Ticket, single: Single, ordinary: number}) => void): void;\n'
                'import type { Flag, Order } from "./id";\n'
                'export declare function probe(fn: (values: { flag: Flag, order: Order }) => void): void;\n'
            ),
            "id.d.ts": (
                'import type {Marked} from "./brand";\n'
                'export type Ticket = Marked<string | number, "ticket">;\n'
                'export type Single = Marked<number, "single">;\n'
                'export type Flag = Marked<boolean, "flag">;\n'
                'export type Order = Marked<number | string, "order">;\n'
            ),
            "brand.d.ts": (
                'declare const mark: unique symbol;\n'
                'export interface Marker<Tag extends string> { readonly [mark]: Tag }\n'
                'export type Marked<Domain, Tag extends string> = Domain & Marker<Tag>;\n'
            ),
        },
    ),
    "local_projected_query_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import {text, numeric, array, object} from "./lib";\n'
                'const Row = object({id:text});\n'
                'export const Table = object({rows:array(Row)});\n'
                'export type Table = typeof Table.output;\n'
                'declare const table: Table;\n'
                'table.rows.map(x=>{const wrong: number = x.id;});\n'
                'const Hidden = object({rows:array(numeric)});\n'
                'type HiddenRow = typeof Hidden.output;\n'
                'declare const hidden: HiddenRow;\n'
                'hidden.rows.map(x=>{const wrong: string = x;});\n'
                'const Rows = array(Row);\n'
                'function direct(rows: typeof Rows.output, table: typeof Table.output) {\n'
                '    rows.map(row=>{const wrong: number = row.id;});\n'
                '    table.rows.map(row=>{const wrong: number = row.id;});\n'
                '}\n'
                'const viaArrow = (items: typeof Rows.output) => items.map(row=>{const wrong: number = row.id;});\n'
                'function local() {\n'
                '    type Table = { rows: boolean[] };\n'
                '    const value = {} as Table;\n'
                '    value.rows.some(x=>{const wrong: string = x;});\n'
                '}\n'
                'declare const other: any;\n'
                'other.rows.map(value=>value);\n'
                'import {partial} from "./lib";\n'
                'const Fields = partial({kind:text});\n'
                'const Entry = object({fields:Fields});\n'
                'type Entry = typeof Entry.output;\n'
                'declare function save(record: {role:string}): void;\n'
                'function consume(records: Entry[]) {\n'
                '    for (const record of records) {\n'
                '        if (record.fields.kind !== "user" && record.fields.kind !== "admin") continue;\n'
                '        save({role:record.fields.kind});\n'
                '    }\n'
                '}\n'
                'function loose(record: Entry) {\n'
                '    save({role:record.fields.kind});\n'
                '}\n'
            ),
            "lib.d.ts": (
                'export interface Spec<T> {readonly output:T}\n'
                'export declare const text: Spec<string>;\n'
                'export declare const numeric: Spec<number>;\n'
                'export declare function array<S extends Spec<any>>(element:S): Spec<ReadonlyArray<S["output"]>>;\n'
                'export declare function object<F extends Record<string,Spec<any>>>(fields:F): Spec<{[K in keyof F]:F[K]["output"]}>;\n'
                'export declare function partial<F extends Record<string,Spec<any>>>(fields:F): Spec<{[K in keyof F]?:F[K]["output"]}>;\n'
            ),
        },
    ),
    "projected_array_method_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import { row, text, list, changed, object, to } from "./lib";\n'
                'export const Model = object({\n'
                '  checked:list(row).check(() => true),\n'
                '  converted:list(text).check(() => true).pipe(to(list(row))).check(() => true),\n'
                '  changed:changed(text).check(() => true)\n'
                '});\n'
                'export type Model = typeof Model.value;\n'
                'declare const model: Model;\n'
                'model.checked.map(row=>{const wrong:string=row.id;});\n'
                'model.converted.map(row=>{const wrong:string=row.id;});\n'
                'model.changed.map(value=>{const ok:number=value; const wrong:string=value;});\n'
                'declare const lookalike: any;\n'
                'lookalike.check(() => true).map(row => row.id);\n'
                'import { expansion } from "./lib";\n'
                'export const Expanded = object({rows:expansion(row).expand()});\n'
                'export type Expanded = typeof Expanded.value;\n'
                'declare const expanded: Expanded;\n'
                'expanded.rows.map(item => { const wrong: string = item.id; });\n'
                'import {bare} from "./lib";\n'
                'export const Count = object({rows:bare(row).verify()});\n'
                'export type Count = typeof Count.value;\n'
                'declare const count:Count;\n'
                'count.rows.some(row=>{const bad:string=row.id;return false;});\n'
                'import {union, replaced} from "./lib";\n'
                'const A = object({id:text});\n'
                'const B = object({id:text, extra:text});\n'
                'const AB = union([A,B]);\n'
                'const ABC = union([...AB.variants, A]);\n'
                'export const UnionRows = object({entries:list(ABC).check(()=>true)});\n'
                'export type UnionRows = typeof UnionRows.value;\n'
                'declare const items:UnionRows;\n'
                'items.entries.map(value=>{const wrong:number=value.id;});\n'
                'const substituted = replaced([A]);\n'
                'const changedUnion = union([...substituted.variants, B]);\n'
                'export type ChangedRow = typeof changedUnion.value;\n'
                'declare const changedRow:ChangedRow;\n'
                'const good:string|boolean = changedRow.id;\n'
            ),
            "lib.d.ts": (
                'export interface Spec<T> { readonly value: T }\n'
                'export interface Base<T, Built> extends Spec<T> {\n'
                '  readonly built: Built;\n'
                '  check(predicate: () => boolean): this["built"];\n'
                '  pipe<A>(this:A):A;\n'
                '  pipe<A,B>(this:A, fn:(self:A)=>B):B;\n'
                '}\n'
                'export interface List<E extends Spec<any>> extends Base<ReadonlyArray<E["value"]>, List<E>> {}\n'
                'export interface NumericList extends Base<readonly number[], NumericList> {}\n'
                'export interface Changed<E extends Spec<any>> extends Base<ReadonlyArray<E["value"]>, NumericList> {}\n'
                'export declare const row: Spec<{id:number}>;\n'
                'export declare const text: Spec<string>;\n'
                'export declare function list<E extends Spec<any>>(element:E): List<E>;\n'
                'export declare function changed<E extends Spec<any>>(element:E): Changed<E>;\n'
                'export declare function object<F extends Record<string,Spec<any>>>(fields:F): Spec<{[K in keyof F]:F[K]["value"]}>;\n'
                'export interface Converted<To extends Spec<any>, From extends Spec<any>> extends Base<To["value"], Converted<To, From>> {}\n'
                'export declare function to<To extends Spec<any>>(target:To): <From extends Spec<any>>(source:From) => Converted<To, From>;\n'
                'export interface Expansion<E extends Spec<any>> { result: List<E>; expand(): this["result"]; }\n'
                'export declare function expansion<E extends Spec<any>>(value:E): Expansion<E>;\n'
                'export interface Bare<E extends Spec<any>> extends Spec<readonly E["value"][]> {\n'
                '  readonly rebuilt: Bare<E>;\n'
                '  verify(): this["rebuilt"];\n'
                '}\n'
                'export declare function bare<E extends Spec<any>>(input:E): Bare<E>;\n'
                'export interface Union<S extends readonly Spec<any>[]> extends Spec<{[K in keyof S]: S[K]["value"]}[number]> {\n'
                '  readonly variants:S;\n'
                '}\n'
                'export declare function union<const S extends readonly Spec<any>[]>(variants:S):Union<S>;\n'
                'export declare function replaced<S extends readonly Spec<any>[]>(variants:S): {readonly variants:readonly [Spec<{id:boolean}>]};\n'
            ),
        },
    ),
    "tag_remapped_callback_objects": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}',
            "app.ts": (
                'import { remap } from "./registry";\n'
                'remap({\n'
                '    get: (p, { requestId }) => { const wrong: number = p.id; const bad: number = requestId; },\n'
                '    count: p => { const bad: string = p; }\n'
                '});\n'
            ),
            "registry.d.ts": (
                'export interface Op<K extends string, A> { readonly _tag: K; readonly payload: A }\n'
                'export declare function op<K extends string, A>(tag: K, value: A): Op<K,A>;\n'
                'type AnyOp = Op<string, unknown>;\n'
                'type Handler<O extends AnyOp> = (payload: O["payload"], metadata: { readonly requestId: string }) => void;\n'
                'export type Handlers<R extends AnyOp> = { [Current in R as Current["_tag"]]: Handler<Current> };\n'
                'export interface Group<R extends AnyOp> {\n'
                '  of<const H extends Handlers<R>>(handlers: H): H;\n'
                '  middleware<M>(service: M): Group<R>;\n'
                '}\n'
                'export declare function make<const Ops extends readonly AnyOp[]>(...ops: Ops): Group<Ops[number]>;\n'
                'export interface Concrete { "get": (payload: {id: string}, metadata: {requestId: string}) => void; "count": (payload: number) => void }\n'
                'export declare function concrete(handlers: Concrete): void;\n'
                'export declare function constrain<H extends Concrete>(handlers: H): H;\n'
                'export declare function remap(handlers: Handlers<Op<"get",{id:string}> | Op<"count",number>>): void;\n'
            ),
        },
    ),
    "computed_symbol_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2015","strict":true},"files":["main.ts"]}',
            "main.ts": """\
const key = Symbol();
interface Handlers {
    [Symbol.iterator]: (s: string) => string;
    [key](n: number): number;
}
const good: Handlers = { [Symbol.iterator]: s => s, [key]: n => n };
const bad: Handlers = {
    [Symbol.iterator]: s => s.toFixed(),
    [key]: n => n.toUpperCase(),
};
const indexed: { [k: symbol]: (x: number) => number } = { [key]: x => x.toUpperCase() };
interface Generic<T, U> { [Symbol.unscopables](x: T): U; }
declare function apply<T, U>(value: T, config: Generic<T, U>): U;
apply("", { [Symbol.unscopables]: s => s.length });
apply("", { [Symbol.unscopables]: s => s.toFixed() });
apply(1, { [Symbol.unscopables]: n => n.toUpperCase() });
""",
        },
    ),
    "computed_constant_callback_keys": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}',
            "registry.d.ts": (
                'export interface Handlers { "items.list": (p: { name: string }, opts: { id: number }) => void; "item.count": (p: number) => void }\n'
                'export declare function install(handlers: Handlers): void;\n'
            ),
            "keys.ts": (
                'export const names = { list: "items.list", count: "item.count" } as const;\n'
                'export const wide = { list: "items.list" };\n'
            ),
            "app.ts": (
                'import {names, wide} from "./keys";\n'
                'import {install} from "./registry";\n'
                'const local = { get: "items.list", count: "item.count" } as const;\n'
                'install({ [names.list]: (object, {id}) => { const bad: boolean = object.name; const wrong: string = id; }, [names.count]: n => { const wrong: string = n; } });\n'
                'install({ [local.get]: object => { const wrong: number = object.name; }, ["item.count"]: n => { const wrong: string = n; } });\n'
                'install({ "items.list": () => {}, "item.count": () => {}, [wide.list]: missing => missing });\n'
                'function shadow(names: {list: string}) {\n'
                '  install({ "items.list": () => {}, "item.count": () => {}, [names.list]: missing => missing });\n'
                '}\n'
            ),
        },
    ),
    "generic_container_reader_hook": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}',
            "store.d.ts": (
                'export = Containers;\n'
                'declare namespace Containers {\n'
                '  interface Store<T> { readonly current: T }\n'
                '  function make<T>(value: T): Store<T>;\n'
                '  function read<T>(object: Store<T>): T;\n'
                '  interface Empty<T> { readonly brand: string }\n'
                '  function makeEmpty<T>(value: T): Empty<T>;\n'
                '  function readEmpty<T>(object: Empty<T>): T;\n'
                '  function erase<T>(object: Store<T>): any;\n'
                '}\n'
            ),
            "group.d.ts": (
                'export interface Group<T> { readonly id: string; readonly members: readonly T[] }\n'
                'export declare function group<T>(items: readonly T[]): readonly Group<T>[];\n'
                'export declare function key(): string;\n'
                'export declare function maybeKey(): string | undefined;\n'
            ),
            "model.ts": (
                'import { group } from "./group";\n'
                'import { make, read, makeEmpty, readEmpty, erase } from "./store";\n'
                'const state = make<{ readonly targets: readonly { readonly id: string }[]; readonly token: string; readonly labels: number[]; readonly groups: ReturnType<typeof group> } | null>(null);\n'
                'export function useState() {\n'
                '  const value = read(state);\n'
                '  if (value === null) throw new Error("not set");\n'
                '  return value;\n'
                '}\n'
                'const phantom = makeEmpty<{ links: string[] }>({ links: [] });\n'
                'export const useEmpty = () => readEmpty(phantom);\n'
                'export function useMaybe() { return read(state); }\n'
                'export function useLoose() { return erase(state); }\n'
            ),
            "app.ts": (
                'import { useState, useEmpty, useMaybe, useLoose } from "./model";\n'
                'const { targets, labels } = useState();\n'
                'targets.some(entry => { const wrong: number = entry.id; return true; });\n'
                'labels.map(value => { const wrong: string = value; });\n'
                'const direct = useState();\n'
                'direct.targets.find(row => { const wrong: number = row.id; return true; });\n'
                'const phantom = useEmpty();\n'
                'phantom.links.map(value => { const wrong: number = value; });\n'
                'useMaybe().targets.some(row => { const wrong: number = row.id; return true; });\n'
                'useLoose().labels.map(value => value);\n'
                'direct.groups.find(group => { const wrong: number = group.id; return true; });\n'
                'import { key, maybeKey } from "./group";\n'
                'export function guarded() {\n'
                '  const model = useMaybe();\n'
                '  const definite = key();\n'
                '  const maybe = maybeKey();\n'
                '  if (model?.token === definite) model.targets;\n'
                '  if (model?.token === maybe) model.targets;\n'
                '}\n'
            ),
        },
    ),
    "instantiated_parameters_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            'tsconfig.json': '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["app.ts"]}',
            'task.d.ts': (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'type Body = { <A, Args extends any[]>(cb: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };\n'
                'export declare const trace: Body & { (name: string): Body; };\n'
                'export declare function erase<Input>(cb: Input): (options: any) => void;\n'
            ),
            'api.ts': (
                'import { trace, erase } from "./task";\n'
                'export const send = <A>(options: Parameters<typeof perform<A>>[0]) => perform(options);\n'
                'const perform = trace(function* <A>(options: {\n'
                '  readonly url: (baseUrl: string) => string;\n'
                '  readonly request: (context: { readonly client: number; readonly headers: string }) => A;\n'
                '}): Generator<never, A, unknown> { return options.request({ client: 1, headers: "" }); });\n'
                'export const dispatch = <A>(options: Parameters<typeof direct<A>>[0]) => direct(options);\n'
                'declare function direct<A>(options: { readonly prepare: (id: number) => A }): A;\n'
                'export const unchanged = (input: Parameters<typeof local>[0]) => local(input);\n'
                'const local = (input: { readonly run: (flag: boolean) => void }) => input.run(true);\n'
                'export const unchecked = (input: Parameters<typeof opaque>[0]) => opaque(input);\n'
                'const opaque = erase((input: { readonly run: (flag: boolean) => void }) => input.run(true));\n'
            ),
            'app.ts': (
                'import { send, dispatch, unchanged, unchecked } from "./api";\n'
                'send({\n'
                '  url: baseUrl => { const wrong: number = baseUrl; return baseUrl; },\n'
                '  request: ({ client, headers }) => { const a: string = client; const b: number = headers; return client; }\n'
                '});\n'
                'dispatch({ prepare: id => { const wrong: string = id; return id; } });\n'
                'unchanged({ run: flag => { const wrong: string = flag; } });\n'
                'unchecked({ run: flag => flag });\n'
            ),
        },
    ),
    "typed_properties_of_delegated_generators": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import {gen,unrelated} from "./runtime";\n'
                'import {readStore} from "./runtime";\n'
                'const readItem = () => gen(function* () {\n'
                '    const store = yield* readStore();\n'
                '    const result = store.items.get("key");\n'
                '    return result!;\n'
                '});\n'
                'function* consume() {\n'
                '    const item = yield* readItem();\n'
                '    item.entries.map(row => { const bad: number = row.id; });\n'
                '}\n'
                'interface Entry { id: string }\n'
                'function* test() {\n'
                '    const direct = yield* gen(function* () { const entries: Entry[]=[]; return {entries}; });\n'
                '    direct.entries.find(e=>{ const wrong:number=e.id; return true; });\n'
                '    const build = (key: string) => gen(function* () { const entries: Entry[]=[]; return {entries}; });\n'
                '    const harness = yield* build("x");\n'
                '    harness.entries.find(e=>{ const wrong:number=e.id; return true; });\n'
                '    let refreshed = yield* build("before");\n'
                + '    if (Math.random() > 0.5) refreshed = yield* build("after");\n' * 12
                + '    refreshed.entries.map(e=>{ const wrong:number=e.id; });\n'
                '    const task = build("x");\n'
                '    const selected = yield* task;\n'
                '    selected.entries.some(e=>{ const wrong:number=e.id; return true; });\n'
                '    const unknown = yield* unrelated(function* () { const entries: Entry[]=[]; return {entries}; });\n'
                '    unknown.entries.some(e=>e.id);\n'
                '}\n'
                'import {stop, fallback} from "./runtime";\n'
                'function* branching(flag: boolean) {\n'
                '    const build = () => gen(function* () {\n'
                '        if (flag) return yield* stop("halt");\n'
                '        const entries: Entry[] = [];\n'
                '        return { entries };\n'
                '    });\n'
                '    const result = yield* build();\n'
                '    result.entries.some(entry => { const bad:number = entry.id; return true; });\n'
                '    const mixed = yield* gen(function* () {\n'
                '        if (flag) return yield* fallback();\n'
                '        const entries: Entry[] = [];\n'
                '        return { entries };\n'
                '    });\n'
                '    mixed.entries.find(entry => entry);\n'
                '    const polled = yield* gen(function* () {\n'
                '        for (let i = 0; i < 2; i++) {\n'
                '            const entries: Entry[] = [];\n'
                '            if (flag) return { entries };\n'
                '        }\n'
                '        return yield* stop("timeout");\n'
                '    });\n'
                '    polled.entries.some(entry => { const bad:number = entry.id; return true; });\n'
                '    const uncertain = yield* gen(function* () {\n'
                '        if (flag) { const entries: Entry[] = []; return { entries }; }\n'
                '        return yield* fallback();\n'
                '    });\n'
                '    uncertain.entries.find(entry => entry);\n'
                '}\n'
            ),
            "runtime.d.ts": (
                'export interface Task<T> { [Symbol.iterator](): Generator<never, T> }\n'
                'export declare function gen<A>(f: () => Generator<never, A, unknown>): Task<A>;\n'
                'export declare function unrelated<A>(f: () => Generator<never, A, unknown>): Task<any>;\n'
                'export declare function readStore(): Task<{items: ReadonlyMap<string, {entries: {id:string}[]}>}>;\n'
                'export declare const stop: (message: string) => Task<never>;\n'
                'export declare const fallback: () => Task<{entries:any}>;\n'
            ),
        },
    ),
    "exported_generator_callback_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},"files":["app.ts"]}'
            ),
            "app.ts": (
                'import {direct,named,unknown} from "./service";\n'
                'function* test() {\n'
                '    const first = yield* direct();\n'
                '    first.find(e=>{ const bad: number = e.id; return true; });\n'
                '    const second = yield* named("x");\n'
                '    second.some(e=>{ const bad: number = e.id; return true; });\n'
                '    const any = yield* unknown();\n'
                '    any.find(e=>e);\n'
                '}\n'
            ),
            "service.ts": (
                'import {trace,other} from "./api";\n'
                'interface Entry { id: string }\n'
                'export const direct = trace(function* (): Generator<never,ReadonlyArray<Entry>> {return [];});\n'
                'export const named = trace("entries")(function* (kind:string): trace.Result<ReadonlyArray<Entry>> {return [];});\n'
                'export const unknown = other(function* ():Generator<never, ReadonlyArray<Entry>>{return [];});\n'
            ),
            "api.d.ts": (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'type Body = { <A, Args extends any[]>(fn: (...args:Args) => Generator<never, A, unknown> | Task<A>): (...args:Args) => Task<A> };\n'
                'export declare const trace: Body & { (name: string): Body };\n'
                'export declare namespace trace { type Result<A> = Generator<never, A, unknown>; }\n'
                'export declare function other<A, Args extends any[]>(cb: (...args:Args) => Generator<never, A, unknown>): (...args:Args)=>Task<any>;\n'
            ),
        },
    ),
    "instantiated_generic_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts"]}\n',
            "types.ts": (
                'export interface Pair<K,V> { key: K; value: V; }\n'
                'export type Box<T> = { readonly items: T };\n'
            ),
            "main.ts": (
                'import type * as Types from "./types";\n'
                'import type { Box } from "./types";\n'
                'declare namespace Local { interface Pair<K,V> { value: V; } }\n'
                'export function local(pair: Local.Pair<boolean,number>) { const wrong: string = pair.value; }\n'
                'export function all(box: Box<"on"|"off">): number {\n'
                '  switch (box.items) { case "on": return 1; case "off": return 0; }\n'
                '}\n'
                'export function partial(box: Box<"on"|"off">): number {\n'
                '  switch (box.items) { case "on": return 1; }\n'
                '}\n'
                'export function read(pair: Types.Pair<number, string>, box: Box<number[]>) {\n'
                '  const key: number = pair.key;\n'
                '  const wrongKey: string = pair["key"];\n'
                '  const wrongValue: boolean = pair.value;\n'
                '  box.items.forEach(item => { const wrong: string = item; });\n'
                '}\n'
            ),
        },
    ),
    "imported_generic_callable_aliases": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","noEmit":true},"files":["main.ts"]}\n',
            "kit.ts": (
                'export interface Component<P = {}> {\n'
                '  (props: P): any;\n'
                '  debugName?: string;\n'
                '}\n'
                'export type FC<P = {}> = Component<P>;\n'
                'export type Decorated<P> = FC<P>;\n'
                'export interface Pair<A, B> { (a: A, b: B): unknown; }\n'
                'export type Flip<X, Y> = Pair<Y, X>;\n'
            ),
            "main.ts": (
                'import * as Kit from "./kit";\n'
                'import type { FC, Component } from "./kit";\n'
                'type Item = {count: number; label?: string};\n'
                'type Icon = Kit.FC<Item>;\n'
                'export const direct: Component<Item> = x => {const wrong: string = x.count;};\n'
                'export const inline: FC<Item> = x => {const wrong: string = x.count;};\n'
                'export const qualified: Kit.FC<Item> = x => {const wrong: string = x.count;};\n'
                'export const via: Icon = x => {const wrong: string = x.count;};\n'
                'export const chained: Kit.Decorated<Item> = x => {const wrong: string = x.count;};\n'
                'export const flipped: Kit.Flip<string, number> = (a,b) => { const bad: boolean = a; const wrong: number = b; };\n'
                'export const optional: Icon = props => { const wrong: number = props.label!; };\n'
                'export const explicit = (props: Item) => { const wrong: boolean = props.label!; };\n'
            ),
        },
    ),
    "contextual_object_returns_and_record_unions": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","noEmit":true},"files":["main.ts"]}\n',
            "service.ts": 'export interface Api { readonly Service: { readonly onRead: (name: string) => void }; }\n',
            "main.ts": (
                'import * as Service from "./service";\n'
                'declare function wrap(options: { wrap: (api: Service.Api["Service"]) => Service.Api["Service"] }): void;\n'
                'wrap({ wrap: api => ({ ...api, onRead: handler => { const wrong: number = handler; } }) });\n'
                'wrap({ wrap: api => { return { ...api, onRead: handler => { const wrong: boolean = handler; } }; } });\n'
                'const plain = () => ({ onRead: value => value });\n'
                'type Environment = Readonly<Record<string,string>>;\n'
                'declare function options(input: {env: Environment | ((run: number) => Environment)}): void;\n'
                'options({env: run => { const wrong: string = run; return {}; }});\n'
            ),
        },
    ),
    "forwarded_generic_object_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}'
            ),
            "lib.d.ts": (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'type Body = { <A, Args extends any[]>(cb: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };\n'
                'export declare const trace: Body & { (name: string): Body; };\n'
                'export declare const erase: (body: (...args: any[]) => any) => (...args: any[]) => any;\n'
            ),
            "model.ts": (
                'import { trace, erase } from "./lib";\n'
                'export const managed = trace("managed")(function* <T>(input: {\n'
                '  initial: T;\n'
                '  compare: (a: T, b: T) => boolean;\n'
                '  enrich?: (ctx: { snapshot: {id: string}; send: (value: number) => void; }) => void;\n'
                '}) { return input.initial; });\n'
                'export const loose = erase(function* <T>(arg: {initial: T; compare: (x: T) => void}) { return arg.initial; });\n'
            ),
            "main.ts": (
                'import { managed, loose } from "./model";\n'
                'managed({ initial: 1, compare: (a, b) => a === b, enrich: ({snapshot, send}) => {\n'
                '  const wrong: number = snapshot.id;\n'
                '  send(12);\n'
                '} });\n'
                'managed<string>({ initial: "x", compare: (a, b) => a === b });\n'
                'loose({ initial: 1, compare: x => true });\n'
            ),
        },
    ),
    "array_callbacks_from_finite_object_index": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "keys.ts": 'export type Theme = "day" | "night";\n',
            "main.ts": (
                'import type { Theme } from "./keys";\n'
                'const palettes = {\n'
                '  day: { colors: ["lime", "blue"] }, night: { colors: ["red", "pink"] }, external: { colors: false }\n'
                '} as const;\n'
                'const levels = { day: [1], night: [2], unused: false };\n'
                'function draw(theme: Theme) {\n'
                '  const palette = palettes[theme];\n'
                '  palette.colors.map((color, index) => { const wrong: number = color; const bad: boolean = index; });\n'
                '  levels[theme].map(value => { const bad: string = value; });\n'
                '}\n'
                'type Local = "day" | "night";\n'
                'function local(key: Local) { palettes[key]["colors"].map(v => { const bad: boolean = v; }); }\n'
                'function mixed(key: Local) {\n'
                '  const values = { day: ["a"], night: [2] };\n'
                '  values[key].map(v => { const bad: boolean = v; });\n'
                '}\n'
                'function numeric(key: 1 | 2) {\n'
                '  const groups = { 1: { ids: [1] }, 2: { ids: [2] }, 3: {} } as const;\n'
                '  groups[key].ids.map(n => { const bad: string = n; });\n'
                '}\n'
                'function wide(key: string) {\n'
                '  palettes[key].colors.map(v => v);\n'
                '}\n'
                'function shadow<Theme extends string>(key: Theme) {\n'
                '  palettes[key].colors.map(v => v);\n'
                '}\n'
                'function badRow(key: Local, invalid: any) {\n'
                '  const groups = { day: { ids: invalid }, night: { ids: [1] } };\n'
                '  groups[key].ids.map(value => value);\n'
                '}\n'
                'function readonlyMethods(key: Theme) {\n'
                '  palettes[key].colors.sort((a,b) => a.localeCompare(b));\n'
                '}\n'
                'function narrowed(s: string) {\n'
                '  if (s === "day") return palettes[s].colors;\n'
                '  switch (s) { case "night": return palettes[s].colors; }\n'
                '}\n'
                'function constrainedTheme<K extends Theme>(key: K) {\n'
                '  palettes[key].colors.map(color => { const bad: number = color; });\n'
                '}\n'
                'function unrestricted<K>(key: K) { return palettes[key]; }\n'
                'function branch(key: Theme) {\n'
                '  const flags = { day: [1], night: ["blue"] };\n'
                '  if (key === "day") {\n'
                '    flags[key].map(value => { const ok: number = value; const bad: string = value; });\n'
                '  } else {\n'
                '    flags[key].map(value => { const ok: string = value; const bad: number = value; });\n'
                '  }\n'
                '}\n'
                'function switched(key: Theme) {\n'
                '  const flags = { day: [1], night: ["blue"] };\n'
                '  switch (key) {\n'
                '    case "day": return flags[key].map(v => { const ok: number = v; const bad: string = v; });\n'
                '    default: return flags[key].map(v => { const ok: string = v; const bad: number = v; });\n'
                '  }\n'
                '}\n'
                'const sets = { local: [{ id: 0, label: "A" }], remote: [{ id: 1, label: "B" }] };\n'
                'export function items(key: keyof typeof sets) {\n'
                '  return sets[key].map(x => { const wrong: boolean = x.id; return x.label; });\n'
                '}\n'
                'export function names(key: "local" | "remote") {\n'
                '  return sets[key].map(x => { const wrong: boolean = x.id; return x.label; });\n'
                '}\n'
            ),
        },
    ),
    "typed_array_callback_receivers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "views.ts": 'export type Bytes = Uint8Array;\n',
            "main.ts": (
                'import type { Bytes } from "./views";\n'
                'function scan(bytes: Bytes, words: BigInt64Array) {\n'
                '  const bounded = bytes.subarray(0, 16);\n'
                '  bounded.some((byte, i) => { const bad: string = byte; const ix: boolean = i; return byte === 0; });\n'
                '  words.map(n => { const bad: number = n; return n; }).filter(n => { const bad: string = n; return true; });\n'
                '  new Float32Array(4).sort((a, b) => { const bad: boolean = b; return a - b; });\n'
                '  Uint32Array.from([1, 2]).reduce((sum, v) => { const bad: string = v; return sum + v; }, 0);\n'
                '  bounded.map((v, i, view) => { view.subarray(i).some(x => { const bad: string = x; return true; }); return v; });\n'
                '  bounded.map(v => "wrong");\n'
                '}\n'
                'function shadow(Uint8Array: any) { new Uint8Array(3).filter(x => true); }\n'
                'function local() { type Int8Array = any; const view = {} as Int8Array; view.some(x => true); }\n'
            ),
        },
    ),
    "exported_generator_store_members": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}',
            "task.d.ts": (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'type Wrapper = { <A, Args extends any[]>(cb: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };\n'
                'export declare const wrap: Wrapper & { (name: string): Wrapper };\n'
            ),
            "store.ts": (
                'import { wrap, type Task } from "./task";\n'
                'interface Doc { version: number; entries: { id: string }[] }\n'
                'interface Store { read: Task<Doc>; update: (fn: (doc: Doc) => Doc) => void }\n'
                'declare const read: Store["read"], update: Store["update"];\n'
                'interface StoreContract { read: Task<{ version: number }>; update: Store["update"] }\n'
                'export const make = wrap("store")(function* () { return { read, update } satisfies StoreContract; });\n'
                'export const select = wrap(function* (read: Task<number>) { return { read }; });\n'
            ),
            "main.ts": (
                'import { make, select } from "./store";\n'
                'import type { Task } from "./task";\n'
                'declare const input: Task<number>;\n'
                'function* use() {\n'
                '  const store = yield* make();\n'
                '  store.update(doc => { const wrong: string = doc.version; return doc; });\n'
                '  const doc = yield* store["read"];\n'
                '  doc.entries.map(entry => { const wrong: number = entry.id; });\n'
                '  const other = yield* select(input);\n'
                '  const wrong: boolean = yield* other.read;\n'
                '}\n'
            ),
        },
    ),
    "local_forwarded_generator_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}',
            "task.d.ts": (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'export declare function gen<A>(body: () => Generator<never, A, unknown>): Task<A>;\n'
                'export declare function fail(): Task<never>;\n'
                'export interface Rows { rows: ReadonlyArray<{ label: string }>; }\n'
            ),
            "main.ts": (
                'import { gen, fail, type Rows } from "./task";\n'
                'export function* use(stop: boolean) {\n'
                '  const load = () => gen(function* () {\n'
                '    if (stop) return yield* fail();\n'
                '    let result: Rows;\n'
                '    result = { rows: [{ label: "value" }] };\n'
                '    return result;\n'
                '  });\n'
                '  const result = yield* load();\n'
                '  result.rows.map(row => { const wrong: number = row.label; });\n'
                '  let mutable = yield* load();\n'
                '  if (!mutable) return;\n'
                '  mutable.rows.map(row => { const wrong: number = row.label; });\n'
                '  mutable = yield* load();\n'
                '  return mutable.rows.map(row => { const wrong: boolean = row.label; return row.label; });\n'
                '}\n'
            ),
        },
    ),
    "cycled_delegated_template_signature": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "service.d.ts": (
                'import type { TagBase } from "./tag";\n'
                'export interface Marker { readonly active: boolean; }\n'
                'interface LocalTagger extends TagBase { readonly label: string; }\n'
                'interface Carrier<T> { [Symbol.iterator](): Generator<never, T, unknown>; }\n'
                'export declare const service: Carrier<LocalTagger>;\n'
            ),
            "tag.d.ts": (
                'import type { Marker } from "./service";\n'
                'export interface TagBase {\n'
                '    <T>(strings: TemplateStringsArray): Generator<never, ReadonlyArray<T>, unknown>;\n'
                '    readonly info?: Marker;\n'
                '}\n'
            ),
            "main.ts": (
                'import type { TagBase } from "./tag";\n'
                'import { service } from "./service";\n'
                'export type ImportedTag = TagBase;\n'
                'export function* use() {\n'
                '    const query = yield* service;\n'
                '    const rows = yield* query<{ label: string }>`labels`;\n'
                '    rows.map(row => { const wrong: number = row.label; return row.label; });\n'
                '}\n'
            ),
        },
    ),
    "declared_array_through_awaited_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "rows.ts": """\
export interface Row<T> { value: T }
export class Rows<T> { items: Row<T>[] = []; }
""",
            "api.ts": """\
import type { Rows } from "./rows";
interface Builder { load(): Promise<Rows<string>> }
interface Driver { createBuilder(): Builder }
export class Session {
    constructor(public driver: Driver) {}
}
""",
            "main.ts": """\
import type { Session } from "./api";
import type { Rows } from "./rows";
export async function inspect(session: Session) {
    const result = await session.driver.createBuilder().load();
    result.items.map(row => { const wrong: number = row.value; });
    const labels = result.items.map(row => row.value);
    labels.sort((a, b) => {
        const wrong: number = a;
        return a.localeCompare(b);
    });
}
export function direct(result: Rows<string>) {
    result.items.forEach(row => { const wrong: number = row.value; });
}
""",
        },
    ),
    "declared_builder_callback_constraint": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.ts": """\
interface Options<Context> {
    formatter?: (input: { context: Context; message: string }) => string;
}
export declare class Builder<Context> {
    create<Config extends Partial<Options<Context>>>(config: Config): void;
}
export declare const builder: Builder<{ label: string }>;
export type Transformer = { input: unknown } | { convert(value: number): string };
""",
            "main.ts": """\
import { builder, type Transformer } from "./api";
builder.create({
    formatter: input => {
        const wrong: number = input.context.label;
        return input.message;
    },
});
const transformer: Transformer = {
    convert: count => {
        const wrong: string = count;
        return count.toString();
    },
};
""",
        },
    ),
    "declared_callable_overload_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "contracts.ts": """\
import type { Options } from "./options";
interface Suite<Row> {
    (name: string, run: (input: { row: Row }) => void): void;
    (name: string, settings: { skip: boolean }, run: (input: { row: Row }) => void): void;
}
export declare const suite: Suite<string>;
export declare function register(name: string, options?: Options): void;
export declare function register(name: string, callback?: (value: string) => string, options?: Options): void;
""",
            "options.ts": "export interface Options { skip?: boolean; label?: string }\n",
            "main.ts": """\
import { register, suite } from "./contracts";
suite("short", ({ row }) => { const wrong: number = row; });
suite("long", { skip: true }, ({ row }) => { const wrong: number = row; });
register("setup", value => { const wrong: number = value; return value; });
register("disabled", { skip: true });
""",
        },
    ),
    "recover_orphan_compound_assignments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","noEmit":true},'
                '"files":["arrows.ts","statements.ts","super.ts","valid.ts"]}',
            "arrows.ts": """\
let rhs = 2;
() => {} **= rhs;
() => {}
*= rhs;
() => {} += ;
const next = ;
""",
            "statements.ts": """\
{ label: 0 } *= 2;
function declaration() {} += 3;
function nested() {
    { let value = 0; } ??= 4;
    { 0; } <<= 1;
    { 0; } **= ;
}
const following = ;
""",
            "super.ts": """\
class Parent {}
class Child extends Parent {
    constructor() { super(); super *= 2; }
    method() { super **= 3; }
}
""",
            "valid.ts": """\
export {};
let total = 1;
total += 2;
total <<= 1;
total >>>= 1;
const arrow = () => total;
class Parent { get n() { return 1; } set n(value: number) {} }
class Child extends Parent { method() { super.n += arrow(); } }
/=foo/;
""",
        },
    ),
    "recover_incomplete_import_type_options": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true},'
                '"files":["asserted.ts","control.ts","decorated.ts","expression.ts","query.ts","same-offset.ts","typed.ts"]}',
            "decorated.ts": '@<[[import(Unknown,\r\n',
            "asserted.ts": 'const value = <import("module", /* space before EOF */\n',
            "typed.ts": 'type MissingOptions = import("module",\n',
            "query.ts": 'type MissingAttributes = typeof import("module", { with:\n',
            "same-offset.ts": '<import("module",',
            "expression.ts": 'import("module",\n',
            "control.ts": '@<number>0;\nconst value2: string = 123;\n',
        },
    ),
    "import_type_resolution_mode": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"module":"preserve","moduleResolution":"bundler"},'
                '"files":["main.ts"]}'
            ),
            "node_modules/dual/package.json": '{"exports":{"import":"./import.d.ts","require":"./require.d.ts"}}',
            "node_modules/dual/import.d.ts": "export type Value = string;\n",
            "node_modules/dual/require.d.ts": "export type Value = number;\n",
            "main.ts": """\
type ESM = import("dual", { with: { "resolution-mode": "import" } }).Value;
type CJS = import("dual", { with: { "resolution-mode": "require" } }).Value;
const fromImport: ESM = "ready";
const fromRequire: CJS = 1;
const wrong: CJS = "ready";
""",
        },
    ),
    "declaration_bundle_directive_and_ambient_enum": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"skipLibCheck":true},"files":["main.ts","ambient.d.ts"]}',
            "flags.d.ts": "'use client';\nexport declare const label: string;\n",
            "ambient.d.ts": """\
declare module "status-source" {
    export enum Status { Ready = "ready", Waiting = "waiting" }
    export namespace Details {
        export const enum Reason { Manual, Automatic = 7 }
    }
    export function explain(value: Status): string;
}
""",
            "main.ts": """\
import { label } from "./flags";
import { Details, Status, explain } from "status-source";
const reason: number = Details.Reason.Manual;
const text: string = explain(Status.Ready);
const wrong: number = label;
""",
        },
    ),
    "declared_callable_interfaces_with_json": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"target":"ES2022","resolveJsonModule":true},'
                '"files":["main.ts","contracts.ts","data.json","namespace.d.ts","tail.ts"]}'
            ),
            "data.json": "{}\n",
            "tail.ts": "export {};\n",
            "contracts.ts": """\
export interface Base<T> {
    (request: { name: T; record: { status: T } }, reply: (status: number) => void): void;
}
export interface Handler<T = string> extends Base<T> {}
export declare function register<T>(handler: Handler<T>): void;
interface Rows<T> { (input: { items: { value: T }[] }): void }
export declare function registerRows<T>(handler: Rows<T>): void;
""",
            "namespace.d.ts": """\
import type { Base } from "./contracts";
declare namespace Middleware {
    interface Handler extends Base<string> {}
}
export = Middleware;
""",
            "main.ts": """\
import * as Contracts from "./contracts";
import type Middleware from "./namespace";
export function build(): Contracts.Handler {
    return (request, reply) => {
        const wrong: number = request.name;
        reply(200);
    }
}
export const short = (): Middleware.Handler => (request, reply) => {
    const wrong: number = request.record.status;
    reply(200);
};
Contracts.register<string>(({ name, record: { status } }, reply) => {
    const first: number = name;
    const second: number = status;
    reply(200);
});
Contracts.registerRows<string>(({ items: rows }) => {
    rows.map(({ value }) => {
        const wrong: number = value;
    });
});
""",
        },
    ),
    "wrapped_generator_array_receiver": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}',
            "lib.d.ts": (
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A>; }\n'
                'type Body = { <A, Args extends any[]>(cb: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };\n'
                'export declare const trace: Body & { (name: string): Body; };\n'
                'export declare function unrelated<A, Args extends any[]>(cb: (...args: Args) => Generator<never, A, unknown>): (...args: Args) => Task<any>;\n'
                'export declare const files: Task<{ read(path: string): Task<string> }>;\n'
                'export declare function halt(message: string): Task<never>;\n'
            ),
            "main.ts": (
                'import { trace, unrelated } from "./lib";\n'
                'const getNames = trace("read")(function* (name: string) { return [name, "other"]; });\n'
                'const getScores = trace(function* () { return [4, 8]; });\n'
                'import { halt } from "./lib";\n'
                'const poll = trace("poll")(function* (ready: boolean) {\n'
                '  if (ready) return ["ready"];\n'
                '  return yield* halt("timeout");\n'
                '});\n'
                'const unchecked = unrelated(function* () { return ["one"]; });\n'
                'function* consume() {\n'
                '  const names = yield* getNames("one");\n'
                '  names.map(name => { const wrong: number = name; });\n'
                '  (yield* getScores()).some(score => { const wrong: string = score; return true; });\n'
                '  (yield* poll(true)).find(item => { const wrong: number = item; return true; });\n'
                '  (yield* unchecked()).find(value => true);\n'
                '}\n'
                'import { files } from "./lib";\n'
                'const list = trace("list")(function* (path: string) {\n'
                '  const fs = yield* files;\n'
                '  return (yield* fs.read(path)).trim().split(",").filter(x => !!x).map(x => x);\n'
                '});\n'
                'function* consumeLines() {\n'
                '  (yield* list("input")).find(value => { const wrong: boolean = value; return true; });\n'
                '}\n'
                'const make = trace(function* () {\n'
                '  const next = (pred: (e: { id: string }) => boolean) => pred({ id: "x" });\n'
                '  return { next };\n'
                '});\n'
                'const unknownMethods = unrelated(function* () { return { next: (pred: (e: number) => boolean) => pred(1) }; });\n'
                'function* use() {\n'
                '  const { next: take } = yield* make();\n'
                '  take(e => { const wrong: number = e.id; return true; });\n'
                '  take();\n'
                '  const { next: other } = yield* unknownMethods();\n'
                '  other(e => true);\n'
                '}\n'
                'const handler = (cb: (x: string) => boolean) => cb("ok");\n'
                'const forwarded = trace(function* (handler: any) { return { handler }; });\n'
                'function* unknownParameter() {\n'
                '  const {handler: test} = yield* forwarded(1);\n'
                '  test(x => true);\n'
                '}\n'
                'function* shadowed() {\n'
                '  const { next } = yield* make();\n'
                '  const shadow = (next: any) => next(x => true);\n'
                '}\n'
            ),
        },
    ),
    "returned_table_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "toolkit.d.ts":
                'declare namespace Suite {\n'
                '    interface Action<R, Args extends Array<any>> { (...args: Args): R; }\n'
                '    interface Tester<Parent> {\n'
                '        each: <T>(rows: ReadonlyArray<T>) => <R>(name: string, run: Action<R, [T, Parent]>, options?: unknown) => void;\n'
                '    }\n'
                '    interface Base<Parent = {}> { effect: Suite.Tester<Parent>; }\n'
                '    interface Methods<Parent = {}> extends Base<Parent> {}\n'
                '}\n'
                'export declare const it: Suite.Methods;\n'
                'export declare function rows<T>(items: T[]): (run: (value: T) => void) => void;\n'
                'export declare function unlinked<T>(items: T[]): (run: (...args: any[]) => void) => void;\n',
            "main.ts":
                'import { it, rows as table, unlinked } from "./toolkit";\n'
                'it.effect.each([1, 2])("example", count => { const bad: string = count; });\n'
                'const rows: readonly { id: string }[] = [{ id: "yes" }];\n'
                'it.effect.each(rows)("row", ({ id }) => { const bad: number = id; });\n'
                'it.effect.each([{ id: "yes" }])("row", ({ id }) => { const bad: number = id; });\n'
                'table([{ id: "yes" }, { id: "no" }])(row => { const bad: number = row.id; });\n'
                'unlinked([1, 2])(row => { const ok: string = row; });\n',
        },
    ),
    "iterator_inferred_callable_argument": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "iterator.d.ts": (
                'export interface Task<out A> { readonly result:A; [Symbol.iterator](): TaskIterator<Task<A>> }\n'
                'type Success<T> = T extends Task<infer S> ? S : never;\n'
                'export interface TaskIterator<T extends Task<any>> { next(...args:readonly any[]): IteratorResult<T,Success<T>> }\n'
            ),
            "api.d.ts": (
                'import type {Task,TaskIterator} from "./iterator";\n'
                'export interface Key<Id, S> extends Task<S> { readonly id:Id }\n'
                'export interface Ref<S> extends Key<never, S> { [Symbol.iterator](): TaskIterator<Ref<S>> }\n'
                'export declare const reference: <S>(name: string, options: { defaultValue: () => S }) => Ref<S>;\n'
                'export type Deferred<T> = [T][T extends any ? 0 : never];\n'
                'export declare const provide: {\n'
                '    <I,S>(key:Key<I,S>): (implementation:S) => void;\n'
                '    <I,S>(key:Key<I,S>, implementation:S): void;\n'
                '};\n'
                'export declare function set<I,S>(key:Key<I,S>, implementation:Deferred<S>): void;\n'
                'export declare function loose<I,S,T>(key:Key<I,S>, implementation:T): void;\n'
                'export declare function partial<I,S>(key:Key<I,S>, implementation:Partial<S>):void;\n'
            ),
            "model.ts": (
                'import {reference,type Key} from "./api";\n'
                'type Handler=(command:string, options:{count:number}, flag:boolean)=>string;\n'
                'declare const fallback: Handler;\n'
                'export const resolver=reference<Handler>("resolver",{defaultValue:()=>fallback});\n'
                'export declare const label:Key<"label", (text:string) => void>;\n'
            ),
            "main.ts": (
                'import {provide,set,loose,partial} from "./api";\n'
                'import {resolver,label} from "./model";\n'
                'provide(resolver,(command,opts,flag)=>{const wrong:number=command;const count:string=opts.count;const active:number=flag;return command;});\n'
                'provide(resolver)((cmd,opts)=>{const wrong:string=opts.count;return cmd;});\n'
                'set(resolver,(cmd,opts)=>{const wrong:number=cmd;return cmd;});\n'
                'loose(resolver,untyped=>untyped);\n'
                'partial(resolver,unknown=>unknown);\n'
                'provide(label,text=>{const wrong:number=text;});\n'
            ),
        },
    ),
    "iterator_inferred_object_argument": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "types.d.ts":
                'export interface Key<I, S> { readonly id: I; [Symbol.iterator](): Generator<unknown, S>; }\n'
                'export type Delay<A> = [A][A extends any ? 0 : never];\n'
                'export type Flatten<A> = { [K in keyof A]: A[K] } extends infer B ? B : never;\n',
            "api.d.ts":
                'import * as T from "./types";\n'
                'export declare const provide: {\n'
                '    <I, S>(key: T.Key<I, S>): (value: S) => void;\n'
                '    <I, S>(key: T.Key<I, S>, value: T.Delay<S>): void;\n'
                '};\n'
                'export declare const db: T.Key<"db", { read: (value: { count: number }) => void }>;\n'
                'export declare function setup<S>(key: T.Key<"db", S>, value: NoInfer<S>): void;\n'
                'export declare function separate<I, S, Value>(key: T.Key<I, S>, value: Value): void;\n'
                'type Method = (...args: any[]) => any;\n'
                'type Options<A extends object> = T.Flatten<{\n'
                '    [K in keyof A as A[K] extends Method ? K : never]?: A[K];\n'
                '} & {\n'
                '    [K in keyof A as A[K] extends Method ? never : K]: A[K];\n'
                '}>;\n'
                'export declare const mock: {\n'
                '    <I, S extends object>(key: T.Key<I, S>): (value: Options<S>) => void;\n'
                '    <I, S extends object>(key: T.Key<I, S>, value: T.Delay<Options<S>>): void;\n'
                '};\n',
            "main.ts":
                'import { provide, db, setup, separate, mock } from "./api";\n'
                'provide(db, { read: value => { const bad: string = value.count; } });\n'
                'provide(db)({ read: value => { const bad: string = value.count; } });\n'
                'setup(db, { read: value => { const bad: string = value.count; } });\n'
                'separate(db, { read: value => value });\n'
                'mock(db)({ read: row => { const bad: string = row.count; } });\n'
                'mock(db, { read: row => { const bad: string = row.count; } });\n',
        },
    ),
    "qualified_callback_overload_alias": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"es2022"},"files":["main.ts"]}\n',
            "api.d.ts":
                'declare namespace Jobs {\n'
                '    type Input = string;\n'
                '    type Visit = {\n'
                '        (key: number, cb: (value: number) => void): void;\n'
                '        (key: string, cb: (value: Input) => void): void;\n'
                '    };\n'
                '    type Later = {\n'
                '        <A extends any[]>(body: (...args: A) => Generator<never,void>): (...args: A) => void;\n'
                '        <A extends any[]>(body: (...args: A) => Generator<never,void>, post: (out: void, ...args: A) => number): (...args: A) => number;\n'
                '    };\n'
                '}\n'
                'type Input = boolean;\n'
                'export declare const visit: Jobs.Visit;\n'
                'export declare const later: Jobs.Later;\n',
            "main.ts":
                'import {visit,later} from "./api";\n'
                'visit(1,n=>{const wrong:string=n});\n'
                'visit("",s=>{const wrong:number=s});\n'
                'visit(2,n=>{const valid:number=n});\n'
                'const task:(n:number)=>number=later(function*(n){const contextual=n},()=>1);\n',
        },
    ),
    "factory_instance_indexed_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "factory.d.ts":
                'declare namespace Model {\n'
                '    interface Instance<Id, Shape> { readonly key: Id; readonly value: Shape; }\n'
                '}\n'
                'interface Constructor<Id, Shape> { new (_: never): Model.Instance<Id, Shape>; }\n'
                'export declare const service: <Self, Shape>() => <Id extends string>(id: Id) => Constructor<Id, Shape>;\n'
                'type Wrapped = <A extends any[]>(body: (...args: A) => Generator<never, void>) => (...args: A) => void;\n'
                'export declare const wrap: Wrapped & { (name: string): Wrapped };\n',
            "store.ts":
                'import { service, wrap } from "./factory";\n'
                'interface Operations { read: (row: { count: number }) => void; log: (text: string) => void; }\n'
                'export const make = (operations: Store["value"]) => operations;\n'
                'export class Store extends service<Store, Operations>()("store") {}\n'
                'const read: Store["value"]["read"] = wrap("read")(function* (row) { const bad: string = row.count; });\n'
                'const log: Store["value"]["log"] = text => { const bad: number = text; };\n'
                'export class Override extends service<Override, Operations>()("override") {\n'
                '    override readonly value: any = {};\n'
                '}\n'
                'const override: Override["value"]["read"] = row => row;\n',
            "main.ts":
                'import { Store, make } from "./store";\n'
                'make({ read: row => { const bad: string = row.count; }, log: text => { const bad: number = text; } });\n'
                'const read: Store["value"]["read"] = row => { const bad: string = row.count; };\n'
                'function nested() {\n'
                '    type Store = any;\n'
                '    const read: Store["value"]["read"] = flag => flag;\n'
                '}\n'
                'import * as Library from "./store";\n'
                'type Service = Library.Store["value"];\n'
                'const impl: Service = { read: row => { const bad: string = row.count; }, log: text => { const bad: number = text; } };\n'
                'function create(overrides: Partial<Service>): Service {\n'
                '    return { read: row => { const bad: string = row.count; }, log: text => {}, ...overrides };\n'
                '}\n'
                'create({ log: text => { const bad: number = text; } });\n',
        },
    ),
    "imported_fixed_return_in_loop": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "step.ts":
                'export interface State { done: boolean }\n'
                'export function step(previous: State): State { return { done: !previous.done }; }\n',
            "main.ts":
                'import { step, type State } from "./step";\n'
                'import * as Steps from "./step";\n'
                'export function run(start: State, keepGoing: boolean) {\n'
                '    let current = start;\n'
                '    while (keepGoing) {\n'
                '        const next = step(current);\n'
                '        current = next;\n'
                '    }\n'
                '    while (keepGoing) {\n'
                '        const next = Steps.step(current);\n'
                '        current = next;\n'
                '    }\n'
                '}\n',
        },
    ),
    "contextual_variadic_callback_wrappers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "wrapper.d.ts":
                'declare namespace Shapes {\n'
                '    export type Forward = {\n'
                '        <A extends any[]>(body: (...args: A) => Generator<never, void>): (...args: A) => void;\n'
                '        <Self, A extends any[]>(body: (this: Self, ...args: A) => Generator<never, void>): (this: Self, ...args: A) => void;\n'
                '    };\n'
                '}\n'
                'export declare const wrap: Shapes.Forward & { (name: string): Shapes.Forward };\n'
                'export declare const unrelated: <A extends any[]>(body: (...args: A) => void) => (value: string) => void;\n',
            "service.d.ts":
                'export declare function service(options: { run: (value: string, count: number) => void }): void;\n',
            "main.ts":
                'import * as Wrappers from "./wrapper";\n'
                'import { service } from "./service";\n'
                'service({ run: Wrappers.wrap(function* (value, count) {\n'
                '    const wrong: number = value;\n'
                '    const alsoWrong: string = count;\n'
                '}) });\n'
                'service({ run: Wrappers.wrap("job")(function* (value) { const wrong: number = value; }) });\n'
                'const direct: (value: string) => void = Wrappers.wrap(function* (value) { const wrong: number = value; });\n'
                'const unlinked: (value: string) => void = Wrappers.unrelated(value => { const allowed: number = value; });\n'
                'const connect = Wrappers.wrap("connect")(function* <R>(entry: R, check: (route: string) => void,\n'
                '    run: (route: string) => void) {});\n'
                'connect({ id: 1 }, route => { const wrong: number = route; },\n'
                '    Wrappers.wrap(function* (route) { const wrong: number = route; }));\n'
                'function local() {\n'
                '    const invoke = Wrappers.wrap(function* (run: (count: number) => void) {});\n'
                '    invoke(count => { const wrong: string = count; });\n'
                '}\n',
        },
    ),
    "imported_annotated_service_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "key.d.ts":
                'export interface Service<Id, Shape> {\n'
                '    of(this: void, value: Shape): Shape;\n'
                '    use<R>(callback: (service: Shape) => R): R;\n'
                '}\n'
                'export interface KeyClass<Id, Shape> extends Service<Id, Shape> { new (): object }\n',
            "io.d.ts":
                'import type * as Key from "./key";\n'
                'interface Files { read: (path: string) => number; items: readonly number[] }\n'
                'export declare const Files: Key.Service<"files", Files>;\n'
                'declare const ChannelBase: Key.KeyClass<"channel", { send: (id: number) => void }>;\n'
                'export declare class Channel extends ChannelBase {}\n',
            "main.ts":
                'import * as IO from "./io";\n'
                'import { Files as filesystem } from "./io";\n'
                'IO.Files.of({ items: [], read: path => { const wrong: number = path; return 0; } });\n'
                'filesystem.use(files => files.items.map(item => { const wrong: string = item; }));\n'
                'IO.Channel.of({ send: id => { const wrong: string = id; } });\n',
        },
    ),
    "delegated_generic_pick_method": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts":
                'export interface Task<T> { [Symbol.iterator](): Generator<unknown, T>; }\n',
            "model.ts":
                'export interface Records {\n'
                '    meta: { count: number };\n'
                '    rows: ReadonlyArray<{ label: string }>;\n'
                '    flags: ReadonlyArray<boolean>;\n'
                '    2: ReadonlyArray<number>;\n'
                '}\n'
                'export type Selection = "rows" | "flags";\n'
                'export type Selected<Metadata, Field extends keyof Records> = Pick<Records, Field | "meta">;\n',
            "exports.ts": 'export type { Selected as Result } from "./model";\n',
            "reader.d.ts":
                'import type { Task } from "./task";\n'
                'import type { Records } from "./model";\n'
                'import type * as Public from "./exports";\n'
                'type Key = Exclude<keyof Records, "meta">;\n'
                'type Selected<K extends Key> = Pick<Records, "meta" | K>;\n'
                'interface Reader {\n'
                '    records: <K extends Key>(id: number, keys: ReadonlyArray<K>, active?: boolean) => Task<Selected<K>>;\n'
                '    record<K extends Key>(key: K): Task<Selected<K>>;\n'
                '    remote<K extends Key>(keys: readonly K[]): Task<Public.Result<unknown, K>>;\n'
                '}\n'
                'export declare const Reader: Task<Reader>;\n',
            "main.ts":
                'import { Reader } from "./reader";\n'
                'import type { Selection } from "./model";\n'
                'export function* run(keys: ReadonlyArray<"rows">) {\n'
                '    const reader = yield* Reader;\n'
                '    const result = yield* reader.records(0, ["rows", 2], true);\n'
                '    const forwarded = result;\n'
                '    forwarded.rows.map(row => { const wrong: number = row.label; });\n'
                '    result[2].map(value => { const wrong: boolean = value; });\n'
                '    const both = yield* reader.records<Selection>(0, ["rows"]);\n'
                '    both.flags.map(value => { const wrong: string = value; });\n'
                '    const picked = ["flags"] as const;\n'
                '    const { flags } = yield* reader.records(0, picked);\n'
                '    flags.map(value => { const wrong: string = value; });\n'
                '    const wrong: string = (yield* reader.records(0, keys)).meta.count;\n'
                '    (yield* reader.records(0, keys)).rows.map(row => { const wrong: number = row.label; });\n'
                '    (yield* reader.record("rows")).rows.map(row => { const wrong: number = row.label; });\n'
                '    const remote = yield* reader.remote(["rows", 2]);\n'
                '    remote.rows.map(row => { const wrong: boolean = row.label; });\n'
                '    remote[2].map(value => { const wrong: string = value; });\n'
                '    const count: string = remote.meta.count;\n'
                '}\n',
        },
    ),
    "indexed_factory_method_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "factory.d.ts":
                'export interface Task<T> { [Symbol.iterator](): Generator<unknown, T>; }\n'
                'interface Tag<T> extends Task<T> { new (_: never): { readonly payload: T }; }\n'
                'export declare const define: <Self, T>() => (name: string) => Tag<T>;\n',
            "source.ts":
                'import { define, type Task } from "./factory";\n'
                'interface Rows { items: readonly { ordinal: number }[]; label: string; }\n'
                'export interface Reader { read<K extends keyof Rows>(keys: readonly K[]): Task<Pick<Rows, K>>; }\n'
                'export class Source extends define<Source, Reader>()("source") {}\n'
                'export class Untyped extends define<Untyped, Reader>()("untyped") { override readonly payload: any = {}; }\n',
            "forward.ts":
                'import { define } from "./factory";\n'
                'import type * as S from "./source";\n'
                'interface Operations { select: S.Source["payload"]["read"]; read: S.Reader["read"]; loose: S.Untyped["payload"]["read"]; }\n'
                'export class Forward extends define<Forward, Operations>()("forward") {}\n',
            "main.ts":
                'import { Forward } from "./forward";\n'
                'export function* use() {\n'
                '    const client = yield* Forward;\n'
                '    const selected = yield* client.select(["items"]);\n'
                '    selected.items.map(row => { const wrong: boolean = row.ordinal; });\n'
                '    const named = yield* client.read(["label"]);\n'
                '    const wrong: number = named.label;\n'
                '    const loose = yield* client.loose(["items"]);\n'
                '    loose.items.map(row => row.ordinal);\n'
                '}\n',
        },
    ),
    "piped_generic_collector": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "inference.d.ts": "export type Held<T> = [T][T extends any ? 0 : never];",
            "types.d.ts":
                'import type { Held } from "./inference";\n'
                'export interface Pipeable {\n'
                '  pipe<A>(f: (self: this) => A): A;\n'
                '  pipe<A, B>(f: (self: this) => A, then: (a: A) => B): B;\n'
                '}\n'
                'export interface Stream<A> extends Pipeable { readonly element: A }\n'
                'export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }\n'
                'export declare const collect: <A>(s: Stream<A>) => Task<Array<A>>;\n'
                'export declare const until: <A>(f: (a: A) => boolean) => (s: Stream<A>) => Stream<A>;\n'
                'export declare const held: <A>(f: (a: Held<A>) => boolean) => (s: Stream<A>) => Stream<A>;\n'
                'export declare const events: Stream<{ id: number; active: boolean }>;\n'
                'export interface Row { id: number; active: boolean }\n'
                'export declare const api: Task<{\n'
                '    readonly feed: Stream<Row>;\n'
                '    readonly read: () => Stream<Row>;\n'
                '}>;\n',
            "barrel.ts": 'export { collect as finish } from "./types";',
            "main.ts":
                'import { type Stream, api, collect, events, held, until } from "./types";\n'
                'import { finish } from "./barrel";\n'
                'export function* read(text: Stream<string>) {\n'
                '  const direct = yield* collect(text);\n'
                '  direct.map(value => { const bad: number = value; });\n'
                '  const piped = yield* text.pipe(collect);\n'
                '  piped.map(value => { const bad: number = value; });\n'
                '  const list = yield* events.pipe(until(e => e.active), collect);\n'
                '  list.map(event => { const bad: string = event.id; });\n'
                '}\n'
                'export function* session(local: Stream<{ id: number }>) {\n'
                '  const store = yield* api;\n'
                '  const rows = yield* store.read().pipe(finish);\n'
                '  rows.map(row => { const bad: string = row.id; });\n'
                '  const all = yield* store.feed.pipe(finish);\n'
                '  all.map(row => { const bad: string = row.id; });\n'
                '  const typed = yield* local.pipe(finish);\n'
                '  typed.map(row => { const bad: string = row.id; });\n'
                '}\n'
                'export function* shadow(collect: (s: Stream<string>) => any, text: Stream<string>) {\n'
                '  const rows = yield* text.pipe(collect);\n'
                '  rows.map(row => true);\n'
                '}\n'
                'export function* custom(text: { pipe(f: typeof finish): any }) {\n'
                '  const rows = yield* text.pipe(finish);\n'
                '  rows.map(row => true);\n'
                '}\n'
                'export function* annotated(text: Stream<string>) {\n'
                '  const rows = yield* text.pipe(until((e: string | number) => !!e), finish);\n'
                '  rows.map(row => { const bad: number = row; });\n'
                '  const kept = yield* text.pipe(held((e: string | number) => !!e), finish);\n'
                '  kept.map(row => { const bad: number = row; });\n'
                '}\n',
        },
    ),
    "inferred_string_receivers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["source.ts"]}\n',
            "source.ts":
                'declare function consume(cb: (line: string) => void): void;\n'
                'export function nested(values: string[], loose: any) {\n'
                '    values.map(line => line.split(",").map(part => { const bad: number = part; }));\n'
                '    const joined = values.join(" ");\n'
                '    joined.split(" ").map(word => { const bad: number = word; });\n'
                '    consume(line => line.split(",").some(value => { const bad: boolean = value; return true }));\n'
                '    loose.split(",").map(word => word);\n'
                '    values.map(line => { const kept = line; return kept.split(",").map(part => { const bad: number = part }); });\n'
                '    values.forEach((line, index) => { const outer = () => line.trim().split("/").map(part => { const bad: number = part }); });\n'
                '}\n'
                'declare function provide(cb: (entry: { raw: string }) => void): void;\n'
                'export function more(values: string[], uncertain: string | number, custom: { join(): any }) {\n'
                '    provide(({ raw }) => raw.split(",").map(part => { const bad: boolean = part; }));\n'
                '    values.join("").split(",").map(piece => { const bad: number = piece });\n'
                '    custom.join().split(",").map(piece => piece);\n'
                '    if (typeof uncertain === "string") {\n'
                '        uncertain.split(",").map(word => { const bad: boolean = word });\n'
                '    }\n'
                '    values.map(line => { const mutable = (line: any) => line.split("").map(char => char); });\n'
                '}\n'
                'export function calls() {\n'
                '    let self = () => "hello";\n'
                '    const bad: boolean = self();\n'
                '    function nested() { return "hello" }\n'
                '    const badNested: number = nested();\n'
                '    nested().split(",").map(value => { const bad: number = value });\n'
                '}\n'
                'function moduleText() { return "text" }\n'
                'const moduleArrow = () => "text";\n'
                'export const fromFunction = moduleText().split("\\n").map(word => { const bad: number = word });\n'
                'export const fromArrow = moduleArrow().split("\\n").map(word => { const bad: number = word });\n'
                'export function opt(rows: string[] | undefined) {\n'
                '    rows?.join(",").split("/").map(word => { const bad: number = word });\n'
                '    return rows?.["join"](",").split(" ").map(word => { const bad: boolean = word });\n'
                '}\n'
                'export function forward() {\n'
                '    const list = later().split(",").map(word => { const bad: number = word });\n'
                '    function later() { return "late" }\n'
                '    return list;\n'
                '}\n'
                'export function captured(input: string | number) {\n'
                '    if (typeof input === "string") {\n'
                '        const wrong: string = read();\n'
                '        const wrongNumber: number = read();\n'
                '    }\n'
                '    function read() { return input; }\n'
                '    return read();\n'
                '}\n'
                'export function siblings(label: string) {\n'
                '    const fromInner = (label: number) => later().split("/").map(word => { const bad: number = word });\n'
                '    function later() { return label; }\n'
                '    return fromInner(2);\n'
                '}\n'
                'export function branches(flag: boolean) {\n'
                '    text(flag).split(",").map(word => { const bad: number = word });\n'
                '    function text(flag: boolean) {\n'
                '        if (flag) return "one";\n'
                '        return "two";\n'
                '    }\n'
                '}\n',
        },
    ),
    "factory_static_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}\n',
            "factory.d.ts":
                'export interface Service<T> {\n'
                '  new(): {};\n'
                '  of(implementation:T):T;\n'
                '}\n'
                'export declare function Reference<T>(key:string, options:{defaultValue:()=>T}):Service<T>;\n'
                'export declare function Tag<Self,T>(): (key:string)=>Service<T>;\n'
                'export declare const make: <T>(key: string) => Service<T>;\n'
                'export declare function select<A, B>(key: string): Service<A>;\n'
                'export declare function select<A, B>(key: string, sample: B): Service<B>;\n',
            "registry.ts":
                'import * as Factory from "./factory";\n'
                'export interface Reader {\n'
                '  read(key: string): number;\n'
                '  write(input: { count: number }): void;\n'
                '}\n'
                'export class Registry extends Factory.make<Reader>("registry") {}\n'
                'export class Selected extends Factory.select<number, Reader>("selected", {} as Reader) {}\n'
                'export class First extends Factory.select<Reader, number>("first") {}\n'
                'export {Registry as Reexported};\n',
            "main.ts":
                'import { Reference, Tag } from "./factory";\n'
                'import { Reexported, Selected, First } from "./registry";\n'
                '\n'
                'interface Store {\n'
                '  readonly get: (row: { id: number }) => number;\n'
                '  readonly set: (row: { id: number }, label: string) => void;\n'
                '}\n'
                'class Router extends Reference<Store>("Router", { defaultValue: () => ({ get: () => 0, set: () => {} }) }) {}\n'
                'class Tagged extends Tag<Tagged, Store>()("Tagged") {}\n'
                '\n'
                'export const direct = Router.of({\n'
                '  get: row => { const bad: string = row.id; return row.id },\n'
                '  set: (row, label) => { const bad: number = label },\n'
                '});\n'
                'export const curried = Tagged.of({\n'
                '  get: row => { const bad: string = row.id; return row.id },\n'
                '  set: (row, label) => { const bad: number = label },\n'
                '});\n'
                'export function fallback(possible: Partial<Store>) {\n'
                '  return Router.of({\n'
                '    get: possible.get ?? (row => { const bad: string = row.id; return row.id }),\n'
                '    set: possible.set || ((row, label) => { const bad: number = label }),\n'
                '  });\n'
                '}\n'
                '\n'
                'export const object = Reexported.of({\n'
                '  read: key => { const bad: boolean = key; return 0 },\n'
                '  write: ({ count }) => { const bad: string = count },\n'
                '});\n'
                'export const selected = Selected.of({\n'
                '  read: key => { const bad: number = key; return 0 },\n'
                '  write: ({ count }) => { const bad: string = count },\n'
                '});\n'
                'export const first = First.of({\n'
                '  read: key => { const bad: number = key; return 0 },\n'
                '  write: ({ count }) => { const bad: string = count },\n'
                '});\n'
                'class Derived extends Reexported {}\n'
                'const derived = Derived.of({\n'
                '  read: key => { const bad: boolean = key; return 0 },\n'
                '  write: ({ count }) => { const bad: string = count },\n'
                '});\n'
                'export const wrong: string = object.read("key");\n'
                'export const wrongDerived: string = derived.read("key");\n'
                'export const correct: number = derived.read("key");\n'
                '\n'
                'class Explicit extends Reexported { static of(value: any): any { return value } }\n'
                'class ThroughOverride extends Explicit {}\n'
                'export const explicit = ThroughOverride.of({ read: key => key });\n'
                'export function shadow(Reexported: any) { return Reexported.of({ read: key => key }) }\n',
        },
    ),
    "spread_array_property_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}\n',
            "types.ts":
                'export interface Run { readonly id: string; readonly ordinal:number }\n'
                'export interface Projection { readonly runs: ReadonlyArray<Run>; readonly updatedAt:number }\n',
            "main.ts":
                'import type {Projection} from "./types";\n'
                'export function updated(projection:Projection|null) {\n'
                '  if (!projection) return;\n'
                '  projection.runs.map(run => { const bad:string = run.ordinal; });\n'
                '  const base = {...projection, updatedAt:2};\n'
                '  base.runs.map(run => { const bad:string = run.ordinal; });\n'
                '}\n'
                'interface Local { rows: ReadonlyArray<{text:string}> }\n'
                'interface Other { count:number }\n'
                'export function local(src:Local, other:Other, typed:Projection, more:ReadonlyArray<{key:boolean}>) {\n'
                '  const base = {...src};\n'
                '  base.rows.map(r => {const bad:number = r.text});\n'
                '  const a = {...typed, ...other};\n'
                '  a.runs.map(r => {const bad:string = r.ordinal});\n'
                '  const b = {...src, ...other};\n'
                '  b.rows.map(r => {const bad:number = r.text});\n'
                '  const over = {...typed, runs:more};\n'
                '  over.runs.map(r => {const bad:number = r.key});\n'
                '  const overwrite = {runs:more, ...typed};\n'
                '  overwrite.runs.map(r => {const bad:string = r.ordinal});\n'
                '  const comp = {...typed, ["runs"]:more};\n'
                '  comp.runs.map(r => {const bad:number = r.key});\n'
                '  const chain = {...base, count:0};\n'
                '  chain.rows.map(r => {const bad:number = r.text});\n'
                '  const direct = ({...typed}).runs;\n'
                '  direct.map(r => {const bad:string = r.ordinal});\n'
                '}\n'
                'export function optional(typed:Projection, optional:{runs?:ReadonlyArray<{ordinal:string}>}, unknown:any, other:Other) {\n'
                '  const a = {...typed,...optional};\n'
                '  a.runs.map(r => {const bad:boolean=r.ordinal});\n'
                '  const saved=a.runs;\n'
                '  saved.map(({ordinal})=> {const bad:boolean=ordinal});\n'
                '  const b = {...typed,...unknown};\n'
                '  b.runs.map(r => {const bad:string=r.ordinal});\n'
                '  const c = {...unknown,...typed};\n'
                '  c.runs.map(r => {const bad:string=r.ordinal});\n'
                '  const d = {...typed, runs:typed.runs, ...other};\n'
                '  d.runs.map(r => {const bad:string=r.ordinal});\n'
                '  const e = {...typed, runs:typed.runs, ...{ count:0 }};\n'
                '  e.runs.map(r => {const bad:string=r.ordinal});\n'
                '}\n'
                'export function primitive(src:{values:number[]}, opt:{values?:string[]}, more:{values?:boolean[]}) {\n'
                '  const merged={...src,...opt};\n'
                '  merged.values.map(value => {const bad:boolean=value});\n'
                '  const all={...merged,...more};\n'
                '  all.values.map(value => {const bad:null=value});\n'
                '  const fresh={...src,...opt,...more,values:src.values};\n'
                '  fresh.values.map(value => {const bad:string=value});\n'
                '  const reset={...opt,...src};\n'
                '  reset.values.map(value => {const bad:string=value});\n'
                '}\n',
        },
    ),
    "joined_collected_pipeline": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "types.d.ts":
                'export interface Pipeable {\n'
                '  pipe<S,A>(this:S, first:(s:S)=>A):A;\n'
                '  pipe<S,A,B,C>(this:S, first:(s:S)=>A, second:(a:A)=>B, third:(b:B)=>C):C;\n'
                '  pipe<S,A,B>(this:S, first:(s:S)=>A, second:(a:A)=>B):B;\n'
                '}\n'
                'export interface Stream<A> extends Pipeable { readonly element:A }\n'
                'export interface Task<A> extends Pipeable { [Symbol.iterator](): Generator<never, A, unknown> }\n'
                'export declare const collect:<A>(s:Stream<A>)=>Task<Array<A>>;\n'
                'export declare const map:<A,B>(f:(a:A)=>B)=>(task:Task<A>)=>Task<B>;\n'
                'export declare const named:Stream<{key:number}>;\n'
                'export interface Fiber<A> { readonly value:A }\n'
                'export declare const fork: <T>(task:Task<T>)=>Task<Fiber<T>>;\n'
                'export declare const join: <T>(handle:Fiber<T>)=>Task<T>;\n'
                'export declare const scoped: <Arg extends Task<any> | { now?: boolean } | undefined = undefined>(effect?: Arg, options?: { now?: boolean }) =>\n'
                '  [Arg] extends [Task<infer A>] ? Task<Fiber<A>> : <V>(task:Task<V>)=>Task<Fiber<V>>;\n'
                'export declare const wrong: <T>(task:Task<T>)=>Task<Fiber<number>>;\n'
                'export interface Handle<E, A> { readonly error:E; readonly data:A }\n'
                'export declare function launch<T>(work:Task<T>):Task<Handle<string, T>>;\n'
                'export declare function value<E,A>(handle:Handle<E,A>):Task<A>;\n'
                'export declare function failure<E,A>(handle:Handle<E,A>):Task<E>;\n'
                'export declare const route:<T>(task:T)=>readonly [T] extends [Task<infer A>] ? Task<Fiber<A>> : Task<Fiber<string[]>>;\n',
            "rows.ts":
                'import type {Stream} from "./types";\n'
                'export const events = (values: Stream<{ id: string }>): Stream<{ id:string }> => values;\n',
            "main.ts":
                'import {events} from "./rows";\n'
                'import {collect, failure, fork, join, launch, map, named, route, scoped, value, wrong, type Stream, type Task} from "./types";\n'
                'export function* subscribe(rows: Stream<{revision:number}>) {\n'
                '  const handle = yield* rows.pipe(collect, fork);\n'
                '  const seen = yield* join(handle);\n'
                '  seen.map(row => { const error: string = row.revision; });\n'
                '}\n'
                'export function* conditional() {\n'
                '  const handle = yield* named.pipe(collect, scoped);\n'
                '  const copied = handle;\n'
                '  const seen = yield* join(copied);\n'
                '  seen.map(row => { const bad: string = row.key; });\n'
                '}\n'
                'export function* converted(rows: Stream<string>) {\n'
                '  const handle = yield* rows.pipe(collect, wrong);\n'
                '  const seen = yield* join(handle);\n'
                '  const n: number = seen;\n'
                '  const bad: string = seen;\n'
                '}\n'
                '\n'
                'export function* changed(rows: Stream<string>) {\n'
                '  const handle = yield* rows.pipe(collect, map(values => values.length), fork);\n'
                '  const count = yield* join(handle);\n'
                '  const bad: string = count;\n'
                '}\n'
                'export function* receiver(rows: Stream<{id:string}>) {\n'
                '  const handle = yield* events(rows).pipe(collect, scoped);\n'
                '  const seen = yield* join(handle);\n'
                '  seen.map(row => { const bad: number = row.id; });\n'
                '}\n'
                'export function* channels(rows:Stream<number>) {\n'
                '  const handle = yield* rows.pipe(collect, launch);\n'
                '  const data = yield* value(handle);\n'
                '  data.map(n => { const bad: string = n; });\n'
                '  const unrelated = yield* failure(handle);\n'
                '  const text: string = unrelated;\n'
                '  const bad: boolean = unrelated;\n'
                '}\n'
                'export function* standalone(work:Task<{id:number}[]>, rows:Stream<string>) {\n'
                '  const typed = yield* work.pipe(fork);\n'
                '  const typedRows = yield* join(typed);\n'
                '  typedRows.map(row => { const bad: string = row.id; });\n'
                '  const direct = yield* scoped(rows.pipe(collect));\n'
                '  const values = yield* join(direct);\n'
                '  values.map(row => { const bad: number = row; });\n'
                '}\n'
                '\n'
                'export function* readonlySubject(rows: Stream<number>) {\n'
                '  const handle = yield* rows.pipe(collect, route);\n'
                '  const values = yield* join(handle);\n'
                '  values.map(s => { const valid: string = s; const bad: number = s; });\n'
                '}\n',
        },
    ),
    "mapped_collected_pipeline": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "types.d.ts":
                'export interface Pipeable {\n'
                '  pipe<S,A>(this:S, first:(s:S)=>A):A;\n'
                '  pipe<S,A,B>(this:S, first:(s:S)=>A, second:(a:A)=>B):B;\n'
                '}\n'
                'export interface Stream<A> extends Pipeable { readonly element:A }\n'
                'export interface Task<A> extends Pipeable { [Symbol.iterator](): Generator<never, A, unknown> }\n'
                'export declare const collect:<A>(s:Stream<A>)=>Task<Array<A>>;\n'
                'export declare const map:<A,B>(f:(a:A)=>B)=>(task:Task<A>)=>Task<B>;\n'
                'export declare const preserve:()=><A>(task:Task<A>)=>Task<A>;\n'
                'export declare const named:Stream<{key:number}>;\n',
            "main.ts":
                'import { collect, map, named, preserve, type Stream } from "./types";\n'
                'export function* read(stream:Stream<string>) {\n'
                '  const direct = yield* stream.pipe(collect);\n'
                '  direct.map(item => { const wrong:number = item; });\n'
                '  const kept = yield* stream.pipe(collect, preserve());\n'
                '  kept.map(item => { const wrong:number = item; });\n'
                '  const copied = yield* stream.pipe(collect, map(chunk => Array.from(chunk)));\n'
                '  copied.map(item => { const wrong:number = item; });\n'
                '  const changed = yield* stream.pipe(collect, map(chunk => chunk.length));\n'
                '  const wrong:string = changed;\n'
                '}\n'
                'export function* records(local:Stream<{key:number}>) {\n'
                '  const localCopy = yield* local.pipe(collect, map(chunk => Array.from(chunk)));\n'
                '  localCopy.map(item => { const wrong:string = item.key; });\n'
                '  const copy = yield* named.pipe(collect, map(chunk => Array.from(chunk)));\n'
                '  copy.map(item => { const wrong:string = item.key; });\n'
                '  const mapped = yield* named.pipe(collect, map(chunk => chunk.map(x => {\n'
                '    const wrong:string = x.key;\n'
                '    return x.key;\n'
                '  })));\n'
                '  mapped.map(item => { const wrong:string = item; });\n'
                '}\n'
                'export function* custom(stream: Stream<string>, Array: { from(xs: string[]): number }) {\n'
                '  const amount = yield* stream.pipe(collect, map(items => Array.from(items)));\n'
                '  const bad: string = amount;\n'
                '}\n'
                'export function* transformed(stream: Stream<string>) {\n'
                '  const result = yield* stream.pipe(collect, map(items => Array.from(items, text => text.length)));\n'
                '  result.map(n => { const bad: string = n; });\n'
                '}\n',
        },
    ),
    "delegated_payload_through_pipeline": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "pipe.d.ts":
                'export interface Pipe {\n'
                '    pipe<A>(this: A): A;\n'
                '    pipe<A, B = never>(this: A, ab: (a: A) => B): B;\n'
                '    pipe<A, B = never, C = never>(this: A, ab: (a: A) => B, bc: (b: B) => C): C;\n'
                '}\n',
            "task.d.ts":
                'import type { Pipe } from "./pipe";\n'
                'export interface Task<T, E = never> extends Pipe { [Symbol.iterator](): Generator<unknown, T>; }\n'
                'export declare const remap: {\n'
                '    <E, F>(fn: (error: E) => F): <T>(task: Task<T, E>) => Task<T, F>;\n'
                '    <T, E, F>(task: Task<T, E>, fn: (error: E) => F): Task<T, F>;\n'
                '};\n'
                'export declare const transform: {\n'
                '    <A, B>(fn: (value: A) => B): <E>(task: Task<A, E>) => Task<B, E>;\n'
                '    <A, E, B>(task: Task<A, E>, fn: (value: A) => B): Task<B, E>;\n'
                '};\n'
                'export declare const text: () => <T, E>(task: Task<T, E>) => Task<string, E>;\n',
            "catalog.d.ts":
                'import type { Task } from "./task";\n'
                'interface All { rows: readonly { label: string }[]; active: boolean; }\n'
                'interface Catalog {\n'
                '    select<K extends keyof All>(keys: readonly K[]): Task<Pick<All, K>, number>;\n'
                '    pipe(value: number): Task<number>;\n'
                '}\n'
                'export declare const catalog: Task<Catalog>;\n'
                'export declare function counts(): Task<readonly number[], number>;\n'
                'export declare function retain<A, E>(input: Task<A, E>): Task<A, never>;\n'
                'export interface Snapshot { rows: readonly { label: string }[]; ids: readonly number[]; }\n'
                'export declare const snapshot: Snapshot;\n'
                'export declare function readSnapshot(): Task<Snapshot>;\n'
                'export declare function count(): Task<number, number>;\n',
            "main.ts":
                'import * as Task from "./task";\n'
                'import { catalog, count, counts, snapshot, readSnapshot, type Snapshot } from "./catalog";\n'
                'import { retain } from "./catalog";\n'
                'export function* run() {\n'
                '    (yield* counts().pipe(retain)).map(x => { const bad: string = x; });\n'
                '    const store = yield* catalog;\n'
                '    const rethrow = Task.remap((error: number) => String(error));\n'
                '    const later = function* () {\n'
                '        const captured = yield* from(["rows"]);\n'
                '        captured.rows.map(row => { const wrong: boolean = row.label; });\n'
                '    };\n'
                '    const from = <K extends "rows" | "active">(keys: readonly K[]) => store.select(keys).pipe(Task.remap((error:number)=>String(error)));\n'
                '    const extended = yield* from(["rows", "active"]);\n'
                '    extended.rows.map(row => { const wrong: boolean = row.label; });\n'
                '    const cleared = <K extends "rows" | "active">(keys: readonly K[]) => store.select(keys).pipe(Task.transform((): { rows: any } => ({ rows: [] })));\n'
                '    const untyped = yield* cleared(["rows"]);\n'
                '    untyped.rows.map(row => true);\n'
                '    const forwardedRows = yield* from(["rows"]);\n'
                '    forwardedRows.rows.map(row => { const wrong: number = row.label; });\n'
                '    const selected = yield* store.select(["rows"]).pipe(rethrow, Task.remap((message: string) => message.length));\n'
                '    selected.rows.map(row => { const wrong: number = row.label; });\n'
                '    const operation = Task.remap(counts().pipe(), (error: number) => String(error));\n'
                '    (yield* operation).map(value => { const wrong: boolean = value; });\n'
                '    const good: string = yield* count().pipe(rethrow, Task.text());\n'
                '    const wrongCustom: string = yield* store.pipe(1);\n'
                '    const wrong: string = yield* count().pipe(rethrow).pipe(Task.remap((error: string) => error.length));\n'
                '    const rows = yield* store.select(["rows"]).pipe(Task.transform(({ rows }) => rows), rethrow);\n'
                '    rows.map(row => { const wrongRow: number = row.label; });\n'
                '    const length = yield* store.select(["rows"]).pipe(\n'
                '        Task.transform(record => { const wrongFlag: boolean = record.rows[0].label; return record.rows[0].label; }),\n'
                '        Task.transform(label => { const wrongLabel: boolean = label; return label.length; }),\n'
                '    );\n'
                '    const wrongLength: string = length;\n'
                '    const mapped = yield* Task.transform(count(), input => { const wrongInput: string = input; return input > 0; });\n'
                '    const wrongMapped: number = mapped;\n'
                '    const direct = yield* store.select(["rows"]).pipe(Task.transform((r): Snapshot => ({ ...r, ids: [] })), rethrow);\n'
                '    direct.ids.map(id => { const wrongId: string = id; });\n'
                '    direct.rows.map(row => { const wrongLabel: boolean = row.label; });\n'
                '    const read = () => store.select(["rows"]).pipe(Task.transform((r): Snapshot => ({ ...r, ids: [] })), rethrow);\n'
                '    const wrapped = yield* read();\n'
                '    wrapped.ids.map(id => { const wrongId: string = id; });\n'
                '    const rowsOf = (record: Snapshot) => record.rows;\n'
                '    const namedRows = yield* readSnapshot().pipe(Task.transform(rowsOf));\n'
                '    namedRows.find(row => { const wrongNamed: number = row.label; return true; });\n'
                '    const uncheckedMapper = (record) => record.rows;\n'
                '    (yield* Task.transform(readSnapshot(), rowsOf)).find(row => { const wrong: number = row.label; return true; });\n'
                '    const dynamic = yield* readSnapshot().pipe(Task.transform(uncheckedMapper));\n'
                '    dynamic.find(row => true);\n'
                '    const loosen = (): any => snapshot;\n'
                '    const loose = yield* store.select(["rows"]).pipe(Task.transform((r): any => loosen()));\n'
                '    loose.ids.map(id => id);\n'
                '}\n',
        },
    ),
    "imported_tagged_delegation": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts": (
                'export interface Task<T> { [Symbol.iterator](): Generator<unknown, T>; }\n'
                'export interface Service<K, V> extends Task<V> {}\n'
            ),
            "query.d.ts": (
                'import type { Task } from "./task";\n'
                'interface Fragment { raw: string; }\n'
                'export interface Statement<T> extends Fragment, Task<ReadonlyArray<T>> {}\n'
                'export interface Constructor {\n'
                '    <T>(strings: TemplateStringsArray, ...args: unknown[]): Statement<T>;\n'
                '    (name: string): Fragment;\n'
                '}\n'
                'export function project<T>(strings: TemplateStringsArray, value: T): Statement<T>;\n'
            ),
            "service.d.ts": (
                'import type { Constructor } from "./query";\n'
                'import type { Service } from "./task";\n'
                'export interface Query extends Constructor { health(): boolean; }\n'
                'export declare const Query: Service<"query", Query>;\n'
            ),
            "main.ts": (
                'import { Query } from "./service";\n'
                'import { project } from "./query";\n'
                'export function* run() {\n'
                '    const query = yield* Query;\n'
                '    const execute = query;\n'
                '    const rows = yield* execute<{ count: number }>`records ${true}`;\n'
                '    rows.filter(row => { const wrong: string = row.count; return true; });\n'
                '    (yield* query<string>`text`).map(value => { const wrong: number = value; });\n'
                '    const flags = yield* project`flag ${true}`;\n'
                '    flags.every(flag => { const wrong: number = flag; return flag; });\n'
                '}\n'
            ),
        },
    ),
    "imported_generic_delegation": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts": (
                'export interface Task<A, E = never> {\n'
                '    [Symbol.iterator](): TaskIterator<Task<A, E>>;\n'
                '}\n'
                'type Success<T> = T extends Task<infer A, infer E> ? A : never;\n'
                'interface TaskIterator<T> { next(...args: unknown[]): IteratorResult<T, Success<T>>; }\n'
                'export declare const generate: {\n'
                '    <Y, R>(f: () => Generator<Y, R, never>): Task<R, Y>;\n'
                '    <Y, R>(label: string, f: () => Generator<Y, R, never>): Task<R, Y>;\n'
                '};\n'
                'type Thunk<T> = () => T;\n'
                'export declare const defer: <T>(get: Thunk<T>) => Task<T>;\n'
                'export declare const mapValue: <T, R>(value: T, fn: (value: T) => R) => Task<R>;\n'
                'export declare function done<T>(value: T): Task<T>;\n'
            ),
            "main.ts": (
                'import * as Task from "./task";\n'
                'function build() {\n'
                '    const labels: string[] = [];\n'
                '    return Task.generate(function* () { return { labels }; });\n'
                '}\n'
                'export function* run() {\n'
                '    const { labels } = yield* build();\n'
                '    labels.map(label => { const wrong: number = label; });\n'
                '    const items = yield* Task.generate("rows", function* () {\n'
                '        const rows: readonly { count: number }[] = [];\n'
                '        return rows;\n'
                '    });\n'
                '    items.some(item => { const wrong: string = item.count; return false; });\n'
                '    const text: number = yield* Task.defer(() => "text");\n'
                '    const count: string = yield* Task.done<number>(1);\n'
                '    const mapped: string = yield* Task.mapValue(1, (value: number) => value);\n'
                '    const flags = yield* Task.done([true, false]);\n'
                '    flags.every(flag => { const wrong: number = flag; return flag; });\n'
                '}\n'
            ),
        },
    ),
    "delegated_generic_container_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts":
                'export interface Task<T> { [Symbol.iterator](): Generator<unknown, T>; }\n',
            "cell.d.ts":
                'import type { Task } from "./task";\n'
                'export interface Cell<T> { read(): T; write(value: T): void; }\n'
                'export declare const make: <T>(value: T) => Task<Cell<T>>;\n'
                'export declare const get: <T>(cell: Cell<T>) => Task<T>;\n'
                'export declare const update: (<T>(edit: (value: T) => T) => (cell: Cell<T>) => Task<void>) &\n'
                '    (<T>(cell: Cell<T>, edit: (value: T) => T) => Task<void>);\n'
                'export declare function inspect<T>(cell: Cell<T>, read: (value: T) => void): void;\n',
            "main.ts":
                'import * as Cell from "./cell";\n'
                'interface Row { label: string }\n'
                'type Records<T> = Cell.Cell<ReadonlyArray<T>>;\n'
                'interface Fields { name: string; optional?: string }\n'
                'export function* run(input: Records<Row>, port: number | null, request: { id: string }, optional?: number) {\n'
                '    const rows = yield* Cell.get(input);\n'
                '    rows.map(row => { const wrongLabel: number = row.label; });\n'
                '    const source = yield* Cell.make([true, false]);\n'
                '    const forwarded = source;\n'
                '    (yield* Cell.get(forwarded)).every(flag => { const wrongFlag: number = flag; return flag; });\n'
                '    const count = yield* Cell.get(yield* Cell.make<number>(1));\n'
                '    const wrongCount: string = count;\n'
                '    const valid = yield* Cell.make(1);\n'
                '    valid.write(2);\n'
                '    Cell.update(valid, value => { const wrong: string = value; return value; });\n'
                '    Cell.update(forwarded, values => values.map(value => { const wrong: string = value; return value; }));\n'
                '    Cell.inspect<boolean[]>(forwarded, values => values.map(value => { const wrong: number = value; }));\n'
                '    const registry = yield* Cell.make<Map<string, { port: number; name: string; ready: boolean }>>(new Map());\n'
                '    const entry = (yield* Cell.get(registry)).get(request.id);\n'
                '    const samePort = entry?.port === port && entry.ready;\n'
                '    if (samePort) { entry.name; }\n'
                '    const sameName = entry?.name === request.id && entry.ready;\n'
                '    if (sameName) { entry.port; }\n'
                '    if (entry?.port == port) { entry.name; }\n'
                '    if (entry?.port === optional) { entry.name; }\n'
                '    const keys: { name: Fields["name"]; optional: Fields["optional"] } = { name: "sample", optional: undefined };\n'
                '    if (entry?.name === keys.name) { entry.port; }\n'
                '    if (entry?.name === keys.optional) { entry.port; }\n'
                '}\n',
        },
    ),
    "imported_iterable_callback_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "array.d.ts":
                'export declare namespace ArrayLike {\n'
                '    type Element<S extends Iterable<any>> = S extends ReadonlyArray<infer A> ? A : S extends Iterable<infer A> ? A : never;\n'
                '}\n',
            "walk.d.ts":
                'import * as Arr from "./array";\n'
                'export declare const walk: {\n'
                '    <T>(visit: (value: T, index: number) => void, options?: { limit?: number }): (values: Iterable<T>) => void;\n'
                '    <S extends Iterable<any>>(values: S, visit: (value: Arr.ArrayLike.Element<S>, index: number) => void, options?: { limit?: number }): void;\n'
                '};\n'
                'export declare function scan<T>(values: Iterable<T>, visit: (value: T) => void): void;\n',
            "main.ts":
                'import { scan, walk } from "./walk";\n'
                'export function check(rows: { label: string }[], keys: ReadonlySet<string>, flags: Iterable<boolean>) {\n'
                '    walk(rows, (row, index) => { const label: number = row.label; const position: string = index; });\n'
                '    walk(keys, (key, index) => { const value: boolean = key; const position: string = index; }, { limit: 1 });\n'
                '    walk<string[]>(["a"], value => { const item: boolean = value; });\n'
                '    scan(flags, value => { const item: string = value; });\n'
                '}\n',
        },
    ),
    "captured_function_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "main.ts": (
                'export function stable(value: unknown) {\n'
                '    if (Array.isArray(value)) return [0].map(index => value[index]);\n'
                '    if (typeof value === "string") return () => { const wrong: number = value; return value.length; };\n'
                '}\n'
                'export function late(value: unknown) {\n'
                '    if (!Array.isArray(value)) return;\n'
                '    const read = () => value[0];\n'
                '    value = 1;\n'
                '    return read;\n'
                '}\n'
                'export function mutated(value: unknown) {\n'
                '    const change = () => { value = false; };\n'
                '    if (Array.isArray(value)) return () => { change(); return value[0]; };\n'
                '}\n'
                'export function hoisted(value: unknown) {\n'
                '    if (Array.isArray(value)) {\n'
                '        function read() { return value[0]; }\n'
                '        return read;\n'
                '    }\n'
                '}\n'
            ),
        },
    ),
    "captured_callback_predicates": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "visit.d.ts":
                'export declare function visit<T>(values: Iterable<T>, action: (value: T) => void): void;\n',
            "main.ts":
                'import { visit } from "./visit";\n'
                'type Base = { id: string };\n'
                'type Pending = Base & { kind: "pending" };\n'
                'type Ready = Base & { kind: "ready"; label?: string };\n'
                'type Entry = Pending | Ready;\n'
                'type Labeled = Ready & { label: string };\n'
                'function hasLabel(entry: Entry): entry is Labeled {\n'
                '    return entry.kind === "ready" && entry.label !== undefined;\n'
                '}\n'
                'export function check(entries: readonly Entry[], replacement: Entry) {\n'
                '    visit(entries, entry => {\n'
                '        if (!hasLabel(entry)) return;\n'
                '        [1].map(() => { const wrong: number = entry.label; });\n'
                '    });\n'
                '    visit(entries, entry => {\n'
                '        if (!hasLabel(entry)) return;\n'
                '        [1].map(() => entry.label);\n'
                '        entry = replacement;\n'
                '    });\n'
                '}\n',
        },
    ),
    "imported_iterator_return_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "task.d.ts": (
                'export interface Task<A, E = never> {\n'
                '    [Symbol.iterator](): TaskIterator<Task<A, E>>;\n'
                '}\n'
                'type Success<T> = T extends Task<infer A, infer E> ? A : never;\n'
                'interface TaskIterator<T> { next(...args: unknown[]): IteratorResult<T, Success<T>>; }\n'
                'export interface Service<K, V> extends Task<V, K> {}\n'
                'export interface IterableResult<Y, R> { [Symbol.iterator](): Generator<Y, R>; }\n'
            ),
            "api.d.ts": (
                'import type { Task, Service } from "./task";\n'
                'export function load(): Task<readonly { count: number }[]>;\n'
                'export const report: Service<string, { warnings: string[] }>;\n'
                'export function status(): Task<boolean>;\n'
            ),
            "main.ts": (
                'import type { IterableResult, Service, Task } from "./task";\n'
                'import { load, report, status } from "./api";\n'
                'declare function rows(): Task<readonly { label: string }[]>;\n'
                'declare const service: Service<string, { entries: number[] }>;\n'
                'declare const direct: IterableResult<number, string[]>;\n'
                'declare const text: IterableResult<number, string>;\n'
                'export function* run() {\n'
                '    const result = yield* rows();\n'
                '    result.filter(row => { const wrong: number = row.label; return true; });\n'
                '    const { entries } = yield* service;\n'
                '    entries.map(value => { const wrong: string = value; });\n'
                '    const expected: number = yield* text;\n'
                '    (yield* direct).map(value => { const wrong: number = value; });\n'
                '    const loaded = yield* load();\n'
                '    loaded.map(row => { const wrong: string = row.count; });\n'
                '    const { warnings } = yield* report;\n'
                '    warnings.some(warning => { const wrong: number = warning; return false; });\n'
                '    const check: number = yield* status();\n'
                '}\n'
            ),
        },
    ),
    "imported_callable_interface_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "predicate.d.ts": (
                'export interface Predicate<in A> { (value: A): boolean; }\n'
                'export interface Refinement<in A, out B extends A> { (value: A): value is B; }\n'
                'export interface Options { inline?: boolean }\n'
            ),
            "api.d.ts": (
                'import type * as Types from "./predicate";\n'
                'export function numbers(test: Types.Predicate<number> | Types.Options): void;\n'
                'export function strings(test: Types.Predicate<string>): void;\n'
                'export declare const filter: {\n'
                '    <A, B extends A>(test: Types.Refinement<NoInfer<A>, B>): (values: readonly A[]) => B[];\n'
                '    <A>(test: Types.Predicate<NoInfer<A>>): (values: readonly A[]) => A[];\n'
                '    <A, B extends A>(values: readonly A[], test: Types.Refinement<A, B>): B[];\n'
                '    <A>(values: readonly A[], test: Types.Predicate<A>): A[];\n'
                '};\n'
            ),
            "main.ts": (
                'import { filter, numbers, strings } from "./api";\n'
                'interface Local { (value: boolean): void }\n'
                'declare function local(callback: Local): void;\n'
                'local(value => { const wrong: number = value; });\n'
                'numbers(value => { const wrong: string = value; return true; });\n'
                'strings(value => { const wrong: number = value; return true; });\n'
                'filter(value => value === 1)([1, 2]);\n'
                'filter([1, 2], value => value === 1);\n'
            ),
        },
    ),
    "imported_method_returned_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"skipLibCheck":true},"files":["main.ts"]}',
            "api.d.ts": (
                'declare namespace Spec {\n'
                '    interface TestContext<T> { count: number; title: string }\n'
                '    interface Methods<T = never> {\n'
                '        layer: <R>(layer: R) => {\n'
                '            (run: (context: Spec.TestContext<R | T>) => void): void;\n'
                '            (name: string, run: (context: Spec.TestContext<R | T>) => void): void;\n'
                '        };\n'
                '        wrap: () => (run: (value: string) => void) => void;\n'
                '    }\n'
                '}\n'
                'export declare const it: Spec.Methods;\n'
            ),
            "main.ts": (
                'import { it } from "./api";\n'
                'it.layer(0)(context => { const wrong: string = context.count; });\n'
                'it.layer("layer")("test", ({ title }) => { const wrong: number = title; });\n'
                'it.wrap()(value => { const wrong: number = value; });\n'
                'const layer = it.layer("setup");\n'
                'layer("test", context => { const wrong: boolean = context.title; });\n'
            ),
        },
    ),
    "imported_factory_returned_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"skipLibCheck":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export declare function watch(): (fn: (value: string) => void) => void;\n'
                'export declare function choose(source: number): (fn: (value: number) => void) => void;\n'
                'export declare function choose(source: string): (fn: (value: string) => void) => void;\n'
                'export declare const make: (label: string) => (fn: (value: boolean) => void) => void;\n'
                'export declare const open: {\n'
                '    (source: number): (fn: (context: { value: number }) => void) => void;\n'
                '    (source: string): (fn: (context: { value: string }) => void) => void;\n'
                '};\n'
            ),
            "index.ts": 'export { watch, choose, make, open } from "./api";\n',
            "main.ts": (
                'import * as api from "./index";\n'
                'api.watch()(value => { const wrong: number = value; });\n'
                'api.choose(1)(value => { const wrong: string = value; });\n'
                'const selected = api.choose("x");\n'
                'selected(value => { const wrong: number = value; });\n'
                'api.make("x")(value => { const wrong: string = value; });\n'
                'api.open(1)(({ value }) => { const wrong: string = value; });\n'
                'api.open("x")(context => { const wrong: number = context.value; });\n'
            ),
        },
    ),
    "cyclic_library_exports_with_deferred_signatures": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"strict":true,"target":"ES2022","skipLibCheck":true},"files":["main.ts"]}',
            "first.d.ts":
                'import type { Label } from "./second";\n'
                'export type Code = string;\n'
                'export declare function watch(): (observe: (value: Label) => void) => void;\n'
                'export { read } from "./second";\n',
            "second.d.ts":
                'import type { Code } from "./first";\n'
                'export type Label = Code;\n'
                'export declare function read(): readonly Label[];\n',
            "main.ts":
                'import { read, watch } from "./first";\n'
                'read().map(label => { const wrong: number = label; });\n'
                'watch()(label => { const wrong: number = label; });\n',
        },
    ),
    "cyclic_factory_returned_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["a.ts"]}',
            "a.ts": (
                'import { value } from "./b";\n'
                'export function watch(): (fn: (s: string) => void) => void {\n'
                '    return fn => fn(value);\n'
                '}\n'
            ),
            "b.ts": (
                'import { watch } from "./a";\n'
                'export const value = "item";\n'
                'watch()(s => { const wrong: number = s; });\n'
            ),
        },
    ),
    "imported_tuple_result_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "state.d.ts": (
                'declare namespace State {\n'
                '    type Update<T> = T | ((previous: T) => T);\n'
                '    type Apply<T> = (action: T) => void;\n'
                '    type Pair<T> = [T, Apply<Update<T>>];\n'
                '    function create<T>(initial: T | (() => T)): Pair<T>;\n'
                '    function create<T = undefined>(): Pair<T | undefined>;\n'
                '}\n'
                'export = State;\n'
            ),
            "main.ts": (
                'import State = require("./state");\n'
                'const [count, updateCount] = State.create(0);\n'
                'const badCount: string = count;\n'
                'updateCount(previous => { const wrong: string = previous; return previous + 1; });\n'
                'export function local() {\n'
                '    const [label, updateLabel] = State.create(() => "");\n'
                '    const badLabel: number = label;\n'
                '    updateLabel(previous => { const wrong: number = previous; return previous.trim(); });\n'
                '    const [value, update] = State.create<number>();\n'
                '    const wrong: number = value;\n'
                '    update(previous => { const wrong: number = previous; return previous; });\n'
                '    const [, updateDefault] = State.create();\n'
                '    updateDefault(previous => { const wrong: string = previous; return undefined; });\n'
                '    const [rows, setRows] = State.create<ReadonlyArray<{n:number}>>([]);\n'
                '    rows.map(row => { const wrong:string = row.n; });\n'
                '    setRows(prev => prev.filter(row => row.n > 0));\n'
                '}\n'
                'const [nums, setNums] = State.create<number[]>([]);\n'
                'nums.filter(n => { const wrong:string = n; return n > 0; });\n'
                'setNums(prev => prev.map(n => { const wrong:string = n; return n; }));\n'
                'const [fromFactory, setFactory] = State.create(() => ["x"]);\n'
                'fromFactory.map(s => { const wrong:number = s; });\n'
                'setFactory(prev => prev.filter(s => s.length > 0));\n'
                'const [untyped] = State.create<any>([]);\n'
                'untyped.map(value => value);\n'
            ),
        },
    ),
    "imported_string_call_array_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export function normalize(input: string): string;\n'
                'export interface Formatter { normalize(input: string): string; }\n'
            ),
            "main.ts": (
                'import * as api from "./api";\n'
                'export function names(formatter: api.Formatter) {\n'
                '    const fromFunction = api.normalize("a/b").trim().split("/");\n'
                '    fromFunction.map(part => { const wrong: number = part; });\n'
                '    return formatter.normalize("a/b").split("/").filter(part => {\n'
                '        const wrong: number = part;\n'
                '        return part.length > 0;\n'
                '    });\n'
                '}\n'
            ),
        },
    ),
    "overloaded_readers_and_preserved_array_payloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}',
            "lib.ts": """\
export interface Box<T> {
    readonly value: T;
    pipe<U>(f: (self: this) => U): U;
}
export interface Other<T> { readonly other:T }
export declare const derive: {
    <T>(run:(get:()=>number)=>T):Box<T>;
    <T>(input:T):Other<T>;
};
export declare const label: {
    (name:string): <U extends Box<any>>(self:U)=>U;
    <U extends Box<any>>(self:U,name:string):U;
};
export declare const read: {
    <T>(box:Box<T>):T;
    <T,U>(box:Box<T>,f:(value:T)=>U):U;
};
""",
            "model.ts": """\
import {derive,label,type Box} from './lib';
export interface Row { title:string; id:number }
export declare const declared: Box<ReadonlyArray<Row>>;
export const derived=derive((get):ReadonlyArray<Row>=>[]);
export const named=derive((get):ReadonlyArray<Row>=>[]).pipe(label("name"));
""",
            "main.ts": """\
import {read,derive,label,type Box} from './lib';
import {declared, derived, named, type Row} from "./model";
const local=derive((get):ReadonlyArray<Row>=>[]);
declare const states: Box<ReadonlyArray<Row>>;
read(states).map(x=>{const wrong:boolean=x.id;return x.title;});
read(declared).map(x=>{const wrong:boolean=x.id;return x.title;});
read(derived).map(x=>{const wrong:boolean=x.id;return x.title;});
read(named).map(x=>{const wrong:boolean=x.id;return x.title;});
read(local).map(x=>{const wrong:boolean=x.id;return x.title;});
const rows=read(named);
rows.filter(x=>{const wrong:boolean=x.id;return x.title;});
const plain = derive(():string[]=>[]);
read(plain).map(x=>{const wrong:number=x;return x;});
const computed = derive(():{id:number}[]=>[]);
read(computed).map(x=>{const wrong:string=x.id;return x;});
declare function memo<T>(make: () => T, deps: readonly unknown[]): T;
function projected(input: readonly {id: number}[]) {
    const wrapped = memo(() => derive(() => input), [input]);
    read(wrapped).map(row => { const wrong: boolean = row.id; });
    const fields = derive(() => input.map(row => ({ id: row.id })));
    read(fields).map(({ id }) => { const wrong: boolean = id; });
    const values = memo(() => derive(() => input.map(row => ({ row }))), [input]);
    read(values).map(({ row }) => { const wrong: boolean = row.id; });
    const direct = input.map(row => ({ row, id: row.id, visible: true }));
    direct.filter(item => item.visible).map(item => {
        const wrong: string = item.row.id;
        const other: boolean = item.id;
        const valid: boolean = item.visible;
    });
}
""",
        },
    ),
    "generic_reader_array_payloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true,"target":"ES2022"},"files":["main.ts"]}',
            "lib.ts": (
                'export interface Box<A> { readonly value:A }\n'
                'export interface Read { <A>(arg:Box<A>): A; }\n'
                'export declare function derive<A>(read: (get:Read) => A): Box<A>;\n'
                'export declare function make<A>(value:A): Box<A>;\n'
                'export declare const read:Read;\n'
                'export declare const records:Box<readonly {name:string}[]>;\n'
                'export declare function totals():Box<number[]>;\n'
                'export declare const unknowns:Box<unknown[]>;\n'
            ),
            "main.ts": (
                'import {derive,make,type Box,type Read} from "./lib";\n'
                'import * as data from "./lib";\n'
                'data.read(data.records).map(r=>{const wrong:number=r.name;});\n'
                'data.read(data.totals()).map(n=>{const wrong:string=n;});\n'
                'data.read(data.unknowns).map(x=>x.missing);\n'
                'declare const names: Box<readonly string[]>;\n'
                'export const rows = derive(get=>get(names).map(name=>{const wrong:number=name;return name;}));\n'
                'export const chained = derive(get=>get(rows).filter(name=>{const wrong:number=name;return true;}));\n'
                'export function direct(get:Read) {return get(names).map(name=>{const wrong:number=name;return name;});}\n'
                'export const immediate = derive(get=>get(make([1])).map((n,i)=>{const wrong:string=n;const pos:string=i;}));\n'
                'declare const state: Box<readonly { title: string }[]>;\n'
                'export function records(get:Read) {\n'
                '    return get(state).map(row => {const wrong: number = row.title; return row;});\n'
                '}\n'
                'export function shadow(get:(input:Box<readonly string[]>)=>any) {\n'
                '    return get(names).map(name => name);\n'
                '}\n'
                'export function fromProperty(get:Read, input:{lookup(key:string):Box<number[]>}) {\n'
                '    return get(input.lookup("x")).map(n=>{const wrong:string=n;});\n'
                '}\n'
                'interface Local<T> { value: T }\n'
                'interface LocalRead { <T>(x:Local<T>): T }\n'
                'declare function wrap<T>(x:T):Local<T>;\n'
                'declare function apply<T>(f:(read:LocalRead)=>T):Local<T>;\n'
                'declare function readLocal<T>(x:Local<T>):T;\n'
                'const numbers = apply(read => read(wrap([1,2])).map(x=>x));\n'
                'readLocal(numbers).map(x=>{const wrong:string=x;});\n'
                'export function noargs(get:Read, api:{names():Box<string[]>}) {\n'
                '    return get(api.names()).map(s=>{const wrong:number=s;});\n'
                '}\n'
            ),
        },
    ),
    "array_results_of_object_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts","use.ts","generic.ts","local.ts"]}',
            "api.ts": (
                'interface Row { title: string; active: boolean }\n'
                'export function create() {\n'
                '    return {\n'
                '        rows(key: number): Row[] { return [{title:String(key),active:true}]; },\n'
                '        counts: (): readonly number[] => [1, 2],\n'
                '        inferred() { return ["tag"]; },\n'
                '        async later(): Promise<Row[]> { return []; },\n'
                '        text(): string { return "x"; }\n'
                '    };\n'
                '}\n'
            ),
            "main.ts": (
                'import {create} from "./api";\n'
                'const service = create();\n'
                'const a = service.rows(1).map((row, i) => {const wrong: number = row.title; const pos:string=i;return row;});\n'
                'const b = service["counts"]().map(value => {const wrong:string=value;});\n'
                'const c = service.inferred().filter(tag=> {const wrong:number=tag; return true;});\n'
                'async function work() { const rows = await service.later(); return rows.map(row=>{const wrong:number=row.active;}); }\n'
                'function captured(service: ReturnType<typeof create> | null) {\n'
                '   if (!service) return;\n'
                '   return service.rows(2).map(row=>{const wrong:number=row.title;});\n'
                '}\n'
                'function shadow(service:any) { return service.rows(1).map(row => row); }\n'
                'function fixture() { const inner = create(); return {inner,other:1}; }\n'
                'const {inner} = fixture();\n'
                'inner.rows(1).filter(row=>{const wrong:number=row.title;return true;});\n'
                'export function test() { const {inner: local} = fixture(); return local.rows(0).map((row,i)=>{const x:string=i; const y:number=row.active;}); }\n'
            ),
            "decl.ts": (
                'interface Row {ok: boolean}\n'
                'export interface Service {\n'
                '  rows(): readonly Row[];\n'
                '  lookup(flag: string): number[];\n'
                '  lookup(flag: boolean): Row[];\n'
                '  later(): Promise<Row[]>;\n'
                '  choose<T>(v: T): readonly T[];\n'
                '}\n'
                'export declare function getService(): Service;\n'
                'export declare const uncertain: { entries(): unknown[]; anyRows(): any[] };\n'
            ),
            "generic.ts": (
                'import { type Service } from "./decl";\n'
                'type Detail = {name:string};\n'
                'export function read(s:Service, item:Detail) {\n'
                ' const one = s.choose(item).map(row=>{const x:number=row.name;return row;});\n'
                ' const two = s.choose<Detail>(item).map(row=>{const x:number=row.name;return row;});\n'
                ' const three = s.choose({name:"text"}).map(row=>{const x:number=row.name;return row;});\n'
                '}\n'
                'import {uncertain} from "./decl";\n'
                'export function distinctions(s:Service, x:unknown) {\n'
                '  s.choose(x).map(value => value.name);\n'
                '  return [uncertain.entries().map(value => value.name),uncertain.anyRows().map(value=>value.name)];\n'
                '}\n'
            ),
            "local.ts": (
                'interface Row { ok: string }\n'
                'function wrap() { const c = create(); return {c}; }\n'
                'function create() { return { rows(): Row[] { return []; } }; }\n'
                'export const direct=create().rows().map(row=>{const wrong:number=row.ok;});\n'
                'const {c} = wrap();\n'
                'export const wrapped=c.rows().map(row=>{const wrong:number=row.ok;});\n'
            ),
            "use.ts": (
                'import {getService, type Service} from "./decl";\n'
                'export function read(s: Service) {\n'
                '  s.rows().map(row=>{const wrong:number=row.ok;});\n'
                '  s.lookup("").filter(n=>{const wrong:string=n;return true;});\n'
                '  s.lookup(true).map(row=>{const wrong:number=row.ok;});\n'
                '  return s.choose(1).filter(n=>{const wrong:string=n;return true;});\n'
                '}\n'
                'export async function run() {\n'
                '  const rows=await getService().later();\n'
                '  return rows.map(row=>{const wrong:number=row.ok;});\n'
                '}\n'
            ),
        },
    ),
    "inferred_factory_method_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "api.ts": (
                'export function factory() {\n'
                '  function update<T>(seed:T, apply:(item:T, row:{count:number}, ready:boolean)=>void) { apply(seed,{count:1},true); }\n'
                '  const visit=(cb:(name:string)=>void)=>cb("value");\n'
                '  return { update, each:visit };\n'
                '}\n'
                'export function bind<T>(seed:T) { return { read(cb:(value:T)=>void) { cb(seed); } }; }\n'
                'export const bindArrow=<T>(seed:T)=>({ run:(cb:(value:T)=>void)=>cb(seed) });\n'
                'export const shadow=<T>(seed:T)=>({ run:<T>(different:T, cb:(value:T)=>void)=>cb(different) });\n'
                'type Name=boolean; const outside=(cb:(value:Name)=>void)=>cb(true);\n'
                'export function unrelated<Name>(seed:Name) { return {outside}; }\n'
                'export function replacement(anything:any) { const service=factory(); return {...service, each:anything}; }\n'
                'function localBox<T>(seed:T) { return { read(cb:(item:T)=>void) { cb(seed); } }; }\n'
                'localBox(1).read(item=>{const bad:string=item;});\n'
                'const arrowBox=<T>(seed:T)=>({ run:(cb:(item:T)=>void)=>cb(seed) });\n'
                'const local=arrowBox<string>("s"); local.run(item=>{const bad:number=item;});\n'
            ),
            "main.ts": (
                'import {factory,replacement,bind,bindArrow,shadow,unrelated} from "./api";\n'
                'const service=factory();\n'
                'service.update(1,(item,row,ready)=>{const bad:string=item; const nested:string=row.count; const flag:number=ready;});\n'
                'service.update<string>("yes",item=>{const bad:number=item;});\n'
                'service.each(name=>{const bad:boolean=name;});\n'
                'interface RecordValue { details:{ count:number }; tags:string[] } declare const record:RecordValue;\n'
                'bind(record).read(({details,tags})=>{const wrong:string=details.count; tags.map(tag=>{const bad:number=tag;});});\n'
                'const bound=bind(1); bound.read(value=>{const bad:string=value;});\n'
                'const arrow=bindArrow<string>("text"); arrow.run(value=>{const bad:boolean=value;});\n'
                'shadow(1).run("s",value=>{const ok:string=value; const bad:number=value;});\n'
                'unrelated(1).outside(value=>{const ok:boolean=value; const bad:number=value;});\n'
                'replacement(0).each(value=>value);\n'
            ),
        },
    ),
    "imported_method_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export interface Transform<T> {\n'
                '    map<U>(fn: (record: { count: number }, fallback: T) => U): Transform<U>;\n'
                '}\n'
                'export declare function make<T>(input: T): Transform<T>;\n'
                'export declare const task: { visit(fn: (text: string) => void): void };\n'
            ),
            "main.ts": (
                'import { make, task } from "./api";\n'
                'make(1).map((record, fallback) => { const wrong: string = record.count; return fallback; });\n'
                'task.visit(text => { const wrong: boolean = text; });\n'
            ),
        },
    ),
    "imported_overloaded_method_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "callback.d.ts": (
                'export type Named = (name: string) => void;\n'
                'export type Async<T = unknown> = (name: number) => T | undefined;\n'
                'export interface Options { active?: boolean }\n'
            ),
            "barrel.d.ts": 'export type { Named as Callback, Async, Options } from "./callback";\n',
            "api.d.ts": (
                'import type { Async, Callback, Options } from "./barrel";\n'
                'interface Actions {\n'
                '    register(path: string, callback: Callback | Options): void;\n'
                '    register<T>(module: Promise<T>, callback: Async<T> | Options): void;\n'
                '    register(path: string, name: string, callback: (value: boolean) => void): void;\n'
                '}\n'
                'export const actions: Actions;\n'
                'export function visit(callback: Callback | Options): void;\n'
                'export function inline(callback: ((value: number) => void) | Options): void;\n'
            ),
            "main.ts": (
                'import { actions, inline, visit } from "./api";\n'
                'actions.register("label", value => { const wrong: number = value; });\n'
                'actions.register(import("./api"), value => { const wrong: string = value; return undefined; });\n'
                'actions.register<typeof import("./api")>(import("./api"), value => { const wrong: string = value; return undefined; });\n'
                'actions["register"]("label", "name", value => { const wrong: number = value; });\n'
                'visit(value => { const wrong: number = value; });\n'
                'inline(value => { const wrong: string = value; });\n'
            ),
        },
    ),
    "shared_callback_property_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'interface Pair0 { value: number }\n'
                + ''.join(
                    f'interface Pair{level} {{ value: number; left: Pair{level - 1}; right: Pair{level - 1} }}\n'
                    for level in range(1, 25)
                )
                + 'export declare function consume(callback: (node: Pair24) => void): void;\n'
            ),
            "main.ts": (
                'import { consume } from "./api";\n'
                'consume(node => {\n'
                '    const valid: number = node.right.left.value;\n'
                '    const wrong: string = node.left.right.value;\n'
                '});\n'
            ),
        },
    ),
    "recursive_callback_property_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "api.d.ts": (
                'export interface Branch { kind: "branch"; parent: Node; value: number }\n'
                'export interface Leaf { kind: "leaf"; parent: Node; value: number }\n'
                'export type Node = Branch | Leaf;\n'
                'export interface Link { next: Link; id: number }\n'
                'export declare function visit(cb: (node: Node, link: Link) => void): void;\n'
            ),
            "main.ts": (
                'import { visit } from "./api";\n'
                'visit((node, link) => {\n'
                '    const id: string = link.next.next.id;\n'
                '    const value: string = node.parent.parent.value;\n'
                '});\n'
            ),
        },
    ),
    "no_implicit_any_override": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"noImplicitAny":false,"outDir":"dist"},'
                             '"files":["index.ts"]}',
            "base.json": '{"compilerOptions":{"target":"ES2022","strict":true}}',
            "index.ts": 'export function identity(value) { return value; }\n'
                        'export const arrow = value => value;\n',
        },
    ),
    "explicit_library_selection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"lib":["ESNext"]},"files":["index.ts"]}',
            "base.json": '{"compilerOptions":{"target":"ES2022","lib":["ESNext","DOM"]}}',
            "index.ts": 'export const values: ReadonlySet<number> = new Set([1]);\n'
                        'export type Missing = AbortSignal;\n',
        },
    ),
    "import_after_class_expression_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts": 'import { double } from "./values";\nexport const result = double("no");\n',
            "values.ts": 'export const Example = class { constructor(value: string) {} };\n'
                         'export function double(value: number): number { return value * 2; }\n',
        },
    ),
    "top_level_await_options": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2016","module":"ESNext"},"files":["index.ts"]}',
            "index.ts": "export const ready = await 1;\n",
        },
    ),
    "top_level_await_forced_module": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2017","module":"ESNext",'
                             '"moduleDetection":"force","outDir":"dist"},"files":["index.ts"]}',
            "index.ts": "const ready = await 1;\n",
        },
    ),
    "exported_destructuring": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},"files":["index.ts"]}',
            "values.ts": 'export const { count, label } = { count: 1, label: "ready" };\n',
            "index.ts": 'import { count, label } from "./values";\n'
                        'export const text: string = label + count;\n',
        },
    ),
    "global_augmentation": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},'
                             '"files":["consumer.ts","globals.ts"]}',
            "globals.ts": 'export {};\n'
                          'declare global {\n'
                          '    type WidgetMode = string;\n'
                          '    const widgetMode: string;\n'
                          '    interface Window { widgetMode: WidgetMode }\n'
                          '    interface Window { widgetCount: number }\n'
                          '}\n',
            "consumer.ts": 'export const mode: WidgetMode = widgetMode;\n'
                           'export const copy: typeof widgetMode = mode;\n',
        },
    ),
    "switch_imported_discriminant_fallthrough": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "parts.d.ts": (
                'export interface Text { kind: "text"; value: number; }\n'
                'export interface Single { kind: "single"; parts: readonly string[]; code: number; }\n'
                'export interface Double { kind: "double"; parts: readonly string[]; code: number; }\n'
                'export interface Locale { kind: "locale"; parts: readonly string[]; code: number; }\n'
                'export type Part = Text | Single | Double | Locale;\n'
            ),
            "main.ts": (
                'import type { Part } from "./parts";\n'
                'export function grouped(values: readonly Part[]) {\n'
                '    for (const part of values) {\n'
                '        switch (part.kind) {\n'
                '            case "single":\n'
                '            case "double":\n'
                '            case "locale": {\n'
                '                const wrong: string = part.code;\n'
                '                for (const child of part.parts) { const wrong: number = child; }\n'
                '                break;\n'
                '            }\n'
                '            case "text": part.parts; break;\n'
                '        }\n'
                '        part.parts;\n'
                '    }\n'
                '}\n'
                'export function fallthrough(part: Part) {\n'
                '    switch (part["kind"]) {\n'
                '        case "single": part.parts;\n'
                '        case "double": part.parts; break;\n'
                '        default: break;\n'
                '    }\n'
                '}\n'
                'export function defaultFallthrough(part: Part) {\n'
                '    switch (part.kind) {\n'
                '        case "text": part.value;\n'
                '        default: part.parts;\n'
                '    }\n'
                '}\n'
                'export function missingInOneCase(part: Part) {\n'
                '    switch (part.kind) {\n'
                '        case "text":\n'
                '        case "double": part.parts; break;\n'
                '    }\n'
                '}\n'
                'type Tagged = { kind: "a" } | { kind: "b" };\n'
                'export function complete(part: Tagged | null | undefined): string {\n'
                '    switch (part?.kind) { case "a": case "b": return part.kind; case undefined: return ""; }\n'
                '}\n'
                'export function missing(part?: Tagged): string {\n'
                '    switch (part?.kind) { case "a": case "b": return part.kind; }\n'
                '}\n'
                'export function optional(part: { kind: string | null } | undefined, name: string) {\n'
                '    if (part?.kind === name.trim().toLowerCase()) { part.kind; }\n'
                '    switch (part?.kind) {\n'
                '        case name: part.kind; break;\n'
                '        case null: part.kind; break;\n'
                '        case undefined: part.kind;\n'
                '        case "text": part.kind; break;\n'
                '    }\n'
                '}\n'
            ),
        },
    ),
    "switch_imported_union_exhaustiveness": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "nodes.ts":
                'type Leaf = { kind: "leaf"; count: number };\n'
                'export type Node = Leaf | { kind: "branch" | "root"; children: Node[] };\n'
                'export type Optional = Node | { kind?: "other" };\n'
                'export type Open = Node | { kind: string };\n',
            "main.ts":
                'import type { Node, Optional, Open } from "./nodes";\n'
                'function complete(value: Node): number {\n'
                '    switch (value.kind) { case "leaf": case "branch": case "root": return 1; }\n'
                '}\n'
                'function incomplete(value: Node): number {\n'
                '    switch (value["kind"]) { case "leaf": case "branch": return 1; }\n'
                '}\n'
                'function optional(value: Optional): number {\n'
                '    switch (value.kind) { case "leaf": case "branch": case "root": case "other": return 1; }\n'
                '}\n'
                'function coversOptional(value: Optional): number {\n'
                '    switch (value.kind) { case "leaf": case "branch": case "root": case "other": case undefined: return 1; }\n'
                '}\n'
                'function broad(value: Open): number {\n'
                '    switch (value.kind) { case "leaf": case "branch": case "root": return 1; }\n'
                '}\n',
        },
    ),
    "switch_nullish_coalescing": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "modes.d.ts": 'export type Mode = "waiting" | "running" | null;\n'
                          'export interface Settings { mode?: "waiting" | "running" }\n',
            "main.ts":
                'import type { Mode, Settings } from "./modes";\n'
                'function complete(mode: Mode): number {\n'
                '    switch (mode ?? "auto") { case "waiting": case "running": case "auto": return 1; }\n'
                '}\n'
                'function missingFallback(mode: Mode): number {\n'
                '    switch (mode ?? "auto") { case "waiting": case "running": return 1; }\n'
                '}\n'
                'function nonnull(mode: "waiting" | "running"): number {\n'
                '    switch (mode ?? "auto") { case "waiting": case "running": return 1; }\n'
                '}\n'
                'function optional(input: Settings, fallback?: "auto"): number {\n'
                '    switch ((input.mode ?? fallback) ?? "auto") {\n'
                '        case "waiting": case "running": case "auto": return 1;\n'
                '    }\n'
                '}\n'
                'function open(mode: Mode, fallback: string): number {\n'
                '    switch (mode ?? fallback) { case "waiting": case "running": case "auto": return 1; }\n'
                '}\n',
        },
    ),
    "switch_nested_discriminants": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "types.ts": """export type State = { kind: "ok" } | { kind: "error" };
export interface Box { state: State }
export interface Nullable { state: State | null }
export type MaybeState = State | null;
""",
            "main.ts": """import type { Box, Nullable, MaybeState } from "./types";
type Variant = { kind: "left" } | { kind: "right" };
type Marked = Variant & { id: string };
export const complete = (x: Marked): number => {
    switch (x.kind) { case "left": case "right": return 1; }
};
export function nested(x: Box): number {
    switch (x["state"].kind) { case "ok": case "error": return 1; }
}
export function partial(x: Box): number {
    switch (x.state.kind) { case "ok": return 1; }
}
export function guarded(x?: Box): number {
    if (!x) return 0;
    switch (x.state.kind) { case "ok": case "error": return 1; }
}
export function optional(x?: Box): number {
    switch (x?.state.kind) { case "ok": case "error": return 1; }
}
export function nullable(x: Nullable): number {
    switch (x.state?.kind) { case "ok": case "error": return 1; }
}
export function directNullable(x: MaybeState): number {
    switch (x?.kind) { case "ok": case "error": return 1; }
}
export function redundant(x: Box): number {
    switch (x.state?.kind) { case "ok": case "error": return 1; }
}
export function handlesUndefined(x: Nullable): number {
    switch (x.state?.kind) { case undefined: case "ok": case "error": return 1; }
}
export function changed(x: { state?: Variant }, replacement?: Variant): number {
    if (x.state === undefined) return 0;
    x.state = replacement;
    switch (x.state?.kind) { case "left": case "right": return 1; }
}
export function mixed(x: Marked | { kind: "third" }): number {
    switch (x.kind) { case "left": case "right": return 1; }
}
export function loose(x: Variant & any): number {
    switch (x.kind) { case "left": case "right": return 1; }
}
""",
        },
    ),
    "switch_filtered_literal_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","shadow.ts"]}',
            "options.ts": 'export type Option = "local" | "remote" | "other";\n',
            "main.ts":
                'import type { Option } from "./options";\n'
                'type Allowed = Extract<Option, "local" | "absent" | "remote">;\n'
                'type Route = Allowed | "manual";\n'
                'function all(x: Route): number { switch (x) { case "remote": case "local": case "manual": return 1; } }\n'
                'function partial(x: Allowed): number { switch (x) { case "remote": return 1; } }\n'
                'function omit(x: Exclude<Option, "local" | "absent">): number { switch (x) { case "other": case "remote": return 1; } }\n'
                'function partialOmit(x: Exclude<Option, "remote">): number { switch (x) { case "other": return 1; } }\n'
                'function flags(x: Exclude<boolean | 1, true>): number { switch (x) { case false: case 1: return 1; } }\n'
                'function nullish(x: Extract<1 | null | undefined, 1 | undefined>): number { switch (x) { case 1: case undefined: return 1; } }\n'
                'function disjoint(x: Extract<Option, "absent">): number { switch (x) { case "absent": return 1; } }\n'
                'function open(x: Extract<any, "local">): number { switch (x) { case "local": return 1; } }\n',
            "shadow.ts":
                'export type Extract<T, U> = T;\n'
                'function other(x: Extract<"a" | "b", "b">): number { switch (x) { case "b": return 1; } }\n',
        },
    ),
    "switch_imported_literal_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "actions.ts":
                'type Start = "start";\n'
                'export type Action = Start | "stop";\n',
            "relay.ts":
                'import type { Action } from "./actions";\n'
                'export type { Action as Operation } from "./actions";\n'
                'export type Result = Action | boolean | undefined;\n'
                'export type Broad = Action | number;\n',
            "main.ts":
                'import type * as Types from "./relay";\n'
                'import type { Operation } from "./relay";\n'
                'export function label(mode: Types.Operation): string {\n'
                '    let result: string;\n'
                '    switch (mode) { case "start": result = "A"; break; case "stop": result = "B"; }\n'
                '    return result;\n'
                '}\n'
                'export function complete(mode: Types.Result): number {\n'
                '    switch (mode) { case "start": case "stop": case true: case false: case undefined: return 1; }\n'
                '}\n'
                'export function partial(mode: Operation): number {\n'
                '    switch (mode) { case "start": return 1; }\n'
                '}\n'
                'export function broad(mode: Types.Broad): number {\n'
                '    switch (mode) { case "start": case "stop": case 1: return 1; }\n'
                '}\n',
        },
    ),
    "switch_projected_const_tuple_literals": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "factory.d.ts":
                'interface Choices<T extends ReadonlyArray<string | number>> { readonly Value: T[number]; }\n'
                'export declare function choices<const T extends ReadonlyArray<string | number>>(values: T): Choices<T>;\n'
                'export declare function wide<T extends ReadonlyArray<string>>(values: T): Choices<T>;\n'
                'interface Output<T> { readonly Value: T; }\n'
                'type Fields = Record<string, Output<unknown>>;\n'
                'type Values<F extends Fields> = { [K in keyof F]: F[K]["Value"] };\n'
                'export declare const title: Output<string>;\n'
                'export declare function record<const F extends Fields>(fields: F): Output<Values<F>>;\n',
            "modes.ts":
                'import * as Factory from "./factory";\n'
                'const mode = Factory.choices(["idle", "ready", 1]);\n'
                'export type Mode = typeof mode.Value;\n'
                'export function inline(value: typeof mode.Value): string {\n'
                '    switch (value) { case "idle": case "ready": case 1: return "ok"; }\n'
                '}\n'
                'const rows = [{id:"a"},{id:"b"}] as const satisfies ReadonlyArray<{ id:string }>;\n'
                'const ids = Factory.choices(rows.map(row => row.id));\n'
                'export type Id = typeof ids.Value;\n'
                'export function mapped(id: Id): number { switch (id) { case "a": case "b": return 1; } }\n'
                'export function missing(id: typeof ids.Value): number { switch (id) { case "a": return 1; } }\n'
                'const wide = Factory.choices(rows.map((row): string => row.id));\n'
                'export function widened(id: typeof wide.Value): number { switch (id) { case "a": case "b": return 1; } }\n'
                'const settings = Factory.record({ mode, title: Factory.title });\n'
                'export type Settings = typeof settings.Value;\n'
                'export function local(value: Mode): string {\n'
                '    switch (value) { case "idle": case "ready": case 1: return "ok"; }\n'
                '}\n'
                'const input = ["a", "b"] as const;\n'
                'const alias = input;\n'
                'const letters = Factory.choices(alias);\n'
                'export type Letters = typeof letters.Value;\n'
                'const values = ["x", "y"];\n'
                'const loose = Factory.choices(values);\n'
                'const ordinary = Factory.wide(["x", "y"]);\n'
                'export type Loose = typeof loose.Value;\n'
                'export type Ordinary = typeof ordinary.Value;\n',
            "main.ts":
                'import type { Mode, Letters, Loose, Ordinary, Settings } from "./modes";\n'
                'export function complete(value: Mode): string {\n'
                '    let label: string;\n'
                '    switch (value) { case 1: case "ready": case "idle": label = "ok"; break; }\n'
                '    return label;\n'
                '}\n'
                'export function letters(value: Letters): string {\n'
                '    switch (value) { case "a": case "b": return "ok"; }\n'
                '}\n'
                'export function partial(value: Mode): string {\n'
                '    switch (value) { case 1: case "idle": return "ok"; }\n'
                '}\n'
                'export function settings(value: Settings): string {\n'
                '    switch (value.mode) { case 1: case "ready": case "idle": return "ok"; }\n'
                '}\n'
                'export function broad(value: Loose): string {\n'
                '    switch (value) { case "x": case "y": return "ok"; }\n'
                '}\n'
                'export function ordinary(value: Ordinary): string {\n'
                '    switch (value) { case "x": case "y": return "ok"; }\n'
                '}\n',
        },
    ),
    "global_namespace_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},'
                             '"files":["main.ts","globals.d.ts","augmentation.ts","ambient.d.ts","shadow.ts"]}',
            "globals.d.ts": 'declare namespace Runtime { namespace Options { type Count = number; } }\n',
            "augmentation.ts": 'export {};\n'
                               'declare global { namespace Runtime { namespace Options { type Label = string; } } }\n'
                               'declare namespace PrivateRuntime { type State = number; }\n'
                               'const merged: Runtime.Options.Count = "wrong";\n',
            "ambient.d.ts": 'declare module "runtime" {\n'
                            '    global { namespace Runtime { namespace Options { type Enabled = boolean; } } }\n'
                            '}\n',
            "main.ts": 'export {};\n'
                       'const count: Runtime.Options.Count = "wrong";\n'
                       'const label: Runtime.Options.Label = 1;\n'
                       'const enabled: Runtime.Options.Enabled = 1;\n'
                       'const missing: Runtime.Options.Missing = 1;\n'
                       'const deep: Runtime.Missing.Deep = 1;\n'
                       'const local: PrivateRuntime.State = 1;\n',
            "shadow.ts": 'export {};\n'
                         'declare namespace Runtime { type State = number; }\n'
                         'const missing: Runtime.Options = "wrong";\n'
                         'const state: Runtime.State = 1;\n',
        },
    ),
    "json_module_imports": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler","strict":true}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"noEmit":true},"files":["src/main.ts"]}',
            "src/main.ts": 'import data, { count, label } from "../data.json";\n'
                           'import enabled from "../flag.json";\n'
                           'import * as options from "../data.json";\n'
                           'const wrongCount: string = count;\n'
                           'const wrongLabel: number = label;\n'
                           'const wrongFlag: number = enabled;\n'
                           'const wrongNamespace: string = options.count;\n'
                           'export { data };\n',
            "data.json": '{"count":2,"label":"ready"}',
            "flag.json": 'true',
        },
    ),
    "json_module_property_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler","strict":true,'
                             '"noUncheckedIndexedAccess":true,"noEmit":true},"files":["main.ts"]}',
            "data.json": '{"settings":{"title":"demo","enabled":true},"nums":[1,2]}',
            "barrel.ts": 'export { default as data, settings } from "./data.json";\n',
            "main.ts": 'import { data, settings } from "./barrel";\n'
                       'import * as raw from "./data.json";\n'
                       'const title: number = data.settings.title;\n'
                       'const enabled: string = settings["enabled"];\n'
                       'const namespaceTitle: number = raw.settings.title;\n'
                       'const first: number = data.nums[0];\n'
                       'type Setting = "title" | "enabled";\n'
                       'export function indexed(setting: Setting, index: number) {\n'
                       '    const wrong: number = settings[setting];\n'
                       '    const key = "enabled";\n'
                       '    const wrongKey: string = settings[key];\n'
                       '    const wrongIndex: number = data.nums[index];\n'
                       '}\n'
                       'data.nums.map((value) => { const wrong: string = value; });\n'
                       'export { title, enabled, namespaceTitle, first };\n',
        },
    ),
    "abstract_classes_and_ambient_accessors": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"noImplicitOverride":true,"outDir":"dist"},"files":["input.ts"]}',
            "base.d.ts":
                'export declare abstract class External {\n'
                '    constructor(value: string);\n'
                '    abstract get label(): string;\n'
                '    private get internal();\n'
                '    get paired();\n'
                '    set paired(value: number);\n'
                '    abstract render(): string;\n'
                '}\n',
            "input.ts":
                'import { External } from "./base";\n'
                'declare class LegacyGetter { protected get untyped(); get paired(); set paired(value: number); }\n'
                'abstract class Base {\n'
                '    abstract key: number;\n'
                '    abstract get value(): string;\n'
                '    concrete(): number { return 1; }\n'
                '}\n'
                'new Base(1);\n'
                'new External(2);\n'
                'class Missing extends Base {}\n'
                'class Partial extends Base { key = 0; }\n'
                'class AlsoMissing extends Partial {}\n'
                'abstract class Later extends Base { key = 1; }\n'
                'abstract class Redefined extends Base { abstract key: number; }\n'
                'class Implemented extends Later { get value(): string { return "value"; } }\n'
                'class Remote extends External {}\n'
                'const Expression = class extends External {};\n'
                'class Invalid { abstract property: number; abstract method(): string; }\n'
                'abstract class InvalidMembers {\n'
                '    abstract method(): string { return ""; }\n'
                '    abstract property = 1;\n'
                '    abstract static other(): void;\n'
                '    private abstract hidden(): void;\n'
                '}\n'
                'export default abstract class Final {\n'
                '    abstract run(): number\n'
                '}\n'
                'export function scoped() { abstract class Local {} new Local(); }\n',
        },
    ),
    "umd_namespace_qualified_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","shadow.ts","api.d.ts"]}',
            "api.d.ts":
                'declare namespace Internal { type Unit = number; interface Box<T> { value: T } }\n'
                'declare namespace Internal { namespace Nested { type Label = string; } }\n'
                'declare namespace Private { type Label = string; }\n'
                'export = Internal;\n'
                'export as namespace Public;\n',
            "main.ts":
                'export {};\n'
                'const unit: Public.Unit = "wrong";\n'
                'const label: Public.Nested.Label = 3;\n'
                'const box: Public.Box<number> = { value: 1 };\n'
                'type Missing = Public.Absent;\n'
                'type NestedMissing = Public.Nested.Absent;\n'
                'type InternalOnly = Private.Label;\n',
            "shadow.ts":
                'export {};\n'
                'declare namespace Public { type State = boolean; }\n'
                'type HiddenByLocal = Public.Unit;\n',
        },
    ),
    "commonjs_declaration_interop": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "api.d.ts":
                'declare function read(key: string): number;\n'
                'declare namespace read {\n'
                '    const enabled: boolean;\n'
                '    interface Options { key: string }\n'
                '}\n'
                'export = read;\n'
                'export as namespace Reader;\n',
            "bridge.d.ts":
                'import Reader = require("./api");\n'
                'export = Reader;\n',
            "input.ts":
                'import api = require("./bridge");\n'
                'import type Types = require("./api");\n'
                'import read, { enabled } from "./bridge";\n'
                'import * as namespace from "./api";\n'
                'const wrongCall: string = api("key");\n'
                'const wrongProperty: string = api.enabled;\n'
                'const wrongDefault: string = read("key");\n'
                'const wrongNamed: string = enabled;\n'
                'const wrongNamespace: string = namespace.enabled;\n'
                'const options: Types.Options = { key: "key" };\n'
                'api(1);\n'
                'Types("key");\n'
                'export = api;\n',
        },
    ),
    "commonjs_preserve_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"Preserve","target":"ES2022","strict":true,"outDir":"dist"},"files":["entry.ts","bridge.ts","object.ts"]}',
            "node_modules/split/package.json": '{"name":"split","exports":{".":{"import":{"types":"./read.d.mts"},"require":{"types":"./read.d.cts"}}}}',
            "node_modules/split/read.d.mts": 'export default function read(key: number): boolean;\n',
            "node_modules/split/read.d.cts": 'declare function read(key: string): number;\nexport = read;\n',
            "entry.ts":
                'import read = require("split");\n'
                'import type Unused = require("split");\n'
                'const value: string = read("key");\n'
                'export type Result = number;\n'
                'export = value;\n',
            "bridge.ts": 'export import read = require("split");\n',
            "object.ts": 'export = { count: 1 };\n',
        },
    ),
    "commonjs_nodenext_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"NodeNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts","legacy.cts"]}',
            "package.json": '{"type":"module"}',
            "api.d.cts": 'declare function read(key: string): number;\nexport = read;\n',
            "input.ts":
                'const __require = 0;\n'
                'const _createRequire = 1;\n'
                'import read = require("./api.cjs");\n'
                'const value = read("key");\n'
                'export = value;\n',
            "legacy.cts":
                'import api = require("./api.cjs");\n'
                'export = api;\n',
        },
    ),
    "assertion_signatures": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "assertions.d.ts":
                'export declare function invariant(value: unknown): asserts value;\n'
                'export declare const isText: (value: unknown) => asserts value is string;\n'
                'export declare const present: <T>(value: T) => asserts value is NonNullable<T>;\n',
            "input.ts":
                'import { invariant, isText, present } from "./assertions";\n'
                'import * as assertions from "./assertions";\n'
                'declare function shape(value: unknown): asserts value is { key: number };\n'
                'const inferred = (value: unknown): asserts value => {};\n'
                'const methods: { text(value: unknown): asserts value is string; } = { text: isText };\n'
                'declare const project: ({ name }?: { name: string }, [count]?: [number]) => string;\n'
                'const wrongProjection: number = project({ name: "value" }, [1]);\n'
                'type Missing = (value: unknown) => asserts other;\n'
                'type Incompatible = (value: number) => asserts value is string;\n'
                'declare const moduleValue: string | number;\n'
                'isText(moduleValue);\n'
                'const badModule: number = moduleValue;\n'
                'export function run(first: string | number, second: unknown, third: string | undefined, fourth: unknown, f: typeof isText) {\n'
                '    invariant(typeof first === "number");\n'
                '    const wrongFirst: string = first;\n'
                '    assertions.isText(second);\n'
                '    const wrongSecond: number = second;\n'
                '    inferred(third);\n'
                '    present(third);\n'
                '    const wrongThird: number = third;\n'
                '    shape(fourth);\n'
                '    const wrongField: string = fourth.key;\n'
                '    methods.text(second);\n'
                '    f(second);\n'
                '    (true ? isText : isText)(second);\n'
                '    const result: boolean = isText(first);\n'
                '    if (isText(first)) {}\n'
                '}\n',
        },
    ),
    "imported_assertion_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts"]}',
            "global.d.ts": (
                'export {};\n'
                'declare global {\n'
                '    namespace Checks {\n'
                '        type Marker = string;\n'
                '        export type { Marker as Hint };\n'
                '        export interface Assert {\n'
                '            defined<T>(value: T, message?: string): asserts value is Exclude<T, undefined>;\n'
                '        }\n'
                '    }\n'
                '}\n'
            ),
            "checks.d.ts": (
                'import "./global";\n'
                'export declare const check: Checks.Assert;\n'
                'interface Narrower { text(value: unknown): asserts value is string; }\n'
                'export declare const narrow: Narrower;\n'
            ),
            "public.ts": 'export * from "./checks";\n',
            "main.ts": (
                'import { check, narrow } from "./public";\n'
                'export function read(values: { text: string }[], maybe: string | null | undefined, value: unknown) {\n'
                '    const row = values.find(item => item.text !== "");\n'
                '    check.defined(row, "row");\n'
                '    const label = row.text;\n'
                '    check.defined(maybe);\n'
                '    const retainedNull: string | null = maybe;\n'
                '    const required: string = maybe;\n'
                '    narrow.text(value);\n'
                '    const numeric: number = value;\n'
                '}\n'
            ),
        },
    ),
    "constructor_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "constructors.d.ts":
                'export declare const RecordCtor: new (value: number) => { text: string };\n'
                'export declare const GenericCtor: new <T extends string | number = string>(value?: T) => T;\n'
                'export declare const AbstractCtor: abstract new (value: string) => object;\n'
                'export declare class Ambient { constructor(value: number) }\n',
            "input.ts":
                'import { RecordCtor, GenericCtor, AbstractCtor, Ambient } from "./constructors";\n'
                'import * as constructors from "./constructors";\n'
                'type Flat = new (value: number, extra?: string) => string;\n'
                'declare const FlatCtor: Flat;\n'
                'const wrongFlat: number = new FlatCtor(1);\n'
                'new FlatCtor("bad");\n'
                'new FlatCtor();\n'
                'FlatCtor(1);\n'
                'interface InterfaceCtor { new(value: number): { text: string }; }\n'
                'declare const LocalCtor: InterfaceCtor;\n'
                'const wrongLocal: number = new LocalCtor(1).text;\n'
                'const wrongImported: number = new RecordCtor(1).text;\n'
                'const wrongNamespace: number = new constructors.RecordCtor(1).text;\n'
                'new RecordCtor("wrong");\n'
                'RecordCtor(1);\n'
                'const wrongDefault: number = new GenericCtor();\n'
                'const wrongInferred: string = new GenericCtor(1);\n'
                'const wrongExplicit: number = new GenericCtor<string>("text");\n'
                'new GenericCtor<boolean>(false);\n'
                'new AbstractCtor("x");\n'
                'new Ambient("wrong");\n'
                'declare const Callable: (value: number) => string;\n'
                'new Callable(1);\n'
                'export const local = (ctor: Flat) => new ctor("wrong");\n',
        },
    ),
    "function_type_predicates": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "guards.ts":
                'export type Guard = (value: unknown) => value is string;\n'
                'export const isText: Guard = (value): value is string => typeof value === "string";\n'
                'export declare const nonnull: <T>(value: T) => value is NonNullable<T>;\n',
            "input.ts":
                'import { isText, nonnull } from "./guards";\n'
                'const result: string = isText(1);\n'
                'type Combined = (value: unknown) => value is string | number;\n'
                'type Missing = (value: unknown) => absent is number;\n'
                'type Incompatible = (value: number) => value is boolean;\n'
                'export function narrow(input: string | number, missing: string | undefined, mixed: string | number | boolean, guard: Combined) {\n'
                '    if (isText(input)) { const wrong: number = input; }\n'
                '    else { const wrong: string = input; }\n'
                '    if (nonnull(missing)) { const wrong: number = missing; }\n'
                '    else { const wrong: string = missing; }\n'
                '    if (!guard(mixed)) { const wrong: number = mixed; }\n'
                '}\n',
        },
    ),
    "record_type_predicate_narrowing": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true,'
                             '"noPropertyAccessFromIndexSignature":true},"files":["input.ts"]}',
            "guard.d.ts":
                'export declare function isRecord(value: unknown): value is Record<string, unknown>;\n',
            "input.ts":
                'import { isRecord } from "./guard";\n'
                'type Counts = Readonly<Record<string, number>>;\n'
                'declare function isCounts(value: unknown): value is Counts;\n'
                'export function read(value: unknown, key: string) {\n'
                '    if (!isCounts(value)) { value[key]; return; }\n'
                '    const wrong: string = value[key];\n'
                '    const count = value.total;\n'
                '    return count;\n'
                '}\n'
                'const isFlags = (value: unknown): value is Record<string, boolean> => typeof value === "object";\n'
                'export function readFlags(value: unknown, key: string, guard: (value: unknown) => value is Counts) {\n'
                '    if (isFlags(value)) { const wrong: string = value[key]; }\n'
                '    else if (guard(value)) { const wrong: boolean = value[key]; }\n'
                '}\n'
                'export function imported(value: unknown) {\n'
                '    if (!isRecord(value)) return;\n'
                '    return value["amount"];\n'
                '}\n',
        },
    ),
    "namespace_imported_type_guards": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "guards.d.ts":
                'export declare function object(value: unknown): value is { [key: PropertyKey]: unknown };\n'
                'export declare function text(value: unknown): value is string;\n',
            "barrel.ts": 'export * as Check from "./guards";\n',
            "main.ts":
                'import { Check } from "./barrel";\n'
                'export function field(input: unknown) {\n'
                '    if (!Check.object(input)) return;\n'
                '    return input.label;\n'
                '}\n'
                'export function branch(input: string | number) {\n'
                '    if (Check.text(input)) { const wrong: number = input; }\n'
                '    else { const wrong: string = input; }\n'
                '}\n'
                'export function shadow(input: unknown, Check: {object(value: unknown): boolean}) {\n'
                '    if (Check.object(input)) return input.label;\n'
                '}\n',
        },
    ),
    "quoted_module_export_names": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "lib.ts":
                'const count: number = 1;\n'
                'const word: string = "hello";\n'
                'export { count as "count-a", word as "two words", word as "f\\u006fo" };\n',
            "barrel.ts":
                'export { "count-a" as "aliased count" } from "./lib";\n'
                'export * as "all names" from "./lib";\n',
            "input.ts":
                'import { "count-a" as size, "two words" as word, foo, "not exported" as absent } from "./lib";\n'
                'import { "aliased count" as renamed, "all names" as everything } from "./barrel";\n'
                'import * as lib from "./lib";\n'
                'const count: string = size;\n'
                'const text: number = word;\n'
                'const escaped: number = foo;\n'
                'const alias: string = renamed;\n'
                'const throughNamespace: number = everything["two words"];\n'
                'const bracket: number = lib["two words"];\n'
                'const unicode: number = lib["f\\u006fo"];\n'
                'const missing = lib["missing name"];\n',
        },
    ),
    "large_namespace_member_lookup": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["scope.ts"]}',
            "scope.ts": (
                'declare namespace Brackets {\n'
                '    type Shared = number; const Shared: string; type Root = Shared;\n'
                '    namespace Inner { type Shared = boolean; const Shared: bigint; const inner: Shared; }\n'
                '    const root: Root;\n'
                '    namespace Sibling { type Shared = string; const sibling: Shared; }\n'
                '    interface Box { id: number; } interface Box { active: boolean; }\n'
                '    function pick(value: number): string; function pick(value: string): number;\n'
                '    class Both { id: number; } type Tag = string; const selected: Tag; const size: number;\n'
                '}\n'
                'const root: string = Brackets.root;\n'
                'const wrong: number = Brackets.Shared;\n'
                'const nested: string = Brackets.Inner.inner;\n'
                'const sibling: boolean = Brackets.Sibling.sibling;\n'
                'const inner: number = Brackets.Inner.Shared;\n'
                'const selected: boolean = Brackets.selected;\n'
                'const unknown = Brackets.missing;\n'
            ),
        },
    ),
    "import_merged_runtime_namespace": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true},"files":["input.ts"]}',
            "lib.ts":
                'export namespace Data { export type Key = number; }\n'
                'export namespace Data.Model {\n'
                '    export const count = 42;\n'
                '    const secret = true;\n'
                '    export function size(n: number): number { return n + count; }\n'
                '}\n'
                'export namespace Data {\n'
                '    export namespace Model {\n'
                '        export const label = "model";\n'
                '        export const delta = count + 1;\n'
                '    }\n'
                '    export const enabled = true;\n'
                '}\n',
            "input.ts":
                'import { Data } from "./lib";\n'
                'const count: string = Data.Model.count;\n'
                'const label: number = Data.Model.label;\n'
                'const delta: boolean = Data.Model.delta;\n'
                'const size: string = Data.Model.size(1);\n'
                'const enabled: string = Data.enabled;\n'
                'const key: Data.Key = 1;\n'
                'const secret = Data.Model.secret;\n',
        },
    ),
    "ambient_namespaces": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "lib.d.ts":
                'export declare namespace Config {\n'
                '    type Count = number;\n'
                '    const count: Count;\n'
                '    function read(value: Count): string;\n'
                '    namespace Inner { const text: string; type Enabled = boolean; }\n'
                '}\n'
                'export interface Merge { id: number; }\n'
                'export declare namespace Merge { type Value = string; }\n'
                'declare function callable(): number;\n'
                'declare namespace callable { const description: string; }\n'
                'export { callable as default };\n'
                'export declare namespace Listed {\n'
                '    type Private = number;\n'
                '    export { Private as Public };\n'
                '}\n'
                'export declare namespace TypesOnly { type Value = number; }\n',
            "input.ts":
                'import call, { Config, Merge, Listed, TypesOnly } from "./lib";\n'
                'import * as lib from "./lib";\n'
                'const count: string = Config.count;\n'
                'const result: number = Config.read("wrong");\n'
                'const enabled: Config.Inner.Enabled = "wrong";\n'
                'const local: number = lib.Config.Inner.text;\n'
                'const qualified: lib.Config.Count = "wrong";\n'
                'const merged: Merge.Value = 1;\n'
                'const description: number = call.description;\n'
                'const listed: Listed.Public = "wrong";\n'
                'const unusable = TypesOnly;\n'
                'declare namespace Local {\n'
                '    type Word = string;\n'
                '    const value: Word;\n'
                '    function convert(n: number): Word;\n'
                '    export { value, convert };\n'
                '}\n'
                'const bad: number = Local.value;\n'
                'const invalid: number = Local.convert("wrong");\n'
                'type Hidden = Local.Word;\n',
        },
    ),
    "generator_methods": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'function* source(): Generator<number, string, unknown> { yield 1; return ""; }\n'
                'export class Example {\n'
                '    value: string = "wrong";\n'
                '    *items(seed: number): Generator<number, string, boolean> {\n'
                '        const wrongNext: string = yield seed;\n'
                '        yield this.value;\n'
                '        yield* ["wrong"];\n'
                '        const wrongDelegate: boolean = yield* source();\n'
                '        return 42;\n'
                '    }\n'
                '    async *[Symbol.asyncIterator](): AsyncIterator<number> {\n'
                '        yield await Promise.resolve(1);\n'
                '        yield Promise.resolve("wrong");\n'
                '        yield* 123;\n'
                '    }\n'
                '    static *"named"(): IterableIterator<string> { yield "ok"; }\n'
                '}\n'
                'export const obj = {\n'
                '    *items(seed: number): Generator<number> { yield seed; yield missing; },\n'
                '    async *[Symbol.asyncIterator](): AsyncGenerator<number> { yield Promise.resolve("bad"); },\n'
                '};\n'
                'export function local(seed: number) {\n'
                '    class Local {\n'
                '        static nameField: string = "wrong";\n'
                '        static *read(): Generator<number> { yield seed; yield this.nameField; }\n'
                '    }\n'
                '    return class { *go(): Generator<number> { yield seed; yield false; } };\n'
                '}\n',
        },
    ),
    "for_in_loops": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export function run(record: Record<string, number>, closed: { a: string; b: number }, values: number[], maybe: unknown) {\n'
                '    outer: for (const key in record) {\n'
                '        if (record[key] === 0) continue outer;\n'
                '        const wrong: number = key;\n'
                '    }\n'
                '    for (const key in closed) { const item = closed[key]; }\n'
                '    for (const index in values) {\n'
                '        const wrong: string = values[index];\n'
                '        values[index] = "invalid";\n'
                '    }\n'
                '    let index: string;\n'
                '    for (index in values) { const wrong: string = values[index]; }\n'
                '    const unassigned: string = index;\n'
                '    for (const key in maybe) {}\n'
                '    for (const key in null) {}\n'
                '    for (const key in 5n) {}\n'
                '    for (const key: number in record) {}\n'
                '    for (const { missing } in record) {}\n'
                '    for (let key = "initial" in record) {}\n'
                '    let numeric: number = 0;\n'
                '    for (numeric in record) {}\n'
                '    const immutable = "";\n'
                '    for (immutable in record) {}\n'
                '    for (let found = ("a" in closed); found; found = false) {}\n'
                '    for (const [] of [values]) {}\n'
                '}\n'
                'export function generic<T>(input: T) {\n'
                '    for (const key in input) { const wrong: number = key; }\n'
                '}\n',
        },
    ),
    "module_variable_redeclarations": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "main.ts": """\
var value = 1;
var value = 2;
let value = 3;
var value = 4;
var mixed: number;
export var mixed: string;
var mixed: boolean;
export var mixed: bigint;
export let separate: number;
let separate: string;
let separate: boolean;
export let separate: bigint;
""",
        },
    ),
    "function_scoped_variable_declarations": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","module":"ESNext","outDir":"dist"},"files":["main.ts"]}',
            "main.ts": """\
function hoisted(flag: boolean): number {
    const premature = value;
    if (flag) {
        var value: number = 1;
    }
    value = 2;
    return value;
}
function branches(flag: boolean): number {
    if (flag) {
        var value = 1;
    } else {
        var value = 2;
    }
    return value;
}
function afterLoop(): number {
    for (var i = 0; i < 2; ++i) {
    }
    return i;
}
function parameter(value: number): number {
    var value: string;
    return value;
}
function shadowed(): void {
    {
        let value = 1;
        var value = 2;
    }
}
function rootCollision(): void {
    var value = 1;
    var value = 2;
    let value = 3;
    var value = 4;
}
""",
        },
    ),
    "function_scoped_variable_without_strict_null_checks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false,"target":"ES2022"},"files":["main.ts"]}',
            "main.ts": """\
function read(flag: boolean): number {
    if (flag) {
        var value: number = 1;
    }
    return value;
}
""",
        },
    ),
    "uninitialized_mutable_bindings": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export let exposed;\n'
                'let moduleValue;\n'
                'const before: string = moduleValue;\n'
                'moduleValue = 1;\n'
                'const wrong: string = moduleValue;\n'
                'export function choose(flag: boolean) {\n'
                '    let local, other: number;\n'
                '    if (flag) local = 1;\n'
                '    const maybe: string = local;\n'
                '    if (flag) local = 1; else local = "one";\n'
                '    const wrong: boolean = local;\n'
                '    try { other = 1; } catch { return; }\n'
                '    return other;\n'
                '}\n'
                'export function stable() {\n'
                '    let captured;\n'
                '    captured = 1;\n'
                '    return (): string => captured;\n'
                '}\n'
                'export function unstable() {\n'
                '    let captured;\n'
                '    const read = (): string => captured;\n'
                '    captured = 1;\n'
                '    return read;\n'
                '}\n',
        },
    ),
    "uninitialized_mutable_bindings_without_implicit_any": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"noImplicitAny":false,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export let exposed;\n'
                'let moduleValue;\n'
                'moduleValue = 1;\n'
                'const top: string = moduleValue;\n'
                'export function use() {\n'
                '    let local;\n'
                '    local = 1;\n'
                '    const direct: string = local;\n'
                '    return (): string => local;\n'
                '}\n',
        },
    ),
    "class_static_blocks": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'let calls = 0;\n'
                'export class Base { static count: number = 0; }\n'
                'export class Setup extends Base {\n'
                '    static { calls++; this.count = calls; }\n'
                '    static {}\n'
                '    static {\n'
                '        let result: number;\n'
                '        result = this.count;\n'
                '        const wrong: string = result;\n'
                '        const absent = this.missing;\n'
                '    }\n'
                '}\n'
                'export function outer(seed: number) {\n'
                '    class Local {\n'
                '        static count: number = 0;\n'
                '        static { this.count = seed; const wrong: string = Local.count; }\n'
                '    }\n'
                '    return class Inner {\n'
                '        static count: number = 0;\n'
                '        static { Inner.count = seed; const wrong: string = this.count; }\n'
                '    };\n'
                '}\n'
                'class Invalid<T> {\n'
                '    public static {\n'
                '        const bad: T = 1;\n'
                '        (() => { arguments; return 1; })();\n'
                '        for await (const value of [1]) {}\n'
                '        await 1;\n'
                '        return;\n'
                '    }\n'
                '}\n',
        },
    ),
    "for_await_loops": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts","script.ts"]}',
            "input.ts":
                'type Rows = AsyncIterable<{ id: number }>;\n'
                'async function* generate(): AsyncGenerator<number> { yield 1; }\n'
                'export async function consume(rows: Rows, other: Iterable<Promise<string>>) {\n'
                '    for await (const { id } of rows) { const wrong: string = id; }\n'
                '    for await (const word of other) { const wrong: number = word; }\n'
                '    for await (const count of [Promise.resolve(1)]) { const wrong: string = count; }\n'
                '    for await (const count of generate()) { const wrong: string = count; }\n'
                '    for await (const value of 12) {}\n'
                '}\n'
                'export function invalid(input: unknown) {\n'
                '    for await (const value of input) {}\n'
                '}\n'
                'for await (const value of [1]) {}\n',
            "script.ts": "for await (const value of [1]) {}\n",
        },
    ),
    "destructuring_assignments": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts","fallback.ts"]}',
            "input.ts":
                'export function unpack(input: { pair: [number, string] }): string {\n'
                '    let count: number;\n'
                '    let label: string;\n'
                '    let rest: number[];\n'
                '    let state: { value: number } = { value: 0 };\n'
                '    ({ pair: [count, label] } = input);\n'
                '    [, state.value, ...rest] = [0, count, 2, 3];\n'
                '    ({ label = "default" } = { label: undefined });\n'
                '    return label;\n'
                '}\n'
                'export function invalid(input: { count: string }) {\n'
                '    let count: number;\n'
                '    const locked = 0;\n'
                '    ({ count } = input);\n'
                '    ({ count: locked } = { count: 1 });\n'
                '    [count] = ["wrong"];\n'
                '    ({ count = "wrong" } = { count: true });\n'
                '    ({ count = "wrong" } = {});\n'
                '}\n',
            "fallback.ts":
                'export function fallback(): number {\n'
                '    let inferred: number | undefined;\n'
                '    ({ inferred = 1 } = {});\n'
                '    return inferred;\n'
                '}\n'
                'export function arrayFallback(): number {\n'
                '    let inferred: number | undefined;\n'
                '    [inferred = 1] = [];\n'
                '    return inferred;\n'
                '}\n',
        },
    ),
    "labeled_control_flow": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export function loop(flag: boolean): number {\n'
                '    let result: number | undefined;\n'
                '    outer: inner: while (true) {\n'
                '        for (let i = 0; i < 1; i++) {\n'
                '            if (flag) continue inner;\n'
                '            result = 42;\n'
                '            break outer;\n'
                '        }\n'
                '    }\n'
                '    return result;\n'
                '}\n'
                'export function block(flag: boolean): number {\n'
                '    let result: number;\n'
                '    done: {\n'
                '        if (flag) {\n'
                '            result = 1;\n'
                '            break done;\n'
                '        }\n'
                '        result = 2;\n'
                '    }\n'
                '    return result;\n'
                '}\n'
                'export function invalid() {\n'
                '    block: { continue block; }\n'
                '    break missing;\n'
                '}\n',
        },
    ),
    "generic_methods_and_computed_class_keys": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export interface Operations<out X> {\n'
                '    get<T extends string>(name: T): T;\n'
                '    <T>(value: T): T;\n'
                '    new <T>(value: T): { value: T };\n'
                '}\n'
                'export const api = {\n'
                '    identity<const T>(value: T): T { return value; },\n'
                '    async convert<T>(value: T): Promise<T> { return value; },\n'
                '};\n'
                'const field = "field";\n'
                'function key(value: string): string { return value; }\n'
                'export class Collection {\n'
                '    static [field] = 1;\n'
                '    [Symbol.iterator]() { return [1][Symbol.iterator](); }\n'
                '    get [key("count")](): number { return 1; }\n'
                '    [key(2)]() {}\n'
                '}\n'
                'export function nested(key: string) {\n'
                '    class Local {\n'
                '        [key]() {}\n'
                '    }\n'
                '    return class { [key]() {} };\n'
                '}\n',
        },
    ),
    "local_interfaces_and_expression_syntax": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"noUncheckedIndexedAccess":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export const token: unique symbol = Symbol("token");\n'
                'export class Counter {\n'
                '    #value: number = 0;\n'
                '    callback?: () => void;\n'
                '    #increment() { return ++this.#value; }\n'
                '    run() {\n'
                '        this.callback?.();\n'
                '        return this.#increment();\n'
                '    }\n'
                '}\n'
                'export function create<T>(input: T): T { return input; }\n'
                'export const specialize = create<string>;\n'
                'export const grouped = (value: string): (() => string) => () => value;\n'
                'interface Base { count: number }\n'
                'export function local(step: number) {\n'
                '    interface Detail extends Base { name: string }\n'
                '    const value: Detail = { count: 1, name: "ready" };\n'
                '    const wrong: number = value.name;\n'
                '    const inputs: number[] = [2];\n'
                '    inputs[0]! |= step;\n'
                '    let clock = 0;\n'
                '    return ((clock += step), value.count + clock);\n'
                '}\n',
        },
    ),
    "computed_binding_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},'
                             '"files":["input.ts"]}',
            "input.ts":
                'export function strip(key: string, values: Record<string, number>) {\n'
                '    const { [key]: removed = 1, ...rest } = values;\n'
                '    return rest;\n'
                '}\n'
                'function select(name: string): "first" { return "first"; }\n'
                'const { [select(1)]: value } = { first: 1 };\n',
        },
    ),
    "namespace_reexports": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","strict":true,"outDir":"dist"},"files":["main.ts"]}',
            "dep.ts":
                'export type Label = string;\n'
                'export const count = 3;\n'
                'export function repeat(input: string, count: number): string { return input; }\n',
            "barrel.ts":
                'export * as Values from "./dep";\n'
                'export type * as Types from "./dep";\n',
            "forward.ts": 'export { Values, type Types } from "./barrel";\n',
            "main.ts":
                'import { Values, type Types } from "./forward";\n'
                'export const count: string = Values.count;\n'
                'export const label: Types.Label = Values.repeat("text", 2);\n'
                'Values.repeat("text");\n',
        },
    ),
    "import_attribute_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler","outDir":"dist"},'
                             '"files":["input.ts"]}',
            "data.json": '{"id":1}',
            "dep.ts": 'export const value = 5;\n',
            "input.ts":
                'import data from "./data.json" with {type:\'json\', "mode": "demo",};\n'
                'import "./dep.js" with {\n first: "one",\n second: "two",\n};\n'
                'export { default as entry } from "./data.json" with { type: "json" };\n'
                'export * from "./dep.js" with {};\n'
                'import "./data.json" assert { type: "json" };\n'
                'export const id = data.id;\n',
        },
    ),
    "generic_function_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'export interface Operations<K> {\n'
                '    readonly run: <T extends K, U = T>(input: T, other?: U) => T;\n'
                '}\n'
                'export const identity: <T>(input: T) => T = input => input;\n'
                'export type Invalid = <T>(input: T) => Missing;\n'
                'export type OutOfScope = T;\n',
        },
    ),
    "json_module_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler","outDir":"dist"},'
                             '"files":["main.ts"]}',
            "main.ts": 'import data from "./data.json";\nexport { data };\n',
            "data.json": '\ufeff{ "labels": [\n "line", "\\u0061", ], "counts": [1,\n2,],\n'
                         ' "nested": {"value":-1.20e+2, "empty": {  }}, "off":false, }',
        },
    ),
    "json_module_disabled": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler",'
                             '"resolveJsonModule":false,"noEmit":true},"files":["main.ts"]}',
            "main.ts": 'import data from "./data.json";\nexport { data };\n',
            "data.json": '{"count":2}',
        },
    ),
    "cyclic_module_namespaces_and_reexports": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,"outDir":"dist"},"files":["consumer.ts","missing.ts"]}',
            "a.ts":
                'import { numeric, ready } from "./b";\n'
                'export type Text = string;\n'
                'export interface Box { label: string }\n'
                'export const value: Text = "a";\n'
                'export function echo(value: number): Text { return "text"; }\n'
                'const wrong: boolean = numeric("x");\n'
                'export * from "./b";\n'
                'export { ready as forwarded };\n',
            "b.ts":
                'import * as a from "./a";\n'
                'import type { Text, Box } from "./a";\n'
                'export function numeric(value: Text): number { return 1; }\n'
                'export const ready: boolean = true;\n'
                'const wrong: number = a.echo("s");\n'
                'const wrongText: number = a.value;\n'
                'export function inspect(box: Box): void { const wrongField: number = box.label; }\n',
            "consumer.ts":
                'import { forwarded, numeric, value, ready } from "./a";\n'
                'const wrong: string = forwarded;\n'
                'const wrongAgain: string = ready;\n'
                'const another: boolean = numeric(1);\n'
                'const wrongValue: number = value;\n',
            "missing.ts": 'import { absent } from "./a"; console.log(absent);\n',
        },
    ),
    "cyclic_module_type_propagation": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,"outDir":"dist"},"files":["main.ts"]}',
            "a.ts":
                'import { type B } from "./b";\n'
                'export type Base = string;\n'
                'export const example: B = "ok";\n',
            "b.ts": 'import { type C } from "./c";\nexport type B = C;\n',
            "c.ts":
                'import { type Base } from "./a";\n'
                'import { type B } from "./b";\n'
                'export type C = Base;\n'
                'const wrong: number = "x" as B;\n',
            "main.ts": 'import { example } from "./a"; const x: number = example;\n',
        },
    ),
    "cyclic_module_alias_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,"outDir":"dist"},"files":["main.ts"]}',
            "a.ts": 'import { y } from "./b"; export { y as x };\n',
            "b.ts": 'export { x as y } from "./a";\n',
            "missing.ts": 'export { absent } from "./target";\n',
            "target.ts": 'import type * as missing from "./missing"; export const known = 0;\n',
            "value-a.ts": 'import { value as other } from "./value-b"; export const value = other;\n',
            "value-b.ts": 'import { value as other } from "./value-a"; export const value = other;\n',
            "main.ts":
                'import { x } from "./a";\n'
                'import { absent } from "./missing";\n'
                'import { value } from "./value-a";\n'
                'console.log(x, absent, value);\n',
        },
    ),
    "ambient_export_assignment_with_values": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noEmit":true,"strict":true},"files":["input.ts"]}',
            "input.ts":
                'declare module "variable" { var n: number; export var q: number; export = n; }\n'
                'declare module "function" { function n(): void; export = n; export function q(): void; }\n'
                'declare module "class" { class n {} export class Q {} export = n; }\n'
                'declare module "enum" { var n: number; export const enum Q { A } export = n; }\n'
                'declare module "namespace" { var n: number; export namespace Q { function f(): void; } export = n; }\n'
                'declare module "controls" {\n'
                '  var n: number; var local: number;\n'
                '  export interface Type { n: number; } export type Alias = number;\n'
                '  export namespace Types { interface Type {} }\n'
                '  namespace Private { export function q(): void; }\n'
                '  export = n;\n'
                '}\n',
        },
    ),
    "ambient_class_field_initializers": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noEmit":true,"strict":true},"files":["input.ts"]}',
            "input.ts":
                'class Concrete {\n'
                '  declare field =   1;\n'
                '  declare readonly typed: number =   1;\n'
                '  declare static writable = 2;\n'
                '  declare readonly literal = 3;\n'
                '  declare noInitializer: number;\n'
                '  ordinary = 4;\n'
                '}\n'
                'declare class Ambient { field = 1; readonly literal = 2; }\n'
                'const Expression = class { declare [Symbol.toStringTag] = "tag"; };\n'
                'declare let decorator: any;\n'
                'class Decorated { @decorator static declare field = 1; }\n',
        },
    ),
    "nonambient_generator_signatures": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noEmit":true},"files":["input.ts"]}',
            "input.ts":
                'function* overload(value: string): any;\n'
                'function* overload(value: number): any;\n'
                'function* overload(value: any): any { yield value; }\n'
                'abstract class Abstract {\n'
                '  abstract *overload(value: string): any;\n'
                '  abstract *other?(): any;\n'
                '}\n'
                'class Concrete {\n'
                '  *overload(value: string): any;\n'
                '  *overload(value: any): any { yield value; }\n'
                '  *optional?(): any;\n'
                '}\n'
                'namespace Internal {\n'
                '  export function* signature(value: string): any;\n'
                '  export function* signature(value: any): any { yield value; }\n'
                '}\n'
                'declare class Ambient { *member(): any; }\n'
                'declare function* ambient(): any;\n',
        },
    ),
    "ambient_generator_asterisk": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noEmit":true},"files":["input.ts"]}',
            "input.ts":
                'declare function* ambientFunction(): any;\n'
                'declare class AmbientClass { *member(): any; }\n'
                'declare namespace AmbientNamespace { function* one(): any; function* two(): any; }\n'
                'function* implemented(): any { yield 1; }\n'
                'class Implemented { *member(): any { yield 2; } }\n',
        },
    ),
    "ambient_overload_declarations": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "input.ts":
                'declare function pick(value: string): number;\n'
                'declare const intermediate: boolean;\n'
                'declare function pick(value: number): string;\n'
                'const wrongText: string = pick("text");\n'
                'const wrongNumber: number = pick(1);\n',
        },
    ),
    "inferred_generic_callable_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "wrapper.d.ts":
                'export declare function keep<T extends Function>(callback: T, deps: readonly unknown[]): T;\n'
                'export declare function choose<T>(first: T, other: T): T;\n'
                'export declare function byArity<T>(one: T): T;\n'
                'export declare function byArity<T>(one: T, two: any): any;\n',
            "main.ts":
                'import {keep,choose,byArity} from "./wrapper";\n'
                'declare function identity<T>(value: T): T;\n'
                'declare const loose: any;\n'
                'const load = keep(async () => "ready", []);\n'
                'load().then(value => { const wrong: boolean = value; });\n'
                'const values = identity((): number[] => [5]);\n'
                'values().filter(item => { const wrong: string = item; return true; });\n'
                'function nested() { const work = keep(load, []); const alias = byArity(work);\n'
                '  alias().then(value => { const wrong: number = value; }); }\n'
                'const anyResult = choose(load, loose); anyResult().then(value => value);\n'
                'const overload = byArity(load, true); overload().then(value => value);\n'
                'const explicit = identity<() => Promise<number>>(async () => 1);\n'
                'explicit().then(value => { const wrong: boolean = value; });\n'
                'declare const rows: ReadonlyArray<{count:number}>;\n'
                'identity(rows).forEach(row => { const wrong: string = row.count; });\n'
                'identity({labels:["one"]}).labels.map(name => { const wrong: number = name; });\n'
                'identity(Promise.resolve(1)).then(value => { const wrong: string = value; });\n'
                'choose(rows,loose).map(row => row);\n'
                'const visit = keep((run: (n: number) => void) => run(1), []);\n'
                'const forward = visit; forward(n => { const wrong: string = n; });\n'
                'visit();\n'
                'const view = keep(function view({token, alt:other}: {token:string|undefined; alt?:string}) {\n'
                '  const save = keep((key:string) => key, []);\n'
                '  keep(() => { if (token) save(token); }, []);\n'
                '  keep(() => { save(token); }, []);\n'
                '  keep(() => { if (token) save(other); if (other) save(other); }, []);\n'
                '  keep(() => { if (token) { token=undefined; save(token); } }, []);\n'
                '}, []);\n',
        },
    ),
    "explicit_generic_callback_result": (
        ["-p", "tsconfig.json", "--noEmit"], "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "ambient" { export function compute<A, B>(arg:A, fn:()=>B): B; }\n',
            "helper.ts": 'export function apply<T>(fn:()=>T): T { return fn(); }\n'
                         'export declare function overloaded<T>(fn:()=>T): T;\n'
                         'export declare function overloaded<T>(flag:boolean, fn:()=>T): any;\n',
            "main.ts": 'import {compute} from "ambient";\n'
                       'import {apply} from "./helper";\n'
                       'type Row = { names: string[] };\n'
                       'declare function local<T>(fn:()=>T): T;\n'
                       'declare const rows: Row[];\n'
                       'const one = compute<number, ReadonlyArray<Row>>(1, () => rows);\n'
                       'one.map(row => row.names.map(name => name.length));\n'
                       'apply<Row[]>(()=>rows).filter(row => row.names.length > 0);\n'
                       'local<Row[]>(()=>rows).some(row => row.names.length > 0);\n'
                       'declare function loose<T>(fn:()=>T): any;\n'
                       'loose<Row[]>(()=>rows).map(row => row.names);\n'
                       'compute(1, ()=>rows).map(row => row.names.map(name => name.length));\n'
                       'apply(()=>[1, 2]).map(value => { const wrong: string = value; });\n'
                       'local(()=>({rows})).rows.filter(row => row.names.length > 0);\n'
                       'declare function choose<T>(fn:()=>T, other:T):T;\n'
                       'declare const untyped:any;\n'
                       'choose(()=>rows, untyped).map(row => row.names);\n'
                       'import {overloaded} from "./helper";\n'
                       'overloaded<Row[]>(()=>rows).map(row => row.names);\n'
                       'overloaded<Row[]>(true, ()=>rows).map(row => row.names);\n'
                       'const identity = <T>(value:T):T => value;\n'
                       'identity<Row[]>(rows).map(row => row.names);\n'
                       'declare const callable: <A, B>(key:A, fn:()=>B)=>B;\n'
                       'callable<number, Row[]>(2, ()=>rows).map(row => row.names);\n',
        },
    ),
    "ambient_module_overload_array_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts","ambient.d.ts"]}',
            "ambient.d.ts":
                'declare module "catalog" {\n'
                '    type Path = string | { url: string };\n'
                '    export function list(path: Path, options?: string): string[];\n'
                '    export const version: number;\n'
                '    export function list(path: Path, options: number): readonly number[];\n'
                '    export function list(path: Path, options?: string | boolean): string[] | readonly number[];\n'
                '}\n'
                'declare module "node:catalog" { export * from "catalog"; }\n',
            "main.ts":
                'import * as Catalog from "node:catalog";\n'
                'import { list } from "catalog";\n'
                'Catalog.list("./").filter(entry => { const wrong: number = entry; return true; });\n'
                'list("./", 1).map(entry => { const wrong: string = entry; });\n'
                'Catalog.list();\n',
        },
    ),
    "ambient_module_overload_object_options": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["main.ts","ambient.d.ts"]}',
            "ambient.d.ts":
                'type Encoding = "utf8" | "ascii";\n'
                'declare module "catalog" {\n'
                '    type Binary = "binary";\n'
                '    interface EncodingOptions { encoding?: Encoding }\n'
                '    export function list(path: string, options?: (EncodingOptions & { encoding?: "utf8" | "ascii"; entries?: false | undefined }) | Encoding | null): string[];\n'
                '    export function list(path: string, options: { encoding: "binary"; entries?: false } | Binary): boolean[];\n'
                '    export function list(path: string, options: EncodingOptions & { entries: true }): number[];\n'
                '    export function list(path: string, options: { entries: true; encoding: "binary" }): boolean[];\n'
                '}\n',
            "main.ts":
                'import { list } from "catalog";\n'
                'list("./", { "entries": true }).flatMap(entry => { const wrong: string = entry; return [entry]; });\n'
                'list("./", { entries: false }).map(entry => { const wrong: number = entry; });\n'
                'list("./", { encoding: "binary", entries: false }).map(entry => { const wrong: number = entry; });\n',
        },
    ),
    "unresolved_named_reexports": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "target.ts": 'export const known = 1;\n',
            "barrel.ts": 'export { default as missing, Other } from "missing-library";\n'
                         'export type { TypeMissing } from "missing-library";\n'
                         'export { absent as renamed } from "./target";\n'
                         'export type { absent as RenamedType } from "./target";\n',
            "main.ts": 'import { missing, Other, TypeMissing, renamed, RenamedType } from "./barrel";\n'
                       'const x: Other = missing();\n'
                       'const y: TypeMissing = TypeMissing();\n'
                       'const z: renamed = renamed();\n'
                       'const w: RenamedType = RenamedType();\n',
        },
    ),
    "imported_inherited_array_properties": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "base.ts": 'export interface Base<T> { labels: readonly string[]; data: T[] }\n',
            "shape.ts": 'import type { Base } from "./base";\n'
                        'interface Local extends Base<number> { flags: boolean[] }\n'
                        'export interface Props extends Local { labels: string[] }\n',
            "main.ts": 'import type { Props } from "./shape";\n'
                       'export function run(props: Props) {\n'
                       '    props.labels.map(label => { const wrong: number = label; });\n'
                       '    props.data.map((value, index) => { const wrong: string = index; return value; });\n'
                       '    props.flags.map(flag => { const wrong: number = flag; });\n'
                       '}\n',
        },
    ),
    "imported_generic_array_properties": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "shape.ts": 'export interface Payload<T> { readonly labels?: readonly string[]; readonly data: T[]; readonly title: string }\n'
                        'export type Options<T> = { payload: Payload<T> };\n',
            "config.ts": 'export type { Payload, Options } from "./shape";\n',
            "main.ts": 'import type { Payload } from "./config";\n'
                       'import type * as Config from "./config";\n'
                       'export function local<T>(props: Payload<T>, config: Config.Options<T>) {\n'
                       '    props.title.trim().split(",").map(word => { const wrong: number = word; });\n'
                       '    props.labels?.map(label => { const wrong: number = label; });\n'
                       '    props.data.map((value, index) => { const wrong: string = index; return value; });\n'
                       '    config.payload["labels"]?.map(label => { const wrong: number = label; });\n'
                       '}\n',
        },
    ),
    "imported_factory_array_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "factory.d.ts":
                'export interface Box<T> { readonly entries: T }\n'
                'export declare function box<const T extends readonly unknown[]>(entries: T): Box<T>;\n'
                'export declare function wrap<T>(value: T): { readonly items: ReadonlyArray<T> };\n',
            "main.ts":
                'import * as Factory from "./factory";\n'
                'import { wrap } from "./factory";\n'
                'const values: number[] = [1, 2];\n'
                'const boxed = Factory.box(values);\n'
                'boxed.entries.map(value => { const wrong: string = value; });\n'
                'wrap("ready").items.filter(value => { const wrong: number = value; return true; });\n'
                'const aliased = boxed;\n'
                'aliased.entries.every(value => { const wrong: boolean = value; return true; });\n',
        },
    ),
    "nested_array_callback_receivers": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "source.ts": 'export type Rows = ReadonlyArray<ReadonlyArray<string>>;\n'
                         'export declare function read(): Rows | null;\n'
                         'export declare function load(): Promise<Rows>;\n',
            "main.ts": 'import { read, load, type Rows } from "./source";\n'
                       'export async function run(rows: Rows | null, groups: Record<string, number[]>) {\n'
                       '    const result = read();\n'
                       '    result?.map(row => row.map(text => { const wrong: number = text; }));\n'
                       '    rows?.forEach(row => row.forEach(text => { const wrong: boolean = text; }));\n'
                       '    (await load()).map(row => row.map(text => { const wrong: number = text; }));\n'
                       '    rows?.slice().filter(Boolean).map(row => row.map(text => { const wrong: number = text; }));\n'
                       '    rows?.flat(1).map(text => { const wrong: number = text; });\n'
                       '    Object.values(groups).flat().map(value => { const wrong: string = value; });\n'
                       '    [1].map<string[]>(n => [String(n)]).map(row => row.map(text => { const wrong: number = text; }));\n'
                       '}\n',
        },
    ),
    "imported_array_indexed_properties": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","noEmit":true},"files":["main.ts"]}',
            "rows.ts": 'interface Row { names: string[] }\n'
                       'export declare function read(): readonly { data: Row }[];\n'
                       'export declare function load(): Promise<ReadonlyArray<{ labels: string[] }>>;\n',
            "main.ts": 'import { read, load } from "./rows";\n'
                       'const result = read();\n'
                       'result[0]?.data.names.map(name => name);\n'
                       'export async function run() {\n'
                       '    (await load())[0]?.labels.map(label => { const wrong: number = label; });\n'
                       '}\n',
        },
    ),
    "enum_declarations": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["input.ts"]}',
            "types.d.ts":
                'export declare enum Native { Unknown, Active = 1 }\n'
                'export declare const enum Token { Kind = 0x02, End }\n',
            "input.ts":
                'import { Native, Token } from "./types";\n'
                'export enum Color { Red, Green = 3 << 1, Blue, "other name" = -2 }\n'
                'export enum Word { Hi = "hi", Again = Hi + "!", Tenth = .1 + .2 }\n'
                'export const enum Mode { First, Other = 2 ** 3, Last }\n'
                'export enum Combine { A = Color.Blue, B = Token.End, C = Word.Again }\n'
                'export const count: number = Color.Green;\n'
                'export const name: string = Color[0];\n'
                'export const word: string = Word.Again;\n'
                'export const mode: number = Mode["Last"];\n'
                'export const token: number = Token.End;\n'
                'export const native: Native = Native.Active;\n'
                'export type Specific = Color.Green;\n'
                'export const specific: Specific = Color.Green;\n'
                'export const wrongMember: Color.Green = Color.Blue;\n'
                'export const wrongNumber: Color = 99;\n'
                'export const wrongString: Word = "hi";\n'
                'export const wrongType: number = Word.Hi;\n'
                'export const missing = Color.Missing;\n'
                'enum Computed { First = Math.random(), NeedsInitializer }\n'
                'enum Bad { First = "hi", NeedsInitializer }\n',
        },
    ),
    "enum_preserve_const_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"preserveConstEnums":true,"outDir":"dist"},"files":["input.ts"]}',
            "values.ts":
                'const enum Limits { Small = 1_000, Large = 1e20, Scientific = 1e22, Negative = -1, Mask = 1 << 31 }\n'
                'export { Limits };\n',
            "input.ts":
                'import { Limits } from "./values";\n'
                'export { Limits as Alias };\n'
                'export { Limits } from "./values";\n'
                'export const mask = Limits.Mask;\n'
                'export const count = Limits["Small"];\n',
        },
    ),
    "nested_module_augmentation": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","target":"ES2022","strict":true,"outDir":"dist"},"files":["consumer.ts","patch.ts","other.ts"]}',
            "target.ts":
                'export declare namespace Outer { namespace Inner { interface Options<T> { base: T; } } }\n'
                'export interface Flat {}\n'
                'export function inspect(options: Outer.Inner.Options<number>, flat: Flat) {\n'
                '    const wrong: number = options.extra;\n'
                '    const other: boolean = flat["count"];\n'
                '}\n',
            "patch.ts":
                'export {};\n'
                'declare module "./target" {\n'
                '    namespace Outer.Inner {\n'
                '        interface Options<T> { extra: true | false; hint?: string; derived?: T; }\n'
                '    }\n'
                '    interface Flat { count: string; }\n'
                '}\n',
            "other.ts":
                'export {};\n'
                'declare module "./target" {\n'
                '    namespace Outer { namespace Inner { interface Options<T> { more: number; } } }\n'
                '}\n',
            "consumer.ts":
                'import type { Outer, Flat } from "./target";\n'
                'declare const options: Outer.Inner.Options<number>;\n'
                'declare const flat: Flat;\n'
                'const extra: string = options.extra;\n'
                'const hint: number = options.hint;\n'
                'const more: boolean = options.more;\n'
                'const count: boolean = flat.count;\n',
        },
    ),
    "module_augmentation_targets": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler",'
                             '"strict":true,"noEmit":true},"files":["main.ts","ambient.d.ts","target.ts","script.ts"]}',
            "main.ts": 'export {};\n'
                       'declare module "missing" { interface Extra {} }\n'
                       'declare module "virtual:exact" { interface Extra {} }\n'
                       'declare module "virtual:pattern" { interface Extra {} }\n'
                       'declare module "./target" { interface Extra {} }\n'
                       'declare module "./script" { interface Extra {} }\n'
                       'declare module "./untyped.js" { interface Extra {} }\n',
            "ambient.d.ts": 'declare module "virtual:exact" { export interface Base {} }\n'
                            'declare module "virtual:*";\n',
            "target.ts": 'export interface Base {}\n',
            "script.ts": 'interface Base {}\n',
            "untyped.js": 'export {};\n',
        },
    ),
    "inline_import_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},"files":["index.ts"]}',
            "index.ts": 'export const label: import("./types").Label = "ready";\n'
                        'export const size: typeof import("./types").size = 3;\n',
            "types.ts": 'export type Label = string;\nexport const size: number = 3;\n',
        },
    ),
    "inline_import_structural_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts":
                'export function read(data: import("./types").Rows | undefined) {\n'
                '    return (data?.entries ?? []).map((entry) => { const wrong: number = entry.label; return entry.count; });\n'
                '}\n'
                'export function value(data: typeof import("./types").state) {\n'
                '    return data.names.map((name) => { const wrong: number = name; return name; });\n'
                '}\n'
                'export function nested(data: import("./types").Outer.Inner.Nested) {\n'
                '    return data.values.map((value) => value.toUpperCase());\n'
                '}\n',
            "types.ts":
                'export interface Rows { readonly entries: ReadonlyArray<{ label: string; count: number }>; }\n'
                'export const state = { order: [1, 2], names: ["first"] };\n'
                'export declare namespace Outer { namespace Inner { interface Nested { values: readonly string[]; } } }\n',
        },
    ),
    "array_context_imported_literal_overload": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true},"files":["index.ts"]}',
            "index.ts":
                'import { read } from "./types";\n'
                'read("text").split(",").map((part) => { const wrong: number = part; return part; });\n',
            "types.d.ts":
                'export declare function read(format: "text"): string;\n'
                'export declare function read(format: "bytes"): Uint8Array;\n',
        },
    ),
    "inline_import_type_errors": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022"},"files":["index.ts"]}',
            "index.ts": 'export const label: import("./types").Label = 7;\n'
                        'export type Bare = import("./types");\n',
            "types.ts": 'export type Label = string;\n',
        },
    ),
    "typed_ambient_default": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},'
                             '"files":["index.ts","assets.d.ts","shared.d.ts"]}',
            "index.ts": 'import count from "virtual:count";\nexport const result: number = count;\n',
            "assets.d.ts": 'declare module "virtual:*" {\n'
                           '    import type { Label } from "shared";\n'
                           '    const unused: Label;\n'
                           '    const count: number;\n'
                           '    export default count;\n'
                           '}\n',
            "shared.d.ts": 'declare module "shared" { export interface Label { text: string; } }\n',
        },
    ),
    "ambient_named_types_and_globals": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true},"files":["index.ts","left.d.ts","right.d.ts"]}',
            "left.d.ts": 'declare module "fixture" {\n'
                         '    type Box<T extends string> = { value: T };\n'
                         '    type Label = string;\n'
                         '    interface Options { box: Box<Label>; }\n'
                         '    var size: number;\n'
                         '    global { type GlobalLabel = string; var globalSize: number; }\n'
                         '}\n',
            "right.d.ts": 'declare module "fixture" { export const extra: boolean; }\n',
            "index.ts": 'import { Label, size, extra } from "fixture";\n'
                        'const first: Label = size;\n'
                        'const second: GlobalLabel = globalSize;\n'
                        'const third: string = extra;\n',
        },
    ),
    "ambient_default_and_explicit_members": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["index.ts","fixture.d.ts"]}',
            "fixture.d.ts": 'declare module "fixture" {\n'
                            '    const hidden: number;\n'
                            '    type Internal = number;\n'
                            '    export type Public = string;\n'
                            '    export default hidden;\n'
                            '}\n',
            "index.ts": 'import value, { Public, Internal } from "fixture";\n'
                        'const result: Public = value;\n',
        },
    ),
    "ambient_require_and_callable_signatures": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["lib.ts","main.ts"]}',
            "lib.ts": 'declare module "tools" {\n'
                        '    import settings = require("settings");\n'
                        '    import type pending = require("missing-settings");\n'
                        '    type Saved = typeof settings;\n'
                        '    function render(label: string, count?: number): number;\n'
                        '    function join(...items: string[]): string;\n'
                        '}\n',
            "node_modules/settings/index.d.ts": "declare const settings: number;\nexport = settings;\n",
            "main.ts": 'import { render, join } from "tools";\n'
                       'const result: string = render("title", undefined);\n'
                       'render(123);\n'
                       'render("title", 2, 3);\n'
                       'render();\n'
                       'join("one", 2);\n',
        },
    ),
    "ambient_nested_namespace_classes": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["lib.d.ts","main.ts"]}',
            "lib.d.ts": 'declare module "models" {\n'
                        '    class Box { constructor(size: number); }\n'
                        '    namespace inner.deep {\n'
                        '        type Options = string;\n'
                        '        class Color<T = string> {\n'
                        '            constructor(name: string, shade?: number);\n'
                        '            map<U>(x: T, y: U): Options;\n'
                        '        }\n'
                        '    }\n'
                        '}\n',
            "main.ts": 'import { Box as RenamedBox, inner } from "models";\n'
                       'const one: RenamedBox = new RenamedBox(1);\n'
                       'new RenamedBox("big");\n'
                       'new RenamedBox();\n'
                       'RenamedBox(1);\n'
                       'new inner.deep.Color("blue");\n'
                       'new inner.deep.Color(2);\n'
                       'new inner.deep.Color("blue", "medium");\n',
        },
    ),
    "ambient_namespace_export_assignments": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true,"module":"CommonJS"},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "helper" {\n'
                        '    import strict = require("physical");\n'
                        '    export = strict;\n'
                        '}\n'
                        'declare module "tools" {\n'
                        '    import strict = require("helper");\n'
                        '    function run(input: string): number;\n'
                        '    namespace run { const version: string; }\n'
                        '    namespace run { export { strict }; }\n'
                        '    export = run;\n'
                        '}\n'
                        'declare module "virtual:tools" {\n'
                        '    import tools = require("tools");\n'
                        '    export = tools;\n'
                        '}\n'
                        'declare module "settings" {\n'
                        '    const hidden: number;\n'
                        '    type Label = string;\n'
                        '    export { hidden as size, type Label };\n'
                        '}\n',
            "node_modules/physical/index.d.ts":
                "declare function strict(input: number): boolean;\nexport = strict;\n",
            "main.ts": 'import run = require("virtual:tools");\n'
                       'import { size, Label } from "settings";\n'
                       'const first: string = run("x");\n'
                       'run(1);\n'
                       'run.strict("x");\n'
                       'const second: number = run.version;\n'
                       'const third: Label = size;\n',
        },
    ),
    "ambient_named_import_forwarding": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true,"module":"CommonJS"},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "records" {\n'
                        '    import { selected as local, type Options } from "physical";\n'
                        '    function read(key: string): number;\n'
                        '    namespace read { export { local as select, type Options }; }\n'
                        '    export = read;\n'
                        '}\n'
                        'declare module "bridge" {\n'
                        '    import { select as found, type Options } from "records";\n'
                        '    export { found as lookup, type Options };\n'
                        '}\n',
            "node_modules/physical/index.d.ts":
                "export declare function selected(value: number): string;\nexport type Options = string;\n",
            "main.ts": 'import { lookup, type Options } from "bridge";\n'
                       'const first: number = lookup(4);\n'
                       'lookup("wrong");\n'
                       'const second: Options = 3;\n',
        },
    ),
    "ambient_star_export_graph": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "a" {\n'
                        '    export * from "b";\n'
                        '    export * from "physical";\n'
                        '    export const keep: boolean;\n'
                        '}\n'
                        'declare module "b" { export * from "a"; export const repeat: number; }\n'
                        'declare module "types" { export type * from "a"; }\n',
            "node_modules/physical/index.d.ts":
                "export declare function take(value: number): string;\nexport type Label = string;\n",
            "bridge.ts": 'export * from "b";\n',
            "main.ts": 'import { take, repeat, keep } from "b";\n'
                       'import * as all from "b";\n'
                       'import { take as typed, type Label } from "types";\n'
                       'import { take as bridged } from "./bridge";\n'
                       'const first: number = take(1);\n'
                       'repeat.toFixed(2);\n'
                       'const second: number = keep;\n'
                       'all.take(false);\n'
                       'typed(1);\n'
                       'const third: Label = 0;\n'
                       'bridged(false);\n',
        },
    ),
    "ambient_star_rejects_export_assignment": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["lib.ts"]}',
            "lib.ts": 'declare module "assigned" { const value: number; export = value; }\n'
                      'declare module "invalid" { export * from "assigned"; }\n',
        },
    ),
    "ambient_qualified_import_aliases": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare function convert(x: number): string;\n'
                        'declare module "helpers" {\n'
                        '    import port = require("physical");\n'
                        '    namespace Local { export const id: number; export type Label = string; }\n'
                        '    import Mirror = Local;\n'
                        '    export import value = Mirror.id;\n'
                        '    export import Text = Local.Label;\n'
                        '    export import decode = globalThis.atob;\n'
                        '    export import change = globalThis.convert;\n'
                        '    export import usePort = port.typed;\n'
                        '    global { function adjust(value: boolean): number; }\n'
                        '    export import transform = globalThis.adjust;\n'
                        '}\n',
            "node_modules/physical/index.d.ts": "export declare function typed(value: string): number;\n",
            "main.ts": 'import { value, Text, decode, change, usePort, transform } from "helpers";\n'
                       'const t: string = value;\n'
                       'const tag: Text = 3;\n'
                       'const n: number = decode("x");\n'
                       'decode(12);\n'
                       'change("x");\n'
                       'const checked: string = usePort("x");\n'
                       'transform("wrong");\n',
        },
    ),
    "ambient_qualified_import_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["lib.ts"]}',
            "lib.ts": 'declare module "invalid" {\n'
                      '    namespace Local { export const id: number; }\n'
                      '    export import absent = Local.z;\n'
                      '    export import unknownRoot = Missing.z;\n'
                      '    export import unknownGlobal = globalThis.missing;\n'
                      '}\n',
        },
    ),
    "ambient_import_clauses_and_reexports": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "hub" {\n'
                        '    import measure, * as physical from "physical";\n'
                        '    import type * as Types from "physical";\n'
                        '    export { measure as default, physical };\n'
                        '    export import convert = physical.convert;\n'
                        '    type Probe = Types.Label;\n'
                        '    export type { Label } from "physical";\n'
                        '}\n'
                        'declare module "forward" {\n'
                        '    export { default as default, convert, type Label } from "hub";\n'
                        '    export * as direct from "physical";\n'
                        '}\n',
            "node_modules/physical/index.d.ts":
                "export default function measure(value: string): number;\n"
                "export declare function convert(value: number): string;\n"
                "export type Label = string;\n",
            "main.ts": 'import measure, { convert, direct, type Label } from "forward";\n'
                       'import * as all from "forward";\n'
                       'import { physical } from "hub";\n'
                       'const result: string = measure("sample");\n'
                       'convert("wrong");\n'
                       'direct.convert(false);\n'
                       'all.direct.convert("wrong");\n'
                       'physical.default(false);\n'
                       'const label: Label = 1;\n'
                       'const nested: all.direct.Label = false;\n',
        },
    ),
    "ambient_import_type_alias_errors": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["lib.ts"]}',
            "lib.ts": 'declare module "source" { export type Label = string; }\n'
                      'declare module "invalid" {\n'
                      '    import type * as Types from "source";\n'
                      '    export import type Label = Types.Label;\n'
                      '}\n',
        },
    ),
    "ambient_qualified_export_assignments": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true,"module":"CommonJS"},"files":["main.ts","lib.d.ts"]}',
            "lib.d.ts": 'declare module "runtime" {\n'
                        '    global {\n'
                        '        interface Runtime {\n'
                        '            size: number;\n'
                        '            measure(value: string): number;\n'
                        '            format: (value: number) => string;\n'
                        '        }\n'
                        '        var runtime: Runtime;\n'
                        '    }\n'
                        '    export = globalThis.runtime;\n'
                        '}\n'
                        'declare module "tools" {\n'
                        '    namespace Local { function selected(input: string): number; }\n'
                        '    export = Local.selected;\n'
                        '}\n'
                        'declare module "events" {\n'
                        '    const handle: unique symbol;\n'
                        '    export class EventQueue<T> {\n'
                        '        constructor(start?: T);\n'
                        '        [handle]?<K>(event: K): T;\n'
                        '        drain?(): void;\n'
                        '    }\n'
                        '}\n',
            "main.ts": 'import runtime = require("runtime");\n'
                       'import { format } from "runtime";\n'
                       'import selected = require("tools");\n'
                       'import { EventQueue } from "events";\n'
                       'const size: string = runtime.size;\n'
                       'const total: string = runtime.measure("one");\n'
                       'runtime.measure(4);\n'
                       'runtime.format("one");\n'
                       'const output: number = format(3);\n'
                       'selected(false);\n'
                       'new EventQueue(1);\n',
        },
    ),
    "ambient_qualified_export_assignment_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true,"strict":true},"files":["lib.ts"]}',
            "lib.ts": 'declare module "bad" { export = globalThis.invalid; }\n'
                      'declare module "bad2" { export = Unknown.invalid; }\n'
                      'declare module "bad3" { namespace Tool {const good: number} export = Tool.bad; }\n',
        },
    ),
    "javascript_allow_and_check_pragma": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base.json","include":["src/**/*"]}',
            "base.json": '{"compilerOptions":{"allowJs":true}}',
            "src/checked.js": '/// @ts-check\n'
                              'const fs = require("node:fs");\n'
                              'const helper = require("./helper");\n'
                              'const dynamic = require(__dirname);\n'
                              'module.exports = helper;\n',
            "src/helper.js": 'module.exports = { value: 1 };\n',
            "src/unchecked.mjs": 'export const value = noSuchName;\n',
            "src/plain.ts": '// @ts-nocheck\nexport const x: number = "bad";\n',
        },
    ),
    "javascript_outdir": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"allowJs":true,"target":"ES2022","outDir":"dist","rootDir":"."},'
                             '"include":["src/**/*"]}',
            "src/index.js": 'export const value = 1;\n',
            "src/entry.mjs": 'export const other = 2;\n',
        },
    ),
    "javascript_checkjs": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"checkJs":true},"include":["src/**/*"]}',
            "src/checked.cjs": 'module.exports = missing;\n',
            "src/unchecked.js": '// @ts-nocheck\nconsole.log(missing);\n',
        },
    ),
    "diagnostic_comment_directives": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","jsx":"preserve","noImplicitAny":false},'
                             '"files":["index.ts","ignored.ts","literal.tsx"]}',
            "literal.tsx": 'export const element = <><span />// @ts-expect-error\ntext</>;\n'
                           'export const wrong: number = "bad";\n',
            "ignored.ts": '// @ts-ignore\nexport const ignored: number = "bad";\n',
            "index.ts":
                'export {};\r\n'
                'const trailing = 1; // @ts-ignore\r\n'
                'const a: number = "bad";\r\n'
                '// @ts-expect-error with an explanation\r\n\r\n'
                '// a separate comment\r\n'
                'const b: number = "bad"; const c: boolean = 1;\r\n'
                '/* note\r\n * @ts-expect-error */\r\n'
                'const d: number = "bad";\r\n'
                '// @ts-expect-error\r\n'
                'const e: number = 1;\r\n'
                '// @ts-ignore\r\n'
                '/* blocking comment */\r\n'
                'const f: number = "bad";\r\n'
                'const fake = `// @ts-expect-error\r\n'
                'literal text\r\n'
                '`;\r\n'
                'const g: number = "bad";\r\n'
                '   // @ts-expect-error\r\n'
                'const h: number = 1;\r\n',
        },
    ),
    "jsx_automatic_runtime":
        (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"extends":"./base.json","files":["missing.tsx","resolved/index.tsx","plain.ts"]}',
                "base.json": '{"compilerOptions":{"jsx":"react-jsxdev","jsxImportSource":"custom-ui","noImplicitAny":false}}',
                "missing.tsx": 'export const first = <><span /></>;\n'
                               'export const second = <span />;\n'
                               'export const wrong: number = "text";\n',
                "resolved/index.tsx": 'export const view = <span />;\n',
                "resolved/node_modules/custom-ui/jsx-dev-runtime.d.ts":
                    'export declare const jsxDEV: any;\n',
                "plain.ts": 'export const value = 1;\n',
            },
        ),
    "jsx_callback_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","strict":true},"files":["index.tsx"]}',
            "widget.tsx": 'type Props = { onPick: (value: number) => void };\n'
                          'export function Widget(props: Props) { return null; }\n',
            "index.tsx": 'import { Widget } from "./widget";\n'
                         'import * as Components from "./widget";\n'
                         'interface Commands { pick: (value: string) => void }\n'
                         'type Props = { onPick?: Commands["pick"] };\n'
                         'const Arrow = (props: Props) => null;\n'
                         'function Local(props: Props) { return null; }\n'
                         'declare const flag: boolean;\n'
                         'export const imported = <Widget onPick={(value) => { const wrong: string = value; }} />;\n'
                         'export const namespaced = <Components.Widget onPick={value => { const wrong: string = value; }} />;\n'
                         'export const arrow = <Arrow onPick={value => { const wrong: number = value; }} />;\n'
                         'export const local = <Local onPick = {flag ? (value) => { const wrong: number = value; } : undefined} />;\n',
        },
    ),
    "imported_pick_requirements": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "source.ts": 'import type { Remote } from "missing-types";\n'
                          'interface Local { z: string; a: number; opt?: boolean }\n'
                          'export declare function read(value: Pick<Remote, "z" | "a">): void;\n'
                          'export declare function write(value: Pick<Local, "a" | "opt">): void;\n'
                          'export declare function configure(options: { nested: { pick: Pick<Local, "a" | "opt"> } }): void;\n',
            "main.ts": 'import { read } from "./source";\n'
                       'import * as source from "./source";\n'
                       'read({ z: "yes" });\n'
                       'source.write({ opt: true });\n'
                       'source.write({ a: 1 });\n'
                       'source.configure({ nested: { pick: { opt: true } } });\n'
                       'source.configure({ nested: { pick: { a: 1 } } });\n',
        },
    ),
    "callbacks_in_projected_union_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts":
                'export type Entry = { kind: "user"; ids: string[]; hidden: boolean }\n'
                '    | { kind: "other"; ids: number[]; name: string };\n',
            "projected.ts":
                'import type { Entry } from "./model";\n'
                'export type Users = Pick<Extract<Entry, { kind: "user" }>, "ids">;\n'
                'export type Others = Omit<Exclude<Entry, { kind: "user" }>, "name">;\n'
                'export type Common = Pick<Entry, "kind" | "ids">;\n'
                'export interface Box { rows: Users; others: Others }\n'
                'export declare function visit(fn: (row: Users) => void): void;\n'
                'export type Counts = Pick<Record<string, number[]>, "hits">;\n'
                'export type Indexed = Omit<{ [k: string]: number[]; ids: number[] }, "missing">;\n'
                'export type Tree = Pick<{ next: Tree; names: string[] }, "next" | "names">;\n',
            "main.ts":
                'import type { Entry } from "./model";\n'
                'import { type Box, type Common, type Counts, type Indexed, type Tree, visit } from "./projected";\n'
                'declare const direct: Pick<Extract<Entry, { kind: "user" }>, "ids">;\n'
                'declare const box: Box, merged: Common, counts: Counts, idx: Indexed, tree: Tree;\n'
                'direct.ids.map(x => { const bad: number = x; });\n'
                'box.rows.ids.map(x => { const bad: number = x; });\n'
                'box.others.ids.map(x => { const bad: string = x; });\n'
                'visit(row => row.ids.map(x => { const bad: number = x; }));\n'
                'if (merged.kind === "user") merged.ids.map(x => { const bad: string = x; });\n'
                'counts.hits.map(x => { const bad: string = x; });\n'
                'idx.missing.map(x => { const bad: string = x; });\n'
                'tree.next.next.names.map(x => { const bad: number = x; });\n',
        },
    ),
    "pick_from_imported_interface": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": 'export interface Base { name: string; enabled?: boolean }\n'
                        'export interface Options extends Base { items: readonly number[] }\n',
            "api.ts": 'import type { Options } from "./model";\n'
                      'export declare function setup(config: Pick<Options, "items" | "name" | "enabled">): void;\n',
            "main.ts": 'import { setup } from "./api";\n'
                       'import type { Options } from "./model";\n'
                       'setup({ items: [], enabled: true });\n'
                       'setup({ items: [], name: "ok" });\n'
                       'const config: Pick<Options, "name" | "enabled"> = { enabled: false };\n',
        },
    ),
    "imported_indexed_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "commands.ts": 'export interface Commands { pick: (value: number) => void }\n'
                           'export type Options = { nested: { onPick: (value: boolean) => void } };\n',
            "main.ts": 'import type { Commands, Options } from "./commands";\n'
                       'declare function listen(callback: Commands["pick"]): void;\n'
                       'declare function configure(options: Options): void;\n'
                       'listen(value => { const wrong: string = value; });\n'
                       'configure({ nested: { onPick: value => { const wrong: string = value; } } });\n'
                       'const callback: Commands["pick"] = value => { const wrong: string = value; };\n',
        },
    ),
    "imported_explicit_callback_type_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "codec.d.ts":
                'export declare function transform<T, E>(options: {\n'
                '    decode: (input: E) => T;\n'
                '    nested: { encode: (input: T) => E };\n'
                '}): void;\n'
                'export declare function take<T>(handler: (value: T, fallback?: T) => void): void;\n',
            "main.ts":
                'import * as Codec from "./codec";\n'
                'import { take } from "./codec";\n'
                'Codec.transform<ReadonlyArray<number>, string[]>({\n'
                '    decode: values => values.map(value => { const wrong: number = value; return 0; }),\n'
                '    nested: { encode: values => values.map(value => { const wrong: string = value; return ""; }) },\n'
                '});\n'
                'take<boolean>((value, fallback) => {\n'
                '    const wrong: number = value;\n'
                '    const missing: boolean = fallback;\n'
                '});\n',
        },
    ),
    "imported_callback_annotation_with_this": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "callbacks.d.ts": 'export type Handler<T> = (this: boolean, value: T, label: string) => void;\n',
            "main.ts": 'import type { Handler } from "./callbacks";\n'
                       'const run: Handler<number> = (value, label) => {\n'
                       '    const wrong: string = value;\n'
                       '    const alsoWrong: number = label;\n'
                       '};\n'
                       'const local: (this: boolean, enabled: boolean) => void = enabled => { const wrong: string = enabled; };\n'
                       'const receiver: Handler<number> = function (this: boolean, value, label) { const wrong: number = label; };\n'
                       'let maybe: Handler<string> | null = null;\n'
                       'maybe = (value, label) => { const wrong: boolean = value; };\n',
        },
    ),
    "jsx_primitive_prop_mismatches": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","strict":true},"files":["index.tsx"]}',
            "widget.tsx": 'export function Widget(props: { label: string; count?: number }) { return null; }\n',
            "index.tsx": 'import { Widget } from "./widget";\n'
                         'type Count = number;\n'
                         'function Local(props: { label: string; count?: Count }) { return null; }\n'
                         'export const first = <Local label={1} count={undefined} />;\n'
                         'export const second = <Widget label={true} count={"wrong"} />;\n'
                         'export const quoted = <Widget label="yes" count="wrong" />;\n'
                         'export const shorthand = <Local label count />;\n'
                         'export const valid = <Widget label="yes" count={undefined} />;\n',
        },
    ),
    "jsx_generic_callback_object_members": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"jsx":"preserve","noEmit":true,"target":"ES2022"},"files":["index.tsx"]}\n'
            ),
            "base.d.ts": (
                'export declare class Component<Props> {\n'
                '    constructor(props: Props);\n'
                '    readonly props: Readonly<Props>;\n'
                '}\n'
            ),
            "info.d.ts": (
                'export type Entry<T> = { item: T; index: number };\n'
                'export type Render<T> = (info: Entry<T>) => string;\n'
                'export type RenderPair<A, B> = (info: { first: A; second: B; count: number }) => string;\n'
            ),
            "list.d.ts": (
                'import type { Render } from "./info";\n'
                'import { Component } from "./base";\n'
                'interface Props<T> { data: ReadonlyArray<T>; renderItem?: Render<T> | undefined }\n'
                'export declare class List<T> extends Component<Props<T>> {}\n'
                'import type { RenderPair } from "./info";\n'
                'export declare function Pair<L,R>(props: { left: readonly L[]; right: readonly R[]; render: RenderPair<R,L> }): null;\n'
            ),
            "index.tsx": (
                'import { List } from "./list";\n'
                'interface Row { key: string; }\n'
                'declare const rows: readonly Row[];\n'
                'const el = <List data={rows} renderItem={({ item, index }) => {\n'
                '    const badKey: number = item.key;\n'
                '    const badIndex: boolean = index;\n'
                '    return item.key;\n'
                '}}/>;\n'
                'const explicit = <List<Row> renderItem={record => {\n'
                '    const wrong: boolean = record.item.key;\n'
                '    return record.item.key;\n'
                '}} data={rows}/>;\n'
                'const strings = <List data={["x", "y"]} renderItem={({ item: text }) => {\n'
                '    const wrong: number = text;\n'
                '    return text;\n'
                '}}/>;\n'
                'const literals = <List data={[{ key: "x" }]} renderItem={({ item: row }) => {\n'
                '    const wrong: number = row.key;\n'
                '    return row.key;\n'
                '}}/>;\n'
                'import { Pair } from "./list";\n'
                'const pair = <Pair left={rows} right={[2]} render={({ first: n, second: row, count }) => {\n'
                '    const badLeft: boolean = row.key;\n'
                '    const badRight: string = n;\n'
                '    const badCount: string = count;\n'
                '    return row.key;\n'
                '}}/>;\n'
                'const nested = <List data={rows} renderItem={({ item: outer }) => {\n'
                '    const inner = <List data={[42]} renderItem={({ item }) => {\n'
                '        const wrongItem: string = item;\n'
                '        const wrongOuter: number = outer.key;\n'
                '        return outer.key;\n'
                '    }}/>;\n'
                '    const stillWrong: number = outer.key;\n'
                '    return outer.key;\n'
                '}}/>;\n'
            ),
        },
    ),
    "jsx_generic_class_collection_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"jsx":"preserve","noEmit":true,"target":"ES2022"},"files":["index.tsx"]}\n'
            ),
            "base.d.ts": (
                'export declare class Component<Props> {\n'
                '    constructor(props: Props);\n'
                '    readonly props: Readonly<Props>;\n'
                '}\n'
            ),
            "list.d.ts": (
                'import { Component } from "./base";\n'
                'interface Props<T> {\n'
                '    data: ArrayLike<T> | null | undefined;\n'
                '    keyExtractor?: ((item: T, index: number) => string) | undefined;\n'
                '    getItemLayout?: ((data: ArrayLike<T> | null | undefined, index: number) => number) | undefined;\n'
                '}\n'
                'declare abstract class ListBase<T, P> extends Component<P> {}\n'
                'export declare class List<T = any> extends ListBase<T, Props<T>> {}\n'
                '\n'
                'type Required<T> = { data: Readonly<ArrayLike<T>> | undefined };\n'
                'type Handlers<T> = { select?: ((item: T, index: number) => string) | undefined };\n'
                'type Combined<T> = Omit<Required<T>, keyof Handlers<T> | keyof {}> & Omit<Handlers<T>, keyof {}>;\n'
                'interface GeneratedProps<T> extends Readonly<Omit<{ other?: number }, keyof Combined<T> | keyof {}> & Combined<T>> {}\n'
                'export declare class Generated<T> extends Component<GeneratedProps<T>> {\n'
                '    constructor(props: GeneratedProps<T>);\n'
                '}\n'
                'export declare class Swapped<V, T> extends List<T> {}\n'
            ),
            "index.tsx": (
                'import { List } from "./list";\n'
                'interface Row { key: string }\n'
                'declare const rows: readonly Row[];\n'
                'const grid = <List data={rows} keyExtractor={(row, index) => {\n'
                '    const badKey: number = row.key;\n'
                '    const badIndex: boolean = index;\n'
                '    return row.key;\n'
                '}} getItemLayout={(_data, index) => index}/>;\n'
                '\n'
                'import { Generated, Swapped } from "./list";\n'
                'const other = <Generated data={rows} select={(item, index) => { const x: number = item.key; const y: boolean = index; return item.key; }}/>;\n'
                'const swapped = <Swapped<boolean, Row> keyExtractor={item => { const x: number = item.key; return item.key; }} data={rows}/>;\n'
            ),
        },
    ),
    "jsx_generic_collection_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"jsx":"preserve","noEmit":true,"target":"ES2022"},"files":["index.tsx"]}\n'
            ),
            "list.d.ts": (
                'interface ScrollProps { children?: unknown; horizontal?: boolean; onScroll?: () => void }\n'
                'type ScrollBase<S> = Omit<S, "children" | "onScroll">;\n'
                'interface DataMode<T> { data: ReadonlyArray<T>; children?: never }\n'
                'interface ChildrenMode { data?: never; children?: unknown }\n'
                'interface Handlers<T, K extends string | undefined> {\n'
                '    keyExtractor?: (item: T, index: number) => string;\n'
                '    getItemType?: (item: T, index: number) => K;\n'
                '}\n'
                'type Base<T,S = Record<string,any>,K extends string | undefined = string | undefined> =\n'
                '    ScrollBase<S> & Handlers<T,K> & (DataMode<T> | ChildrenMode);\n'
                'type Override<T,K extends string | undefined> = Omit<Base<T,ScrollProps,K>, "horizontal"> & { horizontal?: boolean };\n'
                'export type ListProps<T = any, K extends string | undefined = string | undefined> = Override<T,K>;\n'
                'type HandlerKeys = "keyExtractor" | "getItemType";\n'
                'type CollectionProps<T> = Omit<ListProps<T>, HandlerKeys | "ref"> & Pick<ListProps<T>, HandlerKeys>;\n'
                'type ListComponent = <Item = any>(props: CollectionProps<Item> & { ref?: unknown }) => null;\n'
                'export declare const List: ListComponent;\n'
                '\n'
                'export declare function Grid<T>(props: {\n'
                '    rows?: readonly T[];\n'
                '    alternatives?: ReadonlyArray<T>;\n'
                '    cell: (value: T) => string;\n'
                '    independent?: <T>(value: T) => T;\n'
                '}): null;\n'
            ),
            "index.tsx": (
                'import { List } from "./list";\n'
                'interface Row { key: string; kind: "group" | "item" }\n'
                'declare const rows: readonly Row[];\n'
                'const list = <List data={rows} keyExtractor={(item, index) => {\n'
                '    const wrongKey: number = item.key;\n'
                '    const wrongIndex: boolean = index;\n'
                '    return item.key;\n'
                '}} getItemType={item => item.kind} />;\n'
                '\n'
                'const reordered = <List keyExtractor={item => { const wrong: boolean = item.key; return item.key; }} data={rows}/>;\n'
                'const numbers = <List data={[1, 2]} keyExtractor={value => { const wrong: string = value; return ""; }}/>;\n'
                'const explicit = <List<Row> keyExtractor={item => { const wrong: number = item.key; return item.key; }} data={rows}/>;\n'
                'const objects = <List data={[{ key: "red" }, { key: "blue" }]} keyExtractor={item => { const wrong: number = item.key; return item.key; }}/>;\n'
                'const unknown = <List data={rows} keyExtractor={item => item.missing}/>;\n'
                'const annotated = <List data={rows} keyExtractor={(item: Row) => { const wrong: boolean = item.key; return item.key; }}/>;\n'
                '\n'
                'import { Grid as Columns } from "./list";\n'
                'const first = <Columns rows={rows} cell={item => { const wrong: number = item.key; return item.key; }} independent={value => value}/>;\n'
                'const other = <Columns cell={item => { const wrong: number = item.key; return item.key; }} alternatives={rows}/>;\n'
            ),
        },
    ),
    "jsx_inherited_callback_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","strict":true},"files":["index.tsx"]}',
            "base.ts": 'export interface Base { onPick: (value: number) => void; onFlag: (flag: boolean) => void }\n',
            "widget.tsx": 'import type { Base } from "./base";\n'
                          'interface Props extends Base { onPick: (value: number | string) => void }\n'
                          'export function Widget(props: Props) { return null; }\n',
            "index.tsx": 'import type { Base } from "./base";\n'
                         'import { Widget } from "./widget";\n'
                         'interface LocalProps extends Base { onActivate?: () => void }\n'
                         'function Local(props: LocalProps) { return null; }\n'
                         'export const local = <Local onPick={value => { const wrong: string = value; }} onFlag={() => {}} />;\n'
                         'export const remote = <Widget onPick={value => { const wrong: boolean = value; }}\n'
                         '    onFlag={flag => { const wrong: string = flag; }} />;\n',
        },
    ),
    "jsx_conditional_intrinsic_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "index.tsx": (
                'import {Area, Limited} from "./wrapper";\n'
                'export const views = <>\n'
                ' <Area change={e => { const wrong: number = e.text; }} />\n'
                ' <Area select={untyped => untyped} />\n'
                ' <Limited change={untyped => untyped} />\n'
                '</>;\n'
            ),
            "node_modules/custom-ui/index.d.ts": (
                'export namespace JSX {\n'
                '  interface IntrinsicElements {\n'
                '    area: { change?: (e:{text:string})=>void; select?: any; };\n'
                '    input: { change?: (e:{count:number})=>void; };\n'
                '  }\n'
                '}\n'
                'export type Constructor<P> = ((props:P)=>object|null) | (new(props:P)=>object);\n'
                'export type Props<T extends keyof JSX.IntrinsicElements | Constructor<any>> = T extends Constructor<infer P> ? P\n'
                '  : T extends keyof JSX.IntrinsicElements ? JSX.IntrinsicElements[T] : {};\n'
                'export type Narrow<T extends keyof JSX.IntrinsicElements> = T extends keyof JSX.IntrinsicElements & "input" ? JSX.IntrinsicElements[T] : { change: any };\n'
            ),
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export { JSX } from "./index";\n',
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true,"noEmit":true},"files":["index.tsx"]}\n',
            "wrapper.tsx": (
                'import type {Props, Narrow} from "custom-ui";\n'
                'type AreaProps = Props<"area"> & { size?: number };\n'
                'export function Area(props:AreaProps) { return null; }\n'
                'export function Limited(props: Narrow<"area">) { return null; }\n'
            ),
        },
    ),
    "intersect_generic_interface_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "contracts.ts": (
                'export interface Events { change?: (value: string) => void; }\n'
                'interface Keyed { key?: string; }\n'
                'export interface WithRef<T> extends Keyed { ref?: (value: T) => void; }\n'
            ),
            "index.tsx": (
                'import { Input, Untyped } from "./wrapper";\n'
                'export const good = <Input change={value => { const wrong: number = value; }} />;\n'
                'export const unchecked = <Untyped change={value => value} />;\n'
            ),
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export namespace JSX { interface IntrinsicElements {} }\n',
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true,"noEmit":true},"files":["index.tsx"]}\n',
            "wrapper.tsx": (
                'import type * as UI from "./contracts";\n'
                'type Props = Omit<UI.Events & UI.WithRef<number>, "key">;\n'
                'export function Input(props: Props) { return null; }\n'
                'export function Untyped(props: Omit<UI.Events & UI.WithRef<number>, "change"> & { change?: any }) { return null; }\n'
            ),
        },
    ),
    "jsx_decorated_intrinsic_handlers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "index.tsx": (
                'import { Input, Loose } from "./wrapper";\n'
                'export const view = <>\n'
                '    <Input change={event => { const wrong: string = event.count; }} />\n'
                '    <Input onValueChange={value => { const wrong: number = value; }} />\n'
                '    <Input change={event => { const correct: boolean = event.prevented; }} />\n'
                '    <Input unchecked={value => value} />\n'
                '    <Loose change={event => event} />\n'
                '</>;\n'
            ),
            "node_modules/custom-ui/index.d.ts": (
                'export namespace JSX {\n'
                '  interface IntrinsicElements { input: { change?: (event: { count: number }) => void; unchecked?: any; size?: number }; }\n'
                '}\n'
                'export type Constructor<P> = ((props: P) => object | null) | (new (props: P) => object);\n'
                'export type Props<T extends keyof JSX.IntrinsicElements | Constructor<any>> = T extends Constructor<infer P> ? P\n'
                '  : T extends keyof JSX.IntrinsicElements ? JSX.IntrinsicElements[T] : {};\n'
                'export type WithRef<T extends keyof JSX.IntrinsicElements | Constructor<any>> = T extends Constructor<infer P> ? P : Props<T>;\n'
                'export interface Synthetic { count: number }\n'
            ),
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export { JSX } from "./index";\n',
            "node_modules/primitive/extra.d.ts": 'export type Handled<E> = E & { prevented:boolean };\n',
            "node_modules/primitive/index.d.ts": 'export type { InputProps } from "./input";\n',
            "node_modules/primitive/input.d.ts": (
                'import type { Common } from "./internals";\n'
                'export interface InputProps extends Common<"input", {}> {\n'
                '    onValueChange?: ((value: string) => void) | undefined;\n'
                '}\n'
            ),
            "node_modules/primitive/internals.d.ts": (
                'import type * as UI from "custom-ui";\n'
                'import type { Handled } from "./extra";\n'
                'type Handler<T> = T extends ((event:infer E)=>any) ? E extends UI.Synthetic ? (event:Handled<E>)=>ReturnType<T> : T : T extends undefined ? undefined : T;\n'
                'type Decorate<T> = {[K in keyof T]:Handler<T[K]>};\n'
                'export type Common<Tag extends keyof UI.JSX.IntrinsicElements, State> = Omit<Decorate<UI.WithRef<Tag>>, "className" | "style"> & {style?: (state:State)=>string};\n'
                'type Remove<T> = T extends ((event:infer E)=>any) ? E extends UI.Synthetic ? any : T : T;\n'
                'type Loose<T> = { [K in keyof T]: Remove<T[K]> };\n'
                'export type LooseProps<Tag extends keyof UI.JSX.IntrinsicElements> = Omit<Loose<UI.WithRef<Tag>>, "size">;\n'
            ),
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true,"noEmit":true},"files":["index.tsx"]}\n',
            "wrapper.tsx": (
                'import type { InputProps } from "primitive";\n'
                'import type { LooseProps } from "primitive/internals";\n'
                'export function Input(props: InputProps) { return null; }\n'
                'export function Loose(props: LooseProps<"input">) { return null; }\n'
            ),
        },
    ),
    "jsx_forwarded_intrinsic_selector": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "index.tsx": (
                'import { Input } from "./wrapper";\n'
                'export const view = <>\n'
                '    <Input change={event => { const wrong: string = event.count; }} />\n'
                '    <Input pair={(value, n) => { const wrong: boolean = n; }} />\n'
                '    <Input unchecked={value => value} />\n'
                '</>;\n'
            ),
            "node_modules/custom-ui/index.d.ts": (
                'export namespace JSX {\n'
                '  interface IntrinsicElements { input: { change?: (event: { count: number }) => void; unchecked?: any; pair?: (value: string, n: number) => void; size?: number }; }\n'
                '}\n'
                'export type Constructor<P> = ((props: P) => object | null) | (new (props: P) => object);\n'
                'export type Props<T extends keyof JSX.IntrinsicElements | Constructor<any>> = T extends Constructor<infer P> ? P\n'
                '  : T extends keyof JSX.IntrinsicElements ? JSX.IntrinsicElements[T] : {};\n'
                'export type WithRef<T extends keyof JSX.IntrinsicElements | Constructor<any>> = T extends Constructor<infer P> ? P : Props<T>;\n'
                'export interface Synthetic { count: number }\n'
            ),
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export { JSX } from "./index";\n',
            "selector.ts": (
                'import type * as UI from "custom-ui";\n'
                'export type Decorated<Tag extends keyof UI.JSX.IntrinsicElements, State = {}> = UI.WithRef<Tag> & { render?: State };\n'
                'export declare function render(): void;\n'
                'export declare namespace render {\n'
                '    type Props<Tag extends keyof UI.JSX.IntrinsicElements, State = {}> = Decorated<Tag, State>;\n'
                '}\n'
            ),
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true,"noEmit":true},"files":["index.tsx"]}\n',
            "wrapper.tsx": (
                'import { render } from "./selector";\n'
                'interface Props extends render.Props<"input"> { size?: number }\n'
                'export function Input(props: Props) { return null; }\n'
            ),
        },
    ),
    "jsx_imported_indexed_callback_props": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","strict":true},"files":["index.tsx"]}',
            "commands.ts": 'export interface Commands { pick: (value: number) => void }\n'
                           'export type DirectProps = { onPick: (value: boolean) => void };\n',
            "widget.tsx": 'import type { Commands } from "./commands";\n'
                          'export function Widget(props: { onPick: Commands["pick"] }) { return null; }\n',
            "index.tsx": 'import type { Commands, DirectProps } from "./commands";\n'
                         'import { Widget } from "./widget";\n'
                         'function Local(props: { onPick: Commands["pick"] }) { return null; }\n'
                         'function Direct(props: DirectProps) { return null; }\n'
                         'export const first = <Local onPick={value => { const wrong: string = value; }} />;\n'
                         'export const second = <Widget onPick={value => { const wrong: string = value; }} />;\n'
                         'export const third = <Direct onPick={value => { const wrong: string = value; }} />;\n',
        },
    ),
    "jsx_recovery_child": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","target":"es2015"},"files":["index.tsx"]}',
            "index.tsx": 'const view = <A>{key: <B/> }</A>;\n',
        },
    ),
    "jsx_recovery_attribute": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","target":"es2015"},"files":["index.tsx"]}',
            "index.tsx": 'const view = <A attr={<A>{}}>text</A>;\n',
        },
    ),
    "jsx_recovery_conditional": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","target":"es2015"},"files":["index.tsx"]}',
            "index.tsx": 'const view = <A>{<A><A>{a ? <A><A></A> : <A><A></A>}</A>}</A>;\n',
        },
    ),
    "jsx_recovery_unfinished": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","target":"es2015"},"files":["index.tsx"]}',
            "index.tsx": 'const view = <A>{x\n',
        },
    ),
    "jsx_missing_intrinsics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx": 'declare const Component: any;\n'
                         'export const view = <><section><Component /><custom-tag /></section></>;\n'
                         'export const second = <span />;\n',
        },
    ),
    "jsx_resolved_runtime_intrinsics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true},'
                             '"files":["index.tsx"]}',
            "index.tsx": 'export const view = <><span /><div></div></>;\n',
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export declare const jsx: any;\n'
                                                        'export namespace JSX { interface Element {} }\n',
        },
    ),
    "jsx_excess_attributes_without_runtime": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx": 'interface Props { label: string; ready?: boolean }\n'
                         'declare function Named(props: Props): null;\n'
                         'declare function Inline(props: { readonly count: number; label?: string }): null;\n'
                         'declare function Indexed(props: { [key: string]: string }): null;\n'
                         'declare const label: any;\n'
                         'declare const literal: "chosen";\n'
                         'export const first = <Named key={literal} label={label} ready />;\n'
                         'export const second = <Inline count={2} typo={false} />;\n'
                         'export const wrong = <Named key="x" label={2} />;\n'
                         'export const valid = <Indexed key="x" />;\n',
        },
    ),
    "jsx_excess_attributes_with_children": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","target":"ES2022","strict":true},'
                             '"files":["index.tsx"]}',
            "symbols.ts": 'const names = { add: 1, close: 2 };\n'
                          'export type Icon = keyof typeof names | { custom: string };\n',
            "index.tsx":
                'import type { Icon } from "./symbols";\n'
                'declare function Box(props: { readonly children?: any }): null;\n'
                'declare function Button(props: { readonly icon: Icon; readonly enabled?: boolean; readonly children?: any }): null;\n'
                'declare const title: string | undefined;\n'
                'declare const actions: readonly { readonly icon: Icon; readonly enabled?: boolean }[] | undefined;\n'
                'export const plain = <Box key="plain">a title</Box>;\n'
                'export const mixed = <Box key="mixed">{title}{2}</Box>;\n'
                'export const nested = <Box key="nested"><Box /></Box>;\n'
                'export const empty = <Box key="empty">\n  {/* empty */}\n</Box>;\n'
                'export const sameLine = <Box key="space"> </Box>;\n'
                'export const buttons = (actions ?? []).slice().map(action => (\n'
                '    <Button key="button" icon={action.icon} enabled={action.enabled}><Box /><Box /></Button>\n'
                '));\n',
        },
    ),
    "jsx_excess_attributes_with_inferred_element_values": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx":
                'declare function Box(props: { icon?: any; children?: any }): null;\n'
                'declare const flag: boolean;\n'
                'declare const items: string[];\n'
                'const icon = flag ? <Box /> : null;\n'
                'function render(rows: string[]) { return rows.map(row => row ? <Box /> : <Box />); }\n'
                'export const nested = <Box key="icon" icon={icon} />;\n'
                'export const direct = <Box key="direct" icon={<Box />} />;\n'
                'export const list = <Box key="list">{render(items)}</Box>;\n'
                'export const mixed = <Box key="mixed">{flag ? <Box /> : null}{render(items)}</Box>;\n',
        },
    ),
    "jsx_excess_attributes_with_any_unions": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx":
                'import type { External } from "missing";\n'
                'declare function Box(props: { value?: "fixed" | External; raw: External; alt: any | string }): null;\n'
                'declare const raw: External;\n'
                'declare const alt: number | External;\n'
                'export const view = <Box key="id" value={<Box raw={raw} alt={alt} />} raw={raw} alt={alt} />;\n',
        },
    ),
    "jsx_excess_attributes_with_forwarded_void_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "actions.ts": 'export interface Actions { select(value: string): void }\n',
            "index.tsx":
                'import type { Actions } from "./actions";\n'
                'declare function Box(props: { select: () => void; dismiss: () => void }): null;\n'
                'export function show(actions: Actions) {\n'
                '    const dismiss = (value: string) => { value.trim(); };\n'
                '    return <Box key="id" select={() => actions.select("x")} dismiss={() => dismiss("x")} />;\n'
                '}\n',
        },
    ),
    "jsx_indexed_prop_type_display": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "fields.ts":
                'export interface Item { name: string }\n'
                'export interface Events { event: (original: Item, options: { enabled: boolean }) => void }\n'
                'export interface Fields { item: Item; callback?: (input: string) => void; events: Events }\n',
            "index.tsx":
                'import * as Remote from "missing";\n'
                'import type { Thing, Ref } from "missing";\n'
                'import { ExternalComponent } from "missing";\n'
                'import type { Fields } from "./fields";\n'
                'interface Local { apply: (input: string) => void; optional?: (value: number) => void; rows: readonly { label: string }[] }\n'
                'declare const apply: Local["apply"];\n'
                'declare const optional: Local["optional"];\n'
                'declare const row: Local["rows"][number];\n'
                'declare const ref: Ref<Thing | null>;\n'
                'declare function Box(props: {\n'
                '  a: Remote.ComponentProps<typeof ExternalComponent>["context"];\n'
                '  b: Remote.Data; c?: Remote.Data; d: Thing[string][number];\n'
                '  e: Ref<Thing | null>; f: Local["apply"]; g: Local["optional"]; h: Local["rows"][number];\n'
                '}): null;\n'
                'export const view = <Box key="k" a={0} b={0} c={0} d={0} e={ref} f={apply} g={optional} h={row} />;\n'
                'declare function Imported(props: { item: Fields["item"]; callback: Fields["callback"] }): null;\n'
                'declare const item: Fields["item"];\n'
                'declare const callback: Fields["callback"];\n'
                'export const imported = <Imported key="i" item={item} callback={callback} />;\n'
                'declare function Events(props: { event: Fields["events"]["event"] }): null;\n'
                'declare const emit: any;\n'
                'export const events = <Events key="e" event={(received, options) => emit(received, options)} />;\n'
                'declare function Recovery(props: { event: Remote.ComponentProps<typeof ExternalComponent>["event"] }): null;\n'
                'export const recovery = <Recovery key="r" event={({ signal, event: renamed }) => emit(signal, renamed)} />;\n'
                'export const mapped = emit.map(({ id }) => <Recovery key={id.name} event={emit} />);\n',
        },
    ),
    "jsx_global_intrinsic_attributes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx","global.d.ts"]}',
            "index.tsx": 'declare function Widget(props: { label: string }): null;\n'
                         'export const view = <Widget key="x" label="yes" />;\n',
            "global.d.ts": 'export {};\n'
                           'declare global { namespace JSX { interface IntrinsicAttributes { key?: string } } }\n',
        },
    ),
    "jsx_imported_excess_attributes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "widgets.tsx": 'export interface Row { readonly title: string }\n'
                           'interface Props { label: string; ready?: boolean; onClose?: () => void }\n'
                           'export function Widget(props: Props) { return null; }\n'
                           'export const Inline = (props: { readonly count: number; title?: string; onClose?: () => void }) => null;\n'
                           'export function Card(props: { readonly row: Row }) { return null; }\n',
            "index.tsx": 'import * as widgets from "./widgets";\n'
                         'import { Widget, Card, type Row } from "./widgets";\n'
                         'import * as values from "missing-values";\n'
                         'import type { External } from "missing-types";\n'
                         'declare const state: { ready?: boolean };\n'
                         'declare const row: Row;\n'
                         'declare const external: External;\n'
                         'type Close = () => void;\n'
                         'declare const close: Close;\n'
                         'function Local(props: { close?: Close; id: External }) { return null; }\n'
                         'export const first = <Widget key="id" label={values.read()} ready={state.ready} onClose={() => values.close()} />;\n'
                         'export const second = <widgets.Inline count={2} extra={false} onClose={() => {}} />;\n'
                         'export const mismatch = <widgets.Inline key="id" count="wrong" />;\n'
                         'export const named = <Card key={external.value} row={row} />;\n'
                         'export const local = <Local key="id" close={close} id={external} />;\n',
        },
    ),
    "jsx_missing_required_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "switch.tsx": 'import type { NativeProps } from "missing-native";\n'
                          'export type SwitchProps = Pick<NativeProps, "value" | "label" | "style" | "id" | "onChange">;\n'
                          'export function Switch(props: SwitchProps) { return null; }\n',
            "index.tsx": 'import { Switch } from "./switch";\n'
                         'declare function Label(props: { text: string; style?: string }): null;\n'
                         'declare function Many(props: { x: string; y: number; z: boolean; a: string; b: number }): null;\n'
                         'declare function More(props: { x: string; y: number; z: boolean; a: string; b: number; c: string }): null;\n'
                         'declare function Child(props: { children: string }): null;\n'
                         'declare function change(value: boolean): void;\n'
                         'export const empty = <Label />;\n'
                         'export const extra = <Label extra="value" />;\n'
                         'export const arrowExtra = <Label text="ready" extra={next => change(next)} />;\n'
                         'export const identityExtra = <Label text="ready" extra={next => next} />;\n'
                         'export const constExtra = <Label text="ready" extra={(value: number) => "kept" as const} />;\n'
                         'export const many = <Many />;\n'
                         'export const more = <More />;\n'
                         'export const missingChild = <Child />;\n'
                         'export const emptyChild = <Child>{/* empty */}</Child>;\n'
                         'export const withChild = <Child>yes</Child>;\n'
                         'export const selected = <Switch value={true} style={{ alignSelf: "center" }} onChange={next => change(next)} />;\n'
                         'export const complete = <Switch value={true} style={{ alignSelf: "center" }} label="ready" id="id" onChange={change} />;\n'
                         'export function guarded(props: Omit<any, "ignored"> & { value: boolean | null }) {\n'
                         '    return props.value === null ? null : <Switch label={props.label} value={props.value} />;\n'
                         '}\n'
                         'export const spread = <Label {...{ text: "supplied" }} />;\n',
        },
    ),
    "jsx_excess_attribute_type_display": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "widgets.tsx": 'export type Mode = "day" | "night";\n'
                           'export type Row = { label: string };\n'
                           'export declare function Widget(props: { mode: Mode; rows: ReadonlyArray<Row>; selected: boolean; '
                           'onChange?: (item: { title: string }, count?: number) => void }): null;\n',
            "index.tsx": 'import { Widget, type Mode, type Row } from "./widgets";\n'
                         'declare const mode: Mode;\n'
                         'declare const rows: readonly Row[];\n'
                         'declare const opaque: any;\n'
                         'declare const onChange: (item: { title: string }, count?: number) => void;\n'
                         'export const view = <Widget key={mode} mode={mode} rows={rows} '
                         'selected={opaque === mode} onChange={onChange} />;\n',
        },
    ),
    "jsx_excess_attribute_inferred_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx": (
                'import type { Attachment, FileAttachment } from "missing";\n'
                'interface Row { label: string }\n'
                'declare const rows: Row[];\n'
                'declare const dynamic: any, enabled: boolean;\n'
                'declare const derived: Extract<Attachment, "file">;\n'
                'declare function isFile(value: Attachment): value is FileAttachment;\n'
                'declare function RowView(props: { row: Row; title: string }): null;\n'
                'declare function FileView(props: { file: FileAttachment }): null;\n'
                'export const indexed = <RowView key="id" row={rows[0]} title="row" />;\n'
                'export const conditional = <RowView key={enabled ? dynamic.id : "id"} row={rows[0]} title="row" />;\n'
                'export const extracted = <RowView key={derived} row={rows[0]} title="row" />;\n'
                'export function narrow(attachment: Attachment) {\n'
                '    return isFile(attachment) ? <FileView key="id" file={attachment} /> : null;\n'
                '}\n'
                'export const mapped = dynamic.map(item => isFile(item) ? <FileView key={item.id} file={item} /> : null);\n'
            ),
        },
    ),
    "jsx_excess_attribute_callback_elision": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "index.tsx": (
                'interface AttachmentDestinationForTheCurrentWorkspaceSession { path: string }\n'
                'declare const destinations: readonly AttachmentDestinationForTheCurrentWorkspaceSession[];\n'
                'declare const dynamic: any;\n'
                'declare const open: ((path: string) => void) | undefined;\n'
                'declare function Short(props: { readonly size: number; readonly enabled: boolean; '
                'readonly onOpen?: (path: string) => void }): null;\n'
                'declare function Long(props: { readonly destinations: readonly AttachmentDestinationForTheCurrentWorkspaceSession[]; '
                'readonly size: number; readonly enabled: boolean; readonly onOpen?: (path: string) => void; '
                'readonly onDismiss?: (path: string) => void }): null;\n'
                'export function show(options: { size?: number }) {\n'
                '    const size = options.size ?? 1;\n'
                '    const key = JSON.stringify(dynamic.id);\n'
                '    const short = <Short key={String(key)} size={size} enabled={!dynamic.disabled} onOpen={open} />;\n'
                '    return <Long key={key} destinations={destinations} size={size} enabled={!dynamic.disabled} '
                'onOpen={open} onDismiss={open} />;\n'
                '}\n'
            ),
        },
    ),
    "jsx_compound_prop_diagnostics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "widgets.tsx":
                'import type { RefObject } from "missing";\n'
                'export interface Left { kind: "left"; count: number }\n'
                'export type Right = { kind: "right"; title: string };\n'
                'export type Choice = Left | Right;\n'
                'export type Tagged = { id: string } & (Left | Right);\n'
                'export interface Wrapper<T> { value: T }\n'
                'export type Scalar = number | string;\n'
                'export type Label = Wrapper<string>;\n'
                'export declare function Panel(props: { value: Choice; tag: Tagged; ref: RefObject<Right | null> }): null;\n'
                'export declare function Control(props: { label: Label; rank: Wrapper<Scalar>; '
                'mode: "zulu" | "alpha"; onSelect?: (item: Left | Right) => void }): null;\n'
                'declare const defaults: { readonly start: 1 };\n'
                'interface NamedProps { title: string; unused?: keyof typeof defaults }\n'
                'export declare function Named(props: NamedProps): null;\n',
            "index.tsx":
                'import type { RefObject } from "missing";\n'
                'import { Panel, Control, Named, type Left, type Right, type Choice, type Tagged, '
                'type Label, type Scalar, type Wrapper } from "./widgets";\n'
                'declare const choice: Choice, tag: Tagged, ref: RefObject<Right | null>;\n'
                'declare const label: Label, rank: Wrapper<Scalar>, mode: "zulu" | "alpha";\n'
                'declare const select: ((item: Left | Right) => void) | undefined;\n'
                'export const panel = <Panel key="row" value={choice} tag={tag} ref={ref} />;\n'
                'export const control = <Control key="row" label={label} rank={rank} mode={mode} onSelect={select} />;\n'
                'export const named = <Named key="row" title="title" />;\n',
        },
    ),
    "jsx_imported_props_across_modules": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "types.ts":
                'export interface Settings { readonly label: string; active?: boolean; onSelect?: (index: number) => void }\n'
                'export type Controls = { readonly title: string; onClose: () => void };\n',
            "widgets.tsx":
                'import type { Settings as ImportedSettings } from "./types";\n'
                'export type Options = ImportedSettings;\n'
                'export declare function Widget(props: Options): null;\n',
            "index.tsx":
                'import { Widget } from "./widgets";\n'
                'import type { Controls as Props } from "./types";\n'
                'declare const select: (index: number) => void;\n'
                'declare function Local(props: Props): null;\n'
                'export const first = <Widget key="row" label="name" onSelect={select} />;\n'
                'export const second = <Local key="row" title="name" onClose={() => {}} />;\n'
                'export const valid = <Widget label="name" onSelect={index => index.toFixed()} />;\n',
        },
    ),
    "imported_intersection_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},"files":["index.tsx"]}',
            "native.ts": 'export interface NativeProps {\n'
                         '    onSelect?: (index: number) => void;\n'
                         '    onPaste?: (values: ReadonlyArray<string>) => void;\n'
                         '    onLoose?: (values: any[]) => void;\n'
                         '}\n',
            "relay.ts": 'export type { NativeProps } from "./native";\n',
            "widget.tsx": 'import type { NativeProps } from "./relay";\n'
                          'export type Props = NativeProps & { onClose?: (save: boolean) => void };\n'
                          'export declare function Widget(props: Props): null;\n'
                          'export declare function Render(props: { children: (index: number) => void }): null;\n',
            "index.tsx": 'import type { NativeProps } from "./native";\n'
                         'import { Render, Widget } from "./widget";\n'
                         'declare function Local(props: NativeProps & { compact?: boolean }): null;\n'
                         'declare function configure(props: NativeProps & { compact?: boolean }): void;\n'
                         'declare function LocalRender(props: { children: (checked: boolean) => void }): null;\n'
                         'export const remote = <Widget onSelect={index => { const bad: string = index; }}\n'
                         '    onPaste={values => values.forEach(value => { const bad: number = value; })}\n'
                         '    onLoose={values => values.forEach(value => value.keep())}\n'
                         '    onClose={save => { const bad: number = save; }} />;\n'
                         'export const local = <Local onSelect={index => { const bad: boolean = index; }} />;\n'
                         'configure({ onSelect: index => { const bad: boolean = index; } });\n'
                         'export const render = <Render>{index => { const bad: string = index; }}</Render>;\n'
                         'export const localRender = <LocalRender>{checked => { const bad: number = checked; }}</LocalRender>;\n',
        },
    ),
    "overlapping_intersection_callback_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true,"noUncheckedIndexedAccess":true},"files":["index.tsx"]}',
            "native.ts": 'export interface NativeProps {\n'
                         '    onSelect?: (index: number) => void;\n'
                         '    onPaste?: (values: number[]) => void;\n'
                         '    onList?: (...values: number[]) => void;\n'
                         '}\n',
            "widget.tsx": 'import type { NativeProps } from "./native";\n'
                          'export type Props = NativeProps & {\n'
                          '    onSelect: (name?: string) => void;\n'
                          '    onPaste?: (values: string[]) => void;\n'
                          '    onList?: (...values: string[]) => void;\n'
                          '};\n'
                          'export declare function Widget(props: Props): null;\n'
                          'export declare function configure(props: Props): void;\n',
            "index.tsx": 'import type { NativeProps } from "./native";\n'
                         'import { Widget, configure } from "./widget";\n'
                         'declare function local(props: { fn: (x: number) => void } & { fn: (x: string) => void }): void;\n'
                         'declare function mixed(props: NativeProps & { onSelect: (x: string) => void }): void;\n'
                         'declare function acceptUnion(props: { fn: ((x: number) => void) | ((x: string) => void) }): void;\n'
                         'export const view = <Widget onSelect={value => { const bad: number = value; }}\n'
                         '    onPaste={values => values.forEach(value => { const bad: number = value; })}\n'
                         '    onList={(...values) => { const bad: number = values[0]; }} />;\n'
                         'configure({ onSelect: value => { const bad: string = value; } });\n'
                         'local({ fn: value => { const bad: string = value; } });\n'
                         'mixed({ onSelect: value => { const bad: number = value; } });\n'
                         'acceptUnion({ fn: value => { const bad: string = value; } });\n',
        },
    ),
    "jsx_component_object_members": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","target":"ES2022","strict":true},"files":["index.tsx"]}',
            "widgets.tsx":
                'function Root(props: { children?: any }): null { return null; }\n'
                'function Row(props: { title: string; select?: (index: number) => void }): null { return null; }\n'
                'const Menu = (props: { readonly label: string }) => null;\n'
                'function Wide(props: { readonly accessibilityLabel?: string; readonly accessibilityHint?: string; '
                'readonly accessibilityValue?: string; readonly accessibilityRole?: string; '
                'readonly accessibilityState?: boolean; readonly onSelect?: () => void }): null { return null; }\n'
                'export const Widgets = Object.assign(Root, { Row, Menu: Object.assign(Menu, { Row }), Wide });\n',
            "barrel.ts": 'export { Widgets as UI } from "./widgets";\n',
            "index.tsx":
                'import { UI } from "./barrel";\n'
                'const Local = { Card: (props: { readonly active: boolean }) => null };\n'
                'export const local = <Local.Card key="id" active />;\n'
                'export const row = <UI.Row key="id" title="title" />;\n'
                'export const joined = <UI.Row key="id" title={["row", ""].filter(Boolean).join(" ")} />;\n'
                'export const menu = <UI.Menu key="id" label="label" />;\n'
                'export const wide = <UI.Wide key="id" />;\n'
                'export const typed = <UI.Row title="row" select={index => { const wrong: string = index; }} />;\n',
        },
    ),
    "jsx_runtime_with_intrinsics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true},'
                             '"files":["index.tsx"]}',
            "index.tsx": 'export const view = <div></div>;\n',
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export declare const jsx: any;\n'
                                                        'export namespace JSX { interface IntrinsicElements { div: {} } }\n',
        },
    ),
    "jsx_runtime_intrinsic_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true},'
                             '"files":["index.tsx"]}',
            "node_modules/custom-ui/jsx-runtime.d.ts": 'export { JSX } from "./core";\n',
            "node_modules/custom-ui/core.d.ts":
                'namespace UI {\n'
                '  interface Event<T> { value: T; count: number; }\n'
                '  type Handler<E> = { invoke(event: E): void }["invoke"];\n'
                '  interface Events<T> { change?: Handler<Event<T>> | undefined; }\n'
                '  export interface Input<T> extends Events<T> { select?: any; }\n'
                '  export type Props<P, T> = { ref?: T } & P;\n'
                '}\n'
                'export namespace JSX { interface IntrinsicElements {\n'
                '  button: { select?: (event: {id: number}) => void };\n'
                '  "custom-item": { select?: (name: string) => void };\n'
                '  input: UI.Props<UI.Input<string>, boolean>;\n'
                '  div: { select?: any };\n'
                '} }\n',
            "index.tsx":
                'const Button = (props: {select: (x: boolean) => void}) => null;\n'
                'export const buttons = <><button select={event => { const bad: string = event.id; }} />\n'
                '<custom-item select={name => { const bad: number = name; }} />\n'
                '<input change={event => { const bad: string = event.count; const wrong: boolean = event.value; }} />\n'
                '<div select={untyped => untyped} />\n'
                '<Button select={x => { const bad: string = x; }} /></>;\n',
        },
    ),
    "jsx_reexported_runtime_intrinsics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","jsxImportSource":"custom-ui","strict":true},'
                             '"files":["index.tsx"]}',
            "index.tsx": 'export const view = <><div></div><span /></>;\n',
            "node_modules/custom-ui/jsx-runtime.d.ts":
                'export { JSX } from "./core";\nexport declare const jsx: any;\n',
            "node_modules/custom-ui/core.d.ts": (
                'declare namespace Framework {\n'
                '    namespace JSX {\n'
                '        interface IntrinsicElements { div: {}; span: {} }\n'
                '    }\n'
                '}\n'
                'export = Framework;\n'
            ),
        },
    ),
    "jsx_global_intrinsics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","strict":true},'
                             '"files":["index.tsx","global.d.ts"]}',
            "index.tsx": 'export const view = <div></div>;\n',
            "global.d.ts": 'export {};\n'
                           'declare global { namespace JSX { interface IntrinsicElements { div: {} } } }\n',
        },
    ),
    "jsx_ambient_runtime": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"react-jsx","noImplicitAny":false},'
                             '"files":["index.tsx","runtime.d.ts"]}',
            "index.tsx": 'export const element = <span />;\n',
            "runtime.d.ts": 'declare module "react/jsx-runtime";\n',
        },
    ),
    "jsx_preserve": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","jsx":"preserve",'
                             '"noImplicitAny":false,"outDir":"dist"},"files":["index.tsx"]}',
            "index.tsx": 'const label: string = "goose";\n'
                         'export const identity = <T,>(value: T): T => value;\n'
                         'declare function Panel<T>(props: { title: T }): any;\n'
                         'export const panel = <Panel<string> title={label} />;\n'
                         'export const nestedPanel = <><Panel<Readonly<Readonly<string>>> title={label} /></>;\n'
                         'export const commented = <Panel\n'
                         "  // Don't read '<' or '>' inside a comment.\n"
                         '  title={label}\n'
                         '  // A trailing line comment.\n'
                         '/>;\n'
                         'export const blockComment = <Panel /* before */ title={label} /* after */ />;\n'
                         'export const view = <><span title={label}>Hello {label}</span><br /></>;\n',
        },
    ),
    "jsx_spread_children": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve","noImplicitAny":false,"outDir":"dist"},'
                             '"files":["index.tsx"]}',
            "index.tsx": 'const children = ["one", "two"];\n'
                         'export const valid = <div>{...children}</div>;\n'
                         'export const invalid = <span>{...2}</span>;\n',
        },
    ),
    "ambient_interface_body": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist"},'
                             '"files":["index.ts","assets.d.ts"]}',
            "index.ts": "export const id = 42;\n",
            "assets.d.ts": 'declare module "virtual:themes" {\n'
                           '    export interface Config { themes: readonly ["light", "dark"]; }\n'
                           '}\n',
        },
    ),
    "overlapping_ambient_modules": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["index.ts","assets.d.ts"]}',
            "index.ts": 'import { special } from "lib/special";\n'
                        'export { specific } from "lib/other";\n'
                        'import { broad } from "outer";\n'
                        'import { missing } from "lib/special";\n'
                        'export type Specific = typeof import("lib/other").specific;\n'
                        'export { special, broad, missing };\n',
            "assets.d.ts": 'declare module "*" { export const broad: string; }\n'
                           'declare module "lib/*" { export const specific: string; }\n'
                           'declare module "lib/special" { export const special: string; }\n',
        },
    ),
    "shorthand_ambient_modules": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","outDir":"dist",'
                             '"noUncheckedSideEffectImports":true},'
                             '"files":["index.ts","assets.d.ts"]}',
            "index.ts": 'import "./global.css";\n'
                        'import image, { width } from "assets/logo.png";\n'
                        'import { exact } from "virtual:exact";\n'
                        'export const output = image + width + exact;\n',
            "assets.d.ts": 'declare module "*.css";\n'
                           'declare module "assets/*.png";\n'
                           'declare module "virtual:exact";\n',
        },
    ),
    "relative_extends": (
        ["-p", "app"],
        "dist",
        {
            "base/tsconfig.json": """
{
  "compilerOptions": {"target":"ES2022","rootDir":"..","outDir":"../dist"},
  "files": ["../shared/anchor.ts"],
  "exclude": ["../app/src/**/skip?.ts"]
}
""",
            "app/tsconfig.json": """
{
  // These paths are based at the child config.
  "extends": "../base/tsconfig",
  "include": ["src/**/*.ts",],
}
""",
            "shared/anchor.ts": "export const anchor = 1;\n",
            "app/src/main.ts": "export const mainValue = 2;\n",
            "app/src/sub/deep.ts": "export const deep = 3;\n",
            "app/src/sub/skip1.ts": "This is intentionally outside the project @\n",
        },
    ),
    "multiple_extends": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"target":"ES2022","rootDir":".","outDir":"dist","noEmit":false},"files":["one.ts"]}',
            "left.json": '{"extends":"./base.json","compilerOptions":{"noEmit":true},"files":["two.ts"]}',
            "right.json": '{"extends":"./base.json"}',
            "tsconfig.json": '{"extends":["./left.json","./right.json"],"include":["src/*.ts"]}',
            "one.ts": "export const one = 1;\n",
            "two.ts": "export const two = 2;\n",
            "src/main.ts": "export const value = 3;\n",
            "src/sub/extra.ts": "This does not match the shallow glob @\n",
        },
    ),
    "project_defaults": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","rootDir":".","outDir":"dist"}}',
            "src/main.ts": "export const value = 1;\n",
            "src/shape.d.ts": "export type Shape = number;\n",
            "dist/stale.ts": "Generated input must be ignored @\n",
            "node_modules/local/index.ts": "Dependency directory ignored @\n",
        },
    ),
    "project_check_only": (
        ["--noEmit", "-p", "tsconfig.json", "--incremental", "false", "--composite", "false"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","rootDir":".","outDir":"dist"},"include":["src"]}',
            "src/one.ts": 'export const wrong: number = "x";\n',
            "src/two.ts": "export const good = 1;\n",
        },
    ),
    "project_ts_extensions": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"noEmit":true,"allowImportingTsExtensions":true}}',
            "tsconfig.json": '{"extends":"./base","files":["one.ts"]}',
            "one.ts": 'import { value } from "./two.ts";\nexport const result: number = value;\n',
            "two.ts": "export const value = 1;\n",
        },
    ),
    "project_emits_on_error": (
        ["--project", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","rootDir":".","outDir":"dist"},"files":["one.ts","two.ts"]}',
            "one.ts": 'export const wrong: number = "x";\n',
            "two.ts": "export const good = 1;\n",
        },
    ),
    "project_no_emit_on_error": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","rootDir":".","outDir":"dist","noEmitOnError":true},"files":["one.ts","two.ts"]}',
            "one.ts": 'export const wrong: number = "x";\n',
            "two.ts": "export const good = 1;\n",
        },
    ),
    "project_adjacent_emit": (
        ["-p", "tsconfig.json", "--noEmit", "false"],
        "one.js",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","noEmit":true},"files":["one.ts"]}',
            "one.ts": "export const one = 1;\n",
        },
    ),
    "package_config": (
        ["-p", "apps/mobile"],
        "apps/mobile/dist",
        {
            "apps/mobile/tsconfig.json": '{"extends":["@fixture/settings","expo-like/tsconfig.base.json"]}',
            "apps/mobile/src/main.ts": "export const value = 1;\n",
            "apps/mobile/src/skip.ts": "Invalid excluded TypeScript @\n",
            "node_modules/@fixture/settings/package.json":
                '{"name":"@fixture/settings","version":"1.0.0","tsconfig":"configs/base.json"}',
            "node_modules/@fixture/settings/configs/base.json":
                '{"compilerOptions":{"target":"ES2022","rootDir":"${configDir}","outDir":"${configDir}/dist"}}',
            "node_modules/expo-like/package.json":
                '{"name":"expo-like","version":"1.0.0","exports":{"./*.json":"./*.json"}}',
            "node_modules/expo-like/tsconfig.base.json":
                '{"include":["${configDir}/src"],"exclude":["${configDir}/src/skip.ts"]}',
        },
    ),
    "package_self_references": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"module":"NodeNext","rootDir":".","outDir":"dist","strict":true},'
                '"files":["src/main.ts","src/inner/main.ts"]}',
            "package.json":
                '{"name":"@fixture/self","type":"module","exports":{".":"./src/public.ts",'
                '"./features/*":{"types":"./src/*.ts"}}}',
            "src/main.ts":
                'import { count } from "@fixture/self";\n'
                'import { label } from "@fixture/self/features/labels";\n'
                'import { fallback } from "@fixture/self/hidden";\n'
                'export const result: number = label(count) + fallback;\n',
            "src/public.ts": 'export const count: number = 1;\n',
            "src/labels.ts": 'export function label(input: number): number { return input; }\n',
            "src/inner/package.json": '{"type":"module"}',
            "src/inner/main.ts":
                'import { count } from "@fixture/self";\n'
                'export const result: string = count;\n',
            "node_modules/@fixture/self/package.json":
                '{"name":"@fixture/self","type":"module","exports":{".":"./index.d.ts","./hidden":"./index.d.ts"}}',
            "node_modules/@fixture/self/index.d.ts":
                'export declare const count: string;\n'
                'export declare const fallback: number;\n',
        },
    ),
    "package_self_references_bundler": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler",'
                '"resolvePackageJsonExports":false,"noEmit":true},"files":["main.ts"]}',
            "package.json": '{"name":"fixture","exports":{"./public":"./public.ts"}}',
            "public.ts": 'export const value = 1;\n',
            "main.ts": 'import { value } from "fixture/public";\nexport const result = value;\n',
        },
    ),
    "package_exports": (
        ["-p", "app/tsconfig.json"],
        "dist",
        {
            "package.json": '{"type":"module"}',
            "app/tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"NodeNext","rootDir":".","outDir":"../dist"},"files":["main.ts"]}',
            "app/main.ts":
                'import { add, count } from "@fixture/types";\n'
                'import { label } from "@fixture/types/features/labels";\n'
                'import { scale } from "wrapped";\n'
                "export const result: string = label(add(scale, count));\n",
            "node_modules/@fixture/types/package.json":
                '{"type":"module","exports":{".":{"types":"./index.d.ts","default":"./index.js"},"./features/*":{"types":"./lib/*.d.ts"}}}',
            "node_modules/@fixture/types/index.d.ts":
                "export declare const count: number;\n"
                "export declare function add(x: number, y: number): number;\n",
            "node_modules/@fixture/types/lib/labels.d.ts":
                "export function label(x: number): string;\n",
            "node_modules/wrapped/package.json":
                '{"type":"module","typings":"types/index.d.ts"}',
            "node_modules/wrapped/types/index.d.ts":
                'export { scale } from "./scale.js";\n',
            "node_modules/wrapped/types/scale.d.ts":
                "export declare let scale: number;\n",
        },
    ),
    "package_subpath_manifests": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"module":"ESNext","moduleResolution":"Bundler","strict":true},"files":["main.ts"]}',
            "main.ts":
                'import { swipe } from "fixture/swipe";\n'
                'import { label } from "fixture/file";\n'
                'import { fallback } from "fixture/fallback";\n'
                'import { missing } from "encapsulated/hidden";\n'
                'import { root } from "fixture/root";\n'
                'import { sibling } from "fixture/sibling";\n'
                'swipe(result => { const wrong: number = result; });\n'
                'const title: number = label;\n'
                'const useFallback: number = fallback;\n'
                'const useRoot: number = root;\n'
                'const useSibling: number = sibling;\n',
            "node_modules/fixture/package.json": '{"name":"fixture","types":"./index.d.ts"}',
            "node_modules/fixture/index.d.ts": 'export declare const root: string;\n',
            "node_modules/fixture/swipe/package.json": '{"types":"../lib/swipe/","main":"../lib/legacy.js"}',
            "node_modules/fixture/swipe/index.d.ts": 'export declare function swipe(handler: (result: number) => void): void;\n',
            "node_modules/fixture/lib/swipe/index.d.ts": 'export declare function swipe(handler: (result: string) => void): void;\n',
            "node_modules/fixture/lib/legacy.d.ts": 'export declare function swipe(handler: (result: boolean) => void): void;\n',
            "node_modules/fixture/file.d.ts": 'export declare const label: string;\n',
            "node_modules/fixture/file/package.json": '{"typings":"./nested.d.ts"}',
            "node_modules/fixture/file/nested.d.ts": 'export declare const label: boolean;\n',
            "node_modules/fixture/fallback/package.json": '{"types":"./missing.d.ts"}',
            "node_modules/fixture/fallback/index.d.ts": 'export declare const fallback: boolean;\n',
            "node_modules/fixture/root/package.json": '{"types":"../"}',
            "node_modules/fixture/sibling/package.json": '{"typings":"../../fixture-declarations.d.ts"}',
            "node_modules/fixture-declarations.d.ts": 'export declare const sibling: string;\n',
            "node_modules/encapsulated/package.json": '{"name":"encapsulated","exports":{".":"./index.d.ts"}}',
            "node_modules/encapsulated/index.d.ts": 'export {};\n',
            "node_modules/encapsulated/hidden/package.json": '{"types":"../lib/hidden.d.ts"}',
            "node_modules/encapsulated/lib/hidden.d.ts": 'export declare const missing: number;\n',
        },
    ),
    "package_typescript_extension_substitution": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"module":"Preserve","moduleResolution":"Bundler","strict":true,'
                '"jsx":"preserve","allowImportingTsExtensions":true},"files":["main.ts"]}'
            ),
            "node_modules/factory/package.json": '{"type":"module","exports":{"./makers":"./lib/index.js"}}',
            "node_modules/factory/lib/index.d.ts": (
                'export * as Factory from "./factory.ts";\n'
                'export { esm } from "./esm.mts";\n'
                'export { cjs } from "./cjs.cts";\n'
            ),
            "node_modules/factory/lib/factory.d.ts": (
                'interface Context { count: number }\n'
                'export declare const make: {\n'
                '    <T>(read: (context: Context) => T): T;\n'
                '    <T>(initialValue: T): T;\n'
                '};\n'
            ),
            "node_modules/factory/lib/esm.d.mts": 'export declare const esm: string;\n',
            "node_modules/factory/lib/cjs.d.cts": 'export declare const cjs: boolean;\n',
            "widget.tsx": 'export const widget: number = 1;\n',
            "widget.d.ts": 'export declare const widget: string;\n',
            "present.ts": 'export const present: number = 1;\n',
            "present.d.ts": 'export declare const present: boolean;\n',
            "main.ts": (
                'import { Factory, esm, cjs } from "factory/makers";\n'
                'import { widget } from "./widget.ts";\n'
                'import { present } from "./present.ts";\n'
                'import { present as tsxFallback } from "./present.tsx";\n'
                'Factory.make(({ count }) => { const wrong: string = count; return count; });\n'
                'const notString: number = esm;\n'
                'const notBoolean: number = cjs;\n'
                'const notNumber: string = widget + present + tsxFallback;\n'
            ),
        },
    ),
    "qualified_import_alias_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"module":"ESNext","target":"ES2022","outDir":"dist"},"files":["main.ts"]}',
            "settings.ts": "export const count: number = 1;\nexport type Label = string;\n",
            "main.ts": 'import * as Settings from "./settings";\n'
                       'import Count = Settings.count;\n'
                       'import Label = Settings.Label;\n'
                       'export import Other = Settings.count;\n'
                       'const checked: Label = "x";\n'
                       'console.log(Count);\n',
        },
    ),
    "qualified_import_alias_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["main.ts"]}',
            "settings.d.ts": "export declare const count: number;\n",
            "main.ts": 'import * as Settings from "./settings";\n'
                       'import Missing = Settings.missing;\n'
                       'import UnknownMember = Unknown.name;\n'
                       'import Count = Settings.count;\n'
                       'const wrong: string = Count;\n',
        },
    ),
    "annotated_query_property_switch": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"module":"ESNext","moduleResolution":"bundler",'
                '"target":"ES2022","noEmit":true,"strict":true},"files":["input.ts"]}',
            "shapes.ts": (
                'declare const obj: { readonly Type: { kind: "left" } | { kind: "right" } };\n'
                'export type Shape = typeof obj.Type;\n'
                'function local(kind: Shape["kind"]): boolean {\n'
                '    switch (kind) { case "left": return true; case "right": return false; }\n'
                '}\n'
            ),
            "input.ts": (
                'import type { Shape } from "./shapes";\n'
                'function imported(kind: Shape["kind"]): boolean {\n'
                '    switch (kind) { case "left": return true; case "right": return false; }\n'
                '}\n'
                'function missing(kind: Shape["kind"]): boolean {\n'
                '    switch (kind) { case "left": return true; }\n'
                '}\n'
            ),
        },
    ),
    "keyed_wrapper_class_method_parameters": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true,"strict":true},"files":["input.ts"]}',
            "sink.ts": 'export class Sink { write(this: Sink, input: string, count?: number): void {} }\n',
            "input.ts": (
                'import { Sink } from "./sink";\n'
                'type Fn = (...args: any[]) => any;\n'
                'interface CallLog<F extends Fn> { calls: Parameters<F>[]; }\n'
                'declare function log<T, K extends keyof T>(obj: T, key: K): T[K] extends Fn ? CallLog<T[K]> : never;\n'
                'declare function takesNumber(n: number): void;\n'
                'declare function takesString(s: string): void;\n'
                'const explicit: Sink = new Sink();\n'
                'log(Sink.prototype, "write").calls.map(([x, n]) => { takesString(x); if (n !== undefined) takesNumber(n); });\n'
                'log(Sink.prototype, "write").calls.map(([x]) => takesNumber(x));\n'
                'log(explicit, "write").calls.map(([x]) => takesNumber(x));\n'
                'log(new Sink(), "write").calls.map(([x]) => takesNumber(x));\n'
                'log(explicit, "write").calls.map(([x, n, extra]) => extra);\n'
            ),
        },
    ),
    "keyed_wrapper_inferred_method_parameters": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true,"strict":true},"files":["input.ts"]}',
            "input.ts": (
                'type Fn = (...args: any[]) => any;\n'
                'interface CallLog<F extends Fn> { calls: Parameters<F>[]; }\n'
                'declare function log<T, K extends keyof T>(obj: T, key: K): T[K] extends Fn ? CallLog<T[K]> : never;\n'
                'declare function takesNumber(n: number): void;\n'
                'declare function takesString(s: string): void;\n'
                'const obj = { method(input: string): void {}, arrow: (input: number): void => {} };\n'
                'log(obj, "method").calls.map(([x]) => takesNumber(x));\n'
                'log(obj, "method").calls.map(([x]) => takesString(x));\n'
                'log({ method(input: string): void {} }, "method").calls.map(([x]) => takesNumber(x));\n'
                'log(obj, "arrow").calls.map(([x]) => takesString(x));\n'
            ),
        },
    ),
    "tuple_union_rest_callback_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true,"strict":true},"files":["input.ts"]}',
            "input.ts": (
                'function plain(source: number[]): void {\n'
                '    const [head, ...tail] = source;\n'
                '    tail.map(item => item.toFixed());\n'
                '    tail.map(item => { const bad: string = item; return bad; });\n'
                '    const first = (value) => value;\n'
                '}\n'
                "type Entry = ['many', ...number[]] | ['one', number];\n"
                'function tagged(input: Entry | "none") {\n'
                '    if (!Array.isArray(input)) return;\n'
                '    const [tag, ...values] = input;\n'
                '    switch (tag) {\n'
                "      case 'many':\n"
                '        return values.map(item => { const bad: string = item; return bad; });\n'
                "      case 'one':\n"
                '        return values.every(item => item.toFixed());\n'
                '    }\n'
                '}\n'
                'function heterogeneous(source: [string, number, boolean]): void {\n'
                '    const [head, ...tail] = source;\n'
                '    tail.map(item => { const bad: string = item; return bad; });\n'
                '}\n'
                "type Mixed = ['text', string] | ['numeric', number];\n"
                'function union(source: Mixed) {\n'
                '    const [, ...values] = source;\n'
                '    return values.map(item => { const wrong: boolean = item; return wrong; });\n'
                '}\n'
                "type Same = ['x', ...number[]] | ['y', number, number];\n"
                'function beyond(source: Same) {\n'
                '    const [, , ...values] = source;\n'
                '    return values.map(item => { const wrong: boolean = item; return wrong; });\n'
                '}\n'
                'function trueAny(source: any) {\n'
                '    const [head, ...tuple] = source;\n'
                '    return tuple.map(item => item);\n'
                '}\n'
            ),
        },
    ),
    "optional_binding_pattern_implementation_parameters": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","noEmit":true,"strict":true},"files":["input.ts"]}',
            "input.ts": (
                'function declared([x]?: [number], {y}?: {y: boolean}) {}\n'
                'function nested() { function inner([x]?: [number]) {} }\n'
                'const arrow = ([x]?: [number]) => x;\n'
                'const expression = function ({x}?: {x: number}) {};\n'
                'const object = { method([x]?: [number]) {} };\n'
                'class C { constructor([x]?: [number]) {} method({x}?: {x: number}) {} }\n'
                'function required([x]?: [number], later: string) {}\n'
                'function initialized([x]?: [number] = [1]) {}\n'
                'function untyped([x]?) {}\n'
                'declare function ambient([x]?: [number]): void;\n'
                'function overloaded([x]?: [number]): void;\n'
                'function overloaded([x]: [number] = [1]) {}\n'
                'interface Shape { method([x]?: [number]): void }\n'
                'type Handler = ([x]?: [number]) => void;\n'
                'const valid = ([x]: [number] = [1], y?: number) => x;\n'
            ),
        },
    ),
    "duplicate_active_statement_labels": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2015","noEmit":true,"allowUnusedLabels":false},'
                '"files":["labels.ts"]}',
            "labels.ts": (
                'a: a: while (true) { break a; }\n'
                'b: { b: { break b; } }\n'
                'c: { function f() { c: while (true) { break c; } } break c; }\n'
                'd: { const f = () => { d: while (true) { break d; } }; break d; }\n'
                'e: { class C { static { e: { break e; } } } break e; }\n'
                'f: { break f; } f: { break f; }\n'
                'g: { \\u0067: { break g; } }\n'
                '\\u0068: h: { break h; }\n'
                'k: { k: while (false) {} }\n'
            ),
        },
    ),
    "duplicate_class_index_signatures": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","noEmit":true},"files":["input.ts"]}',
            "input.ts": (
                'class Instance<T> {\n'
                '    readonly [first: number]: T;\n'
                '    [second: number]: T;\n'
                '    [third: number]: T;\n'
                '    static [only: number]: boolean;\n'
                '}\n'
                'class Static {\n'
                '    static [first: symbol]: number;\n'
                '    static [second: symbol]: number;\n'
                '    [only: symbol]: string;\n'
                '}\n'
                'class Unique { [key: number]: string; static [key: number]: number; }\n'
                'class Base { [key: string]: number; }\n'
                'class Derived extends Base { [key: string]: number; }\n'
                'class UnionKeys {\n'
                '    [first: number | symbol]: number;\n'
                '    [second: number | symbol]: number;\n'
                '}\n'
                'const Inline = class { [first: string]: number; [second: string]: number; };\n'
                'const Named = class Inner { [first: number]: string; [second: number]: string; };\n'
                'function local() {\n'
                '    class Nested { [first: symbol]: number; [second: symbol]: number; }\n'
                '    return class { [item: string]: number; static [item: string]: string; };\n'
                '}\n'
            ),
        },
    ),
    "class_index_signature_accessibility": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","noEmit":true},"files":["input.ts"]}',
            "input.ts": (
                'class Hidden<T> { private [key: string]: T; }\n'
                'class Visible { public [key: number]: string; }\n'
                'class Protected { readonly protected [key: string]: number; }\n'
                'class Duplicate { private public [key: number]: string; }\n'
                'const key = Symbol();\n'
                'class Valid {\n'
                '    readonly [key: string]: boolean;\n'
                '    static [key: string]: string;\n'
                '    private [key] = 0;\n'
                '}\n'
            ),
        },
    ),
    "class_index_signatures": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"ESNext",'
                '"outDir":"dist","noPropertyAccessFromIndexSignature":true},"files":["main.ts"]}',
            "store.ts": (
                'export class Data {\n'
                '    [key: string]: string | number;\n'
                '    [key: number]: number;\n'
                '    static [key: string]: boolean;\n'
                '    label = "data";\n'
                '}\n'
                'export class Derived extends Data {}\n'
            ),
            "main.ts": (
                'import { Data, Derived } from "./store";\n'
                'const data = new Data();\n'
                'const text: string = data[0];\n'
                'const whole: boolean = data["custom"];\n'
                'const prop: number = data.custom;\n'
                'const stat: number = Data["custom"];\n'
                'type Entry = Data["custom"];\n'
                'const other: boolean = (new Derived())[0];\n'
            ),
        },
    ),
    "class_interface_merging": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext",'
                             '"outDir":"dist"},"files":["main.ts"]}',
            "shapes.ts": (
                'interface Labeled { label: string }\n'
                'export interface Shape extends Labeled {}\n'
                'export class Shape { own = 0; }\n'
                'export interface Shape { size: number }\n'
                'export class Derived extends Shape {}\n'
                'const local: boolean = new Shape().label;\n'
            ),
            "main.ts": (
                'import { Shape, Derived } from "./shapes";\n'
                'const shape: Shape = new Shape();\n'
                'const label: number = shape.label;\n'
                'const size: string = shape["size"];\n'
                'const child: boolean = new Derived().size;\n'
                'const core: number = shape.own;\n'
                'Shape.label;\n'
            ),
        },
    ),
    "repeated_interface_merging": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","module":"ESNext",'
                             '"outDir":"dist","strict":true},"files":["main.ts"]}',
            "api.ts": (
                'interface Label { label: string }\n'
                'interface Size { size: number }\n'
                'export interface Settings extends Label { active: boolean }\n'
                'export interface Settings extends Size { configure: (value: number) => void }\n'
                'export interface Derived extends Settings { result: string }\n'
                'export function check(settings: Settings) {\n'
                '    const label: number = settings.label;\n'
                '    const size: string = settings.size;\n'
                '    const active: string = settings.active;\n'
                '    settings.absent;\n'
                '}\n'
            ),
            "main.ts": (
                'import type { Derived } from "./api";\n'
                'export function verify(value: Derived) {\n'
                '    const label: number = value.label;\n'
                '    const size: string = value.size;\n'
                '    const active: number = value.active;\n'
                '}\n'
            ),
        },
    ),
    "duplicate_type_alias_skipped_library": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            **DUPLICATE_TYPE_LIBRARY_FIXTURE,
            "tsconfig.json": '{"compilerOptions":{"skipLibCheck":true},"files":["main.ts"]}',
        },
    ),
    "pnpm_peer_from_real_package_path": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            **PNPM_FIXTURE,
            "tsconfig.json": '{"compilerOptions":{"noEmit":true,"skipLibCheck":true},"files":["main.ts"]}',
        },
    ),
    "pnpm_linked_export_subpaths": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            **PNPM_FIXTURE,
            "tsconfig.json": '{"compilerOptions":{"module":"esnext","moduleResolution":"bundler",'
                             '"noEmit":true},"files":["main.ts"]}',
            "main.ts": 'import { label } from "tools/first";\n'
                       'import { label as other } from "tools/second";\n'
                       'import { missing } from "tools/private";\n'
                       'const first: number = label;\nconst second: number = other;\n',
            "node_modules/.pnpm/tools@1/node_modules/tools/package.json":
                '{"exports":{"./first":"./linked/index.js","./second":"./linked/index.js"}}',
            "node_modules/.pnpm/tools@1/node_modules/tools/linked": Path("../../../peer@1/node_modules/test-peer"),
            "node_modules/.pnpm/peer@1/node_modules/test-peer/index.d.ts": 'export * from "contract-type";\n',
            "node_modules/.pnpm/peer@1/node_modules/contract-type/index.d.ts": 'export declare const label: string;\n',
        },
    ),
    "pnpm_preserve_symlinks": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            **PNPM_FIXTURE,
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true,"skipLibCheck":true,"preserveSymlinks":true},"files":["main.ts"]}',
        },
    ),
    "definitely_typed_package": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "package.json": '{"type":"module"}',
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"NodeNext","noEmit":true},"files":["main.ts"]}',
            "main.ts":
                'import { name } from "@example/legacy";\n'
                "export const value: number = name;\n",
            "node_modules/@types/example__legacy/package.json":
                '{"name":"@types/example__legacy","version":"1.0.0","types":"index.d.ts"}',
            "node_modules/@types/example__legacy/index.d.ts":
                "export declare const name: string;\n",
        },
    ),
    "type_reference_export_conditions": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"nodenext","strict":true},"files":["main.mts","legacy.cts"]}',
            "main.mts":
                '/// <reference types="shim/client" />\n'
                'import url from "./picture.glb?url";\nexport const result: number = url;\n',
            "legacy.cts":
                '/// <reference types="shim/client" />\n'
                '/// <reference resolution-mode="import" types="forced/client" />\n'
                'export const wrongLegacy: string = legacyVersion;\nexport const wrongImport: number = forced;\n',
            "node_modules/shim/package.json":
                '{"name":"shim","exports":{"./client":{"require":"./dist/legacy.d.cts","import":"./dist/browser.d.mts"}}}',
            "node_modules/shim/dist/browser.d.mts": '/// <reference types="asset-types/client" />\n',
            "node_modules/shim/dist/legacy.d.cts": 'declare global { const legacyVersion: number; }\nexport {};\n',
            "node_modules/asset-types/package.json":
                '{"name":"asset-types","exports":{"./client":{"types":"./dist/assets.d.ts"}}}',
            "node_modules/asset-types/dist/assets.d.ts":
                'declare module "*?url" { const url: string; export default url; }\n',
            "node_modules/forced/package.json":
                '{"exports":{"./client":{"import":"./imp.d.ts","require":"./req.d.ts"}}}',
            "node_modules/forced/imp.d.ts": 'declare const forced: string;\n',
            "node_modules/forced/req.d.ts": 'declare const forced: number;\n',
        },
    ),
    "triple_slash_type_references": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["main.ts"]}',
            "main.ts":
                '/// <reference types="fixture" />\n'
                '/// <reference types="./declarations" />\n'
                '/// <reference types="./implementation" />\n'
                "/// <reference types = 'missing' />\n"
                '/// <reference types="source-only" />\n'
                '// @ts-expect-error\n'
                '/// <reference types="suppressed" />\n'
                'const bad: string = localVersion;\n'
                'const value: Fixture = { count: 1 };\n'
                '/// <reference types="after-code" />\n',
            "declarations/package.json": '{"types":"./globals.d.ts"}',
            "declarations/globals.d.ts": "declare const localVersion: number;\n",
            "implementation.ts": "const implementation = 1;\n",
            "node_modules/@types/fixture/index.d.ts": "interface Fixture { count: number }\n",
            "node_modules/source-only/index.ts": "export {};\n",
        },
    ),
    "config_types_and_path_references": (
        ["-p", "app/tsconfig.json"],
        "dist",
        {
            "app/tsconfig.json":
                '{"extends":"../settings/base.json","compilerOptions":{"noEmit":true},"files":["main.ts"]}',
            "settings/base.json": '{"compilerOptions":{"types":["env"],"typeRoots":["./declarations"]}}',
            "settings/declarations/env/package.json": '{"types":"src/root.d.ts"}',
            "settings/declarations/env/src/root.d.ts": '/// <reference path="../globals" />\n',
            "settings/declarations/env/globals.d.ts": "declare const toolVersion: number;\n",
            "node_modules/@types/env/index.d.ts": "declare const toolVersion: boolean;\n",
            "node_modules/@types/extra/index.d.ts": "declare const extra: number;\n",
            "app/main.ts": "const version: string = toolVersion;\nextra;\n",
        },
    ),
    "missing_config_types": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"compilerOptions":{"noEmit":true,"types":["zeta","alpha","zeta"],"typeRoots":[]},"files":["main.ts"]}',
            "main.ts": "alsoMissing;\n",
            "node_modules/@types/alpha/index.d.ts": "declare const present: number;\n",
        },
    ),
    "triple_slash_path_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noEmit":true},"files":["src/main.ts"]}',
            "src/main.ts":
                '/// <reference path="../base" />\n'
                '/// <reference path="./missing.ts" />\n'
                '/// <reference path="main.ts" />\n'
                '/// <reference path="plain" />\n'
                '/// <reference path="plain.js" />\n'
                '/// <reference path="plain.txt" />\n'
                "const value: string = count;\n",
            "base.d.ts": "declare const count: number;\n",
        },
    ),
    "skip_library_diagnostics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json":
                '{"extends":"./base.json","files":["environment.d.ts","main.ts"]}',
            "base.json": '{"compilerOptions":{"noEmit":true,"skipLibCheck":true}}',
            "environment.d.ts":
                '/// <reference types="missing-library" />\n'
                "declare const count: number;\n"
                "declare const invalid: UnknownType;\n",
            "main.ts":
                '/// <reference types="missing-source" />\n'
                "const result: string = count;\n",
        },
    ),
    "package_exports_hide_subpaths": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "package.json": '{"type":"module"}',
            "tsconfig.json":
                '{"compilerOptions":{"target":"ES2022","module":"NodeNext","noEmit":true},"files":["main.ts"]}',
            "main.ts": 'import { secret } from "fixture/private";\nexport const value = secret;\n',
            "node_modules/fixture/package.json":
                '{"name":"fixture","type":"module","exports":{".":"./index.d.ts"}}',
            "node_modules/fixture/index.d.ts": "export declare const publicValue: number;\n",
            "node_modules/fixture/private.d.ts": "export declare const secret: number;\n",
        },
    ),
}


def write_inputs(directory, inputs):
    for filename, contents in inputs.items():
        path = directory / filename
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(contents, Path):
            path.symlink_to(contents, target_is_directory=True)
        else:
            path.write_bytes(contents if isinstance(contents, bytes) else contents.encode())


def observe_reference(arguments, directory, artifact):
    return observe([ORACLE, *arguments], directory, artifact)


def normalize_project_diagnostics(result, directory):
    code, stdout, stderr, artifact = result
    prefix = os.fsencode(directory) + b"/"
    return code, stdout.replace(prefix, b"<project>/"), stderr.replace(prefix, b"<project>/"), artifact


def compare_projects(run_candidate, run_reference=observe_reference, cases=None, label="ts-rust"):
    cases = PROJECT_CASES if cases is None else cases
    for name, (arguments, artifact, inputs) in cases.items():
        with TemporaryDirectory() as reference, TemporaryDirectory() as candidate:
            reference = Path(reference)
            candidate = Path(candidate)
            write_inputs(reference, inputs)
            write_inputs(candidate, inputs)
            expected = run_reference(["--pretty", "false", *arguments], reference, artifact)
            actual = run_candidate(["--pretty", "false", *arguments], candidate, artifact)
            if normalize_project_diagnostics(actual, candidate) != normalize_project_diagnostics(expected, reference):
                raise SystemExit(f"{name} (project)\n  {label}: {expected!r}\n  ts-goose: {actual!r}")
    if cases:
        print(f"Matched {label} on {len(cases)} project cases")


def emitted_artifact(path):
    if path.is_dir():
        return {file.relative_to(path).as_posix(): file.read_bytes()
                for file in path.rglob("*") if file.is_file()}
    return path.read_bytes() if path.is_file() else None


def observe(command, directory, artifact):
    result = subprocess.run(command, cwd=directory, capture_output=True)
    output = directory / artifact
    return result.returncode, result.stdout, result.stderr, emitted_artifact(output)


def observe_native(arguments, directory, artifact):
    return observe([CANDIDATE, *arguments], directory, artifact)


@contextmanager
def wtime_worker(host, wasm):
    def field(value):
        data = os.fsencode(value)
        return pack("<I", len(data)) + data

    with subprocess.Popen([host, wasm, "--worker"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as process:
        def read(size):
            data = process.stdout.read(size)
            if len(data) != size:
                raise SystemExit("goose-wtime worker closed its response pipe")
            return data

        def run(arguments, directory, artifact):
            request = field(directory) + pack("<I", len(arguments))
            request += b"".join(field(argument) for argument in arguments)
            try:
                process.stdin.write(request)
                process.stdin.flush()
            except BrokenPipeError as error:
                raise SystemExit("goose-wtime worker closed its request pipe") from error
            code, stdout_size = unpack("<II", read(8))
            stdout = read(stdout_size)
            stderr_size, = unpack("<I", read(4))
            return code, stdout, read(stderr_size), emitted_artifact(directory / artifact)

        yield run
        process.stdin.close()
        if (code := process.wait()) != 0:
            raise SystemExit(f"goose-wtime worker exited with status {code}")


def main(run_candidate, run_reference=observe_reference, cases=None, label="ts-rust"):
    cases = CASES if cases is None else cases
    for name, source in cases.items():
        with TemporaryDirectory() as temporary:
            directory = Path(temporary)
            if name == "nested_entry":
                entry = "app/input.ts"
            else:
                entry = "input.ts"
            entry_file = directory / entry
            entry_file.parent.mkdir(parents=True, exist_ok=True)
            entry_file.write_bytes(source.encode())
            write_inputs(directory, DEPENDENCIES.get(name, {}))
            adjacent_js = Path(entry).with_suffix(".js")
            modes = [
                ("outDir", ["--noEmitOnError", "--outDir", "reference"],
                 ["--outDir", "candidate", entry], "reference", "candidate"),
                ("check", ["--noEmit"], ["--noEmit", entry],
                 adjacent_js, adjacent_js),
            ]
            if name != "nested_entry":
                modes.append(
                    ("emit", ["--noEmitOnError", "--outDir", "reference-single"],
                     [entry, "output.js"], "reference-single/input.js", "output.js"),
                )
            for mode, flags, args, oracle_artifact, candidate_artifact in modes:
                expected = run_reference(
                    ["--pretty", "false", "--target", "es2022", *flags, entry],
                    directory,
                    oracle_artifact,
                )
                actual = run_candidate(args, directory, candidate_artifact)
                if actual != expected:
                    raise SystemExit(
                        f"{name} ({mode})\n  {label}: {expected!r}\n  ts-goose: {actual!r}"
                    )
    if cases:
        print(f"Matched {label} on {len(cases)} cases across single-file emit, output-tree emit, and check-only modes")


def run_cli():
    parser = argparse.ArgumentParser(description=__doc__)
    backend = parser.add_mutually_exclusive_group()
    backend.add_argument("--wtime", nargs=2, type=Path, metavar=("HOST", "WASM"),
                         help="run the candidate WASM module with goose-wtime")
    backend.add_argument("--aot", type=Path, metavar="BINARY",
                         help="run a standalone wtime-aot candidate with each fixture directory granted")
    parser.add_argument("--typescript", type=Path, metavar="TSC",
                        help="compare --typescript mode with a TypeScript 7 compiler")
    parser.add_argument("--no-reference-cache", action="store_true",
                        help="run the reference compiler for every case without updating the cache")
    parser.add_argument("--full-lib-check", action="store_true",
                        help="include declaration-file diagnostics in the reference run")
    parser.add_argument("--case", action="append", default=[], metavar="PATTERN",
                        help="run source and project fixtures matching this name or glob (repeatable)")
    parser.add_argument("--list-cases", action="store_true",
                        help="print fixture names and exit")
    options = parser.parse_args()
    names = CASES.keys() | PROJECT_CASES.keys()
    for pattern in options.case:
        if not any(fnmatchcase(name, pattern) for name in names):
            parser.error(f"no fixtures match {pattern!r}; use --list-cases to see available names")
    selected = {name for name in names
                if not options.case or any(fnmatchcase(name, pattern) for pattern in options.case)}
    if options.list_cases:
        print("\n".join(sorted(selected)))
        return
    sources = {name: case for name, case in CASES.items() if name in selected}
    projects = {name: case for name, case in PROJECT_CASES.items() if name in selected}
    label = "TypeScript" if options.typescript else "ts-rust"
    cache_name = "typescript-reference.sqlite3" if options.typescript else "oracle-reference.sqlite3"
    cache_path = None if options.no_reference_cache else ROOT / "build" / cache_name
    reference_flags = ["--skipLibCheck", "false"] if options.full_lib_check else ["--skipLibCheck"]

    with Oracle(options.typescript.absolute() if options.typescript else ORACLE, cache_path) as oracle:
        def run_reference(arguments, directory, artifact):
            code, stdout, stderr = oracle.observe([*reference_flags, *arguments], directory)
            return code, stdout, stderr, emitted_artifact(directory / artifact)

        def compare(run):
            def candidate(arguments, directory, artifact):
                if options.typescript:
                    arguments = ["--typescript", *arguments]
                return run(arguments, directory, artifact)

            compare_projects(candidate, run_reference, projects, label)
            main(candidate, run_reference, sources, label)

        if options.wtime:
            host, wasm = (path.resolve(strict=True) for path in options.wtime)
            with wtime_worker(host, wasm) as run_candidate:
                compare(run_candidate)
        else:
            run_candidate = observe_native
            if options.aot:
                binary = options.aot.resolve(strict=True)

                def run_candidate(arguments, directory, artifact):
                    return observe([binary, "--allow-files", directory.resolve(), "--", *arguments],
                                   directory, artifact)

            compare(run_candidate)

        if oracle.connection is not None:
            print(f"Reference cache: {oracle.hits} hits, {oracle.misses} misses")


if __name__ == "__main__":
    run_cli()
