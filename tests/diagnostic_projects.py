"""Project fixtures for diagnostic and contextual typing regressions."""


def strict_project(source):
    return (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": source,
        },
    )


def es5_library_project(source):
    return (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015","lib":["es5"]},"files":["main.ts"]}',
            "main.ts": source,
        },
    )


def declaration_check_project(source):
    return (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"declaration":true},"files":["main.ts"]}',
            "main.ts": source,
        },
    )


def override_project(source):
    return (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noImplicitOverride":true},"files":["main.ts"]}',
            "main.ts": source,
        },
    )


def regexp_project(source):
    return (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":true,"target":"es2018","noUncheckedIndexedAccess":true,'
                '"exactOptionalPropertyTypes":true},"files":["main.ts"]}'
            ),
            "main.ts": source,
        },
    )


def es2015_library_project(source, strict=True):
    flag = "true" if strict else "false"
    config = '{"compilerOptions":{"target":"es2015","strict":' + flag + ',"lib":["es2015"]},"files":["main.ts"]}'
    return ["-p", "tsconfig.json", "--noEmit"], "dist", {"tsconfig.json": config, "main.ts": source + "\n"}


def applied_constraint_projects():
    project = es2015_library_project
    for i, fields in enumerate((
        "data:T;", "data:T;next:SELF<SELF<T>>;", "data:T;next:SELF<T>;", "other:T;", "",
        "data:T;next?:SELF<SELF<T>>;", "data:T;private hidden:T;",
    )):
        prefix = "class A<T>{" + fields.replace("SELF", "A") + "} class B<T>{" + fields.replace("SELF", "B") + "}"
        bounds = ["T extends A<number>, U extends A<number>", "T extends U, U extends B<number>"]
        if "?" not in fields and "private" not in fields:
            bounds.append("T extends A<number>, U extends B<number>")
        for j, pair in enumerate(bounds):
            yield f"class_{i}_{j}", project(prefix + " function test<" + pair + ">(x:T,y:U){x=y;y=x;}", False)

    for i, bound in enumerate(("A<number>", "A<string>", "A<boolean>", "A<Date>", "A<any>", "A<A<number>>")):
        yield f"interface_{i}", project(
            "interface A<T>{data:T} function test<T extends " + bound + ", U extends " + bound + ">(x:T,y:U){x=y;y=x;}"
        )
        for j, body in enumerate(("x=x;y=y;", "y=x;", "let z:U=x;", "let z:T=y;")):
            yield f"chain_{i}_{j}", project(
                "interface A<P>{data:P} function test<T extends U,U extends " + bound + ">(x:T,y:U){" + body + "}"
            )
    yield "array", project("interface A<T>{data:T} function test<T extends A<number[]>, U extends A<number[]>>(x:T,y:U){x=y;y=x;}")

    for i, field in enumerate(("self=this", "self:C=this", "self=new C()", "self:C=new C()")):
        for j, write in enumerate(("this.self=this;", "this.self=this.c;", "this.self=this.self;", "this.c=this.self;")):
            yield f"field_{i}_{j}", project("class C{" + field + "; c=new C();test(){" + write + "}}")

    for i, value in enumerate(("this", "this.self", "this.item", "new C()", "null as any", "new D()")):
        method = "test(){this.self=" + value + ";}"
        for j, (base, child) in enumerate(((method, ""), ("", method))):
            yield f"self_{i}_{j}", project(
                "class C{self=this; item=new C();" + base + "}class D extends C{extra=0;" + child + "}", False
            )

    for i, fields in enumerate((
        "d=new D();", "extra=1;d=new D();", "field=this;d=new D();method(){}", "f=0;g=0;h=0;k=0;p=0;d=new D();",
    )):
        yield f"base_{i}", project(
            "class C{c=new C();}class D extends C{" + fields + "test(){this.d=this.c;this.c=this.d;}}", False
        )

    for i, items in enumerate((
        "this", "this,this", "this,this.self", "this,null", "this,undefined", "this,null,undefined",
        "this,this.c", "this.c", "this,this.self,null,undefined",
    )):
        for target in ("this", "C"):
            for strict in (False, True):
                yield f"array_{i}_{target}_{strict}", project(
                    "class C{self=this;c=new C();test(){var b:" + target + "[];var b=[" + items + "];}}", strict
                )


def array_callback_projects():
    project = es2015_library_project
    prefix = "type Acc={ [k:string]:boolean };"
    for i, receiver in enumerate(("Object.keys(arg)", "values")):
        for j, key in enumerate(("keyof S", "string", "number", "never", "any", "unknown", "string|number", "keyof any")):
            yield f"keys{i}_{j}", project(
                "type Base={k:number};" + prefix + "function test<S>(arg:object,values:string[]){return " +
                receiver + ".reduce<Acc>((obj:Acc,key:" + key + ")=>{return obj;},{});}"
            )

    for i, key in enumerate(("keyof S", "string")):
        calls = [
            "reduce<Acc>((o:Acc,k:TYPE)=>o,{})",
            "reduceRight<Acc>((o:Acc,k:TYPE)=>o,{})",
            "reduce<Acc>((o,k:TYPE)=>o,{})",
        ]
        if key == "string":
            calls.extend(["reduce((o:Acc,k:TYPE)=>o,{} as Acc)", "map((k:TYPE)=>k)"])
        for j, call in enumerate(calls):
            yield f"call{i}_{j}", project(
                prefix + "function read<S>(a:object){return Object.keys(a)." + call.replace("TYPE", key) + ";}"
            )

    for i, bound in enumerate(("{[k:string]:number}", "Record<string,number>", "never")):
        yield f"bound{i}", project(
            prefix + "function read<S extends " + bound +
            ">(a:object){return Object.keys(a).reduce<Acc>((o:Acc,k:keyof S)=>o,{});}"
        )

    for i, fields in enumerate(("b:number", "a:number", "a:number;b:number", "a?:number", "a:number;b?:string", "b:number;c:string")):
        for j, operation in enumerate((
            "x.sort(less);", "let z=x.sort(compare);y=z;", "let z=x.sort(compare);y[0]=z[0];", "y=x;y[0]=x[0];",
        )):
            yield f"sort{i}_{j}", project(
                "interface X {a:number} interface Y{" + fields +
                "}function less(left:Y,right:Y){return 0;}function compare(a:X,b:X){return 0;}"
                "function test(){let x:X[]=[], y:Y[]=[];" + operation + "}"
            )

    for i, key in enumerate(('"length"', '"0"', "n", "0")):
        yield f"access{i}", project(
            'interface X{a:number}interface Y{b:number}function test(x:X[],y:Y[],n:number,key:"length"){y[' +
            key + "]=x[" + key + "];}"
        )

    for i, fields in enumerate(("a:number;b:number", "b:number", "a:number")):
        yield f"loose{i}", project(
            "interface X{a:number}interface Y{" + fields +
            "}function less(left:Y,right:Y){return 0;}function test(x:X[]){x.sort(less);}", False
        )


def enum_and_index_projects():
    def project(source, options='"strict":true'):
        config = '{"compilerOptions":{"target":"es2015",' + options + '},"files":["main.ts"]}'
        return ["-p", "tsconfig.json", "--noEmit"], "dist", {"tsconfig.json": config, "main.ts": source + "\n"}

    prefix = "enum E {A} enum F{B} var v=E.A; "
    for i, target in enumerate((
        "string", "number", "boolean", "Date", "void", "Object", "{}", "Function", "String", "Number",
        "number[]", "{ x:number }", "()=>void", "any", "unknown", "string|number", "E", "F",
    )):
        statement = f"var x:{target}=v;"
        yield f"direct_{i}", project(prefix + statement)
        yield f"namespace_{i}", project(prefix + "namespace N{ " + statement + " }")

    library = '"strict":true,"lib":["es2015"]'
    for i, bound in enumerate((
        "", "E", "F", "Date", "Number", "number", "any", "unknown", "string", "object", "{}", "boolean", "U",
    )):
        constraint = " extends " + bound if bound else ""
        start = prefix + "function test<U,T" + constraint + ">(p:T){"
        for kind, body in (("parameter", "p=v;"), ("variable", "var x:T=v;"), ("local", "let x:T=v;")):
            yield f"{kind}_{i}", project(start + body + "}")
        yield f"combined_{i}", project(start + "p=v; var x:T=v; let y:T=v;}", library)

    for i, declaration in enumerate((
        "enum E {A} var v=E.A", "enum E {A,B} var v=E.A", "enum E {A,B} const v=E.A",
        "enum E {A,B} declare const v:E", "enum E {A,B} declare const v:E.A",
        'enum E {A="v"} var v=E.A', 'enum E {A="v",B="p"} var v=E.A',
        "enum E {A,B} var v=E.A;v=E.B", "enum E {A} var v=E.A;v=123",
    )):
        assignments = declaration + (
            ";namespace Outer{var p:string=v; var b:boolean=v;var c:Date=v;var d:Function=v;"
            "var a:number[]=v;var h:String=v;var z:number=v;}"
        )
        yield f"captured_{i}", project(assignments)
        yield f"captured_lib_{i}", project(assignments, library)
        yield f"captured_generic_{i}", project(declaration + (
            ";function f<T,U extends T,V extends Date,A extends Number,B extends E>(x:T,y:U,z:V)"
            "{x=v;y=v;z=v;var a:A=v;var b:B=v;}"
        ), library)

    declarations = (
        "class A<X>{p:X} interface I<X>{p:X} type M<X>=X;enum E{A,B} function f(){}namespace f {export var a=1}"
        "class c {p:string}namespace c{export var a=2}declare const v:number,z:string;function g(){}"
    )
    for kind, target in (("union", "string|number"), ("number", "number"), ("enum", "E|number")):
        for i, member in enumerate((
            "A<number>", "Array<string>", "Array<T>", "Set<number>", "<T>(x:T)=>T", "<V>(x:V)=>string",
            "typeof f", "typeof c", "typeof unknownName", "T", "Object", "{}", "unknown", "any", "never",
            "object", "I<T>", "M<number>", "typeof v", "typeof z", "typeof E",
        )):
            bag = " interface Bag<T>{[k:string]:" + target + ";val:" + member + ";}"
            yield f"property_{kind}_{i}", project(declarations + bag, '"strict":false')
    for i, bound in enumerate(("", "number", "string", "never", "number|string", "E")):
        constraint = " extends " + bound if bound else ""
        bag = "enum E {A} interface Obj<T" + constraint + ">{[x:string]:number|string;item:T;}"
        yield f"bound_{i}", project(bag, '"strict":false')


DIAGNOSTIC_PROJECTS = {
    "erasable_syntax_only": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"strict":true,"erasableSyntaxOnly":true}}',
            "tsconfig.json": '{"extends":"./base.json","files":["main.ts"]}',
            "main.ts": """\
declare enum Ambient { A }
enum Order { First = Second, Second = 2 }
function local() { const enum State { Ready } return State.Ready; }
namespace Types { export interface Data { id: string } }
namespace Values { export const id = 1; }
import id = Values.id;
class Box { constructor(public key: string, private readonly data: number) {} }
const invalid = <number>1, literal = <const>2;
const allowed = 1 as number;
type Invalid = { m(readonly x: number): void };
const invalidArrow = (public n: number) => n;
""",
        },
    ),
    "namespace_enum_imports": strict_project(
        """\
namespace Status {
    export enum State { Ready }
    import Local = State.Ready;
    namespace Nested { import Parent = State; }
    import Missing = State.Unknown;
}
import Ready = Status.State.Ready;
import Invalid = Status.State.Ready.Missing;
"""
    ),
    "inherited_callback_parameters": strict_project(
        """\
declare class Parent<T = number> {
    walk(callback: (value: T) => void): void;
}
declare class Intermediate<V> extends Parent<V> {}
declare class Child extends Intermediate<string> {}
declare class Defaulted extends Parent {}
const child = new Child();
child.walk(text => text.toUpperCase());
child.walk(text => text.toFixed());
function create() {
    const root = new Defaulted();
    return { run() { root.walk(value => value.toUpperCase()); } };
}
"""
    ),
    "nullable_promise_callbacks": strict_project(
        """\
function load(value: Promise<number> | null) {
    value?.then(n => n.toUpperCase());
    value!.then(n => n.toFixed());
    value.then(n => n.toUpperCase());
    (value ?? Promise.resolve(0)).then(n => n.toFixed());
}
function either(value: Promise<number> | Promise<string>) {
    value.then(result => result.toFixed());
}
"""
    ),
    "captured_method_flow": strict_project(
        """\
function create() {
    let values: string[] | null = null;
    let scores: Map<string, number> | null = null;
    let current: string | null = null;
    let finalValue: string | null = null;
    finalValue = "ready";
    return {
        update() { values = []; current = "ready"; scores = new Map(); },
        read() {
            if (values !== null) { for (const value of values) {} }
            if (scores !== null) { for (const item of scores) {} }
            for (const item of scores) {}
            const copy = [...scores];
            const invalid: string = current;
            const valid: string = finalValue;
        }
    };
}
"""
    ),
    "object_method_bodies": strict_project(
        """\
const implementations = {
    read() { return missing; },
    get text() { return unknownText; },
    async load() { return missingValue; },
    set count(value: number) { let text: string = value; },
    invalid() { const n: number = "wrong"; },
    echo(value) { return value; },
};
const contextual: { read(n: number): number } = { read(n) { return n; } };
"""
    ),
    "const_object_writes": strict_project(
        """\
let config = {
    x: 1,
    change() { this.x = 2; },
    inner: { x: 1, change() { this.x++; } }
} as const;
config["x"] = 1;
config.inner.x = 2;
const unfrozen = { x: 1, change() { this.x = 2; } };
unfrozen.x = 2;
let annotated: { x: number } = { x: 1 } as const;
annotated.x = 2;
const copy = { ...unfrozen } as const;
const alias = copy;
alias.x = 2;
const holder = { unfrozen } as const;
holder.unfrozen.x = 2;
"""
    ),
    "forwarded_type_parameter_members": strict_project(
        """\
declare function identity<T>(arg: T): T;
function outer<U>(value: U) {
    var local = identity(value);
    local.missing;
    identity(identity(value)).unknown;
    const alias = identity;
    alias(value).bad;
    identity<any>(value).ok;
}
function bounded<U extends { ok: number }>(value: U) {
    const alias = identity(value);
    alias.ok;
    alias.invalid;
}
identity(1).length;
identity<number>(1).length;
identity({ x: 1 }).missing;
const text = identity("hello");
text.absent;
"""
    ),
    "generic_array_inputs": strict_project(
        """\
declare function select<T, U>(callback: (item: T) => U, items: T[]): U[];
declare function visit<T>(items: T[], callback: (item: T) => void): void;
declare function first<T>(items: T[]): T;
select(item => item.length, [1]);
select(item => item.length, ["text"]);
select((item: string) => item.length, [1, "text"]);
select((item: string) => item.length, ["text"]);
const numbers = [1];
select((item: string) => item.length, numbers);
visit([true], (item: number) => item.toFixed());
visit([true], item => item.unknown);
visit([], item => item.unknown);
first([]).missing;
first([1, "x"]).unknown;
first([undefined]).missing;
first([{ x: 1 }]).missing;
const empty = first([]);
empty.missing;
first([1]).toFixed();
first(["text"]).missing;
"""
    ),
    "inferred_object_receivers": strict_project(
        """\
const data = { value: 1, read() { return this.unknown; } };
const getter = { get item() { const self = this; return self.collection.item; } };
const annotated = { read(): string { return this.absent; } };
const circular = { repeat() { return this.repeat(); } };
const valid = { value: 1, read() { return this.value; } };
const write = { value: 1, update() { this.value = 'bad'; } };
const indexed = { read() { return this['absent']; } };
const typo = { field: 1, read(x: number) { return this.fiel; } };
const conditional = { read() { if (true) return this.bad; return 0; } };
const computed = { read() { return { [this.key]: "value" }; } };
const choice = { read() { return this.flag ? 1 : 0; } };
const indirect = { run() { return this.run.call(this); } };
const pair = { a() { return this.b(); }, b() { return this.a(); } };
const mixed = { a() { return this.missing; }, f: (s: string) => 1 };
const nonCircular = { a() { return this.b(); }, b() { return 1; } };
"""
    ),
    "binding_parameter_missing_close": strict_project(
        """\
function identity<T>(arg: T: T {
    return arg;
}
"""
    ),
    "invalid_binding_keys": strict_project(
        """\
var { h? } = { h?: 1 };
var { 1 } = { 1 };
var { "name" } = { "name": 1 };
var { [key] } = obj;
var { 1: one } = { 1: 1 };
"""
    ),
    "optional_signature_markers": strict_project(
        """\
interface I {
    (): any;
    ()?: any;
    ?(): any;
    new ()?: any;
    new ?(): any;
    [idx: number]?: any;
    ?[idx: number]: any;
    valid?(): string;
}
"""
    ),
    "invalid_qualified_declaration_names": strict_project(
        """\
interface A.B {}
class C.D {}
interface F.G.H {}
"""
    ),
    "arrow_line_breaks": strict_project(
        """\
const a = ()
    => 0;
const b = (x: number): number /*
    */ => x + missing;
const c = x
    => x;
const d = async (x: string)
    => x;
const e = () =>
    1;
"""
    ),
    "arrow_missing_delimiters": strict_project(
        """\
const a = (x: number) {};
const b = (...args: string[]) : void {};
const c = () : void {};
const d = async (x: number) {};
const e = x: string => x;
const g = (x: number): void;
const h = () => var y = 1; };
const empty = ();
const missing = () => ;
foo((1) => { return 0; });
(x?) => { return x; } ? y => y : z => z;
(a/8
 ){}
"""
    ),
    "call_in_field_type": strict_project(
        """\
class Derived extends Base {
    a: super();
    static b: factory.make();
    c: Factory<string>(name);
    valid: () => void;
}
"""
    ),
    "instantiation_instanceof_operands": strict_project(
        """\
declare class Box<T> { value: T }
declare const maybeBox: unknown;
maybeBox instanceof Box;
Box<number> instanceof Object;
maybeBox instanceof Box<number> && true;
maybeBox instanceof ((Box<number>));
"""
    ),
    "missing_prefixed_type_arguments": strict_project(
        """\
declare class Box<T> { value: T }
const invalid = Box<?>;
type Alias = Box<?>;
type Query = typeof Box<?>;
"""
    ),
    "invalid_type_query_targets": strict_project(
        """\
var literal: typeof 1;
var empty: typeof {};
var tuple: typeof [];
var pattern: typeof /abc/;
var call: typeof factory();
var signature: typeof (): void;
var invalid: typeof function named() {};
var valid: typeof Math.round;
"""
    ),
    "signature_separator_recovery": strict_project(
        """\
type Fn = (n: number): number;
type Call = { (value: string) => number };
interface Container { get()?: string; }
class Example { get()?: string; }
const invalid = { value()?: 1 };
const arrow = { read(n: number) => string { return String(n); } };
"""
    ),
    "unfinished_signature_recovery": strict_project(
        """\
type Interrupted = { a: number; <- };
type Method = { f: () => { return 1; } };
"""
    ),
    "const_assertion_operands": strict_project(
        """\
enum Color { Red }
const value = 1, props = { x: 1 };
const member = Color.Red as const, indexed = Color["Red"] as const;
const literal = (-1) as const, signed = +1 as const;
const text = `value ${value}` as const;
const bad = props.x as const, variable = <const>value;
const conditional = (true ? "a" : "b") as const;
const call = String(1) as const;
const unknownName = missing.prop as const;
"""
    ),
    "lowered_parameter_initializers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
declare const source: any, other: string;
class Base {}
function simple(x = other) { var other; }
function earlier(x: any, b = x?.p) { var x; }
function local(x = source?.value) { let source; }
function getSource(): any {}
function hidden({ b = getSource(), ...rest } = getSource()) { var getSource; }
function chain(x = source?.value, y = other) { var source, other; }
function nested(x = () => source?.value, y = other) { var source, other; }
function rest({a = source, ...rest} = source) { var source; }
((value = source ?? 0) => { var source; })();
((value = class extends Base { static field = 1 }) => { var Base; })();
""",
        },
    ),
    "immediately_invoked_loose_nulls": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
((x?) => x + 1)();
((x) => x + 1)(null);
(({x}) => x)();
(([x]) => x)(undefined);
((x) => x.toUpperCase())(1);
""",
        },
    ),
    "immediately_invoked_argument_types": strict_project(
        """\
((x, y) => 0)(1);
((x: number, y) => 0)();
((x) => x.toUpperCase())(1);
((x) => { const n: number = x; })("text");
((x) => x.toFixed())();
(({}) => 1)();
(([x]) => x)();
(({x}) => x)({ x: 1, y: 2 });
"""
    ),
    "iteration_scope_and_patterns": strict_project(
        """\
class Item {}
class Items {
    next() { return { done: false, value: new Item() }; }
    [Symbol.iterator]() { return this; }
}
early;
for (var early of new Items()) {}
for (const first, { [missing]: value } of [1]) {}
for (const first, { length } in {}) {}
for (var left of []) { var repeated = left; }
for (var right of []) { var repeated = [left, right]; }
"""
    ),
    "iterated_primitive_unions": strict_project(
        """\
declare const source: string | number[];
declare const mixed: string | number[] | symbol[];
let text: string, key: symbol;
for (text of source) {}
for (key of mixed) {}
for (const {x: a = 1} of [1, 2]) {}
for (const {length} of [1, "two"]) {}
for (const {length} of ["one", "two"]) {}
for (let item of []) { item.toString(); item++; item = 1; }
"""
    ),
    "generator_next_input_consumers": strict_project(
        """\
declare const source: Generator<number, void, string>;
declare const accepted: Generator<number, void, string | undefined>;
let value: number;
[...source];
const [head, ...tail] = source;
[value] = source;
for (value of source) {}
for (value of accepted) {}
[...accepted];
"""
    ),
    "generator_next_input_delegation": strict_project(
        """\
declare const syncValues: Generator<number, void, string>;
declare const asyncValues: AsyncGenerator<number, void, string>;
declare const compatible: AsyncGenerator<number, void, boolean>;
function* read(): Generator<number, void, boolean> {
    yield* syncValues;
}
async function* readAsync(): AsyncGenerator<number, void, boolean> {
    for await (const item of asyncValues) {}
    yield* syncValues;
    yield* asyncValues;
    yield* compatible;
}
"""
    ),
    "generator_next_input_union": strict_project(
        """\
declare const values: IterableIterator<number, void, string | undefined>;
function* read(): Generator<number, void, boolean | undefined> {
    yield* values;
}
function* valid(): Generator<number, void, string> {
    yield* values;
}
"""
    ),
    "async_iterator_method_required_parameter": strict_project(
        """\
const items = { async *[Symbol.asyncIterator](seed: number) { yield seed; } };
async function* read() {
    for await (const item of items) {}
    yield* items;
}
"""
    ),
    "async_iterator_method_fallback": strict_project(
        """\
const optional = { async *[Symbol.asyncIterator](limit?: number) { yield 1; } };
const normal = { *[Symbol.iterator]() { yield "ok"; } };
const required = { *[Symbol.iterator](seed: string) { yield seed; } };
async function* read() {
    for await (const value of optional) {}
    yield* optional;
    yield* normal;
    yield* required;
}
"""
    ),
    "iterator_function_signatures": strict_project(
        """\
const items = { *[Symbol.iterator](seed: number) { yield seed; } };
const normal = { *[Symbol.iterator]() { yield 1; } };
declare function consume(...args: any): void;
function* values() { yield "abc"; }
function* loop() { yield* loop; }
function* check() {
    for (const value of items) {}
    for (const value of normal) {}
    yield* items;
    yield* values;
    yield* values();
    [...items];
    consume(...items);
}
"""
    ),
    "iterator_protocol_annotations": strict_project(
        """\
declare const optional: { [Symbol.iterator]?(): Iterator<string> };
declare const required: { [Symbol.iterator](seed: number): Iterator<number> };
declare const valid: { [Symbol.iterator](seed?: number): Iterator<number> };
declare const asyncItems: AsyncIterable<number>;
for (const value of optional) {}
for (const value of required) {}
for (const value of valid) {}
const [head] = optional;
function read([item]: Iterator<number>) {}
async function consume() {
    for (const value of asyncItems) {}
    for await (const value of asyncItems) {}
}
"""
    ),
    "array_binding_sources": strict_project(
        """\
function invalid([item]: number, []: void, [head]: { value: string }) {}
declare function ambient([raw]: unknown, [id]: number | null): void;
type Handler = ([value]: boolean, { other }: undefined) => void;
for (const [missing] of [{ value: 1 }]) {}
for (const { missing } of [{ value: 1 }]) {}
for (const { field } of [undefined]) {}
for (const { fallback = 1 } of [{}]) {}
let optional: number;
for ({ optional = 0 } of [{}]) {}
const empty = {};
for (const { absent = 1 } of [empty]) {}
const arrow = ([bad]: string | null) => bad;
const []: {} = {};
const {}: undefined = 1;
(([]) => 0)({});
(({}) => 0)(undefined);
for (const [,] of []) {}
for (const [] of []) {}
"""
    ),
    "computed_binding_index_signatures": strict_project(
        """\
let key = "name";
const getKey = () => "name";
const { [key]: first } = { name: 1 };
const [{ [getKey()]: second }] = [{ name: 2 }];
const { [key]: fallback = 1 } = {};
function read({ [key]: value }: { name: number }) {}
function accepted({ [key]: value }: { [k: string]: number }) {}
function numeric({ [key]: value }: { [k: number]: number }) {}
const { a, b, missing } = { ...{ ...{ a: 1 }, b: 2 } };
const { [key]: computed } = { ...{ a: "yes" } };
let assigned = 0;
({ [key]: assigned } = { name: 3 });
"""
    ),
    "empty_object_binding_assignment": strict_project("""\
({} = null);
({} = undefined);
({} = {});
const {} = { x: 1 };
({} = ({ x: 1, y: 2 }));
"""),
    "empty_object_binding_conditional": strict_project("""\
declare const flag: boolean;
let {} = flag ? {} : null;
({} = flag ? undefined : {});
function test() {
    const {} = flag ? null : undefined;
    ({} = flag ? {} : null);
}
"""),
    "empty_object_binding_unknown": strict_project("""\
declare const flag: boolean;
function test(value: unknown, unchecked: any) {
    ({} = value);
    let {} = flag ? value : null;
    ({} = flag ? unchecked : undefined);
}
"""),
    "empty_object_binding_flow": strict_project("""\
function test(input: {} | null, unchecked: any | null) {
    let value: {} | undefined = {};
    ({} = value);
    ({} = input);
    if (input !== null) ({} = input);
    ({} = input ? unchecked : null);
}
"""),
    "empty_binding_checks": strict_project(
        """\
declare const v: void;
declare const input: unknown;
const {} = v;
const [] = v;
const { value } = v;
const {} = input;
function consume({}: string | undefined, {}: unknown, {}: void) {}
"""
    ),
    "destructured_literal_union": strict_project(
        """\
declare const source: { key: string, value?: number, ready: string | number };
const { key = 1, value = "empty", ready = false } = source;
let { key: mutable = 1 } = source;
const badKey: number = key;
const badMutable: number = mutable;
const invalid: number = ready;
declare function consume(value: number): void;
consume(value);
enum Test { Invalid = value }
"""
    ),
    "destructured_annotation_defaults": strict_project(
        """\
declare const source: { nested: { code: number }, optional?: string, loose: any, raw: unknown };
const { nested: { code: renamed }, optional, loose = 1, raw = 1 } = source;
const bad: string = renamed;
const required: string = optional;
const fine: string = loose;
const narrow: string = raw;
declare const maybe: { id: string } | undefined;
const { id } = maybe;
const recovery: number = id;
"""
    ),
    "enum_computed_bindings": strict_project(
        """\
declare const source: { value?: string | number, pair: [number, string] };
const { value = "default", pair: [key] } = source;
const badKey: string = key;
const badValue: number = value;
const data = { code: 1 };
declare const input: unknown;
enum Result { Value = value, Data = data, Raw = input, Empty = {} }
{ let Infinity = {}; enum Shadowed { Limit = Infinity } }
"""
    ),
    "enum_constant_bindings": strict_project(
        """\
const startValue = 15 % 4;
const alias = startValue;
const typed: number = 1;
const text = "prefix";
const enum Scores { First = alias, Next, Bad = typed, Label = `${text}-${1 + 2}` }
enum Private { #hidden = 1, #hidden = 3 }
const Shadow = 1;
enum Forward { First = Shadow, Shadow = 3 }
"""
    ),
    "enum_constant_conditions": strict_project(
        """\
enum State { Off, On, Label = "on", Empty = "" }
if (State.Off) {}
if (State.Label) {}
const branch = State.Empty ? 1 : 0;
const guarded = State.On && branch;
const bracket = State["\\u004Fn"];
if (State["Off"]) {}
const alias = State;
if (alias.Off) {}
while (State.Off) {}
const enum Scores { Invalid = NaN, Next, Max = Infinity, Min = -Infinity }
{ let Infinity = 2; const enum Local { Value = Infinity } }
declare enum Ambient { Value = missing() }
"""
    ),
    "enum_initializer_references": strict_project(
        """\
enum Codes {
    First = Next,
    Other = Codes["Last"],
    Next = 3,
}
enum Codes { Last = 4 }
const enum Flags { First = Flags.Next, Next = 2, Bad = Flags.Missing }
enum Circular { Item = Item }
enum Broken { A = 1, B = A.missing, C = Broken["Unknown"] }
enum Incomplete { A = 1, C = Incomplete["Unknown"] }
declare enum AmbientCodes { C = AmbientCodes["Unknown"] }
const enum Numeric { A }
const byName = Numeric["2.5"], invalid = Numeric[0];
const enum Combined { A = B + missing, B = 2 }
namespace Flags { export const value = 1 }
"""
    ),
    "enum_member_type_queries": strict_project(
        """\
enum Color { Green }
const enum Flags { Active }
let allowed: typeof Flags;
let wrong: typeof Flags.Active;
let missing: typeof Color.Gren;
let valid: typeof Color.Green;
function read(Flags: { Active: boolean }) { let x: typeof Flags.Active; }
"""
    ),
    "local_enum_before_declaration": strict_project(
        """\
function early() {
    const deferred = () => Code.OK;
    const value = Code["OK"];
    const constant = Flags.Active;
    enum Code { OK }
    const enum Flags { Active }
    return [deferred(), value, constant];
}
"""
    ),
    "isolated_enum_before_declaration": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"isolatedModules":true},"files":["main.ts"]}',
            "main.ts": """\
const config = { enabled: Flags.Enabled };
const enum Flags { Enabled = 1 }
declare const enum ExternalStatus { Ready = 2 }
enum Result { Value = ExternalStatus.Ready + 1 }
const invalid = ExternalStatus.Ready;
let allowed: ExternalStatus.Ready;
function early() {
    return Local.Enabled;
    const enum Local { Enabled }
}
""",
        },
    ),
    "verbatim_const_enum_option_conflict": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"verbatimModuleSyntax":true,"preserveConstEnums":false},"files":["main.ts"]}',
            "main.ts": "const enum Token { Item }\n",
        },
    ),
    "nested_ambient_namespace_merges": strict_project(
        """\
declare namespace Lib { namespace Net { interface Request {} } }
declare namespace Lib { namespace Net { interface Response {} } }
declare namespace Lib.Net { function send(req: Request): Response; }
let request: Lib.Net.Request = {};
let response: Lib.Net.Response = Lib.Net.send(request);
let missing: Lib.Net.Responce;
"""
    ),
    "namespace_export_spelling_suggestions": strict_project(
        """\
namespace Library { export interface Options {} }
namespace Library {
    export function test() {}
    function tests() {}
}
Library.tests();
Library["Test"]();
Library.options;
let opts: Library.Option;
let fn: Library.Test;
import Alias = Library;
let byAlias: Alias.Optons;
"""
    ),
    "invalid_namespace_imports_and_dependencies": strict_project(
        """\
declare module "ambient" {
    import used = require("./used");
    import Hidden = require("./unused");
    export interface Container<Hidden> { item: Hidden }
    export interface Data { entry: used.Entry; }
    export * from "./other";
}
namespace Scope {
    import { A } from "unused";
    import { B } from "missing";
    export type T = B;
    export type U = B;
    export interface Data { A: string; }
}
"""
    ),
    "ambient_module_paths_and_namespace_exports": strict_project(
        """\
declare module "./relative" {}
declare module "..\\\\windows" {}
declare module "b:/root" {}
declare module "b:bare" {}
declare module "pkg" { export const a: number }
namespace Local { const a = 0; export { a }; }
declare namespace Ambient { const a: number; export { a }; }
declare namespace Invalid { export { a } from "pkg"; }
"""
    ),
    "namespace_values_in_type_positions": strict_project(
        """\
namespace N {
    export function make<T>(x: T) { return x; }
    export namespace make { export const id = 1 }
    export namespace nested { export let n: number; }
}
let fn: N.make;
let count: N.nested.n;
let ns: N.nested;
let valid: typeof N.make;
"""
    ),
    "namespace_runtime_receivers": strict_project(
        """\
namespace Types { export interface Factory { (): void } }
Types.Factory();
Types["Factory"];
namespace Root {
    export namespace Empty {}
    export namespace Ready { export const value = 1 }
}
Root.Empty.value;
Root.Ready();
new Root.Ready();
Root.Ready.value;
namespace Merged { export interface Item {} }
namespace Merged { export const value = 1 }
Merged.value;
"""
    ),
    "qualified_generic_reference_arity": strict_project(
        """\
namespace Models {
    export class Box<T> { value!: T }
    export interface Pair<T = number, U = T> { left: T; right: U }
}
class Derived extends Models.Box {}
class Valid extends Models.Box<string> {}
interface TooMany extends Models.Pair<number, string, number> {}
function read<T extends Models.Box>() {
    let x: Models.Box;
    return x;
}
const broken = null as Models.Box;
const pair = null as Models.Pair<string>;
"""
    ),
    "nested_index_value_constraints": strict_project(
        """\
interface Numbers { [key: number]: number }
interface Strings { [key: number]: string }
interface Items { [key: number]: { id: string } }
interface Valid { [key: number]: Numbers; [key: string]: Numbers }
interface WrongValue { [key: number]: Numbers; [key: string]: Strings }
interface WrongShape { [key: number]: Strings; [key: string]: Items }
interface ByName { [key: string]: string }
interface Dictionaries { [key: number]: ByName }
interface MissingID { [key: number]: Dictionaries; [key: string]: Items }
interface Recursive { [key: number]: Recursive; [key: string]: Recursive }
"""
    ),
    "merged_and_inherited_index_constraints": strict_project(
        """\
interface A { id: number }
interface B extends A { extra: boolean }
interface Valid { [key: string]: A }
interface Valid { [key: number]: B }
interface Invalid { [key: number]: A }
interface Invalid { [key: string]: B }
interface ByNumber { [key: number]: A }
interface ByName { [key: string]: B }
interface Derived extends ByNumber, ByName {}
interface Corrected extends ByNumber, ByName { [key: number]: B }
interface Mixed { [key: number]: string; label: number }
interface Mixed { [key: string]: { length: number }; 1: { length: number } }
interface Shared { item: string }
interface Plain extends Shared { extra: boolean }
interface Indexed extends Shared { [key: string]: number }
interface Joined extends Plain, Indexed {}
type BadKey = "a" | "b";
interface BadKeys { [k: BadKey]: number }
interface InvalidObjectKey { [k: Date]: number }
interface InvalidUnresolvedKey { [k: Missing]: number }
class Base { id = 1 }
class Child extends Base { label = "" }
class Table { [key: string]: Child }
class Subtable extends Table { [key: number]: Base }
"""
    ),
    "generic_object_and_positional_arguments": strict_project(
        """\
function select<T>(o: { x: T, y: T }, fallback: T) { return fallback; }
select({ x: 1, y: 2 }, 3);
select({ x: 1, y: "bad" }, 3);
select({ x: 1, y: 2 }, "bad");
select({ x: true, y: 1 }, null);
select({ x: undefined, y: false }, 1);
select<number>({ x: 1, y: null }, 2);
select<string>({ x: 1, y: 2 }, 3);
select<string>({ x: "", y: "ok" }, "fallback");
"""
    ),
    "generic_standard_library_arguments": strict_project(
        """\
declare function accept<T>(value: T): void;
declare function date<T extends Date>(value: T): void;
date(new Date());
date(1);
accept<Date>(null);
accept<Date>({});
accept<RegExp>(new Date());
accept<Error>({});
accept<Number>(1);
accept<Number>("bad");
"""
    ),
    "shared_inference_across_object_properties": strict_project(
        """\
class Base { id = 0 }
class Left extends Base { left = 1 }
class Right extends Base { right = 2 }
declare function choose<T extends Base>(o: { a: T, b: T, c: T }): T;
choose({ a: new Left(), b: new Right(), c: new Base() });
choose({ a: new Left(), b: new Right(), c: {} });
choose({ a: new Left(), b: new Right(), c: null });
declare function pair<T>(o: { x: T, y: T }): T;
pair({ x: 1, y: 2 });
pair({ x: 1, y: "bad" });
pair({ x: new Right(), y: new Left() });
"""
    ),
    "inferred_dependent_argument_constraints": strict_project(
        """\
class Base { x = 1 }
class Derived extends Base { y = 2 }
declare function pair<T, U extends T>(a: T, b: U): void;
pair(new Base(), new Derived());
pair(new Derived(), new Base());
pair(new Derived(), {});
pair({}, null);
pair(null, {});
pair(() => {}, () => 1);
pair(() => 1, () => {});
pair(() => 1, () => "bad");
pair(1, 2);
pair(1, "bad");
declare function first<T, U extends T>(a: T, b: U): T;
first(1, 1);
first(1, 2);
"""
    ),
    "generic_callback_argument_bounds": strict_project(
        """\
class Base { x = 1 }
class Derived extends Base { y = 2 }
function apply<T extends Base>(item: T, f: (arg: T) => T) {
    f(item);
    return f(null);
}
apply(new Derived(), value => value);
apply(null, value => value);
apply({}, value => value);
function callback<T, U>(value: U, f: (arg: T) => U) {
    f(value);
    f<number>(1);
}
declare function pair<T, U extends T>(a: T, b: U): void;
function use<T, U extends T>(a: T, b: U, base: Base, child: Derived) {
    pair<T, U>(a, b);
    pair<T, U>(base, child);
}
"""
    ),
    "union_type_parameter_bounds": strict_project(
        """\
function compare<Z, A, B extends Z | A>(a: A, b: B, both: A | Z) {
    both = b;
    a = both;
    a = b;
    b = a;
}
function outer<Base>() {
    function inner<T extends Base, U, V extends Base | T | U>(base: Base, pair: T | U, value: V) {
        base = pair;
        pair = value;
        base = value;
    }
}
function valid<P, Q extends P, R extends P, S extends Q | R>(p: P, s: S) { p = s; }
"""
    ),
    "constrained_callback_array_union": strict_project("""\
type Choice = "one" | "two";
type List<V extends string> = Array<{ id: V }> | Array<V>;
type Props<K extends string> = { items?: List<K>; change: (key: K) => void };
declare function select<T extends string>(props: Props<T>): void;
function run(items: List<Choice>, change: (status: Choice | null) => void) {
    select({items, change});
    select<Choice>({items, change});
}
"""),
    "constrained_callback_number_union": strict_project("""\
type Key = 1 | 2;
type Values<K> = K[] | { value: K }[];
interface Input<K> { data?: Values<K>; onChange: (id: K) => void }
declare function select<T extends number>(params: Input<T>): void;
function run(a: Values<Key>, b: (v: Key | undefined) => void) {
    select({onChange: b, data: a});
    select({onChange: b});
}
"""),
    "constrained_callback_singleton": strict_project("""\
type Key = "only";
type Values<K> = K[] | { value: K }[];
type Input<K> = { data?: Values<K>; onChange: (id: K) => void };
declare function select<T extends string>(params: Input<T>): void;
function run(data: Values<Key>, cb: (v: Key | null) => void, other: (v: null) => void) {
    select({data, onChange: cb});
    select({data, onChange: other});
    select({onChange: cb});
}
"""),
    "constrained_callback_direct_candidate": strict_project("""\
type Choice = "one" | "two";
type List<K> = Array<{ id: K }> | K[];
type Props<K> = { items: List<K>; change: (key: K) => void };
declare function select<T extends string>(props: Props<T>): void;
function run(items: List<Choice>, change: (status: Choice | null) => void) {
    select({items, change});
}
"""),
    "contextual_generic_elements": strict_project(
        """\
function invalid<T, U>(): [[T, U]] {
    return [[undefined, undefined]];
}
function defaults<T extends string | null>(): { value: T } {
    return { value: "fallback" };
}
function numbers<T extends number>(): T[] { return [1]; }
function exact<T extends 1 | 2>(): [T] { return [1]; }
function valid<T>(value: T): [T, T[]] { return [value, [value]]; }
function optional<T>(): [T?] { return [undefined]; }
"""
    ),
    "readonly_tuple_elaboration": strict_project(
        """\
declare function pair(input: [number, number]): void;
let point = [1, 2] as const;
pair(point);
const mapped: Readonly<number[]> = [1, 2];
const mutable: number[] = mapped;
const allowed: readonly number[] = mapped;
declare const source: [1, 2];
const incompatible: boolean[] = source;
const ok: number[] = source;
"""
    ),
    "incomplete_tuple_type": strict_project("type Pair = [number string,\n"),
    "tuple_aliases_and_redeclarations": strict_project(
        """\
type Pair = [number, string];
type MaybePair = [number, string?];
declare let pair: Pair, optional: MaybePair, union: [number, string | number];
pair = optional;
optional = pair;
pair = union;
declare var short: [number];
declare var long: [number, number];
var short = long;
var long = short;
declare let items: {}[], singleton: [{}];
singleton = items;
items = singleton;
"""
    ),
    "tuple_assignment_lengths_and_rest": strict_project(
        """\
function assign(pair: [number, number], ro: readonly [number, number], list: number[],
                maybe: [number?, number?], tail: [number, ...number[]], mixed: [string, number]) {
    list = pair;
    list = ro;
    list = maybe;
    pair = list;
    pair = tail;
    pair = maybe;
    pair = mixed;
    tail = pair;
    ro = pair;
    ro = list;
}
declare function consume(pair: [number, number]): void;
declare const one: [number];
consume(one);
"""
    ),
    "readonly_tuple_rest_mutations": strict_project(
        """\
declare const values: readonly [string, ...string[]], index: number;
values[0] = "fixed";
values[1] = "rest";
delete values[0];
delete values[index];
declare const mutable: [number, number?];
delete mutable[0];
delete mutable[1];
"""
    ),
    "nested_type_operators": strict_project(
        """\
type Keys = keyof keyof keyof Object;
type MissingName = keyof keyof Missing;
type Invalid = readonly readonly string[];
type InvalidKeys = readonly keyof string[];
type Fine = keyof readonly string[];
"""
    ),
    "literal_declaration_names": strict_project(
        """\
namespace 123 {}
interface 'name' {}
type 100 {}
export namespace 42 {}
export interface 5 {}
export type 'bad' {}
"""
    ),
    "incomplete_type_alias_recovery": strict_project(
        """\
namespace Types { export type X; }
function inside() { type Local<T>; }
export type Missing;
export type Empty = ;
type NoEquals string;
type Incomplete<T>
"""
    ),
    "inferred_object_property_widening": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false,"noImplicitAny":true},"files":["main.ts"]}',
            "main.ts": """\
const plain = { p: null, s: undefined, items: [] };
const nested = [{ inner: { list: [[null]], mixed: [null, 1] } }];
const typed: { p: number } = { p: null };
function inferred() { return { value: null }; }
function explicit(): { value: number } { return { value: null }; }
const inferredArrow = () => ({ value: void 0 });
declare const source: any;
const erased = { value: null, ...source };
""",
        },
    ),
    "excess_property_with_symbol_keys": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
interface Resource { [Symbol.dispose](): void; value: number; }
using resource: Resource = { [Symbol.dispose]() {}, value: 1, extra: true };
declare const key: unique symbol;
interface Config { [key]: string; option: boolean; }
const valid: Config = { [key]: "value", option: true };
const invalid: Config = { [key]: "value", option: true, extra: 1 };
""",
        },
    ),
    "disposable_iterator_protocols": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
async function consume(it: Iterator<string>, iter: IteratorObject<string>,
                       ai: AsyncIterator<number>, asyncIter: AsyncIteratorObject<number>) {
    using invalid = it;
    using valid = iter;
    await using invalidAsync = ai;
    await using validAsync = asyncIter;
    await using syncFallback = iter;
    using needsAwait = asyncIter;
}
async function optional(it: Iterator<string> | null, value: unknown) {
    using invalid = it;
    await using invalidAsync = it;
    if (it) { using narrowed = it; }
    if (it == null) { using valid = it; }
    using unchecked = value;
}
""",
        },
    ),
    "export_block_variables": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","values.ts"]}',
            "values.ts": """\
export { count, title as label, hidden, nested };
if (false) { var count = 1; let hidden = 2; }
try { var title: string = "hello"; } catch {}
function inner() { var nested = 3; }
""",
            "main.ts": """\
import { count, label } from "./values";
const good: number = count;
const bad: string = count;
const wrong: number = label;
""",
        },
    ),
    "ambient_module_resources": strict_project(
        """\
declare module "ambient" {
    using handle: null, second: null;
    await using asyncHandle: null;
    export using invalid: null;
    namespace Nested {
        await using untyped;
        export await using initialized: null = null;
    }
}
"""
    ),
    "iterator_array_assignments": strict_project(
        """\
class Identifiers {
    next() { return { value: Symbol(), done: false }; }
    [Symbol.iterator]() { return this; }
}
class Counts {
    next() { return { value: 1, done: false }; }
    [Symbol.iterator]() { return this; }
}
const invalid: number[] = [1, ...new Identifiers];
const whole: string[] = [...new Counts];
const combined: (symbol | number)[] = [...new Identifiers, ...new Counts];
const mixed: symbol[] = ["", ...new Counts];
const tail: string[] = [...new Counts, ""];
const invalidSymbol: number[] = [Symbol()];
"""
    ),
    "inferred_iterator_spreads": strict_project(
        """\
class Keys {
    next() { return { value: Symbol(), done: false }; }
    [Symbol.iterator]() { return this; }
}
class Names {
    next() { return { value: "", done: false }; }
    [Symbol.iterator]() { return this; }
}
function collect<T>(...values: T[]) {}
class Bag<T> { constructor(...items: T[]) {} }
function accept(...values: (number | symbol)[]) {}
collect(...new Keys, ...new Names);
collect(...new Names, ...new Names);
collect(null, ...new Names, undefined);
collect(...new Names, null, 1);
collect<string>(...new Keys);
new Bag(...new Names, ...[...new Keys]);
accept(...new Keys, 1);
accept(...new Names);
"""
    ),
    "apply_unchecked_arguments": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"strictBindCallApply":false},"files":["main.ts"]}',
            "main.ts": "function invoke() { function f(n: number) {} f.apply(null, arguments); f.apply(null, []); }\n",
        },
    ),
    "apply_implicit_arguments": strict_project(
        """\
function pair(x: number, label?: string) {}
function rest(...args: number[]) {}
class Container {
    run() {
        function empty() {}
        const nested = async () => await empty.apply(this, arguments);
        pair.apply(null, arguments);
        pair.apply(null, []);
        pair.apply(null, [1]);
        empty.apply(null, []);
        rest.apply(null, arguments);
    }
}
"""
    ),
    "await_arrow_parameter_recovery": strict_project(
        """\
async function invalid(a = await => await): Promise<void> {}
const invalidArrow = async (b = await => 0): Promise<number> => 1;
const untyped = async (c = await => await) => {};
function valid(a = await => await) {}
"""
    ),
    "invalid_qualified_this_types": strict_project(
        """\
class Example {
    value = 1;
    alias: typeof this.value;
    lookup: this["value"];
    invalid: this.value;
}
interface Shape { bad: this.value; }
type Bad = this.value;
let bad: this.value;
"""
    ),
    "inherited_overload_contracts": strict_project(
        """\
interface Calls { f: { (x: "a"): string; (x: string): number; }; }
interface WrongResult extends Calls { f: (x: string) => string }
interface WrongInput extends Calls { f: (x: number) => string }
interface Constructors { make: { new (s: "a"): number; new (s: string): number }; }
interface Broad extends Constructors { make: new (s: string) => number }
interface TooNarrow extends Constructors { make: new (s: "a") => number }
interface BadConstructor extends Constructors { make: new (s: string) => boolean }
"""
    ),
    "merged_interface_properties": strict_project(
        """\
interface Values { item: any; item: number; key: 1; key: 2 }
interface Counts { count: 2 | 1; label: "a" | "b" }
interface Counts { count: number; "label": string }
interface Repeated { value: string }
interface Repeated { value: number; value: boolean }
interface RecordType<T> { value: T; name: string; tag?: string }
interface RecordType<T> { value: number; name: string; tag: number }
namespace Group { export interface Shared { prop: unknown } interface Local { prop: string } }
namespace Group { export interface Shared { prop: number } interface Local { prop: number } }
"""
    ),
    "namespace_class_bases": strict_project(
        """\
declare namespace Nested.Inner {
    export class A extends B {}
    export class B extends Nested.Inner.A {}
    export class Outside extends Nested.Inner.B {}
}
namespace Library { export class Base { value = 1; protected field = 1; } }
class Derived extends Library.Base {}
new Derived().value;
new Derived().field;
new Derived().missing;
namespace Shadow { var Library = 1; class Child extends Library.Base {} }
"""
    ),
    "recursive_interface_bases": strict_project(
        """\
interface Self<T, U = number> extends Self<T> {}
interface First extends Second {}
interface Second extends Third {}
interface Third extends First {}
interface Outside extends First {}
interface Merged { name: string }
interface Merged extends Merged {}
interface Tree { children: Tree[] }
interface Left extends Tree {}
interface Right extends Tree {}
interface Diamond extends Left, Right {}
"""
    ),
    "inherited_signature_variables": strict_project(
        """\
interface Parent<A> { f: (x?: A) => A }
interface Narrow<B> extends Parent<B> { f: (x: B) => B }
interface Same<B> extends Parent<B> { f: (x?: B) => B }
interface Concrete extends Parent<number> { f: (x?: number) => number }
interface Invalid extends Parent<number> { f: (x?: string) => number }
interface Method<A> { set(x: A): void }
interface BoundMethod extends Method<number> { set(value: number): void }
interface Factory { make: new <T>(x?: T) => T }
interface Fixed<T> extends Factory { make: new (x?: T) => T }
interface RequiredInput extends Factory { make: new <U>(x: U) => U }
interface ValidFactory extends Factory { make: new <U>(x?: U) => U }
interface Identity { read: <T>() => T }
interface Outer<T> extends Identity { read: () => T }
"""
    ),
    "generic_class_field_overrides": strict_project(
        """\
class Base<T> { value!: T }
class Wrapper extends Base<string> { value!: String }
class Bad<T> extends Base<T> { value!: number }
class Good<T> extends Base<T> { value!: T }
class Concrete { value!: string }
class Constrained<T extends String> extends Concrete { value!: T }
class Valid<T extends string> extends Concrete { value!: T }
class ObjectBase { prop!: {} }
class Unconstrained<T> extends ObjectBase { prop!: T }
"""
    ),
    "computed_class_contracts": strict_project(
        """\
declare const key: unique symbol;
interface Named { [Symbol.toStringTag]: string; }
interface Indexed { [key](): number; }
class Missing implements Named { [key]() { return 1; } }
class Wrong implements Named { [Symbol.toStringTag] = 123; }
class Correct implements Named { [Symbol.toStringTag] = "ok"; }
class Inherited extends Correct implements Named {}
class WrongKey implements Indexed { key() { return 1; } }
class Present implements Indexed { [key]() { return 1; } }
"""
    ),
    "switch_clause_recovery": strict_project(
        """\
switch (n) { case 1 break; default break; }
switch (n) { run(); case 1: break; }
function f() { switch (n) { class Nested {}
"""
    ),
    "class_initializer_block_recovery": strict_project(
        """\
class C {
    field = 1
    [next]() { return 1; }
}
"""
    ),
    "decorated_expression_recovery": strict_project(
        """\
declare function dec<T>(target: T): T;
const arrow = @dec (x: number) => x;
const anonymous = @dec function () {};
const named = @dec function named() {};
const valid = @dec class {};
"""
    ),
    "try_statement_recovery": strict_project(
        """\
function invalid() {
    catch (error) {} finally {}
    try {};
    finally {}
    try {} catch () {}
}
class MissingHandler { try {} }
"""
    ),
    "class_member_block_recovery": strict_project(
        """\
class First { public {}; }
class Second { private readonly { [key: string]: number }; }
class Third { method { log(); } }
class Fourth { @decorator {} }
class Fifth { try { public field = read(); } catch (error) {} public method() {} }
class Valid { static { log(); } }
"""
    ),
    "circular_type_queries": strict_project(
        """\
declare const first: typeof second;
declare const second: typeof third;
declare const third: typeof second;
declare let items: Array<typeof items>;
declare function query(x: typeof y, y: typeof x): void;
const identity = (item: typeof item) => item;
function local() { let nested: typeof nested; }
function repeated() { var x: number; var x: typeof x; }
const own: typeof own = own;
class Uninitialized { field: typeof this.field; }
declare const tree: { child: typeof tree };
declare const recurse: () => typeof recurse;
declare const values: { get value(): typeof values.value };
type Indexed = { get item(): Indexed["item"]; };
interface Container { item: Container["item"]; }
declare class Example {
    get current(): typeof this.current;
    get left(): typeof this.right;
    get right(): typeof this.left;
    static version: typeof Example.version;
    get valid(): number;
    set valid(value: typeof this.valid);
    factory: () => typeof this.factory;
}
"""
    ),
    "spread_call_arity_and_types": strict_project(
        """\
declare function pair(left: number, right: number): void;
declare function required(first: number, ...more: number[]): void;
declare function optional(first?: number, second?: number): void;
declare function fixed(...args: readonly [number, number]): void;
declare const values: number[], mixed: (string | number)[];
declare const tuple: readonly [number, number], wrong: [number, string];
declare const tail: [number, ...string[]];
pair(...tuple);
pair(...[1, 2]);
pair(...values);
pair(...wrong);
pair(...missing);
pair(...1);
optional(...values);
optional(...mixed);
required(...values);
required(1, ...values);
required(...tail);
fixed(1, ...tuple);
fixed(...tuple);
"""
    ),
    "class_member_name_suggestions": strict_project(
        """\
class Base {
    static version = 1;
    private id = 0;
}
class Derived extends Base {
    static create = () => create();
    read() {
        version = 1;
        id = 2;
        const get = () => id;
        function nested() { id; version; }
    }
    static check() { id; version; }
    valid(version: number) { return version; }
}
"""
    ),
    "class_function_overload_conflicts": strict_project(
        """\
function A(): A;
function A(s: string): A;
class A { constructor(n: number) {} }
A();
A("text");
new A(1);
new A("text");
class B {}
function B(n: number): string;
B();
B(1);
declare class Factory {}
declare function Factory(input: string): number;
const value: number = Factory("ok");
Factory(false);
new Factory();
function Merged() {}
namespace Merged { export const flag = true; }
class Merged {}
"""
    ),
    "default_export_conflict_locations": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"commonjs","target":"es2015"},"include":["*.ts"]}',
            "classes.ts": "export default class C {}\nexport default class C {}\n",
            "mixed.ts": "export default function f() {}\nexport default class Other {}\n",
            "bodies.ts": "export default function f() {}\nexport default function g() {}\n",
            "merged.ts": "export default interface Shape {}\nexport default function() {}\nexport default function() {}\n",
            "value.ts": "const x = 1;\nexport default x;\nexport default class C {}\nexport default interface C {}\n",
            "alias.ts": "export default class C {}\ntype Shape = {};\nexport default Shape;\n",
            "literal.ts": "export default { x: 1 };\nexport default function f() {}\n",
            "valid.ts": "export default interface Shape {}\nexport default class C {}\n",
            "overloads.ts": """\
export default function f(x: number): number;
export default function f(x: string): string;
export default function f(x: number | string) { return x; }
declare class Other {}
export default Other;
export default interface Shape {}
""",
        },
    ),
    "regexp_flags_and_escape_diagnostics": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2015"},"files":["main.ts"]}',
            "main.ts": r"""
const valid = [/[[]/u, /\\u{123}/, /\u{10ffff}/gu, /\x41\u0042/];
const flags = [/x/mmggqqa, /x/dyus, /x/vu, /x/𝘨𝘮𝘶];
const groups = [/(?i:yes)/, /(?<test>x)\k<test>/, /(?𝘴𝘪-𝘮:test)/];
const references = [/\2(a)(b)/, /(?:x)\1/, /\2(a)/, /(?<item>x)\k<Item>/, /\k<x>(?<x>a)/];
const alternatives = [/(?<k>x)|(?<k>y)/, /(?<k>x)(?<k>y)/, /(?:(?<k>a))(?<k>b)/];
const quantifiers = [/a{10,2}/, /a{002,3}/, /a{,4}/u, /a{,4}/, /a+?*/, /(?=a)+/, /(?=a)+/u, /((a*)b)+/];
const identities = [/\c1\k\p\q\-/u, /[\c1\k\p\q\-]/u, /\c1\k\p\q\-/];
const escapes = [/\u{110000}\u{}\u{zz}\u{0aZ}\xzz\u3g/gu, /\u{123}/];
const classes = [/[[]/, /[[]/v];
const sets = [/[[a-z]--[b]]/v, /[a&&b--c]/v, /[a--b-c]/v, /[a&&]/v, /[!!]/v];
const strings = [/[^\q{foo|x}]/v, /[^\q{a|b}]/v, /[^\q{ab}&&a]/v, /[\q{a\w}]/v];
const properties = [/\p{sc=Han}\p{Letter}\p{Emoji}/u, /\p{gc=letter}\p{Sc=X}\p{Foo}/u, /\p{ASCII}/];
const stringProperties = [/\p{RGI_Emoji}/u, /\P{RGI_Emoji}/v, /[^\p{RGI_Emoji}&&a]/v];
const ranges = [/[a-z-]/, /[z-a]/, /[\d-a]/, /[\s-\w]/u, /[\u0041-\x20]/, /[\1\07\9]/];
const pairs = [/[𝘈-𝘡]/, /[𝘈-𝘡]/u, /[\uD835\uDE21-\uD835\uDE08]/u, /[\u{10401}-a]/u];
""",
        },
    ),
    "unchecked_side_effect_imports_disabled": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"noUncheckedSideEffectImports":false}}',
            "tsconfig.json": '{"extends":"./base.json","files":["main.ts"]}',
            "main.ts": 'import "./side";\nimport { n } from "./missing";\nexport * from "./absent";\n',
        },
    ),
    "unchecked_side_effect_imports_override": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"noUncheckedSideEffectImports":false}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"noUncheckedSideEffectImports":true},"files":["main.ts"]}',
            "main.ts": 'import "./side";\n',
        },
    ),
    "iterator_helper_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
const even = [1, 2, 3].values().filter(x => x % 2 === 0);
even.map((x, i) => x * 10 + i).toArray();
even.map(x => x.toString()).take(1).forEach((value, index) => {
    value.invalid;
    index.invalid;
});
declare const rows: {id: number}[];
rows.values().forEach(row => { row.id.toFixed(); row.unknown; });
new Set<string>().keys().some(key => key.invalid);
Iterator.from([1, 2]).drop(1).find(x => x.invalid);
""",
        },
    ),
    "ambient_array_rest_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext"},"files":["globals.d.ts","main.ts"]}',
            "globals.d.ts": """\
declare namespace Runtime {
    type ErrorHandler = (cause: unknown) => void;
    interface Options {
        args: string[];
        on(event: "stop", handler: () => void): void;
        on(event: "exit", handler: (code: number) => void): void;
        on(event: "error", handler: ErrorHandler): void;
    }
}
declare var options: Runtime.Options;
""",
            "main.ts": """\
const args = options.args.slice(1);
options.on("exit", code => { code.toFixed(); code.invalid; });
args.map(x => x.invalid);
const [head, ...tail] = args;
tail.some(item => item.invalid);
function run(config: Runtime.Options, pair: [string, number]) {
    config.on("error", cause => cause.invalid);
    const [, ...numbers] = pair;
    numbers.map(n => n.invalid);
    const [first, ...rest] = config.args;
    rest.map(arg => arg.toUpperCase());
    rest.map(arg => arg.invalid);
}
""",
        },
    ),
    "augmented_array_element_types": strict_project("""\
interface Collection<T> { first: T; }
interface Array<T> extends Collection<T> { take(): T; }
const items: string[] = [];
const a: number = items.take();
const b: number = items.first;
const c: string = items.take();
const d: string = items.first;
const frozen: readonly string[] = [];
frozen.take();
"""),
    "tuple_class_assertions": strict_project("""\
class X { x = 1; }
class Y { y = 1; }
class TextX { x = "a"; }
class Both { x = 1; y = 1; }
declare const source: [string, X];
const missing = source as [string, Y];
const mismatch = <[string, TextX]>source;
const overlap = source as [string, Both];
"""),
    "redeclared_array_assertions": strict_project("""\
declare const input: any;
var names = input as Array<string>;
var names: string[];
var names = input as readonly string[];
var items = <{}[]>input;
var items = <number[]>input;
function nested() {
    var list: boolean[];
    var list = input as any[];
}
"""),
    "fixed_tuple_assertion_overlap": strict_project("""\
declare const pair: [number, string];
declare const frozen: readonly [number, string];
const longer = <[number, string, boolean]>pair;
const shorter = longer as [number, string];
const wrong = pair as [number, number];
const wrongLength = frozen as [number];
const allowed = frozen as [number, string];
const labels = pair as [id: number, name: string];
const empty = pair as [];
"""),
    "tuple_assertion_targets": strict_project("""\
const a = undefined as readonly ["a", "b", "c"];
const b = null as [x: number, y?: string];
const c = <[number, ...string[]]>null;
const d = null as [[number, string], null];
const e = undefined as [number, string] | undefined;
"""),
    "scalar_record_assertions": strict_project("""\
interface Pair { a: number; b: string; }
const p = { a: 1 } as Pair;
const q = { a: 1, b: "ok", c: 2 } as Pair;
const r = <Pair>{ a: null };
const s = { a: 2, b: undefined } as Pair;
const t = { c: false } as Pair;
const u = { a: 3, c: true } as Pair;
declare class Box { label: string; size?: number; }
const v = { label: "hi", size: null } as Box;
const w = { label: "hi", size: undefined } as Box;
"""),
    "contextual_function_assertions": strict_project("""\
const a = (v => v) as (x: number) => string;
const b = <(x: number, y?: string) => string>((n, s) => n);
const c = (function(n) { return n; }) as (x: number) => boolean;
const d = ((n: number, s) => n) as (x: number) => string;
const e = (v => v.toFixed()) as (x: number) => string;
const f = (v => v) as (x: number) => void;
"""),
    "object_callback_assertion_overlap": strict_project("""\
interface Formatter { format(n: number): number; }
const a = { format: n => n.toString() } as Formatter;
const b = <Formatter>{ format(n) { return n.toFixed(); } };
const c = { format: n => n } as Formatter;
declare class Box<T> { run(input: T): T; }
const d = { run: input => "bad" } as Box<number>;
declare class Multi { f(x: number): number; g(a: string): boolean; x: number; }
const e = { f(x) { return "bad"; } } as Multi;
const f = { f: x => "bad", g: a => true, x: 1 } as Multi;
"""),
    "class_object_literal_callbacks": strict_project("""\
declare class Widget<T> {
    render(value: T): string;
    update: (value: T) => number;
}
const a = <Widget<number>>({
    render: function(value) { return value.toFixed(); },
    update: value => value.invalid
});
const b: Widget<string> = {
    render(value) { return value.invalid; },
    update: value => value.toLowerCase()
};
declare class Single { run(input: string): void; }
const c = { run(input, extra) {} } satisfies Single;
"""),
    "factory_object_property_tuples": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "lib.d.ts": """\
export interface Tracked<F extends (...args: any[]) => any> {
    info: { calls: Array<Parameters<F>> };
}
type Procedure = (...args: any[]) => any;
export declare function track<F extends Procedure = Procedure>(fn?: F): Tracked<F>;
export declare const api: {
    track: typeof track;
    record: <F extends Procedure>(fn?: F) => Tracked<F>;
    build: <T>(callback: () => T) => T;
};
""",
            "main.ts": """\
import { api } from "./lib";
const box = api.build(() => ({
    typed: api.track<(name: string, id: number) => void>(),
    optional: api.track<(name: string, id?: number) => void>(),
    inferred: api.track((count: number, label: string) => label),
    loose: api.track(),
    other: api.record((name: string) => name),
    fallback: api.record()
}));
box.other.info.calls.map(([name]) => name.invalid);
box.fallback.info.calls.filter(([x]) => x);
box.typed.info.calls.map(([name, id]) => { name.invalid; id.invalid; });
box.inferred.info.calls.filter(row => row[0].invalid);
box.loose.info.calls.filter(([x, y]) => x + y);
box.typed.info.calls.map(([name, id]) => name.toUpperCase() + id.toFixed());
box.typed.info.calls.map(([name, id, missing]) => missing.bad);
box.other.info.calls.map(([name, n = 0]) => n.toFixed());
box.optional.info.calls.map(([, id, extra]) => { id.toFixed(); extra.bad; });
box.optional.info.calls.map(([, id]) => { if (id !== undefined) id.toFixed(); });
box.optional.info.calls.map(([, id = 0]) => id.toFixed());
""",
        },
    ),
    "noncallable_arrow_targets": strict_project("""\
interface Item { size: number; state: "open"; indices: number[] }
declare const item: Item;
item.size = () => 1;
item.state = (n: number) => n + 1;
item.indices = x => x.values;
declare function take(n: number | null): void;
take(async () => 1);
take(x => x);
take(1);
take(null);
"""),
    "literal_property_writes": strict_project("""\
type State = "ready" | "done";
interface Task { state?: State; count: 1 | 2; enabled: true; result: "ok" | null }
declare const task: Task;
const bad = "invalid";
task.state = bad;
task.state = "done";
task.state = undefined;
task.count = 3;
task.count = 2;
task.enabled = false;
task.result = "error";
task.result = null;
"""),
    "namespace_callback_writes": strict_project("""\
type Actions = { run: string };
declare let outer: Actions;
namespace Inner {
    interface Actions {
        run(n: number): boolean;
        readonly fixed: (text: string) => void;
        finish?: (code: number) => void;
    }
    declare let actions: Actions;
    actions.run = "oops";
    actions.run = n => n > 0;
    actions.fixed = value => value;
    actions.finish = undefined;
    actions.finish = null;
    outer.run = "valid";
    outer.run = false;
}
"""),
    "inherited_named_interface_properties": strict_project("""\
interface Point { x: number }
interface Position3D extends Point { y: number; z: number }
interface Base { p: Point; q?: Position3D; 'r': Point; 1.0?: number }
interface Good extends Base { p: Position3D; q: Position3D }
interface Optional extends Base { p?: Position3D }
interface Narrow extends Base { q?: Point }
interface Wrong extends Base { r: string }
interface Numeric extends Base { 1?: boolean }
"""),
    "indexed_generic_callback_context": strict_project("""\
interface Events { text: (value: string) => void; count: (value: number) => void }
declare function listen<K extends keyof Events = "text">(callback: Events[K]): void;
listen(x => { x.toUpperCase(); x.toFixed(); });
listen<"count">(x => { x.toFixed(); x.toUpperCase(); });
type Options = { text: { cb: Events["text"] } } & { count: { cb: (n: number) => void } };
declare function configure<K extends keyof Options = "text">(key: K, options: Options[K]): void;
const key = "count";
configure(key, { cb: n => { n.toFixed(); n.missing; } });
declare const uncertain: keyof Options;
configure(uncertain, { cb: x => x });
"""),
    "union_property_callback_context": strict_project("""\
type Validate = (text: string, position: number) => boolean;
interface Rule {
    validate: RegExp | string | Validate;
    normalize?: (value: { x: string }) => void;
}
type Entry = string | Rule;
const options: { field: Entry } = {
    field: {
        validate: (text, position) => text.length > position,
        normalize: value => value.x
    }
};
const invalid: Entry = { validate: (value, position) => value.toFixed() };
const ambiguous: unknown | Rule = { validate: value => true };
const same: RegExp | { test: (text: string) => boolean } = { test: s => s.toFixed() };
const conflict: string | { charAt: (text: string) => void } = { charAt: s => s.trim() };
const noParameters: string | { trim: (text: string) => void } = { trim: s => s.toFixed() };
"""),
    "non_strict_nullish_destructuring": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
var [a, b, c] = [undefined, null, 1];
let untyped = null;
untyped = 1;
a = "ok";
b = "ok";
c = "bad";
function f() {
    let {x, y} = {x: null, y: undefined};
    x = true;
    y = 123;
}
let [explicit]: [null] = [null];
explicit = 1;
""",
        },
    ),
    "weak_intersection_record_keys": strict_project("""\
interface X { x: string }
interface Y { y: number }
interface Weak { z?: boolean }
interface Shared { y?: number }
type Both = X & Y;
const both: Both = {x: "x", y: 1};
const missing: Weak = both;
const present: Shared = both;
"""),
    "weak_intersection_mapped_brand": strict_project("""\
interface Style { size: number; color: string }
type Brand<T> = number & { data: T };
declare function wrap<T extends { [key: string]: Style }>(values: T): { [K in keyof T]: Brand<T[K]> };
const values = wrap({entry: {color: "red", size: 2}});
const style: Style = values.entry;
const id: number = values.entry;
"""),
    "weak_intersection_mapped_string": strict_project("""\
interface Options { option?: string }
interface Entry { size: number }
type Handle<U> = string & { info: U };
declare function make<V>(input: V): { [P in keyof V]: Handle<V[P]> };
const handles = make({item: {size: 3}});
const opts: Options = handles.item;
const entry: Entry = handles.item;
"""),
    "weak_intersection_readonly_marker": strict_project("""\
interface Entry { size: number }
interface Options { option?: string }
type Flag<U> = boolean & { readonly key: U };
declare function flags<T>(input: T): { [K in keyof T]: Flag<T[K]> };
const values = flags({first: {size: 1}});
const entry: Entry = values.first;
const options: Options = values.first;
"""),
    "weak_constraint_without_bigint_wrapper": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"lib":["es2019"]},"files":["main.ts"]}',
            "main.ts": """\
declare function check<A, B extends A>(): void;
check<{ key?: string }, bigint>();
check<{ key: string }, bigint>();
check<{ key?: string }, number>();
""",
        },
    ),
    "primitive_structural_constraints": strict_project("""\
declare function read<T extends { length: number }>(): void;
read<string>();
read<number>();
read<string | number>();
declare function options<T extends { key?: string }>(): void;
options<boolean>();
options<null>();
declare const run: <T extends { key: string }>(cb: (x: T) => void) => void;
run<number>(x => { const wrong: boolean = x; });
"""),
    "inferred_constructor_property_assignments": strict_project("""\
namespace Models {
    export class Pair<K, V> { constructor(public key: K, public value: V) {} }
    export class Hidden<T> { constructor(private key: T) {} }
    export class Base<T> { constructor(protected key: T) {} }
    const pair = new Pair(1, "a");
    export let current = pair;
    export let hidden = new Hidden(0);
    export let base = new Base(0);
}
interface Input<T> { key: number; value?: T; }
declare let input: Input<string>;
declare let complete: { key: number; value: string };
declare let partial: { key: number };
Models.current = complete;
Models.current = input;
Models.current = partial;
Models.hidden = complete;
Models.base = complete;
"""),
    "record_signature_assignability": strict_project("""\
interface Box<T> { value: T; }
declare const box: Box<number>;
let callable: { <T>(arg: T): T } = box;
let identity = function id<T>(arg: T) { return arg; };
identity = box;
let size = (s: string) => s.length;
size = box;
declare const getCount: { (): number };
identity = getCount;
size = getCount;
declare let ctor: { new <T>(arg: T): T };
ctor = box;
declare function accept(f: (n: number) => string): void;
accept(box);
accept(n => n.toString());
let dictionary: { [key: string]: number } = box;
dictionary = { value: 1 };
interface Entries { readonly [key: string]: number; }
declare const entries: Entries;
let strings: { [index: number]: string } = entries;
interface Merged { value: string; }
interface Merged { (n: number): string; }
declare const merged: Merged;
accept(merged);
"""),
    "contextual_literal_properties_and_elements": strict_project("""\
type Color = "blue" | "red";
let colors: Color[] = ["blue", "green", true];
let counts: (3 | 1)[] = [1, 2, 3];
let options: { mode?: "on" | "off" } = { mode: "bad" };
let fixed: { length: 2 } = { length: 3 };
let flags: true[] = [true, false];
let nested: Array<{ length: string }> = [[1, 2]];
let wrong: { length: 3 }[] = [[1, 2]];
let widened: { length: 2 }[] = [[1, 2]];
let variants: { length: 2 }[] = [{length: 2}, [true, true], [1, 2]];
let frozen: { length: 2 }[] = [[1, 2] as const];
"""),
    "array_literal_record_targets": strict_project("""\
interface CallableObject { call(arg: number): void; }
declare function register(value: CallableObject): void;
declare let handler: CallableObject;
handler = ["x"];
register([1, 2]);
register(() => {});
interface PairInfo { first: string; second: string; }
let pair: PairInfo = ["one", "two"];
let weak: { name?: string } = [];
let exact: { length: 2 } = [1, 2];
interface First { 0: number; }
let first: First = [];
first = ["bad"];
first = [1, 2];
interface Numeric { [index: number]: string; }
let numeric: Numeric = [1, "yes", 2];
interface Dictionary { [key: string]: number; }
let dict: Dictionary = [1, 2];
dict = ["bad"];
"""),
    "numeric_keys_in_array_context": strict_project("""\
let items: number[][] = [{0: "bad"}, {length: 1}, {"0": 42}];
let tuples: [string, number][] = [{0: 1}, {length: 3}, {length: 2}];
let optional: [number, string?][] = [{length: 0}, {length: 1}];
let single: Array<readonly [string]> = [{1: 2, length: 2}];
"""),
    "nested_array_assignment_errors": strict_project("""\
let mixed: { id: number }[] = [{ id: 1 }, 1, null];
let weak: { label?: string }[] = [false, "bad"];
let missing: Array<{ a: number, b: string }> = [{ a: 1 }, {}];
let nested: number[][] = [true, [1, 2], { wrong: 2 }];
let pairs: [string, number][] = [["ok", 1], [""], 1];
let scalar: string[] = [[1, true], { value: 1 }];
let empty: unknown[][] = [[], {}];
let bad: { id: number }[] = [[1, 2]];
"""),
    "record_array_overload_errors": strict_project("""\
declare function choose(x: { a: number }[]): number;
declare function choose(x: { a: boolean }[]): boolean;
choose([{ a: true }]);
choose([{}]);
choose([{ a: 1 }]);
choose([{ b: false }]);
choose([2]);
choose([{ a: false }, {}]);
choose([{}, { a: 1 }, { b: true }]);
"""),
    "primitive_inputs_to_structural_types": strict_project("""\
interface RequiredField { label: string }
interface OptionalField { label?: string }
declare function take(value: RequiredField): void;
take("bad");
take(null);
let wrong: RequiredField = 5;
take(wrong);
let weak: OptionalField = true;
let ok: { length: number } = "ok";
let lengthError: { length: string } = "bad";
let tuple: [string, number] | null = "bad";
let bad: unknown[] = 42;
let read: ReadonlyArray<{}> = false;
let dict: { [key: string]: string } = 0;
let chars: { [i: number]: string } = "ok";
class Container { field!: number }
let instance: Container = "bad";
declare function choose(x: Container): string;
declare function choose(x: number): number;
choose(1);
function use(input: OptionalField = {}) {}
use(undefined);
const submit = (event?: { preventDefault: () => void }) => {};
submit(undefined);
"""),
    "structural_method_display": strict_project("""\
declare const item: { get(key: string): number; close?(): void; run: () => string };
const bad: boolean = item;
"""),
    "structural_primitive_assignments": strict_project("""\
declare function read(value: number): void;
declare const item: { key: string };
read(item);
const bad: string = item;
const run = <T extends { key: string },>(cb: (x: T) => void) => cb;
run(x => { const bad: boolean = x; });
const map = <T,>(cb: (x: T) => void) => (xs: T[]) => xs.forEach(cb);
const f: (xs: { value: number }[]) => void = map(x => { const bad: boolean = x; });
"""),
    "generic_function_type_callbacks": strict_project("""\
declare const run: <T>(cb: (item: T) => void) => void;
run<string>(item => { const bad: boolean = item; });
run(item => item.key);
run();
declare function apply<T extends { key: string }>(fn: (item: T) => void): void;
apply(item => { const bad: boolean = item.key; });
declare function pair<T>(fn: (a: T, b: T) => void): void;
pair((a: { key: number }, b) => { const wrong: string = b.key; });
declare const nest: <R>(fn: <S>(obj: { init(): S }) => R) => R;
const result = nest(obj => obj.init());
"""),
    "nullable_member_alias_guards": strict_project("""\
const empty: null = null;
function read(x: { value: string | null }, y: { field?: number }) {
    if (x.value !== empty) { const valid: string = x.value; }
    if (empty === x.value) { const bad: string = x.value; }
    y.field = empty;
}
"""),
    "nullable_callback_members": strict_project("""\
type Key = string;
const apply = <T extends { key?: Key | undefined },>(cb: (item: T) => void) => cb;
apply(item => {
    const bad: number = item.key;
    if (item.key !== undefined) {
        const valid: string = item.key;
        const wrong: number = item.key;
    }
});
function f(item: { value: string | null }) {
    const bad: string = item.value;
    if (item.value !== null) { const valid: string = item.value; }
}
"""),
    "structural_predicate_class_exhaustion": strict_project("""\
class A { id!: string }
class B { id!: number }
class C { id!: string }
function isA(x: A | B | C): x is A { return x instanceof A; }
function isB(x: A | B | C): x is B { return x instanceof B; }
function read(x: A | B | C) {
    if (isA(x)) return;
    if (isB(x)) return;
    return x.id;
}
function nominal(x: A | B | C) {
    if (x instanceof A || x instanceof B) return;
    return x.id;
}
"""),
    "structural_predicate_class_assignment": strict_project("""\
class A { value!: number }
class C { value!: number; extra!: string }
declare function isA(x: A | C): x is A;
function read(x: A | C) {
    if (isA(x)) return;
    if (x instanceof C) return x.value;
    x = new C();
    return x.value;
}
"""),
    "structural_predicate_class_remaining": strict_project("""\
class A { value!: number }
class B { value!: string }
class C { value!: number }
declare function isA(x: A | B | C): x is A;
function read(x: A | B | C) {
    if (isA(x)) return;
    return x.value;
}
"""),
    "generic_declaration_scope_unresolved": strict_project("""\
const outer = <T>(x: V, y: X) => {
    function inner<V extends T>() {
        const write = <X extends T>() => { x = y; };
    }
};
"""),
    "generic_declaration_scope_forward": strict_project("""\
function outer<U extends T, T>(x: T, y: U) {
    const write = <T, U>() => { x = y; y = x; };
}
"""),
    "generic_declaration_scope_primitive_alias": strict_project("""\
type Count = number;
function outer<T>(value: T, count: Count) {
    function inner<Count>() { count = value; value = count; }
}
"""),
    "generic_declaration_scope_boolean_constraint": strict_project("""\
type Label = string;
function outer<T extends boolean>(value: T, label: Label) {
    const write = <Label>() => { label = value; };
}
"""),
    "generic_declaration_scope_distinct": strict_project("""\
const outer = <T>(x: T) => {
    const write = <T>(y: T) => { x = y; y = x; };
};
"""),
    "record_input_callback_overload": strict_project("""\
type Entries<K extends string, V> = { readonly [P in K]: V };
declare const visit: {
    <T, R>(fn: (value: T) => R): (items: Entries<string, T>) => R;
    <T, R>(items: Entries<string, T>, fn: (value: T) => R): R;
};
visit({ red: 1, blue: 2 }, n => n.toFixed());
visit({ red: 1, blue: 2 }, n => n.toUpperCase());
visit({ a: "one", b: "two" }, s => { const wrong: number = s; return s; });
"""),
    "record_input_callback_return": strict_project("""\
declare const mapValues: {
    <V, U>(values: Record<string, V>, fn: (item: V) => U): U;
    <V, U>(fn: (item: V) => U): (values: Record<string, V>) => U;
};
mapValues({ a: true, b: false }, flag => flag.bad);
mapValues({ a: 1 }, value => { const text: string = value; return text; });
"""),
    "record_callback_cycle_factory": strict_project("""\
declare const build: <X>() => <T extends object>(config: { data: T | (() => T) }) => X;
declare const field: <U>(options: { value: U }) => number;
const item = build<number>()({ data: () => ({ a: field({ value: item }) }) });
"""),
    "record_callback_cycle_local": strict_project("""\
declare const build: <X>() => <T>(config: { load: () => T }) => X;
function example() {
    const item = build<string>()({ load: () => { return { value: item }; } });
}
"""),
    "record_callback_cycle_annotations": strict_project("""\
declare const build: <X>() => <T>(config: { data: T | (() => T) }) => X;
const first: number = build<number>()({ data: () => ({ value: first }) });
const second = build<number>()({ data: (): { value: number } => ({ value: second }) });
const third = build<number>()({ data: () => ({ value: first, read() { return third; } }) });
"""),
    "queried_signature_union_return": strict_project("""\
declare var parse: (n: number, s: string) => number;
let convert: typeof parse | ((n: number, s: string) => string);
convert = (x, y) => { return true; };
convert = (x, y) => { return y; };
convert = (x, y) => x;
"""),
    "queried_signature_union_parameters": strict_project("""\
declare const first: (n: number) => number;
let format: ((input: number) => string) | typeof first;
format = value => value.toUpperCase();
format = value => true;
"""),
    "queried_signature_union_distinct_inputs": strict_project("""\
declare const first: (n: number) => number;
let target: typeof first | ((s: string) => string);
target = value => value;
"""),
    "ambient_assigned_import_fields": strict_project("""\
declare module "coords" {
    interface Point { x: number; y: string }
    export = Point;
}
const point: import("coords") = { x: 1, y: "s" };
point.x.toFixed();
point.y.toUpperCase();
point.missing;
const bad: string = point.x;
"""),
    "ambient_assigned_import_literals": strict_project("""\
declare module "entries" {
    interface Item { price: number }
    export = Item;
}
const wrong: import("entries") = { price: "1" };
const extra: import("entries") = { cost: 1 };
const missing: import("entries") = {};
const primitive: import("entries") = 1;
"""),
    "ambient_assigned_import_value_only": strict_project("""\
declare module "data" { const result: number; export = result; }
declare module "other" { export interface Item { value: string } }
declare let value: import("data");
declare let query: typeof import("data");
declare let namespace: import("other");
declare let item: import("other").Item;
"""),
    "private_intersection_access": strict_project("""\
class Left { private id: unknown; label?: string }
class Right { private id: unknown; label?: string }
declare let both: Left & Right;
both.label = "value";
both = {};
declare const reversed: Right & Left;
reversed.id;
"""),
    "private_intersection_write": strict_project("""\
class A { private key!: number; count!: number }
class B { key!: number; count!: number }
function mutate(value: A & B) {
    value.count = "wrong";
    value["count"] = 42;
    value = { count: 1 };
}
"""),
    "private_intersection_shared_origin": strict_project("""\
class Base { private key: unknown; count!: number }
class First extends Base {}
class Second extends Base {}
class Third { private key: unknown; count!: number }
declare let pair: First & Second;
pair.count = 42;
declare let union: First | Third;
union.count;
"""),
    "projected_handler_conditional": strict_project("""\
interface Options<T> { state: T; visit?: (x: T) => void; active?: boolean }
declare function register<V = object, P = {}>(options:
    (string extends "visit" | "state" | keyof P
        ? Readonly<Options<V> & P>
        : Pick<Readonly<Options<V> & P>, "visit" | "state" | Exclude<keyof P, "active">>
        & Partial<Pick<Readonly<Options<V> & P>, "active" | Extract<keyof P, "active">>>)
): void;
register({ state: { title: "" }, visit: x => { x.title; x.missing; } });
register({ visit: x => { x.count.toFixed(); }, state: { count: 1 }, active: true });
"""),
    "projected_handler_widened": strict_project("""\
interface Pair<T> { item: T; inspect: (arg: T) => void }
declare function use<A>(arg: Pick<Pair<A>, "item" | "inspect">): void;
use({ item: { name: "" }, inspect: arg => { arg.name.toFixed(); } });
use({ item: { size: 2 }, inspect: arg => { arg.size.toUpperCase(); } });
"""),
    "curried_type_lambda_input": strict_project("""\
interface Lambda { readonly input: unknown }
interface Instance<F extends Lambda> { readonly impl: F }
interface Box<T> { value: T }
interface BoxLambda extends Lambda { readonly result: Box<this["input"]> }
type Apply<F extends Lambda, A> = F extends { readonly result: unknown }
    ? (F & { readonly input: A })["result"] : never;
declare const map: <F extends Lambda>(f: Instance<F>) =>
    <A, B>(box: Apply<F, A>, fn: (x: A) => B) => Apply<F, B>;
declare const instance: Instance<BoxLambda>;
declare const box: Box<number>;
map(instance)(box, x => x.toFixed());
map(instance)(box, x => x.toUpperCase());
"""),
    "curried_type_lambda_local": strict_project("""\
interface Base { readonly arg: unknown }
interface Class<F extends Base> { readonly tag: F }
interface Cell<T> { item: T }
interface Fun extends Base { readonly out: Cell<this["arg"]> }
type Apply<F extends Base, X> = F extends { readonly out: unknown }
    ? (F & { readonly arg: X })["out"] : never;
declare const map: <H extends Base>(f: Class<H>) =>
    <X, Y>(cell: Apply<H, X>, fn: (value: X) => Y) => Apply<H, Y>;
declare const instance: Class<Fun>;
declare const cell: Cell<string>;
const run = map(instance);
run(cell, value => value.toUpperCase());
run(cell, value => value.missing());
"""),
    "curried_array_callback_inputs": strict_project("""\
const make = <T,>(f: (x: T) => unknown) => (xs: T[]) => xs.map(f);
const a: (xs: string[]) => unknown[] = make(x => x.length);
const b: (xs: number[]) => unknown[] = make(x => { const wrong: boolean = x; });
const c: (xs: { key: string }[]) => unknown[] = make(x => x.missing);
"""),
    "generic_arrow_callback_inputs": strict_project("""\
const apply = <T extends { key: string }, R>(fn: (item: T) => R) => fn;
apply(item => item.key);
apply(item => { const wrong: number = item.key; });
const run = <T,>(fn: (item: T) => void) => fn;
run<number>(value => { const wrong: string = value; });
run<{ key: string }>(item => { const wrong: boolean = item.key; });
"""),
    "reserved_after_trailing_comma": strict_project("""\
var a,
return;
"""),
    "reserved_variable_names": strict_project("""\
var export;
var ok;
var class;
const \\u0076ar = 1;
"""),
    "reserved_escaped_switch": strict_project("""\
switch (1) { c\\u0061se 1: break; def\\u0061ult: break; }
"""),
    "reserved_escaped_binding": strict_project("""\
const \\u006cet = 1;
"""),
    "reserved_object_shorthand": strict_project("""\
const obj = { class: 1, return: 2, var };
"""),
    "escaped_keywords": strict_project("""\
\\u0076ar value = 1;
f\\u0075nction read() { \\u0072eturn \\u0074rue; }
"""),
    "escaped_names": strict_project("""\
var value = 1;
v\\u0061lue = 2;
const obj = { \\u0076ar: 1 };
const key = obj.\\u0076ar;
"""),
    "recover_invalid_array_bindings": strict_project("""\
var let: any;
let[0] = 100;
let[1] += 2;
const [x, 1, y] = [];
for (let of [1, 2, 3]) {}
"""),
    "recover_variable_list_brackets": strict_project("""\
var pattern = /[^]/]/
"""),
    "recover_block_arrow_operators": strict_project("""\
a = () => {} || other;
const b = () => {} && other;
"""),
    "heritage_contract_types": strict_project("""\
class Primitive implements string {}
const Example = class implements boolean {};
interface Bad extends number {}
class Generic<T> implements T {}
interface Parent<T> extends T {}
type Choice = { a: string } | { b: number };
interface Invalid extends Choice {}
type Both = { a: string } & { b: number };
interface Valid extends Both {}
"""),
    "heritage_optional_access": strict_project("""\
namespace Library { export class Base {} }
class Derived extends Library?.Base {}
class Example implements Library?.Base {}
interface Contract extends Library?.Base {}
interface Invalid extends null {}
class Other implements false {}
"""),
    "type_names_no_library": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noLib":true,"strictBindCallApply":false},"files":["main.ts"]}',
            "main.ts": 'interface Number {}\nconst value: number = "bad";\n',
        },
    ),
    "type_names_conflicting_libraries": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"lib":["es5"],"noLib":true},"files":["main.ts"]}',
            "main.ts": 'let value: Map<string, number>;\n',
        },
    ),
    "type_names_well_known_symbol": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"lib":["es5","es2015.symbol.wellknown"]},"files":["main.ts"]}',
            "main.ts": 'const value = Symbol.isConcatSpreadable;\n',
        },
    ),
    "type_names_missing_library": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"lib":["es5"]},"files":["main.ts"]}',
            "main.ts": """\
interface Map<K, V> {}
new Map();
new Set();
new Promise();
Symbol();
BigInt(1);
Atomics;
type Values = AsyncIterable<number>;
""",
        },
    ),
    "type_names_as_values": strict_project("""\
interface Point { x: number }
type Alias = Point;
type Invalid = typeof Alias;
const example = { Point, x: number, y: unknown };
function read<T>() { return T; }
function local() { type Inner = string; return Inner; }
function shadow(number: number) { return number; }
Alias = 1;
"""),
    "parameter_default_references": strict_project("""\
function selfReference(x = x, y: string = y) {}
function forward(x = y, y = 1, z = y) {}
const read = (x = x, y = z, z = 1) => x;
function capture(x = () => y, y = 1) {}
function property(x = { y: 1 }, y = x.y) {}
function delayed(x = (async () => y)(), y = 1) {}
function immediate(x = (() => y)(), y = 1) {}
function nested({ a = a } = {}, [b = b] = []) {}
function renamed({ key: x = y } = {}, y = 1) {}
function pattern({ a } = { a: b }, b = 1) {}
"""),
    "resource_await_index_assignment": strict_project("""\
async function test() { await using[a] = null; }
"""),
    "resource_empty_object_patterns": strict_project("""\
function read(input: string | undefined) {
  const {} = input;
  const {} = {} as unknown;
  const {} = {};
  const { ...rest } = null;
  const { missing, ...others } = 1;
  const { ...ok } = { present: true };
  const dynamic: any = 0;
  const { ...alsoOk } = dynamic;
}
using {} = null;
"""),
    "resource_object_bindings": strict_project("""\
export {};
using { first } = null;
{ await using { second } = null; }
function test() {
  using { a, b } = { a: 1, b: 2 };
  await using { missing } = undefined;
}
"""),
    "await_in_sync_functions": strict_project("""\
function read(p: Promise<number>) { return await p; }
function literal() { let x: number = await "text"; }
const f = () => await missing;
class C { field = await 1; method() { await null; } }
function named(await: number) { return await + 1; }
function call(p: Promise<string>) { return await(p); }
function parameter(p = await missing) { return p; }
function bound(await: () => void) { await(); }
async function allowed() { return await Promise.resolve(1); }
"""),
    "throw_end_of_file": strict_project("throw"),
    "throw_line_break": strict_project("""\
function fail() {
  throw /* newline
  */ new Error("reason");
}
throw
missing;
"""),
    "misplaced_shebang": strict_project("""\
// comment
#!/usr/bin/env node
const value: string = 1;
"""),
    "destructured_source_annotations": strict_project("""\
declare function unreachable(value: never): never;
function optional(input: { kind?: "a" }) {
  const {kind} = input;
  switch (kind) {
    case "a": return;
    case undefined: return;
    default: unreachable(kind);
  }
}
type Options = { nested: { value: string | null } };
const options: Options = { nested: { value: "a" } };
if (options.nested.value) {
  const { nested: { value: label } } = options;
  let text: string = label;
}
function read(input: { x: number, inner: { y: boolean } }, pairs: [number, string][]) {
  const { x: renamed, inner: { y } } = input;
  let a: string = renamed;
  let b: number = y;
  for (const [key, value] of pairs) {
    let name: string = key;
    let id: number = value;
  }
}
function defaults(items: { enabled: boolean }[]) {
  for (let { enabled = 0 } of items) { let result: number = enabled; }
}
function guarded(input: { x?: number }) {
  if (input.x !== undefined) { const { x } = input; let result: number = x; }
  const { x } = input;
  let result: number = x;
}
"""),
    "iterator_inference_cycles": strict_project("""\
class Forward {
    [Symbol.iterator]() { return forward; }
}
for (var forward of new Forward()) {}
class Next {
    [Symbol.iterator]() { return this; }
    next() { return { value: item, done: true }; }
}
for (var item of new Next()) {}
class Destructure {
    [Symbol.iterator]() { return this; }
    next() { return first; }
}
const [first] = new Destructure();
class Shadow {
    [Symbol.iterator]() { return this; }
    next(value?: number) { return { value }; }
}
for (var value of new Shadow()) {}
"""),
    "class_iterator_protocol": strict_project("""\
class Numbers {
    [Symbol.iterator]() { return this; }
    next() { return { value: 1, done: false }; }
}
let text: string;
for (text of new Numbers()) {}
for (const n of new Numbers()) { const wrong: boolean = n; const ok: number = n; }
const [first] = new Numbers();
const bad: string = first;
class NoNext { [Symbol.iterator]() { return this; } }
for (const n of new NoNext()) {}
for (const n of new NoNext()) {}
class Invalid {
    [Symbol.iterator]() { return this; }
    next() { return { done: false }; }
    return = 0;
    throw = false;
}
for (const n of new Invalid()) {}
class NeedsInput {
    [Symbol.iterator]() { return this; }
    next(n: string) { return { value: 1 }; }
}
for (const n of new NeedsInput()) {}
const spread = [...new NeedsInput()];
const [value] = new NeedsInput();
"""),
    "loop_iterator_values": strict_project("""\
var target: string;
for (target of [0, ""].values()) {}
for (target of [true].keys()) {}
for (target of [true].entries()) {}
for (target of [1][Symbol.iterator]()) {}
for (target of new Set([true]).values()) {}
function pairs(input: string[]) {
  for (let [i, value] of input.entries()) {
    let key: string = i;
    let n: number = value;
  }
}
"""),
    "loop_object_writes": strict_project("""\
var x: string, y: number;
var rows = [{ x: "", y: true }];
enum E { x }
for ({ x, y: y = E.x } of rows) {}
for ({ x, y = E.x } of rows) {}
for ({ x, y } of [{x: "", y: 1}, {x: 2, y: 1}]) {}
for (let { y: value } of rows) { let n: number = value; }
for (let { y = 0 } of rows) { let n: number = y; }
"""),
    "loop_binding_inference": strict_project("""\
for (var x of x) {}
for (let y of y) {}
for (let k in k) {}
for (let item of [item]) {}
for (const item of [() => item]) {}
for (let item of []) { item = "unexpected"; }
function assignments() {
  value;
  for (var value of [0]) { value; }
  value;
  var other: string;
  for (var other of [1]) {}
}
"""),
    "loop_binding_conflicts": strict_project("""\
for (let x of [1]) { var x; }
for (let y in {}) { var y = 1; }
for (let [a, a] of [[]]) {}
function local() {
  for (let n = 0; n < 2; n++) { var n; }
  for (const value of [1]) { let value = 0; }
}
"""),
    "undefined_callback_result_inline": strict_project("""\
declare function accept(cb: () => undefined): void;
const direct: () => undefined = () => {};
accept(() => { return; });
accept(function () {});
accept(() => { throw 1; });
accept((): void => {});
accept(() => { return accept(direct); });
"""),
    "undefined_callback_result_named": strict_project("""\
declare function accept(cb: () => undefined): void;
function empty() {}
function explicit(): void {}
function ok(): undefined {}
accept(empty);
accept(ok);
const wrong: () => undefined = explicit;
"""),
    "undefined_callback_result_stored": strict_project("""\
declare function accept(cb: () => undefined): void;
const stored = () => {};
const annotated: () => undefined = () => {};
accept(stored);
accept(annotated);
function local(stored: () => undefined) { accept(stored); }
"""),
    "undefined_callback_result_arity": strict_project("""\
declare function accept(cb: () => undefined): void;
accept((n: number) => {});
const other: () => number = () => {};
const valid: () => void = () => {};
"""),
    "undefined_callback_result_widening": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strictNullChecks":false,"noImplicitAny":true},"files":["main.ts"]}',
            "main.ts": """\
declare function accept(cb: () => undefined): void;
function task() { return undefined; }
function test() {
    const task: () => undefined = () => {};
    accept(task);
}
function shadow(undefined: number) { return undefined; }
function explicit(): undefined { return undefined; }
function absent() { return; }
function nullable() { return null; }
function discarded() { return void 0; }
""",
        },
    ),
    "implicit_return_paths": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"noImplicitReturns":true},"files":["main.ts"]}',
            "main.ts": """\
function partial(b: boolean) { if (b) return 1; }
function bare(b: boolean) { if (b) return 1; return; }
function ok(b: boolean): number | void { if (b) return 1; }
function generic<T>(x: T) { if (x) return x; }
const handlers = { get(b: boolean) { if (b) return 1; } };
const callback = (b: boolean) => { if (b) return 1; };
async function task(b: boolean): Promise<number> { if (b) return 1; }
""",
        },
    ),
    "assertion_discriminant_module": strict_project("""\
interface Cat { kind: "cat"; meow: true }
interface Dog { kind: "dog"; bark: true }
type Animal = Cat | Dog;
declare function equal<T>(value: any, tag: T): asserts value is T;
const animal = { kind: "cat", meow: true } as Animal | undefined;
equal(animal?.kind, "cat" as const);
animal.meow;
animal.bark;
"""),
    "assertion_discriminant_optional_parameter": strict_project("""\
interface A { kind: "a"; left: true }
interface B { kind: "b"; right: true }
type Item = A | B;
declare function equal<T>(value: any, tag: T): asserts value is T;
function read(item: Item | undefined) {
    equal(item?.kind, "a");
    item.left;
    item.right;
}
"""),
    "assertion_discriminant_direct": strict_project("""\
interface A { kind: "a"; left: true }
interface B { kind: "b"; right: true }
declare function equal<T>(value: any, tag: T): asserts value is T;
function read(item: A | null | B | undefined) {
    equal(item?.["kind"], "b" as const);
    item.right;
    item.left;
}
"""),
    "assertion_discriminant_inline": strict_project("""\
type Item = { kind: "a"; left: true } | { kind: "b"; right: true };
declare function equal<T>(value: unknown, tag: T): asserts value is T;
function read(item: Item | undefined) {
    equal(item?.kind, "a" as const);
    item.left;
    item.right;
}
"""),
    "assertion_discriminant_reversed": strict_project("""\
interface A { kind: 1; left: true }
interface B { kind: 2; right: true }
declare function expectTag<T>(tag: T, value: unknown): asserts value is T;
function read(item: A | B) {
    expectTag(2, item["kind"]);
    item.right;
    item.left;
}
"""),
    "assertion_discriminant_wide": strict_project("""\
interface A { kind: "a"; left: true }
interface B { kind: "b"; right: true }
type Item = A | B;
declare function equal<T>(value: any, tag: T): asserts value is T;
function read(item: Item) {
    equal<string>(item.kind, "a" as const);
    item.left;
}
"""),
    "assertion_discriminant_wrapped_parameter": strict_project("""\
interface A { kind: "a"; left: true }
interface B { kind: "b"; right: true }
type Item = A | B;
declare const T: string;
declare function byValue<T>(value: any, tag: typeof T): asserts value is T;
declare function byKey<T>(value: any, tag: keyof T): asserts value is T;
function read(item: Item, other: Item) {
    byValue(item.kind, "a" as const);
    item.left;
    byKey(other.kind, "b" as const);
    other.right;
}
"""),
    "predicate_optional_chain_receivers": strict_project("""\
declare function requireValue<T>(x: T): asserts x is NonNullable<T>;
declare function hasValue<T>(x: T): x is NonNullable<T>;
function check(o: { foo?: string } | undefined) {
  if (!!true) {
    requireValue(o?.foo);
    const valid: string = o.foo;
    const invalid: number = o.foo;
  }
  o.foo;
  if (hasValue(o?.foo)) o.foo;
  o.foo;
}
"""),
    "unreachable_statement_runs": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"allowUnreachableCode":false},"files":["main.ts"]}',
            "main.ts": """\
declare function stopNow(): never;
namespace Debug { export declare function panic(): never; }
function namespaced() { ((Debug).panic)(); return 1; }
function required(fail: () => never) { fail?.(); return 1; }
function optional(fail?: () => never) { fail?.(); return 1; }
function local() { function die(): never { throw 1; } die(); return 1; }
function grouped() { (stopNow()); return 1; }
function sequence() { stopNow(), 1; return 1; }
function guarded(value: string | undefined, fail: () => never) {
  if (!value) fail();
  value.length;
}
interface Services { panic(): never }
function service(s: Readonly<Services>): number { s.panic(); }
class Base { fail(): never { throw 0; } }
class Child extends Base {
  fail(): never { super.fail(); }
  run() { this.fail(); return 1; }
}
function run(x: number) {
  switch (x) {
    case 1: return;
      x++;
      x++;
    default: break;
  }
  if (false) { x++; x++; }
  if (!true) x++;
  if ((false)) x++;
  stopNow();
  var hoisted;
  let a = 1;
  let b = 2;
  function nested() { return; x++; }
  x++;
}
throw 0;
const first = 1;
const second = 2;
""",
        },
    ),
    "switch_case_and_label_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"extends":"./base","compilerOptions":{"strict":true},"files":["main.ts"]}',
            "base.json": '{"compilerOptions":{"allowUnusedLabels":false,"noFallthroughCasesInSwitch":true}}',
            "main.ts": """\
declare function fail(): never;
function run(x: number) {
  outer: while (x > 0) {
    unused: switch (x) {
      case 0: fail();
      case 1:
      case 2: x++;
      case 3: break outer;
      default: return;
    }
  }
}
""",
        },
    ),
    "class_generic_owner_namespace": strict_project("""\
class Box<T> {}
namespace Box {
    class Inner<U extends T> {
        value!: U;
        id!: string;
        read(input: U): U { return input; }
    }
}
"""),
    "class_generic_owner_defaults": strict_project("""\
class Box<T extends Missing = Missing> {
    item!: T;
    constructor(public value: T) {}
    read<U extends T>(input: U): T { return input; }
}
"""),
    "class_generic_owner_method": strict_project("""\
class Box<T> {
    item!: T;
    static invalid: T;
    method<U extends Missing>(input: U) {}
    other<V = Missing>(input: V) {}
}
"""),
    "class_type_parameters_in_static_members": strict_project("""\
class Box<T> {
  static item: T = 1;
  static local() { type T = string; const value: T = "ok"; }
  static invalidReturn(): T { return 1; }
  static make<U extends T>(arg: U): T { return arg; }
  static shadow<T>(arg: T): T { return arg; }
  static mapper = (arg: T) => arg;
  static identity = <T>(arg: T) => arg;
  read(arg: T): T { return arg; }
}
class Table<T> { static [key: string]: T; }
"""),
    "guarded_generic_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "result.ts": """\
interface Success<T> { kind: "ok"; value: T }
interface Failure { kind: "error"; error: string }
export type Result<T> = Success<T> | Failure;
""",
            "main.ts": """\
import { Result } from "./result";
type Payload = { items: ReadonlyArray<{ id: string }> };
function guarded(input: { result: Result<Payload> }) {
  if (input.result.kind === "error") return;
  input.result.value.items.map(item => { const bad: number = item.id; });
}
function nested(r: Result<Payload> | { kind: "pending" }) {
  if (r.kind === "ok") r.value.items.map(item => { const bad: number = item.id; });
}
function inline(r: import("./result").Result<Payload>) {
  if (r.kind === "ok") r.value.items.map(item => { const bad: number = item.id; });
}
""",
        },
    ),
    "labels_and_block_modules": strict_project("""\
loop: while (true) break loop;
label: const x = 1;
label: namespace Inner { export interface I {} }
{
  import { x as y } from "pkg";
  export * from "other";
  declare module "ambient" {}
  export default x;
}
"""),
    "computed_comma_expression": strict_project("""\
const object = { [0, 1]: true, [(0, 2)]: false };
class Container { [0, 1] = 1; [0, 2]() {} }
"""),
    "recover_unary_operands": strict_project("""\
var a = 1 delete ;
var b = ~[1, 2], "";
var c = typeof ;
var d = -;
"""),
    "recover_member_and_expression_errors": strict_project("""\
enum E { a: 1, b: 2 = 3, c; d }
namespace M { private y = 1; }
function* gen() { <number> (yield 0); <number> yield 0; }
class C extends void {}
switch (1) {
  case : 1 +
  case 2: 2 +
  default: break;
}
"""),
    "exact_optional_member_writes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"exactOptionalPropertyTypes":true},"files":["main.ts"]}',
            "main.ts": """\
function arrays(obj: { values?: string[]; required: string[] }, other: number[]) {
  obj.values = undefined;
  obj.required = obj.values;
  obj.values = other;
  if ("values" in obj) obj.values = obj.values;
  else obj.values = obj.values;
}
function update(obj: { a?: string; b?: string | undefined },
                partial: Partial<{ a: string; b: string | undefined }>) {
  obj.a = undefined;
  obj.b = undefined;
  partial.a = "ok";
  partial.b = "ok";
  partial.a = undefined;
  partial.b = undefined;
}
function copy(obj: { title?: string | null; subtitle?: string | undefined }) {
  obj.title = obj.title;
  if ('title' in obj) {
    obj.title.length;
    obj.title = obj.title;
  } else {
    obj.title.length;
    obj.title = obj.title;
  }
  if (obj.hasOwnProperty('subtitle')) {
    obj.subtitle.length;
    obj.subtitle = obj.subtitle;
  }
}
""",
        },
    ),
    "partial_receiver_flow": strict_project("""\
interface Data { rows: { amount: number }[]; title: string; }
function check(p: Partial<Data>) {
  p.rows.map(row => row.amount);
  p.rows?.map(row => { const wrong: string = row.amount; });
  const title: string = p.title;
  if (!p.rows) return;
  p.rows.map(row => row.amount);
}
"""),
    "nullable_imported_property_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "models.ts": "export interface Provider { models: { name: string }[]; driver: string }\n",
            "main.ts": """\
import type { Provider } from './models';
function check(input: { provider?: Pick<Provider, "driver" | "models"> | null | undefined },
               partial: Partial<Provider>, nested: { provider: Partial<Provider> }) {
  input.provider?.models.find(model => { const bad: number = model.name; return false; });
  partial.models?.map(model => { const bad: boolean = model.name; });
  nested.provider.models?.map(model => { const ok: string = model.name; });
}
""",
        },
    ),
    "callable_import_array_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
interface Row { name: string }
export declare const rows: (id: number) => Row[];
export declare const store: <T>() => { values: () => T[] };
export declare const fetchRows: { (): Promise<Row[]>; (key: number): Row[] };
export declare const pick: { (key: 'strings'): string[]; (key: 'numbers'): number[] };
export declare const loose: (id: number) => any;
""",
            "main.ts": """\
import * as api from './service';
import { rows, fetchRows, loose } from './service';
async function run() {
  rows(1).map(row => { const wrong: number = row.name; });
  api.rows(2).map(row => { const ok: string = row.name; });
  api.store<{name:string}>().values().map(row => { const wrong: number = row.name; });
  fetchRows(3).map(row => { const wrong: number = row.name; });
  (await fetchRows()).map(row => { const wrong: number = row.name; });
  api.pick("numbers").map(n => { const wrong: string = n; });
  loose(4).map(row => row.name);
}
""",
        },
    ),
    "inherited_type_substitutions": strict_project("""\
interface A<T> { value: T; }
interface B<S> extends A<S> {}
interface Compatible extends B<string>, A<string> {}
interface Different extends B<string>, B<number> {}
interface Generic<T, U> extends A<T>, B<U> {}
interface Override extends B<string> { value: number }
interface Invalid<T> extends A<T> { value: string }
interface First { [Symbol.toStringTag](): { data: string } }
interface Second { [Symbol.toStringTag](): { data: number } }
interface Mixed extends First, Second {}
"""),
    "inherited_member_visibility": strict_project("""\
class Base<T> { private value!: T; }
class Other { private value!: number; }
class Child extends Base<number> {}
interface Shared extends Base<number>, Child {}
interface Conflict extends Base<number>, Other {}
interface Exposed<T> extends Base<T> { value: T; }
class Family { protected key = 1; }
interface PublicKey extends Family { key: number; }
"""),
    "inherited_member_identity": strict_project("""\
interface Box<T> { value: T }
interface StringBox extends Box<string> { value: number }
interface Both extends Box<string>, Box<number> {}
interface A { f(x: any): any; same(x: number): string; }
interface B { f<T>(x: T): T; same(y: number): string; }
interface Combined extends A {}
interface Combined extends B {}
interface Override extends Box<number>, Box<string> { value: never }
"""),
    "invalid_grouped_parameters": strict_project("""\
var f = (a, (b, c)) => a + b + c;
var g = ((x), y) => x + y;
var h = (x): => {};
"""),
    "missing_variable_separators": strict_project("""\
let x: a is boolean;
function f() { let a = 1 b = 2; }
class C { [a]: number = 0
          [b]: number }
"""),
    "invalid_import_assignment": strict_project("import Foo From './foo';\n"),
    "invalid_qualified_import_call": strict_project("import foo = module('foo');\n"),
    "empty_generic_arguments": strict_project("""\
class Box<T> {}
let value: Box<>;
type Numbers = Array<>;
declare function echo<T>(x: T): T;
echo<>(123);
new Box<>();
"""),
    "statement_separator_recovery": strict_project("""\
class Example {
  [key: string]: number public count: number;
  constructor() { this.x: number; this.y: string; }
}
obj.method() {}
"""),
    "missing_type_parameter_closer": strict_project("function f<T extends Array<string>(x: T) {}\n"),
    "declared_pipe_reader": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
export interface Box<A> {
 readonly value:A;
 pipe<B,C>(one:(a:this)=>B, two:(b:B)=>C):C;
}
export interface Maybe<T> { readonly item?:T }
export declare function text(): Box<string>;
export declare const optional:<A>(self:Box<A>)=>Box<Maybe<A>>;
export declare const map:<A,B>(f:(a:A)=>B)=>(self:Box<A>)=>Box<B>;
export declare const read:<A>(self:Maybe<A>)=>A|undefined;
""",
            "main.ts": """\
import * as B from "./service";
declare const m: B.Maybe<string>;
(B.read(m) ?? "").split(",").map(s => { const n:number=s; return s; });
B.text().pipe(B.optional, B.map(v => {
 const pieces = (B.read(v) ?? "").split(",");
 return pieces.map(s => { const n:number=s; return s; });
}));
declare const loose: B.Maybe<any>;
(B.read(loose) ?? "").split(",").map(s => s);
""",
        },
    ),
    "keyword_declaration_recovery": strict_project("""\
interface number {}
interface void {}
type void = string;
"""),
    "speculative_shift_type_parameters": strict_project("""\
let number = 1;
let value = 5 << number;
let other = 3 << false;
"""),
    "predefined_type_names": strict_project("""\
interface number {}
type object = {};
class boolean {}
enum bigint { First }
function f<unknown>() {}
function inner() { class string {} interface symbol {} type never = any; }
interface unique {}
namespace any { export const value = 1; }
"""),
    "nonconstructable_builtins": strict_project("""\
new Symbol();
new BigInt("2");
new Symbol.for("token");
new parseInt("123");
new Math.max(0, 1);
new String("ok");
function shadow(Symbol: new () => object) { return new Symbol(); }
"""),
    "symbol_operator_types": strict_project("""\
let key = Symbol.for("name");
const first = Symbol();
const second = Symbol();
key * 2;
1 / key;
key << key;
key--;
key *= key;
key += "x";
key > 2;
key + 1;
key === 1;
first === second;
first === first;
first === key;
key in {};
"prop" in key;
delete Symbol.iterator;
function update(s: symbol) { return +s; }
function shadow(Symbol: () => number) { return Symbol() * 3; }
"""),
    "symbol_assignment_identity": strict_project("""\
const key = Symbol("key");
const copied: string = key;
const registered: string = Symbol.for("name");
const wrong: unique symbol = 42;
const valid: unique symbol = Symbol();
const different: unique symbol = valid;
let widened: string = Symbol();
function make(): string { return Symbol(); }
function shadow(Symbol: () => string) { const text: string = Symbol(); }
"""),
    "computed_key_initialization": strict_project("""\
class Unset { x: string; [this.x] = 1; }
class Later { [this.x] = 1; x = 1; }
class Flag { static x = true; static [this.x] = 1; }
class Optional { x?: string; [this.x] = 1; }
class Static { static x!: string; static [this.x] = 1; }
class Method { [this.x]() {} x = 1; }
declare class Ambient { value!: number; }
function local() { class Inner { x: unique symbol; [this.x] = 1; } }
"""),
    "computed_field_initialization": strict_project("""\
const key = Symbol();
class Initialized {
    [key]: number;
    ["name"]: string;
    constructor() { this[key] = 1; this.name = "ok"; }
}
class Unset {
    [Symbol.iterator]: string;
    [Symbol.for("s")]: number;
    [1 + 2] = 1;
    [key]?: string;
}
function local() { class Inner { [key]; [Symbol()]: boolean; } }
var constructorAlias = Symbol;
const obj = { [constructorAlias]: 0 };
class Unresolved { [key]: Missing; [Symbol.iterator]: Missing[]; }
namespace Keys { export const id = Symbol(); }
class Qualified { [Keys.id]: number; constructor() { this[Keys.id] = 1; } }
"""),
    "computed_overload_names": strict_project("""\
declare const key: unique symbol;
declare const dynamicKey: symbol;
class Methods {
    ["ok"](): void;
    ok() {}
    [key](): void;
    [Symbol.iterator]() {}
    [dynamicKey](): void;
}
class Mixed {
    [Symbol.iterator](): void;
    static [Symbol.iterator](): void;
    [Symbol.iterator]() {}
}
class MissingConstructor { constructor(); run() {} }
class MissingMethod { run(): void; constructor() {} }
function first(): void;
function second() {}
"""),
    "symbol_constructor_properties": strict_project("""\
Symbol.iteratr;
Symbol.metadata;
Symbol.asyncDispose;
class WithKey { [Symbol.bad]: number; }
interface Keys { [Symbol.keyFor]: string; [Symbol.iterator](): void; }
type Other = { [Symbol.prototype]: number; [Symbol.noSuchKey]: boolean };
function shadow(Symbol: { bad: string }) { return Symbol.bad; }
"""),
    "augment_symbol_constructor": strict_project("""\
interface SymbolConstructor { readonly extra: unique symbol; }
interface Keys { [Symbol.extra]: string; }
Symbol.extra;
Symbol.bad;
"""),
    "repeated_computed_declarations": strict_project("""\
interface Repeated {
    [Symbol.iterator]: number;
    [Symbol.iterator]?: string;
}
interface Overloads {
    [Symbol.iterator](n: number): string;
    [Symbol.iterator](s: string): number;
}
class Methods {
    [Symbol.toPrimitive]() {}
    [Symbol.toPrimitive]() {}
}
class Fields { ["id"]: string; ["id"]: string; }
"""),
    "repeated_field_types": strict_project("""\
const key = Symbol();
declare let dynamicKey: string;
class Fields {
    [key]!: string;
    [key]!: number;
    [dynamicKey]!: string;
    [dynamicKey]!: number;
    name: string;
    readonly name?: number;
    count = 1;
    count = "many";
}
class Access { get size() { return 1; } size: string; }
"""),
    "missing_literal_method_body": strict_project("""\
const obj = { method(x = 1), method(x = 2) {} };
"""),
    "repeated_object_literal_keys": strict_project("""\
const tag = "title";
const key = Symbol();
const numeric = { 1: true, [+1]: false, "1": 3 };
const strings = { value: 1, [`value`]: 2 };
const repeated = { title: 0, [tag]: 1, [key]: 2, [key]: 3 };
const symbols = { [Symbol.iterator]: 0, iterator: 1, [Symbol.iterator]: 2 };
const dynamicKeys = { [Symbol()]: 1, [Symbol()]: 2 };
const methods = { read() {}, read() {} };
const pair = { get count() { return 0; }, set count(v: number) {} };
const conflict = { get size() { return 1; }, get size() { return 2; } };
const mixed = { value: 1, get value() { return 2; } };
"""),
    "unique_symbol_declarations": strict_project("""\
declare const invalid: unique number;
declare const ok: unique symbol;
declare let mutable: unique symbol;
declare var another: (unique symbol);
type Alias = unique symbol;
interface Keys { readonly ok: unique symbol; wrong: unique symbol; }
type Other = { readonly ok: unique symbol; wrong: unique symbol };
declare class Fields {
  static readonly ok: unique symbol;
  readonly instance: unique symbol;
  static mutable: unique symbol;
  static readonly union: unique symbol | undefined;
}
declare function invalid(value: unique symbol): unique symbol;
function local() { let key: unique symbol = Symbol(); }
"""),
    "class_and_enum_declaration_order": strict_project("""\
new Later();
class Child extends Later {}
class Reader {
  static value = Later;
  deferred = Later;
}
const first = Status.Ready;
const read = () => Status.Ready;
class Keyed { [LaterKey.key] = 1; }
class LaterKey { static readonly key = "name"; }
class OwnKey { static key = "name"; [this.key] = 1; }
class MethodKey { static key() {} [MethodKey.key] = 1; }
class Later {}
enum Status { Ready }
function nested() { new Inner(); class Inner {} }
class CycleA extends CycleB {}
class CycleB extends CycleA {}
class Outside extends CycleA {}
function indirect() { class A extends B {} class B extends A {} }
"""),
    "deferred_nullish_receiver": strict_project("""\
interface Item { entries: string[] }
function capture(input: Item) {
  let current: Item | null = null;
  const set = () => { current = input; };
  set();
  current?.entries.map(x => x);
  current = input;
  current?.entries.map(x => { const wrong: number = x; });
  let second: Item | null = null;
  (() => { second = input; })();
  second?.entries.map(x => x);
}
function copy(input: Item | null) {
  let current: typeof input = null;
  current = input;
  current?.entries.map(x => { const wrong: number = x; });
}
"""),
    "namespace_factory_parameter_array": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "index.ts": 'export * as Factory from "./factory";\n',
            "factory.ts": """\
export interface Provider<S, K, A> { new (_: never): Provider.Value<K, A> }
export declare namespace Provider { interface Value<K, A> { key: K; service: A; } }
export declare const create: {
  <A>(id: string): A;
  <S, A>(): <K extends string>(key: K) => Provider<S, K, A>;
};
""",
            "main.ts": """\
import { Factory } from "./index";
interface Shape { send: (input: { entries: ReadonlyArray<{ id: string }> }) => void }
class Channel extends Factory.create<Channel, Shape>()("channel") {}
function collect(input: Parameters<Channel["service"]["send"]>[0] | null) {
  const entries = input?.entries ?? [];
  entries.map(entry => { const wrong: number = entry.id; });
}
""",
        },
    ),
    "indexed_parameter_array_fallback": strict_project("""\
interface Input { events: ReadonlyArray<{ type: string }> }
interface Shape { commit: (input: Input) => void }
declare function make<A>(): (key: string) => new () => { Service: A };
class Sink extends make<Shape>()("sink") {}
function read(input: Parameters<Sink["Service"]["commit"]>[0] | null) {
  const events = input?.events ?? [];
  const filtered = events.filter(event => event.type !== "");
  filtered.slice(0, 2).map(event => { const wrong: number = event.type; });
}
"""),
    "nullable_result_member_write": strict_project("""\
interface Mode { current: string; previous?: string; }
declare function read(): Mode | undefined;
function select() {
  let id: string | undefined;
  const result = read();
  const events: Array<{ id: string }> = [];
  if (result) {
    id = result.current;
    events.push({ id });
    id = result.previous;
    events.push({ id });
  }
}
"""),
    "local_class_constructor_callback_context": strict_project("""\
const observers: Array<{ notify: (visible: boolean) => void }> = [];
class Base {}
const Observer = class Local extends Base {
  constructor(public value: number) {
    super();
    observers.push({ notify: visible => { const check: string = visible; } });
  }
  self(other: Local) { return other; }
  static child = class { parent() { return new Local(1); } };
};
"""),
    "nested_class_receiver_scope": strict_project("""\
class Outer {
  static key = "name";
  static inner = class Inner {
    [this.key] = 1;
    field = this.key;
    method() { return this.key; }
    arrow = () => this.field;
  };
  static another = class { field = super.key; };
}
"""),
    "decorated_static_initializer_this": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"experimentalDecorators":true,"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "main.ts": """\
declare const decorate: any;
@decorate
class Example {
  static value = 1;
  static direct = this.value;
  static arrow = () => this.value;
  static regular = function() { return this.value; };
  static method() { return this.value; }
  static { this.value; }
}
""",
        },
    ),
    "object_assign_type_parameter_inherited": strict_project("""\
type Update<A, B> = Omit<A, keyof B> & B;
class StorageBase<Item> { constructor(public current: Item) {} }
class Store<T> extends StorageBase<T> {
    change() {
        const updated: Update<T, { count: number }> = Object.assign(this.current, { count: 1 });
        return updated;
    }
}
class Concrete extends StorageBase<{ count: number }> {
    change() { return Object.assign(this.current, { count: 1 }); }
}
"""),
    "object_assign_type_parameter_function": strict_project("""\
type Replace<Source, Changes> = Omit<Source, keyof Changes> & Changes;
function rename<Value>(input: Value) {
    const update: Replace<Value, { name: string }> = Object.assign(input, { name: "new" });
    if (input != null) Object.assign(input, { ok: true });
    return update;
}
function valid<T extends object>(target: T) { Object.assign(target, { ok: true }); }
"""),
    "object_assign_type_parameter_receiver": strict_project("""\
class Container<T> {
    constructor(public data: T) {}
    replace(this: { data: object }) { Object.assign(this.data, { done: true }); }
    merge(this: this) { Object.assign((this.data), { done: true }); }
    update() { Object.assign(this?.data, { done: true }); }
}
"""),
    "object_assign_type_parameter_shadow": strict_project("""\
export {};
const Object = { assign<T, U>(target: T, changes: U) { return changes; } };
function write<T>(input: T) { Object.assign(input, { valid: true }); }
"""),
    "object_assign_type_parameter_scopes": strict_project("""\
type Update<A, B> = Omit<A, keyof B> & B;
function write<T>(input: T) {
    type Update<A, B> = B;
    const changed: Update<T, { count: number }> = Object.assign(input, { count: 1 });
}
namespace Local {
    const Object = { assign(target: any, changes: any) { return changes; } };
    export function write<T>(input: T) { Object.assign(input, { count: 1 }); }
}
"""),
    "object_assign_type_parameter_augmented": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","globals.d.ts"]}',
            "globals.d.ts": "interface ObjectConstructor { assign<T, U>(target: T, source: U): U }\n",
            "main.ts": "function write<T>(input: T) { Object.assign(input, { ok: true }); }\n",
        },
    ),
    "nullable_object_assignment": strict_project("""\
interface Thing { value: number; next?: Thing; }
function use(input: Thing | null) {}
function withDefault(input: Thing = { value: 1 }) {}
function update(a: Thing | null, b: Thing | undefined, c?: Thing) {
  use(b);
  use(b.next);
  withDefault(b);
  a &&= a.next;
  a ??= b;
  c = a;
  if (b) { a = b; const x: Thing = b.next; }
}
"""),
    "logical_assignment_call_and_array_flow": strict_project("""\
interface Thing { value: number; next?: Thing; }
function update(a?: Thing, b?: Thing) {
  if (a) { (a &&= { value: 1 }).value; a.value; }
  if (a &&= a.next) a.value;
  if (a &&= b) b.value;
  if (a ||= b) b.value;
}
function fallback(a?: Thing) { (a ||= a.next).value; (a ??= a?.next).value; }
function calls(f?: (n: number) => void) {
  f &&= n => n;
  f(1);
  f ??= n => { const wrong: boolean = n; };
  f(1);
}
function lists(a: number[] | undefined, b: number[] | undefined) {
  (a &&= b &&= []).push(100);
  (a ??= []).push("bad");
}
function both(f: (() => number) | null | undefined) { f(); f?.(); }
"""),
    "arrow_return_nullish_and_const_tuple": strict_project("""\
const missing = () => null;
const read = (input?: string) => input ?? "fallback";
const keys = () => ["a", "b"] as const;
const bad: number = read();
const good: string = read("value");
keys().map(k => { const wrong: number = k; });
missing().value;
"""),
    "literal_returns_in_assignment_context": strict_project("""\
function rows() { return ["a", "b"]; }
const api = {
    ids() { return [1, 2]; },
    item: () => ({ label: "ok" }),
    fetch: async () => "ready",
};
const names: string[] = rows();
const ids: number[] = rows();
const value: boolean = api.item();
const list: number[] = api.item();
declare function numbers(input: number[]): void;
numbers(api.item());
const bad: number = api.item().label;
api.item().labl;
api.fetch().split(",");
const sized = () => ({ length: 1 });
const readonlyList: readonly string[] = sized();
const text: string = api.fetch();
api.ids().map(id => { const bad: boolean = id; });
declare function take(n: number): void;
take(api.ids());
"""),
    "object_literal_method_arguments_and_results": strict_project("""\
const readers = {
    text: () => "a,b",
    count(x: number) { return x; },
    copy<T>(value: T) { return value; },
};
const invalid: number = readers.text();
const ok: boolean = readers.copy(false);
const wrong: string = readers.count("x");
readers.text(1);
readers.text().split(",").map(s => { const bad: number = s; });
"""),
    "generic_primitive_return_inference": strict_project("""\
declare function id<T>(value: T): T;
declare function read<T>(input: { value: T }): T | undefined;
declare const service: { get<T>(value: T): T | null };
class Box { copy<T>(input: T) { return input; } }
const valid: number = id(1);
const invalid: string = id(1);
const copy: boolean = new Box().copy("text");
const result: string = read({ value: "a,b" });
const missing: string = service.get("text");
(read({ value: "a,b" }) ?? "").split(",").map(s => { const wrong: number = s; });
"""),
    "string_lookup_callback_context": strict_project("""\
declare function identity<T>(input: T): T;
function read(headers: Headers, url: URL, request: Request, response: Response,
              values: { [name: string]: string }, key: string) {
    const direct: string = headers.get("accept");
    const value = request.headers.get(key);
    value.split(",").map(part => part.trim());
    (url.searchParams.get(key) ?? "").split("/").map(part => { const bad: boolean = part; });
    response.headers.get(key)?.split(",").filter(part => part.length);
    values[key].split(",").map(part => { const bad: number = part; });
    identity("a,b").split(",").forEach(part => { const bad: number = part; });
}
"""),
    "named_union_property_guards": strict_project("""\
class One { readonly kind = "one"; value = 1; label = "One"; }
interface Two { kind: "two"; count: number; label: string; }
function inspect(x: One | Two) {
    x.value;
    x.labl;
    if ("value" in x) { x.value; x.count; }
    else { x.count; x.value; }
    return x.kind === "one" ? x.count : x.value;
}
function classify(x: One | Two) {
    switch (x.kind) {
        case "one": return x.count;
        case "two": return x.value;
    }
}
"""),
    "class_union_switch_discriminants": strict_project("""\
class One { readonly kind = "one"; value = 1; }
class Two { constructor(readonly kind: "two") {} }
class Three { get kind(): "three" { return "three"; } }
class Dynamic { kind = "one"; }
function complete(x: One | Two | Three): number {
    switch (x.kind) {
        case "one": return x.value;
        case "two": return 2;
        case "three": return 3;
    }
}
function partial(x: One | Two): number {
    switch (x.kind) { case "one": return 1; }
}
function mutable(x: Dynamic | Two): number {
    switch (x.kind) { case "one": return 1; case "two": return 2; }
}
"""),
    "promised_callback_pipeline": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts","io.d.ts"]}',
            "io.d.ts": """\
declare module "io" {
    export interface Row { name: string }
    export function list(): Promise<Row[]>;
    export function list(ids: true): Promise<number[]>;
}
""",
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A>(this: S, stage: (self: S) => A): A;
}
export interface Job<A> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
}
export declare const run: <A>(fn: () => PromiseLike<A>) => Job<A>;
export declare const transform: {
    <A, B>(fn: (value: A) => B): (self: Job<A>) => Job<B>;
    <A, B>(self: Job<A>, fn: (value: A) => B): Job<B>;
};
""",
            "main.ts": """\
import { list } from "io";
import { run, transform } from "./api";
run(() => list()).pipe(transform(rows => rows.map(row => { const bad: number = row.name; })));
run(() => list(true)).pipe(transform(ids => ids.map(id => { const bad: string = id; })));
run(() => Promise.resolve(["x"])).pipe(transform(xs => xs.map(x => { const bad: number = x; })));
run(() => Promise.resolve(null as any)).pipe(transform(xs => xs.map(x => x)));
""",
        },
    ),
    "ambient_imported_overload_records": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts","io.d.ts","records.d.ts"]}',
            "records.d.ts": """\
declare module "records" {
    export interface Options { all?: boolean }
    export interface One extends Options { all?: false | undefined }
    export interface Many extends Options { all: true }
    export interface Row { name: string; id: number }
    export class Entry<T = string> { readonly key: T }
}
""",
            "io.d.ts": """\
declare module "io" {
    import { One, Many, Options, Row as Item, Entry } from "records";
    export function read(path: string, options?: One): Promise<Item>;
    export function read(path: string, options: Many): Promise<Item[]>;
    export function read(path: string, options: Options): Promise<Item | Item[]>;
    export function list(path: string): Promise<Entry[]>;
    export function list(path: string, binary: true): Promise<Entry<number>[]>;
}
""",
            "main.ts": """\
import * as io from "io";
async function check(path: string) {
    const single = await io.read(path);
    const bad: number = single.name;
    const ok: number = (await io.read(path, { all: false })).id;
    (await io.read(path, { all: true })).map(row => {
        const bad: number = row.name;
        const wrong: string = row.id;
    });
    (await io.list(path)).map(entry => { const bad: number = entry.key; });
    (await io.list(path, true)).map(entry => { const bad: string = entry.key; });
}
""",
        },
    ),
    "awaited_ambient_overload_arrays": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts","io.d.ts"]}',
            "io.d.ts": """\
declare module "io" {
    export function read(path: string, options?: { binary?: false }): Promise<string[]>;
    export function read(path: string, options: { binary: true }): Promise<number[]>;
    export function read(path: string, options: { raw: true }): Promise<any>;
}
""",
            "main.ts": """\
import * as io from "io";
async function read(path: string) {
    (await io.read(path)).map(name => { const bad: number = name; });
    const data = await io.read(path, { binary: true });
    data.filter(byte => { const bad: string = byte; return true; });
    (await io.read(path, { raw: true })).map(untyped => untyped);
    io.read(path).then(rows => rows.map(row => { const bad: number = row; }));
    io.read(path, { binary: true }).then(bytes => bytes.filter(byte => { const bad: string = byte; return true; }));
}
""",
        },
    ),
    "ambient_overload_alias_options_and_fallbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","io.d.ts"]}',
            "io.d.ts": """\
type TextFormat = "utf8" | "ascii";
declare module "io" {
    type Raw = "binary";
    export function read(path: string, options?: { format?: null } | null): Uint8Array;
    export function read(path: string, options: { format: Raw } | Raw): Uint8Array;
    export function read(path: string, options: { format: TextFormat } | TextFormat): string;
    export function read(path: string, options?: Raw | TextFormat | { format?: Raw | TextFormat }): Uint8Array | string;
}
""",
            "main.ts": """\
import { read } from "io";
read("a").map(byte => { const bad: string = byte; return byte; });
read("a", "binary").map(byte => { const bad: string = byte; return byte; });
const text: number = read("a", "utf8");
read("a", { format: "ascii" }).split(",").map(s => { const bad: number = s; });
read("a", { format: "binary" }).map(byte => { const ok: number = byte; return byte; });
""",
        },
    ),
    "conditional_generic_callback_members": strict_project("""\
interface Group { entries: string[] }
type Metadata<T> = T extends undefined ? { metadata?: undefined } : { metadata: T };
type Row<T> = { line: number } & Metadata<T>;
declare const rows: ReadonlyArray<Row<Group>>;
rows.map(row => row.metadata.entries.map(entry => { const bad: number = entry; }));
type Choices<T> = T extends number ? { items: string[] } : { items: number[] };
declare const mixed: Choices<number | string>;
mixed.items.map(item => { const bad: string = item; });
declare const numbers: Choices<null>;
numbers.items.map(item => { const ok: number = item; });
"""),
    "data_view_buffer_and_array_assignments": strict_project("""\
const view = new DataView(new ArrayBuffer(8));
const bytes = new Uint8Array(8);
const raw: ArrayBuffer = bytes;
const shared: SharedArrayBuffer = view;
const either: ArrayBufferLike = view;
const typed: Uint8Array = view;
const data: DataView = bytes;
const values: readonly number[] = view;
new DataView(view);
new DataView(view.buffer);
"""),
    "typed_array_element_and_buffer_compatibility": strict_project("""\
let bytes = new Uint8Array(4);
bytes = new Int8Array(4);
const shared = new Uint8Array(new SharedArrayBuffer(4));
bytes = shared;
bytes = shared.slice();
declare const generic: Uint8Array;
const fixed: Uint8Array<ArrayBuffer> = generic;
const wrong: Int16Array = generic;
const ints: BigInt64Array = generic;
new DataView(generic);
new DataView(bytes.buffer);
"""),
    "typed_array_buffer_and_missing_array_members": strict_project("""\
declare const input: Uint8Array;
declare function accept(values: number[]): void;
accept(input);
const view: readonly number[] = input.subarray(1);
const copy: number[] = input.map(value => value + 1);
const other: number[] = Int16Array.of(1, 2);
const valid: number[] = Array.from(input);
"""),
    "array_method_arguments_and_results": strict_project("""\
const values: number[] = [1, 2];
values.splice(0, 1, "x");
values.splice("x", 1);
values.splice(1, undefined);
values.fill(1, 0, "end");
values.copyWithin(2);
values.includes("x");
values.slice(null);
values.at();
const head: number = values.shift();
const position: string = values.indexOf(1);
const joined: boolean = values.join("-");
[].splice(0, 3, 4, 5);
declare const fixed: readonly string[];
fixed.splice(1);
fixed.toSpliced(1, 0, "ok");
fixed.with(0, 1);
"""),
    "nullable_factory_array_members": strict_project("""\
function parts(path: string) {
    if (!path) return undefined;
    const segments: string[] = [];
    segments.push(path);
    return { segments };
}
const load = () => {
    if (Math.random()) return null;
    return { counts: [1, 2] };
};
function compare(path?: string) {
    const target = parts("root");
    const base = path ? parts(path) : undefined;
    if (!target || !base || !base.segments.every((part, i) => part === target.segments[i])) return;
    base.segments.map(part => { const wrong: number = part; });
    const row = path ? null : load();
    row?.counts.map(count => { const wrong: string = count; });
}
"""),
    "inferred_generic_array_returns": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"types":[],"strict":true,"target":"esnext"},"files":["main.ts"]}',
            "api.ts": """\
export function wrap<T>(x:T) {return [x];}
export function lines<T>(xs:ReadonlyArray<T>) {return xs.map(x=>String(x));}
export function clone<T>(xs:ReadonlyArray<T>) {return xs.map(x=>x);}
export function order<T extends {title:string}>(xs:ReadonlyArray<T>) {return clone(xs).toSorted((a,b)=>a.title.localeCompare(b.title));}
export const take = <T>(xs: T[]) => xs.filter(x=>true);
export function known<T>(x:T) {return [1,2,3];}
export function rows<T>(x:T) {return {items:["abc"]};}
export const flags = <T>(x:T) => [true,false];
""",
            "main.ts": """\
import {wrap,lines,clone,order,take,known,rows,flags} from "./api";
wrap(1).map(n=>{const x:string=n;});
lines([1,2]).forEach(s=>{const x:number=s;});
clone([1,2]).map(n=>{const x:boolean=n;});
order([{title:"hi"}]).map(item=>{const x:number=item.title;});
take(["a"]).some(s=>{const n:number=s;return true;});
known(1).map(n=>{const s:string=n;});
rows("a").items.map(s=>{const x:number=s;});
flags(3).filter(v=>{const n:number=v;return true;});
function local<T>(x:T){return [true];}
local(2).filter(v=>{const n:number=v;return true;});
clone(["a", "b"]).map(s => { const valid: string = s; const wrong: number = s; });
wrap<boolean>(true).forEach(b => { const wrong: number = b; });
""",
        },
    ),
    "tagged_handlers_on_service_methods": (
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
};
declare const Base: new <T extends object = {}>() => Error & { readonly kind: "missing" } & Readonly<T>;
export declare class Failure extends Base<{ path: string }> {}
export interface Reader { readonly read: (path: string) => Job<string, Failure>; }
export declare const service: Job<Reader, never>;
""",
            "main.ts": """\
import { Reader, service, recover } from "./api";
declare const local: Reader;
local.read("a").pipe(recover({ missing: e => { const bad: number = e.kind; return 1; } }));
function* read() {
    const reader = yield* service;
    yield* reader.read("b").pipe(recover({
        missing: e => {
            const good: string = e.kind;
            const bad: number = e.kind;
            const wrong: boolean = e.path;
            return 1;
        }
    }));
}
""",
        },
    ),
    "tagged_handlers_after_union_stage": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"types":[],"strict":true,"target":"es2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A, B>(this: S, first: (self: S) => A, second: (a: A) => B): B;
}
export interface Job<out A, out E> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
    readonly error: E;
}
export declare const recover: {
    <E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(cases: Cases): <A>(job: Job<A, E>) => Job<A, never>;
};
export interface Timeout { readonly kind: "expired"; readonly elapsed: number; }
export declare const limit: {
    (ms: number): <A, E>(self: Job<A, E>) => Job<A, E | Timeout>;
    <A, E>(self: Job<A, E>, ms: number): Job<A, E | Timeout>;
};
export declare function load(): Job<true, {kind: "missing"; path: string}>;
""",
            "main.ts": """\
import { load, limit, recover } from "./api";
load().pipe(limit(20), recover({
    missing: e => { const wrong: number = e.path; return 0; },
    expired: e => { const wrong: string = e.elapsed; return 0; }
}));
""",
        },
    ),
    "array_insertions": strict_project("""\
const numbers: number[] = [];
numbers.push(1, "bad", false);
numbers.unshift(...["a", "b"]);
const size: string = numbers.push(2);
const mixed = [5, "ok"];
mixed.unshift(true);
mixed.push("also ok", 2);
const growing = [];
growing.push(1);
growing.push("ok");
"""),
    "evolving_empty_array_reads": strict_project("""\
const items = [];
items.length;
items[0];
items.push(42);
const wrong: string = items[0];
const read = () => items;
function constrained<T extends number>() {
    const values = [];
    values as T;
}
"""),
    "evolving_array_branch_writes": strict_project("""\
function collect(flag: boolean) {
    const values = [];
    while (flag) {
        values.push(42);
        if (Math.random()) continue;
        values.unshift(7);
    }
    const wrong: string = values[0];
    return values;
}
let words = [];
words[0] = "hello";
words.map(word => { const bad: number = word; });
"""),
    "assertion_function_overlap": strict_project("""\
const a = (() => 1) as () => string;
const b = <{ (): number; (i: number): number; }> (function () { return "err"; });
const c = ((x: number) => x) as (s: string) => number;
const d = ((x: number) => x) as () => void;
const e = ((x: number) => x) as () => number;
const f = (() => "ok") as { (): string; (n: number): number; };
const g = (() => {}) as () => number;
"""),
    "assertion_parameter_overlap": strict_project("""\
function f<T, U>(x: T, y: U) { x as U; y as T; }
function related<T, U extends T>(x: T, y: U) { x as U; y as T; }
function sameBound<T extends string, U extends string>(x: T) { x as U; }
function objects<T extends {}, U extends object>(x: T, y: U) { x as U; y as T; }
function constrained<T extends number>(n: number) { n as T; "text" as T; }
function nullish<T extends null | undefined>() { const empty = {}; empty as T; }
"""),
    "assertion_scalar_overlap": strict_project("""\
let count = 20;
const label = "label";
const a = count as string;
const b = label as 1;
const c = label as "other";
const d = count as number | string;
const e = null as object;
const f = label as unknown as bigint;
declare const mixed: string | number;
const g = mixed as boolean;
"""),
    "assertion_collection_overlap": strict_project("""\
declare const numbers: number[];
const labels = numbers as string[];
const bad = numbers as string;
const record = { x: 1 };
const scalar = record as boolean;
const values = record as readonly number[];
const fn = () => true;
const n = fn as number;
"""),
    "nullable_object_closure_writes": strict_project("""\
function run() {
    let active: { name: string } | null = null;
    const read = () => {
        if (active) return active.name;
        return "";
    };
    try {
        active = { name: "test" };
        return read();
    } finally {
        if (active) active.name.toUpperCase();
    }
}
"""),
    "never_receiver_members": strict_project("""\
declare const impossible: never;
impossible.toString();
impossible?.field;
const empty = null;
empty.field;
empty?.field;
empty!.field;
"""),
    "nullable_module_closures": strict_project("""\
declare let current: string | undefined;
if (!current) throw new Error();
(() => current.slice(1))();
const later = () => current.slice(1);
"""),
    "nullable_module_reads": strict_project("""\
type Names = string[] | undefined;
declare const names: Names;
declare let current: string | null;
names.map(n => n.trim());
current.toString();
const read = () => names.length;
"""),
    "nullable_module_guards": strict_project("""\
declare const values: string[] | undefined;
values?.map(n => n.trim());
if (values) {
    const read = () => values.length;
    values.map(n => n.toString());
}
"""),
    "mapped_renderer_selected_field": strict_project("""\
type Entity = { date: Date | null } & ({ id: string } | { id: number });
type Meta<T> = { [K in keyof T]: { key: K; format?: (v: T[K]) => string } };
type Row<T> = Meta<T>[keyof Meta<T>];
const row: Row<Entity> = { key: "date", format: v => v ? v.toString() : "-" };
const unsafe: Row<Entity> = { key: "date", format: v => v.toISOString() };
const ambiguous: Row<Entity> = { key: "id", format: v => v.toString() };
"""),
    "mapped_renderer_parameter_types": strict_project("""\
type Data = { size: number; label: string };
type Field<R> = { [P in keyof R]: { kind: P; show: (x: R[P]) => string } };
type Render<T> = Field<T>[keyof T];
const count: Render<Data> = { show: x => x.toUpperCase(), kind: "size" };
const text: Render<Data> = { kind: "label", show: x => x.toFixed() };
const valid: Render<Data> = { kind: "size", show: x => x.toFixed() };
"""),
    "mapped_renderer_wrapper_suggestions": strict_project("""\
type Meta<R> = { [K in keyof R]: { key: K; format: (v: R[K]) => string } };
type Row<T> = Meta<T>[keyof T];
type Fields = { active: boolean; caption: string };
const active: Row<Fields> = { key: "active", format: v => v.toStringg() };
const caption: Row<Fields> = { key: "caption", format: v => v.toLocaleStrin() };
declare const value: boolean;
value.valueoff();
"""),
    "mapped_collection_elements": strict_project("""\
declare function consume(values: number[]): void;
const labels: string[] = [1, 2].map(n => [n.toString()]);
const rows = [1].map((n, i) => ({ n, i, label: n.toString() }));
consume(rows);
consume([1].flatMap(n => ({ values: [n] })));
consume([1].flatMap(n => [n + 1]));
"""),
    "array_call_assignment_types": strict_project("""\
declare function consume(values: boolean[]): void;
const copied: string[] = [1, 2].slice(0);
const filtered = [1, 2].filter(x => x > 1);
const invalid: string[] = filtered;
const good: number[] = filtered;
consume([1, 2].map(n => n * 2));
consume(["x"].flatMap(text => [text.length]));
consume(Array.of(1, 2));
consume(Object.values({ a: 2, b: 3 }));
function stringify(): number[] { return [1].map(n => n.toFixed(2)); }
"""),
    "array_call_literal_unions": strict_project("""\
const items = [2, 1, 2] as const;
const a: string[] = items.map(n => n);
const b: number[] = items.slice();
const c: number[] = (["b", "a"] as const).filter(() => true);
const d: string[] = [1].map(n => n > 1 ? 1 : 0);
"""),
    "keyword_type_argument_recovery": strict_project("""\
type Bad = string<number>;
let value: unknown<string>;
function f(x: boolean<string>) {}
type Nested = Array<number<never>>;
"""),
    "keyword_type_missing_operand": strict_project("type Bad = never<string>\n"),
    "local_generic_references": strict_project("""\
function f() {
    interface Entry<T, U = number> { key: T; value: U }
    type Id<T extends number> = T;
    enum Tag { First }
    let a: Entry;
    let b: Entry<Tag>;
    let c: Id<string>;
    let d: Tag<boolean>;
}
"""),
    "local_generic_shadowing": strict_project("""\
function f() {
    type Base = string;
    {
        class Base<T> {}
        class Valid extends Base<string> {}
        class Missing extends Base {}
        let entry: Base;
    }
    let other: Base;
}
"""),
    "non_generic_enum_and_parameter": strict_project("""\
enum E { A }
type Bad<T> = T<number>;
declare let x: E<boolean>;
class Base {}
namespace Nested {
    class Base<T> {}
    class Child extends Base<string> {}
    let bad: Base;
}
"""),
    "class_base_argument_counts": strict_project("""\
class Base<A, B = string> {}
class Missing extends Base {}
class Valid extends Base<number> {}
class Extra extends Base<string, string, string> {}
interface Contract<T> {}
class WrongKind extends Contract<string> {}
class GoodKind implements Contract<string> {}
class BadMap extends Map<string> {}
class GoodMap extends Map<string, number> {}
"""),
    "generic_declaration_argument_counts": strict_project("""\
class Pair<K, V> {}
interface Wrapper<T, U = number> {}
type Ref<T> = T;
class Plain {}
declare let a: Pair<string>;
declare let b: Wrapper;
declare let c: Ref;
declare let d: Plain<string>;
declare let valid: Pair<Wrapper<string>, Ref<number>>;
declare let nested: Pair<Wrapper, Pair>;
"""),
    "standard_generic_argument_counts": strict_project("""\
declare let a: Array;
declare let b: Map<string>;
declare let c: Record<string>;
declare let d: Promise<number, string>;
declare let e: Iterable;
declare let f: Generator<string>;
declare let g: ReadonlyArray<string>;
declare let h: Set<Readonly<number>>;
declare let i: GeneratorFunction<number>;
declare let j: IteratorReturnResult;
declare let k: Uint8Array<ArrayBuffer, ArrayBuffer>;
declare let l: DataView;
"""),
    "loose_accessor_widening": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
class CacheEntry {
    get current() { return null; }
    set current(value) {}
    get count() { return 1; }
}
const item = new CacheEntry();
item.current = 42;
const bad: string = item.count;
""",
        },
    ),
    "logical_assignment_boolean_literals": strict_project("""\
declare const enabled: boolean;
declare const message: string;
declare const count: number;
const bad: number = enabled && message;
let total: number;
total = enabled || count;
const widened: number = enabled && 123;
class Entry {
    value!: string | number;
    check() {
        total = typeof this.value === "number" && this.value;
    }
}
"""),
    "accessor_calls_and_generic_void_arguments": strict_project("""\
class Slot<T> {
    get size(): number { return 1; }
    put(input: T) {}
}
declare const first: Slot<void>;
declare const second: Slot<number | void>;
declare const third: Slot<unknown>;
first.put();
second.put();
third.put();
first.size();
second["size"]();
"""),
    "generic_instance_primitives": strict_project("""\
class Pair<A, B> {
    other!: B;
    constructor(public first: A) {}
    replace(value: B): A { this.other = value; return this.first; }
    visit(cb: (a: A, b: B) => void) { cb(this.first, this.other); }
}
const pair = new Pair<string, number>("hello");
const valid: string = pair.replace(1);
const invalid: number = pair.replace("wrong");
pair.other = "bad";
const second: boolean = pair.other;
const first: number = pair.first;
pair.visit((a, b) => { const x: number = a; const y: string = b; });
function read(pair: Pair<number, string>) {
    const wrong: string = pair.first;
    const ok: number = pair.replace("test");
}
"""),
    "generic_accessor_directions": strict_project("""\
class Store<T> {
    get current(): T { return null!; }
    set current(value: T | undefined) {}
    set label(value: string) {}
    get label(): T { return null!; }
    get original(): T { return null!; }
}
var store = new Store<number>();
store.current = undefined;
store.current = "bad";
store.label = "ok";
store.label = 42;
const label: boolean = store.label;
const value: string = store.current;
store.original = 1;
"""),
    "numeric_literal_recovery": strict_project("""\
const valid = 1_000.1_2e+2;
const binary = 0b110211;
const octal = 0o7738;
const empty = 0xn;
const exponent = 1e+;
const decimal = 1.0n;
const scientific = 1e3n;
const repeated = 123__45;
const leading = 0__1;
const trailing = 123_n;
"""),
    "numeric_literal_identifier_boundary": strict_project("""\
1..toString();
1.toString();
const bad = 1.toString();
const adjacent = 3in[null];
const broken = 1abc[123];
3en[null];
123n2;
123nabc;
"""),
    "namespace_value_collisions": strict_project("""\
var Box = 1;
namespace Box { export const tag = 1; }
let OnlyType = 1;
namespace OnlyType { export interface Item {} }
namespace Tool { export function make() {} }
class Tool {}
namespace Work { export type Options = number; }
function Work() {}
namespace Later { export var value = 2; }
const Later = 1;
"""),
    "namespace_merged_export_spaces": strict_project("""\
export function processItem() {}
namespace processItem { export interface Item {} }
namespace processItem { export var counter = 0; }
export namespace Builder { export const tag = 1; }
class Builder {}
namespace Data { export const [first] = [1]; export const [second] = [2]; }
"""),
    "merged_namespace_member_collisions": strict_project("""\
class Store { static open() {} static key = 1; label = ""; }
namespace Store { export function open() {} export const label = ""; }
namespace Store { export var key = 1; export var prototype = 1; }
namespace Outer.Inner { export class Row {} class Local {} }
namespace Outer { export namespace Inner { export class Row {} class Local {} } }
namespace Reopened { export function test() {} export type Value = number; }
namespace Reopened { export function test() {} export type Value = string; }
namespace Imports { import Alias = Outer; import Alias = Store; }
"""),
    "namespace_member_collisions": strict_project("""\
namespace Scope {
    var convert: number;
    function convert() {}
    class Item {}
    var Item = 1;
    let local = 1;
    const local = 2;
    interface Entry {}
    type Entry = number;
}
namespace Elsewhere { const local = 2; }
"""),
    "keyed_callback_history": strict_project("""\
type Fn = (...args: any[]) => any;
type Ctor = new (...args: any[]) => any;
type Args<T> = T extends Fn ? Parameters<T> : never;
interface Calls<T> { rows: Args<T>[] }
declare function select<T, K extends keyof T>(obj: T, key: K, extra: true): never;
declare function select<T, K extends keyof T>(obj: T, key: K):
    Required<T>[K] extends Ctor | Fn ? Calls<Required<T>[K]> : never;
declare const store: { select: typeof select };
const obj = { write: (s: string, n: number) => n, read: (id: boolean) => id };
const writes = store.select(obj, "write");
writes.rows.map(([s, n]) => { const a: number = s; const b: string = n; });
const reads = store.select(obj, "read");
reads.rows.forEach(row => { const wrong: number = row[0]; });
declare const other: { run(label: string): void };
const runs = select(other, "run");
runs.rows.map(([label]) => { const wrong: boolean = label; });
"""),
    "tuple_array_callback_slots": strict_project("""\
declare const rows: [key: string, value: number][];
rows.map(([key, value]) => { const a: number = key; const b: string = value; });
rows.some(row => { const n: boolean = row[0]; return row[1] > 0; });
type Fn = (first: string, second: number) => void;
declare const args: Parameters<Fn>[];
args.forEach(([, second]) => { const bad: string = second; });
args.forEach(row => { const bad: boolean = row[1]; });
"""),
    "generic_callback_argument_history": strict_project("""\
type Fn = (...args: any[]) => any;
type Args<T> = T extends Fn ? Parameters<T> : never;
interface HistoryLog<T extends Fn> { records: { entries: Args<T>[] } }
declare function wrap<T extends Fn = Fn>(fn?: T): HistoryLog<T>;
declare const api: { wrap: typeof wrap };
const log = api.wrap((name: string, count: number) => name);
log.records.entries.map(([name, count]) => { const a: number = name; const b: string = count; });
log.records.entries.some(row => { const fail: boolean = row[0]; return false; });
const typed = wrap<(kind: string, value: boolean) => void>();
typed.records.entries.filter(([kind, value]) => { const a: number = kind; const b: number = value; return value; });
const loose = api.wrap();
loose.records.entries.map(([arg]) => arg);
"""),
    "primitive_and_callable_overloads": strict_project("""\
enum Mode { Read, Write }
declare function choose(fn: <T>(x: T) => T): string;
declare function choose(mode: Mode): number;
const value: number = choose(Mode.Read);
const wrong: string = choose(Mode.Write);
const bad: <T>(x: T) => T = Mode.Read;
declare function run(mode: string): void;
declare function run(fn: (x: number) => void): void;
run(1);
run(x => {});
run(x => { const wrong: boolean = x; });
run((x: boolean) => {});
run((x, y) => {});
declare function reversed(fn: (x: number) => void): void;
declare function reversed(mode: string): void;
reversed((x: boolean) => {});
declare function primitive(value: number): void;
declare function primitive(value: string): void;
primitive(x => {});
"""),
    "generic_signature_returns": strict_project("""\
interface Base {
    copy: <T>(value: T) => T;
    make: new <T>(value: T) => T;
    open: new (mode?: number) => string;
}
interface BadCopy extends Base { copy: <R>(value: R) => string; }
interface BadMaker extends Base { make: new <R>(value: R) => number; }
interface BadOpen extends Base { open: new (mode: number) => string; }
interface OtherName extends Base { copy: <U>(value: U) => U; }
declare let copy: <T>(value: T) => T;
declare let text: <S>(value: S) => string;
copy = text;
text = copy;
"""),
    "loose_overload_record_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
function read(): {key: number};
function read(): {key: string} { return {key: ""}; }
function write(item: {key: number}): void;
function write(item: {key: string}) {}
""",
        },
    ),
    "optional_signature_constituents": strict_project("""\
declare let named: (key?: "id") => void;
declare let numeric: (key: number) => void;
declare let flag: (value?: boolean) => void;
declare let absent: (value?: undefined) => void;
named = numeric;
numeric = named;
flag = absent;
absent = flag;
absent = named;
named = absent;
named = flag;
flag = named;
"""),
    "call_and_construct_assignability": strict_project("""\
declare let make: { new (): number };
declare let call: { (): void };
make = call;
call = make;
make = () => 1;
function factory(): new () => number { return function () { return; }; }
declare function use(ctor: new () => number): void;
use(() => 1);
declare const abstractFactory: abstract new () => number;
make = abstractFactory;
declare const oneArg: new (x: number) => number;
declare let optArg: new (x?: number) => number;
make = oneArg;
optArg = oneArg;
optArg = make;
"""),
    "callable_interface_parameter_types": strict_project("""\
interface Read { (input: number, data: string): void; }
interface Methods { get(delimiter?: string): Read; }
declare const methods: Methods;
const direct: Read = methods.get;
const called: Read = methods.get();
declare let left: (key?: number) => void;
declare let right: (name?: string) => void;
left = right;
right = left;
"""),
    "signature_scope_and_nullish_defaults": strict_project("""\
declare function constrained<T extends typeof item>({item}: {item: T}): void;
type Constraint = <T extends typeof item>(item: T) => void;
declare function forward(arg: typeof later, later: number): void;
function empty(value = null, other = undefined) {}
empty("value");
empty(null, 123);
const cast = <(x: string = "") => any>undefined;
"""),
    "invalid_signature_defaults": strict_project("""\
type Fn = (count = 1) => number;
function run(count: number = 1): void;
function run(count: number) {}
interface Read { (index = 1): number; }
declare const read: Read;
read("bad");
declare const call: Fn;
call();
call(2);
call("bad");
interface Maker {
    new (flag = true): Maker;
    make(input?: string = "x"): string;
    update(...items: number[] = []): void;
}
type Pattern = ([first = 1]: number[], {a = 1}: {a?: number}) => void;
"""),
    "signature_binding_renames": strict_project("""\
type Rename = ({p: x}: {p: string}) => x is string;
type Query = ({p: x}: {p: string}) => typeof x;
type Value = ({p: x}) => x;
type Mixed = ({a: x, b}) => void;
declare function read({p: x}: {p: number}): typeof x;
declare function write({p: x}: {p: number}): void;
function guard({p: x}: {p: unknown}): x is number { return typeof x === "number"; }
"""),
    "script_global_receiver": strict_project("""\
var visible = 1;
const hidden = true;
const value: string = this.visible;
this.hidden;
this["missing"];
for (this.unknown in {}) {}
this = 1;
namespace Outer { this.unknown; }
enum Numbers { Initial = this }
class Example { [this.id()]() {} id() { return 1; } }
"""),
    "chained_update_syntax": strict_project("""\
let n = 0;
++n++;
--n--;
n++--;
const bad = ++n++;
f(n++++);
"""),
    "dynamic_import_grammar": strict_project("""\
declare const specifier: string;
import(...[specifier]);
const empty = import();
import(specifier, "invalid");
import<string, number>
const other = import<Missing>;
import<AlsoMissing>(specifier);
"""),
    "dynamic_import_options": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"module":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
declare const nameToLoad: string;
import(nameToLoad, {with: {type: "json"}});
import(nameToLoad, {with: {type: "json", extra: 1}});
import(nameToLoad, {with: {"bad-key": undefined}});
import(nameToLoad, {assert: {type: "json"}});
import(nameToLoad, {assert: {type: false}});
import(nameToLoad, {type: "json"});
import(nameToLoad, null);
import(nameToLoad, "invalid");
import.foo;
""",
        },
    ),
    "dynamic_import_specifier": strict_project("""\
declare function choose(): boolean;
declare const spec: object;
var pending = import(choose());
pending.then(module => module.value);
import(spec);
import(choose() ? choose() : "default");
import(1);
import(["a", "b"]);
import(() => "a");
"""),
    "import_meta_global_augmentation": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"module":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
declare global { interface ImportMeta { label?: string } }
if (import.meta.label) { console.log(import.meta.label); }
""",
        },
    ),
    "global_augmentation_placement": strict_project("""\
global { interface A {} }
namespace Outer {
    global { interface B {} }
    export declare module "nested-api" {}
}
declare namespace Ambient {
    global { interface C {} }
    module "another-api" {}
}
"""),
    "exported_augmentations": strict_project("""\
export declare module "missing-augmentation-target" {}
export declare global { interface X {} }
global { interface Y {} }
"""),
    "invalid_iteration_targets": strict_project("""\
declare const source: any;
declare function numeric(): number;
declare function text(): string;
declare const obj: { prop: string };
let counter = 0;
for (text() in source) {}
for (numeric() in source) {}
for (counter++ of source) {}
for (missing = 1 in unknownKeys) {}
for (new Missing() in source) {}
for (obj?.prop in source) {}
for (obj?.prop of source) {}
for ([""] of [[""]]) {}
for (this in source) {}
for (undefined of source) {}
"""),
    "ambient_generic_listener_aliases": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"skipLibCheck":true},"files":["main.ts","events.d.ts"]}',
            "events.d.ts": """\
declare module "other" {
    type Value<T> = (item: number) => void;
    class Packet { text: boolean; id: string }
}
declare module "transport" {
    export class Packet { text?: string; id: number }
    export type Handler<C extends typeof Packet> = (value: InstanceType<C>) => void;
    export type Value<T> = (item: T) => void;
    export class Stream<C extends typeof Packet = typeof Packet, T = boolean> {
        on(name: "packet", cb: Handler<C>): this;
        on(name: "value", cb: Value<T>): this;
        on(name: "log", cb: Value<string>): this;
        on(name: "raw", cb: (v: T) => void): this;
    }
    export function open<C extends typeof Packet = typeof Packet>(): Stream<C>;
}
""",
            "wrap.ts": """\
import type * as Transport from "transport";
export function wrap<T extends Transport.Stream>(stream: T): T {
    stream.on("packet", x => { const name: number = x.text; });
    return stream;
}
""",
            "main.ts": """\
import { Stream, open, Packet } from "transport";
import * as Transport from "transport";
import { wrap } from "./wrap";
declare const other: Transport.Stream;
other.on("value", x => { const g: number = x; });
wrap(open()).on("log", x => { const h: number = x; });
const stream = open();
declare function accept(text: string): void;
stream.on("packet", x => { x.text && accept(x.text); accept(x.text); });
stream.on("packet", x => { const a: number = x.text; const b: string = x.id; });
stream.on("value", x => { const c: string = x; });
stream.on("log", x => { const d: boolean = x; });
const next = new Stream();
next.on("raw", x => { const e: string = x; });
declare const raw: Stream<typeof Packet, number>;
raw.on("value", x => { const f: string = x; });
""",
        },
    ),
    "ambient_instance_listeners": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"skipLibCheck":true},"files":["main.ts","events.d.ts"]}',
            "events.d.ts": """\
declare module "events-demo" {
    export class Source {
        on(event: string, listener: (...args: any[]) => void): this;
        on(event: "row", listener: (code: number | null, id: string) => void): this;
        on(event: "error", listener: (err: Error) => void): this;
        static on(event: "row", listener: (code: boolean) => void): void;
    }
    export interface Stream<T> extends Source { value: T }
    export function create(): Stream<number>;
    export function create(key: string): Source;
}
""",
            "main.ts": """\
import { Source, create } from "events-demo";
declare const source: Source;
source.on("row", (code, id) => { const a: string = code; const b: number = id; });
source.on("error", err => { const c: number = err.message; });
const stream = create();
stream.on("row", (code, id) => { const d: boolean = code; const e: number = id; });
create("foo").on("row", (code, id) => { const f: boolean = code; const g: number = id; });
new Source().on("row", (code, id) => { const h: boolean = code; const i: number = id; });
""",
        },
    ),
    "guarded_destructuring": strict_project("""\
declare function isRecord(value: unknown): value is Record<string, unknown>;
function inspect(data: { item: unknown }) {
    const { missing } = data.item;
    if (isRecord(data.item)) { const { key } = data.item; }
    if (typeof data.item === "string") { const { length } = data.item; }
}
function nullable(data: { item: { id: number } | null }) {
    const { id } = data.item;
    if (data.item) { const { id } = data.item; }
    if (data.item) { const { absent } = data.item; }
}
const { value } = { value: 1, tag: "ok" } satisfies { value: number; tag: string };
const { missing } = undefined;
"""),
    "destructured_member_checks": strict_project("""\
declare const source: { id: string };
const { name: label } = source;
const { ["missing"]: renamed } = source;
function read({ absent = 1 }: { id: number }) {}
const values = { first: 1, second: "two" };
const { third } = values;
const { other } = { id: 1 } as const;
const { x } = 42;
const { length } = "abc";
"""),
    "fresh_destructuring": strict_project("""\
const { a, b = 1 } = { c: true, d: "no" };
const { nested: { value } } = { nested: { key: 1 }, extra: true };
const { known, ...rest } = { known: 1, extra: true };
const { fallback = 1 } = {};
const { ...first, last } = {};
"""),
    "destructured_callback_defaults": strict_project("""\
interface Show { show: (n: number) => string }
function plain({show = n => n}: Show) {}
function renamed({show: render = n => n}: Show) {}
function computed({["show"]: render = n => n}: Show) {}
function nested({item: {show = n => n}}: { item: Show }) {}
function fallback({item = {show: n => n}}: { item: Show }) {}
function tuple([render = s => s]: [(x: string) => number]) {}
interface F { read(n: string): string }
let {read: get = s => s.length}: F = {read: n => n};
"""),
    "destructured_primitive_defaults": strict_project("""\
function f({value: name = 1}: {value?: string}) {}
function g({item: { n = "wrong" }}: { item: { n: number } }) {}
const h = ({ name = 1 }: {name?: string}) => name;
function tuple([x = 1]: [string?]) {}
let {count = "bad"}: {count?: number} = {};
function valid({value = 1}: {value: string | number}) {}
"""),
    "callback_assignment_expressions": strict_project("""\
let run: (input: string) => string;
run = input => { return 1; };
run = (count: number) => count.toString();
run = (0, input => { const count: number = input; return count; });
run = (first => first, second => second);
let enabled = true;
run = enabled && (input => { const count: number = input; return count; });
run = enabled && (input => input);
run = true && (input => input.length);
"""),
    "switch_nested_literal_projections": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
interface Choice<M extends readonly Box<unknown>[]> {
    readonly output: { [K in keyof M]: M[K]["output"] }[number];
}
export declare function record<F extends Record<string, Box<unknown>>>(fields: F): Entry<F>;
export declare function choice<const M extends readonly Box<unknown>[]>(items: M): Choice<M>;
export declare function one<const K extends string>(value: K): Box<K>;
export declare function many<const K extends readonly string[]>(items: K): Box<K[number]>;
export declare function nullable<B extends Box<unknown>>(item: B): Box<B["output"] | null>;
""",
            "model.ts": """\
import { record, choice, one, many, nullable } from "./builder";
const state = record({
    status: choice([one("idle"), many(["waiting", "done"])]),
    phase: nullable(many(["waiting", "done"])),
});
export type State = typeof state.output;
export interface Box { data: State }
""",
            "main.ts": """\
import type { State, Box } from "./model";
function complete(s: Box["data"]): number {
    switch (s.status) { case "idle": case "waiting": case "done": return 1; }
}
function missing(s: State): number {
    switch (s.status) { case "idle": case "waiting": return 1; }
}
function missingNull(s: State): number {
    switch (s.phase) { case "waiting": case "done": return 1; }
}
function fallback(s: State): number {
    switch (s.phase ?? s.status) { case "idle": case "waiting": case "done": return 1; }
}
""",
        },
    ),
    "switch_nested_indexed_access": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": """\
export interface State { phase?: "waiting" | "pending" | null; status: "open" | "closed" }
export interface Box { data: State }
""",
            "main.ts": """\
import type { State, Box } from "./model";
interface Input { row: Pick<State, "phase" | "status">; nested: { meta: State } }
function coalesced(s: Input["row"]): number {
    switch (s.phase ?? s.status) {
        case "waiting": case "pending": case "open": case "closed": return 1;
    }
}
function missingNull(s: Input["row"]): number {
    switch (s.phase) { case "waiting": case "pending": case undefined: return 1; }
}
function imported(s: Box["data"]): number {
    switch (s.status) { case "open": case "closed": return 1; }
}
function nested(s: Input["nested"]["meta"]): number {
    switch (s.status) { case "open": case "closed": return 1; }
}
function direct(status: Input["row"]["status"]): number {
    switch (status) { case "open": case "closed": return 1; }
}
function incomplete(status: Input["row"]["status"]): number {
    switch (status) { case "open": return 1; }
}
""",
        },
    ),
    "switch_projected_discriminants": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": """\
export interface State { reason?: "expired"; status: "open" | "closed" }
export type Item = { type: "a"; status: "open" | "closed" } | { type: "b"; status: "other" };
""",
            "main.ts": """\
import type { State, Item } from "./model";
type Choice = Pick<Extract<Item, { type: "a" }>, "status">;
function optional(s: Pick<State, "reason">): number {
    switch (s.reason) { case "expired": case undefined: return 1; }
}
function missingUndefined(s: Pick<State, "reason">): number {
    switch (s.reason) { case "expired": return 1; }
}
function status(s: Omit<State, "reason">): number {
    switch (s.status) { case "open": case "closed": return 1; }
}
function selected(s: Choice): number {
    switch (s.status) { case "open": case "closed": return 1; }
}
function incomplete(s: Choice): number {
    switch (s.status) { case "open": return 1; }
}
function unfiltered(s: Item): number {
    switch (s.status) { case "open": case "closed": return 1; }
}
type Local = { kind: "x"; key: "left" | "right" } | { kind: "y"; key: "other" };
function local(s: Exclude<Local, { kind: "y" }>): number {
    switch (s.key) { case "left": case "right": return 1; }
}
""",
        },
    ),
    "for_of_literal_array_callbacks": strict_project("""\
interface Row { key: string }
function make(key: string): Row { return { key }; }
const a = make("a"), b = make("b");
for (const items of [[a, b], [b, a]]) {
    items.map(({ key }) => { const wrong: number = key; return key; });
    items.filter(item => { const ok: string = item.key; return true; });
}
declare const left: Row, right: Row;
for (const items of [[], [left, right]]) {
    items.forEach(({ key }) => { const wrong: boolean = key; });
}
const one = { key: 1 }, two = { key: 2 };
for (const items of [[one], [two]]) {
    items.forEach(({ key }) => { const wrong: string = key; });
}
for (const items of [[1, 2], [3]]) {
    items.map(n => { const wrong: string = n; });
}
"""),
    "callback_return_array_constructor": strict_project("""\
interface Entry<T> { format?: (item: T) => string }
interface Settings<T> { entries?: (item: T) => Entry<T>[] }
class Table<T> {
    constructor(private item?: T, public settings?: Settings<T>) {}
}
class Row { name = "ok"; }
new Table(new Row(), { entries: row => [{ format: item => item.name }] });
new Table(new Row(), { entries: row => [{ format: item => item.missing }] });
new Table<Row>(new Row(), { entries: row => [{ format: item => item.missing }] });
"""),
    "callback_return_array_members": strict_project("""\
interface Entry<T> { format: (item: T) => string }
interface Settings<T> { entries: (item: T) => Entry<T>[] }
const cfg: Settings<number> = {
    entries: row => [{ format: item => item.toFixed() }, { format: item => item.missing }]
};
"""),
    "nested_literal_array_callbacks": strict_project("""\
const users = [{ name: "one" }];
const rows = [{ users, ids: [1] }, { users: [{ name: 2 }], ids: [2] }];
rows.map(row => row.users.map(user => { const wrong: boolean = user.name; }));
rows.map(({ ids }) => ids.filter(id => { const wrong: string = id; return true; }));
rows[0].users.map(({ name }) => { const wrong: boolean = name; });
for (const row of rows) {
    row.ids.map(id => { const wrong: string = id; });
}
const groups = [{ users }, { users: [] }];
groups.map(group => group.users.map(user => { const wrong: number = user.name; }));
groups.map(group => group.users.map(user => { const ok: string = user.name; }));
groups.map((group: any) => group.users.map(user => user.name));
"""),
    "let_expression_and_iteration_bindings": strict_project("""\
let = 1;
for (let let of [1]) {}
for (var let in [1]) {}
for (const let in [1]) {}
function f() { let(1); }
let
"""),
    "async_parameter_missing_operand": strict_project("async function f(a = await) {}\n"),
    "async_parameter_await_expression": strict_project("""\
async function f(a = await Promise.resolve(1)) {}
const arrow = async (value = await 1) => value;
async function nested(fn = async () => await 1) {}
"""),
    "module_await_bindings": strict_project("""\
export {};
const { value: await } = { value: 1 };
function read(await: number) { return await; }
class Example { await = 1; }
try {} catch (await) {}
"""),
    "module_await_import_alias": strict_project("""\
export {};
declare namespace values { const await: string; }
import await = values.await;
"""),
    "async_await_bindings": strict_project("""\
async function read(await: string) {}
const arrow = async (await: string) => 0;
const named = async function await() {};
class Example { async read({ await }: { await: number }) {} }
async function local() { const await = 1; }
async function nested() { class await {} }
"""),
    "legacy_numeric_literals": strict_project("""\
00; 0005; -077; - 010; 008; 09.5; 00.3; 07e5; 0_8;
const value: 01 = 01;
enum E { item = 12 + 001 }
000.toString();
"""),
    "legacy_escape_sequences": strict_project(r"""
"\0"; "\1"; "\08"; "\55"; "\377"; "\777"; "\8"; "\9";
`\01${"\02"}\003`;
"""),
    "modern_numeric_literals": strict_project(r"""
const modern = [0, 0.1, 0e5, 0o77, 0xff, 0b101, 100_000, 10.01];
const text = "\0\x00\\8";
declare function tag(strings: TemplateStringsArray): void;
tag`\8`;
"""),
    "module_identifier_line_break": strict_project("var module: string;\nmodule\n'not a module'\n{}\n"),
    "missing_type_member_separators": strict_project("interface I { foo: string bar: number baz: boolean }\n"),
    "missing_parameter_separator": strict_project("function f(a b) {}\n"),
    "empty_parameter_recovery": strict_project("function f(a: number,, b: number) {}\n"),
    "empty_object_member_recovery": strict_project("const x = { a: 1,, b: 2 };\n"),
    "function_type_parameter_modifiers": strict_project("type F = (public x, readonly y: number) => void;\n"),
    "implicit_mapped_template": strict_project("type M<T> = { readonly [K in keyof T]? };\n"),
    "missing_mapped_template": strict_project("type M<T> = { [K in keyof T]: };\n"),
    "incomplete_class_body": strict_project("class C { x: string;\n"),
    "incomplete_enum_group": strict_project("enum E { A = -(3\n}\n"),
    "numeric_import": strict_project("import 10;\n"),
    "heritage_call_expression": strict_project("interface I extends Foo() {} class C implements Bar() {}\n"),
    "invalid_rest_parameters": strict_project("""\
function f(...values?: number[]) { values.length; }
const g = (...items?: string[]) => items;
type Handler = (...args?: string[]) => void;
interface Methods { read(...args: number): void }
class Example { method(...rest?) {} }
type Labels = [...items?: number[]];
function valid(...args: readonly string[]) {}
"""),
    "tuple_element_order": strict_project("""\
type Missing = [a?: number, b: string];
type Repeated = [...number[], ...[string, ...boolean[]]];
type Trailing = [...readonly string[], n?: number];
type Prefix<T extends unknown[]> = [...T, ...T, string?];
type Fixed = [...[number, number], ...string[]];
type Invalid<T> = [...T];
type Union = [...(number[] | string)];
"""),
    "tuple_label_positions": strict_project("""\
type Optional = [value: string?];
type Rest = [values: ...number[]];
type Both = [...values: number[]?];
type ArrayRest<T> = [...T[]?];
"""),
    "structured_index_values": strict_project("""\
interface Rows { [key: string]: { name: string; count: number } }
interface Summary extends Rows {
    valid: { name: string; count: number; extra: number };
    incomplete: { name: string };
    wrong: { name: string; count: boolean };
}
class Numeric { [key: number]: RegExp; 0!: number; }
class Base { [key: string]: number; }
interface Derived extends Base { key: string; }
"""),
    "computed_override_identity": strict_project("""\
const key = Symbol();
class Parent {
    ["field"] = 1;
    [key]() { return 1; }
    [Symbol.iterator]() { return 1; }
    static [1] = true;
}
class Middle extends Parent {}
class Child extends Middle {
    field = "";
    [key]() { return ""; }
    [Symbol.iterator]() { return ""; }
}
class Different extends Parent {
    "[Symbol.iterator]" = "";
    static "1" = false;
}
class Named { value = 1; static nameOf() { return 1; } }
class Computed extends Named { [`value`] = ""; }
class Quoted extends Named { static "nameOf"() { return ""; } }
"""),
    "class_index_signature_compatibility": strict_project("""\
class Base { [i: string]: string; [j: number]: string; }
class Derived extends Base { [i: number]: number; }
class Numeric { [i: number]: number; }
class Textual extends Numeric { [key: string]: string; }
class Wider extends Numeric { [key: number]: string | number; }
class Static { static [i: string]: string; static [j: number]: number; }
class Valid { [i: string]: string | number; [j: number]: number; }
class Literal { static [i: string]: boolean; static [j: number]: 1; }
interface Union { [i: number]: 1 | 2; [j: string]: 1; }
interface Subset { [i: number]: 1; [j: string]: 1 | 2; }
"""),
    "inherited_class_index_properties": strict_project("""\
class Parent {
    count = 0;
    label = "";
    static valid = true;
    [Symbol.toStringTag]() { return { key: "" }; }
}
class Middle extends Parent {}
class Child extends Middle {
    [key: string]: number;
    [key: symbol]: () => { key: number };
    static [key: string]: boolean;
}
class StaticBase { static [key: string]: number; }
class StaticChild extends StaticBase { static own = ""; }
"""),
    "class_index_method_results": strict_project("""\
class Point { x = 0; }
class Vector extends Point { y = 0; }
class Points {
    [key: string]: () => Vector;
    make() { return new Point(); }
    vector() { return new Vector(); }
}
class Lookup {
    [key: string]: () => number;
    value(): string { return ""; }
    length() { return 0; }
}
"""),
    "numeric_index_name_round_trip": strict_project("""\
interface Numeric {
    [i: number]: number;
    "1.2e-20": string;
    "1.20e-20": string;
    "1e-6": string;
    "1e+21": string;
    "9007199254740991": string;
    "9007199254740993": string;
}
declare class Indexed {
    [key: number]: boolean;
    "-1.2e+22": string;
    "1e+20": string;
}
"""),
    "methods_and_index_signatures": strict_project("""\
type Fields = { [name: string]: number; readonly kind: 'hi'; data: string[]; read(): string; };
interface Callables { [name: string]: () => string; wrong(): number; ok(): string; }
class Counts { [key: string]: number; read(flag: boolean) {} }
class Settings { [key: string]: number; readonly title = 'label'; optional?: number; }
interface Symbols { [key: symbol]: number; [Symbol.iterator]: string; title: string; }
"""),
    "suggest_visible_names": strict_project("""\
type ItemCount = number;
type State = { count: Itemcount, values: array<string> };
function read(blob: string) {
    const tuple = [1, 2];
    return [bob, tupel];
}
const adjust = (amount: number) => amoun;
const record = { missing, explicit: missing };
"""),
    "rest_type_constraints": strict_project("""\
type F<T> = (...args: T) => T;
type G = <T>(...args: T) => T;
function invalid<T>(...args: T) {}
function valid<T extends readonly unknown[]>(...args: T) {}
const arrow = <T>(...args: T) => args;
function initialized(...args?: string[] = undefined) {}
"""),
    "invalid_rest_bindings": strict_project("""\
const { ...key: renamed } = {};
const { ...others, last } = { last: 1 };
const [...head, end] = [1, 2];
const [...tail,] = [3];
const { ...record, } = {};
const [...defaults = []] = [4];
"""),
    "non_strict_rest_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": "function f(...values?: number[]) {}\nfunction g(...items?: string) {}\n",
        },
    ),
    "invalid_function_arrow": strict_project("function f(a: string) => a;\n"),
    "incomplete_binary_initializer": strict_project("const value = || b;\n"),
    "invalid_declaration_modifiers": strict_project("""\
abstract interface Invalid {}
module "quoted" {}
enum InvalidName { 0n = 0 }
declare namespace Ambient { interface RecordType {}; interface Second {}; }
function invalidMeta() { return new.targ; }
"""),
    "anonymous_nondefault_class": strict_project("export class extends Object {}\n"),
    "missing_interface_name": strict_project("interface {}\n"),
    "missing_function_parameters": strict_project("function* values { yield 1; }\n"),
    "template_missing_substitution_close": strict_project("const value = `count: ${count"),
    "template_module_names": strict_project("declare module `plain` {}\ndeclare module `mod${2}` {}\n"),
    "template_property_recovery": strict_project("""\
const a = { ok: `a${123}`, `k`: 42 };
const b = { `abc${123}def`: true };
const c = { [`x`]: 1 };
"""),
    "missing_export_modifier": strict_project("default function () {}\n"),
    "invalid_enum_members": strict_project("enum E { , first,, second third }\n"),
    "invalid_export_assignment_modifiers": strict_project("var x; export declare export = x;\n"),
    "invalid_declare_import_modifiers": strict_project("""\
namespace Source { interface Hidden {} export interface Visible {} }
declare export import Hidden = Source.Hidden;
export declare import Visible = Source.Visible;
declare import Other = Source.Unknown;
export import Missing = Source.Unknown;
export import Absent = NotDeclared.Item;
export { Source };
"""),
    "invalid_declare_order": strict_project("""\
declare export class C {}
declare export namespace Nested {}
declare async function f() {}
declare export { C as Other };
"""),
    "nested_ambient_modifiers": strict_project("""\
namespace Wrapper {
    declare namespace Nested {
        export declare function f(): void;
        declare namespace Child {}
        declare class Item {}
    }
}
export {};
declare global { declare interface GlobalItem {} }
"""),
    "invalid_nested_augmentation": strict_project("""\
namespace Outer { declare global { interface X {} } }
declare namespace Ambient { declare global { interface Y {} } }
"""),
    "loose_arithmetic_nulls": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": 'const a = 1 + null; const b = true + undefined; const s = "x" + null;\n',
        },
    ),
    "arithmetic_operand_checks": strict_project("""\
const a: string = false * 2;
const b: string = 1 - "a";
const c = "wrong" ** false;
const d = 2 % `abc${1}`;
const e: string = [1] - [2];
const f = 1 - new Date();
const g = 1 / null;
const h = false * 2n;
const i = true + 1;
const j: string = "s" < 1;
const k: string = true + "x";
const l: boolean = 1 < 2n;
const m: number = 4 - 1;
"""),
    "group_by_callbacks": strict_project("""\
interface Row { id: number }
declare const rows: Set<Row>;
declare const items: Row[];
Map.groupBy(rows, row => { const wrong: string = row.id; return row; });
Object.groupBy(rows, row => row.id);
Object.groupBy(items, row => row);
Object.groupBy("hi", (value, index) => {
    const wrong: number = value;
    const alsoWrong: string = index;
    return index;
});
Object.groupBy([1], x => ({ count: 1 }));
Object.groupBy([1], x => { return true; });
Object.groupBy([1], x => x ? "a" : false);
Map.groupBy([1], (x, y, z) => z);
Map.groupBy<string, number>([1], x => x);
Object.groupBy<boolean, string>(["a"], x => true);
Object.groupBy<number, string>([1], x => 1);
Map.groupBy<string, number>(["a"], x => { const ok: number = x; return 0; });
Map.groupBy<number>([1], x => x);
"""),
    "json_callbacks": strict_project("""\
JSON.parse("{}", (key, value) => { const wrong: number = key; const ok: number = value; return value; });
JSON.stringify({}, (key, value) => { const wrong: number = key; return value; });
JSON.stringify({}, ["ok", 1], 2);
JSON.stringify({}, (key, value, extra) => value);
JSON.parse("{}", (key, value, extra) => extra);
JSON.parse("{}", (key, value, context) => {
    const wrong: number = context.source;
    const object: number = context;
    return value;
});
JSON.parse("{}", (key, value, ctx, extra) => extra);
function local(JSON: { parse(s: string, f: (id: number) => string): string }) {
    JSON.parse("", id => { const ok: number = id; return ""; });
}
"""),
    "indexed_callback_in_generic_intersection": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "options.ts": "export type Option<T> = unknown extends T ? { strict?: boolean } : { strict: boolean };\n",
            "model.ts": """\
import { Option } from "./options";
interface State<T> { location: { pathname: string; hash: string; data: T } }
interface Options<T, U> { select?: (value: State<T>["location"]) => U }
type Combined<T, U> = Options<T, U> & Option<U>;
export declare function basic<T, U>(opts?: Options<T, U>): U;
export declare function direct<T, U>(opts?: Options<T, U> & Option<U>): U;
export declare function alias<T, U>(opts?: Combined<T, U>): U;
""",
            "main.ts": """\
import { basic, direct, alias } from "./model";
basic({ select: v => { const wrong: number = v.pathname; return v.hash; } });
direct({ strict: true, select: v => { const wrong: false = v.hash; return v.pathname; } });
alias({ strict: true, select: v => {
    const ok: string = v.hash;
    const wrong: number = v.pathname;
    return v.hash;
} });
""",
        },
    ),
    "jsx_module_detection_automatic": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsx"},"files":["main.tsx","other.tsx"]}',
            "main.tsx": """\
declare namespace JSX {
    interface Element {}
    interface IntrinsicElements { [tag: string]: any }
}
declare function Icon(): any;
const view = <div>{...<Icon />}</div>;
const cast = <div>{...(<Icon /> as any)}</div>;
""",
            "other.tsx": "const other = <span />;\n",
        },
    ),
    "jsx_module_detection_legacy": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "base.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsxdev","moduleDetection":"auto"}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"moduleDetection":"legacy"},'
                             '"files":["main.tsx","other.tsx"]}',
            "main.tsx": "declare namespace JSX { interface IntrinsicElements { span: {} } }\n<span />;\n",
            "other.tsx": "<span />;\n",
        },
    ),
    "jsx_module_detection_pragma": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "base.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsxdev","moduleDetection":"legacy"}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"moduleDetection":"auto"},"files":["main.tsx"]}',
            "main.tsx": """\
/** @jsxRuntime classic */
declare var React: any;
declare namespace JSX { interface IntrinsicElements { span: {} } }
<span />;
""",
        },
    ),
    "jsx_module_detection_no_tags": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsx"},"files":["types.tsx","main.tsx"]}',
            "types.tsx": "declare namespace JSX { interface IntrinsicElements { span: {} } }\n",
            "main.tsx": "<span />;\n",
        },
    ),
    "jsx_required_child_intersection": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": """\
export {};
declare global {
    namespace JSX {
        type Element = any;
        interface ElementAttributesProperty { attributes: {} }
        interface IntrinsicElements { [key: string]: string }
        interface ElementChildrenAttribute { body: {} }
    }
}
interface Constructor { new(): { attributes: { label?: string } & { body: () => number } } }
declare const Panel: Constructor;
<Panel>{}</Panel>;
<Panel>{/* no value */}</Panel>;
<Panel>{() => 1}</Panel>;
<Panel body={() => 1} />;
""",
        },
    ),
    "jsx_required_child_object": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": """\
export {};
declare global {
    namespace JSX {
        type Element = any;
        interface ElementAttributesProperty { props: {} }
        interface IntrinsicElements { [key: string]: string }
        interface ElementChildrenAttribute { children: {} }
    }
}
interface Constructor { new(): { props: { children: number } } }
interface Optional { new(): { props: { children?: number } } }
declare const RequiredPanel: Constructor, OptionalPanel: Optional;
<RequiredPanel />;
<RequiredPanel></RequiredPanel>;
<OptionalPanel>{}</OptionalPanel>;
""",
        },
    ),
    "jsx_invalid_namespace_names": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": """\
<svg:path></svg:path>;
<svg:path.bad></svg:path.bad>;
const extra = <svg:path:extra />;
const attribute = <svg:path name:={1} />;
""",
        },
    ),
    "jsx_element_attributes": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <Panel 左=<Élève /> right=<日本語>{missing}</日本語> />;',
        },
    ),
    "jsx_unescaped_text": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <Panel left=<i /> right=<b>x > y }</b>> &gt; {x > y} </Panel>;',
        },
    ),
    "jsx_unclosed_tags": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <   Layout.Panel >Hello\n<   Card >unclosed',
        },
    ),
    "jsx_recover_parent_close": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <Panel><Card></Panel>;\nconst other = <Box></Wrap>;',
        },
    ),
    "jsx_conflict_marker": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"jsx":"preserve"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <section>\n<<<<<<< HEAD',
        },
    ),
    "jsx_paired_intrinsic_order": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"react-jsx"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <section><span /></section>;\n',
        },
    ),
    "jsx_script_namespace": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"preserve"},"files":["elements.ts","main.tsx"]}',
            "elements.ts": 'namespace JSX { export interface IntrinsicElements { span: {}; } }\n',
            "main.tsx": 'const view = <span></span>;\n',
        },
    ),
    "jsx_classic_factory_scope": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"jsx":"react"},"files":["main.tsx"]}',
            "main.tsx": 'const view = <><div></div></>;\nfunction make(React: any) { return <section />; }\n',
        },
    ),
    "jsx_custom_factory_scope": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"extends":"./base","files":["main.tsx"]}',
            "base.json": '{"compilerOptions":{"strict":true,"jsx":"react","jsxFactory":"UI.create","jsxFragmentFactory":"Frag"}}',
            "main.tsx": 'declare const UI: any;\nconst view = <><div /></>;\n',
        },
    ),
    "jsx_missing_mode": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.tsx"]}',
            "main.tsx": 'const view = <><div></div></>;\n',
        },
    ),
    "contextual_callback_mismatches": strict_project("""\
function check<T extends (n: number) => number>(callback: T) {}
check(x => "wrong");
check(x => { return "wrong"; });
check((x: string) => 1);
check((x, y) => x);
check(async x => 1);
check(() => 1);
check(() => { throw new Error(); });
check(x => { if (x) return 1; return "wrong"; });
check(x => { if (x) return "a"; return "b"; });
check(x => x ? 1 : "wrong");
function local() {
    const block: (value: number) => number = x => { return "wrong"; };
    const narrow: (value: number) => number = (s: string) => 1;
    const diverges: () => number = () => { while (true) {} };
}
const concise: (value: number) => number = x => "wrong";
const block: (value: number) => number = x => { return "wrong"; };
const allowed: (value: number) => void = x => 1;
"""),
    "generic_callback_constraints": strict_project("""\
function single<T extends (item: number) => number>(fn: T) { return fn; }
function tuple<T extends [(item: number) => number]>(args: T) { return args; }
function list<T extends ((item: number) => number)[]>(args: T) { return args; }
function indexed<T extends { "0": (item: number) => number }>(args: T) { return args; }
function record<T extends { run: (item: number) => number }>(args: T) { return args; }
single(item => { const wrong: string = item; return item; });
tuple([item => { const wrong: string = item; return item; }]);
list([item => { const wrong: string = item; return item; }]);
indexed([item => { const wrong: string = item; return item; }]);
record({ run: item => { const wrong: string = item; return item; }, extra: true });
single<(item: number) => number>(item => item + 1);
"""),
    "boxed_primitive_assignments": strict_project("""\
declare const text: String;
const bad: string = text;
let n = 0;
const boxed = new Number(42);
n = boxed;
const good: Number = n;
const other: string = boxed;
let flag = new Boolean();
flag = false;
flag = "yes";
flag = {};
flag = boxed;
const missing: Number = new Boolean();
const empty: String = {};
const date: Date = 1;
const pattern: string = new RegExp("abc");
function consume(value: number) {}
consume(boxed);
function wrong(): string { return new String("value"); }
"""),
    "indexed_callback_payloads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "events.ts": """\
export interface Payloads { text: string; count: number; "profile/change": { name: string } }
export interface Listeners {
    readonly on: <K extends keyof Payloads>(key: K, handler: (payload: Payloads[K]) => void) => void;
    readonly run: (fn: (value: string) => void) => void;
}
export interface Registry { listeners: Listeners }
""",
            "main.ts": """\
import * as E from "./events";
function test(first: E.Listeners, second: E.Registry["listeners"]) {
    const key = "count";
    first.on("text", x => { const wrong: number = x; });
    first.on(key, x => { const wrong: string = x; });
    first.on("profile/change", x => { const wrong: number = x.name; });
    second.on("text", x => { const wrong: number = x; });
    second.run(x => { const wrong: number = x; });
    second.on("count", n => { const ok: number = n; });
}
interface Factory { open: () => Generator<never, E.Registry["listeners"], unknown> }
function* create(options: { factory: Factory }) {
    const { factory } = options;
    const first = yield* factory.open();
    const second = yield* options.factory.open();
    first.on("count", value => { const wrong: string = value; });
    second.run(value => { const wrong: number = value; });
}
""",
        },
    ),
    "non_iterable_array_patterns": strict_project("""\
const [a, b] = { 0: "", 1: true };
let name1: string, flag: boolean;
[name1, flag] = { 0: "", 1: true };
function read([item] = 123) {
    const [value] = false;
}
for (const [first] of [1, 2]) {}
for (const [valid] of [[1], [2]]) {}
"""),
    "non_iterable_spreads": strict_project("""\
declare const source: string | number;
declare const untyped: unknown;
const copy = [...source, ...123, ...untyped, ...{ a: 1 }];
const ok = [..."text", ...new Set([true])];
if (typeof source === "string") { const narrowed = [...source]; }
if (Array.isArray(untyped)) { const narrowed = [...untyped]; }
declare const optional: number[] | null;
const bad = [...optional];
if (optional) { const narrowed = [...optional]; }
declare const mixed: string | string[] | number | symbol;
for (const item of mixed) {}
function read(value: string | null) {
    for (const letter of value) {}
    if (value) { for (const letter of value) {} }
}
"""),
    "inferred_set_iteration": strict_project("""\
const items = new Set(["abc"]);
items.forEach((value, key) => {
    const wrong: number = value;
    const same: string = key;
});
[...items].forEach(value => { const wrong: number = value; });
Array.from(items.values()).map(value => { const wrong: number = value; });
Uint8Array.from(items, value => { const wrong: number = value; return Number(value); });
"""),
    "typed_array_from_mapper": strict_project("""\
const bytes = Uint8Array.from(atob("YQ=="), ch => ch.charCodeAt(0));
Int32Array.from<string>(["3"], (value, index) => {
    const invalid: number = value;
    const text: string = index;
    return parseInt(value);
});
Uint8Array.from("abc", s => s);
Uint8Array.from([1], n => { return "invalid"; });
BigInt64Array.from([1, 2], n => BigInt(n));
BigInt64Array.from([1, 2], n => n);
"""),
    "dom_observer_callbacks": strict_project("""\
new IntersectionObserver((entries, observer) => {
    const text: string = entries.length;
    const size: number = observer.rootMargin;
    entries.forEach(entry => {
        const valid: boolean = entry.isIntersecting;
        const invalid: string = entry.time;
    });
    entries[0].missing;
    observer.disconnect();
});
new ResizeObserver(([entry]) => {
    const bad: string = entry.contentRect.width;
    const valid: number = entry.contentBoxSize.length;
});
new MutationObserver((records, observer) => {
    const wrong: number = records[0].type;
    records.some(record => {
        const text: string = record.oldValue;
        return record.addedNodes.length > 0;
    });
    observer.disconnect();
});
"""),
    "query_callback_returns_and_arity": strict_project("""\
function original(x: number): number { return x; }
const invalid: typeof original = x => "wrong";
const parse: typeof parseFloat = text => { return true; };
const invalidRequest: typeof fetch = (a, b) => 42;
const wrongAsync: typeof fetch = async (input, init) => "text";
const wrongPromise: typeof fetch = (input, init) => Promise.resolve(1);
const missingPromise: typeof fetch = (input, init) => new Response();
const tooMany: typeof fetch = async (input, init, more) => new Response();
const valid: typeof fetch = (input, init) => Promise.resolve(new Response());
"""),
    "callback_value_queries": strict_project("""\
function original(a: number, b: string) {}
const copy: typeof original = (a, b) => {
    const text: string = a;
    const wrong: number = b;
};
declare const source: (k: boolean) => number;
const checked = ((k) => { const s: string = k; return 1; }) satisfies typeof source;
const parse: typeof parseInt = (text, radix) => {
    const n: number = text;
    const base: number = radix;
    return 1;
};
"""),
    "fetch_query_parameters": strict_project("""\
const send = (async (input, init) => {
    const invalid: string = input;
    const required: RequestInit = init;
    init.method;
    if (init) { init.method; }
    const bad: number = init?.method;
    input.url;
    init?.missing;
    return new Response();
}) satisfies typeof fetch;
const valid: typeof globalThis.fetch = async (input, init) => new Response(init?.method);
"""),
    "readonly_class_writes": strict_project("""\
class Base {
    readonly x: number;
    static readonly count = 0;
    constructor(public readonly name: string) {
        this.x = 1;
        const nested = () => { this.x = 3; };
    }
    get label() { return this.name; }
    get pair() { return this.x; }
    set pair(n: number) {}
}
class Derived extends Base {
    constructor() { super("key"); this.x = 2; }
}
const item = new Derived();
item["x"] = 2;
item.label = "s";
item.pair = 2;
item.name = "s";
Base.count++;
"""),
    "enum_member_assignments": strict_project("""\
enum Signal { Red, Green, Blue = 4 }
enum Color { Red, Green }
enum Label { Red = "red", Green = "green" }
const invalid = 3;
let signal: Signal = Signal.Red;
signal = 4;
signal = invalid;
signal = Color.Red;
let red: Signal.Red = Signal.Green;
red = 1;
declare let text: string;
let label: Label = text;
label = "red";
"""),
    "enum_narrowed_member_unions": strict_project("""\
enum State { Open = "open", Closed = "closed", Pending = "pending" }
type Final = State.Open | State.Closed;
function check(state: unknown, final: Final) {
    let closed: State.Closed = final;
    if (state === State.Open) {
        closed = state;
        final = state;
    }
    if (state === State.Open || state === State.Closed) {
        final = state;
        closed = state;
    }
    switch (state) {
        case State.Open:
        case State.Closed:
            final = state;
            closed = state;
    }
}
"""),
    "enum_comparisons_and_guards": strict_project("""\
enum Signal { Red, Green, Blue = 4 }
enum Color { Red, Green }
type Primary = Signal.Red | Signal.Green;
function check(value: Signal, primary: Primary) {
    value === Color.Red;
    value === Signal.Green;
    value === 2;
    value === 4;
    primary === Signal.Blue;
    if (value !== Signal.Blue) value === Signal.Blue;
    if (value === Signal.Red || value !== Signal.Green) value === Signal.Green;
}
"""),
    "string_enum_comparisons": strict_project("""\
enum Level { High = "high", Low = "low" }
function check(level: Level) {
    if (level === "high") return level === Level.Low;
    if (level === "medium") return true;
    return level === Level.High;
}
"""),
    "enum_overload_selection": strict_project("""\
enum Choice { Yes, No, Maybe }
declare function read(x: Choice.Yes): string;
declare function read(x: Choice.No): boolean;
declare function read(x: Choice): number;
function check(x: Choice, pair: Choice.Yes | Choice.No) {
    let yes: string = read(Choice.Yes);
    let no: boolean = read(Choice.No);
    let anyChoice: number = read(x);
    let either: number = read(pair);
    let wrong: string = read(Choice.No);
}
"""),
    "enum_switch_exhaustiveness": strict_project("""\
enum Kind { Start, End, Unknown }
type Known = Kind.Start | Kind.End;
declare function unreachable(value: never): never;
function complete(kind: Known): string {
    switch (kind) {
        case Kind.Start: return "start";
        case Kind.End: return "end";
    }
    return unreachable(kind);
}
function incomplete(kind: Kind): string {
    switch (kind) {
        case Kind.Start: return "start";
        default: return unreachable(kind);
    }
}
function extra(kind: Known): number {
    switch (kind) {
        case Kind.Start: return 0;
        case Kind.Unknown: return 1;
    }
    return unreachable(kind);
}
"""),
    "enum_switch_optional_input": strict_project("""\
enum Tag { A = "a", B = "b" }
declare function reject(value: never): never;
function optional(tag?: Tag): number {
    switch (tag) {
        case Tag.A: return 0;
        case Tag.B: return 1;
    }
}
function explicit(tag: Tag | undefined): number {
    switch (tag) {
        case Tag.A: return 0;
        default: return reject(tag);
    }
}
"""),
    "enum_argument_mismatches": strict_project("""\
enum Kind { A, B, C }
enum Other { A, B }
type Pair = Kind.A | Kind.B;
declare function pair(value: Pair): void;
declare function first(value: Kind.A): void;
declare const item: Pair;
first(item);
first(Kind.B);
pair(Kind.C);
pair(Other.A);
pair(0);
pair(3);
"""),
    "enum_member_assignment_flow": strict_project("""\
enum Status { Waiting, Ready }
enum Phase { Waiting, Ready }
function check(condition: boolean) {
    let value = Status.Waiting;
    value = 1;
    let ready: Status.Ready = value;
    let waiting: Status.Waiting = value;
    if (condition) value = Status.Waiting;
    ready = value;
    value = Phase.Waiting;
}
"""),
    "enum_namespace_compatibility": strict_project("""\
namespace Source { export enum Result { Yes, No } }
namespace Same { export enum Result { Yes, No, Maybe } }
namespace Short { export enum Result { Yes } }
namespace Changed { export enum Result { Yes, No = 2 } }
declare let result: Source.Result;
let compatible: Same.Result = result;
let shorter: Short.Result = result;
let different: Changed.Result = result;
"""),
    "enum_namespace_writes": strict_project("""\
enum Direction { Up, Down }
Direction.Up++;
Direction["Down"] = 1;
Direction[0] = "Down";
namespace Values { export const id = 1; export let counter = 0; }
Values.id = 2;
Values["id"]++;
Values.counter = 3;
"""),
    "contextual_binding_field_narrowing": strict_project("""\
class Item { checked = false; }
[{checked: true}, {checked: null}].forEach(({checked}) => {
    const item = new Item();
    if (checked !== null) item.checked = checked;
    item.checked = checked;
});
declare const rows: {id: number | null}[];
rows.forEach(({id}) => {
    if (id !== null) {
        const valid: number = id;
        const wrong: string = id;
    }
    const missing: number = id;
});
"""),
    "class_field_reads_and_writes": strict_project("""\
class Base {
    count = 1;
    static label: string | undefined;
    value?: number;
    guarded() {
        if (Base.label !== undefined) Base.label = undefined;
        if (Base.label) { const text: string = Base.label; }
        if (this.value !== undefined) { const n: number = this.value; }
        this.value = 1;
        const n: number = this.value;
    }
    unguarded() { const n: number = this.value; }
}
class Derived extends Base {
    method() {
        const text: string = this.count;
        this.count = "invalid";
    }
}
const item = new Derived();
const wrong: string = item.count;
item["count"] = "invalid";
Base.label = 42;
"""),
    "accessor_visibility_order": strict_project("""\
class SetterFirst {
    private set value(v: number) {}
    get value() { return 1; }
}
class GetterFirst {
    get value() { return 1; }
    private set value(v: number) {}
}
const a = new SetterFirst();
const b = new GetterFirst();
a.value;
b.value;
a.value = 2;
b.value = 2;
a.value += 2;
b.value++;
class Invalid {
    private get first() { return 1; }
    protected set first(v: number) {}
    set second(v: number) {}
    protected get second() { return 1; }
}
"""),
    "private_identifier_visibility": strict_project("""\
class Base {
    #value = 1;
    static #secret() {}
    get #prop() { return this.#value; }
    read(other: Derived) { return () => other.#value; }
}
class Derived extends Base {
    #value = 2;
    readOwn() { return this.#value; }
    readBase(other: Base) { return other.#value; }
    readProp() { return this.#prop; }
}
Base.#secret();
new Base().#value = 0;
new Derived().#value;
"""),
    "private_identifier_optional_chain": strict_project("""\
class C { #field = 1; read(c?: C) { return c?.#field; } }
"""),
    "private_identifier_declarations": strict_project("""\
class C {
    #value = 1;
    static #value() {}
    private #secret = 0;
    #constructor() {}
    [(function (x: C) { return x.#value; }, "key")]() {}
}
interface Row { #value: number; }
const invalid = { #value: 1, #method() {} };
"""),
    "private_identifier_invalid_bindings": strict_project("""\
var #value = 1;
function read(#arg: unknown) { return #arg; }
"""),
    "merged_class_access": strict_project("""\
class Service {
    private static secret = 1;
    static tag = "public";
    protected key = 0;
}
namespace Service { export const value = Service.secret; }
Service.secret;
Service["secret"];
Service.value;
Service.tag;
var current = new Service();
current.key;
current.missing;
namespace Data { export class Row { private id = 1; } }
let row = new Data.Row();
row.id;
"""),
    "class_receiver_guards": strict_project("""\
class Base {
    isChild(): this is Child { return this instanceof Child; }
    isOther = (): this is Other => this instanceof Other;
}
class Child extends Base { child() {} }
class Other extends Base { other() {} }
let base = new Base();
if (base.isChild()) { base.child(); base.other(); }
else if (base.isOther()) { base.other(); base.child(); }
base.child();
"""),
    "inferred_class_member_names": strict_project("""\
class Pair<T, U> { value?: T }
class Box<T> { constructor(public item: T) {} }
class Defaulted<T = string> {}
class Constrained<T extends number> {}
class Circular<T> extends Circular<string> {}
(new Pair).missing;
new Pair().value;
const box = new Box(1);
box.item;
box.absent;
new Defaulted().absent;
new Constrained().absent;
new Circular().absent;
"""),
    "generic_class_member_names": strict_project("""\
class Pair<T, U extends string> {
    private static key = 1;
    #id = 1;
    constructor(public arg1: T, public arg\\u0032: U) {}
}
Pair.key;
var pair = new Pair<number, string>(1, "");
pair.arg\\u0031;
pair.arg2;
pair.#id;
"""),
    "class_destructuring_visibility": strict_project("""\
class RecordBase {
    private id = 1;
    protected state = 0;
    private static key = "id";
    read() { const { id, state } = this; }
}
class Derived extends RecordBase {
    read() { const { id, state } = this; }
}
const field = "id";
let record = new RecordBase();
const { [field]: value, state, missing } = record;
const { key } = RecordBase;
function read({ id, state }: RecordBase) {}
const getId = ({ "id": id }: RecordBase) => id;
let result = 0;
([{ record: { [field]: result } }] = [{ record: new RecordBase() }]);
"""),
    "class_member_visibility": strict_project("""\
class Base {
    constructor(private key: string) {}
    private static count = 0;
    protected id = 1;
    private method() { return this.key; }
    read(value: Base) { return () => value.method(); }
}
class Derived extends Base {
    f(other: Base, child: Derived) {
        other.id;
        child.id;
        this.id;
        this.method();
        this.key;
        Base.count;
    }
}
const item = new Derived("key");
item.id;
item.key;
item["key"];
"""),
    "super_member_access": strict_project("""\
abstract class Base {
    abstract value(): number;
    field = 1;
    private secret() {}
    static version = 1;
    get label() { return "name"; }
}
class Derived extends Base {
    value() { return super.value(); }
    method() {
        const invalid: string = super.field;
        super.secret();
        super.missing;
        super.version;
        return super.label;
    }
    static method() { return super.version; }
}
"""),
    "super_member_and_constructor_scopes": strict_project("""\
super();
function f() { return super.x; }
class Base {
    constructor() { super(); }
    key() { return "name"; }
}
class Derived extends Base {
    constructor() { const nested = () => super(); nested(); }
    [super.key()]() {}
    method() {
        function nested() { return super.key(); }
        const valid = () => super.key();
        super();
    }
}
class Direct extends Base { constructor() { super(); super.key(); } }
class NoPrototype extends null { constructor() { super(); } }
"""),
    "derived_receiver_flow": strict_project("""\
class Base { constructor(...args: unknown[]) {} method() {} }
class Branch extends Base {
    constructor(flag: boolean) {
        if (flag) super();
        this.method();
        super.method();
    }
}
class Complete extends Base {
    constructor(flag: boolean) {
        if (flag) super(); else super();
        this.method();
    }
}
class Arguments extends Base {
    constructor(value: unknown = this) {
        const deferred = () => this;
        super(value, this, super.method(), deferred);
        this.method();
    }
}
"""),
    "downlevel_super_placement": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
class Base { constructor(value?: unknown) {} read() {} }
class Initialized extends Base { x = 1; constructor() { this.x = 2; super(); } }
class Parameter extends Base { constructor(public x: number) { super.read(); super(); } }
class Private extends Base { #key = 1; constructor(flag: boolean) { if (flag) super(); else super(); } }
class Deferred extends Base { x = 1; constructor() { const read = () => this.x; (super(read)); } }
class Branch extends Base { constructor(flag: boolean) { if (flag) super(); else super(); } }
class Argument extends Base { x = 1; constructor() { super(this); } }
const Expression = class extends Base { x = 1; constructor() { while (true) { super(); break; } } };
class Outer extends Base { cls = Base; constructor() { class Inner extends this.cls {} super(); } }
const Receiver = class extends Base { x = 1; constructor() { super(this); this.x++; } };
""",
        },
    ),
    "constructor_receiver_and_returns": strict_project("""\
class Base<T, U> {}
class Invalid extends Base<number, string> { constructor() { new super(); this; } }
class Nested extends Object { x = 1; constructor() { class Inner { self = this; } if (true) super(); } }
class ReturnCall extends Object { constructor() { return super(); } }
class Empty { constructor() { return 1; } }
class Member { read() {} constructor() { return 1; } }
class Correct { x = 1; constructor() { return { x: 2 }; } }
class Bare { constructor() { return; } }
"""),
    "inherited_constructor_signatures": strict_project("""\
class Base {
    constructor(a: number);
    constructor(a: string, b?: boolean);
    constructor(a: string | number, b?: boolean) {}
}
class Derived extends Base {}
new Derived();
new Derived("ok", true);
new Derived(false);
new Derived(1, true, "extra");
class Child extends Derived {
    constructor() { super("key", 1); }
}
namespace Scoped {
    class Parent { constructor(n: number) {} }
    class Child extends Parent {}
    new Child();
    new Child(1);
}
"""),
    "invalid_index_keys": strict_project("""\
declare const table: any;
declare const key: string | null | undefined;
declare const flag: boolean;
declare const list: string[];
table[key];
if (key != null) table[key];
table[flag];
table[null] = 3;
table[list];
table[{}];
table[() => {}];
table[Symbol.iterator];
type Invalid = any[[]];
type UnknownKey = any[unknown];
type Valid = any[string | number];
"""),
    "switch_case_comparability": strict_project("""\
class Constructor {}
switch (0) {
    case 0: break;
    case 1: break;
    case Constructor: break;
    case "hello": break;
}
switch (`abc${0}`) { case `abc0`: break; case "abc": break; }
function choose(kind: "open" | "closed", count: number | "many", name: string | null) {
    switch (kind) { case "open": break; case "unknown": break; }
    switch (count) { case 42: break; case "many": break; case false: break; }
    switch (name) { case true: break; case null: break; case "a": break; }
    if (kind === "closed") return;
    switch (kind) { case "closed": break; }
}
function compare(x: 4 | 2, y: string | number, z: true | false) {
    switch (x) { case 1: break; case 4: break; }
    switch (y) { case false: break; case 1: break; }
    switch (z) { case true: break; case "a": break; }
}
"""),
    "inferred_property_access": strict_project("""\
const person = { name: "Ann", age: 24 };
person.name;
person.nme;
person.missing = 1;
if ("extra" in person) person.extra;
const values = ["one", 2];
values.lenght;
values.unknown;
[1, 2, 3].missing();
({ done: true }).wrong;
interface Named { name: string }
declare const entry: Named;
entry.nam;
"""),
    "structural_property_access": strict_project("""\
declare const entry: {test: string} | {};
if (`test` in entry) entry.test.slice(0);
declare function delegate(method: (...args: any[]) => any): void;
delegate(function (first, second) { first.node; second.node; });
function inspect(item: { name: string }, items: number[], value: string | Promise<string>) {
    item.nme;
    item.missing = 1;
    if ("missing" in item) item.missing;
    items.lenght;
    items.missing = 1;
    value.then(() => {});
    if (typeof value !== "string") value.then(() => {});
}
function visit(arg: { rows: number[] | string }) {
    if (Array.isArray(arg.rows)) arg.rows.map(n => n);
}
declare const date: Date, lookup: Map<number, string>;
date.wrong;
lookup.wrong;
"""),
    "repeated_generic_argument_results": strict_project("""\
declare function choose<T>(a: T, b: T): T;
declare function bounded<T extends number>(a: T, b: T): T;
const a: string = choose(1, 2);
const b: string = choose(1, 1);
const c: string = choose(1, null);
const d: boolean = choose(choose("s", "t"), "u");
const ok: 1 | 2 = choose(1, 2);
const e: number = bounded("bad", 1);
function local() {
    const result: string = choose(true, false);
    const n: number = choose("one", "two");
}
"""),
    "repeated_generic_argument_inference": strict_project("""\
declare function choose<T>(a: T, b: T): T;
function consume<T>(a: T, b: T) {}
function collect<T>(a: T, b: T) { return [a, b]; }
function either<T>(a: T, b: T) { return a || b; }
function bounded<T extends string | number>(a: T, b: T) {}
const select = <T>(a: T, b: T) => a;
declare function triple<T>(a: T, b: T, c: T): T;
declare function pair<T, U>(a: T, b: U, c: T, d: U): void;
declare let n: number;
choose(1, 2);
choose(-1, "text");
choose(true, false);
choose(n, "bad");
choose(null, 2);
choose({ a: 1 }, 2);
consume("text", 3);
collect(1, "bad");
either(1, "bad");
bounded(1, "text");
bounded(true, 1);
select(1, false);
triple("one", "two", false);
pair(1, true, 2, "text");
"""),
    "callback_alias_assignments_and_yields": strict_project("""\
type Callback = (value: string) => number;
type Wrong = (item: number) => boolean;
declare const wrong: Wrong;
declare const good: (s: string) => number;
declare const tooMany: Iterable<(text: string, count: number) => number>;
declare function consume(cb: Callback): void;
declare function callbacks(): Generator<(s: string) => boolean>;
let assigned: Callback = wrong;
consume(wrong);
consume(good);
function* outer(): Generator<Callback> {
    yield good;
    yield wrong;
    yield* tooMany;
    yield* callbacks();
    yield* function* (): Generator<(x: number) => string> { yield x => x.toFixed(); }();
}
"""),
    "generator_contextual_callbacks": strict_project("""\
type Callback = (value: string) => number;
const items: Iterable<Callback> = [x => { const wrong: number = x; return x.length; }];
function* callbacks(): Iterator<Callback> {
    yield* [x => { const wrong: boolean = x; return x.length; }];
    yield* function* () { yield y => { const wrong: number = y; return 0; }; }();
    yield* { *[Symbol.iterator]() { yield z => { const wrong: boolean = z; return 0; }; } };
}
function* nested(): Generator<Iterable<Callback>> {
    yield (function* () { yield x => { const wrong: number = x; return x.length; }; })();
}
type MaybeGenerator = () => (number | Generator<Callback, Callback, void>);
declare function infer<T>(make: () => Generator<T>): void;
infer(function* () { yield null; });
const make: MaybeGenerator = function* () {
    yield x => { const wrong: number = x; return 0; };
    return y => { const wrong: boolean = y; return y.length; };
};
"""),
    "generator_handler_context_payload": strict_project("""\
interface Box<out V> { readonly value: V }
declare function run<Y extends Box<any>, A>(f: () => Generator<Y, A>): Box<A>;
interface Action<K extends string, P, R> { readonly kind: K; readonly data: P; readonly output: R }
interface Tagged { readonly kind: string }
type Input<T> = T extends Action<infer Key, infer Data, infer Out> ? Data : never;
type Handle<T extends Tagged> = (payload: Input<T>) => string;
type Handlers<S extends Tagged> = { readonly [C in S as C["kind"]]: Handle<C> };
interface Group<B extends Tagged> { add<H extends Handlers<B>>(e: Box<H>): unknown }
declare const actions: Group<Action<"Open", number, string>>;
actions.add(run(function* () {
    return { Open: id => {
        const valid: number = id;
        const wrong: string = id;
        return id.toFixed();
    } };
}));
"""),
    "generator_handler_context_named_key": strict_project("""\
interface Task<R> { readonly result: R }
declare function build<V>(f: () => Generator<never, V>): Task<V>;
interface Message<Body, Key extends string> { content: Body; name: Key }
type Payload<M> = M extends Message<infer P, infer K> ? P : never;
type Listener<M> = (text: Payload<M>) => void;
type Options<M extends { name: string }> = { [Event in M as Event["name"]]: Listener<Event> };
interface Bus<E extends { name: string }> { use<T extends Options<E>>(value: Task<T>): void }
declare const bus: Bus<Message<string, "Send">>;
bus.use(build(function* () { return { Send: text => text.toUpperCase() }; }));
bus.use(build(function* () { return { Send: text => text.unknownMember }; }));
"""),
    "mapped_index_field_factory": strict_project("""\
interface Entry { (...args: any[]): void; action: Function }
type Registry<R> = R & { [P in keyof R]: Entry };
declare function create<S>(): Registry<S>;
function invoke<T>(name: keyof T) {
    const registry = create<T>();
    registry[name].action.call(null);
    registry[name].action.missing(1);
}
"""),
    "mapped_index_field_members": strict_project("""\
interface Entry { action: Function; other: { run(): void } }
type Registry<T> = T & { [K in keyof T]: Entry };
function invoke<T>(items: Registry<T>, name: keyof T) {
    items[name].other.run();
    items[name].action.bind(null);
    items[name].action.applly;
}
"""),
    "mapped_index_field_presence": strict_project("""\
interface Entry { action: Function }
type Registry<R> = R & { [P in keyof R]: Entry };
function read<T>(items: Registry<T>, name: keyof T) {
    if ("extra" in items[name].action) {
        items[name].action.extra;
        items[name].action.missing;
    }
    items[name].action.extra;
}
"""),
    "remapped_handler_key_identity": strict_project("""\
declare function visit<T extends object>(data: T, handlers: {
    [P in keyof T as P]: (value: T[P], prop: P) => void
}): void;
visit({ count: 0, name: "" }, {
    count: (v, k) => { v.toFixed(); const key: "count" = k; },
    name: (v, k) => { v.toUpperCase(); const wrong: "count" = k; }
});
"""),
    "remapped_handler_key_filter": strict_project("""\
declare function visit<T extends object>(data: T, handlers: {
    [P in keyof T as T[P] extends string ? P : never]: (value: T[P], prop: P) => void
}): void;
visit({ count: 0, name: "" }, { name: (v, k) => v.toUpperCase() });
visit({ count: 0, name: "" }, { name: (v, k) => v.toFixed() });
visit({ count: 0, name: "" }, { count: (v, k) => {} });
"""),
    "computed_callback_key_literal": strict_project("""\
declare function getName(): "update";
declare function match<T>(r: { [K in keyof T]: ({key}: {key: K}) => void }): void;
match({ [getName()]: ({key}) => {} });
match({ [getName()]: ({missing}) => {} });
match({ [getName()]: item => item.bad });
match({ [getName()]: item => item.key.toFixed() });
"""),
    "computed_callback_key_selector": strict_project("""\
type Fields = { total: number, label: string };
type Format = { [K in keyof Fields]: (x: Fields[K]) => Fields[K] };
const pick = <P extends string>(p: P): P => p;
const valid: Format = { [pick("total")]: x => x, label: x => x.toUpperCase() };
const invalid: Format = { [pick("total")]: x => x.toUpperCase(), label: x => true };
"""),
    "computed_callback_key_broad": strict_project("""\
declare function getName(): string;
declare function match<T>(r: { [K in keyof T]: ({key}: {key: K}) => void }): void;
match({ [getName()]: ({key}) => {} });
"""),
    "computed_index_callback_context": strict_project("""\
interface Handlers {
    [name: string]: (value: string) => number;
    [index: number]: (value: any) => number;
}
declare const key: string;
const handlers: Handlers = {
    ["" + 1](value) { const wrong: number = value; return value.length; },
    [+"2"]: value => { const allowed: number = value; return value; },
    [key]: value => { const wrong: boolean = value; return value.length; }
};
const records: Record<string, (item: string) => number> = {
    [key]: item => { const wrong: number = item; return 0; }
};
const unmatched: { [k: number]: (x: string) => number } = { [key]: x => x.length };
"""),
    "computed_binding_key_types": strict_project("""\
declare let key: unknown;
declare let flag: boolean;
declare const table: any;
if (typeof key === "symbol") table[key];
if (key instanceof Date) {
    table[key];
    const wrong: number = key;
}
if (flag) table[flag];
table[Symbol.for];
function f({ [true]: a, [null]: b }: any) {}
function g({ [missing]: value }: {}) {}
const arrow = ({ [false]: field }: any) => field;
"""),
    "generic_contextual_method": strict_project("""\
interface Operations<K> {
    run: <A>(key: K, input: A) => void;
    visit: <K>(input: K) => void;
}
const ops = {
    run: (key, input) => {
        const valid: string = key;
        const wrong: number = key;
        const unrelated: string = input;
    },
    visit: input => { const shadowed: string = input; },
} satisfies Operations<string>;
"""),
    "generic_structural_returns": strict_project("""\
interface NodeRef<T> { next: T }
function callable<T extends (p: string) => number>(x: T): T { return undefined; }
function elements<T extends string[]>(): T { return null; }
function recursive<T extends NodeRef<T>>(): T { return null; }
function valid<T extends string[]>(x: T): T { return x; }
class Outer<T> { make(): NodeRef<T[]> { return null; } }
"""),
    "generic_primitive_assignment_constraints": strict_project("""\
function test<A extends boolean, B extends string | number, C extends Date>(a: A, b: B, c: C) {
    const invalid: number = a;
    const text: string = b;
    const valid: boolean = a;
    const alsoInvalid: string = c;
}
interface Actions<K> {
    use: <T extends number | undefined>(key: K, value: T) => void;
}
const actions: Actions<string> = {
    use: (key, value) => {
        const valid: string = key;
        const invalid: number = value;
    }
};
"""),
    "generic_method_parameter_count": strict_project("""\
interface Operations<K> {
    run: <A>(key: K, input: A) => void;
    visit: <T extends string>(input: T) => void;
}
const ops: Operations<string> = {
    run: (key, input, extra) => {},
    visit: (input, extra) => input,
};
"""),
    "union_argument_literal_display": strict_project("""\
declare function flag(value?: boolean): void;
declare function key(value: string | number | null): void;
const one = 1;
let variable = 2;
flag(one);
flag(variable);
flag(-3);
flag("false");
flag(undefined);
key(true);
key(null);
"""),
    "bare_super_syntax": strict_project("""\
class C { method() { return super; } }
function f() { return super?.x; }
"""),
    "computed_type_value_namespace": strict_project("""\
namespace Api {
    export function use(arg: { [number]: string }) {}
    export interface Options { [boolean]: string }
}
"""),
    "computed_type_value_library": strict_project("""\
export {};
type Options = { [PropertyKey]: string };
interface Target { [Partial]: number }
"""),
    "computed_type_value_suggestion": strict_project("""\
export {};
const key = Symbol();
interface Options { [keey]: string }
"""),
    "computed_type_value_shadow": strict_project("""\
export {};
const number = "index";
type RecordKey = "a" | "b";
type Options = { [number]: string };
type Invalid = { [RecordKey]: number };
"""),
    "computed_type_member_expressions": strict_project("""\
function key<T>() { return "key"; }
interface Methods<T> {
    [key<T>()](): void;
    ["x" + "y"]: number;
    [Symbol.iterator](): Iterator<number>;
}
type ObjectLiteral = { [1 + 1]: string; };
"""),
    "invalid_import_type_specifiers": strict_project("""\
type First = import({ x: 12 });
type Second = typeof import(42);
export * from notAString;
"""),
    "empty_type_parameters_and_trailing_variables": strict_project("""\
class A<> { method<>() {} }
interface I<> { fn<>(): void; }
type Alias<> = string;
function empty<>() { var x,; }
let [a] = [1],;
const b = 2,
"""),
    "async_declaration_modifiers": strict_project("""\
async interface Invalid {}
async class Wrong {}
class Accessors {
    async get value() { return 1; }
    async set value(x: number) {}
}
async type => type;
"""),
    "destructuring_without_initializer": strict_project("""\
declare const { allowed }: { allowed: number };
var [left, right], { key: renamed }, initialized = 1;
const { typed }: { typed: string };
function local() {
    let [item, fallback = 2];
    const {};
    var [];
    for (const { value } of [{ value: 1 }]) {}
}
"""),
    "invalid_catch_initializers": strict_project("""\
try {} catch (error = 1) {}
try {} catch ({ message } = { message: "x" }) {}
try {} catch (invalid: Error = new Error()) {}
"""),
    "invalid_declaration_modifiers": strict_project("""\
class C {
    constructor(public static x: number, declare y: string) {}
    static const flag = 1;
    const: number = 1;
}
class SeparateFields {
    const
    value = 1;
}
interface Shape {
    public x: number;
    override read(): void;
    private: boolean;
    y: number = 1;
}
type Options = { readonly z: number = 2; static field: string; };
function invalid(async x: number, accessor y: string) {}
"""),
    "misplaced_const_parameter": strict_project("""\
function invalid(const parameter: number) {}
"""),
    "untyped_interface_initializer": strict_project("""\
interface Invalid { value = 2; }
"""),
    "union_and_literal_call_constraints": strict_project("""\
function needObject<T extends object>(value: T) {}
function needNumber<T extends number>(value: T) {}
function notNull<T extends {}>(value: T) {}
function both<T extends string, U extends object>(left: T, right: U) {}
declare const source: string | number;
const bad: object = source;
needObject(source);
needObject<string | undefined>("x");
needNumber<string | number>(1);
needNumber<1>(2);
both<number, boolean>(1, true);
notNull(1);
notNull(null);
notNull<undefined>(undefined);
const arrow = <T extends object>(value: T) => value;
arrow(undefined);
"""),
    "direct_generic_call_constraints": strict_project("""\
function take<T extends object>(x: T) {}
take(1);
take<object>("bad");
take<number>(2);
take<{}>(1);
take<string[]>([]);
take(() => true);
const arrow = <T extends object>(value: T) => value;
arrow(null);
arrow<boolean>(true);
function pair<T, U extends T>(a: T, b: U) {}
pair<number, string>(1, "");
pair<number>(1, 2);
pair<number, number>(1, "bad");
function primitive<T extends number | string>(x: T) {}
primitive(false);
primitive<boolean>(true);
function optional<T extends number>(x?: T) {}
optional(undefined);
optional("bad");
"""),
    "constructor_and_alias_constraints": strict_project("""\
class Box<T extends object> { value!: T; }
const a = new Box<number>();
const b = new Box<string[]>();
const c = new Box<{}, {}>();
type Wrapper<T extends object> = { value: T };
type Wrong = Wrapper<string>;
type Right = Wrapper<number[]>;
"""),
    "diagnostics_at_argument_position": strict_project("""\
declare function consume(value: object): void;
let input: boolean;
consume(input);
"""),
    "nonprimitive_scalar_targets": strict_project("""\
declare const source: object;
let flag = true;
flag = source;
function use(value: object): number { return value; }
declare function consume(value: string): void;
consume(source);
consume({ name: "test" });
const one: 1 = source;
const union: string | number = source;
const literal: "ok" = ["ok"];
const mixed: number = [0, "hello"];
const empty: boolean = [];
const numericKey: string = { "0": "hello" };
const allowed: object = [1, 2];
"""),
    "invalid_string_and_template_escapes": strict_project(r"""
const text = "\u{110000}\x1\u{}\u{35";
const value = `\u{10ffff}\u00${1}\xA${0}\u{fffffff}`;
declare const tag: any;
tag`\u{}\xX${"\x"}\u`;
"""),
    "raw_template_escapes": strict_project(r"""
declare const tag: any;
tag`\x\u\u{}${1}\u{abcdef}`;
const valid = "\\u{110000}\x00\uABCD\u{000000000000010FFFF}";
"""),
    "nullable_pipeline_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A>(this: S, stage: (self: S) => A): A;
}
export interface Job<A, E> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
    readonly error: E;
}
export declare const make: <A>(value: A) => Job<A, never>;
export interface Provider<S> {
    run<A, E>(f: (service: S) => Job<A, E>): Job<A, E | Error>;
}
declare const marker = "tag";
export interface Store {
    readonly [marker]: typeof marker;
    list(path: string): Job<ReadonlyArray<string>, Error>;
}
export declare const provider: Provider<Store>;
export declare const recover: {
    <E, B>(fallback: (error: E) => B): <A>(job: Job<A, E>) => Job<B | A, never>;
    <A, E, B>(job: Job<A, E>, fallback: (error: E) => B): Job<A | B, never>;
};
""",
            "main.ts": """\
import { make, provider, recover } from "./api";
function* read() {
    const names = yield* make(["x"]).pipe(recover(() => undefined));
    names?.map(name => { const bad: number = name; });
    const ids = yield* make([1]).pipe(recover(() => null));
    if (ids) ids.map(id => { const ok: number = id; const bad: string = id; });
    const files = yield* provider.run(store => store.list(".")).pipe(recover(() => undefined));
    files?.map(file => { const bad: boolean = file; });
    const counts = yield* provider.run(() => make([1]));
    counts.map(count => { const bad: string = count; });
    provider.run(store => store.missing());
    provider.run(store => store.listt("."));
    provider.run(store => {
        if ("extra" in store) store.extra;
        store.tag;
        return store.list(".");
    });
}
""",
        },
    ),
    "distributed_union_matcher_inputs": (
        ["-p", "tsconfig.json", "--noEmit"], "dist", {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "lib.d.ts": """\
type Flat<T> = { [P in keyof T]: T[P] } extends infer B ? B : never;
export type Events<A> = keyof A extends infer T ? T extends keyof A ?
  Flat<{ readonly kind: T } & { readonly [K in keyof A[T]]: A[T][K] }> : never : never;
type Dispatch<A extends {readonly kind:string}> = {
  readonly visit: {
    <C extends { readonly [T in A["kind"]]: (payload: Extract<A,{readonly kind:T}>) => any }>(cases:C): (value:A)=>unknown;
    <C extends { readonly [T in A["kind"]]: (payload: Extract<A,{readonly kind:T}>) => any }>(value:A,cases:C):unknown;
  }
};
export declare const dispatch: <A extends {readonly kind:string}>() => Dispatch<A>;
""",
            "data.ts": """\
import {Events,dispatch} from "./lib";
export type Signal=Events<{On:{url:string;port:number};Off:{};}>;
export const Signal=dispatch<Signal>();
""",
            "main.ts": """\
import * as model from "./data";
declare let s:model.Signal;
model.Signal.visit(s,{On:({url,port})=>url+port,Off:()=>""});
model.Signal.visit(s,{On:(p)=>p.url,Off:p=>p.kind});
model.Signal.visit(s,{On:({url,nope})=>url.toFixed(),Off:()=>0});
model.Signal.visit(s,{On:(p)=>p.nonsense,Off:p=>p.url});
model.Signal.visit({On:({url})=>url,Off:()=>""});
""",
        },
    ),
    "tagged_constructor_handler_inputs": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Pipeable {
    pipe<S, A>(this: S, stage: (self: S) => A): A;
}
export interface Job<out A, out E> extends Pipeable {
    [Symbol.iterator](): Generator<never, A, unknown>;
    readonly error: E;
}
export declare const tagged: <K extends string>(kind: K) =>
    new <F extends object = {}>(fields: F) => Error & { readonly kind: K } & Readonly<F>;
export declare const reject: <E>(error: E) => Job<never, E>;
export declare const recover: {
    <E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(cases: Cases): <A>(job: Job<A, E>) => Job<A, never>;
    <A, E, Cases extends { [K in Extract<E, { kind: string }>["kind"]]?: (error: Extract<E, { kind: K }>) => number }>(job: Job<A, E>, cases: Cases): Job<A, never>;
};
""",
            "model.ts": """\
import { tagged, Job } from "./api";
export class Failure extends tagged("denied")<{ code: number }> {}
export declare function load(): Job<true, Failure>;
""",
            "main.ts": """\
import { tagged, Job, recover, reject } from "./api";
import { Failure, load } from "./model";
class Missing extends tagged("missing")<{ path: string }> {}
declare const source: Job<number, Missing | Failure>;
source.pipe(recover({
    missing: e => { const wrong: number = e.path; return 0; },
    denied: e => { const wrong: string = e.code; return e.code; },
}));
recover(load(), { denied: e => { const wrong: string = e.code; return 0; } });
reject(new Missing({ path: "x" })).pipe(recover({ missing: e => { const wrong: number = e.path; return 0; } }));
""",
        },
    ),
    "generic_property_access": strict_project("""\
function read<T>(x: T) {
    x.missing;
    x.toString();
    x?.missing;
    x!.missing;
    if (x != null) {
        x.toString();
        x.bad;
    }
    if (Array.isArray(x)) return x.length;
    if (typeof x === "object" && x !== null && "field" in x) return x.field;
}
function known<T extends { value: string }>(x: T) {
    const invalid = x.other;
    return x.value;
}
function maybe<T>(x: T | undefined) { return x.value; }
function checked<T>(x: T) {
    const alias = x;
    alias.bad;
    if (x !== null) x.name;
    if (x !== undefined) x.name;
    if (x !== null && x !== undefined) x.name;
    if (typeof x === "object" && x !== null) {
        x.toString();
        x.bad;
    }
}
const inferred = <T>(x: T) => x.name;
"""),
    "awaited_factory_instance": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"ESNext","moduleResolution":"bundler","strict":true},"files":["main.ts"]}',
            "model.ts": """\
declare class Base<T> { release(): void }
export declare class Ref extends Base<"img"> { width: number; height: number }
export declare class Context { render(): Promise<Ref> }
export declare const manager: { open(uri: string): Context }
""",
            "main.ts": """\
import { manager } from "./model";
async function load(path: string) {
    const ref = await manager.open(path).render();
    const width: number = ref.width;
    const bad: string = ref.height;
    const text: string = ref;
    ref.release();
}
async function reload(path: string) {
    const { manager } = await import("./model");
    let ref = await manager.open(path).render();
    ref = await manager.open(path).render();
    const bad: boolean = ref.width;
    ref.release();
}
""",
        },
    ),
    "enum_object_receivers": strict_project("""\
namespace Palette { export enum Color { Red, Blue } }
const colors = Palette.Color;
const red = colors.Red;
colors.Green;
function use(c: typeof Palette.Color) { return c.Red + c.Invalid; }
const typed: typeof Palette.Color = Palette.Color;
typed.Blue;
let pending: typeof Palette.Color;
pending.Red;
pending = typed;
pending.Blue;
Palette.Color.Red.Blue;
"""),
    "primitive_member_errors": strict_project("""\
function invalid(n: number, s: string, opt?: boolean) {
    n.length;
    n.toFixd();
    s.lenght;
    s.toFixed();
    opt.name;
    opt?.name;
    n.toFixed(2);
    s.toLocaleLowerCase();
    s.slice(0).toUpperCase();
}
const greeting = "hi";
greeting.nope;
const mask = 1n;
mask.invalid;
[1, 2].map(n => n.length);
function constrained<T extends number>(n: T) { return n.length; }
function union(value: number | string) { return value.length; }
"""),
    "enum_member_receivers": strict_project("""\
enum Color { Red, Blue }
const red = Color.Red;
red.toFixed();
red.Blue;
Color.Blue.Red;
function read(color: Color) { return color.Blue; }
function generic<T extends Color>(color: T) { return color.Red; }
"""),
    "projected_property_access": strict_project("""\
interface Item { title?: string; age: number; code: string }
function details(item: Pick<Item, "title" | "code"> | null) {
    const unsafe = item.age;
    const optional = item?.age;
    if (!item) return;
    const typo = item.titel;
    if ("age" in item) return item.age;
    return item.code;
}
function omitted(item: Omit<Item, "age">) {
    const hidden = item.age;
    const missing = item.other;
    return item.toString();
}
"""),
    "nullable_imported_key_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": "export interface Item { title?: string; code: string; age: number }",
            "main.ts": """\
import type { Item } from "./model";
function picked(item: Pick<Item, "title" | "code"> | null | undefined) {
    if (!item) return;
    const wrong: number = item.code;
    const hidden = item.age;
    (item.title ?? "").split("/").filter(part => {
        const valid: string = part;
        const bad: number = part;
        return true;
    });
}
function omitted(item: undefined | Omit<Item, "age">) {
    const unsafe = item.code;
    if (item) { const wrong: boolean = item.code; }
}
""",
        },
    ),
    "intl_format_callback_types": strict_project("""\
function parts(date: Date, formatter: Intl.DateTimeFormat) {
    const text = formatter.format(date);
    text.split("-").map(part => {
        const valid: string = part;
        const invalid: number = part;
    });
    const range: boolean = formatter.formatRange(date, date);
}
const numbers = Intl.NumberFormat();
const wrong: number = numbers.format(1);
numbers.formatToParts(1).map(part => {
    const value: string = part.value;
    const invalid: number = part.value;
});
new Intl.DateTimeFormat().formatToParts().find(part => part.type === "year");
function shadowed(Intl: any) {
    Intl.NumberFormat().format(1).split(",").map(untyped => untyped);
}
"""),
    "heritage_clauses": strict_project("""\
class Base {}
interface Contract {}
class Both extends Base, Unknown {}
class Repeated extends Base extends Unknown {}
class Multiple implements Contract implements Unknown {}
class Order implements Contract extends Base {}
class Trailing extends Base, implements Contract, {}
class Empty extends implements Contract {}
interface Wrong implements Contract {}
interface Again extends Contract extends Unknown {}
interface Missing extends {}
class Valid extends Base implements Contract {}
class Unresolved extends Unknown extends Ignored {}
"""),
    "class_literal_bases": strict_project("""\
class EmptyObject extends {} {}
class RecordBase extends { a: 2 } {}
class Parenthesized extends ({}) {}
class TextBase extends "bad" {}
class NumericBase extends 10 {}
class NullBase extends null {}
"""),
    "index_parameter_grammar": strict_project("""\
interface Keys {
    [optional?: string];
    [...keys: any[]]: number;
    [a: number, b?: string]: string;
}
type Empty = { []: number };
type Untyped = { [...names]: string };
type Missing = { [name: string] };
interface InvalidKey { [k: any] }
class Trailing { [k: string,]: number }
class Initialized { [k: number = 1]: string }
class Modified { [private k: string]: number }
interface Valid { readonly [name: string]: number }
declare const entry: Valid;
const wrong: string = entry.first;
"""),
    "union_property_assignment_sites": strict_project("""\
type TextItem = { kind: "text", value: string };
type CountItem = { kind: "count", value: number };
type Item = TextItem | CountItem;
declare function consume(item: Item): void;
const valid: Item = { kind: "count", value: 1 };
const wrongBranch: Item = { kind: "text", value: 1 };
const wrongValue: TextItem | CountItem = { kind: "count", value: false };
consume({ kind: "text", value: 1 });
consume({ kind: "text", value: undefined });
"""),
    "union_nested_assignment_sites": strict_project("""\
type Entry = { kind: "full", data: { name: string } } | { kind: "empty", data: null };
declare function submit(entry: Entry): void;
submit({ kind: "full", data: { name: "ok" } });
submit({ kind: "empty", data: null });
submit({ kind: "empty", data: { name: "unexpected" } });
const missing: Entry = { kind: "full", data: null };
const invalid: Entry = { kind: "full", data: { name: false } };
const inline: { d: "a", data: { b: string } } | { d: "b", data: null } = { d: "a", data: null };
"""),
    "nullable_object_reassignment": strict_project("""\
interface Task { value: string }
declare function make(): Task;
function update(): Task {
    let task: Task | null = null;
    const unsafe: { task: Task } = { task };
    task = make();
    const safe: { task: Task } = { task };
    task = null;
    const again: { task: Task } = { task };
    task = { value: "ok" };
    return task;
}
function lazy() {
    let task: Task | null = null;
    return (): Task => { task = make(); return task; };
}
"""),
    "nullish_return_and_yield": strict_project("""\
class Row { id!: number }
function* bad(): Generator<Row, Row> { yield; yield null; yield new Row(); return null; }
function* good(): Generator<Row | undefined, Row | null> { yield; yield new Row(); return null; }
function empty<T>(): T { return; }
function constrained<T extends string>(): T { return; }
const invalid = <T>(x: T): T => { return null; };
const invalidShort = <T>(x: T): T => null;
const valid = <T>(x: T): T | null => null;
const callback: <T>(item: T) => T = null;
const regexp: RegExp = null;
"""),
    "nullish_nested_fields": strict_project("""\
interface Tree { value: number; children?: Tree[] }
const roots: Tree[] = [{ value: 1, children: null }, { value: 2, children: undefined }];
type A = { type: "a", data: { a: string } };
type B = { type: "b", data: null };
type C = { type: "c", payload: string };
type Choice = A | B | C;
const bad: Choice = { type: "a", data: null };
const good: Choice = { type: "b", data: null };
"""),
    "discriminated_assignment_errors": strict_project("""\
type Left = { kind: "left", value: number };
type Right = { kind?: "right", name: string };
type Choice = Left | Right;
declare function accept(input: Choice): void;
accept({ kind: "unknown", value: 1 });
accept({ kind: 1, value: 1 });
accept({ kind: "left" });
accept({ kind: "right" });
accept({ kind: "left", name: "x" });
accept({});
function guarded(kind: string) {
    if (kind === "left") accept({ kind, value: 1 });
    accept({ kind, value: 1 });
}
const one: Choice = { kind: "left" };
const two: Left | Right = { kind: "right" };
const valid: Choice = { name: "ok" };
"""),
    "canvas_pixel_callbacks": strict_project("""\
function render(data: ImageData) {
    data.data.some(v => { const wrong: string = v; return true; });
    const canvas = document.createElement("canvas");
    const ctx = canvas.getContext("2d");
    if (ctx) ctx.getImageData(0, 0, 8, 8).data.some((v, i) => {
        const wrong: string = v;
        const index: string = i;
        return i > v;
    });
}
function shadow(data: { data: any }) { data.data.some(v => !!v); }
"""),
    "method_body_loop_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": """\
export interface State { offset: number }
export interface Parser {
    read(text: string, options: { state?: State }): string[];
    next(tokens: string[]): State;
}
export interface Input { mode: "light" | "dark"; enabled: boolean }
""",
            "main.ts": """\
import { State, Parser, Input } from "./model";
function create(parser: Parser): { run(input: Input): void } {
    let mode: Input["mode"] | null = null;
    let enabled: Input["enabled"] = true;
    return {
        run(input) {
            mode = input.mode;
            enabled = "bad";
            let state: State | undefined;
            while (Math.random()) {
                const tokens = parser.read("", { state });
                state = parser.next(tokens);
            }
        }
    };
}
""",
        },
    ),
    "discriminated_callback_context": strict_project("""\
type A = { d: "a", cb: (n: number) => void };
type B = { d?: "b", cb: (s: string) => void };
type Choice = A | B;
declare function accept(p: Choice): void;
accept({ d: "a", cb: x => { const wrong: string = x; } });
accept({ cb: x => { const wrong: number = x; } });
accept({ cb: x => { const wrong: number = x; }, d: "b" });
accept({ d: "a", cb(x) { const wrong: string = x; } });
accept({ d: `${"a"}`, cb: x => { const wrong: string = x; } });
accept({ d: undefined, cb: x => { const good: string = x; } });
accept({ d: "a", cb: x => {}, extra: 1 });
declare const d: "a" | "b";
accept({ d, cb: x => x });
"""),
    "local_variable_redeclarations": strict_project("""\
class A { foo() {} }
class B { bar() {} }
function classes(x: A) { var x: B = new B(); x.bar(); }
function optional(x?: string) { var x; var x: string | undefined; }
function explicit(x: any) { var x: number; }
function inferred() {
    var n = 1;
    do { var n; var n = 2; } while (false);
    var v;
    var v = 1;
    var v = undefined;
}
function signature(f: (x: number) => string) { var f: (y: string) => string; }
"""),
    "redeclared_polymorphic_this": strict_project("""\
class Box<T> {
    inspect(value = this) {
        var value: Box<T>;
        var receiver = this;
        var receiver: Box<T>;
        var receiver: this;
        for (var key in {}) {}
        for (var key in this) {}
    }
    static check() {
        var receiver = this;
        var receiver: typeof Box;
    }
}
function keys<T extends object>(source: T) {
    var name: string;
    for (var name in source) {}
}
"""),
    "file_scoped_loop_redeclarations": strict_project("""\
var key: number;
for (var key in [1]) {
    const wrong: string = key;
    key.toFixed();
}
for (var value of [1]) {}
var value: string;
var count = 1;
if (count) { var count = "two"; }
var label: string | undefined;
for (var label in {}) label.toUpperCase();
for (let key in {}) key.toUpperCase();
function scan() {
    var item: number | undefined;
    for (var item of [1]) item.toFixed();
}
"""),
    "redeclared_variable_initializers": strict_project("""\
enum Direction { East, West }
var object = Direction;
var object = Direction.East;
var direction: Direction;
var direction = Direction.West;
var callback = 1;
var callback = () => {};
var items: string[];
var items = [1, 2];
var literal: 1;
var literal: 2;
var count = 1;
var { count } = { count: 2 };
function narrow(value: Direction | string) {
    if (typeof value === "number") {
        var selected = value;
        var selected: Direction;
    }
    var local: any;
    var local = { value: true };
    var other = () => 1;
    var other = 2;
}
"""),
    "redeclared_variable_instances": strict_project("""\
interface Shape { x: number; }
class Point { x = 1; }
class Pair extends Point { y = 2; }
class Other { x = ""; }
var first: Shape;
var first = new Point();
var first = new Pair();
var first = new Other();
function inner() {
    var value = new Point();
    var value = new Other();
    var valid: Shape;
    var valid = new Point();
}
"""),
    "redeclared_generic_signatures": strict_project("""\
var same: <T>(x: T) => T;
var same: <U>(arg: U) => U;
var swapped: <T, U>(x: T, y: U) => T;
var swapped: <T, U>(x: U, y: T) => U;
var erased: <T>(x: T) => T;
var erased: <T>(x: any) => any;
var bounded: { <T extends Date>(x: T): T };
var bounded: { <U extends number>(y: U): U };
var arity: (x?: number) => string;
var arity: (x: number) => string;
"""),
    "redeclared_recursive_interfaces": strict_project("""\
interface A<T> { next<U>(convert: (value: T) => U): A<U> }
interface B<V> { next<W>(fn: (arg: V) => W): B<W> }
interface C<T> { next<U>(convert: (value: T) => U): C<T> }
var equivalent: A<string>;
var equivalent: B<string>;
var parameter: A<number>;
var parameter: B<string>;
var result: A<number>;
var result: C<number>;
interface Phantom<T> { id: string }
var phantom: Phantom<string>;
var phantom: Phantom<number>;
"""),
    "nested_optional_chain_guards": strict_project("""\
function read(x?: { a?: { b?: { id?: unknown } } }) {
    if (typeof x?.a?.b?.id === "string") return x.a.b.id;
    if (x?.a?.b?.id === 1) return x.a.b.id;
    if (x?.a?.b?.id) return x.a.b.id;
    if (x?.a?.b?.id === undefined) return x.a.b.id;
}
const same = (l: ReadonlyArray<number> | undefined, r: ReadonlyArray<number>) =>
    l?.length === r.length && l.every((n, i) => n === r[i]);
function maybe(l?: string, r: { length?: number } = {}) {
    return l?.length === r.length && l.length;
}
"""),
    "optional_comparison_flow": strict_project("""\
function match(a?: { x: string }, b?: string) {
    if (b && (a?.x !== b || a.x.length)) return true;
    if (a?.x === b) return a.x;
    if (b === undefined) return;
    if (a?.x === b) return a.x;
    b = undefined;
    if (a?.x === b) return a.x;
}
function compare(a?: { x: string }, b?: { x?: string }) {
    if (b?.x === "s" && a?.x === b?.x) return a.x;
    if (b?.x) {
        b.x = undefined;
        if (a?.x === b.x) return a.x;
    }
}
function nullable(a?: { x: string }, b?: string | null) {
    if (b !== undefined && a?.x === b) return a.x;
    if (b !== undefined && a?.x == b) return a.x;
}
"""),
    "embedded_lexical_declarations": strict_project("""\
if (true) let a = 1; else const b = 2;
while (false) const c = 3;
for (;;) let d = 4;
"""),
    "embedded_declaration_syntax_precedence": strict_project("function f() { if (true) const x = 1; } }\n"),
    "class_member_inside_method": strict_project("class C { f() { static x = 1; static g() {} } }\n"),
    "missing_method_close": strict_project("class C { f() { private g() {} }\n"),
    "missing_function_close": strict_project("function f() { const n = 1;\n"),
    "missing_condition_close": strict_project("class C { f() { if (x.y\n} }\n"),
    "unfinished_if_condition": strict_project("if (x\n"),
    "accessor_parameter_grammar": strict_project("""\
class Access {
    get first(n: number) {}
    set second() {}
    set third(x: number, y: number) {}
    set fourth(x?: number) {}
    set fifth(...args: string[]) {}
    set sixth(x = 1) {}
    set seventh(x: string): void {}
    get eighth<T>(): T { throw 1; }
    set ninth(this: Access, value: string) { if (value) return value; }
    set valid(value: number) {
        const nested = () => { return value; };
        nested();
        return;
    }
}
const obj = {
    get title() { return ""; },
    set title(next) {},
    set invalid(value) {},
    set id(n: number) { return n; },
};
"""),
    "class_member_modifier_grammar": strict_project("""\
class First { public private constructor() {} }
class Second { static constructor<T>(input: T) {} }
class Third { constructor< >() {} }
class Fourth { get constructor() { return 1; } }
abstract class Fifth { abstract constructor() {} }
abstract class Sixth {
    abstract #field: number;
    declare #other: string;
    readonly get name() { return ""; }
    public public get id() {}
    declare get count() {}
}
"""),
    "constructor_field_grammar": strict_project("class C { public constructor; }\n"),
    "incomplete_accessor_signatures": strict_project("""\
const a = { get item() };
const b = { set value(x) };
const c = { method(x: number): void };
class C { get count(): number; }
"""),
    "object_missing_generator_name": strict_project("const obj = { *<T>() {} };\n"),
    "class_missing_generator_name": strict_project("class C { *() {} }\n"),
    "invalid_template_parameter": strict_project("function read(`test`);\n"),
    "property_before_declaration": strict_project("const x = value. // incomplete\nvar y = 1;\n"),
    "literal_choices_and_overloads": strict_project("""\
type Key = "up" | "down";
declare function move(k: Key): void;
declare function select(k: "up"): number;
declare function select(k: "down"): string;
function run({ key }: { key: string }) {
    if (key !== "up" && key !== "down") return;
    move(key);
}
function compare(key: string, value: boolean) {
    if (key === "up" || key === "down") move(key);
    if (key === "up" || key === "left" || key === "down") move(key);
    select(key);
    if (value) {
        const ok: true = value;
        const bad: false = value;
    }
}
let active = true;
const yes: true = active;
active = false;
const invalid: true = active;
"""),
    "literal_target_binding_types": strict_project("""\
type Mode = "a" | "b";
declare function accept(value: "a"): void;
function read(mode: Mode, text: string, count: number, flag: boolean) {
    const invalid: "a" = mode;
    const numberLiteral: 2 = count;
    const booleanLiteral: true = flag;
    const wrongKind: 1 = text;
    const same: "a" | "b" = mode;
    accept(mode);
    accept(text);
    if (mode !== "b") accept(mode);
    if (text === "a") {
        accept(text);
        const wrong: "b" = text;
    }
}
let widened = "a";
const literal: "a" = widened;
"""),
    "narrowed_literal_copy_local": strict_project("""\
function test() {
    type Direction = "left" | "right";
    const side: Direction = "left";
    let inferred = side;
    inferred = "right";
    let annotated: Direction = side;
    annotated = "right";
    const fresh = "left";
    let widened = fresh;
    widened = "right";
}
"""),
    "narrowed_literal_copy_number": strict_project("""\
type Level = 1 | 2;
const level: Level = 1;
let copy = level;
copy = 2;
"""),
    "narrowed_literal_copy_spread": strict_project("""\
function test() {
    type Direction = "left" | "right";
    let sides: Direction[] = ["left"];
    sides = ["right"];
    sides = [...["right"] as const];
    sides = [...["right"]];
}
"""),
    "narrowed_literal_copy_array": strict_project("""\
type Level = 1 | 2;
let values: Array<Level> = [...[1, 2]];
"""),
    "assigned_literal_comparison_flow": strict_project("""\
declare const flag: boolean;
let state: "open" | "closed" = "open";
state === "closed";
state = "closed";
state === "open";
if (flag) state = "open";
state === "closed";
state === "invalid";
function later() {
    state === "closed";
    let local: "a" | "b" = "a";
    local === "b";
    local = "b";
    local === "a";
}
function update(mode: "a" | "b") {
    mode = "b";
    mode === "a";
}
"""),
    "disjoint_comparisons": strict_project("""\
type Mode = "a" | "b";
function check<T extends "a" | "b">(mode: Mode, input: T, count: number) {
    mode === "c";
    input === "a";
    input !== "c";
    count === "1";
    count == null;
    if (mode === "a" && mode === "b") return;
    if (mode !== "a") { mode === "a"; }
}
const first = 0;
first === 1;
1 === 1.0;
true === false;
`tag${1}` === "tag1";
`tag${1}` === "tag2";
"""),
    "constant_condition_diagnostics": strict_project("""\
declare function action(): void;
declare const flag: boolean;
if (0) {} else if (1) {} else if (2) {}
if (true) {} else if (false) {}
if ("") {}
if (undefined) {}
if (flag ? "a" : "b") {}
if (flag ? null : "b") {}
if (/ok/) {}
if ((() => false)) {}
const value = null ? 0 : 1;
const fallback = [] || [1];
!void 0;
!action();
action() && action();
function shadow(undefined: boolean) { if (undefined) return; }
"""),
    "every_undefined_predicate": strict_project("""\
function read(xs: (string | undefined | null)[]) {
    if (xs.every(x => x !== undefined)) xs.map(x => { const a: string = x; });
    if (xs.every(x => undefined != x)) xs.map(x => { const a: string = x; const n: number = x; });
}
function shadow(xs: (string | undefined)[], undefined: string) {
    if (xs.every(x => x !== undefined)) xs.map(x => { const a: string = x; });
}
"""),
    "callback_operand_guards": strict_project("""\
const limit: (n?: number) => () => number = (n = Number.MAX_SAFE_INTEGER) => () => n + 2;
const fallback: (n?: number) => number = (n = 0) => n + 1;
const missing: (n?: number) => number = (n = undefined) => n + 1;
function reduce(rows: (string | null)[]) {
    if (rows.every(value => value !== null)) {
        rows.reduce((a, b) => a > b ? a : b, "");
        rows.map(value => { const wrong: number = value; });
    }
    if (rows.every((value): boolean => value !== null)) {
        rows.reduce((a, b) => a > b! ? a : b!, "");
    }
    return rows.reduce((a, b) => a > b! ? a : b!, "");
}
"""),
    "regex_match_index_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
function parse(pattern: RegExp, data: string, rows: Record<string, string[]>) {
    let key: string | null = null;
    let match = pattern.exec(data);
    if (match) {
        const whole: string = match[0];
        const optional: string = match[1];
        key = match[1]!;
        rows[key] = [];
        const invalid: number = key;
    }
    rows[key] = [];
}
""",
        },
    ),
    "fixed_tuple_arithmetic": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
declare function read(): readonly [number, number] | null;
function draw(flag: boolean, values: number[]) {
    const pair = read();
    if (!pair) return;
    const a = [0, 0] as const;
    const b = [1, 1] as const;
    const selected = flag ? a : b;
    const ok = pair[1] + (selected[0] - pair[0]);
    const invalid = values[0] + 1;
}
""",
        },
    ),
    "constant_index_operator_narrowing": strict_project("""\
type Values = (number | undefined)[] | undefined;
const values: Values = [1, 2];
const index = 1;
if (values !== undefined && values[index] !== undefined && values[1] > 0) {
    const n: number = values[index];
    const wrong: number = values[0];
}
function read(rows: (number | undefined)[]) {
    const pos = 2;
    if (rows[pos] !== undefined && rows[pos] >= 0) {
        const n: number = rows[2];
        rows[pos] = undefined;
        rows[pos] + 1;
    }
}
"""),
    "nullish_operator_operands": strict_project("""\
declare const dynamic: any;
function arithmetic(x: number | undefined, text: string | null) {
    x + 1;
    x < 1;
    null + undefined;
    (null) - 1;
    -undefined;
    ~null;
    x + "";
    text + "!";
    dynamic + null;
    if (x !== undefined) return x * 2;
}
"""),
    "default_array_callback_context": strict_project("""\
function render(values = ["a"], rows = [{ id: 1 }], untyped: any = [1]) {
    values.map(value => { const wrong: number = value; });
    rows.filter(row => { const wrong: string = row.id; return true; });
    untyped.map(x => x);
    const projected = values.map(id => ({ id }));
    return projected.find(row => row.id === "a");
}
const arrow = (values = [1]) => values.map(value => { const wrong: string = value; });
"""),
    "static_private_inheritance": strict_project("""\
class Parent {
    static #value = 1;
    #instance = 0;
    read(other: Child, ctor: typeof Child) {
        other.#instance;
        Parent.#value;
        ctor.#value;
    }
}
class Child extends Parent {
    static read() { Child.#value; }
}
"""),
    "class_constructor_query_properties": strict_project("""\
class Base { item = 0; static label = "ok"; }
class Derived extends Base { static count = 0; }
type Constructor = typeof Derived;
declare const k: Constructor;
k.label;
k.count;
k.item;
k.lable;
const bad: number = k.label;
const alias = Derived;
alias.item;
function check(value: typeof Base | undefined) {
    value?.label;
    value?.item;
}
function shadow(Base: { item: string }, value: typeof Base) {
    value.item;
}
"""),
    "class_static_field_predicates": strict_project("""\
class Failure {
    detail!: string;
    static readonly is = (value: unknown): value is Failure => value instanceof Failure;
    static check: (v: unknown) => v is Failure = (v): v is Failure => v instanceof Failure;
}
function read(value: unknown) {
    if (Failure.is(value)) {
        const valid: string = value.detail;
        const wrong: number = value.detail;
        value.invalid;
    }
    value.detail;
    if (!Failure.check(value)) return;
    const wrong: boolean = value.detail;
}
"""),
    "overloaded_callable_guards": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "guards.ts": """\
export declare const has: {
    <P extends PropertyKey>(key: P): (v: unknown) => v is { [K in P]: unknown };
    <P extends PropertyKey>(v: unknown, key: P): v is { [K in P]: unknown };
};
""",
            "main.ts": """\
import { has } from "./guards";
import * as guards from "./guards";
declare const test: {
    (v: unknown): v is number;
    (v: unknown, hint: string): v is string;
};
function nested(v: unknown) {
    return guards.has(v, "x") && guards.has(v.x, "y") && v.x.y === 3;
}
function read(v: unknown) {
    if (has(v, "key")) {
        v.key;
        const wrong: number = v.key;
        v.missing;
    }
    v.key;
    if (test(v, "a")) { const wrong: number = v; }
    if (test(v)) { const wrong: string = v; }
}
""",
        },
    ),
    "evolving_nullish_reads": strict_project("""\
function read(flag: boolean) {
    let value;
    value.key;
    const initial = value;
    initial?.key;
    value = { key: 1 };
    value.key;
    value = null;
    value.key;
    value?.key;
    let other = undefined;
    if (flag) other = "text";
    other.toUpperCase();
}
function invalidWrite(value: string | undefined) {
    value = null;
    value.toUpperCase();
}
"""),
    "mutable_nullable_initializers": strict_project("""\
function read(input: { key: number } | undefined) {
    let row = input;
    row.key;
    if (row) row.key;
    row = { key: 1 };
    row.key;
    row = undefined;
    row.key;
}
function mutate(input: { key: number } | undefined) {
    let row = input;
    const present = row?.key;
    row = undefined;
    if (present) row.key;
}
"""),
    "aliased_truthy_receivers": strict_project("""\
function stable(row: { key: number } | undefined) {
    const key = row?.key;
    if (key) row.key;
    const missing = !row || row.key < 0;
    return missing ? 0 : row.key;
}
function reassigned(row: { key: number } | undefined) {
    const key = row?.key;
    row = undefined;
    if (key) row.key;
}
function nested(input: { readonly stable?: { key: number }, changing?: { key: number } }) {
    const first = input.stable?.key;
    const second = input.changing?.key;
    if (first) input.stable.key;
    if (second) input.changing.key;
}
"""),
    "optional_chain_comparison_types": strict_project("""\
type Key = string & { tag: "key" };
function compare(row: { id: Key | null } | undefined, current: Key, maybe?: Key) {
    function read(): Key | null { return current; }
    if (row?.id === current) row.id;
    if (row?.id === read()) row.id;
    if (row?.id == read()) row.id;
    if (row?.id === maybe) row.id;
    if (row?.id !== current || row.id === null) return;
    row.id;
}
"""),
    "module_initializer_const_guards": strict_project("""\
declare const value: string | undefined;
declare function consume(input: string): string;
export const safe = typeof value === "undefined" ? "" : (consume(value) ?? "");
export const other = value !== undefined ? consume(value) : "";
export const invalid = typeof value === "undefined" ? consume(value) : consume(value);
export const after = consume(value);
"""),
    "delegated_local_iterator_result": strict_project("""\
interface Result { rows: string[] }
declare function create(): Generator<never, Result, unknown>;
function* read() {
    const result = yield* create();
    result.rows.map(row => { const wrong: number = row; });
}
"""),
    "function_constructor_without_implicit_any_check": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
function Point(x: number) { this.x = x; }
const point = new Point(1);
const n: number = point.x;
function read(x: number) { return x; }
new read(1);
""",
        },
    ),
    "function_constructor_result": strict_project("""\
function Point(x: number) {}
const value = new Point(1);
const n: number = value;
value.x;
const arrow = () => 1;
new arrow();
Point(1).x;
Point(1)?.x;
"""),
    "conditional_collection_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "rows.d.ts": """\
export type NonEmpty<A> = [A, ...Array<A>];
export declare namespace Rows {
    type Keep<S, B> = S extends readonly [any, ...any[]] ? NonEmpty<B> : B[];
}
""",
            "api.d.ts": """\
import * as R from "./rows";
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
export declare function wrap<A>(value: A): Task<A>;
export declare const collect: {
    <T>(fn: () => Task<T>, options?: { skip?: boolean } | undefined): () => Task<T[]>;
    <B, S extends Iterable<any>, F extends boolean = false>(
        items: S, fn: (x: number) => Task<B>, options?: { skip?: F } | undefined
    ): Task<F extends false ? R.Rows.Keep<S, B> : void>;
};
""",
            "main.ts": """\
import * as Api from "./api";
type Row = { id: number; name: string };
declare function read(n: number): Api.Task<Row>;
declare const task: Api.Task<Row>;
function* test() {
    const a = yield* Api.collect([1], n => read(n));
    a.map(row => { const bad: string = row.id; });
    const b = yield* Api.collect([2], () => Api.wrap(1));
    b.map(n => { const bad: string = n; });
    const c = yield* Api.collect([3], () => task, { skip: false });
    c.map(row => { const bad: number = row.name; });
    const d = yield* Api.collect([4], read);
    d.map(row => { const bad: string = row.id; });
    const e = yield* Api.collect([5], read, { skip: true });
    e.map((row: Row) => row.id);
}
""",
        },
    ),
    "local_generator_query_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
interface Box<T> { readonly output: T }
interface List<S extends Box<unknown>> { readonly output: readonly S["output"][] }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
export declare const amount: Box<number>;
export declare function list<S extends Box<unknown>>(item: S): List<S>;
export declare function entry<F extends Record<string, Box<unknown>>>(fields: F): Entry<F>;
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
export declare const task: <T>() => Task<T>;
""",
            "main.ts": """\
import * as Api from "./api";
const shape = Api.entry({ values: Api.list(Api.amount) });
type Shape = typeof shape.output;
function* use() {
    const result = yield* Api.task<Shape>();
    result.values.map(n => { const bad: string = n; });
}
""",
        },
    ),
    "generator_service_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Task<A, E> { [Symbol.iterator](): Generator<never, A, unknown>; readonly error: E }
export declare function run<A>(body: () => Generator<never, A, unknown>): Task<A, Error>;
export interface Box<T, E> { value: T; error: E }
export declare const box: <T, E = never>() => Box<T, E>;
export declare const read: <T, E>(input: Box<T, E>) => Task<T, E>;
""",
            "service.ts": """\
import { box, read, run, Task, Box } from "./api";
type Data = { sources: ReadonlyArray<{ key: string }> };
export const make = run(function* () {
    const cache = new Map<string, Box<Data, never>>();
    const cached = function* (key: string) {
        const result = yield* run(function* () {
            const previous = cache.get(key);
            if (previous !== undefined) return previous;
            const created = box<Data>();
            cache.set(key, created);
            return created;
        });
        return yield* read(result);
    };
    const typed = (): Task<Data, never> => read(box<Data>());
    const inferred = function* () {
        const result = box<Data>();
        return yield* read(result);
    };
    const literal = function* () { return { sources: [{ key: "" }] }; };
    return { typed, inferred, literal, cached } as const;
});
""",
            "main.ts": """\
import * as Service from "./service";
import { box, read } from "./api";
function* test(opaque: any) {
    const service = yield* Service.make;
    const a = yield* service.typed();
    const b = yield* service.inferred();
    const c = yield* service.literal();
    const saved = yield* service.cached("row");
    saved.sources.map(row => { const bad: number = row.key; });
    a.sources.map(row => { const bad: number = row.key; });
    b.sources.map(row => { const bad: number = row.key; });
    c.sources.map(row => { const bad: number = row.key; });
    const result = box<{ sources: string[] }>();
    const d = yield* read(result);
    d.sources.map(row => { const bad: number = row; });
    opaque.sources.map(row => row.key);
}
""",
        },
    ),
    "generator_callback_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Task<A, E> { [Symbol.iterator](): Generator<never, A, unknown>; readonly error: E }
export declare function run<A>(body: () => Generator<never, A, unknown>): Task<A, Error>;
export type Result<T> = T extends Task<infer A, infer E> ? A : never;
""",
            "factory.ts": """\
import { run } from "./api";
export const factory = run(function* () {
    return (input: {id: number}, label: string) => label;
});
""",
            "model.ts": """\
import * as Api from "./api";
import { factory } from "./factory";
const local = Api.run(function* () { return (name: string, count: number) => name; });
export interface Methods {
    read: Api.Result<typeof factory>;
    write: Api.Result<typeof local>;
}
""",
            "main.ts": """\
import type { Methods } from "./model";
const handlers: Methods = {
    read: (input, label) => { const a: string = input.id; const b: number = label; return label; },
    write: (name, count) => { const c: number = name; const d: string = count; return name; }
};
""",
        },
    ),
    "wrapped_iterable_callback": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
type Body = { <A, Args extends any[]>(fn: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };
export declare const trace: Body & { (name: string): Body };
export declare const collect: {
    <T>(fn: () => Task<T>, options?: { skip?: boolean }): () => Task<T[]>;
    <A, B>(items: Iterable<A>, fn: (x: A, i: number) => Task<B>, options?: { skip?: boolean }): Task<B[]>;
};
""",
            "main.ts": """\
import * as Api from "./api";
const rows = new Map<string, number[]>();
Api.collect(rows, Api.trace("each")(function* ([key, values]) {
    const bad: number = key;
    values.map(v => { const wrong: string = v; });
    return key;
}), { skip: false });
Api.collect([1, 2], Api.trace(function* (item, index) {
    const bad: string = item;
    const wrong: boolean = index;
    return item;
}));
declare const unrelated: (fn: any) => (x: number) => Api.Task<number>;
Api.collect([1], unrelated(function* (item) { return item; }));
const named = Api.trace("read")(function* ([key, values]) {
    values.map(v => v);
    return key;
});
const direct = Api.trace(function* (x, y, ...zs) { return x; });
""",
        },
    ),
    "service_factory_callback_result": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
type Body = { <A, Args extends any[]>(fn: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };
export declare const trace: Body & { (name: string): Body };
interface Key<T> extends Task<T> {
    new (_: never): object;
    accept(this: void, value: T): T;
    erase(value: T): any;
}
export declare const key: <Self, T>() => (name: string) => Key<T>;
""",
            "service.ts": """\
import { key, trace } from "./api";
interface Server { url: string }
export class Owner extends key<Owner, {
    readonly use: <T>(callback: (server: Server) => T) => T;
}>()("Owner") {}
export const make = trace("make")(function* (input: Server) {
    return Owner.accept({ use: callback => callback(input) });
});
export const direct = Owner.accept({ use: callback => callback({ url: "" }) });
""",
            "main.ts": """\
import * as S from "./service";
function* start() {
    const owner = yield* S.make({ url: "" });
    owner.use(s => { const bad: number = s.url; });
    S.direct.use(s => { const bad: number = s.url; });
    const local = S.Owner.accept({ use: cb => cb({ url: "" }) });
    local.use(s => { const bad: number = s.url; });
    const erased = S.Owner.erase(local);
    erased.use(s => s.url);
}
""",
        },
    ),
    "delegated_nested_generator_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "api.d.ts": """\
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
type Body = { <A, Args extends any[]>(fn: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };
export declare const trace: Body & { (name: string): Body };
export interface Pipeable {
    pipe<S,A>(this:S, first:(s:S)=>A):A;
    pipe<S,A,B>(this:S, first:(s:S)=>A, second:(a:A)=>B):B;
}
export interface Stream<A> extends Pipeable { readonly item: A }
export interface Handle<A> { readonly value: A }
export declare const collect: <T>(stream: Stream<T>) => Task<Array<T>>;
export declare const fork: <T>(task: Task<T>) => Task<Handle<T>>;
export declare const join: <T>(handle: Handle<T>) => Task<T>;
export interface Connection { entries: Stream<number>; keys: string[] }
export interface Client { open: () => Task<Connection> }
export declare function client(): Client;
""",
            "main.ts": """\
import { trace, collect, fork, join, client, type Task, type Stream } from "./api";
interface Service { rows: Stream<string> }
declare const create: () => Task<Service>;
const load = trace("load")(function* () {
    const service = yield* create();
    return { service };
});
function* read() {
    const result = yield* load();
    const handle = yield* result.service.rows.pipe(collect, fork);
    const values = yield* join(handle);
    values.map(row => { const wrong: number = row; });
    const { service: local } = yield* load();
    const rows = yield* local.rows.pipe(collect);
    rows.map(row => { const wrong: number = row; });
    const direct = yield* fork(collect(local.rows));
    const items = yield* join(direct);
    items.map(row => { const wrong: number = row; });
}
function recorder() {
    const calls: Array<readonly [string, number]> = [];
    const names: string[] = [];
    return { calls, names };
}
const direct = recorder();
direct.calls.map(([url]) => { const wrong: number = url; });
const connect = trace("connect")(function* () {
    const api = client();
    const connection = yield* api.open();
    const log = recorder();
    return { connection, log };
});
function* inspect() {
    const session = yield* connect();
    session.log.calls.filter(([url, code]) => {
        const wrong: number = url;
        const text: string = code;
        return true;
    });
    const { log } = yield* connect();
    log.names.map(name => { const wrong: number = name; });
    session.connection.keys.map(key => { const wrong: number = key; });
    const { connection: remote } = yield* connect();
    const job = yield* remote.entries.pipe(collect, fork);
    const entries = yield* join(job);
    entries.map(row => { const wrong: string = row; });
}
""",
        },
    ),
    "array_aliases_and_readonly_tuples": strict_project("""\
type Names = string[];
type Counts = number[];
declare const names: Names;
declare function consume(counts: Counts): void;
const bad: Counts = names;
consume(names);
const pair = [1, 2] as const;
const empty = [] as const;
consume(pair);
consume(empty);
consume([1, 2] as const);
const ok: readonly number[] = pair;
const wrong: readonly string[] = pair;
const literal: Counts = ["no"] as const;
"""),
    "literal_and_never_targets": strict_project("""\
type Answer = "yes" | "maybe";
declare function accept(value: Answer): void;
declare function reject(value: never): void;
declare const anything: any;
const exact: false = true;
let choice: Answer = "maybe";
choice = "no";
accept("yes");
accept("no");
function check(): 1 { return 2; }
const invalid: never = "value";
const obj: never = { id: 1 };
reject(anything);
reject({ available: true, key: "v" });
reject([1, 2]);
reject([]);
declare function choose(k: "first" | "other"): string;
declare function choose(k: "second"): number;
declare const Build: {
    new (k: "first"): { label: string };
    new (k: "second"): { value: number };
};
const second = "second";
const good: number = choose(second);
const bad: string = choose(second);
const built = new Build(second);
const val: number = built.value;
"""),
    "array_element_any_and_unknown": strict_project("""\
declare const loose: any;
declare const opaque: unknown;
function read(values: number[]): number;
function read(values: string[]): string;
function read(values: any): any { return values[0]; }
const ok: number = read(["text", loose]);
const bad: string = read(["text", missing]);
read(["text", opaque]);
const values: number[] = ["text", opaque];
const tuple: [number, number] = ["text", loose];
"""),
    "local_interface_method_overloads": strict_project("""\
interface Reader {
    read(input: number): number;
    read(input: string): string;
    parse(input: number[]): number;
    parse(input: string[]): string;
}
declare const reader: Reader;
const ok: string = reader.read("ok");
const wrong: number = reader["read"]("bad");
reader.read(false);
reader.read();
reader.parse([1, "mixed", 2]);
"""),
    "overload_array_argument_errors": strict_project("""\
class Reader {
    read(inputs: number[]): number;
    read(inputs: string[]): string;
    read(inputs: any): any { return 0; }
    write(name: string, ...values: number[]) {}
}
var reader = new Reader();
const text: string = reader.read(["ok"]);
const wrong: number = reader.read(["bad"]);
reader.read([1, "mixed", 2]);
reader.write(1, "bad");
reader.write(2, missing);
"""),
    "class_and_object_method_access": strict_project("""\
class Lookup {
    read(x: number): number;
    read(x: string): string;
    read(x: any): any { return x; }
}
var lookup = new Lookup();
const a: string = lookup["read"](1);
const b: number = lookup.read("no");
const c: number = lookup["read"](2);
lookup.read(false);
lookup["read"]();
let obj = { read(x: string): string { return x; } };
obj["read"](1);
const d: number = obj.read("text");
"""),
    "local_class_method_calls": strict_project("""\
class Base {
    static create(size: number) {}
    read(key: string, opt?: boolean): number { return 1; }
    test() { this.read(); this.read(9); }
}
class Derived extends Base {}
function use(instance: Derived) {
    Base.create();
    Derived.create(3);
    instance.read("ok", true);
    instance.read("extra", false, 1);
    const wrong: string = instance.read("key");
    new Derived().read(false);
}
"""),
    "factory_instance_fields": strict_project("""\
declare function factory<T extends { fields: object }>(): (name: string) => new () => T["fields"];
class Item extends factory<{ fields: { label: string } }>()("item") {
    getLabel() { return this.label; }
}
declare const copy: <T extends { shape: object }>() =>
    (tag: string) => new () => { readonly [K in keyof T["shape"]]: T["shape"][K] };
class Row extends copy<{ shape: { id: number } }>()("row") {}
function read(item: Item, row: Row) {
    item.getLabel();
    item.getLabel("extra");
    const n: number = item.label;
    const s: string = row.id;
    item.fields;
    row.missing;
}
"""),
    "nested_intersection_guards": strict_project("""\
interface Base { label: string }
type A = Base & { kind: "A"; a: string };
type B = Base & { kind: "B"; b: number };
type C = { kind: "C"; c: boolean } & Base;
type Spec = A | B | C;
function read(input: { spec: Spec }) {
    if (input.spec.kind === "A") {
        input.spec.b;
        return input.spec.a;
    }
    if (input.spec.kind === "B") return input.spec.b;
    const selected = input.spec;
    return () => {
        selected.a;
        return selected.c;
    };
}
"""),
    "class_field_evaluation_order": strict_project("""\
class Base { value = 0; }
class Derived extends Base {
    old = this.value;
    value = 1;
    deferred = () => this.later;
    early = this.later;
    later = 2;
    self = this.self;
    static { console.log(this.total, Derived.total); }
    static total = 3;
    static ready = Derived.total;
}
class Initialized {
    id: number;
    beforeConstructor = this.id;
    constructor() { this.id = 1; }
}
class Parameter { early = this.value; constructor(public value: number) {} }
"""),
    "class_index_property_types": strict_project("""\
class Base {
    [key: string]: number;
    static [key: string]: string;
    valid = 1;
    static valid = "ok";
    invalid: string = "";
    static invalid = 1;
}
class Derived extends Base { other: boolean = true; }
class Numeric { [key: number]: number; "-1": string = "x"; "01" = "y"; }
"""),
    "class_inherited_legacy_field": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","useDefineForClassFields":false},"files":["main.ts"]}',
            "main.ts": """\
class Base { value = 0; }
class Derived extends Base { old = this.value; value = 1; }
class Parameter { early = this.value; constructor(public value: number) {} }
""",
        },
    ),
    "missing_signature_parameter_types": strict_project("""\
interface Options { enabled: boolean }
type Read = (string, key: number, Options) => boolean;
type Write<T> = (first: T, T, ...number) => void;
type Duplicates = (x: string, x: number) => void;
type Unknown = (notAType) => string;
function ordinary(string) { return string; }
"""),
    "invalid_type_qualifiers": strict_project("""\
interface Shape { size: number }
type Wrong = Shape.size;
type Missing = Shape.nonexistent;
type Valid = Shape["size"];
type Generic<T extends { id: string }> = T.id;
namespace Outer { export namespace Inner { export interface Data {} } }
type Nested = Outer.Inner.Data.property;
type Unknown = Outer.Missing.Data;
namespace Inner {
    enum Color { Red, Blue }
    type Good = Color.Red;
    type Bad = Color["Red"];
    type Value = (typeof Color)["Red"];
    type Method = Color.Red.toString;
}
type MissingIndex = number["foo"];
type GoodIndex = string["length"];
"""),
    "computed_membership_precedence": strict_project("""\
interface I { [P in "a" | "b"]: number }
type Mixed = { x: number; [K in "x" | "y"]: boolean };
"""),
    "computed_membership_keyof_recovery": strict_project("""\
interface I { [P in keyof K]?: K[P] }
"""),
    "empty_private_identifiers": strict_project("""\
#
class C {
    #
    read() { return this.#; }
}
"""),
    "escaped_private_identifiers": strict_project("""\
class C {
    #\\u0078 = 1;
    #y = 2;
    read() { return this.#x + this.#\\u0079; }
}
"""),
    "misplaced_field_decorators": strict_project("""\
declare const decor: any;
class C {
    private p @decor
    method() {}
    q: string @decor r = 1;
}
"""),
    "class_missing_body_before_parentheses": strict_project("""\
declare class Foo();
function Foo() {}
class Bar(x: number) {}
"""),
    "unfinished_qualified_type": strict_project("""\
var x: Types.
namespace Next {}
"""),
    "missing_function_name_before_arrow": strict_project("function =>"),
    "misplaced_parameter_arrow": strict_project("function (a => b;"),
    "misplaced_constructor_arguments": strict_project("class C {}\nvar b = new C 1, '';"),
    "decorated_invalid_resource": strict_project("@dec\nusing 1\n@dec\nusing value"),
    "uninitialized_resource_globals": strict_project("""\
using a;
async function f() { await using b; }
for (using item of [1, 2]) {}
"""),
    "mixed_resource_globals": strict_project("""\
using a = 1;
async function f() { await using b; }
"""),
    "resource_modifier_and_initializer_errors": strict_project("""\
declare using first;
export using second, third;
declare namespace Ambient { using untyped; using count = 1; }
"""),
    "ambient_initializer_references": strict_project("""\
enum E { Value }
declare const member = E.Value;
declare const indexed = E[`Value`];
declare const invalid = E[`missing`];
declare const incorrect: string = 1;
declare const bad = missing();
declare const { x } = unknownFactory();
declare namespace Ambient { using resource = unresolved(); }
"""),
    "decorated_binding_patterns": strict_project("""\
@dec const { a, b } = { a: 1, b: 2 };
@dec using [x, y] = [1, 2];
"""),
    "jsdoc_type_modifiers": strict_project("""\
declare const decorator: any;
class Example {
    @decorator() a?: string?;
    @decorator() b?: string!;
    @decorator() c?: *;
}
type Nested = Array<?number>;
type Optional = [string?, number?];
type Conditional<T> = T extends number ? string : boolean;
type UnknownName = Missing?;
type ArrayOfNumbers = number![];
"""),
    "jsdoc_modifier_assignment_and_narrowing": strict_project("""\
let text: string? = null;
let other: ?string = undefined;
function use(value: ?string) {
    let invalid: string = value;
    return value.length;
}
"""),
    "nullable_predicate_and_return_diagnostics": strict_project("""\
function check(a: string): a is ?string { return true; }
function get(): !string {}
function convert(): ?string { return true; }
"""),
    "predicate_parameter_assignability": strict_project("""\
function isNumber(value: string): value is number { return false; }
declare function narrow(value: string): value is string | number;
function assertString(value: number): asserts value is string {}
const invalid = (value: string): value is boolean => false;
class C { guard(x: number): x is string { return true; } }
type IsRest = (...xs: number[]) => xs is number[];
function valid(value?: string): value is undefined { return !value; }
"""),
    "literal_and_nullish_mismatch_display": strict_project("""\
let first: string | null = 1;
let second: string | boolean = -11;
let third: number | boolean = `abc`;
let fourth: boolean | undefined = 0x11;
const frozen = 2 as const;
let fifth: null = frozen;
declare const literal: 3;
function fail(): undefined { return literal; }
declare const minus: -5;
let sixth: null = minus;
let nullable: ?never = null;
declare let target: string | number | null;
target = false;
declare function take(value: string | number | bigint): void;
take(true);
"""),
    "mapped_type_extra_members": strict_project("""\
type Key = "a" | "b";
type Before = { enabled: boolean; [P in Key]: number };
type After = { [P in Key]?: number; readonly enabled: boolean; f(): string };
type Implicit = { [P in Key]; f(): string };
type Malformed = { [P in Key]: number; bad: Ignored };
interface Bad { [P in Key]: number }
class Invalid { [P in Key]: number }
const Other = class { [P in Key]: any };
type Valid = { [P in Key]: number } & { enabled: boolean };
const valid: Valid = { a: 1, b: 2, enabled: true };
"""),
    "indexed_type_parameter_constraints": strict_project("""\
type UnknownKey<T, K> = T[K];
type ConstrainedKey<T, K extends keyof T> = T[K];
type UnknownProperty<T> = T["field"];
type UnknownNested<T> = T[keyof T]["value"];
type Multiple<T> = T["missing"]["value"];
type Nested<T extends { field: { value: number } }> = T["field"]["value"];
type Indexed<T extends { [name: string]: { value: number } }, K extends keyof T> = T[K]["value"];
type ArrayItem<T extends string[]> = [T[number]["length"], T[number]["missing"]];
type Values<T extends readonly { x: string }[]> = { [P in keyof T]: T[P]["x"] };
type OpenKey<T extends readonly { x: string }[], K extends keyof T> = T[K]["x"];
type Mapped<T> = { [P in keyof T]: T[P] };
type MappedError<T> = { [P in "key"]: T[P] };
type Refined<T extends { x: number }> = T extends { y: string } ? [T["x"], T["y"]] : never;
type Read<T, K> = K extends keyof T ? T[K] : never;
type BadBoolean<T> = T[boolean];
type List<T extends string[]> = [T["0"], T["0.0"], string[]["0.0"], string[]["1"]];
"""),
    "generic_parameter_cycles_and_defaults": strict_project("""\
class Loop<T extends T> {}
interface Cycle<A extends B, B extends C, C extends B> {}
type Callback = <X extends Y, Y extends X>() => void;
const circular = <A extends B, B extends C, C extends A>() => {};
interface Deferred<T extends { child: T }, U extends U[], V extends keyof V> {}
type Invalid<T = U, U = number, V> = T;
type Valid<T, U = T[]> = [T, U];
interface Reference<T = Array<T>> {}
"""),
    "merged_type_parameter_identity": strict_project("""\
interface Change<T extends number> {}
interface Change<T> {}
interface Change<T extends string> {}
interface Extra<T> {}
interface Extra<T, U> {}
let missing: Extra<number>;
class Consistent<T> {}
interface Consistent<T, U = string> {}
let one: Consistent<number>;
let two: Consistent<number, boolean>;
new Consistent<number, string>();
class Inherited<T> {}
interface Inherited<T extends number> {}
new Inherited<string>();
interface Combined<T extends number> {}
interface Combined<T = string> {}
let bad: Combined<string>;
interface Parent<P = {}, S = {}> {}
declare class Parent<P, S> {}
class Child extends Parent<number> {}
interface Different<T = number> {}
interface Different<T = string> {}
namespace N { interface Local<T> {} export interface Shared<T> {} }
namespace N { interface Local<U> {} export interface Shared<U> {} }
"""),
    "circular_namespace_imports": strict_project("""\
namespace Outer {
    import A = B;
    import B = C;
    import C = A;
    import Tail = A;
}
namespace Independent {
    export namespace B { export interface Entry {} }
    import A = B;
    type Valid = A.Entry;
}
"""),
    "reserved_import_bindings": strict_project("""\
import * as package from "./absent";
import { foo as private } from "./missing";
import public from "./other";
"""),
    "strict_writes_and_bindings": strict_project("""\
eval = 1;
++eval;
(eval) += 2;
const fn = function arguments() {};
const obj = { set value(eval: number) {} };
try {} catch (eval) {}
try {} catch ({message: arguments}: any) {}
try {} catch (err) { let err = 1; }
delete missing;
delete (missing);
delete true;
function test(value: number) {
    delete value;
    arguments = 1;
    arguments = [true];
    arguments = {};
    arguments++;
    arguments += 2;
}
function shadow(arguments: number) { arguments++; }
"""),
    "local_class_heritage_and_function_names": strict_project("""\
function example() {
    var public = 10;
    var package = "";
    function package() {}
    const derived = class package extends public {};
    const base = 2;
    class Nested extends base {}
    class Unresolved extends Missing {}
    function twice() {}
    function twice() {}
}
"""),
    "strict_identifiers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts","mod.ts"]}',
            "main.ts": """\
function let() {}
function f(private: number) { return private; }
class C { public = 1; method(interface: number) { return this.public; } }
declare var protected: number;
const allowed = { private: 1, yield: 2 };
""",
            "mod.ts": "export function yield() {}\n",
        },
    ),
    "duplicate_expression_parameters": strict_project("""\
const fn = function (x: string, x: number) {};
const arrow = <T>(left: T, left: T) => {};
const pattern = ({ a: x }: { a: number }, [x]: number[]) => {};
const local = (x: string) => (x: string) => x;
namespace M { export const key = 0; }
import k = M.key;
import k = M.key;
"""),
    "duplicate_signature_bindings": strict_project("""\
interface Duplicate<T, T> { name: string; name: string }
interface More { x: number; x: number; x: string; maybe?: number; maybe: number }
type Bad = { "id": number; id: number };
function read<T extends string, T>(s: T) { return s; }
interface Methods {
    read(x: number): string;
    read(x: string): number;
    get current(): number;
    set current(value: number);
}
"""),
    "projected_union_array_element": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "schema.d.ts": """\
export interface Field<T> { readonly output: T }
export declare const text: Field<string>, num: Field<number>;
export declare function list<T extends Field<any>>(field: T): Field<ReadonlyArray<T["output"]>>;
export declare function record<F extends Record<string, Field<any>>>(fields: F): Field<{[K in keyof F]: F[K]["output"]}>;
export declare function union<const F extends readonly Field<any>[]>(fields: F): Field<{[K in keyof F]: F[K]["output"]}[number]>;
""",
            "model.ts": """\
import { text, num, list, record, union } from "./schema";
const items = union([list(text), list(num)]);
const rows = union([list(record({id: text})), list(record({id: text}))]);
export type Items = typeof items.output;
export type Rows = typeof rows.output;
""",
            "main.ts": """\
import type { Items, Rows } from "./model";
function use(items: Items, rows: Rows) {
    items.map(value => { const bad: boolean = value; return value; });
    rows.map(row => { const bad: number = row.id; return row.id; });
}
""",
        },
    ),
    "wrapped_callback_array_reader": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "box.d.ts": """\
export interface Box<T> { readonly value: T }
export declare const read: { <A>(box: Box<A>): A; <A, B>(box: Box<A>, f: (a: A) => B): B };
export declare const make: { <T>(f: (arg: number) => T): Box<T>; <T>(arg: T): Box<T> };
export declare const wrap: <A, T extends object>(f: (arg: A) => T) => (arg: A) => T;
export declare const erase: <A, T>(f: (arg: A) => T) => (arg: A) => Box<any>;
export declare function memo<T>(f: () => T, deps: readonly unknown[]): T;
""",
            "main.ts": """\
import { read, make, wrap, erase, memo } from "./box";
interface Row { id: string }
declare const ok: boolean;
const byKey = wrap((key: string) => make((n): readonly Row[] => [{id: key}]));
const box = byKey("key");
const rows = read(box);
const filtered = memo(() => ok ? rows : rows.filter(({id}) => id.length > 0), [rows]);
rows.map(row => { const bad: number = row.id; });
filtered.map(row => { const bad: number = row.id; });
const erased = erase((key: string) => make((n): readonly Row[] => [{id: key}]));
read(erased("key")).map(row => row.id);
""",
        },
    ),
    "imported_interface_method_projection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "carrier.d.ts": """\
export interface Carrier<T> {
    readonly output: T;
    readonly rebuilt: Carrier<T>;
    refine(): this["rebuilt"];
    replace(): Carrier<number[]>;
}
export declare const text: Carrier<string>;
""",
            "builders.ts": """\
import type { Carrier } from "./carrier";
type List<E extends Carrier<any>> = Carrier<ReadonlyArray<E["output"]>>;
export declare function list<E extends Carrier<any>>(element: E): List<E>;
""",
            "model.ts": """\
import { text } from "./carrier";
import { list } from "./builders";
const names = list(text).refine();
export type Names = typeof names.output;
const labels = list(text);
type Labels = typeof labels.output;
function local(names: Names, labels: Labels) {
    names.map(name => { const bad: number = name; });
    labels.map(label => { const bad: boolean = label; });
}
""",
            "main.ts": """\
import type { Names } from "./model";
function use(names: Names) {
    return names.map(name => { const bad: number = name; return name; });
}
""",
        },
    ),
    "url_static_results_and_shadowing": strict_project("""\
let url: string | null = null;
function latest(blob: Blob): string {
  if (url) URL.revokeObjectURL(url);
  url = URL.createObjectURL(blob);
  return url;
}
const invalid: number = URL.createObjectURL(new Blob());
const another: string = URL.canParse("https://example.com");
function custom(URL: {createObjectURL(): number}): number {
  return URL.createObjectURL();
}
"""),
    "static_class_conflicts": strict_project("""\
const names = { proto: "prototype" } as const;
const Inferred = class { static [names.proto]() {} };
class Allowed { static name() {} static length = 0; }
namespace Invalid { export default class Inside { static prototype() {} } }
"""),
    "static_class_conflicts_legacy": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"useDefineForClassFields":false},"files":["main.ts"]}',
            "main.ts": """\
const key = "length";
class Legacy {
    static name() {}
    static [key] = 0;
    static caller() {}
    static arguments = 0;
    name() {}
}
""",
        },
    ),
    "duplicate_class_and_parameter_bindings": strict_project("""\
class Duplicate {
    x = 1;
    constructor(public x: number) {}
    "label" = 1;
    label = 2;
    static prototype = 1;
    foo() {}
    foo() {}
    get test() { return 1; }
    test() {}
}
class Allowed {
    static x = 1;
    get x() { return 1; }
    set x(v: number) {}
    f(v: number): void;
    f(v: string): void;
    f(v: number | string) {}
}
function nested(a, [a, [b]], {b}) {}
function rest(x: number, ...x: number[]) {}
"""),
    "unicode_identifier_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": r"""
const \u{0061} = 12;
const a\u0061 = 34;
class C\u0032 {}
const sum: number = a + aa;
const wrong: string = \u0061a;
const \u{1D49C} = "x";
const bad: number = 𝒜;
function read(\u0062: string) {
  const \u0063 = b;
  const fail: number = c;
}
""",
        },
    ),
    "ambient_defaults_and_with_statements": strict_project("""\
declare module "library" {
  export default class C { method(): C; }
  export var item: C;
}
declare module "types" { export default interface Shape { x: number } }
declare module "augmentation" { module "library" {} }
with ({ x: 1 }) { x = 2; }
with (missing) { use(); }
// @ts-ignore
with ({ y: 1 }) { y++; }
const invalid: number = "bad";
"""),
    "primitive_alternative_narrowing": strict_project("""\
declare const channel: "stable" | "nightly" | undefined;
function current(): string { return typeof channel === "undefined" ? "dev" : channel; }
function missing(): string { return channel; }
function templateGuard(): string {
  if (`string` === typeof channel) return channel;
  return "local";
}
declare function defined<T>(x: T | null | undefined | void): x is T;
declare function present<T>(x: T | undefined): x is T;
declare const maybe: string | null | undefined;
if (defined(maybe)) {
  const yes: string = maybe;
} else {
  const no: null | undefined = maybe;
}
if (present(maybe)) {
  const stillNullable: string = maybe;
}
if (present<string | null | undefined>(maybe)) {
  const unchecked: string = maybe;
}
function theme(x: string | null): string {
  if ("light" === x || x === "dark") return x;
  return "auto";
}
function negative(x: string | null): string {
  if (x !== "light" && x !== "dark") return "auto";
  return x;
}
function chain(x: string | undefined): string {
  if (x !== "a" && x !== "b" && x !== "c") return "other";
  return x;
}
function nested(x: string | undefined, y: string): string {
  if (x === "a" || ("b" === x || x === "c")) return x;
  if (x === "a" || x === "b" || y === "c") return x;
  return "";
}
function mixed(x: string | null, y: string): string {
  if (x === "light" || y === "dark") return x;
  if (x === "light" || x === null) return x;
  return "";
}
"""),
    "collection_and_nullish_assertions": strict_project("""\
interface Target { value: number }
const a = null as Target;
const b = undefined as string;
const c = null as number | null;
const d = [1] as string[];
const e = [1, "x"] as [string, string];
const f = [undefined, ""] as [never, string];
const g = [1, "x"] as string[];
const h = [1, true] as string[];
const i = undefined as never;
let unchecked: any = undefined;
const j = unchecked as number;
function viaLocal() { const local: any = null; return local as string; }
"""),
    "contextual_collection_elements": strict_project("""\
const a: string[] = [1, 2, "ok"];
const b: readonly number[] = [false];
const c: boolean[][][] = [[[true, 1]]];
const d: [string, number, boolean] = [1, false, "x"];
const e: [string, number?, ...boolean[]] = ["ok", undefined, true, 1];
const f: { [key: string]: number } = {a: 1, b: "bad"};
const short: [number, string] = [1];
const long: [number, string] = [1, "x", false];
let items: string[];
items = [false];
function take(data: number[]) {}
take(["bad"]);
function produce(): number[] { return [false]; }
"""),
    "fresh_object_literal_fields": strict_project("""\
interface Row { label: string }
const a: Row = {label: "ok", extra: true};
const b: Row = {labl: "typo"};
const c: Row = {label: 1, extra: true};
const d: {id:number}[] = [{id:1}, {id:2, name:"unexpected"}];
const e: Row = {label:"x", extra:1} as Row;
const fields = {label:"x", extra:1};
const f: Row = fields;
const g: Row = {...fields};
const h: Row = {...fields, "extra": 1};
function accept(value: Row) {}
accept({label: "ok", extra: true});
function make(): Row { return {label: "value", other: 2}; }
interface Pair {label: string; done: boolean}
declare function load(): Pair | null;
const same: Row = load() ?? {label: "ok", done: true};
const different: Row = load() ?? {label: "ok", done: 1};
const i: Pair = {label: "ok"};
const j: Pair = {done: true};
const k: Pair = {label: false};
const l = {label: "yes"} satisfies Pair;
function consume(input: Pair) {}
consume({label: "hello"});
consume({});
"""),
    "required_record_fields": strict_project("""\
interface SourceRow { key: number; value: string }
interface TargetRow { key: number; value: number }
interface Several { a: number; b: number; c: string; d: string; e: string; f: number; g?: number }
declare const source: SourceRow;
const invalid: TargetRow = source;
const empty: Several = {};
const partial: { key: number; missing: string } = source;
const ok: { key: number; optional?: string } = source;
declare const decimals: { 1.0: string; 2.50: number };
const normalized: { 1: string; "2.5": number } = decimals;
function read(row: TargetRow = source): TargetRow { return source; }
"""),
    "nullable_structural_flow": strict_project("""\
interface Entry { id: number }
let cached: Entry | null = null;
const initial: Entry = cached;
function read(): Entry {
    if (cached !== null) return cached;
    cached = { id: 1 };
    return cached;
}
function unsafe(): Entry { return cached; }
function argument(value: Entry | null): Entry { return value; }
cached = { id: 2 };
const current: Entry = cached;
"""),
    "structural_property_assignments": strict_project("""\
namespace Source {
    interface Row<K, V> { key: K; value?: V }
    const row: Row<number, string> = { key: 1 };
    export const copy = row;
}
namespace Target {
    export let empty = { value: "" };
    export let numbers = { key: [1] };
    export let ok = { key: 0 };
}
Target.empty = Source.copy;
Target.numbers = Source.copy;
Target.ok = Source.copy;
declare let names: { data: string[] };
let counts = { data: [1, 2] };
counts = names;
"""),
    "accessor_contextual_setter": strict_project("""\
class Pair {
    set value(next) { next = "wrong"; }
    get value() { return 1; }
    get title(): string { return ""; }
    set title(next) { const n: number = next; }
    get first() { return "wrong"; }
    set first(next: number) {}
    set second(next: string) {}
    get second() { return 1; }
    get distinct(): string { return "ok"; }
    set distinct(next: number) {}
    static set value(next) {}
    set standalone(value) {}
}
declare class Ambient {
    set value(next);
    get value();
    get label(): string;
    set label(next);
}
"""),
    "strict_structural_null_assignments": strict_project("""\
interface Box<T> { value: T }
class Item { box: Box<number> = null; }
type OptionalBox<T> = Box<T> | undefined;
let item: Item = null;
let items: Item[] = undefined;
let valid: OptionalBox<string> = undefined;
let nullable: Item | null = null;
let empty: Box<null> = { value: null };
function read(arg: Item = null): Box<string> { return undefined; }
function list(): string[] { return null; }
async function done(): Promise<void> { return; }
async function load(): Promise<Box<string>> { return null; }
item = undefined;
"""),
    "indexed_callback_parameter_factory": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "lib.d.ts": """\
export interface Token<Self, Id, S> { new (_: never): Token.Instance<Id, S>; }
export declare namespace Token {
    interface Instance<Id, S> { key: Id; service: S }
}
export declare const make: {
    <T>(key: string): T;
    <Self, S>(): <const Id extends string>(key: Id) => Token<Self, Id, S> & { key: Id };
};
""",
            "model.ts": """\
import * as Lib from "./lib";
interface Item { id: number; name: string }
interface Shape { commit: (key: string, input: { events: readonly Item[] }) => void }
export class Job extends Lib.make<Job, Shape>()("job") {}
export interface Plain { service: Shape }
""",
            "main.ts": """\
import * as M from "./model";
function run(input: Parameters<M.Job["service"]["commit"]>[1] | null) {
    const command = input;
    if (!command) return;
    command.events.some(e => { const x: string = e.id; const y: number = e.name; return false; });
}
function inspect(input: Parameters<M.Plain["service"]["commit"]>[1]) {
    input.events.map(e => { const x: string = e.id; });
}
""",
        },
    ),
    "delegated_collection_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
export interface Effect<A,E=never,R=never> {
 readonly "~effect/Effect": { readonly _A: () => A; readonly _E: () => E; readonly _R: () => R };
 [Symbol.iterator](): Iterator<unknown, A, unknown>;
}
export declare const succeed: <T>(value:T)=>Effect<T>;
export declare namespace All {
 type Return<Arg, O> = O extends { discard: true } ? Effect<void> :
   Arg extends readonly Effect<infer A>[] ? Effect<ReadonlyArray<A>> :
   Effect<{ -readonly [K in keyof Arg]: Arg[K] extends Effect<infer A> ? A : never }>;
}
export declare const all: <const Arg extends readonly Effect<unknown>[] | Record<string,Effect<unknown>>, const O extends { readonly concurrency?:number; discard?:boolean }>(arg:Arg, opts?:O)=>All.Return<Arg,O>;
""",
            "main.ts": """\
import * as Effect from './service'
declare const rows: readonly string[]
declare const jobs: readonly Effect.Effect<number>[]
function* run() {
 const names = yield* Effect.all(rows.map(s=>Effect.succeed(s)))
 names.map(v=>{const bad:number=v;return v})
 const values = yield* Effect.all(jobs)
 values.map(v=>{const bad:string=v;return v})
 const pair = yield* Effect.all([Effect.succeed(1),Effect.succeed(2)], {concurrency:2})
 pair.map(v=>{const bad:string=v;return v})
 const discarded = yield* Effect.all(jobs, {discard:true})
 discarded.map(v=>v)
 const record = yield* Effect.all({count:Effect.succeed(42),name:Effect.succeed('x')})
 const wrong:string = record.count
 record.map(v=>v)
}
""",
        },
    ),
    "overloaded_collection_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "collection.ts": """\
export type Full<T> = readonly [T, ...T[]];
export declare const copy: <T>(input: readonly T[]) => T[];
export declare const lengths: <T>(input: readonly T[]) => number[];
export declare const ordered: {
    <B>(order: B): <A extends B>(input: Iterable<A>) => A[];
    <A extends B, B>(input: Full<A>, order: B): Full<A>;
    <A extends B, B>(input: Iterable<A>, order: B): Array<A>;
};
""",
            "main.ts": """\
import * as Collections from "./collection";
declare const rows: readonly string[];
declare const order: string;
Collections.copy(rows).map(x => { const bad: number = x; });
Collections.lengths(rows).map(x => { const bad: string = x; });
const sorted = Collections.ordered(rows.filter(row => row.length > 0), order);
sorted.some(x => { const bad: number = x; return false; });
declare const records: readonly { id: number }[];
Collections.copy(records).map(row => { const bad: string = row.id; });
""",
        },
    ),
    "generic_result_array_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "result.ts": "export interface Result<E, S> { value: S; error?: E }",
            "model.ts": """\
import * as R from "./result";
export interface Item { id: number; name: string }
export interface Page { items: readonly Item[] }
export declare function list(): R.Result<Error, ReadonlyArray<Item>>;
export declare function names(): R.Result<Error, string[]>;
export declare function page(): R.Result<Error, Page>;
""",
            "main.ts": """\
import * as Result from "./result";
import { list, names, page } from "./model";
function unwrap<T>(result: Result.Result<unknown, T>): T { return result.value; }
const items = unwrap(list());
items.map(x => { const wrong: string = x.id; });
unwrap(names()).map(name => { const wrong: number = name; });
const p = unwrap(page());
p.items.filter(x => { const wrong: boolean = x.id; return true; });
unwrap(page()).items.some(x => { const wrong: number = x.name; return false; });
""",
        },
    ),
    "imported_factory_callback_parameters": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "factory.d.ts": """\
type Fn = (...args: any[]) => any;
interface Builder { new (...args: any[]): any; }
type Implementation<T extends Fn> =
    T extends Builder ? never :
    T extends Fn ? (...args: Parameters<T>) => ReturnType<T> : never;
interface Options<T extends Fn> {
    replace(impl: Implementation<T>): void;
    listen(handler: (...args: Parameters<T>) => void): void;
    set(handler: T): void;
}
type Callback<T extends Fn> = Options<T> & T;
export declare function create<T extends Fn>(): Callback<T>;
export declare const api: { create: typeof create };
""",
            "main.ts": """\
import { create, api } from "./factory";
interface Input { id: string; count: number }
const a = api.create<(input: Input) => string>();
a.replace(input => {
    const wrong: number = input.id;
    const other: string = input.count;
    return input.id;
});
const b = create<(key: string, value: number) => boolean>();
b.listen((k, v) => { const x: number = k; const y: string = v; });
b.set((k, v) => { const good: string = k; const bad: string = v; return true; });
""",
        },
    ),
    "mapped_class_factory_union_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
interface Builder<Self, S extends Box<object>> {
    new (): S["output"];
    readonly output: Self;
}
export declare const names: Box<string[]>;
export declare function define<Self>(): <K extends string, F extends Record<string, Box<unknown>>>(
    key: K, fields: F
) => Builder<Self, Entry<{ readonly kind: Box<K> } & F>>;
export declare function choice<const M extends readonly Box<unknown>[]>(items: M): {
    readonly output: { [K in keyof M]: M[K]["output"] }[number]
};
""",
            "model.ts": """\
import { define, names, choice } from "./builder";
export class A extends define<A>()("first", { names }) {
    get code(): number {
        switch (this.kind) { case "first": return 1; }
    }
    get incomplete(): number {
        switch (this.kind) { case "first": break; }
    }
}
export class B extends define<B>()("second", { names }) {}
export type Either = A | B;
const selected = choice([A, B]);
export type Selected = typeof selected.output;
export class C extends define<C>()("third", { names }) {}
function localComplete(s: Selected | C): number {
    switch (s.kind) { case "first": case "second": case "third": return 1; }
}
function localIncomplete(s: Selected | C): number {
    switch (s.kind) { case "first": case "second": return 1; }
}
function localNames(s: Selected | C) {
    s.names.map(n => { const wrong: number = n; });
}
""",
            "main.ts": """\
import type { A, Either, Selected } from "./model";
function complete(s: Either): number {
    switch (s.kind) { case "first": case "second": return 1; }
}
function projected(s: Selected): number {
    switch (s.kind) { case "first": case "second": return 1; }
}
function incomplete(s: Either): number {
    switch (s.kind) { case "first": return 1; }
}
function values(s: A, t: Selected) {
    s.names.map(n => { const wrong: number = n; });
    t.names.map(n => { const wrong: boolean = n; });
}
""",
        },
    ),
    "mapped_record_pipeline_input": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Chain { pipe<B>(f: (self: this) => B): B }
interface List<S extends Box<unknown>> extends Chain { readonly output: readonly S["output"][] }
interface Defaulted<S extends Box<unknown>> { readonly output: S["output"] }
interface Amount extends Box<number>, Chain {
    readonly rebuilt: Amount;
    refine(): this["rebuilt"];
}
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
export declare const amount: Amount;
export declare function check<S extends Amount>(): (self: S) => S["rebuilt"];
export declare function list<S extends Box<unknown>>(item: S): List<S>;
export declare function fallback<S extends Box<unknown>>(value: S["output"]): (self: S) => Defaulted<S>;
export declare function entry<F extends Record<string, Box<unknown>>>(fields: F): Entry<F>;
""",
            "model.ts": """\
import { amount, entry, list, fallback, check } from "./builder";
const refined = amount.pipe(check());
const shape = entry({ direct: list(amount), filled: list(amount).pipe(fallback([])), checked: list(refined) });
export type Shape = typeof shape.output;
""",
            "main.ts": """\
import type { Shape } from "./model";
function run(value: Shape) {
    value.direct.map(n => { const bad: string = n; });
    value.filled.map(n => { const bad: string = n; });
    value.checked.map(n => { const bad: string = n; });
}
""",
        },
    ),
    "indexed_reader_callback_fields": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022"},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
export declare const text: Box<string>;
export declare const num: Box<number>;
export declare function record<F extends Record<string, Box<unknown>>>(fields: F): Entry<F>;
export declare function list<B extends Box<unknown>>(item: B): Box<ReadonlyArray<B["output"]>>;
export declare function reader<B extends Box<unknown>>(b:B, options?:{}): (input:unknown) => B["output"];
export interface Task<A> { [Symbol.iterator](): Generator<never, A, unknown> }
type Body = { <A, Args extends any[]>(fn: (...args: Args) => Generator<never, A, unknown> | Task<A>): (...args: Args) => Task<A> };
export declare const trace: Body & { (name: string): Body };
""",
            "base.ts": """\
import {record, list, text, num, reader} from "./builder";
export const Summary=record({ buckets: list(record({ model:text, count:num })) });
export type Summary=typeof Summary.output;
export const decodeSummary=reader(Summary);
""",
            "main.ts": """\
import {record, list, text, num, reader} from "./builder";
import {Summary,decodeSummary} from "./base";
const Local=record({ buckets: list(record({ model:text, count: num })) });
type Local = typeof Local.output;
const fromLocal=reader(Local);
const fromRemote=reader(Summary);
const a=fromLocal({});
const b=fromRemote({});
const c=decodeSummary({});
const d:Local=fromLocal({});
const e:Summary=decodeSummary({});
a.buckets.map(row=>{const wrong: number = row.model; return row.count;});
b.buckets.map(row=>{const wrong: number = row.model; return row.count;});
c.buckets.map(row=>{const wrong: number = row.model; return row.count;});
d.buckets.map(row=>{const wrong: number = row.model; return row.count;});
e.buckets.map(row=>{const wrong: number = row.model; return row.count;});
a.buckets.map(row => row.missing);
b.buckets.map(row => row.modell);
c.buckets.map(row => "other" in row ? row.other : row.model);
import { trace } from "./builder";
const inputs = ["{}"];
const many = inputs.map(x => decodeSummary(x));
many.find(r => true)?.buckets.map(row => { const wrong: number = row.model; });
const read = trace("read")(function* () {
    return inputs.map(x => fromLocal(x));
});
function* run() {
    const rows = yield* read();
    const found = rows.find(entry => true);
    if (!found) return;
    found.buckets.map(row => { const wrong: number = row.model; });
}
""",
        },
    ),
    "projected_array_function_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
export declare const text: Box<string>;
export declare function record<F extends Record<string, Box<unknown>>>(fields: F): Entry<F>;
export declare function list<B extends Box<unknown>>(item: B): Box<ReadonlyArray<B["output"]>>;
""",
            "model.ts": """\
import { text, record, list } from "./builder";
const row = record({ items: list(record({ name: text })) });
export type Row = typeof row.output;
""",
            "rows.ts": """\
import type { Row } from "./model";
export function rows(): Row[] { return []; }
""",
            "main.ts": """\
import type { Row } from "./model";
import { rows } from "./rows";
declare function direct(): Row[];
const [first] = rows();
first?.items.map(x => { const bad: number = x.name; });
const [, second] = direct();
second.items.map(x => { const bad: number = x.name; });
for (const row of rows()) row.items.map(x => { const bad: number = x.name; });
rows()[0]?.items.map(x => { const bad: number = x.name; });
direct()[0]?.items.map(x => { const bad: number = x.name; });
rows().map(row => row.items.map(x => { const ok: string = x.name; }));
""",
        },
    ),
    "mapped_record_tagged_union_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "builder.d.ts": """\
interface Box<T> { readonly output: T }
interface Entry<F extends Record<string, Box<unknown>>> {
    readonly output: { readonly [K in keyof F]: F[K]["output"] };
}
interface Choice<M extends readonly Box<unknown>[]> {
    readonly output: { [K in keyof M]: M[K]["output"] }[number];
}
export declare const amount: Box<number>;
export declare function entry<const K extends string, F extends Record<string, Box<unknown>>>(
    key: K, fields: F
): Entry<{ readonly kind: Box<K> } & F>;
export declare function wide<K, F extends Record<string, Box<unknown>>>(
    key: K, fields: F
): Entry<{ readonly kind: Box<K> } & F>;
export declare function choice<const M extends readonly Box<unknown>[]>(items: M): Choice<M>;
""",
            "model.ts": """\
import { amount, entry, wide, choice } from "./builder";
const shape = choice([entry("rect", { width: amount }), entry("circle", { radius: amount })]);
export type Shape = typeof shape.output;
const open = wide("rect", { width: amount });
export type Open = typeof open.output;
export type MaybeOpen = Open | undefined;
""",
            "main.ts": """\
import type { Open, Shape, MaybeOpen } from "./model";
function hasValue(s?: Open): s is Open { return s !== undefined; }
function maybe(s?: Open): s is MaybeOpen { return true; }
function read(s?: Open) {
    if (maybe(s)) { const unsafe = s.width; }
    if (hasValue(s)) { const wrong: string = s.width; return s.width; }
    return s.width;
}
function widened(s: Open): number {
    switch (s.kind) { case "rect": return 1; }
}
function complete(input: { shape: Shape }): number {
    let result: number;
    switch (input.shape.kind) {
        case "rect": result = 1; break;
        case "circle": result = 2; break;
    }
    return result;
}
function incomplete(s: Shape): number {
    switch (s.kind) { case "rect": return 1; }
}
function dimensions(s: Shape) {
    if ("width" in s) {
        const wrong: string = s.width;
    } else {
        const wrong: string = s.radius;
    }
}
""",
        },
    ),
    "imported_property_assignment_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "model.ts": "export interface Fields { a?: string[]; b: number[]; }\n",
            "main.ts": "import type {Fields} from './model';\n"
                       "let a: Fields['a']; let b: Fields['b']; const values = [a, b];\n",
        },
    ),
    "grammar_parameter_modifiers_and_const": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": "const missing, typed: number;\n"
                       "function f(public value) { const local: string; }\n"
                       "const callback = (private x: string) => x;\n"
                       "interface Factory { new (public n: number): Factory; }\n"
                       "declare class X { constructor(readonly field: number); }\n"
                       "class Y { constructor(public field: number) {} }\n",
        },
    ),
    "file_var_in_statement": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": "if (true) { var x = 1; } const s: string = x;\n"
                       "function shadow(x: string): string { return x; }\n"
                       "for (let i = 0; i < 2; i++) var y = i; y;\n"
                       "for (let v of [1]) var bad: string = v;\n",
        },
    ),
    "unused_patterns_and_merges": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noUnusedParameters":true,"noUnusedLocals":true},"files":["main.ts"]}',
            "main.ts": """\
interface Merged<T> { a: number }
interface Merged<T> { b: T }
function f({ a, b }: { a: number, b: string }) {
    const [x, y] = [1, 2];
    let m, n = 1;
    const { a: removed, ...rest } = {a: 1, b: 2};
    return rest;
}
const project = ({first, second}: {first: number; second: string}) => first;
class Secret {
    #brand = 0;
    has(value: object) { return #brand in value; }
    private writeOnly = 1;
    private set prop(value: number) { this.writeOnly = value; }
    update() { this.prop = 2; }
}
""",
        },
    ),
    "unused_scoped_bindings": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"noUnusedLocals":true,"noUnusedParameters":true}}',
            "tsconfig.json": '{"extends":"./base.json","files":["main.ts"]}',
            "main.ts": """\
function called<T, U>(a: T, b: typeof a, _ignored: string, extra: number) {
    let written = 0;
    written = 1;
    const nested = (v: T, unused: number) => v;
    return nested(b, written + 1);
}
export const result = called(1, 2, "", 3);
function neverCalled<X, Y>() { let onlyWritten: number; onlyWritten = 2; }
export class A {
    private x = 1;
    private y = 2;
    constructor(private p: number) { console.log(p); }
    read() { return this.x; }
}
""",
        },
    ),
    "unused_parameters_only": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"noUnusedParameters":true},"files":["main.ts"]}',
            "main.ts": "export {}; function f<T>(unused: number, _ok: boolean) { const local = 1; }\n",
        },
    ),
    "indexed_property_assignment_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": "interface X { a?: Record<string, unknown>; b: object; c: object | undefined }\n"
                       "function f() { let x: X['a']; let y: X['b']; let z: X['c']; return [x,y,z]; }\n",
        },
    ),
    "script_var_assignment_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": "var Array: ArrayConstructor; Array();\n"
                       "var n: number; n; var n = 2; n;\n",
        },
    ),
    "long_binary_expression_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": 'function sum(n: number) { const result: string = n' + ' + 1' * 12000 + '; }\n'
                       'const text: number = ""' + ' + "x"' * 12000 + ';\n',
        },
    ),
    "required_array_in_returned_intersection": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "model.ts": "export interface Model { labels: ReadonlyArray<string> }\n",
            "builder.ts": """\
import type { Model } from "./model";
type Extended = Model & { readonly counts?: ReadonlyArray<number> };
type RequiredCounts = { readonly counts: ReadonlyArray<number> };
export declare function read(): Extended & RequiredCounts;
export declare function reverse(): RequiredCounts & Extended;
""",
            "main.ts": """\
import { read, reverse } from "./builder";
const a = read();
const b = reverse();
a.labels.map(label => { const wrong: number = label; });
a.counts.map(count => { const wrong: string = count; });
b.labels.map(label => { const wrong: number = label; });
b.counts.map(count => { const wrong: string = count; });
""",
        },
    ),
    "paired_container_callback_overloads": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "ops.d.ts": """\
export interface Box<T> { value: T }
export const zip: {
    <A, B, R>(other: Box<B>, f: (a: A, b: B) => R, options?: { async?: boolean }): (self: Box<A>) => Box<R>;
    <A, B, R>(self: Box<A>, other: Box<B>, f: (a: A, b: B) => R, options?: { async?: boolean }): Box<R>;
};
export declare function join<A, B, R>(left: Box<A>, right: Box<B>, f: (a: A, b: B) => R): Box<R>;
""",
            "main.ts": """\
import * as Ops from "./ops";
declare const left: Ops.Box<number>;
declare const right: Ops.Box<string>;
Ops.zip(left, right, (a, b) => { const x: string = a; const y: number = b; });
Ops.zip(right, left, (a, b) => { const x: number = a; const y: string = b; }, {});
Ops.join(left, right, (a, b) => { const x: string = a; const y: number = b; });
Ops.zip<number, string, void>(left, right, (a, b) => { const x: string = a; const y: number = b; });
declare const items: Ops.Box<string[]>;
Ops.zip(items, left, (a, b) => a.map(x => { const wrong: number = x; }));
declare const untyped: any;
untyped(left, right, (a, b) => [a, b]);
""",
        },
    ),
    "default_project_libraries": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noEmit":true},"files":["main.ts"]}',
            "main.ts": """\
interface API<T> { get(): Promise<T> }
declare const api: API<number>;
api.get().then(value => value + 1);
Promise.resolve("ok").then(value => { const result: number = value; });
""",
        },
    ),
    "shadowed_promise_member": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "main.ts": """\
export interface Promise<T> { then: any }
interface API { get(): Promise<number> }
declare const api: API;
api.get().then(value => value);
""",
        },
    ),
    "removed_options_jsonc": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": """\
{
  "compilerOptions": {
    /* 📦 */ "moduleResolution": "Node",
    "downlevelIteration": false,
    "target": /* legacy */ "es5",
    "module": "AMD",
    "noEmit": true,
  },
  "files": ["main.ts"]
}
""",
            "main.ts": 'const invalid: number = "skip semantic errors";\n',
        },
    ),
    "removed_options_inherited": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"target":"ES5","moduleResolution":"classic"}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"target":"esnext","noEmit":true},'
                             '"files":["main.ts"]}',
            "main.ts": "const value = 42;\n",
        },
    ),
    "removed_options_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es5","outDir":"dist"},"files":["main.ts"]}',
            "main.ts": 'const answer: string = "yes";\n',
        },
    ),
    "removed_options_block_emit": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"module":"System","noEmitOnError":true,"outDir":"dist"},'
                             '"files":["main.ts"]}',
            "main.ts": 'const answer: string = "yes";\n',
        },
    ),
    "exponent_syntax_before_options_and_semantics": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"es5","noEmit":true},"files":["main.ts"]}',
            "main.ts": 'const a: string = 2; let b = -a ** 3; let c = <number>a ** 2;\n',
        },
    ),
    "navigator_promise_context": strict_project("""\
const storage = navigator.storage;
storage.getDirectory().then(directory => directory.kind);
window.navigator.storage.persisted().then(flag => { const bad: string = flag; });
function estimate(manager: StorageManager) { manager.estimate().then(item => item.usage); }
navigator.clipboard.readText().then(text => { const bad: number = text; });
navigator.clipboard.writeText("text").then(result => { const bad: string = result; });
function shadow(navigator: any) {
    navigator.storage.getDirectory().then(directory => directory);
    navigator.clipboard.readText().then(text => text);
}
"""),
    "async_member_results": strict_project("""\
interface Service { read(): Promise<string> }
function invoke(read: Service["read"]) {
    read().then(token => { const bad: number = token; });
}
function create(input: Service, next: Service) {
    let read = input.read;
    const load = () => read().then(token => { const bad: number = token; });
    read = next.read;
    let opaque: any = input.read;
    opaque().then(token => token);
    return load;
}
declare const maybe: (() => Promise<number>) | null;
if (maybe) maybe().then(n => { const bad: string = n; });
const service = { async read() { return "hello"; } };
service.read().then(value => { const bad: number = value; });
class Reader {
    async read() { return 1; }
    test() { this.read().then(value => { const bad: string = value; }); }
}
"""),
    "promise_member_context": (
        ["-p", "tsconfig.json"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"target":"ES2022","strict":true,"noEmit":true},'
                             '"files":["main.ts"]}',
            "api.ts": """\
export interface API<T> {
    get(): Promise<T>;
    result: Promise<T>;
    load: () => Promise<T>;
}
""",
            "main.ts": """\
import type { API } from "./api";
declare const api: API<number>;
api.get().then(value => { const a: string = value; });
api.result.then(value => { const a: string = value; });
api.load().then(value => { const a: string = value; });
api.get().catch(cause => void cause);
type Later<T> = Promise<T>;
declare function read(): Later<string>;
read().then(v => { const a: number = v; });
declare const blob: Blob;
createImageBitmap(blob).then(bitmap => bitmap.width);
function test(createImageBitmap: any) { createImageBitmap(blob).then(bitmap => bitmap.width); }
declare const untyped: any;
untyped.then(value => value);
""",
        },
    ),
    "unchecked_index_compound_reads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
declare const counts: { [key: string]: number };
declare const slots: { [index: number]: number };
declare const nameKey: string;
declare const i: number;
counts.red++;
--counts.red;
counts.red *= 2;
++counts["red"];
counts[nameKey]--;
slots[3] += 1;
slots[i]++;
""",
        },
    ),
    "unchecked_index_compound_guard": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
declare const counts: { [key: string]: number };
declare const other: { [key: string]: number };
declare const key: string, nextKey: string;
if (counts[key] !== undefined) counts[key]++;
if (counts[key] !== undefined) counts[nextKey]++;
if (counts.red !== undefined) other.red++;
counts.red ??= 0;
counts["red"]++;
counts[key] ??= 0;
counts[key] += 2;
""",
        },
    ),
    "unchecked_index_compound_bigint": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2020","noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
declare const counters: { [key: string]: bigint };
counters.missing ??= 0;
counters.missing++;
counters.present ??= 0n;
counters.present++;
""",
        },
    ),
    "unchecked_index_compound_loose": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
declare const counts: { [key: string]: number };
counts.red++;
counts["blue"] += 1;
""",
        },
    ),
    "receiver_guard_assignment_inherited": strict_project("""\
class Item {
    isEmpty(): this is Empty { return this instanceof Empty; }
    isFull(): this is Full { return this instanceof Full; }
}
class Empty extends Item { static count = 0; }
class Full extends Item { size!: number; name!: string; }
declare const item: Item;
item.isFull = item.isEmpty;
"""),
    "receiver_guard_assignment_methods": strict_project("""\
class Item {
    isBox(): this is Box { return this instanceof Box; }
    isBag(): this is Bag { return this instanceof Bag; }
}
class Box extends Item { open() {} }
class Bag extends Item { carry() {} }
const item: Item = new Box();
item.isBox = item.isBag;
item.isBag = item.isBox;
"""),
    "receiver_guard_assignment_interface": strict_project("""\
class Base {
    isA(): this is A { return this instanceof A; }
    isB(): this is B { return this instanceof B; }
}
class A extends Base { a!: number; }
class B extends Base { b!: string; }
interface View extends Base {}
declare const view: View;
view.isA = view.isB;
"""),
    "receiver_guard_assignment_structural": strict_project("""\
class Base {
    isA(): this is A { return this instanceof A; }
    isB(): this is B { return this instanceof B; }
}
class A extends Base { value!: number; }
class B extends Base { value!: number; }
function assign(item: Base) {
    item.isB = item.isA;
    item.isA = item.isA;
}
"""),
    "instanceof_optional_union_after_in": strict_project("""\
class A { a?: string; }
class B { b?: string; }
function read(x: A | B) {
    if ("a" in x) x.a = "value";
    else {
        const result: string = x instanceof A ? x.a : x.b;
    }
}
"""),
    "instanceof_optional_union_reverse": strict_project("""\
class A { a?: number; }
class B { b?: number; }
function read(x: B | A) {
    const result: number = x instanceof A ? x.a : x.b;
    const allowed: number | undefined = x instanceof B ? x.b : x.a;
}
"""),
    "instanceof_optional_union_negative": strict_project("""\
class A { a?: string; }
class B { b?: string; }
function read(x: A | B) {
    if (!(x instanceof A)) {
        const result: string = x.b;
    }
}
"""),
    "getter_logical_guard_pair": strict_project("""\
declare var source: string | number;
var result: string | number;
var obj = {
    get prop() { return source; },
    set prop(value: string | number) {}
};
result = typeof obj.prop === "string" && obj.prop;
result = "number" !== typeof obj.prop && obj["prop"];
"""),
    "getter_logical_guard_annotated": strict_project("""\
declare var source: string | number;
var result: string | number;
const obj = { get item(): string | number { return source; } };
result = typeof obj.item !== "string" && obj.item;
result = typeof obj["item"] === "string" && obj.item;
"""),
    "getter_logical_guard_wider_setter": strict_project("""\
var result: string | number;
const obj = {
    set value(next: string | number | boolean) {},
    get value() { return "start"; }
};
result = typeof obj.value !== "string" && obj.value;
"""),
    "getter_logical_guard_narrower_read": strict_project("""\
var result: string | number;
const obj = {
    get value(): number { return 1; },
    set value(next: string | number) {}
};
result = typeof obj.value === "string" && obj.value;
"""),
    "getter_logical_guard_other_receiver": strict_project("""\
declare var source: string | number;
declare const other: { prop: string | number };
var result: string | number;
const obj = { get prop(): string | number { return source; } };
result = typeof obj.prop === "string" && other.prop;
"""),
    "enclosing_namespace_guard_logical": strict_project("""\
var size: number;
var result: string | number;
namespace Outer {
    var local: string | number;
    export var shared: string | number;
    namespace Inner {
        size = typeof local === "string" && local.length;
        result = typeof shared === "string" && shared;
    }
}
"""),
    "enclosing_namespace_guard_branches": strict_project("""\
var size: number;
namespace Outer {
    export let value: string | number;
    namespace Inner {
        if (typeof value !== "string") size = value;
        else size = value;
    }
}
"""),
    "enclosing_namespace_guard_private_let": strict_project("""\
var size: number;
namespace Outer {
    let value: string | number;
    namespace Inner {
        if (typeof value !== "string") size = value;
    }
}
"""),
    "namespace_definite_assignment": strict_project("""\
let n: string;
namespace M {
    interface Row { id: string }
    export var item: Row;
    export const copy = item;
    let n: number;
    if (Math.random()) n = 1;
    n;
    n = 2;
    const ok = n;
    const early = later;
    let later = 1;
    item = { id: "ok" };
    const assigned = item;
}
n;
"""),
    "namespace_generic_null_assignments": strict_project("""\
namespace N {
    export class Box<T> { empty(): Box<T> { return null; } }
    export interface Tag { kind: string }
    export function local(): Tag { return null; }
    export function qualified(): N.Box<N.Tag> { return null; }
    export function nullable(): Tag | null { return null; }
}
const broken: N.Box<number> = undefined;
const valid: N.Box<number> = new N.Box<number>();
"""),
    "imported_homogeneous_tuple_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "model.ts": """\
export interface Item { id: string }
export interface Data {
    fixed: [number, number];
    list: readonly [string, ...Array<string>];
    items: readonly [Item, ...Item[]];
    mixed: [string, number];
}
export type Result = { tag: "ok", values: readonly [string, ...Array<string>], rows: [Item, ...Item[]] }
                   | { tag: "error", reason: string };
""",
            "main.ts": """\
import type { Data, Result } from "./model";
function run(d: Data, r: Result) {
    d.fixed.map(n => { const bad: string = n; });
    d.list.map(n => { const bad: number = n; });
    d.items.map(item => { const bad: number = item.id; });
    d.mixed.map(n => { const bad: boolean = n; });
    const first: string = d.mixed[0];
    const second: number = d.mixed[1];
    const invalid: string = d.mixed[1];
    const head: string = d.list[0];
    const tail: string = d.list[1];
    if (r.tag === "ok") r.values.map(n => { const bad: number = n; });
    if (r.tag === "ok") r.rows.map(item => { const bad: number = item.id; });
}
""",
        },
    ),
    "computed_key_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext"},"files":["main.ts"]}',
            "main.ts": """\
declare const flag: boolean, mixed: number | number[], nameOrId: string | number;
declare const token: symbol, dynamic: any;
const obj = { [nameOrId]: 0, [token]: 1, [dynamic]: 2, [flag]: 3, [mixed]: 4 };
class C {
    static [true]() {}
    get [null]() { return 1; }
    [[]]() {}
    [Symbol.iterator]() {}
}
const D = class { [{}]() {} };
function keys<T, K extends keyof T>(item: T, key: K) {
    return { [item]: 0, [key]: 1 };
}
""",
        },
    ),
    "enum_member_index_diagnostics": strict_project("""\
enum Numeric { Apple }
enum Textual { Apple = "fruit" }
const enum Inline { Apple }
enum Empty {}
declare let key: string, position: number;
const wrong: number = Empty["2"];
const reverse: number = Numeric[position];
Empty[0];
Numeric[key];
Textual[key];
Textual[position];
Numeric.Aple;
Numeric["missing"];
Numeric.toString();
Numeric["0"];
Numeric[0];
Textual[4];
Textual["missing"];
Textual["Aple"];
Inline["Aple"];
Inline.Aple;
Inline[0];
"""),
    "named_mappers_and_flat_map": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "source.ts": "export function convert(value: number): string { return String(value); }\n",
            "main.ts": """\
import { convert } from "./source";
declare function memo<T>(make: () => T, deps: readonly unknown[]): T;
function positive(v: number): boolean { return v > 0; }
function test(items: number[]) {
    items.map(positive).map(result => { const bad: string = result; });
    items.map(convert).map(result => { const bad: number = result; });
    items.map(String).map(result => { const bad: boolean = result; });
    items.flatMap(item => [item]).map(result => { const bad: boolean = result; });
    const fromFactory = memo(() => items.map(v => String(v)), []);
    fromFactory.map(result => { const bad: boolean = result; });
}
function shadow(items: number[], String: (value: number) => number) {
    items.map(String).map(result => { const good: number = result; });
}
""",
        },
    ),
    "fallback_record_array_callbacks": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
interface Row { labels: string[] }
interface Store { rows: Record<string, Row> }
declare function empty(): Row;
function read(state: Store, key: string, row: Row | null, loose: any) {
    const existing = state.rows[key] ?? empty();
    existing.labels.map(label => { const wrong: number = label; });
    const selected = row || empty();
    selected.labels.filter(label => { const wrong: boolean = label; return true; });
    const current = row ? row : empty();
    current.labels.some(label => { const wrong: number = label; return true; });
    const unchecked = loose ?? empty();
    unchecked.labels.map(label => label);
}
""",
        },
    ),
    "enumerated_record_loop_fields": strict_project("""\
interface Row { labels: string[] }
interface Store { rows: Record<string, Row> }
function read(state: Store) {
    for (const [key, row] of Object.entries(state.rows)) {
        row.labels.map(value => { const bad: number = value; });
    }
    const values = Object.values(state.rows);
    for (const row of values) {
        row.labels.filter(value => { const bad: boolean = value; return !!value; });
    }
}
function shadow(Object: { values(input: unknown): any[] }) {
    for (const row of Object.values({})) row.labels.map(value => value);
}
"""),
    "conflict_marker_recovery": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "main.ts": "const text = `\n<<<<<<< inside template\n`;\n"
                       "class C {\n<<<<<<< HEAD\n    value = 1;\n||||||| common\n    value = 2;\n"
                       "=======\n    value = 3;\n>>>>>>> incoming\n}\n",
        },
    ),
    "duplicate_declaration_modifiers": strict_project("""\
export export interface Example {}
namespace Outer {
    declare declare var v: number;
    export export namespace Inner { export export class C {} }
}
const invalid: number = "bad";
"""),
    "invalid_namespaces_and_instantiations": strict_project("""\
module { module { export const id = 1; } }
f<string>.name;
f<number>?.key;
"""),
    "yield_outside_generator": strict_project("""\
function plain() { yield missing; }
function* valid() { yield 1; const inner = () => yield 2; }
class Example { method() { yield "bad"; } }
yield value;
const wrong: string = 7;
"""),
    "ambient_namespace_statements": strict_project("""\
declare namespace Outer {
    while (unknownFlag);
    if (enabled) { missing(); }
    enabled();
    function invalid() { unknownCall(); }
    export const enabled = true;
    export var fn = () => false;
    namespace Inner { return 1; }
}
const wrong: number = "bad";
"""),
    "namespace_reads_and_writes": strict_project("""\
var externalNumber: number;
namespace Outer {
    externalNumber;
    var localNumber: number;
    localNumber;
    export namespace Inner { export var value = 1; }
    Inner = { value: 1 };
}
Outer = {};
namespace Types { export interface Shape {} }
Types = {};
enum Color { Red }
Color = 1;
class Example {}
Example = 1;
"""),
    "ambient_block_signatures": strict_project("""\
{
    declare function f() {}
    export function f() {}
    declare export function f() {}
    export declare function g(arg);
    declare async function h() {}
}
"""),
    "block_function_signatures": strict_project("""\
{
    function foo(arg);
    function bar() {}
    const after: string = 42;
}
{
    function read(x: number): string;
    read();
}
{
    function parse(): void;
    function parse(text: string) {}
}
{
    function print(value: string): void;
    function print(value: number): void;
    function print(value: string | number) {}
}
"""),
    "assigned_member_signature": strict_project("""\
declare class Reader {
    count(value: string): number;
    parse: (value: string) => number;
    log(value: string): void;
}
declare const reader: Reader;
reader.count = text => text;
reader.count = text => { return "wrong"; };
reader.count = (text: boolean) => 1;
reader.parse = (text: boolean) => "wrong";
reader.parse = async text => 1;
reader.parse = (text, radix = 10) => {};
reader.log = text => 1;
reader.log = (x, y) => 1;
reader.count = text => 1;
"""),
    "assigned_overloaded_class_callback": strict_project("""\
declare class Target {
    add(dx: number, dy: string): void;
    add(dx: string, dy: number): void;
    visit(value: string): void;
    visit(value: number, flag: boolean): void;
}
declare const target: Target;
Target.prototype.add = (x, y) => { const bad: number = x; };
target.add = (x, y) => x.missing();
target.visit = (x, y) => { const bad: string = x; };
target.visit = (x, y, z) => {};
"""),
    "assigned_class_callback": strict_project("""\
declare class Point {
    add(dx: number, dy: string): void;
    visit: (value: string) => void;
}
declare const point: Point;
Point.prototype.add = function (x, y) {
    const bad: string = x;
    const other: number = y;
};
point["add"] = (x, y) => x.missing();
point.visit = value => { const bad: number = value; };
Point.prototype.add = (x, y, z) => {};
point.visit = (x, y) => {};
class Store<T> {
    set value(fn: string | ((item: T) => string)) {}
    get value(): string { return ""; }
}
const store = new Store<{ name: string }>();
store.value = item => item.name;
store["value"] = item => item.name;
"""),
    "mutable_instance_method_context": strict_project("""\
namespace Library {
    export class C<T> {
        visit(fn: { (x: T): void }, value: T): void { fn(value); }
    }
}
var numbers = new Library.C<number>();
let strings = new Library.C<string>();
numbers.visit(function (x) { const bad: string = x; }, 18);
strings.visit(x => x.missing(), "a");
let untyped: any = new Library.C<number>();
untyped.visit(x => x, 1);
"""),
    "factory_method_return_type": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"module":"esnext","target":"esnext"},"files":["main.ts"]}',
            "service.ts": """\
interface Row { id: number }
export interface Table {
    lines: (text: string) => Row[][];
    rows(text: string): Row[];
    labels(): string[];
}
export declare function open(): Promise<Table>;
""",
            "main.ts": """\
import { open, type Table } from "./service";
const table = await open();
const show = (lines: ReturnType<typeof table.lines>) =>
    lines.map(line => line.map(({ id }) => { const bad: string = id; }));
const read = (rows: ReturnType<Table["rows"]>) =>
    rows.map(row => { const bad: string = row.id; });
const labels = (items: ReturnType<typeof table.labels>) =>
    items.map(label => { const bad: number = label; });
""",
        },
    ),
    "exported_array_result_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "base.ts": """\
type Row = { id: number };
export function select<T extends Row>(input: readonly T[]) {
    const active = input.filter(row => row.id > 0);
    return { rows: active.filter(row => row.id < 10) };
}
export declare function labels(): readonly { text: string }[];
""",
            "service.ts": """\
import { select, labels } from "./base";
export function state() {
    const selected = select([{ id: 1 }]);
    const items = labels();
    return { ...selected, items };
}
""",
            "main.ts": """\
import { state } from "./service";
const { rows, items } = state();
rows.map(row => { const bad: string = row.id; });
items.map(item => { const bad: number = item.text; });
""",
        },
    ),
    "private_return_type_context": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "carrier.ts": """\
export interface Context<T> { value: T }
export declare function create<T>(initial: T): Context<T>;
export declare function read<T>(context: Context<T>): T;
""",
            "service.ts": """\
import { create, read } from "./carrier";
declare const rows: readonly { id: number }[];
function state() { return { rows }; }
const context = create<(ReturnType<typeof state> & { title: string }) | null>(null);
export function current() { return read(context); }
export function required() {
    const value = current();
    if (value === null) throw Error();
    return value;
}
""",
            "main.ts": """\
import { current, required } from "./service";
current()?.rows.map(row => { const bad: string = row.id; });
required().rows.map(row => { const bad: string = row.id; });
""",
        },
    ),
    "exported_filtered_rows": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
type Row = { id: number };
declare const all: readonly Row[];
export function read() {
    const rows = all.filter(row => row.id > 0);
    return { rows };
}
""",
            "main.ts": """\
import { read } from "./service";
read().rows.map(row => { const bad: string = row.id; });
""",
        },
    ),
    "spread_array_results": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
declare const rows: readonly { id: number }[];
export function read() { return { rows }; }
export function copy() {
    const state = read();
    return { ...state, count: 1 };
}
export function replace() { return { ...read(), rows: ["a"] }; }
copy().rows.map(row => { const bad: string = row.id; });
""",
            "main.ts": """\
import { read, copy, replace } from "./service";
export function clone() { return { ...read(), other: true }; }
clone().rows.map(row => { const bad: string = row.id; });
copy().rows.map(row => { const bad: string = row.id; });
replace().rows.map(row => { const bad: number = row; });
""",
        },
    ),
    "exported_factory_object": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
declare function memo<T>(factory: () => T, deps: readonly unknown[]): T;
declare const rows: readonly { id: number }[];
export function read() {
    return memo(() => ({ rows }), [rows]);
}
export const select = () => memo(() => {
    const labels = ["a", "b"];
    return { labels };
}, []);
""",
            "main.ts": """\
import { read, select } from "./service";
read().rows.map(row => { const bad: string = row.id; });
select().labels.forEach(label => { const bad: number = label; });
""",
        },
    ),
    "generic_callback_method_results": strict_project("""\
interface Chain<T> {
    then<U>(fn: (value: T) => Chain<U>): Chain<U>;
    then<U>(fn: (value: T) => U): Chain<U>;
    map<U>(fn: (value: T) => U): Chain<U>;
    tap<U>(fn: (value: T) => U): Chain<T>;
}
declare const chain: Chain<number>;
chain.then(x => { return "text"; }).then(y => { const wrong: number = y; });
chain.map(x => true).map(y => y.missing());
chain.map(x => x).map(y => { const wrong: string = y; });
chain.map((x): string => "text").map(y => y.length);
chain.tap(async x => "done").map(y => { const wrong: string = y; });
"""),
    "namespace_interface_callback": strict_project("""\
declare namespace Services.Queue {
    export interface Source<T> {
        then<U>(fn?: (value: T) => Source<U>): Source<U>;
        then<U>(fn?: (value: T) => U): Source<U>;
    }
}
declare const queue: Services.Queue.Source<string>;
queue.then(function (s) { return 34; });
queue.then(s => { const wrong: number = s; });
queue.then(s => s.missing());
"""),
    "overload_group_order_identity": strict_project("""\
interface A { (x: {s: string}): string; (x: {n: number}): number; }
interface B { (p: {s: string}): string; (q: {n: number}): number; }
interface C { (x: {n: number}): number; (x: {s: string}): string; }
declare var v: A;
declare var v: B;
v({s: "", n: 1}).toLowerCase();
declare var w: A;
declare var w: C;
w({n: 1, s: ""}).bad();
"""),
    "overload_group_order_freshness": strict_project("""\
interface Convert { (x: {s: string}): string; (x: {n: number}): number; }
declare const convert: Convert;
const both = {s: "", n: 1};
convert(both).toLowerCase();
convert({s: "ok"}).toLowerCase();
convert({n: 1}).toFixed();
convert({s: true, n: ""});
"""),
    "overload_group_order_common_result": strict_project("""\
interface Format { (x: {s: string}): string; (x: {n: number}): string; }
declare const format: Format;
format({s: "", n: 1}).toLowerCase();
format({s: "", n: 1}).bad();
"""),
    "overloaded_interface_callback": strict_project("""\
interface Chain<T> {
    then<U>(fn?: (value: T) => Chain<U>): Chain<U>;
    then<U>(fn?: (value: T) => U): Chain<U>;
    on(event: "end", fn: (code: number) => void): void;
    on(event: "data", fn: (chunk: T) => boolean): void;
    on(event: "data", fn: (chunk: T) => void): void;
    visit(value: string): void;
    visit(fn: (value: T) => void): void;
    accept(fn: any): void;
    accept(fn: (value: T) => void): void;
}
declare const chain: Chain<string>;
chain.then(function (s) { return 34; });
chain.then(s => { const wrong: number = s; });
chain.on("data", s => { const wrong: number = s; });
chain.visit(s => s.missing());
chain.accept(s => s);
"""),
    "primitive_collection_assignments": strict_project("""\
const badKey: Map<string, number> = new Map([[1, 2]]);
const badValue: Map<number, string> = new Map([[1, 2], [2, null]]);
const badBoth: Map<string, boolean> = new Map<number, string>();
const readonlyMap: ReadonlyMap<string, boolean> = new Map([[1, "text"]]);
const badSet: Set<string> = new Set(["a", 1]);
const readonlySet: ReadonlySet<number> = new Set(["a", 1]);
const ok: Map<number, string | null> = new Map([[1, null]]);
const allowed: Set<number | boolean> = new Set([1, false]);
declare function take(values: Map<string, number>): void;
take(new Map([[1, 1]]));
take(new Map([["a", 1]]));
"""),
    "map_constructor_overloads": strict_project("""\
const first = new Map([["", true], ["", 0]]);
const last = new Map([["", 0], ["", true]]);
const mixed: string = new Map([[1, 0], ["key", 1]]);
const pairs = new Map([["a", 0], [1, false]]);
const valid = new Map([["", 1], ["other", undefined]]);
const typed = new Map<string, number>([[1, true], ["", 1]]);
const optional: number = new Map(undefined);
const absent: number = new Set(undefined);
function custom(Map: any) { return new Map([["", 0], ["", true]]); }
"""),
    "generic_library_to_primitive": strict_project("""\
const set: number = new Set(["a", "b"]);
const map: string = new Map([["one", 1]]);
const weak: string = new WeakSet<object>();
const typed: number = new Map<string, boolean>();
const direct: number = Promise.resolve(1);
const nested: string = Promise.resolve(Promise.resolve({ id: 1 }));
declare function take(value: number): void;
take(Promise.reject("failed"));
async function contextual(): Promise<number> { return new Promise(resolve => resolve(1)); }
async function unwrapped(): Promise<number> { return Promise.resolve(1); }
function synchronous(p: Promise<string>): string { return p; }
function shadowed(Set: any) { const ok: number = new Set(); }
"""),
    "annotated_arrow_results": strict_project("""\
const record = (): number => ({ cost: 1 });
const list = (): number => { return ["test"]; };
const regexp = (): string => /hi/;
const named = (): number => class Example {};
const grouped = (): number => (true);
const literal = (): 1 => 2;
const callback = (): number => () => 1;
const valid = (): { id: number } => ({ id: 1 });
const validList = (): string[] => { return ["test"]; };
declare function take(value: number): void;
take(/test/i);
"""),
    "type_accessor_implementations": strict_project("""\
interface Invalid {
    get amount(): number { return "wrong"; }
    set label(value: string) { value = 1; }
    get unresolved() { return missing; }
}
type Pair = {
    get key() { return 1; }
    set key(v: string) {}
};
interface Inferred { get size(): number; set size(v); }
interface Untyped { get name(); set enabled(flag); }
interface Valid { get text(): string; set text(value: string); }
"""),
    "method_bodies_in_types": strict_project("""\
interface Invalid { run(): void {} }
type Shape = { value() { return 1; } };
"""),
    "class_expression_key_inference": strict_project("""\
const Methods = class { static key = 1; [Methods.key]() {} };
const Fields = class { static key = 1; [Fields.key] = 0; };
const Named = class Example { static key = 1; [Example.key]() {} };
const Annotated: any = class { [Annotated.key]() {} };
const Deferred = class { method() { return Deferred; } };
const Direct = class { instance = Direct; };
"""),
    "method_and_field_key_timing": strict_project("""\
class Methods {
    [Later.key]() {}
    [Methods.own]() {}
    static own = "own";
}
class Fields {
    [Later.key] = 1;
    static read = Later.key;
    static deferred = () => Later.key;
    static { const value = Later.key; }
    instance = Later.key;
}
class Invalid { [Later]() {} }
class Later { static key = "key"; }
"""),
    "merged_class_calls": strict_project("""\
declare namespace Api {
    class Factory { constructor(...args: string[]); }
    function Factory(...args: string[]): Factory;
}
Api.Factory("item");
(new Api.Factory("item"))();
class Plain {}
const value = new Plain();
value();
class Callable {}
interface Callable { (): void; }
new Callable()();
"""),
    "receiver_type_query_this": strict_project("""\
function read(this: { value: number } | undefined) {
    let before: typeof this.value;
    if (this) { let inside: typeof this.value; }
    if (!this) return;
    let after: typeof this.value;
}
"""),
    "receiver_type_query_null": strict_project("""\
function read(this: { value: number } | null) {
    let before: typeof this.value;
    if (this != null) { let inside: typeof this.value; }
}
"""),
    "receiver_type_query_global": strict_project("""\
var present = 1;
const read = () => {
    let ok: typeof this.present;
    let bad: typeof this.absent;
};
"""),
    "receiver_type_query_module": strict_project("""\
export {};
const read = () => { let value: typeof this.missing; };
"""),
    "receiver_type_query_optional": strict_project("""\
interface Options { source?: { item?: { value?: string } } }
function read(p: Options) {
    if (p.source) {
        type Item = typeof p.source.item;
        type Value = typeof p.source.item.value;
        if (p.source.item) { type Guarded = typeof p.source.item.value; }
    }
}
"""),
    "receiver_type_query_required": strict_project("""\
interface Options { source?: { item: { value?: string } } }
function read(p: Options) {
    if (p.source) { type Value = typeof p.source.item.value; }
}
"""),
    "receiver_type_inferred_setter": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
class Box {
    get first() { return undefined; }
    set first(value) { value = 1; }
    set second(value) { value = "text"; }
    get second() { return null; }
}
""",
        },
    ),
    "receiver_type_widened_getter": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"noImplicitAny":true},"files":["main.ts"]}',
            "main.ts": """\
class Box {
    get first() { return undefined; }
    set first(value) { value = 1; }
    set second(value: number) {}
    get second() { return undefined; }
}
""",
        },
    ),
    "receiver_type_strict_setter": strict_project("""\
class Box {
    get value() { return undefined; }
    set value(item) { item = 1; }
}
"""),
    "primitive_call_union_seed": strict_project("""\
declare function choose<T>(first: T, second: string | T): T;
const bad = choose("abc", 1);
const good = choose(1, "abc");
const explicit = choose<string | number>("abc", 1);
"""),
    "primitive_call_reordered_union": strict_project("""\
declare function choose<T>(first: T, second: T | number): T;
const bad = choose(3, false);
const good = choose(false, 3);
"""),
    "primitive_call_intersection": strict_project("""\
declare function asText<T>(input: T & string): T;
const bad = asText(42);
const good = asText("ok");
"""),
    "primitive_call_intersection_number": strict_project("""\
declare function asNumber<T>(input: number & T): T;
const bad = asNumber("text");
const good = asNumber(1);
"""),
    "primitive_call_constructor_overloads": strict_project("""\
declare const source: { new(value: boolean): boolean; new(value: string): string };
function build(C: typeof source) {
    new C(false);
    new C("abc");
    new C(null);
    new C(undefined);
    new C(1);
}
"""),
    "primitive_call_constructor_namespace": strict_project("""\
declare const source: { new(value: boolean): boolean; new(value: number): number };
namespace Nested {
    declare const source: { new(value: string): string; new(value: boolean): boolean };
    function build(C: typeof source) {
        new C("abc");
        new C(null);
    }
}
"""),
    "primitive_call_constructor_fallback": strict_project("""\
declare const source: { new(value: boolean): boolean; new<T>(value: T): T };
function build(C: typeof source) { return new C(1); }
"""),
    "primitive_call_returned_query": strict_project("""\
function make(input: number | string) {
    if (typeof input === "number") {
        const accept = (item: typeof input) => true;
        return accept;
    }
    return;
}
make(1)?.(2);
make(1)?.("");
"""),
    "primitive_call_direct_query": strict_project("""\
function make(input: number | string) {
    if (typeof input === "string") return (item: typeof input) => true;
    throw new Error();
}
make("")("text");
make("")(1);
"""),
    "primitive_call_prior_query": strict_project("""\
function make(input: number | string) {
    const accept = (item: typeof input) => true;
    if (typeof input === "number") return accept;
    throw new Error();
}
make(1)("");
"""),
    "primitive_call_annotated_query": strict_project("""\
function make(input: number | string) {
    if (typeof input === "number") {
        const accept: { (item: typeof input): boolean } = () => true;
        return accept;
    }
    return;
}
make(1)?.("");
"""),
    "argument_context_tuple_constructor": strict_project("""\
declare class Pair { constructor(n: number, pair: [string, boolean]); }
new Pair(undefined, [undefined, ""]);
new Pair(1, [undefined, ""]);
new Pair(1, ["", true]);
"""),
    "argument_context_tuple_function": strict_project("""\
declare function accept(n: number, pair: [string, boolean]): void;
accept(undefined, [undefined, ""]);
accept(1, [undefined, ""]);
accept(1, ["", true]);
"""),
    "argument_context_tuple_binding": strict_project("""\
declare function accept(n: number, pair: [string, boolean]): void;
accept(false, [missing, ""]);
accept(false, ["".missing, ""]);
"""),
    "argument_context_tuple_callback": strict_project("""\
declare function accept(n: number, pair: [(n: number) => void, string]): void;
accept(false, [n => { n.bad(); }, 1]);
"""),
    "argument_context_constructed_base": strict_project("""\
class Base { private base = 1; }
class Child extends Base { private child = 1; }
var instance: any;
var instance = function read() {
    return new Base();
    return new Child();
    return read();
}();
"""),
    "argument_context_constructed_child": strict_project("""\
class Base { private base = 1; }
class Child extends Base { private child = 1; }
var instance: any;
var instance = function () { return new Child(); }();
var other: Base;
var other = function () { return new Child(); return new Base(); }();
"""),
    "argument_context_constructed_explicit": strict_project("""\
class Item { private id = 1; }
var instance: any;
var instance = function (): any { return new Item(); }();
var other: Item;
var other = function () { return new Item(); }();
"""),
    "member_identity_generic_base": strict_project("""\
interface Left<U> { value: { x: U } }
interface Right<V> { value: { y: V } }
interface Bad<T> extends Left<number>, Right<number> { value: { x: T; y: T } }
interface Good<T> extends Left<T>, Right<number> { value: { x: T; y: number } }
"""),
    "member_identity_generic_record": strict_project("""\
interface Base<U> { value: { item: U } }
interface Bad<T> extends Base<T> { value: T }
interface Good<T> extends Base<T> { value: { item: T } }
"""),
    "member_identity_constrained": strict_project("""\
interface Base<U> { value: { item: U } }
interface Child<T extends number> extends Base<number> { value: { item: T } }
interface RecordChild<T extends { item: number }> extends Base<number> { value: T }
"""),
    "member_identity_const_discriminant": strict_project("""\
interface First { kind: "a"; name: string }
interface Second { kind: "b"; count: number }
type State = First | Second;
function read(this: { state: State }) {
    const tag = (((this).state).kind);
    if (tag === "a") { ((this).state).name; this.state.count; }
    if ("b" === tag) { this.state.count; this.state.name; }
}
"""),
    "member_identity_destructured_tag": strict_project("""\
interface First { kind: "a"; name: string }
interface Second { kind: "b"; count: number }
type State = First | Second;
function read(this: { state: State }) {
    const { kind: label } = ((this).state);
    if ("a" === label) { this.state.name; }
    if (label === "b") { this.state.count; }
}
"""),
    "member_identity_indirect_tag": strict_project("""\
interface First { kind: "a"; name: string }
interface Second { kind: "b"; count: number }
type State = First | Second;
function read(this: { state: State }) {
    let tag = this.state.kind;
    const wide: string = this.state.kind;
    if (tag === "a") { this.state.name; }
    if (wide === "b") { this.state.count; }
}
"""),
    "member_identity_function_merge": strict_project("""\
function api(n: number) { return n; }
api.size = 10;
namespace api { export let version = 1; }
const total: number = api.size;
const bad: string = api.size;
api.version = false;
"""),
    "member_identity_assigned_method": strict_project("""\
function api(n: number) { return n; }
api.next = function (n: number) { return n + 1; };
namespace api { export const version = 1; }
api.next(1);
api.next("bad");
api.next();
"""),
    "member_identity_read_order": strict_project("""\
function api(n: number) { return n; }
const before = api.size;
api.size = 10;
namespace api { export const version = 1; }
const after = api.size;
"""),
    "member_identity_shadow": strict_project("""\
function api(n: number) { return n; }
namespace api { export const version = 1; }
function store(api: {}) { api.size = 1; }
api.size;
"""),
    "member_identity_namespace_only": strict_project("""\
namespace api { export const version = 1; }
api.size = 1;
api.size;
"""),
    "property_guard_constructor_order": strict_project("""\
class Item {
    value: number;
    next: number;
    constructor() {
        const before = this.value;
        this.value = this.next;
        this.next = 1;
        const after = this.next;
    }
}
"""),
    "property_guard_constructor_private": strict_project("""\
class Item {
    #value: number;
    other: number;
    constructor() {
        this.other = this.#value;
        this.#value = 1;
        const after = this.#value;
    }
}
"""),
    "property_guard_constructor_exceptions": strict_project("""\
class Item {
    optional?: number;
    maybe: number | undefined;
    ready = 1;
    asserted!: number;
    constructor() {
        const a = this.optional;
        const b = this.maybe;
        const c = this.ready;
        const d = this.asserted;
    }
}
"""),
    "property_guard_constructor_written": strict_project("""\
class Item {
    value: number;
    constructor(n: number) {
        this.value = n;
        const read = this.value;
    }
}
"""),
    "property_guard_generic_receiver": strict_project("""\
interface Red { hot: boolean }
interface Blue { cold: boolean }
interface Box<T> {
    item: T;
    isRed(): this is Box<Red>;
    isBlue(): this is Box<Blue>;
}
declare let box: Box<{}>;
if (box.isRed()) { box.item.hot = true; box.item.hot = false; }
else if (box.isBlue()) { box.item.cold = false; }
"""),
    "property_guard_generic_scope": strict_project("""\
interface Info { valid: boolean }
interface Holder<T> { value: T; hasInfo(): this is Holder<Info> }
declare let data: Holder<{}>;
if (data.hasInfo()) { data.value.valid = false; }
data.value.valid = true;
"""),
    "property_guard_qualified_interface": strict_project("""\
export declare class Job<T> implements Job.Task<T> {}
export declare namespace Job {
    export interface Task<U> { run(value: U): U }
}
"""),
    "property_guard_qualified_overloads": strict_project("""\
export declare class Job<T> implements Job.Task<T> {}
export declare namespace Job {
    export interface Task<V> {
        run(value: V): V;
        run<U>(value: U): V;
    }
}
"""),
    "property_guard_qualified_present": strict_project("""\
export declare class Job<T> implements Job.Task<T> { run(value: T): T }
export declare namespace Job {
    export interface Task<V> { run(value: V): V; stop?(): void }
}
"""),
    "member_check_union_distinct_protected": strict_project("""\
class Left { protected value = 0; }
class Right { protected value = 1; }
type Union = (Right | Left)["value"];
type Intersection = (Left & Right)["value"];
type Shared = (Left | (Left & Right))["value"];
"""),
    "member_check_union_shared_protected": strict_project("""\
class Root { protected id = 0; }
class A extends Root {}
class B extends Root {}
type Read = (A | B)["id"];
"""),
    "member_check_union_public": strict_project("""\
class A { id = "a"; }
class B { id = 0; }
type Read = (A | B)["id"];
"""),
    "member_check_union_distinct_private": strict_project("""\
class A { private id = 1; }
class B { private id = 0; }
type Read = (A | B)["id"];
"""),
    "member_check_void_required_prefix": strict_project("""\
function send(id: number, tag: string, data: void) {}
send(1, "tag");
send(1, "tag", undefined);
send(1);
"""),
    "member_check_void_union": strict_project("""\
function send(id: number | void, value: void, data: boolean | void) {}
send();
send(1);
send(1, undefined);
send(1, undefined, true);
"""),
    "member_check_void_nontrailing": strict_project("""\
function send(id: number, value: void, data: string) {}
send(1);
send(1, undefined);
send(1, undefined, "ok");
"""),
    "member_check_void_executor": strict_project("""\
class Task<T> {
    constructor(start: (done: (result: T) => void) => void) {}
}
new Task<void>(done => done());
new Task<number | void>(done => done());
new Task<any>(done => done());
new Task<unknown>(done => done());
new Task<never>(done => done());
new Task<undefined>(done => done());
"""),
    "primitive_union_index_enums": strict_project("""\
enum Status { Ready }
enum Result { Success }
interface Values {
    [key: string]: Status;
    status: Status;
    number: number;
    result: Result;
}
"""),
    "primitive_union_index_interface": strict_project("""\
interface Entry { value: string }
interface Values {
    [key: string]: Entry;
    text: string;
    other: string | number;
    entry: Entry;
}
"""),
    "primitive_union_index_class": strict_project("""\
class Cell<T> { value!: T }
interface Values {
    [key: string]: Cell<number>;
    text: string | number;
    ready: Cell<number>;
}
"""),
    "primitive_union_index_generic_signature": strict_project("""\
interface Values {
    [key: string]: <T>(x: T) => T;
    name: string;
    transform: <U>(x: U) => U;
}
"""),
    "primitive_union_index_type_parameter": strict_project("""\
interface Values<T, U extends T> {
    [key: string]: T;
    value: T;
    sub: U;
    text: string;
}
"""),
    "primitive_union_index_queries": strict_project("""\
class Item {}
function create() {}
namespace create { export const id = 1; }
interface Classes { [key: string]: typeof Item; name: string; }
interface Functions { [key: string]: typeof create; name: string; }
"""),
    "primitive_union_index_present": strict_project("""\
interface Sized { length: number }
interface Values {
    [key: string]: Sized;
    text: string;
}
"""),
    "primitive_union_guard_negations": strict_project("""\
let input: string | number | boolean;
if (!(typeof input !== "string") || !(typeof input !== "number")) {
    let value: string | number = input;
}
"""),
    "primitive_union_guard_negated_conjunction": strict_project("""\
let input: string | number | boolean;
if (!(typeof input === "number") && !(typeof input === "string")) {
    let flag: boolean = input;
} else {
    let value: string | number = input;
}
"""),
    "primitive_union_guard_truthiness": strict_project("""\
let input: string | boolean;
if ((typeof input === "boolean" && !input) || typeof input === "string") {
    let label: string = typeof input === "string" ? input : "none";
}
"""),
    "primitive_union_guard_peer": strict_project("""\
let input: string | number | boolean;
declare let peer: number | boolean;
if (!(typeof input === "string") && peer !== input) {
    let value: number | boolean = input;
} else {
    let value: string | number | boolean = input;
}
"""),
    "array_argument_spread_fixed": strict_project("""\
declare function send(pair: [string, number]): void;
const tail = [1, 2];
send(["a", 1, ...tail]);
"""),
    "array_argument_spread_mixed": strict_project("""\
declare function send(triple: [string, number, boolean]): void;
const tail = ["a", 1, true];
send(["b", 2, true, ...tail]);
"""),
    "array_argument_spread_rest": strict_project("""\
declare function send(list: [string, number, ...number[]]): void;
const rest = [1, 2];
send(["a", 1, ...rest]);
"""),
    "array_argument_spread_short": strict_project("""\
declare function send(pair: [string, number]): void;
const tail = [1, 2];
send(["a", ...tail]);
"""),
    "array_argument_spread_element": strict_project("""\
declare function send(pair: [number[]]): void;
const tail = [2];
send([1, ...tail]);
"""),
    "array_argument_binding_widened": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
function unpack({ pair: [a, b] }) {}
const value = { pair: [1, null] };
unpack(value);
""",
        },
    ),
    "array_argument_binding_record": strict_project("""\
function unpack({ pair: [a, b], data: { ready, size } }) {}
const value = { pair: ["a", 1], data: { ready: true, size: 2 } };
unpack(value);
"""),
    "array_argument_binding_context": strict_project("""\
function unpack({ pair: [a, b], data: { ready, size } }) {}
unpack({ pair: ["a", 1], data: { ready: true, size: 2 } });
"""),
    "array_argument_enum_callback": strict_project("""\
enum Phase { Before, After }
type Row = { phase: Phase };
declare function read<T>(callback: () => T[]): T[];
declare let before: boolean;
let rows: Row[] = read(() => before ? [{ phase: Phase.Before }] : [{ phase: Phase.After }]);
"""),
    "array_argument_enum_same": strict_project("""\
enum Phase { Before, After }
type Row = { phase: Phase };
declare function read<T>(callback: () => T[]): T[];
declare let before: boolean;
let rows: Row[] = read(() => before ? [{ phase: Phase.After }] : [{ phase: Phase.After }]);
"""),
    "array_argument_enum_explicit": strict_project("""\
enum Phase { Before, After }
type Row = { phase: Phase };
declare function read<T>(callback: () => T[]): T[];
declare let before: boolean;
let rows: Row[] = read<Row>(() => before ? [{ phase: Phase.Before }] : [{ phase: Phase.After }]);
"""),
    "array_argument_enum_shadow": strict_project("""\
enum Phase { Before, After }
type Row = { phase: Phase };
declare function read<T>(callback: () => T[]): T[];
declare let before: boolean;
namespace Data {
    export function read(callback: () => Row[]): Row[] { return callback(); }
    export const rows: Row[] = read(() => before ? [{ phase: Phase.Before }] : [{ phase: Phase.After }]);
}
"""),
    "expression_check_set_empty": strict_project("""\
const values = new Set([1, 2]);
values.union([]);
values.isDisjointFrom([]);
values.intersection([1, 2]);
"""),
    "expression_check_set_structural": strict_project("""\
declare const source: ReadonlySet<string>;
source.intersection(new Map<number, string>());
source.isSubsetOf(new Set<number>());
source.difference([]);
"""),
    "expression_check_set_shadowing": strict_project("""\
const values = new Set([1]);
function test(values: { union(other: number[]): void }) {
    values.union([]);
}
const custom = { isDisjointFrom(other: number[]) { return !other.length; } };
custom.isDisjointFrom([]);
"""),
    "expression_check_set_fragment": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": (
                '{"compilerOptions":{"strict":false,"target":"es2015",'
                '"lib":["es2015","es2025.collection"]},"files":["main.ts"]}'
            ),
            "main.ts": "let values = new Set([1]); values.symmetricDifference([]);",
        },
    ),
    "expression_check_async_initializer": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
function test() {
    const task = (async () => {
        task;
        await 1;
        task;
        later;
    })();
    const later = true;
}
""",
        },
    ),
    "expression_check_async_assignment": strict_project("""\
function test() {
    const task: Promise<void> = (async () => {
        task;
        await 1;
        task;
    })();
}
"""),
    "expression_check_generator_initializer": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
const it = (function* () { it; yield 0; })();
const sync = (() => sync)();
""",
        },
    ),
    "expression_check_tuple_switch": strict_project("""\
type First = ["first", string];
type Second = ["second", number];
function unwrap(entry: First | Second): number {
    switch (entry[0]) {
        case "first": { const s: string = entry[1]; return s.length; }
        case "second": { const n: number = entry[1]; return n; }
    }
}
"""),
    "expression_check_tuple_duplicate": strict_project("""\
type Entry = ["a", string] | ["a", number];
function read(entry: Entry) {
    if (entry[0] === "a") { const value: number = entry[1]; }
}
"""),
    "expression_check_nested_switch": strict_project("""\
type Item = { kind: "a"; x: number } | { kind: "b"; y: number };
interface Input { "0": { item: Item } }
function read(data: Input): number {
    switch (data[0]["item"].kind) {
        case "a": return data["0"].item.x;
        case "b": return data[0].item.y;
    }
}
"""),
    "type_relation_tuple_bounds": strict_project("""\
type Row = [string] | [number, boolean];
type Key = Row[2];
function read(row: Row, i: number) {
    return [row[1], row[2], row[i]];
}
"""),
    "type_relation_tuple_binding": strict_project("""\
type Row = [string] | [number, boolean];
function unpack(row: Row) {
    let [a, b, c] = row;
    [a, b, c] = row;
    return [a, b, c];
}
"""),
    "type_relation_tuple_optional": strict_project("""\
type Row = [boolean] | [number, boolean?];
type Tail = Row[1];
type Extra = Row[2];
"""),
    "type_relation_tuple_rest": strict_project("""\
type Row = [boolean] | [number, ...string[]];
type Tail = Row[3];
function read(row: Row) {
    let [, b, c] = row;
    return [b, c, row[4]];
}
"""),
    "type_relation_common_bound": strict_project("""\
function read<T extends number | string | undefined, U extends boolean | string | undefined>(x: T & U) {
    const narrow: string = x;
    const accepted: string | undefined = x;
    const rejected: number | undefined = x;
}
"""),
    "type_relation_narrow_bound": strict_project("""\
function read<T extends string | number | undefined, U extends string | null | undefined>(x: T & U) {
    if (x !== undefined) { const s: string | number = x; }
    const value: string | number = x;
}
"""),
    "type_relation_bound_overlap": strict_project("""\
function read<T extends number | string, U extends boolean | string>(x: T & U) {
    const accepted: string = x;
    const rejected: number | undefined = x;
}
"""),
    "type_relation_disjoint_bounds": strict_project("""\
function read<T extends number | string, U extends boolean | undefined>(x: T & U) {
    const value: number | undefined = x;
}
"""),
    "type_relation_union_target": strict_project("""\
function read<T extends string | number | boolean, U extends number | string>(x: T & U) {
    const value: number | undefined = x;
}
"""),
    "type_relation_loose_target": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
function read<T extends number | string | undefined, U extends string | null | undefined>(x: T & U) {
    const value: null | undefined = x;
}
""",
        },
    ),
    "local_flow_capture": strict_project("""\
function outer<T>() {
    let list: number[] | null;
    let value: T;
    let optional: string | undefined;
    let ready!: string;
    var file: string;
    function read() { return [list, value, optional, ready, file]; }
    return read;
}
"""),
    "local_flow_sibling_write": strict_project("""\
function outer() {
    let value: number;
    function read() { return value; }
    function write() { value = 2; }
    return {read, write};
}
"""),
    "local_flow_shadow_write": strict_project("""\
function outer() {
    let value: number;
    function read() { return value; }
    function write(value: number) { value = 2; }
    return {read, write};
}
"""),
    "local_flow_update": strict_project("""\
function outer() {
    enum Flag { On = 1 }
    let flags: Flag;
    let count: number;
    function update() {
        flags |= Flag.On;
        count++;
        return [flags, count];
    }
    return update;
}
"""),
    "local_flow_capture_destructured": strict_project("""\
function outer() {
    let value: number;
    const read = () => value;
    [value] = [2];
    return read;
}
"""),
    "local_flow_capture_method": strict_project("""\
function outer() {
    let value: number;
    return { read() { return value.toString(); } };
}
"""),
    "local_flow_push_assigned": strict_project("""\
function write() {
    let values;
    values = [1, "s"];
    values.push(true);
    values.push("ok");
}
"""),
    "local_flow_push_snapshot": strict_project("""\
function write() {
    let values = [];
    values.push(1);
    const numbers = values;
    values.push("ok");
    numbers.push("bad");
    numbers.push(2);
}
"""),
    "local_flow_push_disjoint": strict_project("""\
function write(flag: boolean) {
    let values;
    if (flag) { values = []; values.push(1); }
    else { values = [true]; }
    values.push(99);
}
"""),
    "local_flow_push_overlap": strict_project("""\
function write(flag: boolean) {
    let values;
    if (flag) { values = []; values.push(1); }
    else { values = [1, "s"]; }
    values.push("ok");
}
"""),
    "local_flow_push_evolving": strict_project("""\
function write(flag: boolean) {
    let values;
    if (flag) { values = []; values.push(1); }
    else { values = []; values.push(true); }
    values.push("ok");
}
"""),
    "local_flow_push_reassigned": strict_project("""\
function write() {
    let values;
    values = [1];
    values = ["s"];
    values.push(2);
}
"""),
    "local_flow_compare_inherited": strict_project("""\
interface Point { x: number }
interface Line extends Point { y: number }
interface Label { name: string }
declare let a: Point & Label, b: Line;
if (a === b || b === a) {}
else if (a !== b || b !== a) {}
else if (a == b) {}
"""),
    "local_flow_compare_optional": strict_project("""\
interface Point { x: number }
interface Line extends Point { y?: number }
interface Label { name: string }
declare let a: Point & Label, b: Line;
a === b;
"""),
    "local_flow_compare_shared": strict_project("""\
interface Point { x: number }
interface Label { name: string }
interface Line extends Point, Label { y: number }
declare let a: Point & Label, b: Line;
b === a;
"""),
    "local_flow_compare_shadow": strict_project("""\
interface Point { x: number }
interface Line extends Point { y: number }
interface Label { name: string }
function check(a: Point & Label) {
    type Line = Point & Label;
    const b: Line = a;
    return b === a;
}
"""),
    "local_flow_compare_branch": strict_project("""\
interface Point { x: number }
interface Line extends Point { y: number }
interface Label { name: string }
function compare(a: Point & Label, b: Line) {
    if (a === b) { return b === a; }
    return false;
}
"""),
    "callback_context_initializer": strict_project("""\
function bind<T>() {
    return function decorate(context: ClassMethodDecoratorContext<T, (this: T) => void>) {
        context.addInitializer(function () {
            (this as any)[context.name] = (this as any)[context.name].bind(this);
        });
    };
}
"""),
    "callback_context_field": strict_project("""\
function bind<T>(context: ClassFieldDecoratorContext<T>) {
    context.addInitializer(function () { return this; });
}
"""),
    "callback_context_initializer_shape": strict_project("""\
function bind(context: ClassMethodDecoratorContext<{ id: number }>) {
    context.addInitializer(function () {
        this.missing;
        this.id.toUpperCase();
    });
}
"""),
    "callback_context_initializer_arrow": strict_project("""\
function bind<T>(context: ClassMethodDecoratorContext<T>) {
    context.addInitializer(() => this);
}
"""),
    "callback_context_initializer_scope": strict_project("""\
function bind<T>(context: ClassMethodDecoratorContext<T>) {
    context.addInitializer(function () { return function () { return this; }; });
}
"""),
    "callback_context_shadow": strict_project("""\
export {};
interface ClassMethodDecoratorContext<T> { addInitializer(cb: () => void): void; }
function bind<T>(context: ClassMethodDecoratorContext<T>) {
    context.addInitializer(function () { return this; });
}
"""),
    "callback_context_guard_unknown": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
declare const x: unknown;
isItem(x) && x.type === "a" && x.id;
"""),
    "callback_context_guard_record": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
declare const x: Record<string, any> | undefined;
isItem(x) && x.type === "a" && x.id;
"""),
    "callback_context_guard_outside": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
function read(x: unknown) {
    if (isItem(x)) { x.type; }
    x.type;
}
"""),
    "callback_context_guard_false": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
function read(x: unknown) {
    if (!isItem(x)) { x.type; }
}
"""),
    "callback_context_guard_absent": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
function read(x: unknown) {
    if (isItem(x)) { x.id; x.missing; }
}
"""),
    "callback_context_guard_discriminant": strict_project("""\
type Item = { type: "a"; id: number } | { type: "b"; name: string };
declare function isItem(x: unknown): x is Item;
function read(x: unknown) {
    if (isItem(x) && x.type === "a") { x.id; x.name; }
}
"""),
    "callback_context_overloaded_predicate": strict_project("""\
type Filter<T, U extends T, C> = (this: C, value: T) => value is U;
type Mapper<T, C> = (this: C, value: T) => boolean;
declare class Items<T> {
    filter<C, U extends T>(cb: Filter<T, U, C>, ctx: C): Items<U>;
    filter<C>(cb: Mapper<T, C>, ctx: C): Items<T>;
}
const xs = new Items<string | null>();
xs.filter(function (value): value is string { this.active; return !!value; }, { active: true });
"""),
    "callback_context_predicate_inputs": strict_project("""\
type Filter<T, U extends T, C> = (this: C, value: T) => value is U;
type Mapper<T, C> = (this: C, value: T) => boolean;
declare class Items<T> {
    filter<C, U extends T>(cb: Filter<T, U, C>, ctx: C): Items<U>;
    filter<C>(cb: Mapper<T, C>, ctx: C): Items<T>;
}
const xs = new Items<string | null>();
xs.filter(function (value): value is string {
    this.missing;
    value.length;
    return !!value;
}, { active: true });
"""),
    "callback_context_predicate_order": strict_project("""\
type Filter<T, U extends T, C> = (this: C, value: T) => value is U;
type Mapper<T, C> = (this: C, value: T) => boolean;
declare class Items<T> {
    filter<C>(cb: Mapper<T, C>, ctx: C): Items<T>;
    filter<C, U extends T>(cb: Filter<T, U, C>, ctx: C): Items<U>;
}
const xs = new Items<string | null>();
xs.filter(function (value): value is string { return !!value; }, { active: true });
"""),
    "object_flow_null_tag": strict_project("""\
function assign(x: { kind: null; id: number } | { kind: string; label: string }) {
    x = { kind: null, id: 1, label: "extra" };
}
"""),
    "object_flow_undefined_tag": strict_project("""\
function assign(x: { kind: undefined; id: number } | { kind: string; label: string }) {
    x = { kind: undefined, id: 1, label: "extra" };
}
"""),
    "object_flow_distinct_tag": strict_project("""\
function assign(x: { kind: 0; id: number } | { kind: string; label: string }) {
    x = { kind: 0, id: 1, label: "extra" };
    x = { kind: "ok", label: "valid" };
}
"""),
    "object_flow_generic_tag": strict_project("""\
function read<T>(x: { kind: 0; id: number } | { kind: T; label: string }) {
    if (x.kind === 0) { x.id; }
}
"""),
    "object_flow_generic_common": strict_project("""\
function read<T>(x: { kind: "one"; id: number } | { kind: T; id: string }) {
    if (x.kind === "one") { x.id; }
}
"""),
    "object_flow_boolean_default": strict_project("""\
function read(x: { kind: true; a: string } | { kind: false; b: string } | { kind: string; c: string }) {
    switch (x.kind) {
        case false: return x.b;
        case true: return x.a;
        default: return x.c;
    }
}
"""),
    "object_flow_default_absent": strict_project("""\
function read(x: { kind: true; a: string } | { kind: false; b: string } | { kind: string; c: string }) {
    switch (x.kind) {
        case true: break;
        case false: break;
        default: x.b;
    }
}
"""),
    "object_flow_immediate_local": strict_project("""\
function use() {
    let value: number;
    (function () { value = 1; })();
    return value;
}
"""),
    "object_flow_immediate_module": strict_project("""\
let result: number | undefined;
(function () { result = 1; })();
result++;
"""),
    "object_flow_immediate_deferred": strict_project("""\
function use() {
    let value: number;
    (async function () { value = await 1; })();
    return value;
}
"""),
    "object_flow_immediate_generator": strict_project("""\
function use() {
    let value: number;
    (function* () { yield 1; value = 2; })();
    return value;
}
"""),
    "object_flow_immediate_branch": strict_project("""\
function use(flag: boolean) {
    let value: number;
    (function () { if (flag) value = 1; })();
    return value;
}
"""),
    "object_flow_immediate_shadow": strict_project("""\
function use() {
    let value: number;
    (function () { let value = 1; })();
    return value;
}
"""),
    "object_flow_conversion_input": strict_project("""\
interface Options { id: string; }
declare function use(x: Options): void;
use({ id: "", toString: (value: string) => value });
"""),
    "object_flow_conversion_declared": strict_project("""\
interface Options { id: string; toString: (x: string) => string; }
declare function use(x: Options): void;
use({ id: "", toString: (value: string) => value });
"""),
    "object_flow_conversion_excess": strict_project("""\
interface Options { id: string; }
declare function use(x: Options): void;
use({ id: "", toString: () => "", other: 1 });
"""),
    "object_flow_conversion_multiple": strict_project("""\
interface Options { id: string; }
declare function use(x: Options): void;
use({ id: "", toString: (n: number) => n, toLocaleString: (s: string) => s });
"""),
    "object_flow_conversion_result": strict_project("""\
interface Options { id: string; }
declare function use(x: Options): void;
use({ id: "", toString: () => 42 });
"""),
    "shape_read_mutable_nested": strict_project("""\
var obj = { 10: "ten", z: { n: "", m: 1, o: () => false }, "literal property": 1, x: 1 };
obj.x = 2;
var bad = obj.missing;
"""),
    "shape_read_existing_nested": strict_project("""\
let obj = { 10: "ten", z: { o: () => false }, "literal property": 1, x: 1 };
obj.hasOwnProperty("x");
obj.z.o();
obj.x = 3;
"""),
    "shape_read_annotated": strict_project("""\
let obj: { x: number; extra?: string } = { x: 1 };
obj.extra;
"""),
    "shape_read_mutable_primitive": strict_project("""\
let obj = { x: 1, title: "" };
obj.missing;
"""),
    "shape_read_mutable_guard": strict_project("""\
let obj = { x: 1 };
if ("extra" in obj) obj.extra;
if ("extra" in obj) obj.missing;
"""),
    "shape_read_mutable_function_result": strict_project("""\
var obj = { identity: (a: string) => a };
obj.missing;
"""),
    "shape_read_mutable_escaped": strict_project("""\
let obj = { x: 1 };
obj.\\u0078;
"""),
    "shape_read_index_supertype": strict_project("""\
class Base { a!: number; }
class Sub extends Base { b!: number; }
declare var both: { [s: string]: Base; [n: number]: Sub };
declare var k: string | number;
var result = both[k];
var result: Base;
"""),
    "shape_read_index_subtype": strict_project("""\
class Base { a!: number; }
class Sub extends Base { b!: number; }
declare var both: { [s: string]: Base; [n: number]: Sub };
declare var k: string | number;
var result = both[k];
var result: Sub;
"""),
    "shape_read_index_union": strict_project("""\
class Base { a!: number; }
class Sub extends Base { b!: number; }
declare var both: { [s: string]: Base; [n: number]: Sub };
declare var k: string | number;
var result = both[k];
var result: Sub | Base;
"""),
    "shape_read_single_index": strict_project("""\
class Base { a!: number; }
class Sub extends Base { b!: number; }
declare var both: { [s: string]: Base; [n: number]: Sub };
declare var k: number;
var result = both[k];
var result: Sub;
"""),
    "shape_read_mutable_callable": strict_project("""\
var printValue = function(n: number) { return n.toString(); };
printValue.tag = 2;
printValue.tag;
"""),
    "shape_read_mutable_arrow": strict_project("""\
let printValue = (n: number) => n.toString();
printValue.tag;
"""),
    "shape_read_const_expando": strict_project("""\
const printValue = (n: number) => n.toString();
printValue.tag = 2;
printValue.tag;
"""),
    "shape_read_class_expression": strict_project("""\
var Item = class { x = 1; };
Item.tag = 2;
Item.tag;
"""),
    "shape_read_class_statics": strict_project("""\
const Item = class { static id = 1; static read() {} x = 1; };
Item.id;
Item.read();
new Item().x;
"""),
    "shape_read_factory_missing": strict_project("""\
interface Box<T> { visit(f: (a: T, b: T) => string): void; }
declare function wrap<T>(items?: T[]): Box<T>;
var box = wrap([{ n: 2, s: "hey" }, { n: 3, s: "oh" }]);
box.visit((x, y) => x.bad);
box.visit((x, y) => y.bad);
"""),
    "shape_read_factory_widened": strict_project("""\
interface Box<T> { visit(f: (a: T, b: T) => string): void; }
declare function wrap<T>(items?: T[]): Box<T>;
var box = wrap([{ n: 2, s: "hey" }, { n: 3, s: "oh" }]);
box.visit((x, y) => x.n.charAt(1));
box.visit((x, y) => y.s.toExponential());
"""),
    "shape_read_factory_known": strict_project("""\
interface Box<T> { visit(f: (a: T, b: T) => string): void; }
declare function wrap<T>(items?: T[]): Box<T>;
var box = wrap([{ n: 2, s: "hey" }, { s: "oh", n: 3 }]);
box.visit((x, y) => x.n.toFixed() + y.s.charAt(1));
"""),
    "shape_read_factory_optional": strict_project("""\
interface Box<T> { visit(f: (a: T, b: T) => string): void; }
declare function wrap<T>(items?: T[]): Box<T>;
var box = wrap([{ n: 2 }, { n: 3, extra: "ok" }]);
box.visit((x, y) => x.extra || y.n.toString());
"""),
    "shape_read_factory_common": strict_project("""\
interface Box<T> { visit(f: (a: T, b: T) => string): void; }
declare function wrap<T>(items?: T[]): Box<T>;
var box = wrap([{ n: 2 }, { n: 3, extra: "ok" }]);
box.visit((x, y) => y.n.charAt(0));
"""),
    "context_call_overload_match": strict_project("""\
interface Item { name: string; flag?: boolean; }
declare function read(item: Item): string;
declare function read(item: any): number;
var result = read({ name: "ok" });
var result: number;
"""),
    "context_call_overload_excess": strict_project("""\
interface Item { name: string; flag?: boolean; }
declare function read(item: Item): string;
declare function read(item: any): number;
var result = read({ name: "ok", extra: 1 });
var result: number;
"""),
    "context_call_overload_missing": strict_project("""\
interface Item { name: string; flag?: boolean; }
declare function read(item: Item): string;
declare function read(item: any): number;
var result = read({});
var result: number;
"""),
    "context_call_overload_unrelated": strict_project("""\
interface Item { name: string; flag?: boolean; }
declare function read(item: Item): string;
declare function read(item: any): number;
var result = read({ count: 1 });
var result: number;
"""),
    "context_call_overload_bad_value": strict_project("""\
interface Item { name: string; flag?: boolean; }
declare function read(item: Item): string;
declare function read(item: any): number;
var result = read({ name: false });
var result: number;
"""),
    "context_call_empty": strict_project("""\
declare function read<T>(item: { value?: T }): T;
var result = read({});
var result: {};
"""),
    "context_call_present": strict_project("""\
declare function read<T>(item: { value?: T }): T;
var result = read({ value: 1 });
var result: {};
"""),
    "context_call_string": strict_project("""\
declare function read<T>(item: { value?: T }): T;
var result = read({ value: "hi" });
var result: {};
"""),
    "context_call_rest": strict_project("""\
function outer<T extends any[]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, y, ...tail) => {});
}
"""),
    "context_call_fixed": strict_project("""\
function outer<T extends any[]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, y) => {});
}
"""),
    "context_call_several": strict_project("""\
function outer<T extends number[]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, y, z, ...tail) => {});
}
"""),
    "context_call_unknown": strict_project("""\
function outer<T extends unknown[]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, y, ...tail) => {});
}
"""),
    "context_call_head": strict_project("""\
function outer<T extends any[]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, ...tail) => {});
}
"""),
    "context_call_tuple": strict_project("""\
function outer<T extends [number, ...any[]]>() {
    function use(cb: (head: number, ...args: T) => void) {}
    use((x, y, ...tail) => {});
}
"""),
    "context_call_method": declaration_check_project("""\
function make() { return { self() { return this; } }; }
"""),
    "context_call_explicit": declaration_check_project("""\
function make() { return { self(): object { return this; } }; }
"""),
    "context_call_getter": declaration_check_project("""\
function make() { return { get self() { return this; } }; }
"""),
    "context_call_private": declaration_check_project("""\
export {}; function make() { return { self() { return this; } }; }
"""),
    "context_call_property": declaration_check_project("""\
function make() { return { n: 1, getValue() { return this.n; } }; }
"""),
    **{
        f"array_seed_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("array0", 'function f(){\n const a=new Array(false,undefined,null,"x");\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("array1", 'function f(){\n const a=new Array(true,"x");\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("array2", "function f(){\n const a=new Array(true,null,0);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf('x');\n}\n"),
            ("array3", "function f(){\n const a=new Array(true,null,undefined);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf('x');\n}\n"),
            ("array4", "function f(){\n const a=new Array(true,false);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf('x');\n}\n"),
            ("array5", 'function f(){\n const a=new Array(0,1,"x");\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("array6", 'function f(){\n const a=new Array("x","y",false);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("array7", "function f(){\n const a=new Array(true,1,undefined,null);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf('x');\n}\n"),
            ("array8", 'function f(){\n const a=new Array(null,"x",false);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("array9", "function f(){\n const a=new Array(undefined,null,3,4);\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf('x');\n}\n"),
            ("array10", 'function f(){\n const a=new Array(true,false,1,2,"x");\n a.indexOf(1);\n a.indexOf(false);\n a.indexOf(\'x\');\n}\n'),
            ("method0", "const a=new Array(true,undefined,null,'x');a.indexOf(-1);\n"),
            ("method1", "const a=new Array(true,undefined,null,'x');a.lastIndexOf(1);\n"),
            ("method2", "const a=new Array(true,undefined,null,'x');a.indexOf(1+2);\n"),
            ("method3", "const a=new Array(true,undefined,null,'x');a.indexOf(3,1);\n"),
            ("method4", "const a=new Array(true,undefined,null,'x');a.indexOf(undefined);\n"),
            ("method5", "const a=new Array(true,undefined,null,'x');a.indexOf(null);\n"),
            ("method6", "const a=new Array(true,undefined,null,'x');a.indexOf(true);\n"),
            ("method7", 'const a=new Array(true,undefined,null,\'x\');a.indexOf(null, "x");\n'),
            ("reduce0", 'const [x]=[1,2,3].reduce((a,b)=>a.concat(b),[]);\n'),
            ("reduce1", 'const [x]=[1,2,3].reduce((a:number[],b)=>a.concat(b),[]);\n'),
            ("reduce2", 'const [x]=[1,2,3].reduce((a,b)=>a.concat(b),[0]);\n'),
            ("reduce3", 'const [x]=[1,2,3].reduce((a,b)=>a.concat(b),[] as number[]);\n'),
            ("reduce5", 'const [x]=[1,2,3].reduce((a,b)=>a.concat(2),[]);\n'),
            ("reduce6", 'const [x]=[1,2,3].reduce((a,b)=>a.concat(b),[] as any[]);\n'),
            ("seed0", 'const x=[1,2,3].reduce((a,b)=>a.concat(b),[]);\n'),
            ("seed1", 'const x=[1,2,3].reduce((a,b)=>a.concat(b),[1]);\n'),
            ("seed2", 'const x=[1,2,3].reduce((a,b)=>a,[]);\n'),
            ("seed3", 'const x=[1,2,3].reduce((a,b)=>a.concat(b),[] as number[]);\n'),
            ("other0", 'const [x]=[""].reduce((a,b)=>a.concat(b),[]);\n'),
            ("other1", 'const [x]=[true,false].reduce((a,b)=>a.concat(b),[]);\n'),
            ("other2", 'const [x]=[1].reduceRight((a,b)=>a.concat(b),[]);\n'),
            ("other3", 'const [x]=[1].reduce<number[]>((a,b)=>a.concat(b),[]);\n'),
        )
    },
    **{
        f"array_seed_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es2015"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("arrguard0", 'declare let v:any;const a=new Array(true,v);a.indexOf(1);\n'),
            ("arrguard1", 'declare let v:unknown;const a=new Array(true,v);a.indexOf(1);\n'),
            ("arrguard2", 'declare let v:any;const a=new Array(true,1,v);a.indexOf(1);\n'),
            ("arrguard3", 'const a:(boolean|number)[]=new Array(true,false);a.indexOf(1);\n'),
            ("arrguard4", 'const a=new Array<number|boolean>(true,1);a.indexOf(1);\n'),
            ("arrguard5", 'function f(Array:any){const a=new Array(true,1);a.indexOf(1);}\n'),
            ("arrguard6", 'function f(undefined:any){const a=new Array(true,undefined);a.indexOf(1);}\n'),
            ("arrguard7", 'const a=new Array(true,false);a.indexOf(true,undefined);\n'),
            ("arrguard8", 'const a=new Array(true,false);a.indexOf(false,"x");\n'),
            ("arrguard9", 'var a=new Array(1,2);a.indexOf(false);\n'),
            ("arrguard10", 'const a=new Array(1);a.indexOf(false);\n'),
            ("arrguard11", 'const a=new Array(true,false);a.indexOf(false,1);\n'),
            ("arrguard12", 'const a=new Array(true,null);a.indexOf(0);\n'),
            ("arrguard13", 'const a=new Array("a","b");a.indexOf(1);\n'),
            ("arrguard14", 'const a=new Array(1,2);a.indexOf("a");\n'),
            ("concatguard0", 'const [x]=[1,2].reduce((a,b)=>a.concat(b),[]);\n'),
            ("concatguard1", 'const [x]=[1,2].reduce((a:number[],b)=>a.concat(b),[]);\n'),
            ("concatguard2", 'const [x]=[1,2].reduce<number[]>((a,b)=>a.concat(b),[]);\n'),
            ("concatguard3", 'const [x]=[1,2].reduce((a,b)=>a.concat(b),[] as number[]);\n'),
            ("concatguard4", 'const [x]=[1,2].reduceRight((a,b)=>a.concat(b),[]);\n'),
            ("concatguard5", 'const [x]=[1,2].reduce((a,b)=>a.concat(b),[1,2]);\n'),
            ("concatguard6", 'const [x]=["x","y"].reduce((a,b)=>a.concat(b),[]);\n'),
            ("concatguard7", 'const [x]=[true,false].reduce((a,b)=>a.concat(b),[]);\n'),
            ("concatguard8", 'const x=[1,2].reduce((a,b)=>a.concat(b),[]);\n'),
            ("concatguard9", 'const [x]=[1,2].reduce((a,b)=>a.concat(3),[]);\n'),
            ("concatguard11", 'const x:number[]=[1,2].reduce((a,b)=>a.concat(b),[]);\n'),
        )
    },
    **{
        f"literal_field_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("spread0", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...a,...b};\n}\n'),
            ("spread1", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...b,...a};\n}\n'),
            ("spread2", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...b,...c};\n}\n'),
            ("spread3", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...a,...c};\n}\n'),
            ("spread4", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...e,...d};\n}\n'),
            ("spread6", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...d,...e,...a};\n}\n'),
            ("spread7", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...b,...c,...a};\n}\n'),
            ("spread8", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...a,...b,...c};\n}\n'),
            ("spread9", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...a};\n}\n'),
            ("spread10", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...b};\n}\n'),
            ("spread12", 'function f(a:{k:string}, b:{k:number|undefined}, c:{k?:boolean}, d:{k?:number},e:{k:string|undefined}){\n let x:{k:string|number|boolean}={...e,...d,...c};\n}\n'),
            ("named0", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){x={...x,...y};}\n'),
            ("named1", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){x={...y,...x};}\n'),
            ("named2", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){x={...x,...z};}\n'),
            ("named3", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){const v:A={...x,...y};}\n'),
            ("named4", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){x={...y};}\n'),
            ("named6", 'interface A{a:string;b:number}\ninterface B{a:string|undefined;b:number|undefined}\nfunction f(x:A,y:B,z:Partial<A>){x={...x,...y,...x};}\n'),
            ("branches0", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string}|{k:number}={k:k};\n'),
            ("branches1", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:number}|{k:string}={k:k};\n'),
            ("branches2", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:number|string}|{k:number}={k:k};\n'),
            ("branches3", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:number}|{k:string}={k:b};\n'),
            ("branches4", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string;x:string}|{k:number}={k:k};\n'),
            ("branches5", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string;x:string}|{k:number}={k:k,x:a};\n'),
            ("branches6", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string;x:string}|{k:number;y:number}={k:k,x:a};\n'),
            ("branches7", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string;x:string}|{k:number;y:number}={k:k,y:b,x:a};\n'),
            ("branches8", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string}|{k:number}={k};\n'),
            ("branches9", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k:string}|{k:number}={k:a};\n'),
            ("branches10", 'declare const a:string,b:number;const k:string|number=a||b;\nconst v:{k?:string}|{k:number}={k:k};\n'),
            ("union0", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:k};\n'),
            ("union1", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:a};\n'),
            ("union2", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:b};\n'),
            ("union3", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:1};\n'),
            ("union4", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:"s"};\n'),
            ("union6", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:k as string};\n'),
            ("union8", 'declare const k:string|number,a:string,b:number;\nconst x:{k:string}|{k:number}={k:k as any};\n'),
            ("unionguard0", 'function f(a:string|number){ if(typeof a==="string"){const x:{a:string}|{a:number}={a};}}\n'),
            ("unionguard1", 'function f(a:string|number){ if(typeof a==="string")return;const x:{a:string}|{a:number}={a};}\n'),
            ("unionguard2", 'let a:string|number=1;const x:{a:string}|{a:number}={a};\n'),
            ("unionguard3", 'declare let a:any;const x:{a:string}|{a:number}={a};\n'),
            ("unionguard4", 'declare let a:never;const x:{a:string}|{a:number}={a};\n'),
            ("unionguard5", 'declare let a:string|number;const x:{a:string}|{a:number}|{a:string|number}={a};\n'),
            ("unionguard6", 'declare let a:string|number;const x:{a:string}|{a:number}={a:String(a)};\n'),
            ("unionguard8", 'declare let a:string|number;const x:{a:string}|{a:number}={a:1};\n'),
            ("unionguard9", 'declare let a:string|number;const x:{a:string}|{a:number}={a: "a"};\n'),
            ("unionguard10", 'declare let a:string|number;const x:{a:string}|{a:number}={a:a};\n'),
            ("unionguard11", 'declare let a:string|number;const x:{a:string}|{a:number}={a:a as string};\n'),
            ("unionguard13", 'declare let a:string|number;const x:{a:string}|{a:number}={a: typeof a==="string"? a : String(a)};\n'),
            ("spreadguard0", 'function f(a:{k:number}, b:{k?:string}){const x:{k:number|string}={...a,...b};}\n'),
            ("spreadguard1", 'function f(a:{k:number}, b:{k:string|undefined}){const x:{k?:number|string}={...a,...b};}\n'),
            ("spreadguard2", 'function f(a:{k:number}, b:{k:string|undefined}){const x:{k:number|string}={...a,...b,k:1};}\n'),
            ("spreadguard3", 'function f(a:{k:number}, b:{k:string|undefined}){const x:{k:number|string}={...b,...a};}\n'),
            ("spreadguard4", 'function f(a:{k:number}, b:{k:string|undefined}){const x:{k:number|string}={...a,...b};}\n'),
            ("spreadguard5", 'function f(a:{k:number}, b:{k:string|undefined}){const x:{k:number|string|undefined}={...a,...b};}\n'),
            ("spreadguard7", 'function f(a:{k:number}, b:{k:string|undefined}|undefined){const x:{k:number|string}={...a,...b};}\n'),
        )
    },
    **{
        f"key_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("escape0", 'interface Model1 { key:number }\nconst x=<Model\\u0031>{key:1};\n'),
            ("escape1", 'interface Model1 { key:number }\nconst x={} as Model\\u0031;\n'),
            ("escape2", 'interface Model1 { key:number }\nconst x:Model\\u0031={key:1};\n'),
            ("escape3", 'interface Model1 { key:number }\nconst x=<Mod\\u0065l1>{key:1};\n'),
            ("escape4", 'interface Model1 { key:number }\nconst x=<Model\\u0032>{key:1};\n'),
            ("escape5", 'interface Model1 { key:number }\nconst x=<Model\\u{31}>{key:1};\n'),
            ("escape6", 'interface Model1 { key:number }\ntype T = Model\\u0031;\n'),
            ("escape7", 'interface Model1 { key:number }\ntype T = Model\\u0032;\n'),
            ("escape8", 'interface Model1 { key:number }\nclass Box implements Model\\u0031{ key=1; }\n'),
            ("escape9", 'interface Model1 { key:number }\nfunction f(x:Model\\u0031){return x.key}\n'),
            ("escape10", 'interface Model1 { key:number }\nconst x=<Model1>{key:1};\n'),
            ("escape11", 'interface Model1 { key:number }\nconst x=<Model\\u0031>{key:"a"};\n'),
            ("escape12", 'interface Model1 { key:number }\nconst x={} as Model\\u0032;\n'),
            ("paired0", 'interface Mod\\u0065l { a:number }\nconst x=<Model>{a:1};\n'),
            ("paired1", 'interface Mod\\u0065l { a:number }\nconst x=<Mod\\u0065l>{a:1};\n'),
            ("paired2", 'interface Mod\\u0065l { a:number }\nconst x=<\\u004dodel>{a:1};\n'),
            ("paired3", 'interface Mod\\u0065l { a:number }\nconst x={} as Mod\\u0065l;\n'),
            ("paired4", 'interface Mod\\u0065l { a:number }\ntype T=Mod\\u0065l;\n'),
            ("paired5", 'interface Mod\\u0065l { a:number }\nlet x:Model={a:1};\n'),
            ("label0", 'here: { break h\\u0065re; }\n'),
            ("label1", 'h\\u0065re: { break here; }\n'),
            ("label2", 'h\\u0065re: { break h\\u0065re; }\n'),
            ("label3", 'here: { break th\\u0065re; }\n'),
            ("label4", 'here: { break here; }\n'),
            ("label5", 'here: { nested:{break h\\u0065re;} }\n'),
            ("path0", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",false);\n'),
            ("path1", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",true);\n'),
            ("path2", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",123);\n'),
            ("path3", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",124);\n'),
            ("path4", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value","bad");\n'),
            ("path5", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","tag","ok");\n'),
            ("path6", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","tag","oops");\n'),
            ("path7", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","flag",true);\n'),
            ("path8", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","flag",false);\n'),
            ("path9", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","text",false);\n'),
            ("path10", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","text","ok");\n'),
            ("path11", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",null);\n'),
            ("path12", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",undefined);\n'),
            ("path13", 'interface Obj { first:{value:123;tag:"ok";flag:true;text:string}; }\nclass C<T>{\n set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}\n}\nconst x=new C<Obj>();\nx.set("first","value",123 as any);\n'),
            ("constraint0", 'interface Obj { a:{b:12} }\nclass C<T>{set<A extends keyof T,B extends keyof T[A],V extends T[A][B]>(a:A,b:B,v:V){}}\nconst x=new C<Obj>();\nx.set("a","b",true);\n'),
            ("constraint1", 'interface Obj { a:{b:12} }\nclass C<T>{set<A extends keyof T,B extends keyof T[A],V extends T[A][B]|boolean>(a:A,b:B,v:V){}}\nconst x=new C<Obj>();\nx.set("a","b",true);\n'),
            ("constraint2", 'interface Obj { a:{b:12} }\nclass C<T>{set<A extends keyof T,B extends keyof T[A],V extends unknown>(a:A,b:B,v:V){}}\nconst x=new C<Obj>();\nx.set("a","b",true);\n'),
            ("constraint3", 'interface Obj { a:{b:12} }\nclass C<T>{set<A extends keyof T,B extends keyof T[A],V extends boolean>(a:A,b:B,v:V){}}\nconst x=new C<Obj>();\nx.set("a","b",true);\n'),
            ("escguard0", 'type V\\u0061lue = number;let x:Val\\u0075e=1;\n'),
            ("escguard1", 'interface Val<T>{a:T}let x:V\\u0061l<number>={a:1};\n'),
            ("escguard2", 'interface Val<T>{a:T}let x:V\\u0061l<number>={a:false};\n'),
            ("escguard3", 'interface Val<T>{a:T}let x:V\\u0061l;\n'),
            ("escguard4", 'interface Val{x:number}let x:V\\u0061l={x:1};\n'),
            ("escguard5", 'interface Val{x:number}let x:V\\u0061l={x:false};\n'),
            ("escguard6", 'interface Val{x:number}let x:V\\u0061l={x:0,y:0};\n'),
            ("escguard7", 'class Foo{}let x:F\\u006fo=new Foo();\n'),
            ("escguard8", 'interface Val{x:number}let x:V\\u0061l={};\n'),
            ("escguard9", 'type A = Does\\u004EotExist;\n'),
            ("escguard10", 'type A = n\\u0075mber;\n'),
            ("escguard11", 'type A = str\\u0069ng;\n'),
            ("escguard12", 'type A = P\\u0061rtial<{x:number}>;\n'),
            ("escguard13", 'type A = P\\u0061rtial<{x:number}, string>;\n'),
            ("escguard14", 'h\\u0065re:{h\\u0065re:{break here;}}\n'),
            ("escguard15", 'here:{break h\\u{65}re;}\n'),
            ("escguard16", 'a\\u0062c:{break \\u0061bc;}\n'),
            ("pathguard0", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false);\n'),
            ("pathguard1", 'interface Obj { k:boolean } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false);\n'),
            ("pathguard2", 'interface Obj { k:1|boolean } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false);\n'),
            ("pathguard3", 'interface Obj { k:1|false } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false);\n'),
            ("pathguard4", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",1);\n'),
            ("pathguard5", 'interface Obj { k?:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",undefined);\n'),
            ("pathguard6", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false as any);\n'),
            ("pathguard7", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K] | boolean>(k:K,v:V){}}const x=new C<Obj>();x.set("k",false);\n'),
            ("pathguard10", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}declare const x:C<Obj>;x.set("k",false);\n'),
            ("pathguard11", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",undefined);\n'),
            ("pathguard12", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",true);\n'),
            ("pathguard13", 'interface Obj { k:string } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",1);\n'),
            ("pathguard14", 'interface Obj { k:number } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k","abc");\n'),
            ("pathguard15", 'interface Obj { k:boolean } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",2);\n'),
            ("pathguard16", 'interface Obj { k:false } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",true);\n'),
            ("pathguard17", 'interface Obj { k:1 } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",null);\n'),
            ("pathguard18", 'interface Obj { k:true } class C<T>{set<K extends keyof T,V extends T[K]>(k:K,v:V){}}const x=new C<Obj>();x.set("k",true);\n'),
            ("keyword0", 'type Result = n\\u0075mber;\n'),
            ("keyword1", 'type Result = s\\u0074ring;\n'),
            ("keyword2", 'type Result = b\\u006folean;\n'),
            ("keyword3", 'type Result = b\\u0069gint;\n'),
            ("keyword4", 'type Result = s\\u0079mbol;\n'),
            ("keyword5", 'type Result = n\\u0065ver;\n'),
            ("keyword6", 'type Result = o\\u0062ject;\n'),
            ("keyword7", 'type Result = u\\u006eknown;\n'),
            ("keyword8", 'type Result = a\\u006ey;\n'),
            ("keyword9", 'type Result = u\\u006edefined;\n'),
            ("keyword10", 'type Result = n\\u0075ll;\n'),
            ("keyword11", 'type Result = v\\u006fid;\n'),
            ("keyword12", 'type Result = t\\u0072ue;\n'),
            ("keyword13", 'type Result = f\\u0061lse;\n'),
            ("keyword14", 'type Result = A\\u0072ray;\n'),
            ("keyword15", 'type Result = N\\u0075mber;\n'),
            ("keyword16", 'type Result = S\\u0074ring;\n'),
            ("keyword17", 'type Result = B\\u006folean;\n'),
            ("keyword18", 'type Result = O\\u0062ject;\n'),
            ("keyword19", 'type Result = D\\u0061te;\n'),
            ("keyword20", 'type Result = R\\u0065gExp;\n'),
            ("keyword21", 'type Result = T\\u0068isType;\n'),
            ("gen0case0", 'interface Val<T>{a:T}let x:Val<number>={a:false};\n'),
            ("gen0case1", 'interface Val<T>{a:T}let x:Val<string>={a:false};\n'),
            ("gen0case2", 'interface Val<T>{a:T}let x:Val<number|string>={a:false};\n'),
            ("gen0case3", 'interface Val<T>{a:T}let x:Val<boolean>={a:false};\n'),
            ("gen0case4", 'interface Val<T>{a:T}let x:Val<any>={a:false};\n'),
            ("gen0case5", 'interface Val<T>{a:T}let x:Val<unknown>={a:false};\n'),
            ("gen0case6", 'interface Val<T>{a:T}let x:Val<true>={a:false};\n'),
            ("gen0case7", 'interface Val<T>{a:T}let x:Val<false>={a:false};\n'),
            ("gen0case8", 'interface Val<T>{a:T}let x:Val<T>={a:false};\n'),
            ("gen1case0", 'interface Val<T>{a:T}let x:V\\u0061l<number>={a:false};\n'),
            ("gen1case1", 'interface Val<T>{a:T}let x:V\\u0061l<string>={a:false};\n'),
            ("gen1case2", 'interface Val<T>{a:T}let x:V\\u0061l<number|string>={a:false};\n'),
            ("gen1case3", 'interface Val<T>{a:T}let x:V\\u0061l<boolean>={a:false};\n'),
            ("gen1case4", 'interface Val<T>{a:T}let x:V\\u0061l<any>={a:false};\n'),
            ("gen1case5", 'interface Val<T>{a:T}let x:V\\u0061l<unknown>={a:false};\n'),
            ("gen1case6", 'interface Val<T>{a:T}let x:V\\u0061l<true>={a:false};\n'),
            ("gen1case7", 'interface Val<T>{a:T}let x:V\\u0061l<false>={a:false};\n'),
            ("gen1case8", 'interface Val<T>{a:T}let x:V\\u0061l<T>={a:false};\n'),
            ("fieldguard0", 'interface A<T>{k:T} const a:A<number>={k:"x"};\n'),
            ("fieldguard1", 'interface A<T>{k:T} const a:A<number>={k:1};\n'),
            ("fieldguard2", 'interface A<T>{k:T} const a:A<number>={k:false} as A<number>;\n'),
            ("fieldguard3", 'interface A<T>{k:T} const a:A<number>={k:false,...{k:1}};\n'),
            ("fieldguard4", 'interface A<T>{k?:T} const a:A<number>={k:undefined};\n'),
            ("fieldguard5", 'interface A<T>{k:T} const a:A<number|null>={k:null};\n'),
            ("fieldguard6", 'interface A<T>{k:T} const a:A<string|number>={k:42};\n'),
            ("fieldguard7", 'interface A<T>{k:T} const a:A<string|number>={k:true};\n'),
            ("fieldguard8", 'interface A<T>{k:T} const a:A<1>={k:2};\n'),
            ("fieldguard9", 'interface A<T>{k:T} const a:A<true>={k:false};\n'),
            ("fieldguard10", 'interface A<T>{k:T} const a:A<false>={k:false};\n'),
            ("fieldguard11", 'interface A<T>{k:T} const a:A<string>={k:null};\n'),
            ("fieldguard12", 'interface A<T,U>{a:T;b:U} const a:A<boolean,string>={a:false,b:5};\n'),
            ("fieldguard13", 'interface A<T,U>{a:T;b:U} const a:A<boolean,string>={a:true,b:""};\n'),
            ("fieldguard14", 'interface A<T,U>{a:T;b:U} const a:A<boolean,string>={a:1,b:2};\n'),
            ("fieldguard15", 'type A<T>={k:T}; const a:A<number>={k:"x"};\n'),
            ("fieldguard16", 'type A<T>={k:T}; function f<T>(x:T){ const a:A<T>={k:x}; }\n'),
            ("fieldguard17", 'type A<T>={k:T}; function f<T>(x:T){ const a:A<number>={k:123}; }\n'),
            ("fieldguard18", 'interface A<T>{k:T} const a:A<number>={k:123 as any};\n'),
            ("fieldguard19", 'interface A<T>{k:T} const a:A<number>={k:0,missing:1};\n'),
            ("fieldguard20", 'interface A<T>{k:T} const a:A<number>={k:true,missing:1};\n'),
            ("fieldguard21", 'interface A<T>{k:T} const a:A<number>={k:undefined};\n'),
            ("fieldguard22", 'interface A<T>{k:T} declare function use(x:A<number>):void;use({k:true});\n'),
            ("fieldguard23", 'interface A<T>{k:T} declare function use<T>(x:A<T>):void;use({k:true});\n'),
        )
    },
    **{
        f"redeclared_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":false,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("self0", 'var x=(x,3);var x:number;\n'),
            ("self1", 'var x=(3,x);var x:number;\n'),
            ("self2", 'var x=(3,x,4);var x:number;\n'),
            ("self3", 'var x=(x=3);var x:number;\n'),
            ("self4", 'var x=(x=x=3);var x:number;\n'),
            ("self5", 'var x=x?1:2;var x:number;\n'),
            ("self6", 'var x=x && 1;var x:number;\n'),
            ("self7", 'var x=x || 1;var x:number;\n'),
            ("self8", 'var x=x;var x:number;\n'),
            ("self9", 'var x={m:x.m};var x:{m:any};\n'),
            ("self10", 'var x=[x];var x:number;\n'),
            ("self11", 'var x=(1,2);var x:number;\n'),
            ("self12", 'var x=x + 1;var x:number;\n'),
            ("self13", 'var x=x?x:1;var x:number;\n'),
            ("self14", 'var x=x?.p;var x:number;\n'),
            ("self15", 'var x=[1,x][0];var x:number;\n'),
            ("choice0", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:Date):Date;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call0", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:Date):Date;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice1", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:RegExp):RegExp;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call1", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:RegExp):RegExp;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice2", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:number[]):number[];declare function f(a:E):E;var x=f(E.A);\n'),
            ("call2", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:number[]):number[];declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice3", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:string):string;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call3", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:string):string;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice4", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:number):number;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call4", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:number):number;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice5", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:boolean):boolean;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call5", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:boolean):boolean;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice6", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:Object):Object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call6", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:Object):Object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice7", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:{}):{};declare function f(a:E):E;var x=f(E.A);\n'),
            ("call7", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:{}):{};declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice8", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:object):object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call8", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:object):object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice9", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:any):any;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call9", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:any):any;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice10", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:unknown):unknown;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call10", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:unknown):unknown;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice11", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:E):E;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call11", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:E):E;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice12", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:E2):E2;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call12", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:E2):E2;declare function f(a:E):E;var x=f(E.A);\n'),
            ("choice13", 'enum E {A} enum E2 {B} interface A {a:number} declare function g(a:string):string;declare function g(a:E):E;var x=g(E.A);declare function f(a:A):A;declare function f(a:E):E;var x=f(E.A);\n'),
            ("call13", 'enum E {A} enum E2 {B} interface A {a:number} declare function f(a:A):A;declare function f(a:E):E;var x=f(E.A);\n'),
            ("circular0", 'var v={m:v.m}; var v:any;\n'),
            ("straight0", 'var v=1; var v:any;\n'),
            ("circular1", 'var v={m:v.m}; var v:unknown;\n'),
            ("straight1", 'var v=1; var v:unknown;\n'),
            ("circular2", 'var v={m:v.m}; var v:boolean;\n'),
            ("straight2", 'var v=1; var v:boolean;\n'),
            ("circular3", 'var v={m:v.m}; var v:number[];\n'),
            ("straight3", 'var v=1; var v:number[];\n'),
            ("circular4", 'var v={m:v.m}; var v:{m:any};\n'),
            ("circular5", 'var v={m:v.m}; var v:{x:string};\n'),
            ("circular6", 'var v={m:v.m}; var v:string;\n'),
            ("straight6", 'var v=1; var v:string;\n'),
            ("circular7", 'var v={m:v.m}; var v:number;\n'),
            ("straight7", 'var v=1; var v:number;\n'),
            ("circular8", 'var v={m:v.m}; var v:never;\n'),
            ("straight8", 'var v=1; var v:never;\n'),
            ("circular9", 'var v={m:v.m}; var v:()=>number;\n'),
            ("straight9", 'var v=1; var v:()=>number;\n'),
            ("select0", 'enum E {A} declare function f(a:Date):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select1", 'enum E {A} declare function f(a:RegExp):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select2", 'enum E {A} declare function f(a:number[]):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select3", 'enum E {A} declare function f(a:Error):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select4", 'enum E {A} declare function f(a:Object):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("reject4", 'enum E {A} declare function f(a:Object):string;declare function f(a:Date):number;f(E.A);\n'),
            ("select5", 'enum E {A} declare function f(a:{}):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("reject5", 'enum E {A} declare function f(a:{}):string;declare function f(a:Date):number;f(E.A);\n'),
            ("select6", 'enum E {A} declare function f(a:string):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select7", 'enum E {A} declare function f(a:number):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("reject7", 'enum E {A} declare function f(a:number):string;declare function f(a:Date):number;f(E.A);\n'),
            ("select8", 'enum E {A} declare function f(a:object):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select9", 'enum E {A} declare function f(a:Function):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("select10", 'enum E {A} declare function f(a:ReadonlyArray<number>):string;declare function f(a:E):number;var x=f(E.A);var x:number;\n'),
            ("text0", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:Number):Number;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text1", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:Date):Date;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text2", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:RegExp):RegExp;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text3", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:number[]):number[];declare function f(a:E):E;var x=f(E.A);\n'),
            ("text4", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:object):object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text5", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:Function):Function;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text6", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:Object):Object;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text7", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:{}):{};declare function f(a:E):E;var x=f(E.A);\n'),
            ("text8", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:any):any;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text9", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:unknown):unknown;declare function f(a:E):E;var x=f(E.A);\n'),
            ("text10", 'enum E {A="a"} declare function g(a:E):E; declare function g(a:Date):Date;var x=g(E.A); declare function f(a:string):string;declare function f(a:E):E;var x=f(E.A);\n'),
            ("multi0", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:string):string;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi1", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi2", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:number):number;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi3", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:any):any;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi4", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Date):Date;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi5", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:RegExp):RegExp;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi6", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:object):object;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi7", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:{}):{};declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi8", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Object):Object;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi9", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Error):Error;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi10", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:unknown):unknown;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi11", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:number[]):number[];declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi12", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Function):Function;declare function f(x:E):E;var x=f(E.B);\n'),
            ("multi13", 'enum E {A,B} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:ReadonlyArray<number>):ReadonlyArray<number>;declare function f(x:E):E;var x=f(E.B);\n'),
            ("later0", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Date):Date;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later1", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:RegExp):RegExp;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later2", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:number[]):number[];declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later3", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Function):Function;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later4", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Error):Error;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later5", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Object):Object;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later6", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:{}):{};declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later7", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:string):string;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later8", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:number):number;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later9", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:object):object;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later10", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:String):String;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later11", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:Number):Number;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later12", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:any):any;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
            ("later13", 'enum E {A} declare function g(x:string):string;declare function g(x:E):E;var x=g(E.A);declare function f(x:unknown):unknown;declare function f(x:boolean):boolean;declare function f(x:E):E;var x=f(E.A);\n'),
        )
    },
    **{
        f"redeclared_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("implicit0", 'var x=x; var x:number;\n'),
            ("implicit1", 'var x=(x,1); var x:number;\n'),
            ("implicit2", 'var x=x || 1; var x:number;\n'),
            ("implicit3", 'var x=x=2; var x:number;\n'),
            ("implicit4", 'var x=x?3:4; var x:number;\n'),
            ("implicit5", 'var x=x && 1; var x:number;\n'),
            ("implicit7", 'var x=(x=>x)(2); var x:number;\n'),
            ("implicit9", 'var x={m:x.m}; var x:number;\n'),
            ("assign0", 'var x=x=1;\n'),
            ("assign1", 'var x=(x=1);\n'),
            ("assign2", 'var x=x=x=2;\n'),
            ("assign3", 'var x:number=x=1;\n'),
            ("assign4", 'var x:number; var x=x=1;\n'),
            ("assign5", 'var x;var x=x=1;\n'),
            ("assign8", 'var y:number;var x=y=2;\n'),
            ("assign9", 'var x=x=1; var x:any;\n'),
            ("assign10", 'var x=x=1;var x:number;\n'),
            ("assign11", 'var x=x=1;var x:string;\n'),
            ("assign13", 'var x=(x=>x=1)(2);\n'),
            ("assign14", 'var x=(x=2) as number;\n'),
        )
    },
    **{
        f"override_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":false,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("loose0", 'class A {k:typeof undefined} class B<T> extends A {k:any}\n'),
            ("loose1", 'class A {k:typeof undefined} class B<T> extends A {k:undefined}\n'),
            ("loose2", 'class A {k:typeof undefined} class B<T> extends A {k:null}\n'),
            ("loose3", 'class A {k:typeof undefined} class B<T> extends A {k:string}\n'),
            ("loose4", 'class A {k:typeof undefined} class B<T> extends A {k:number[]}\n'),
            ("loose5", 'class A {k:typeof undefined} class B<T> extends A {k:{z:number}}\n'),
            ("loose6", 'class A {k:typeof undefined} class B<T> extends A {k:T}\n'),
            ("loose7", 'class A {k:typeof undefined} class B<T> extends A {k:{}}\n'),
            ("loose8", 'class A {k:typeof undefined} class B<T> extends A {k:unknown}\n'),
        )
    },
    **{
        f"override_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("undef0", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:any}\n'),
            ("undef1", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:unknown}\n'),
            ("undef2", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:never}\n'),
            ("undef3", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:undefined}\n'),
            ("undef4", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:typeof undefined}\n'),
            ("undef5", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:null}\n'),
            ("undef6", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:void}\n'),
            ("undef7", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:string}\n'),
            ("undef8", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:number}\n'),
            ("undef9", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:boolean}\n'),
            ("undef10", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:String}\n'),
            ("undef11", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:Number}\n'),
            ("undef12", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:Boolean}\n'),
            ("undef13", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:Date}\n'),
            ("undef14", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:RegExp}\n'),
            ("undef15", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:number[]}\n'),
            ("undef16", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:{z:number}}\n'),
            ("undef17", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:Bar}\n'),
            ("undef18", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:It}\n'),
            ("undef19", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:()=>number}\n'),
            ("undef20", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:E}\n'),
            ("undef21", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:typeof f}\n'),
            ("undef22", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:typeof Bar}\n'),
            ("undef23", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:T}\n'),
            ("undef24", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:U}\n'),
            ("undef25", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:Object}\n'),
            ("undef26", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:{}}\n'),
            ("undef29", 'enum E {A} class Bar {a!:number} interface It {x:number} function f(){} class A {k:typeof undefined} class B<T,U> extends A {k!:T[]}\n'),
            ("base0", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:string}\n'),
            ("base1", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:number}\n'),
            ("base2", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:boolean}\n'),
            ("base3", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:Base}\n'),
            ("base4", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:Child}\n'),
            ("base7", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:any}\n'),
            ("base8", 'class Base {a!:number} class Child extends Base {} class A {x!:Base} class B extends A {x!:never}\n'),
            ("named0", 'class Root {a!:string} class A {x:Root} class B extends A {x:string}\n'),
            ("primitive0", 'class A {x:number} class B extends A {x:string}\n'),
            ("named1", 'class Root {a!:string} class A {2.0:Root} class B extends A {2:string}\n'),
            ("primitive1", 'class A {2.0:number} class B extends A {2:string}\n'),
            ("named2", 'class Root {a!:string} class A {2:Root} class B extends A {2.0:string}\n'),
            ("primitive2", 'class A {2:number} class B extends A {2.0:string}\n'),
            ("named3", 'class Root {a!:string} class A {"2":Root} class B extends A {2:string}\n'),
            ("primitive3", 'class A {"2":number} class B extends A {2:string}\n'),
            ("named4", "class Root {a!:string} class A {'2.0':Root} class B extends A {'2.0':string}\n"),
            ("primitive4", "class A {'2.0':number} class B extends A {'2.0':string}\n"),
            ("named5", 'class Root {a!:string} class A {"x":Root} class B extends A {\'x\':string}\n'),
            ("primitive5", 'class A {"x":number} class B extends A {\'x\':string}\n'),
            ("named6", "class Root {a!:string} class A {2.0:Root} class B extends A {'2.0':string}\n"),
            ("primitive6", "class A {2.0:number} class B extends A {'2.0':string}\n"),
            ("named9", 'class Root {a!:string} class A {2:Root} class B extends A {3:string}\n'),
            ("primitive9", 'class A {2:number} class B extends A {3:string}\n'),
            ("literal0", 'class A {k:undefined} class B<T> extends A {k!:any}\n'),
            ("literal1", 'class A {k:undefined} class B<T> extends A {k!:undefined}\n'),
            ("literal2", 'class A {k:undefined} class B<T> extends A {k!:null}\n'),
            ("literal3", 'class A {k:undefined} class B<T> extends A {k!:string}\n'),
            ("literal6", 'class A {k:undefined} class B<T> extends A {k!:T}\n'),
            ("literal7", 'class A {k:undefined} class B<T> extends A {k!:{}}\n'),
            ("literal9", 'class A {k:undefined} class B<T> extends A {k!:never}\n'),
            ("type0", 'type U=undefined;class A {k:typeof undefined} class B extends A {k!:U}\n'),
            ("type1", 'type U=any;class A {k:typeof undefined} class B extends A {k!:U}\n'),
            ("type2", 'type U=never;class A {k:typeof undefined} class B extends A {k!:U}\n'),
            ("type6", 'interface U{q:string}class A {k:typeof undefined} class B extends A {k!:U}\n'),
            ("type7", 'class U{q!:string}class A {k:typeof undefined} class B extends A {k!:U}\n'),
            ("bound1", 'class A {k:typeof undefined} class B<T extends undefined> extends A {k!:T}\n'),
            ("bound2", 'class A {k:typeof undefined} class B<T extends never> extends A {k!:T}\n'),
            ("struct0", 'class Q{}class A {k!:Q} class B extends A {k!:string}\n'),
            ("struct2", 'class Q {a!:string}class A {k!:Q} class B extends A {k!:string}\n'),
            ("struct3", 'class Q {toString():string{return ""}}class A {k!:Q} class B extends A {k!:string}\n'),
            ("struct4", 'class Q {length!:number}class A {k!:Q} class B extends A {k!:string}\n'),
            ("query0", 'function f(){};class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
            ("query1", 'function f(){} namespace f {export var id=1};class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
            ("query2", 'class f {};class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
            ("query4", 'declare const f:undefined;class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
            ("query5", 'const f=undefined;class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
            ("query6", 'function f(x:number){return x};class A{k:typeof undefined} class B extends A{k!:typeof f}\n'),
        )
    },
    **{
        f"async_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","lib":["es2015"],"strict":false},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("free0", 'function* g(){yield;}\n'),
            ("free1", 'function* g():IterableIterator<any>{yield;}\n'),
            ("free2", 'const g:()=>IterableIterator<any>=function*(){yield;};\n'),
            ("free3", 'class C{*g(){yield;}}\n'),
            ("free4", 'const obj={*g(){yield;}}\n'),
            ("free5", 'const f=function* g(){yield;};\n'),
            ("free6", 'function* g(){function* inner(){yield;} yield 1;}\n'),
        )
    },
    **{
        f"async_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","lib":["es2015"],"strict":true},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("strict0", 'function* g(){yield;}\n'),
            ("strict1", 'function* g():IterableIterator<any>{yield;}\n'),
            ("strict2", 'const g:()=>IterableIterator<any>=function*(){yield;};\n'),
            ("strict3", 'class C{*g(){yield;}}\n'),
            ("strict4", 'const obj={*g(){yield;}}\n'),
            ("strict5", 'const f=function* g(){yield;};\n'),
            ("strict6", 'function* g(){function* inner(){yield;} yield 1;}\n'),
            ("await0", 'type R=1 | Promise<R>; async function read(v:R){const r=await v;}\n'),
            ("await1", 'type R=string | R[] | Promise<R>; async function read(v:R){const r=await v;}\n'),
            ("await2", 'type R=Promise<R> | (() => R); async function read(v:R){const r=await v;}\n'),
            ("await3", 'type R=1 | Promise<string>; async function read(v:R){const r=await v;}\n'),
            ("await4", 'type R=string | R[]; async function read(v:R){const r=await v;}\n'),
            ("await5", 'type R=1 | Promise<R[]>; async function read(v:R){const r=await v;}\n'),
            ("await6", 'type R=1 | PromiseLike<R>; async function read(v:R){const r=await v;}\n'),
            ("await7", 'type R=1 | Promise<Promise<R>>; async function read(v:R){const r=await v;}\n'),
            ("await8", 'type R=1 | Promise<R> | any; async function read(v:R){const r=await v;}\n'),
            ("await9", 'type R=unknown | Promise<R>; async function read(v:R){const r=await v;}\n'),
            ("ret0", 'type F=<T>()=>T;type R=string | Promise<R>;declare const v:R;const f:F=()=>v;\n'),
            ("ret1", 'type F=<T>()=>T;type R=string | number;declare const v:R;const f:F=()=>v;\n'),
            ("ret2", 'type F=<T>()=>T;type R=string;declare const v:R;const f:F=()=>v;\n'),
            ("ret3", 'type F=<T>()=>T;type R=number;declare const v:R;const f:F=()=>v;\n'),
            ("ret4", 'type F=<T>()=>T;type R=any;declare const v:R;const f:F=()=>v;\n'),
            ("ret5", 'type F=<T>()=>T;type R=never;declare const v:R;const f:F=()=>v;\n'),
            ("ret6", 'type F=<T>()=>T;type R=unknown;declare const v:R;const f:F=()=>v;\n'),
            ("ret7", 'type F=<T>()=>T;type R=1 | Promise<R[]>;declare const v:R;const f:F=()=>v;\n'),
            ("cond0", 'type R=string | Promise<R>;async function g(v:R){if(typeof v==="string") await v;}\n'),
            ("cond1", 'type R=string | Promise<R>;async function g(v:R){if(typeof v!=="string") await v;}\n'),
            ("cond2", 'type R=string | Promise<R>;async function g(v:R){if(v instanceof Promise) await v;}\n'),
            ("cond3", 'type R=string | Promise<R>;async function g(v:R){if(!(v instanceof Promise)) await v;}\n'),
            ("cond4", 'type R=string | Promise<R>;async function g(v:R){v="";await v;}\n'),
            ("cond5", 'type R=string | Promise<R>;async function g(v:R){const p=await (v);}\n'),
            ("cond6", 'type R=string | Promise<R>;async function g(v:R){if (typeof v==="string") return;await v;}\n'),
            ("outer0", 'type R=string|Promise<R>;declare const v:R;async function g(){await v;}\n'),
            ("outer1", 'type R=string|Promise<R>[];declare const v:R;async function g(){await v;}\n'),
            ("outer2", 'type R=string|Promise<()=>R>;declare const v:R;async function g(){await v;}\n'),
            ("outer3", 'type R=string|{p:Promise<R>};declare const v:R;async function g(){await v;}\n'),
            ("outer4", 'type R=string|Promise<{value:R}>;declare const v:R;async function g(){await v;}\n'),
            ("outer5", 'type R=string|PromiseLike<R[]>;declare const v:R;async function g(){await v;}\n'),
            ("outer6", 'type R=string|Promise<PromiseLike<R>>;declare const v:R;async function g(){await v;}\n'),
            ("outer8", 'type R=1|Promise<R>|unknown;declare const v:R;async function g(){await v;}\n'),
            ("factory0", 'type F=<T>()=>T;declare const v:number;const f:F=()=>v;\n'),
            ("factory1", 'type F=<A>()=>A;declare const v:number;const f:F=()=>v;\n'),
            ("factory4", 'type F=<T>()=>number;declare const v:number;const f:F=()=>v;\n'),
            ("factory5", 'type F=<T>()=>unknown;declare const v:number;const f:F=()=>v;\n'),
            ("factory6", 'type F=<T>()=>T|number;declare const v:number;const f:F=()=>v;\n'),
            ("factory8", 'type F=<T,U>()=>T;declare const v:number;const f:F=()=>v;\n'),
            ("factoryAlias0", 'type F=<Value>()=>Value;type Item=any;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias1", 'type F=<Value>()=>Value;type Item=unknown;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias2", 'type F=<Value>()=>Value;type Item=number;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias3", 'type F=<Value>()=>Value;type Item=never;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias4", 'type F=<Value>()=>Value;type Item=boolean;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias5", 'type F=<Value>()=>Value;type Item=string;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias6", 'type F=<Value>()=>Value;type Item=number|string;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias7", 'type F=<Value>()=>Value;type Item=void;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias8", 'type F=<Value>()=>Value;type Item=undefined;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias9", 'type F=<Value>()=>Value;type Item=null;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias10", 'type F=<Value>()=>Value;type Item="x";declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias11", 'type F=<Value>()=>Value;type Item=object;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias12", 'type F=<Value>()=>Value;type Item={};declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias13", 'type F=<Value>()=>Value;type Item=string|any;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias14", 'type F=<Value>()=>Value;type Item=number|never;declare const v:Item;const f:F=()=>v;\n'),
            ("factoryAlias15", 'type F=<Value>()=>Value;type Item=number|unknown;declare const v:Item;const f:F=()=>v;\n'),
            ("flow0_0", 'type R=string|Promise<R>;async function g(v:R){if(typeof v==="object")await v;}\n'),
            ("flow0_1", 'type R=string|Promise<R>;async function g(v:R){if(typeof v!=="object")await v;}\n'),
            ("flow0_2", 'type R=string|Promise<R>;async function g(v:R){if(typeof v==="string")await v;}\n'),
            ("flow0_3", 'type R=string|Promise<R>;async function g(v:R){if(v instanceof Promise)await v;}\n'),
            ("flow0_4", 'type R=string|Promise<R>;async function g(v:R){if(!(v instanceof Promise))await v;}\n'),
            ("flow0_5", 'type R=string|Promise<R>;async function g(v:R){if(v instanceof Promise)return;await v;}\n'),
            ("flow0_6", 'type R=string|Promise<R>;async function g(v:R){if(v instanceof Promise)await v;else await v;}\n'),
            ("flow0_7", 'type R=string|Promise<R>;async function g(v:R){if(!v) await v;}\n'),
            ("flow0_8", 'type R=string|Promise<R>;async function g(v:R){if (typeof v==="string") { v=null as any; await v; }}\n'),
            ("flow1_0", 'type R=string|PromiseLike<R>;async function g(v:R){if(typeof v==="object")await v;}\n'),
            ("flow1_1", 'type R=string|PromiseLike<R>;async function g(v:R){if(typeof v!=="object")await v;}\n'),
            ("flow1_2", 'type R=string|PromiseLike<R>;async function g(v:R){if(typeof v==="string")await v;}\n'),
            ("flow1_3", 'type R=string|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)await v;}\n'),
            ("flow1_4", 'type R=string|PromiseLike<R>;async function g(v:R){if(!(v instanceof Promise))await v;}\n'),
            ("flow1_5", 'type R=string|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)return;await v;}\n'),
            ("flow1_6", 'type R=string|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)await v;else await v;}\n'),
            ("flow1_7", 'type R=string|PromiseLike<R>;async function g(v:R){if(!v) await v;}\n'),
            ("flow1_8", 'type R=string|PromiseLike<R>;async function g(v:R){if (typeof v==="string") { v=null as any; await v; }}\n'),
            ("flow2_0", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(typeof v==="object")await v;}\n'),
            ("flow2_1", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(typeof v!=="object")await v;}\n'),
            ("flow2_2", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(typeof v==="string")await v;}\n'),
            ("flow2_3", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)await v;}\n'),
            ("flow2_4", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(!(v instanceof Promise))await v;}\n'),
            ("flow2_5", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)return;await v;}\n'),
            ("flow2_6", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(v instanceof Promise)await v;else await v;}\n'),
            ("flow2_7", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if(!v) await v;}\n'),
            ("flow2_8", 'type R=string|Promise<R>|PromiseLike<R>;async function g(v:R){if (typeof v==="string") { v=null as any; await v; }}\n'),
            ("twice0", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){await v;await v;}\n'),
            ("twice1", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){if(v instanceof Promise)await v;else await v;}\n'),
            ("twice2", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){const p=await v; const q=await v;}\n'),
            ("twice3", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){await v; await a;}\n'),
            ("twice4", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){await v; await a; await b;}\n'),
            ("twice5", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){if(v)await v;}\n'),
            ("twice6", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){if(!v) await v;}\n'),
            ("twice7", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){if(v===null)await v;}\n'),
            ("twice8", 'type R=string|Promise<R>|PromiseLike<R>;type B=1|Promise<B>;async function g(v:R,a:R,b:B){if(v!==null)await v;}\n'),
        )
    },
    **{
        f"async_input_{name}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","lib":["es2015"],"noImplicitAny":true,"strictNullChecks":false},"files":["main.ts"]}',
                "main.ts": source,
            },
        )
        for name, source in (
            ("decl0", 'function* g0(){yield;}\nfunction* g1(){yield undefined;}\nfunction* g2(){yield null;}\nfunction* g3(){yield* [];}\nfunction* g4(){yield 0;}\nfunction* g5(){yield;yield 0;}\n'),
            ("decl6", 'function* g6(){yield 0;yield;}\nfunction* g7(){yield; yield;}\nfunction* g8(){yield* [];yield 0;}\nfunction* g9(){yield* [1];}\nfunction* g10(){yield* [null];}\nfunction* g11(){yield (1 as any);}\n'),
            ("decl12", 'function* g12(){yield undefined as undefined;}\nfunction* g13(){yield (undefined as any);}\nfunction* g14(){return;}\nfunction* g15(){yield* (function*(){yield;})();}\nfunction* g16(){yield;return 1;}\nfunction* g17(){yield* [];yield* [];}\n'),
            ("decl18", 'function* g18(){const v: string=yield;}\nfunction* g19(){if (Math.random()) yield;}\nfunction* g20(){yield* ([] as any[]);}\nfunction* g21(){yield null;yield undefined;}\n'),
            ("expr0", 'const g0 = function*(){yield;};\nconst g1 = function*(){yield undefined;};\nconst g2 = function*(){yield null;};\nconst g3 = function*(){yield* [];};\nconst g4 = function*(){yield 0;};\nconst g5 = function*(){yield;yield 0;};\n'),
            ("expr6", 'const g6 = function*(){yield 0;yield;};\nconst g7 = function*(){yield; yield;};\nconst g8 = function*(){yield* [];yield 0;};\nconst g9 = function*(){yield* [1];};\nconst g10 = function*(){yield* [null];};\nconst g11 = function*(){yield (1 as any);};\n'),
            ("expr12", 'const g12 = function*(){yield undefined as undefined;};\nconst g13 = function*(){yield (undefined as any);};\nconst g14 = function*(){return;};\nconst g15 = function*(){yield* (function*(){yield;})();};\nconst g16 = function*(){yield;return 1;};\nconst g17 = function*(){yield* [];yield* [];};\n'),
            ("expr18", 'const g18 = function*(){const v: string=yield;};\nconst g19 = function*(){if (Math.random()) yield;};\nconst g20 = function*(){yield* ([] as any[]);};\nconst g21 = function*(){yield null;yield undefined;};\n'),
            ("loose0", 'function* g(){yield;}\n'),
            ("loose1", 'function* g():IterableIterator<any>{yield;}\n'),
            ("loose2", 'const g:()=>IterableIterator<any>=function*(){yield;};\n'),
            ("loose3", 'class C{*g(){yield;}}\n'),
            ("loose4", 'const obj={*g(){yield;}}\n'),
            ("loose5", 'const f=function* g(){yield;};\n'),
            ("loose6", 'function* g(){function* inner(){yield;} yield 1;}\n'),
        )
    },
    **{f"enum_index_{name}": case for name, case in enum_and_index_projects()},
    **{f"array_input_{name}": case for name, case in array_callback_projects()},
    **{f"applied_bound_{name}": case for name, case in applied_constraint_projects()},
    "record_input_ctor0": strict_project("""\
class Bar { x!:string; }
declare function consume(arg:{v:Bar}):void;
consume({v:Bar});
"""),
    "record_input_ctor1": strict_project("""\
class Bar { x!:string; }
declare function consume(arg:{v:Bar}):void;
consume({v:new Bar()});
"""),
    "record_input_ctor2": strict_project("""\
class Bar { x!:string; }
declare function consume(arg:{v:Bar}):void;
consume({v:null as any});
"""),
    "record_input_ctor3": strict_project("""\
class Bar { x!:string; }
declare function consume(arg:{v:Bar}):void;
consume({v:{}});
"""),
    "record_input_ctor4": strict_project("""\
class Bar { x!:string; }
declare function consume(arg:{v:Bar}):void;
consume({v:{x:""}});
"""),
    "record_input_date0": strict_project("""\
declare function consume(arg:{v:Date}):void;
consume({v:Date});
"""),
    "record_input_date1": strict_project("""\
declare function consume(arg:{v:Date}):void;
consume({v:new Date()});
"""),
    "record_input_date2": strict_project("""\
declare function consume(arg:{v:Date}):void;
consume({v:undefined as any});
"""),
    "record_input_tuple0": strict_project("""\
declare function getNum():number;
declare function consume(a:number,items?:[number,number,number]):void;
consume(0,[1,2,getNum]);
"""),
    "record_input_tuple1": strict_project("""\
declare function getNum():number;
declare function consume(a:number,items?:[number,number,number]):void;
consume(0,[1,2,getNum()]);
"""),
    "record_input_tuple2": strict_project("""\
declare function getNum():number;
declare function consume(a:number,items?:[number,number,number]):void;
consume(0,[1,2,2]);
"""),
    "record_input_tuple3": strict_project("""\
declare function getNum():number;
declare function consume(a:number,items?:[number,number,number]):void;
consume(0,[1,2,null as any]);
"""),
    "record_input_func0": strict_project("""\
declare function getNum():number;
declare function consume(a:number):void;
consume(getNum);
"""),
    "record_input_func1": strict_project("""\
declare function getNum():number;
declare function consume(a:number):void;
consume(getNum());
"""),
    "record_input_func2": strict_project("""\
declare function getNum():number;
declare function consume(a:number):void;
consume(1);
"""),
    "record_input_branch0": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:A<Foo>;
val=item;
"""),
    "record_input_branch1": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:B<Foo>;
val=item;
"""),
    "record_input_branch2": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:C<Foo>;
val=item;
"""),
    "record_input_branch3": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:A<Bar>;
val=item;
"""),
    "record_input_branch4": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:B<Bar>;
val=item;
"""),
    "record_input_branch5": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:A<any>;
val=item;
"""),
    "record_input_branch6": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
interface C<T>{c:T}
declare let val:A<Bar>|B<Bar>|C<Bar>;
declare const item:A<never>;
val=item;
"""),
    "record_input_alias0": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
type A<T>={a:T}
type B<T>={b:T}
declare let val:A<Bar>|B<Bar>;
declare const item:A<Foo>;
val=item;
"""),
    "record_input_alias1": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
type A<T>={a:T}
type B<T>={b:T}
declare let val:A<Bar>|B<Bar>;
declare const item:B<Foo>;
val=item;
"""),
    "record_input_alias2": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
type A<T>={a:T}
type B<T>={b:T}
declare let val:A<Bar>|B<Bar>;
declare const item:B<Bar>;
val=item;
"""),
    "record_input_alias3": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
type A<T>={a:T}
type B<T>={b:T}
declare let val:A<Bar>|B<Bar>;
declare const item:A<any>;
val=item;
"""),
    "record_input_guard0": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
declare let val:A<Bar>|A<Foo>;
declare const item:A<Foo>;
val=item;
"""),
    "record_input_guard1": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
declare let val:A<Bar>|B<Bar>;
declare const item:A<Foo>;
val=item;
"""),
    "record_input_guard3": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
declare let val:B<Bar>|A<Foo>;
declare const item:A<Foo>;
val=item;
"""),
    "record_input_guard4": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
declare let val:A<Bar>|{};
declare const item:A<Foo>;
val=item;
"""),
    "record_input_guard5": strict_project("""\
interface Foo {f:any}
interface Bar {b:any}
interface A<T>{a:T}
interface B<T>{b:T}
declare let val:A<Bar>|A<any>;
declare const item:A<Foo>;
val=item;
"""),
    **{
        f"weak_record_same{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type A={x:{a?:string}};
type B={x:{b?:string}};
type C={x:""" + value + """};
const val:A&B={} as C;
""",
            },
        )
        for index, value in enumerate([
            '{c:string}',
            '{a:string}',
            '{b:string}',
            '{a:string,b:string}',
            '{}',
            '{c?:string}',
        ])
    },
    **{
        f"weak_record_flat{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type A={a?:string};
type B={b?:string};
type C=""" + value + """;
const val:A&B={} as C;
""",
            },
        )
        for index, value in enumerate([
            '{c:string}',
            '{a:string}',
            '{b:string}',
            '{a:string,b:string}',
            '{}',
            '{c?:string}',
        ])
    },
    **{
        f"weak_record_inner{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":false,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type A={a?:number, x?:{b?:number}};
type B={nope?:string};
declare let v:{x:""" + value + """};
let t:A&B=v;
""",
            },
        )
        for index, value in enumerate([
            '{c:string}',
            '{b:number}',
            '{}',
            '{c?:string}',
        ])
    },
    **{
        f"weak_record_nested{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type Config={mode?:'a'|'b'};interface A {x?:Config}
interface B {x?:Config}
interface Other {_?:any}
const val:Other&{data:A&B}={data:{x:""" + value + """}};
""",
            },
        )
        for index, value in enumerate([
            'false',
            'true',
            '123',
            "{mode:'b'}",
            'undefined',
            '{}',
        ])
    },
    **{
        f"weak_record_partial{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":true,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type Config={mode?:'a'|'b'};
const val:Partial<{other:any}>&{data:{x?:Config}&Partial<{x?:Config}>}={data:{x:""" + value + """}};
""",
            },
        )
        for index, value in enumerate([
            'false',
            '123',
            "{mode:'b'}",
            'undefined',
            '{}',
        ])
    },
    "weak_record_asserted_constructor": strict_project("""\
interface Settings {timeout?:number;onError?():void;}
interface Ctor {new(s:string):{timeout:1000}}
function use(s:Settings){}
use(null as Ctor);
"""),
    **{
        f"weak_record_call{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":false,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
interface Settings {timeout?:number;onError?():void;}
interface Ctor {new(s:string):{timeout:1000}}
function getSettings(){return {timeout:1};}
function use(s:Settings){}
use(""" + value + """);
""",
            },
        )
        for index, value in enumerate([
            'getSettings',
            '()=>({timeout:1})',
            'null as Ctor',
            'getSettings()',
            '{timeout:1}',
            '()=>({other:1})',
            '()=>({})',
            "()=>({timeout:'s'})",
        ])
    },
    **{
        f"weak_record_push{index}": (
            ["-p", "tsconfig.json", "--noEmit"],
            "dist",
            {
                "tsconfig.json": '{"compilerOptions":{"target":"es2015","strict":false,"lib":["es5"]},"files":["main.ts"]}',
                "main.ts": """\
type A={a?:string};
type B={b?:string};
type AB=A&B;interface D {other?:number}type Options=AB&D;
function send(v:""" + value + """={}){
    let out:Options[]=[];
    out.push(v);
}
""",
            },
        )
        for index, value in enumerate([
            '{c?:string}',
            '{a?:string}',
            'AB',
            '{}',
            '{other?:number}',
        ])
    },
    "indexed_member_access0": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box[k]=42;
"""),
    "indexed_member_access1": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box[k]=true;
"""),
    "indexed_member_access2": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box[k]="";
"""),
    "indexed_member_access3": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box[k]=null;
"""),
    "indexed_member_access4": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box.x="";
"""),
    "indexed_member_access5": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box.y=null;
"""),
    "indexed_member_access6": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
const n=box[k];
"""),
    "indexed_member_access9": strict_project("""\
declare class Box { get x():boolean|number;set x(v:boolean|string); get y():bigint|number;set y(v:boolean|null); }
declare const box:Box;
declare const k:'x'|'y';
box["y"]=42;
"""),
    "indexed_member_setter0": strict_project("""\
interface Style {color:string}
interface Elem { get style():Style; set style(css:string); }
declare const el:Elem;
el['style']=el.style;
"""),
    "indexed_member_setter1": strict_project("""\
interface Style {color:string}
interface Elem { get style():Style; set style(css:string); }
declare const el:Elem;
el.style=el.style;
"""),
    "indexed_member_setter2": strict_project("""\
interface Style {color:string}
interface Elem { get style():Style; set style(css:string); }
declare const el:Elem;
el['style']='yes';
"""),
    "indexed_member_setter3": strict_project("""\
interface Style {color:string}
interface Elem { get style():Style; set style(css:string); }
declare const el:Elem;
el['style']=el['style'];
"""),
    "indexed_member_setter4": strict_project("""\
interface Style {color:string}
interface Elem { get style():Style; set style(css:string); }
declare const el:Elem;
el['style']=42;
"""),
    "indexed_member_setter_filter": strict_project("""\
export {};
interface Elem { get filter():NodeFilter; set filter(input:string); }
declare const el:Elem;
el['filter']=el['filter'];
"""),
    "indexed_member_union0": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed.bar;
"""),
    "indexed_member_union1": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed.foo;
"""),
    "indexed_member_union2": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed.foo='hi';
"""),
    "indexed_member_union3": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed['foo']=2;
"""),
    "indexed_member_union4": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed['bar'];
"""),
    "indexed_member_union5": strict_project("""\
type Mixed={foo:number,bar:true}|{[s:string]:string}|{foo:boolean};
declare let mixed:Mixed;
mixed['bar']=true;
"""),
    "indexed_member_ro0": strict_project("""\
type Mixed={p:number}|{readonly [k:string]:string};
declare let x:Mixed;
x.p=1;
"""),
    "indexed_member_ro1": strict_project("""\
type Mixed={p:number}|{readonly [k:string]:string};
declare let x:Mixed;
x['p']='';
"""),
    "indexed_member_ro2": strict_project("""\
type Mixed={p:number}|{readonly [k:string]:string};
declare let x:Mixed;
x.p;
"""),
    "indexed_member_ro3": strict_project("""\
type Mixed={p:number}|{readonly [k:string]:string};
declare let x:Mixed;
x.p='bad';
"""),
    "indexed_member_index0": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both['s']='ok';
"""),
    "indexed_member_index1": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[0]=1;
"""),
    "indexed_member_index2": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[1]=0;
"""),
    "indexed_member_index3": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[0]='not ok';
"""),
    "indexed_member_index4": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[sym]='not ok';
"""),
    "indexed_member_index5": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both['0']='bad';
"""),
    "indexed_member_index6": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[1];
"""),
    "indexed_member_index7": strict_project("""\
const sym=Symbol();
type Both={s:number,'0':number,[sym]:boolean}|{[n:number]:number,[s:string]:string|number};
declare var both:Both;
both[sym];
"""),
    "indexed_member_numeric0": strict_project("""\
type Pair={0:string}|{[k:number]:number};
declare let x:Pair;
x[0]=1;
"""),
    "indexed_member_numeric1": strict_project("""\
type Pair={0:string}|{[k:number]:number};
declare let x:Pair;
x['0']='ok';
"""),
    "indexed_member_numeric2": strict_project("""\
type Pair={0:string}|{[k:number]:number};
declare let x:Pair;
x[0]=false;
"""),
    "indexed_member_numeric3": strict_project("""\
type Pair={0:string}|{[k:number]:number};
declare let x:Pair;
x[1]=1;
"""),
    "optional_record_present_null": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { a: null; b: string };
target = value;
"""),
    "optional_record_split_null": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { a: null } & { b: string };
target = value;
"""),
    "optional_record_reversed": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { b: string } & { a: boolean };
target = value;
"""),
    "optional_record_split_undefined": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { a: undefined } & { b: string };
target = value;
"""),
    "optional_record_absent": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { b: string };
target = value;
"""),
    "optional_record_conflict": strict_project("""\
declare let target: { a?: number; b: string };
declare let value: { a: null } & { a: number; b: string };
target = value;
"""),
    "optional_record_omit_replaced": strict_project("""\
interface To { item?: number; name: string }
type From = { item: null } & Omit<To, "item">;
function assign(value: From) {
    let target: To;
    target = value;
    target.item = value.item;
}
"""),
    "optional_record_omit_valid": strict_project("""\
interface To { item?: number; name: string }
type From = { item: number } & Omit<To, "item">;
function assign(value: From) {
    let target: To;
    target = value;
}
"""),
    "optional_record_generic_before": strict_project("""\
function assign<T extends object>(target: { key?: string }, value: T & { key: boolean }) {
    target = value;
}
"""),
    "optional_record_generic_after": strict_project("""\
function assign<T extends object>(target: { key?: string }, value: { key: null } & T) {
    target = value;
}
"""),
    "optional_record_generic_valid": strict_project("""\
function assign<T extends object>(target: { key?: string }, value: T & { key: string }) {
    target = value;
}
"""),
    "optional_record_nested_weak": strict_project("""\
declare let value: { data: { y: string } };
let target: { data?: { x?: number } } & { label?: string } = value;
"""),
    "optional_record_nested_shared": strict_project("""\
declare let value: { data: { x: number } };
let target: { data?: { x?: number } } & { label?: string } = value;
"""),
    "optional_record_nested_empty": strict_project("""\
declare let value: { data: {} };
let target: { data?: { x?: number } } & { label?: string } = value;
"""),
    "optional_record_array_spread": strict_project("""\
interface Result { readonly items?: string[] }
function build<T extends object>(value: T): Result {
    return { ...value, items: true };
}
"""),
    "optional_record_array_scalar": strict_project("""\
interface Result { items?: string[] }
function build(): Result {
    return { items: 123 };
}
"""),
    "optional_record_array_valid": strict_project("""\
interface Result { items?: string[] }
function build<T extends object>(value: T): Result {
    return { ...value, items: ["ok"] };
}
"""),
    "optional_record_array_undefined": strict_project("""\
interface Result { items?: string[] }
function build<T extends object>(value: T): Result {
    return { ...value, items: undefined };
}
"""),
    "template_overload_scalar0": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ {} }`;
"""),
    "template_overload_scalar1": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ {a:1} }`;
"""),
    "template_overload_scalar4": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ true }`;
"""),
    "template_overload_scalar5": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ 1 }`;
"""),
    "template_overload_scalar7": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ [] }`;
"""),
    "template_overload_scalar9": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string): string;
declare function tag(s: TemplateStringsArray, x: number): number;
tag `${ () => 3 }`;
"""),
    "template_overload_generic0": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r: Date = tag `${ 0 }${ undefined }`;
"""),
    "template_overload_generic1": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r: Date = tag `${ 0 }${ null }`;
"""),
    "template_overload_generic2": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r: Date = tag `${ 0 }${ "s" }`;
"""),
    "template_overload_generic3": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r: Date = tag `${ 0 }${ 1 }`;
"""),
    "template_overload_generic4": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r: Date = tag `${ 0 }${ new Date() }`;
"""),
    "template_overload_generic5": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r = tag `${ 0 }${ undefined }`; r();
"""),
    "template_overload_generic6": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r = tag `${ 0 }${ null }`; r();
"""),
    "template_overload_generic7": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r = tag `${ 0 }${ () => true }`; r();
"""),
    "template_overload_generic8": es5_library_project("""\
declare function tag(s: TemplateStringsArray, x: string, n: number): number;
declare function tag<T>(s: TemplateStringsArray, x: number, t: T): T;
const r = tag `${ 0 }${ 3 }`; r();
"""),
    "template_overload_arity0": es5_library_project("""\
declare function tag<T>(s: TemplateStringsArray, x: T): string;
declare function tag<T,U>(s: TemplateStringsArray, x: string, y: T, z: U): U;
declare function tag<T,U,V>(s: TemplateStringsArray, x: V, y: U, z: T): number;
tag ``;
"""),
    "template_overload_arity1": es5_library_project("""\
declare function tag<T>(s: TemplateStringsArray, x: T): string;
declare function tag<T,U>(s: TemplateStringsArray, x: string, y: T, z: U): U;
declare function tag<T,U,V>(s: TemplateStringsArray, x: V, y: U, z: T): number;
tag `${ 1 }`;
"""),
    "template_overload_arity2": es5_library_project("""\
declare function tag<T>(s: TemplateStringsArray, x: T): string;
declare function tag<T,U>(s: TemplateStringsArray, x: string, y: T, z: U): U;
declare function tag<T,U,V>(s: TemplateStringsArray, x: V, y: U, z: T): number;
tag `${ 1 }${ 1 }`;
"""),
    "template_overload_arity3": es5_library_project("""\
declare function tag<T>(s: TemplateStringsArray, x: T): string;
declare function tag<T,U>(s: TemplateStringsArray, x: string, y: T, z: U): U;
declare function tag<T,U,V>(s: TemplateStringsArray, x: V, y: U, z: T): number;
tag `${ 1 }${ 1 }${ 1 }`;
"""),
    "template_overload_arity4": es5_library_project("""\
declare function tag<T>(s: TemplateStringsArray, x: T): string;
declare function tag<T,U>(s: TemplateStringsArray, x: string, y: T, z: U): U;
declare function tag<T,U,V>(s: TemplateStringsArray, x: V, y: U, z: T): number;
tag `${ 1 }${ 1 }${ 1 }${ 1 }`;
"""),
    "template_overload_bound0": es5_library_project("""\
declare function tag<T extends string,U extends number>(s: TemplateStringsArray, x: T, y: U): void;
declare function tag<T extends number,U extends string>(s: TemplateStringsArray, x: T, y: U): void;
tag `${ true }${ null }`;
"""),
    "template_overload_bound2": es5_library_project("""\
declare function tag<T extends string,U extends number>(s: TemplateStringsArray, x: T, y: U): void;
declare function tag<T extends number,U extends string>(s: TemplateStringsArray, x: T, y: U): void;
tag `${ 0 }${ undefined }`;
"""),
    "template_overload_bound5": es5_library_project("""\
declare function tag<T extends string,U extends number>(s: TemplateStringsArray, x: T, y: U): void;
declare function tag<T extends number,U extends string>(s: TemplateStringsArray, x: T, y: U): void;
tag `${ 0 }${ "" }`;
"""),
    "template_overload_bound6": es5_library_project("""\
declare function tag<T extends string,U extends number>(s: TemplateStringsArray, x: T, y: U): void;
declare function tag<T extends number,U extends string>(s: TemplateStringsArray, x: T, y: U): void;
tag `${ "" }${ 1 }`;
"""),
    "template_overload_core_callback": strict_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ v => v.toFixed() }`;
"""),
    "template_overload_callback0": es5_library_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ v => v.toFixed() }`;
"""),
    "template_overload_callback1": es5_library_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ v => v.substr(0) }`;
"""),
    "template_overload_callback2": es5_library_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ v => v.foo() }`;
"""),
    "template_overload_callback3": es5_library_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ (v: number) => v.toFixed() }`;
"""),
    "template_overload_callback4": es5_library_project("""\
declare function tag(s: TemplateStringsArray, fn: (x: string) => void): string;
declare function tag(s: TemplateStringsArray, fn: (x: number) => void): number;
tag `${ v => v }`;
"""),
    "context_operand_in_union": es5_library_project("""\
function f<T extends string | number>(x: T) { "k" in x; }
"""),
    "context_operand_in_named": es5_library_project("""\
function f<T extends object | "hi">(x: T) { "k" in x; }
"""),
    "context_operand_in_number": es5_library_project("""\
function f<T extends number | object>(x: T) { "k" in x; }
"""),
    "context_operand_in_mixed": es5_library_project("""\
function f<T extends boolean | string>(x: T) { "k" in x; }
"""),
    "context_operand_in_two": es5_library_project("""\
function f<T extends string | number, U extends boolean>(x: T | U) { "k" in x; }
"""),
    "context_operand_in_guard": es5_library_project("""\
function f<T extends object, U extends string | number>(x: T | U) {
    "k" in x;
    if (typeof x === "object") { "k" in x; }
}
"""),
    "context_operand_in_nullable": es5_library_project("""\
function f<T>(x: T) { if (typeof x === "object") { "k" in x; } }
"""),
    "context_operand_in_nullable_union": es5_library_project("""\
function f<T extends object, U>(x: T | U) { if (typeof x === "object") { "k" in x; } }
"""),
    "context_operand_in_nonnull": es5_library_project("""\
function f<T>(x: T & {}) { "k" in x; }
"""),
    "context_operand_in_checked": es5_library_project("""\
function f<T>(x: T) { if (x != null && typeof x === "object") { "k" in x; } }
"""),
    "context_operand_in_exclude": es5_library_project("""\
function f<T>(x: T | string | number) {
    if (typeof x !== "string" && typeof x !== "number") { "k" in x; }
}
"""),
    "context_operand_in_object": es5_library_project("""\
function f<T extends object>(x: T | number | string) {
    if (typeof x !== "string" && typeof x !== "number") { "k" in x; }
}
"""),
    "context_operand_in_overlap": es5_library_project("""\
function f<T extends number, U extends 0 | 1 | 2>(x: T & U) { "k" in x; }
"""),
    "context_operand_in_literals": es5_library_project("""\
function f<T>(x: T & (0 | 1 | 2)) { "k" in x; }
"""),
    "context_operand_in_record": es5_library_project("""\
function f<T extends object, U extends number>(x: T & U) { "k" in x; }
"""),
    "context_operand_rest_literal": es5_library_project("""\
const [...x] = [1];
"""),
    "context_operand_rest_const": es5_library_project("""\
let [...x] = [1] as const;
"""),
    "context_operand_rest_nested": es5_library_project("""\
let [[...x]] = [[1]];
"""),
    "context_operand_rest_local": es5_library_project("""\
function f() { let [...x] = [1]; }
"""),
    "context_operand_rest_default": es5_library_project("""\
function f([...x] = [1]) {}
"""),
    "context_operand_rest_head": es5_library_project("""\
let [a, ...x] = [1, 2];
"""),
    "context_operand_rest_hole": es5_library_project("""\
let [, ...x] = [1, 2];
"""),
    "context_operand_rest_typed": es5_library_project("""\
let [...x]: number[] = [1];
"""),
    "context_operand_rest_existing": es5_library_project("""\
declare var a: number[]; const [...x] = a;
"""),
    "context_operand_rest_duplicate": es5_library_project("""\
let [...x] = [1]; let [...y] = [2];
"""),
    "context_operand_rest_arity": es5_library_project("""\
interface Iterable<T> {} let [...x] = [1];
"""),
    "context_operand_rest_alias": es5_library_project("""\
type Iterable<A, B, C> = {}; let [...x] = [1];
"""),
    "context_operand_rest_generators": es5_library_project("""\
let [...x] = [1]; function* g() { yield 1; }
"""),
    "context_operand_rest_with_lib": strict_project("""\
let [...x] = [1];
"""),
    "operand_kind_interface": strict_project("""\
interface I {}
function test(x: I, n: number, b: boolean) { x + n; n + x; x + x; b + x; }
"""),
    "operand_kind_arithmetic": strict_project("""\
interface I {}
function test(x: I, n: number) { x - n; n - x; x ^ x; }
"""),
    "operand_kind_local": strict_project("""\
interface I {}
function test() { var x!: I; var n = 1; x + n; x ^ n; n - x; }
"""),
    "operand_kind_enum": strict_project("""\
interface I {}
enum E { A, B }
function test(x: I, e: E) { x + e; e + x; }
"""),
    "operand_kind_box_pair": strict_project("""\
const result = new Number(1) + new Number(2);
"""),
    "operand_kind_box_member": strict_project("""\
function test(p: { x: Number }, n: Number) { p.x + n; }
"""),
    "operand_kind_wrapped": strict_project("""\
function test(x: Number, n: number) { n + x; x + n; x + x; }
"""),
    "operand_kind_base": strict_project("""\
function test(x: Object, n: number, b: boolean) { n + x; x + n; b + x; x + b; }
"""),
    "operand_kind_literal": strict_project("""\
const result = {} + {};
"""),
    "operand_kind_callable": strict_project("""\
function f() {}
declare var n: number;
n + f;
"""),
    "operand_kind_class": strict_project("""\
class C {}
declare var n: number;
n + C;
"""),
    "operand_kind_construct": strict_project("""\
class C {}
enum E { A, B }
E.A + new C();
"""),
    "operand_kind_shadow": strict_project("""\
namespace M { export const y = 1; }
function test(M: any, n: number) { n + M; }
"""),
    "operand_kind_object": strict_project("""\
function test(o: object, n: number) { n + o; o + n; }
"""),
    "operand_kind_namespace": strict_project("""\
namespace M { export const y = 1; }
enum E { A, B }
E.A + M;
"""),
    "operand_kind_any": strict_project("""\
interface I {}
function test(x: I, a: any) { a + x; x + a; }
"""),
    "operand_kind_string": strict_project("""\
interface I {}
function test(x: I, s: string) { s + x; x + s; }
"""),
    "operand_kind_alias": strict_project("""\
type I = number;
function test(x: I, n: number) { x + n; n + x; x ^ n; }
"""),
    "operand_kind_primitive": strict_project("""\
enum E { A, B }
function test(x: E, n: number) { x + n; n + x; x ^ n; }
"""),
    "recovery_dom_bases": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface Element {}
interface Node {}
interface EventTarget {}
declare let e: Element, n: Node, t: EventTarget;
e.textContent;
n.other;
t.name;
""",
        },
    ),
    "recovery_dom_html": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface HTMLInputElement {}
interface HTMLCustomElement {}
interface HTMLElementFake {}
declare let x: HTMLInputElement, y: HTMLCustomElement, z: HTMLElementFake;
x.value;
y.other;
z.textContent;
""",
        },
    ),
    "recovery_dom_shapes": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface HTMLElement { id: string; }
interface Node { size: number; }
declare let x: HTMLElement, n: Node;
x.id;
x.textContent;
n.foo;
""",
        },
    ),
    "recovery_dom_intersection": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface HTMLElement {}
interface EventTarget {}
interface A {}
declare let x: EventTarget & HTMLElement, y: HTMLElement & A;
declare let z: EventTarget | HTMLElement;
x.title;
y.title;
z.title;
""",
        },
    ),
    "recovery_dom_assertion": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface Element {}
interface HTMLElement {}
({} as any as Element).textContent;
({} as any as HTMLElement).value;
""",
        },
    ),
    "recovery_dom_others": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
interface SVGElement {}
interface Window {}
interface Document {}
declare let s: SVGElement, w: Window, d: Document;
s.foo;
w.foo;
d.foo;
""",
        },
    ),
    "recovery_export_brace": strict_project("""\
export = } const y = ;
"""),
    "recovery_export_semicolon": strict_project("""\
export = ; const y = ;
"""),
    "recovery_export_resume": strict_project("""\
export = } x = ;
"""),
    "recovery_export_block": strict_project("""\
export = } x = (n === 1) {
"""),
    "recovery_export_default_value": strict_project("""\
x = (y = z ==== 1) {
"""),
    "recovery_export_operand": strict_project("""\
y = z ==== 1;
"""),
    "recovery_export_arrow": strict_project("""\
x = (y = z === 1) {
"""),
    "recovery_export_group": strict_project("""\
const x = (1 === 1);
"""),
    "late_key_namespace": strict_project("""\
namespace N { export declare const k: unique symbol; }
const o = { [N.k]: 1, [N.k]: 2 };
"""),
    "late_key_namespace_class": strict_project("""\
namespace N { export declare const k: unique symbol; }
class C { [N.k] = 1; [N.k] = 2; }
"""),
    "late_key_distinct": strict_project("""\
namespace N { export declare const k: unique symbol; }
namespace M { export declare const k: unique symbol; }
class C { [N.k] = 1; [M.k] = 2; static [N.k] = 3; }
"""),
    "late_key_readonly": strict_project("""\
interface S { readonly k: unique symbol; }
declare const x: S, y: S;
const o = { [x.k]: 1, [y.k]: 2 };
"""),
    "late_key_readonly_class": strict_project("""\
interface S { readonly k: unique symbol; }
declare const x: S;
class C { [x.k] = 1; [x.k] = 2; }
"""),
    "late_key_calls": strict_project("""\
declare const s: unique symbol;
declare function f(): typeof s;
declare function g(): typeof s;
const o = { [f()]: 1, [g()]: 2 };
"""),
    "late_key_call_and_symbol": strict_project("""\
declare const s: unique symbol;
declare function f(): typeof s;
const o = { [s]: 1, [f()]: 2 };
"""),
    "late_key_call_class": strict_project("""\
declare const s: unique symbol;
declare function f(): typeof s;
class C { [f()] = 1; [f()] = 2; }
"""),
    "late_key_wide": strict_project("""\
declare function f(): symbol;
const o = { [f()]: 1, [f()]: 2 };
"""),
    "late_key_ordinary_first": strict_project("""\
const x = "1", y = 1;
interface I { 1: number; [x]: string; }
"""),
    "late_key_computed_first": strict_project("""\
const x = "1", y = 1;
interface I { [x]: number; 1: string; }
"""),
    "late_key_two_computed": strict_project("""\
const x = "1", y = 1;
interface I { [x]: number; [y]: string; }
"""),
    "late_key_same_type": strict_project("""\
const x = "1", y = 1;
interface I { [x]: number; [x]: number; }
"""),
    "late_key_distinct_names": strict_project("""\
const x = "a", y = "b";
interface I { [x]: number; [y]: string; }
"""),
    "late_key_assignment_same": strict_project("""\
const x = "1", y = 1;
interface A { [x]: number; }
interface B { [x]: string; }
declare let a: A, b: B;
a = b;
b = a;
"""),
    "late_key_assignment_alias": strict_project("""\
const x = "1", y = 1;
interface A { [x]: number; }
interface B { [y]: string; }
declare let a: A, b: B;
a = b;
b = a;
"""),
    "late_key_assignment_named": strict_project("""\
const x = "1", y = 1;
interface A { [x]: number; }
interface B { 1: string; }
declare let a: A, b: B;
a = b;
b = a;
"""),
    "late_key_assignment_different": strict_project("""\
const x = "1", y = 1;
interface A { [x]: number; }
interface B { 2: string; }
declare let a: A, b: B;
a = b;
b = a;
"""),
    "constructor_guard_0_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): A; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_0_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): A; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_1_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): A|B; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_1_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): A|B; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_2_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(x: number): A; new(x:string): B; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_2_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(x: number): A; new(x:string): B; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_3_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { prototype:A; new():B; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_3_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { prototype:A; new():B; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_4_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { prototype:any; new():A; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_4_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { prototype:any; new():A; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_5_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new():any; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_5_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new():any; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_6_0": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): B; [Symbol.hasInstance](x: unknown): x is A; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_6_1": strict_project("""\
interface A { foo:string; aa:number; }
interface B { foo:string; bb:number; }
interface Factory { new(): B; [Symbol.hasInstance](x: unknown): x is A; }
declare var F: Factory;
declare var v: A | string;
if (v instanceof F) { v.foo; v.aa; v.bb; }
"""),
    "constructor_guard_box_0": strict_project("""\
interface Box<T> { value: T; }
interface Factory { new<T>(): Box<T>; }
declare var F: Factory;
declare var v: any;
if (v instanceof F) { v.value = 1; v.value = "s"; v.absent = 1; }
"""),
    "constructor_guard_box_1": strict_project("""\
interface Box<T> { value: T; }
interface Factory { new<T>(): Box<T>; }
declare var F: Factory;
declare var v: string | Box<number>;
if (v instanceof F) { v.value = 1; v.value = "s"; v.absent = 1; }
"""),
    "reserved_name_this_async": strict_project("""\
function f(async this: number) {}
"""),
    "reserved_name_this_rest": strict_project("""\
function f(...this: number[]) {}
"""),
    "reserved_name_this_optional": strict_project("""\
function f(this?: number, x?: number) {}
"""),
    "reserved_name_this_default": strict_project("""\
class D {} function f(this: D = new D()): number { return 1; }
"""),
    "reserved_name_this_call": strict_project("""\
function f(this: number = make(1)) {}
"""),
    "reserved_name_this_value": strict_project("""\
function f(this: number = 1) {}
"""),
    "reserved_name_this_method": strict_project("""\
class C { f(this: C = c) {} }
"""),
    "reserved_name_this_valid": strict_project("""\
class C { f(this: C, x = new C()) {} }
"""),
    "reserved_name_this_decorator": strict_project("""\
function f(@dec() this: number) {}
"""),
    "reserved_name_array_param": strict_project("""\
function f([while, for, public]) {}
"""),
    "reserved_name_array_local": strict_project("""\
var [debugger, if] = [1, 2];
"""),
    "reserved_name_array_later": strict_project("""\
function f([a, while]) {}
"""),
    "reserved_name_import_for_star": strict_project("""\
import * as for from "p";
"""),
    "reserved_name_array_public": strict_project("""\
function f([public]) {}
"""),
    "reserved_name_this_second": strict_project("""\
function f(x: number, this: string) {}
"""),
    "reserved_name_this_duplicate": strict_project("""\
class D { f(this: D, this: D) {} }
"""),
    "reserved_name_array_control": strict_project("""\
function f([while, value]) {}
"""),
    "reserved_name_array_valid": strict_project("""\
function f([a, b]: number[]) {}
"""),
    "reserved_name_object_valid": strict_project("""\
function f({while: x}: {while: number}) {}
"""),
    "reserved_name_import_eq": strict_project("""\
import while = require("p");
"""),
    "reserved_name_import_star": strict_project("""\
import * as if from "p";
"""),
    "reserved_name_import_throw": strict_project("""\
import * as throw from "p";
"""),
    "reserved_name_import_for": strict_project("""\
import for = require("p");
"""),
    "reserved_name_import_valid": strict_project("""\
import * as name from "p";
"""),
    "reserved_name_function_throw": strict_project("""\
function throw() {}
"""),
    "reserved_name_function_if": strict_project("""\
function if() {}
"""),
    "reserved_name_method_valid": strict_project("""\
class C { throw() {} while() {} }
"""),
    "merged_name_anonymous": strict_project("""\
export default function () {}
export { default } from "./dep";
"""),
    "merged_name_alias": strict_project("""\
export default function f() {}
export { f as default } from "./dep";
"""),
    "merged_name_expression": strict_project("""\
export default 1;
export { default } from "./dep";
"""),
    "merged_name_class": strict_project("""\
export default class C {}
export { default } from "./dep";
"""),
    "merged_name_two_aliases": strict_project("""\
export { default } from "./dep";
export { other as default } from "./dep";
"""),
    "merged_name_three": strict_project("""\
export default function () {}
export { default } from "./dep";
export { other as default } from "./dep";
"""),
    "merged_name_anonymous_class": strict_project("""\
export default class {}
export { default } from "./dep";
export { other as default } from "./dep";
"""),
    "merged_name_single": strict_project("""\
export { other as default } from "./dep";
"""),
    "merged_name_different": strict_project("""\
export default function f() {}
export { default as other } from "./dep";
"""),
    "merged_name_method": strict_project("""\
class C { static m() {} }
namespace C { export function m(): void; }
"""),
    "merged_name_instance": strict_project("""\
class C { m() {} }
namespace C { export function m() {} }
"""),
    "merged_name_method_group": strict_project("""\
class C { static m(a: string): void; static m(): void; }
namespace C { export function m() {} }
"""),
    "merged_name_method_implemented": strict_project("""\
class C { static m(a: string): void; static m(a?: string) {} }
namespace C { export function m() {} }
"""),
    "merged_name_method_signatures": strict_project("""\
class C { static m(a: string): void; static m(): void; }
namespace C { export function m(): void; }
"""),
    "merged_name_shared": strict_project("""\
namespace N { export function m(): void; export function m() {} }
namespace N { export function m() {} }
"""),
    "merged_name_split": strict_project("""\
namespace N { export function m(): void; }
namespace N { export function m() {} }
"""),
    "merged_name_distinct": strict_project("""\
namespace N { export function m(): void; export function m() {} }
namespace N { export function n() {} }
"""),
    "merged_name_private": strict_project("""\
namespace N { function m(): void; function m() {} }
namespace N { function m() {} }
"""),
    "binding_input_empty": strict_project("""\
function f() { const { a, b } = []; }
"""),
    "binding_input_numeric": strict_project("""\
function f() { const { a, b } = [1, 2]; }
"""),
    "binding_input_text": strict_project("""\
class Data { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: "s" });
"""),
    "binding_input_index": strict_project("""\
function f() { const { 0: a, length, push } = [1, 2]; }
"""),
    "binding_input_inherited": strict_project("""\
function f() { const { toString, map } = [1, 2]; }
"""),
    "binding_input_augmented": strict_project("""\
interface Array<T> { extra: T; }
const { extra } = [1];
"""),
    "binding_input_empty_class": strict_project("""\
class Data { flag!: boolean; }
class Empty {}
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: new Empty() });
"""),
    "binding_input_number": strict_project("""\
class Data { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: 1 });
"""),
    "binding_input_empty_object": strict_project("""\
class Data { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: {} });
"""),
    "binding_input_compatible": strict_project("""\
class Data { flag!: boolean; }
class Other { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: new Other() });
"""),
    "binding_input_exact": strict_project("""\
class Data { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: new Data() });
"""),
    "binding_input_subclass": strict_project("""\
class Data { flag!: boolean; }
class Child extends Data {}
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: new Child() });
"""),
    "binding_input_object": strict_project("""\
class Data { flag!: boolean; }
function use<T extends Data>({ item }: { item: Data }) {}
use({ item: { flag: true } });
"""),
    "binding_input_string_array": strict_project("""\
function f() { const { absent } = ["a"]; }
"""),
    "binding_input_direct_missing": strict_project("""\
function accept({ x, y: c = false }) {}
accept({ y: true });
"""),
    "binding_input_direct_default": strict_project("""\
function accept({ x, y: c = false }) {}
accept({ x: 2 });
"""),
    "binding_input_nested_missing": strict_project("""\
function accept([a = 1, [b = "hi", { x, y: c = false }]]) {}
accept([2, ["ok", { y: false }]]);
"""),
    "binding_input_nested_empty": strict_project("""\
function accept([a = 1, [b = "hi", { x, y: c = false }]]) {}
accept([2, ["ok", {}]]);
"""),
    "binding_input_nested_ok": strict_project("""\
function accept([a = 1, [b = "hi", { x, y: c = false }]]) {}
accept([2, ["ok", { x: 1, y: true }]]);
"""),
    "binding_input_nested_default": strict_project("""\
function accept([a = 1, [b = "hi", { x, y: c = false }]]) {}
accept([2, ["ok", { x: 1 }]]);
"""),
    "binding_input_nested_true": strict_project("""\
function accept([a = 1, [b = "hi", { x, y: c = false }]]) {}
accept([2, ["ok", { y: true }]]);
"""),
    "spread_shape_long_binding": strict_project("""\
const [a, b]: [number, number] = [1, 2, "extra", true];
"""),
    "spread_shape_short_binding": strict_project("""\
const [a, b]: [number, number] = [1];
"""),
    "spread_shape_exact_binding": strict_project("""\
const [a, b]: [number, number] = [1, 2];
"""),
    "spread_shape_mixed_binding": strict_project("""\
const [a, b]: [number, string] = [1, 2];
"""),
    "spread_shape_single": strict_project("""\
const values = [1, 2];
const pair: [number, number] = [...values];
"""),
    "spread_shape_binding": strict_project("""\
const values = [1, 2];
const [a, b]: [string, string] = [...values];
"""),
    "spread_shape_prefix": strict_project("""\
declare const values: number[];
const pair: [number, number] = [0, ...values];
"""),
    "spread_shape_suffix": strict_project("""\
const values = [1, 2];
const pair: [number, number] = [...values, 0];
"""),
    "spread_shape_tuple": strict_project("""\
declare const values: [number, number];
const [a, b]: [number, number] = [...values];
"""),
    "spread_shape_rest": strict_project("""\
declare const values: number[];
const tuple: [number, ...number[]] = [1, ...values];
"""),
    "spread_shape_boxed": strict_project("""\
interface Values extends Array<Number> {}
const xs = [1], ys = ["s"];
const all: Values = [...xs, ...ys];
"""),
    "spread_shape_boxed_single": strict_project("""\
interface Values extends Array<String> {}
const xs = [1];
const all: Values = [...xs];
"""),
    "spread_shape_primitive": strict_project("""\
interface Values extends Array<number> {}
const xs = [1], ys = ["s"];
const all: Values = [...ys, ...xs];
"""),
    "spread_shape_boxed_good": strict_project("""\
interface Values extends Array<Number> {}
const xs = [1], ys = [2];
const all: Values = [...xs, ...ys];
"""),
    "spread_shape_union": strict_project("""\
interface Values extends Array<Number | String> {}
const xs = [1], ys = ["s"];
const all: Values = [...xs, ...ys];
"""),
    "spread_shape_indexed": strict_project("""\
interface Items { [i: number]: boolean }
declare function get(): Items;
const [a, b] = get();
"""),
    "spread_shape_length": strict_project("""\
interface Items { [i: number]: number; length: number }
declare function get(): Items;
const [a, b] = get();
"""),
    "spread_shape_array_result": strict_project("""\
interface Items extends Array<number> {}
declare function get(): Items;
const [a, b] = get();
"""),
    "spread_shape_iterator": strict_project("""\
interface Items { [Symbol.iterator](): Iterator<number> }
declare function get(): Items;
const [a, b] = get();
"""),
    "spread_shape_merged": strict_project("""\
interface Items { [i: number]: number }
interface Items { [Symbol.iterator](): Iterator<number> }
declare function get(): Items;
const [a, b] = get();
"""),
    "branch_choice_sibling": strict_project("""\
class Base {}
class A extends Base { count!: number; }
class B extends Base { description!: string; }
declare const a: A, b: B, p: boolean;
const pick: A = p ? a : b;
"""),
    "branch_choice_reversed": strict_project("""\
class Base {}
class A extends Base { count!: number; }
class B extends Base { description!: string; }
declare const a: A, b: B, p: boolean;
const pick: B = p ? b : a;
"""),
    "branch_choice_base": strict_project("""\
class Base {}
class A extends Base { count!: number; }
class B extends Base { description!: string; }
declare const a: A, b: B, p: boolean;
const pick: Base = p ? b : a;
"""),
    "branch_choice_union": strict_project("""\
class Base {}
class A extends Base { count!: number; }
class B extends Base { description!: string; }
declare const a: A, b: B, p: boolean;
const pick: A | B = p ? b : a;
"""),
    "branch_choice_same": strict_project("""\
class Base {}
class A extends Base { count!: number; }
class B extends Base { description!: string; }
declare const a: A, p: boolean;
const pick: A = p ? a : a;
"""),
    "branch_choice_left": strict_project("""\
class Model { id!: number; title!: string; }
declare const flag: boolean;
const read: (arg: Model) => string = flag ? m => m.id : item => item.title;
"""),
    "branch_choice_right": strict_project("""\
class Model { id!: number; title!: string; }
declare const flag: boolean;
const read: (arg: Model) => number = flag ? m => m.id : item => item.title;
"""),
    "branch_choice_both": strict_project("""\
class Model { id!: number; title!: string; }
declare const flag: boolean;
const read: (arg: Model) => boolean = flag ? m => m.id : item => item.title;
"""),
    "branch_choice_compatible": strict_project("""\
class Model { id!: number; title!: string; }
declare const flag: boolean;
const read: (arg: Model) => string | number = flag ? m => m.id : item => item.title;
"""),
    "branch_choice_ignored": strict_project("""\
class Model { id!: number; title!: string; }
declare const flag: boolean;
const read: (arg: Model) => void = flag ? m => m.id : item => item.title;
"""),
    "branch_choice_void_left": strict_project("""\
declare const flag: boolean;
const f: (arg: Object) => void = flag ? (n: number) => {} : (o: Object) => {};
"""),
    "branch_choice_void_right": strict_project("""\
declare const flag: boolean;
const f: (arg: Object) => void = flag ? (o: Object) => {} : (n: number) => {};
"""),
    "branch_choice_void_ok": strict_project("""\
declare const flag: boolean;
const f: (arg: number) => void = flag ? (n: number) => {} : (o: Object) => {};
"""),
    "branch_choice_returns": strict_project("""\
function choose<T, U>(a: T, b: U, flag: boolean): Object { return flag ? a : b; }
"""),
    "branch_choice_constrained": strict_project("""\
function choose<T extends object, U>(a: T, b: U, flag: boolean): Object { return flag ? a : b; }
"""),
    "branch_choice_nonnull": strict_project("""\
function choose<T extends {}, U extends string>(a: T, b: U, flag: boolean): Object { return flag ? a : b; }
"""),
    "heritage_tag_returned_member": override_project("""\
class Base { read() {} }
function make() { return class extends Base { read() {} }; }
"""),
    "heritage_tag_returned_miss": override_project("""\
class Base { read() {} }
function make() { return class extends Base { override write() {} }; }
"""),
    "heritage_tag_returned_root": override_project("""\
function make() { return class { override read() {} }; }
"""),
    "heritage_tag_returned_valid": override_project("""\
class Base { read() {} }
function make() { return class extends Base { override read() {} }; }
"""),
    "heritage_tag_inline_base": override_project("""\
class Child extends (class { read() {} }) { read() {} override write() {} }
"""),
    "heritage_tag_inline_static": override_project("""\
class Child extends (class { static read() {} }) { static read() {} }
"""),
    "heritage_tag_static_instance": override_project("""\
class Child extends (class { static read() {} }) { read() {} }
"""),
    "heritage_tag_override_optional": strict_project("""\
class Child extends (class { read() {} }) { read() {} }
"""),
    "heritage_tag_shared_constraint": strict_project("""\
class Bound { value!: number; }
class Base<P> { item!: P; }
class Child<T extends Bound, U extends Bound> extends Base<T> {
    [k: string]: T;
    item!: U;
}
"""),
    "heritage_tag_concrete_constraint": strict_project("""\
class Bound { value!: number; }
class Base<P> { item!: P; }
class Child<T> extends Base<Bound> {
    [k: string]: Bound;
    item!: T;
}
"""),
    "heritage_tag_transitive_constraint": strict_project("""\
class Bound { value!: number; }
class Base<P> { item!: P; }
class Child<T extends Bound, U extends T, V extends U> extends Base<T> {
    [k: string]: T;
    item!: V;
}
"""),
    "heritage_tag_mutual_parameter": strict_project("""\
class Link<X> { value!: X; }
class Base<P> { item!: P; }
class Child<T extends Link<U>, U extends Link<T>> extends Base<T> {
    [k: string]: T;
    item!: U;
}
"""),
    "heritage_tag_mutual_instance": strict_project("""\
class Link<X> { value!: X; }
class Base<P> { item!: Link<P>; }
class Child<T extends Link<U>, U extends Link<T>> extends Base<T> {
    [k: string]: T;
    item!: T;
}
"""),
    "heritage_tag_mutual_compatible": strict_project("""\
class Link<X> { value!: X; }
class Base<P> { item!: Link<P>; }
class Child<T extends Link<T>> extends Base<T> {
    [k: string]: T;
    item!: T;
}
"""),
    "heritage_tag_callback": strict_project("""\
declare function tag<T, U>(parts: TemplateStringsArray, value: T, f: (x: U) => void): void;
tag`${null}${null}`;
"""),
    "heritage_tag_callback_inferred": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, value: T, f: (x: T) => void): void;
tag`${42}${null}`;
"""),
    "heritage_tag_callback_explicit": strict_project("""\
declare function tag<T, U>(parts: TemplateStringsArray, value: T, f: (x: U) => void): void;
tag<string, string>`${"ok"}${null}`;
"""),
    "heritage_tag_callback_number": strict_project("""\
declare function tag<T, U>(parts: TemplateStringsArray, value: T, f: (x: U) => void): void;
tag`${null}${1}`;
"""),
    "heritage_tag_callback_valid": strict_project("""\
declare function tag<U, T>(parts: TemplateStringsArray, value: T, f: (x: U) => void): void;
tag`${null}${(x: number) => x}`;
"""),
    "heritage_tag_forwarded_callback": strict_project("""\
declare function wrap<T>(parts: TemplateStringsArray, value: T): T;
declare function tag<A, B>(parts: TemplateStringsArray, f: (x: A) => A, g: (y: B) => B): void;
var forwarded = wrap`${tag}`;
forwarded`${null}${null}`;
"""),
    "heritage_tag_conflicting_substitutions": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, a: T, b: T, c: T): T;
var value = tag`${""}${0}${[]}`;
var value: {};
"""),
    "heritage_tag_nullable_array": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, a: T, b: T, c: T): T;
var value = tag`${[]}${null}${undefined}`;
var value: any[];
"""),
    "heritage_tag_unequal_keys": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, a: T, b: T, c: T): T;
var value = tag`${undefined}${{ x: 1, z: new Date() }}${{ x: 2, y: "" }}`;
var value: {};
"""),
    "heritage_tag_matching_nullable_keys": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, a: T, b: T, c: T): T;
var value = tag`${undefined}${{ x: 1 }}${{ x: 2 }}`;
var value: {};
"""),
    "heritage_tag_matching_keys": strict_project("""\
declare function tag<T>(parts: TemplateStringsArray, a: T, b: T, c: T): T;
var value = tag`${{ x: 1 }}${{ x: 2 }}${{ x: 3 }}`;
var value: { x: number };
"""),
    "unary_callback_parameter_order": strict_project("""\
declare function read<A, B>(value: A, fn: (item: B) => void): void;
declare function write<B, A>(value: A, fn: (item: B) => void): void;
read<string, number>("", (input: string) => "");
write<number, string>("", (input: string) => "");
"""),
    "unary_callback_parameter_return": strict_project("""\
declare function compose<T>(first: (a: T) => T, second: (b: T) => T, third: (c: T) => T): void;
compose<number>((x: number) => x, (y: string) => y, (z: number) => z);
"""),
    "unary_callback_compatible": strict_project("""\
declare function read<A, B>(value: A, fn: (item: B) => void): void;
read<string, number>("", (n: number) => "");
read<string, number>("", (n: unknown) => n);
read<string, number>("", (n: string | number) => n);
"""),
    "unary_callback_earlier_argument": strict_project("""\
declare function read<A, B>(value: A, fn: (item: B) => void): void;
read<string, number>(0, (n: string) => "");
"""),
    "unary_callback_selector_result": strict_project("""\
interface Entry { id: number; tag: string }
declare const rows: Entry[];
declare function pick<V>(entry: { id: V }): V;
declare function select<T>(rows: T[], fn: (row: T) => string): void;
select(rows, pick);
"""),
    "unary_callback_selector_matching": strict_project("""\
interface Entry { id: number; tag: string }
declare const rows: Entry[];
declare function pick<V>(entry: { id: V }): V;
declare function select<T>(rows: T[], fn: (row: T) => number): void;
select(rows, pick);
"""),
    "collection_callback_dictionary_nested": strict_project("""\
const define = <const T,>(routes: {
    readonly [K in keyof T]: {
        load: () => T[K];
        save: (item: { data: T[K] }) => void;
    };
}) => {};
define({
    alpha: { load: () => "red", save: item => { const name: "red" = item.data; } },
    beta: { load: () => 1, save: item => { const count: 1 = item.data; } }
});
"""),
    "collection_callback_dictionary_fixed_parameter": strict_project("""\
const define = <T,>(entries: {
    [K in keyof T]: { load: () => T[K]; save: (value: string) => void };
}) => {};
define({ entry: { load: () => 1, save: value => { const count: number = value; } } });
"""),
    "collection_callback_dictionary_literals": strict_project("""\
const define = <const T,>(routes: {
    [K in keyof T]: { load: () => T[K]; save: (item: { data: T[K] }) => void };
}) => {};
define({
    alpha: { load: () => "red", save: item => { const name: 1 = item.data; } },
    beta: { load: () => 1, save: item => { item.missing; } }
});
"""),
    "collection_callback_dictionary_untyped": strict_project("""\
const identity = <T,>(entries: T) => entries;
identity({ entry: { load: () => 1, save: value => value } });
"""),
    "collection_callback_settled": strict_project("""\
async function load<T extends readonly unknown[]>(get: () => T) {
    const rows = await Promise.allSettled(get());
    return rows.map(row => row.status === "fulfilled" ? row.value : row.reason);
}
"""),
    "collection_callback_settled_member": strict_project("""\
async function load<T extends readonly unknown[]>(input: T) {
    const rows = await Promise.allSettled(input);
    rows.forEach(row => row.absent);
    rows.map(row => row.value);
    rows.map(row => row.reason);
}
"""),
    "projected_read_hoisted": strict_project("""\
declare function pair(): [name: string, count: number];
declare function data(): { item: string, extra?: string };
try {
    var [name1, count] = pair();
    var { item, extra } = data();
    name1; count; item;
} catch {}
name1; count; item; extra;
"""),
    "projected_read_defaults": strict_project("""\
function load() {
    try {
        var [first = 1] = [];
        var { second = 2 } = {};
    } catch {}
    first; second;
}
"""),
    "projected_read_catch_write": strict_project("""\
declare function readPair(): [string, string];
function run() {
    try { var [one, two] = readPair(); } catch { one = ""; }
    finally { two = ""; }
    return [one, two];
}
"""),
    "projected_read_nullable": strict_project("""\
declare function readPair(): [string | undefined, undefined];
try { var [one, two] = readPair(); } catch {}
one; two;
"""),
    "projected_read_callback_parameter": strict_project("""\
namespace lib {
    export declare function visit<A, B>(xs: A[], f: (item: A, index: number) => B): B;
}
class List {
    static read<T>(items: T[]) {
        return lib.visit(items, value => value.toString());
    }
}
"""),
    "projected_read_callback_binding": strict_project("""\
namespace lib {
    export declare function visit<A, B>(xs: A[], f: (item: A, index: number) => B): B;
}
function read<ElementType>(items: ElementType[]) {
    return lib.visit(items, value => value.absent);
}
"""),
    "projected_read_callback_bound": strict_project("""\
namespace lib {
    export declare function visit<A, B>(xs: A[], f: (item: A, index: number) => B): B;
}
function read<T extends { id: string }>(items: T[]) {
    return lib.visit(items, (value, index) => value.id + index.toString());
}
"""),
    "flow_read_assignment_chain": strict_project("""\
function write(a: { x?: number }, b: { x?: number, y?: number }) {
    a = b = { x: 1, y: 2 };
    b = a = { x: 1, y: 2 };
    a = a = { x: 1, y: 2 };
}
"""),
    "flow_read_assignment_return": strict_project("""\
function make(): { x?: number } {
    let item: { x?: number, y?: number };
    return item = { x: 1, y: 2 };
}
"""),
    "flow_read_assignment_stored": strict_project("""\
function write(a: { x?: number }, b: { x?: number, y?: number }) {
    const item = { x: 1, y: 2 };
    a = b = item;
    a = b = { x: 1 };
}
"""),
    "flow_read_assignment_indexed": strict_project("""\
function write(a: { [key: string]: number }, b: { x: number, y: number }) {
    a = b = { x: 1, y: 2 };
}
"""),
    "flow_read_record_key": strict_project("""\
function read(obj: Record<string, unknown>, key: string) {
    if (typeof obj[key] === "string") obj[key].toUpperCase();
    if (typeof obj[key] === "number") obj[key].toFixed();
}
"""),
    "flow_read_record_member": strict_project("""\
function read(obj: Record<string, unknown>, key: string) {
    if (typeof obj[key] === "string") obj[key].missing;
    if (typeof obj[key] === "number") obj[key].toUpperCase();
}
"""),
    "flow_read_record_distinct": strict_project("""\
function read(obj: Record<string, unknown>, key: string, other: string) {
    if (typeof obj[key] === "string") {
        obj[other].toUpperCase();
        obj[key] = 1;
        obj[key].toUpperCase();
    }
    obj[key].toUpperCase();
}
"""),
    "flow_read_record_written": strict_project("""\
function read(obj: Record<string, unknown>, key: string) {
    if (typeof obj[key] === "string") obj[key].toUpperCase();
    key = "another";
}
"""),
    "unknown_guard_member_test": strict_project("""\
class Entry {
    selected = false;
    value = 1;
    read(input: unknown) {
        if (this.selected = (input instanceof Entry)) input.value;
    }
}
"""),
    "unknown_guard_member_scope": strict_project("""\
class Entry {
    selected = false;
    value = 1;
    read(input: unknown) {
        if (this.selected = input instanceof Entry) {
            input = null;
            input.value;
        } else input.value;
    }
}
"""),
    "unknown_guard_member_missing": strict_project("""\
class Entry {
    selected = false;
    read(input: unknown) {
        if (this.selected = input instanceof Entry) input.absent;
    }
}
"""),
    "unknown_guard_union": strict_project("""\
interface Success { kind: "ok"; value: number }
interface Failure { kind: "error"; message: string }
type Result = Success | Failure;
declare function isResult(arg: unknown): arg is Result;
function read(arg: unknown) {
    if (isResult(arg) && arg.kind === "ok") arg.value;
}
"""),
    "unknown_guard_union_missing": strict_project("""\
interface A { kind: "a" }
interface B { kind: "b" }
type Item = A | B;
declare function isItem(arg: unknown): arg is Item;
function read(arg: unknown) {
    if (isItem(arg)) arg.absent;
}
"""),
    "unknown_guard_union_unknown": strict_project("""\
interface A { kind: "a" }
type Item = A | unknown;
declare function isItem(arg: unknown): arg is Item;
function read(arg: unknown) {
    if (isItem(arg)) arg.kind;
}
"""),
    "disjoint_record_read": strict_project("""\
type A = { tag: "a"; value: string };
type B = { tag: "b"; value: number };
declare let x: A & B;
x.tag;
x.value;
"""),
    "disjoint_record_alias": strict_project("""\
type A = { phase: 1 };
type B = { phase: 2 };
type Both = B & A;
declare let x: Both;
x.phase;
"""),
    "disjoint_record_overlap": strict_project("""\
type A = { tag: "a" | "b"; value: string };
type B = { tag: "b"; value: number };
declare let x: A & B;
x.tag;
x.value;
"""),
    "disjoint_record_write": strict_project("""\
const fields = { title: "title", count: 1 };
declare let key: "title" | "count";
declare let value: any;
fields[key] = value;
fields[key] = 0 as never;
"""),
    "disjoint_record_assertion": strict_project("""\
const state = { name: "test", active: true };
declare let k: "name" | "active";
state[k] = "yes" as any;
"""),
    "disjoint_record_guard": strict_project("""\
const fields = { title: "title", count: 1 };
const same = { title: "title", count: "one" };
declare let key: "title" | "count";
same[key] = "ok" as any;
if (key === "title") fields[key] = "ok" as any;
key = "title";
fields[key] = "ok" as any;
"""),
    "regexp_annotated_captures": regexp_project("""\
function read(match: RegExpMatchArray, exec: RegExpExecArray) {
    match[0].length;
    match[2].length;
    match.index + 1;
    match.input.length;
    exec["0"].length;
    exec[1].length;
    exec.index + exec.input.length;
}
"""),
    "regexp_annotated_groups": regexp_project("""\
function captures(match: RegExpMatchArray, exec: RegExpExecArray) {
    match.groups["a"].length;
    exec.groups["b"].length;
    exec.groups = undefined;
    match["groups"] = undefined;
}
"""),
    "regexp_annotated_guards": regexp_project("""\
function safe(match: RegExpMatchArray, exec: RegExpExecArray) {
    if (match.index != null) match.index.toFixed();
    if (match.input) match.input.length;
    if ("input" in match) match.input.length;
    if ("index" in match) match.index + 1;
    if (match[1]) match[1].length;
    if (exec.groups && exec.groups["a"]) exec.groups["a"].length;
    match.groups?.["a"]?.length;
    match = exec;
}
"""),
    "regexp_annotated_write": regexp_project("""\
function assign(match: RegExpMatchArray, exec: RegExpExecArray) {
    exec = match;
    match.input = undefined;
    exec.index = undefined;
}
"""),
    "regexp_annotated_reassign": regexp_project("""\
function assign(match: RegExpMatchArray, exec: RegExpExecArray) {
    match = exec;
    match.input.length;
    match.index + 1;
}
"""),
    "regexp_annotated_nonexact": strict_project("""\
function assign(match: RegExpMatchArray, exec: RegExpExecArray) {
    match.input = undefined;
    exec = match;
}
"""),
    "regexp_annotated_shadow": regexp_project("""\
export {};
interface RegExpMatchArray { input: string; groups: { id: string }; 2: string }
function read(match: RegExpMatchArray) {
    match.input.length;
    match.groups.id.length;
    match[2].length;
}
"""),
    "default_class_write_constraint": strict_project("""\
declare class Table<Value = any> { field: Value }
type Row = Table;
declare let flag: boolean;
declare let scalar: number | string;
function write<T extends Row>(value: T) { flag = value; scalar = value; }
function direct<T extends Table>(value: T) { scalar = value; }
"""),
    "default_class_write_records": strict_project("""\
declare class Table<Value = string> { field: Value }
interface Amount { amount: number }
interface Key { key: string }
declare let mixed: Amount | string;
declare let records: Amount | Key;
function write<T extends Table>(value: T) { mixed = value; records = value; }
"""),
    "default_class_write_alias": strict_project("""\
declare class Table<Value = any> { field: Value }
type Row = Table;
declare const first: Row, second: Table;
declare let scalar: string | number;
scalar = first;
scalar = second;
"""),
    "default_class_write_shared_key": strict_project("""\
declare class Table<Value = any> { field: Value }
interface Valid { field: string }
declare let target: string | Valid;
declare let broad: boolean | object;
function write<T extends Table>(value: T) { target = value; broad = value; }
"""),
    "default_class_write_alias_chain": strict_project("""\
declare class Cell<Value = number> { field: Value }
type Alias = Cell;
type Copy = Alias;
declare const value: Copy;
declare let flag: boolean;
flag = value;
"""),
    "default_class_write_after_instance": strict_project("""\
declare class Cell<Value = number> { field: Value }
declare let target: boolean;
function write(value: Cell) {
    if (value instanceof Cell) return;
    target = value;
}
"""),
    "symbol_conversion_substitutions": strict_project("""\
function render(a: symbol, b: string | symbol, c: symbol | number) {
    return `first ${a} and ${b}, finally ${c}`;
}
"""),
    "symbol_conversion_constraint": strict_project("""\
type Key = string | symbol;
function render<T extends Key>(value: T) { return `key=${value}`; }
function convert<T extends symbol>(value: T | string) {
    value + "";
    "" + value;
    +value;
}
"""),
    "symbol_conversion_mixed": strict_project("""\
function convert<T extends string>(value: T | symbol) {
    `${value}`;
    value + "";
    +value;
}
"""),
    "symbol_conversion_explicit": strict_project("""\
declare function tag(parts: TemplateStringsArray, value: unknown): string;
function render(key: symbol, maybe: string | symbol) {
    tag`${key}`;
    String(key);
    key.toString();
    if (typeof maybe === "string") return `${maybe}`;
    return "";
}
"""),
    "symbol_conversion_non_symbol": strict_project("""\
function render<T = symbol>(key: T, a: unknown | symbol, b: any | symbol) {
    return `${key}${a}${b}`;
}
"""),
    "symbol_conversion_alias_union": strict_project("""\
type Loose = any;
type Safe = unknown;
type Key = number | symbol;
function render<T extends Safe | symbol>(a: Loose | symbol, b: symbol | Safe, c: T | string, d: Key | string) {
    return `${a}${b}${c}${d}`;
}
"""),
    "global_nan_equality_comparisons": strict_project("""\
declare const x: number;
if (x === ((NaN))) {}
if (((NaN)) != x) {}
if (NaN == NaN) {}
if (NaN !== NaN) {}
"""),
    "global_nan_equality_return": strict_project("""\
function equal(value: unknown) { return NaN === value; }
function unequal(value: number) { return value != NaN; }
function disjoint(value: string) { return value === NaN; }
"""),
    "global_nan_equality_shadowed": strict_project("""\
function compare(x: number, NaN: number) { return x === NaN; }
const check = (NaN: number) => NaN !== NaN;
namespace Local { const NaN = 1; if (NaN == NaN) {} }
"""),
    "global_nan_equality_wrapped": strict_project("""\
declare const x: number;
if (x === (NaN as number)) {}
if (x != Number.NaN) {}
if (x > NaN) {}
"""),
    "nested_signature_return_union": strict_project("""\
function make(): number | { new <T>(data: T): T } { return undefined; }
function call(): (<U>(value: U) => U) | string { return null; }
"""),
    "nested_signature_return_arrays": strict_project("""\
function fromLiteral(): { new <T>(data: T): T }[] { return undefined; }
function fromArrow(): (new <T>(data: T) => T)[] { return undefined; }
function fromArray(): Array<{ <T>(data: T): T }> { return null; }
"""),
    "nested_signature_return_tuple": strict_project("""\
function tuple(): [new <T>(data: T) => T, number] { return undefined; }
function reversed(): [string, <U>(value: U) => U] { return null; }
function frozen(): readonly [<V>(data: V) => V, number] { return undefined; }
"""),
    "nested_signature_return_valid": strict_project("""\
function maybe(): (<T>(data: T) => T) | undefined { return undefined; }
function nullable(): (new <T>(data: T) => T) | null { return null; }
function list(): Array<{ <T>(data: T): T }> { return []; }
"""),
    "merged_interface_indexes_ambient": strict_project("""\
declare namespace Collections { interface Dict<T> { [key: string]: T } }
declare namespace Collections { interface Dict<T> { [name: string]: T } }
"""),
    "merged_interface_indexes_exported": strict_project("""\
namespace N { export interface Values { readonly [name: number | string]: number } }
namespace N { export interface Values { [index: number]: number } }
"""),
    "merged_interface_indexes_three_parts": strict_project("""\
interface Properties { [name: symbol]: number }
interface Properties { [name: symbol]: number }
interface Properties { [name: symbol]: number }
"""),
    "merged_interface_indexes_separate": strict_project("""\
namespace N { interface Local { [key: string]: number } }
namespace N { interface Local { [key: string]: number } }
declare namespace A { interface Dict { [key: string]: number } }
declare namespace B { interface Dict { [key: string]: number } }
interface Values { [key: string]: number }
interface Values { [index: number]: number }
"""),
    "class_result_union_override": strict_project("""\
class B { read() { return 1; } }
class D extends B { read() { return 1 as string | number; } }
"""),
    "presence_union_optional_branch": strict_project("""\
class A { a?: string }
class B { b?: string }
function set(x: A | B) {
    if ("a" in x) x.a = "a";
    else x.b = "b";
}
"""),
    "presence_union_unlisted": strict_project("""\
class A { a() {} }
class B { b() {} }
function read(x: A | B) {
    if ("other" in x) { x.other; x.a(); x.b(); }
    else { x.a(); x.b(); }
}
"""),
    "presence_union_class_field": strict_project("""\
class A { a!: number }
class B { b!: string }
class Box {
    value!: A | B;
    read() {
        if ("a" in this.value) this.value.b;
        else this.value.a;
    }
}
function read(box: Box) {
    if ("a" in box.value) box.value.b;
    else box.value.a;
}
"""),
    "presence_union_this": strict_project("""\
class C {
    value!: number;
    other?: string;
    read() {
        if (!("value" in this)) this.value;
        if (!("other" in this)) this.other;
    }
}
"""),
    "presence_union_generic": strict_project("""\
function read<T>(x: T) {
    if (x && "key" in x) x.key;
    if (x && typeof x === "object" && "key" in x) x.key;
}
"""),
    "presence_union_combined": strict_project("""\
class A { a!: string }
class B { b!: string }
function check(x: A | B) {
    if ("c" in x && "b" in x) x.b;
    if (!("a" in x) && "b" in x) x.a;
}
"""),
    "presence_union_remaining_instance": strict_project("""\
class A { a?: string }
class B { b?: string }
function read(x: A | B) {
    if (!("a" in x)) {
        if (!(x instanceof A)) x.b;
        if (x instanceof B) x.b;
    }
}
"""),
    "presence_union_field_update": strict_project("""\
class A { a!: number }
class B { b!: string }
class Box {
    value!: A | B;
    read() {
        if ("a" in this.value) {
            this.value = new B();
            this.value.b;
        }
        if ("a" in this.value && this.value instanceof B) this.value.b;
        if ("a" in this.value && "b" in this.value) this.value.b;
    }
}
"""),
    "class_result_union_implementation": strict_project("""\
class B { read() { return 1; } }
class D implements B { read(): number | boolean { return 1; } }
"""),
    "class_result_union_recursive_field": strict_project("""\
class B { next!: B | string; read() { return 1; } }
class D extends B { next!: D | string; read() { return 1 as number | string; } }
class E implements B { next!: string | E; read() { return 1 as string | number; } }
"""),
    "class_result_union_compatible": strict_project("""\
class B { next!: B | string; read(): number | string { return 1; } }
class D extends B { next!: D | string; read() { return 1; } }
class E implements B { next!: string | E; read() { return "ok"; } }
"""),
    "function_property_partial_module": strict_project("""\
declare const enabled: boolean;
function f() {}
f.id = 1;
if (enabled) f.ready = false;
f.ready;
f.id;
if (enabled) f.ready = false; else f.ready = true;
f.ready;
"""),
    "function_property_partial_local": strict_project("""\
function make(flag: boolean) {
    function f() {}
    if (flag) f.tag = "ready";
    f.tag;
    return f;
}
make(false).tag;
"""),
    "function_property_partial_const": strict_project("""\
declare const enabled: boolean;
const g = function() {};
if (enabled) g.id = 1;
const value = g.id;
g.id = 2;
g.id;
"""),
    "function_property_partial_initializers": strict_project("""\
declare const enabled: boolean;
function f() {}
if (enabled) { f.x = 1; f.y = 2; f.z = 3; }
f.x ||= 2;
f.y ??= 3;
f.x;
f.y;
f.z += 1;
f.z;
"""),
    "function_property_partial_and": strict_project("""\
declare const enabled: boolean;
function f() {}
if (enabled) f.x = 1;
f.x &&= f.x;
f.x;
"""),
    "function_property_partial_optional": strict_project("""\
declare const enabled: boolean;
const f = () => {};
if (enabled) f.id = 1;
f.id;
f.id = undefined;
if (enabled) f.ready = true;
function later() { return f.ready; }
{ const f = { ready: false }; f.ready; }
"""),
    "invokable_union_arrow": strict_project("""\
interface Link<T> { (value: T): void }
interface Make { new(): { id: number } }
interface Options<T> { cb?: Link<T> }
export let v: Options<number> | Make | Link<number> = (x: string) => {};
"""),
    "invokable_union_class": strict_project("""\
interface Link<T> { (value: T): void }
interface Make { new(): { id: number } }
interface Options<T> { cb?: Link<T> }
export let v: Link<number> | Make | Options<number> = class { other!: number };
"""),
    "invokable_union_static_only": strict_project("""\
interface Link<T> { (value: T): void }
interface Make { new(): { id: number } }
interface Options<T> { cb?: Link<T> }
export let c: Link<number> | Make | Options<number> = class { static id = 1 };
export let d: Link<number> | Make = class { static id = 1 };
"""),
    "invokable_union_compatible": strict_project("""\
interface Link<T> { (value: T): void }
interface Make { new(): { id: number } }
interface Options<T> { cb?: Link<T> }
export let f: Link<number> | Make | Options<number> = (x: number) => {};
export let c: Link<number> | Make | Options<number> = class { id = 1 };
export let o: Link<number> | Make | Options<number> = class { static cb = (x: number) => {} };
"""),
    "promise_condition_reference": strict_project("""\
declare const p: Promise<number>;
function f() { if (p) {} return p ? 1 : 0; }
"""),
    "promise_condition_call": strict_project("""\
declare function ready(): Promise<boolean>;
function f() { if (ready()) { ready().then(); } }
"""),
    "promise_condition_property": strict_project("""\
declare const o: { pending: Promise<unknown> };
async function f() { if (o.pending) {} if (o.pending) { await o.pending; } }
"""),
    "promise_condition_optional": strict_project("""\
class Job { pending?: Promise<number>; run() { if (this.pending) {} } }
function f(p?: Promise<number>) { if (p) {} }
function g(p: Promise<string> | null) { if (p) {} }
function h(p: Promise<boolean>) { if (!!p) {} if (p) { p.then(); } }
"""),
    "namespace_array_property_derived": strict_project("""\
namespace N {
    interface Item { id: number }
    interface Row extends Item { name: string }
    interface List { items: Item[] }
    class C { read(list: List) { const rows: Row[] = list.items; } }
}
"""),
    "namespace_array_property_optional": strict_project("""\
namespace N {
    interface Item { id: number }
    interface Row extends Item { name?: string }
    interface List { items: Item[] }
    class C { read(list: List) { const rows: Row[] = list.items; } }
}
"""),
    "namespace_array_property_return": strict_project("""\
namespace N {
    interface Result {}
    class C { f(flag: boolean): Result { if (flag) return this.f(false); } }
}
"""),
    "namespace_array_property_return_arity": strict_project("""\
namespace N {
    class Result<T> {}
    class C { f(): Result {} g(): Result<string, number> {} }
}
"""),
    "namespace_array_property_return_default": strict_project("""\
namespace N {
    interface Result<T = string> {}
    class C { f(): Result {} g(): Result<number> {} }
}
"""),
    "namespace_array_property_nullable_return": strict_project("""\
namespace N {
    interface Result {}
    type Optional = Result | undefined;
    class C { f(flag: boolean): Optional { if (flag) return {}; } }
}
"""),
    "intersection_index_arrow_parameters": strict_project("""\
declare function use(arg: { a: (x: number) => void } & { [k: string]: (x: any) => void }): void;
use({ a: x => x.toUpperCase(), b: x => x.toUpperCase() });
"""),
    "intersection_index_arrow_reverse": strict_project("""\
declare function use(arg: { [k: string]: (x: number) => void } & { a: (x: number) => void }): void;
use({ a: x => x.toFixed(), b: x => x.toUpperCase() });
"""),
    "intersection_index_arrow_return": strict_project("""\
declare function use(arg: { [k: string]: () => any } & { a: () => "ok" }): void;
use({ a: () => "ok", b: () => "other" });
use({ a: () => "other" });
"""),
    "intersection_index_arrow_object_return": strict_project("""\
declare function use(arg: { a: () => { tag: "ok" } } & { [k: string]: () => { tag: any } }): void;
use({ a: () => ({ tag: "ok" }), b: () => ({ tag: "other" }) });
use({ a: () => ({ tag: "other" }) });
"""),
    "composed_transform_number": strict_project("""\
class Box<T> { items!: T[]; }
declare function stage<T,U>(f: (x: T) => U): (x: Box<T>) => Box<U>;
declare function chain<A,B,C>(f: (x: Box<A>) => Box<B>, g: (x: Box<B>) => Box<C>): (x: Box<A>) => Box<C>;
chain(stage(x => 123), stage(x => x.toUpperCase()));
"""),
    "composed_transform_string": strict_project("""\
class Box<T> { items!: T[]; }
declare function stage<T,U>(f: (x: T) => U): (x: Box<T>) => Box<U>;
declare function chain<A,B,C>(f: (x: Box<A>) => Box<B>, g: (x: Box<B>) => Box<C>): (x: Box<A>) => Box<C>;
chain(stage(x => "ok"), stage(x => x.toUpperCase()));
"""),
    "composed_transform_explicit": strict_project("""\
class Box<T> { items!: T[]; }
declare function stage<T,U>(f: (x: T) => U): (x: Box<T>) => Box<U>;
declare function chain<A,B,C>(f: (x: Box<A>) => Box<B>, g: (x: Box<B>) => Box<C>): (x: Box<A>) => Box<C>;
chain(stage(x => true), stage((x: any) => x.toUpperCase()));
"""),
    "indexed_field_union_read": strict_project("""\
class A<T> { a() {} }
class B<T> { b() {} }
const isA = <U extends A<number> | B<string>>(value: U): value is Extract<U, A<any>> => value instanceof A;
class Store<T extends { [key: string]: A<number> | B<string> }> {
    private values = {} as T;
    read<K extends keyof T>(key: K) {
        let value = this.values[key];
        value.a();
        if (isA(value)) value.a();
        if (value instanceof A) value.a();
    }
}
"""),
    "indexed_field_union_order": strict_project("""\
class Z<T> { z() {} }
class B<T> { b() {} }
class Store<T extends { [key: string]: Z<number> | B<string> }> {
    private values!: T;
    read<K extends keyof T>(key: K) {
        const value = this.values[key];
        value.b();
    }
}
"""),
    "indexed_field_union_shared": strict_project("""\
class A<T> { common() {} }
class B<T> { common() {} }
class Store<T extends { [key: string]: A<number> | B<string> }> {
    private values!: T;
    read<K extends keyof T>(key: K) {
        let value = this.values[key];
        value.common();
    }
}
"""),
    "indexed_field_union_unrelated_predicate": strict_project("""\
class A { a = 1; }
class B { b = 2; }
declare function ok<T>(a: T): a is T;
function check(x: A | B) {
    if (ok(x)) x.a;
}
"""),
    "proxy_handler_context_forward": strict_project("""\
declare function wrap<F extends Function>(fn: F, message: string, code?: string): F;
function proxy<T extends object>(obj: T): T {
    return new Proxy(obj, {
        set: wrap((target, key, value, receiver) => Reflect.set(target, key, value, receiver), "set"),
        deleteProperty: wrap((target, key) => Reflect.deleteProperty(target, key), "delete", "D"),
        defineProperty: (target, key, desc) => Reflect.defineProperty(target, key, desc),
        setPrototypeOf: (target, proto) => { return Reflect.setPrototypeOf(target, proto); }
    });
}
"""),
    "proxy_handler_context_literal": strict_project("""\
declare const obj: { name: string };
declare function wrap<T>(fn: T): T;
new Proxy(obj, { has: wrap((target, key) => false), preventExtensions: target => true });
"""),
    "proxy_handler_context_erased": strict_project("""\
declare const obj: { name: string };
declare function wrap<T extends Function>(fn: T): any;
new Proxy(obj, { has: wrap((target, key) => Reflect.has(target, key)) });
"""),
    "proxy_handler_context_shadow": strict_project("""\
function proxy(Proxy: new (obj: object, handler: object) => object, input: object) {
    return new Proxy(input, { has: (target, key) => Reflect.has(target, key) });
}
"""),
    "proxy_handler_context_standalone": strict_project("""\
declare function wrap<T extends Function>(fn: T): T;
const has = wrap((target, key) => Reflect.has(target, key));
"""),
    "assignment_guard_boolean_alternatives": strict_project("""\
function check(x: string | number | boolean) {
    let a: number | boolean, b: boolean;
    return typeof x === "string" || ((a = x) ||
        (typeof x === "number" ? x : ((b = x) && x.toString())));
}
"""),
    "assignment_guard_boolean_reverse": strict_project("""\
function check(x: boolean) {
    let a: boolean, b: boolean;
    return (a = x) && ((b = x) || x.toString());
}
"""),
    "assignment_guard_boolean_survivor": strict_project("""\
function check(x: boolean | string, other: boolean) {
    let a: boolean | string, b: boolean | string;
    (a = x) || ((b = x) && x.toString());
    (a = x) || ((x = other) && x.toString());
}
"""),
    "assignment_guard_boolean_intervening_write": strict_project("""\
declare function ok(value: boolean): boolean;
function check(x: boolean, other: boolean) {
    if (x && ok(x = other) && !x) x.toString();
    if (x && !(x = false) && !x) x.toString();
    if (x !== false && ok(x = false) && !x) x.toString();
    if (x !== false && ok(other || (x = other)) && !x) x.toString();
}
"""),
    "assignment_guard_boolean_unrelated_write": strict_project("""\
declare function ok(value: boolean): boolean;
function check(x: boolean, value: string | number) {
    let other: boolean;
    if (x && ok(other = true)) { const yes: true = x; }
    const text = typeof value === "string";
    if (text && ok(other = true)) value.toLowerCase();
}
"""),
    "assignment_guard_boolean_relaxed": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"strictNullChecks":false},"files":["main.ts"]}',
            "main.ts": """\
function check(x: boolean) {
    let a: boolean, b: boolean;
    return (a = x) || ((b = x) && x.toString());
}
""",
        },
    ),
    "switch_class_base_read": strict_project("""\
class Base { base = ""; }
class A extends Base { a = 1; }
function check(x: Base) {
    switch (true) {
        case x instanceof A: x.a;
        default: x.base;
    }
}
"""),
    "switch_class_default_fallthrough": strict_project("""\
class Base { base = ""; }
class A extends Base { a = 1; }
class B extends Base { b = 2; }
function check(x: A | B) {
    switch (true) {
        case x instanceof A: break;
        case x instanceof B: x.b;
        default: const n: never = x;
    }
}
"""),
    "switch_class_prior_return": strict_project("""\
class Base { base = ""; }
class A extends Base { a = 1; }
class B extends Base { b = 2; }
function check(x: A | B) {
    if (x instanceof B) return;
    switch (true) {
        case x instanceof A: break;
        case x instanceof B: x.b;
        default: const n: never = x;
    }
}
"""),
    "switch_class_repeated_test": strict_project("""\
class Base { base = ""; }
class A extends Base { a = 1; }
class B extends Base { b = 2; }
function check(x: A | B) {
    if (x instanceof B) return;
    switch (true) {
        case x instanceof B: x.b; break;
        case x instanceof A: x.a; break;
    }
}
"""),
    "switch_class_default_break": strict_project("""\
class A { a = 1; }
class B { b = 2; }
function check(x: A | B) {
    switch (true) {
        case x instanceof A: break;
        case x instanceof B: break;
        default: const n: never = x;
    }
}
"""),
    "switch_class_reassigned": strict_project("""\
class Base { base = ""; }
class A extends Base { a = 1; }
function check(x: Base) {
    switch (true) {
        case x instanceof A: x = new Base(); x.a;
    }
}
"""),
    "switch_true_return_repeated": strict_project("""\
type Shape = { kind: "circle", radius: number } | { kind: "square", side: number };
function check(shape: Shape) {
    switch (true) {
        case shape.kind === "circle": return shape.radius;
        case shape.kind === "circle":
    }
    if (shape.kind === "circle") return shape.radius;
    return shape.side;
}
"""),
    "switch_true_return_single": strict_project("""\
type EventKind = { tag: "start", time: number } | { tag: "stop" };
function check(e: EventKind) {
    switch (true) { case "start" === e.tag: throw e.time; }
    if (e.tag === "start") e.time;
}
"""),
    "switch_true_return_break": strict_project("""\
type Data = { tag: "ok", text: string } | { tag: "error" };
function check(d: Data, flag: boolean) {
    switch (true) { case d.tag === "ok": if (flag) break; return; }
    if (d.tag === "ok") d.text;
}
"""),
    "switch_true_return_write": strict_project("""\
type Data = { tag: "ok", text: string } | { tag: "error" };
function check(d: Data, other: Data) {
    switch (true) { case d.tag === "ok": return; }
    d = other;
    if (d.tag === "ok") d.text;
}
"""),
    "switch_true_return_multiple_tags": strict_project("""\
type Data = { tag: "a" | "b", text: string } | { tag: "c" };
function check(d: Data) {
    switch (true) { case d.tag === "a": return; }
    if (d.tag === "a") d.text;
}
"""),
    "catch_annotation_alias_chain": strict_project("""\
type Value = Inner;
type Inner = any;
try {} catch (e: Value) { e.message; }
try {} catch ({ message }: Value) { message.trim(); }
"""),
    "catch_annotation_alias_unknown": strict_project("""\
type Failure = unknown;
try {} catch (e: Failure) { e.message; }
try {} catch ({ message }: Failure) {}
try {} catch ([first]: Failure) {}
try {} catch ({ ...rest }: Failure) {}
"""),
    "catch_annotation_alias_shadow": strict_project("""\
type Value = any;
function check() {
    type Value = (unknown);
    try {} catch (e: (Value)) { e.message; }
}
try {} catch (e: Value) { e.message; }
"""),
    "catch_annotation_alias_invalid": strict_project("""\
type Failure = Error;
type Empty = {};
try {} catch (e: Failure) {}
try {} catch ({ message }: Empty) {}
"""),
    "tag_union_equality_multi": strict_project("""\
type Message = { kind: "A", data: string } | { kind: "B" | "C", size: number } | { kind: "D" };
function check(m: Message) {
    if (m.kind === "C") {}
    if (m.kind === "X") {}
    if ("Y" !== m["kind"]) {}
}
"""),
    "tag_union_equality_exclusions": strict_project("""\
type Message = { kind: "A" | "B" } | { kind: "B" | "C" };
function check(m: Message) {
    if (m.kind === "A") return;
    if (m.kind === "B") {}
    if ("X" === m.kind) {}
}
"""),
    "tag_union_equality_named": strict_project("""\
interface Start { tag: "open" }
interface End { tag: "closed" | "done" }
type Status = Start | End;
function check(s: Status) {
    if (s.tag === "ready") {}
    if (s.tag === "done") {}
}
"""),
    "tag_union_equality_wide": strict_project("""\
type Message = { kind: string } | { kind: "B" };
function check(m: Message, key: string) {
    if (m.kind === "other") {}
    if (m.kind === key) {}
}
"""),
    "const_property_equality_directives": strict_project("""\
// @ts-expect-error
(({ enabled: true } as const).enabled === false);
(({ enabled: true } as const).enabled === false);
// @ts-expect-error
(({ enabled: true } as const).enabled === true);
"""),
    "const_property_equality_brackets": strict_project("""\
const config = { mode: "light", count: 2 } as const;
config["mode"] !== "dark";
2 == config.count;
3 != config["count"];
"light" === config.mode;
"""),
    "const_property_equality_frozen": strict_project("""\
const fixed = Object.freeze({ ready: true });
const mutable = { ready: true };
const wide: { ready: boolean } = { ready: true } as const;
false === fixed.ready;
false === mutable.ready;
false === wide.ready;
"""),
    "enum_discriminant_flow_module": strict_project("""\
const enum Status { Active = "open", Finished = "closed" }
type Job = Active | Finished;
interface BaseJob { status: Job["status"] }
interface Active extends BaseJob { status: Status.Active; tasks: string[] }
interface Finished extends BaseJob { status: Status.Finished; summary: string }
let job!: Job;
if (job.status === "open") {
    job.tasks.slice();
} else {
    job.summary.slice();
}
"""),
    "enum_discriminant_flow_reverse": strict_project("""\
enum Action { Add = "insert", Remove = "delete" }
interface Insert { kind: Action.Add; value: string }
interface Delete { kind: Action.Remove; key: string }
type Operation = Insert | Delete;
function check(op: Operation) {
    if (op.kind !== "delete") {
        op.value;
        op.key;
    } else {
        op.key;
        op.value;
    }
}
"""),
    "enum_discriminant_flow_duplicate": strict_project("""\
enum Tag { Left = "shared", Right = "shared" }
interface Left { kind: Tag.Left; a: string }
interface Right { kind: Tag.Right; b: string }
type Choice = Left | Right;
let choice!: Choice;
if (choice.kind === "shared") choice.a;
else choice.b;
"""),
    "enum_discriminant_flow_write": strict_project("""\
enum Tag { Left = "alpha", Right = "beta" }
interface Left { kind: Tag.Left; a: string }
interface Right { kind: Tag.Right; b: string }
type Choice = Left | Right;
let choice!: Choice;
declare const source: Choice;
if (choice.kind === "alpha") {
    choice.a;
    choice = source;
    choice.a;
}
"""),
    "enum_discriminant_flow_ambient": strict_project("""\
enum Tag { Left = "alpha", Right = "beta" }
interface Left { kind: Tag.Left; a: string }
interface Right { kind: Tag.Right; b: string }
type Choice = Left | Right;
declare let choice: Choice;
if (choice["kind"] === "alpha") {
    choice.a;
    choice.b;
} else {
    choice.b;
    choice.a;
}
"""),
    "decorator_early_legacy_reads": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"experimentalDecorators":true},"files":["main.ts"]}',
            "main.ts": """\
@decorate(Color.Red)
class Early {
    @decorate(Color.Red) value = 0;
    @decorate(Color.Blue) static count = 0;
    @decorate(Color.Red) run(@decorate(Color.Blue) x: number) {}
}
enum Color { Red, Blue }
const decorate = (...args: any[]): any => {};
@decorate(Color.Red)
class Later { @decorate(Color.Blue) value = 0; }
""",
        },
    ),
    "decorator_early_typed_factory": strict_project("""\
export {};
@factory(Kind.First)
class Example {
    @factory(Kind.First) item = 0;
    @factory(Kind.First) method() {}
}
const factory: (...args: any[]) => any = (...args: any[]) => {};
enum Kind { First }
"""),
    "decorator_early_field_paths": strict_project("""\
function decorate(...args: any[]): any {}
@decorate(settings.level)
class Example {
    @decorate(settings.level) value = 0;
    @decorate(Kind["First"]) other = 1;
    @decorate(() => Kind.First) deferred = 2;
}
const settings = { level: 1 };
enum Kind { First }
"""),
    "decorator_early_function_expression": strict_project("""\
@factory()
class Example {
    @factory() method() {}
}
const factory = function(...args: any[]): any {};
"""),
    "early_decorator_and_computed_class_reads": strict_project("""\
declare const dec: any;
@dec(Immediate) class Immediate {}
@dec(() => Delayed) class Delayed {}
class Example {
    @dec((() => Example)()) method() {}
    @dec(() => Example) static field = 1;
}
function nested() { @dec(Local) class Local {} }
const Expr = class Named { static key = 1; [Named.key]() {} };
"""),
    "early_namespace_class_reads": strict_project("""\
class Derived extends Later.Base {}
const direct = Later.Base;
const make = () => new Later.Base();
const early = new Later.Base();
class Holder {
    static value = Later.Base;
    instance = Later.Base;
}
namespace Later { export class Base {} }
Later.Base();
new Later.Base();
"""),
    "constructor_array_parameters": strict_project("""\
class Numeric { constructor(value = 0) {} }
class List { constructor(entries: number[]) {} }
class Empty {}
const optional: new (x?: string) => Numeric = Numeric;
const element: new (x: string[]) => List = List;
const frozen: new (x: readonly number[]) => List = List;
const valid: new (x: number[]) => List = List;
const validDefault: new () => Numeric = Numeric;
const wrongResult: new () => string[] = Empty;
"""),
    "class_static_assignments": strict_project("""\
class Base { static kind = 1; static label = ""; }
class Inherited extends Base {}
class Unrelated { static kind = true; static label = ""; }
class Missing { kind = 1; label = ""; }
class Hidden { private static kind = 1; static label = ""; }
const valid: typeof Base = Inherited;
const invalid: typeof Base = Unrelated;
const absent: typeof Base = Missing;
const restricted: typeof Base = Hidden;
const instance: new () => Base = Missing;
declare function consume(t: typeof Base): void;
consume(Missing);
consume(Unrelated);
"""),
    "class_constructor_assignments": strict_project("""\
abstract class Base {}
class Concrete extends Base { constructor(value: number) { super(); } }
class Derived extends Concrete {}
class Hidden { private constructor() {} }
class Named { name = "test"; }
type Factory = new () => Base;
const tooFew: Factory = Concrete;
const inherited: { new(): Base } = Derived;
const query: typeof Base = Concrete;
const invalid: new (label: string) => Base = Concrete;
const optional: new (value?: number) => Base = Concrete;
const rest: new (...args: string[]) => Base = Concrete;
const abstractCtor: Factory = Base;
const privateCtor: Factory = Hidden;
const missing: new (n: number) => Named = Concrete;
const primitive: new () => number = Named;
const valid: new (n: number) => Base = Derived;
const validAbstract: abstract new () => Base = Base;
declare function make(factory: new () => Base): Base;
make(Concrete);
make(Named);
"""),
    "missing_constructor_before_type_arguments": strict_project("""\
class Box<T> {}
new Box<number>();
new (<any>Box)();
new <Box<number>>Box;
new <number>();
"""),
    "function_value_assignment_targets": strict_project("""\
function work() {}
const items: ArrayLike<number> = work;
const list: string[] = work;
const record: Record<string, unknown> = work;
const allowed: Record<string, any> = work;
const structural: { length: number } = work;
const weak: { id?: string } = work;
declare let callback: () => void;
const tuple: [string] = callback;
declare function consume(items: ArrayLike<number>): void;
consume(work);
interface Dog { barkable: true }
declare function getDog(): Dog;
const dog: Dog = getDog;
const uncalled: number = () => 1;
const union: string | number = () => 1;
const rest: [...number[]] = work;
const identity: number[] = x => x;
let numberValue: number;
numberValue = work;
"""),
    "missing_library_methods": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2015"},"files":["main.ts"]}',
            "main.ts": """\
[1, "x"].at(0);
[1].findLast(value => value === 1);
new Uint8Array(2).findLastIndex(value => value === 0);
new Int8Array();
new Int16Array(1, 2, 3, 4);
Object.entries({});
const label = "start";
label.padEnd(10);
const fixed = [1, 2] as const;
fixed.at(0);
class Local { at(index: number) { return index; } }
new Local().at(1);
""",
        },
    ),
    "generic_string_receivers": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "box.ts": """\
interface Box<T> { nested: { payload: T }; take(): T }
export declare const text: Box<string>, maybe: Box<string | null>, opaque: Box<any>;
export declare const rows: Box<readonly { text: string }[]>;
""",
            "main.ts": """\
import { text, maybe, opaque, rows } from "./box";
text.nested.payload.split(",").map(part => part.missing);
text.take().split(",").map(part => part.trim());
maybe.nested.payload?.split(",").map(part => part.missing);
rows.nested.payload[0].text.split(",").filter(part => part.length);
opaque.nested.payload.split(",").map(part => part.missing);
""",
        },
    ),
    "generic_callable_properties": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts"]}',
            "service.ts": """\
type Procedure = (...args: any[]) => any;
type Constructor = new (...args: any[]) => any;
export declare function wrap<T extends Procedure | Constructor = Procedure>(fn?: T): T;
export declare function listen<T extends (text: string) => void>(fn: T): T;
export declare function free<T>(fn: T): T;
export interface Tools {
    wrap: typeof wrap;
    listen: typeof listen;
    free: typeof free;
    inline: <T extends Procedure = Procedure>(fn?: T) => T;
    method<T extends Procedure = Procedure>(fn?: T): T;
}
export declare const tools: Tools;
""",
            "main.ts": """\
import { listen, tools, wrap } from "./service";
listen(text => text.missing);
tools.listen(text => text.missing);
tools.free(missing => missing);
wrap((a, b) => a + b);
tools.wrap(a => a.foo());
tools.wrap<(name: string) => string>(name => name.missing);
tools.inline<(count: number) => number>(count => count.missing);
tools.method<(done: boolean) => boolean>(done => done.missing);
""",
        },
    ),
    "generator_resume_context": strict_project("""\
declare function take<T>(v: T): void;
function* build() {
    const untyped = yield 1;
    const typed: number = yield 2;
    let assigned = 0;
    assigned = yield;
    yield, take(1);
    void (yield);
    take(yield);
    take<string>(yield);
    class Inside { [yield 1] = yield 2; }
    return yield 3;
}
"""),
    "computed_class_field_forms": strict_project("""\
declare const obj: any, key: number;
declare function getKey(): "literal";
class Forms {
    [obj.name] = 1;
    [obj["name"]] = 2;
    [getKey()] = 3;
    [(key)] = 4;
    [-1] = 5;
    [-key] = 6;
    [`field${key}`] = 7;
    [getKey()]() {}
}
function* build(): Generator<number> {
    class Inside { [yield 1] = yield 2; }
}
class Parent { x = 1; }
class Hidden extends Parent { declare private x: number; }
"""),
    "defined_fields_overwrite_base": strict_project("""\
class Base<T> { data!: T; }
class Derived extends Base<string> { data!: string; }
class Parent { constructor(public value: number) {} }
class Child extends Parent { override value: number; }
class Refined extends Parent { declare value: number; }
class Assigned extends Parent {
    value: number;
    constructor() { super(1); this.value = 2; }
}
class Conditional extends Parent {
    value: number;
    constructor(flag: boolean) { super(1); if (flag) this.value = 2; }
}
"""),
    "uncalled_member_conditions": strict_project("""\
interface Reader<T> { read(): T; close?(): void }
declare const resource: { reader: Reader<number> };
if (resource.reader.read) {}
if (resource.reader.close) {}
if (resource.reader.read) { resource.reader.read(); }
declare const enabled: boolean;
const clock = enabled && window.performance;
if (clock && clock.measure && clock.mark) { clock.mark("start"); }
if (window.console.error && window.console.table) {}
function shadow(console: { log?(): void }) { if (console.log) {} }
"""),
    "uncalled_function_conditions": strict_project("""\
function run(required: () => boolean, optional?: () => boolean) {
    if (required) {}
    if (optional) {}
    if (required && required()) {}
    if (required || required()) {}
    if (required) { [1].map(required => required); }
    if (required) { [1].map(() => required()); }
    return required ? 1 : 0;
}
interface Service { check(): boolean; reset?(): void }
declare const service: Service;
if (service.check) {}
if (service.reset) {}
service.check && service.check();
function render({ onClick, onFocus }: { onClick?: () => void; onFocus: () => void }) {
    if (onClick) {}
    if (onFocus) {}
}
let action = () => 1;
action || action();
function test() {}
test && console.log(1);
if (test) {} else { test(); }
"""),
    "class_modifier_order": strict_project("""\
abstract class Parent {
    value = 0;
    field = 0;
    abstract read(): void;
    async write() {}
}
abstract class Child extends Parent {
    override public value = 1;
    override declare field: number;
    override abstract read(): void;
    async override write() {}
    abstract protected update(): void;
    constructor(readonly public x: number) { super(); }
}
"""),
    "class_primitive_targets": strict_project("""\
@((target, context) => {
    const wrong: number = target;
    const count: number = target.count;
})
class Item { static count = 1; }
let item = new Item();
const prototype: string = Item.prototype;
const wrong: number = Item;
let title: string;
title = item;
function takesNumber(n: number = 0) {}
takesNumber(Item);
takesNumber(new Item());
function getTitle(): string { return Item; }
class Box {
    constructor(value: string);
    constructor(value: number);
    constructor(value: Item);
    constructor(value: unknown) {}
}
new Box(item);
"""),
    "decorator_callback_context": strict_project("""\
@((target, context) => {
    const name: string = context.name;
    context.name.length;
})
class Decorated {
    @((target, context) => {
        const value: number = target;
        const kind: number = context.kind;
        const isPrivate: string = context.private;
        const isStatic: boolean = context.static;
        target.value;
    })
    field = 1;
    @((target, { name }) => {}) method() {}
    @((target, context) => {}) accessor count = 1;
}
"""),
    "nullish_receiver_literals": strict_project("""\
null.value;
undefined.value;
(null).value;
(undefined).value;
[undefined].map(item => item.value);
"""),
    "decorator_this_parameter": strict_project("""\
declare const dec: any;
function f( @dec this: number) {}
class C { method(@dec value: number,   @dec this: C) {} }
function g(public this: string) {}
"""),
    "decorator_missing_declaration": strict_project("""\
declare const dec: any;
@dec()
await 1;
@dec
"""),
    "decorator_in_enum": strict_project("""\
declare const dec: any;
enum E {
    @dec A
}
"""),
    "invalid_unicode_in_enum": strict_project("enum E { ¬"),
    "namespace_reserved_segments": strict_project("""\
declare namespace api.debugger {}
declare namespace api.class {}
declare namespace debugger {}
namespace void {}
"""),
    "namespace_keyword_expressions": strict_project("""\
var namespace: number;
var n: string;
namespace
n
{ }
let module = 10;
module in {}
"""),
    "decorator_namespace": strict_project("""\
declare const dec: any;
@dec namespace A.B {}
@dec module C.D {}
declare module "external" {}
"""),
    "decorator_accessor_pair": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"experimentalDecorators":true},"files":["main.ts"]}',
            "main.ts": """\
declare const dec: any;
class A {
    @dec get x() { return 1; }
    @dec set x(value: number) {}
    @dec static set y(value: number) {}
    @dec static get y() { return 1; }
    @dec get y() { return 1; }
}
""",
        },
    ),
    "decorator_after_modifier": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"experimentalDecorators":true},"files":["main.ts"]}',
            "main.ts": "class C { public @dec get value() { return 1; } static @dec method() {} }\n",
        },
    ),
    "parameter_property_patterns": strict_project("""\
class Pair {
    constructor(public [a, b]: [number, number], readonly {x}: {x: string}) {}
}
class Names { constructor(private ...items: string[]) {} }
function bad(public [x]: number[]) {}
function defaults(x?: number = 1, ...args: string[] = []) {}
function order(x?: number, y: string) {}
function invalidRest(...items: string[] = []) {}
const arrow = (n?: number = 1) => n;
const rest = (...items: string[], n: number) => n;
"""),
    "worker_library_globals": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"lib":["es2020","webworker","webworker.iterable"]},"files":["main.ts"]}',
            "main.ts": """\
importScripts("worker.js");
let task: Worker;
for (const pair of new FormData()) { pair.length; }
const invalid: number = name;
window;
document;
""",
        },
    ),
    "computed_key_script_flow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true},"files":["main.ts","module.ts"]}',
            **{
                filename: """\
let key: string;
class Test {
    [key]() {}
    static current = key;
    static { key; }
    [missing]() {}
}
const methods = { [key]() {}, get [key + "x"]() { return 1; } };
const values = { [key]: 1 };
function local() { let inner: string; return { [inner]() {} }; }
""" + suffix
                for filename, suffix in (("main.ts", ""), ("module.ts", "export {};\n"))
            },
        },
    ),
    "optional_receiver_positive_guards": strict_project("""\
function guards(a?: { value: unknown }) {
    if (a?.value instanceof Date) return a.value;
    if (Array.isArray(a?.value)) return a.value.map(x => x);
    const present = a !== undefined;
    if (present) return a.value;
    return a.value;
}
function changed(a?: { value: unknown }) {
    const present = a !== undefined;
    a = undefined;
    if (present) return a.value;
}
function equality(a: { value: object } | undefined, b: object, c?: object) {
    const other = {};
    if (a?.value === b) return a.value;
    if (a?.value === other) return a.value;
    if (a?.value === c) return a.value;
}
function compare(a?: { value: string }) {
    if (a?.value === String(1)) return a.value;
}
"""),
    "variable_declaration_identity": strict_project("""\
var Symbol: { iterator: string };
var Date: any;
var x: typeof undefined; var x: any;
var y = ""; var y;
namespace Nested {
    var x: any; var x = 2;
    var y = ""; var y;
}
var same: any; var same;
"""),
    "receiver_type_queries": strict_project("""\
class Example {
    x = 1;
    label: string = "ok";
    method(value: typeof this.x, text: typeof this.label) {
        const wrong: string = value;
        const invalid: boolean = text;
    }
    absent(value: typeof this.missing) {}
}
function named(this: {v: string}, x: typeof this.v) { const n: number = x; }
function implicit(x: typeof this) { return x; }
"""),
    "function_signature_assignments": strict_project("""\
declare let f: (x: string, n?: number) => void;
declare let g: (x: string, b?: boolean) => void;
declare let h: () => void;
f = g;
h = f;
f = h;
declare const source: () => number;
const bad: () => string = source;
const nonCallable: () => boolean = "no";
function mixed<T>(a: (x: T) => void, b: (y: number) => void) {
    a = b;
    b = a;
}
"""),
    "overload_implementation_types": strict_project("""\
function f(n: number): number;
function f(n: string): string;
function f(n: boolean): boolean;
function f(n: number): number { return n; }
function result(): number;
function result(): string { return ""; }
function takes(x: {a: number}): void;
function takes(x: {a: string}) {}
function pair(x: string): void;
function pair(x: string, y: number) {}
function strict(x: string | number): void;
function strict(x: string) {}
function good(x: number): string;
function good(x: string): number;
function good(x: number | string): number | string { return x; }
"""),
    "overload_implementation_bivariant": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"strictFunctionTypes":false},"files":["main.ts"]}',
            "main.ts": """\
function f(x: string | number): void;
function f(x: string) {}
function g(x: string): void;
function g(x: number) {}
""",
        },
    ),
    "local_overload_literal_arguments": strict_project("""\
function pick(items: {a: number}[]): number;
function pick(items: {a: string}[]): string;
function pick(items: any): any { return items[0].a; }
const valid: string = pick([{a:"x"}]);
const invalid: number = pick([{a:"x"}]);
pick([{a:true}]);
function keyed(o: {tag:"left"}): number;
function keyed(o: {tag:"right"}): string;
function keyed(o: any): any { return o.tag; }
const wrong: number = keyed({tag:"right"});
keyed({tag:"other"});
declare function convert(value: string): number;
declare function convert(value: number): string;
convert(true);
declare function join(value: string): string;
declare function join(value: number, precision: number): string;
join(1, "bad");
"""),
    "invalid_declarations_in_blocks_and_loops": strict_project("""\
export {};
var;
let;
const;
{ export var x = 1; declare var y = 2; declare function f() {} }
declare const ok = -3;
declare const invalid = {};
declare const annotated: number = 1;
for (var of items) { inside; }
for (var in missing) {}
for (let; false;) {}
for (var of of [1]) {}
after;
"""),
    "invalid_write_targets": strict_project("""\
declare function read(): number;
declare const obj: {count: number};
1 >>>= 2;
read() = 1;
++read();
1--;
++false;
"text"++;
++[0];
obj?.count++;
obj?.count = 1;
obj.count++;
"""),
    "config_metadata_and_declaration_dependencies": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"experimentalDecorators":false,"declarationMap":true,'
                             '"declaration":false,"emitDecoratorMetadata":true},"files":["main.ts"]}',
            "main.ts": 'const bad: string = 1;\n',
        },
    ),
    "config_composite_declaration_dependency": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "base.json": '{"compilerOptions":{"composite":true,"declarationMap":true}}',
            "tsconfig.json": '{"extends":"./base.json","compilerOptions":{"declaration":false},"files":["main.ts"]}',
            "main.ts": 'export const value = 1;\n',
        },
    ),
    "class_static_contracts": strict_project("""\
class Base { static nameOf() { return "base"; } static rank = 1 }
class Property extends Base { static nameOf = 1 }
class Method extends Base { static nameOf() { return 1; } }
class Getter extends Base { static get rank() { return ""; } }
class Optional extends Base { static rank?: number }
class Correct extends Base { static rank = 2 }
"""),
    "class_private_origins": strict_project("""\
class Base { private x = 1 }
class Left extends Base {}
class Right extends Base {}
class Other { private x = 1 }
class Visible { x = 1 }
const shared: Left = new Right();
const distinct: Left = new Other();
const hidden: Visible = new Other();
const exposed: Base = new Visible();
declare const items: Other[];
const list: Base[] = items;
const constructed: Base[] = new Array<Other>();
declare function consume(input: Base): void;
consume(new Other());
"""),
    "class_private_identifiers": strict_project("""\
class First { #key = 1 }
class Second { #key = 1 }
class Derived extends First { #key = 1 }
const inherited: First = new Derived();
const separate: First = new Second();
"""),
    "class_protected_origins": strict_project("""\
class Base { protected x = 1 }
class Derived extends Base {}
class Other { protected x = 1 }
class Public { x = 1 }
const inherited: Base = new Derived();
const unrelated: Derived = new Other();
const exposed: Public = new Other();
const hidden: Base = new Public();
"""),
    "class_visibility_inheritance": strict_project("""\
class Base { private x = 1 }
class Own extends Base { private x = 1 }
class Visible extends Base { x = 2 }
class Different extends Base { private x = "" }
class Contract implements Base { private x = 1 }
class StaticBase { static x = 1 }
class StaticDerived extends StaticBase { private static x = 1 }
class Param { constructor(private x: number) {} }
const distinct: Param = new Base();
"""),
    "class_and_array_assignment_compatibility": strict_project("""\
class Base { x = 1 }
class Detail extends Base { label = ""; rank = 0; extra?: boolean }
class Same { x = 2; label = "ok"; rank = 1 }
declare const source: Base;
declare const items: Base[];
declare function consume(value: Detail): void;
declare function consumeAll(values: Detail[]): void;
let one: Detail = new Base();
one = source;
consume(source);
consume(new Same());
const many: readonly Detail[] = items;
consumeAll(items);
const good: Base = new Detail();
class Other { x = "no" }
class Unrelated { id = "unrelated" }
declare const others: Other[];
const badField: Base = new Other();
const badFields: Base[] = others;
const missingInherited: Detail = new Unrelated();
declare const make: { new(kind: "detail"): Detail; new(kind: string): Base; };
const selected: Detail = new make("detail");
"""),
    "array_assignment_compatibility": strict_project("""\
declare const frozen: readonly string[];
declare const mixed: (number | string)[];
declare function numbers(xs: number[]): void;
const words = ["one", "two"];
let items: Array<number> = words;
items = frozen;
numbers(frozen);
numbers(words);
numbers(["wrong"]);
numbers(1);
const scalar: number = words;
const wide: readonly (string | number)[] = words;
const narrow: string[] = mixed;
function read(xs: string[]): ReadonlyArray<number> { return xs; }
"""),
    "optional_constructor_chain": strict_project("""\
new Foo?.bar();
new A.B<T>?.();
new (C)?.[key]();
new Foo()?.bar();
new (Foo?.bar)();
"""),
    "recover_object_members": strict_project("""\
const obj = { method() {}; a: 1; get value() { return 2; }; };
const invalid = { "text", 12, [key], false };
const malformed = { get x, set y, a.b.c(1), a[0] };
const indexer = { private [key: string]: number; };
const { while } = { while: 1 };
"""),
    "namespace_spelling_suggestions": strict_project("""\
namespace M { export interface P {} }
namespace Container { namespace Inner {} let nested: inner.P; }
let m = 1;
let wrong: m.P;
let inaccessible: inner.P;
let unrelated: Missing.P;
import Alias = container.P;
"""),
    "namespace_type_and_value_uses": strict_project("""\
namespace Types { export interface Item { id: number } }
namespace Values { export const id = 1; }
import Alias = Values;
let wrong: Types;
let alsoWrong: Alias;
type Missing = typeof Types;
type Valid = typeof Values;
let item: Types.Item;
namespace Merged {}
namespace Merged { export const foo = 1; }
type Combined = typeof Merged;
namespace Nested { export namespace Inner {} type Invalid = Inner; }
"""),
    "map_insert_library": strict_project("""\
declare const map: Map<string, number>;
map.getOrInsert("a", 1);
map.getOrInsertComputed("b", () => 2);
"""),
    "map_insert_older_library": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2025"},"files":["main.ts"]}',
            "main.ts": 'declare const m: Map<string, number>; m.getOrInsert("key", 1);\n',
        },
    ),
    "map_insert_signatures": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
declare const map: Map<string, number>;
declare const weak: WeakMap<object, number>;
declare const view: ReadonlyMap<string, number>;
const ok: number = map.getOrInsert("a", 1);
const wrong: string = map.getOrInsertComputed("b", key => key.length);
map.getOrInsert("a");
map.getOrInsert("a", () => 1);
map.getOrInsert(1, "wrong");
map.getOrInsertComputed("a", 1);
map.getOrInsertComputed("a", key => key);
map.getOrInsertComputed("a", () => { return true; });
map.getOrInsertComputed("a", (key: number) => 1);
map.getOrInsertComputed("a", (one, two) => 1);
weak.getOrInsert({}, "text");
weak.getOrInsertComputed({}, () => false);
weak.getOrInsertComputed({}, key => { const wrong: number = key; return 1; });
view.getOrInsert("a", 1);
view.getOrInsertComputed("a", () => 1);
""",
        },
    ),
    "using_named_of": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"esnext","lib":["esnext"]},"files":["main.ts"]}',
            "main.ts": """\
for (using of = null;;) break;
for (using of: null = null;;) break;
for (using of;;) break;
""",
        },
    ),
    "empty_element_access": strict_project("""\
const a = new C[]();
const b = a[  ][];
a?.[/* missing */];
const c: number[] = [];
for (using of of []) {}
"""),
    "field_accessor_overrides": strict_project("""\
class A { x = 1; }
class B extends A {}
class C extends B {
    get x() { return 2; }
    set x(value: number) {}
}
class D extends C { constructor(public x: number) { super(); } }
class E extends C { x = "bad"; }
class F<T> { y = ""; }
class G extends F<number> { get y() { return ""; } }
abstract class H { abstract get x(): number; }
class Valid extends H { x = 1; }
class Static extends A { static get x() { return 1; } }
"""),
    "downlevel_constructor_shadow": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"es2017","useDefineForClassFields":true},"files":["main.ts"]}',
            "main.ts": """\
const x = 42, y = 1, z = 2;
class C {
    field: string = x;
    capture = () => y;
    local = () => { const x = 1; return x; };
    param = (x: string) => x;
    static valid = x;
    valid = z;
    constructor(x: string) {
        { var y = 0; let z = 1; }
    }
}
class D {
    value = item;
    invalid!: typeof item;
    valid!: typeof this.item;
    constructor(public item: number) {}
}
""",
        },
    ),
    "native_constructor_scope": strict_project("""\
const x = 42;
class C { field: string = x; constructor(x: string) {} }
"""),
    "jump_boundaries": strict_project("""\
break;
continue;
switch (1) { default: continue; }
while (true) { const invalid = () => { break; continue; }; break; }
function nested() { break; continue; }
class C { static { break; continue; } }
"""),
    "interface_predicate_union_arrays": strict_project("""\
interface Ok<T> { readonly _tag: 'Ok'; readonly rows: T[] }
interface Bad<T> { readonly _tag: 'Bad'; readonly issues: { readonly reasons: T[] } }
type Result<T> = Ok<T> | Bad<T>;
declare const success: <T>(result:Result<T>)=> result is Ok<T>;
declare function isOk<T>(result:Result<T>): result is Ok<T>;
function read(r:Result<number>) {
    if (success(r)) {
        r.rows.map(x => { const bad: string = x; });
        return;
    }
    r.issues.reasons.map(x => { const wrong: string = x; });
}
function second(r:Result<string>) {
    if (!isOk(r)) return;
    r.rows.map(x => { const bad: number = x; });
}
function opaque(r:any) {
    if (success(r)) return;
    r.issues.reasons.map(x => x);
}
"""),
    "tuple_index_types": strict_project("""\
type Pair = [string, number];
type Valid = Pair[0 | 1];
type Widened = Pair[3 | number];
type Invalid = Pair[3 | -1 | 2 | "3"];
type Fraction = [string, number][1.5];
type Missing = Pair["01"];
type Negative = [string, number][-1];
type Open = [number, ...string[]][4];
enum A { One }
enum B { Two }
declare const values: [A, B];
values[2];
"""),
    "nested_tuple_bounds": strict_project("""\
class C {}
class D {}
declare const pair: [C, D];
pair[2];
declare const fns: [(x: number) => string, (x: number) => number];
fns[2];
declare const labeled: [key: string, value?: number];
labeled[2];
declare const row: [number | string, [string, number]];
row[2];
const [key, [x, y, extra]] = row;
const [[a, b], c] = [[1]];
const [[[d]], [[e]]] = [[[]], [[]]];
const [[f, g]]: number[][] = [[1]];
"""),
    "destructuring_array_element_writes": strict_project("""\
declare const values: number[];
let text: string, count: number, tail: number[];
[text] = values;
[text] = [] as number[];
[text] = [...values];
[count, ...tail] = values;
[text = "ok"] = values;
[text] = [] as Array<number>;
const frozen = [1] as const;
[text] = frozen;
let empty: undefined;
[empty = "default"] = [];
[empty = 2] = frozen;
type Row = [number, string];
let row: Row = [1, "ok"];
function read() { return row; }
[count, text] = read();
[text, count] = read();
"""),
    "asserted_tuple_writes": strict_project("""\
let pair = [1, "s"] as [number, string];
pair[0] = 2;
pair[1] = 3;
pair[-1] = 4;
pair[2] = "outside";
const frozen = [1, "s"] as const;
frozen[0] = 1;
frozen[1] = false;
frozen[2] = undefined;
frozen[3] = 2;
frozen[-1] = 1;
const explicit: any = [1] as const;
explicit[0] = 2;
let n: number;
[n] = [];
[n = 1] = [];
const empty = [] as const;
[n] = empty;
"""),
    "tuple_bounds_and_destructuring": strict_project("""\
let empty = [] as [];
empty[0];
let pair = [1, "s"] as [number, string];
pair[-1];
const [first, , missing] = pair;
const [, valid, fallback = 0, ...tail] = pair;
const [one, two] = [true];
const [a, [b], {c}] = [];
const fixed = ["x"] as const;
fixed[1];
const [x, y] = fixed;
let left, right;
[left, right] = [1];
const [ok] = [] as string[];
"""),
    "inferred_tuple_index_types": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"noUncheckedIndexedAccess":true},"files":["main.ts"]}',
            "main.ts": """\
const work: Array<[string, number]> = [["start", 0]];
const frame = work[work.length - 1]!;
const node: string = frame[0];
const count: number = frame[1];
const wrong: string = frame[1];
const values = [1, "two"] as const;
const valid: number = values[0];
const invalid: number = values[1];
""",
        },
    ),
    "computed_class_index_accessors": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":false},"files":["main.ts"]}',
            "main.ts": """\
class Base { x: number }
class Extended extends Base { y: string }
class Same { x: number; y: string }
class Table { [s: string]: Extended }
class Derived extends Table {
    get ["short"]() { return new Base }
    get ["ok"]() { return new Same }
    set ["value"](v: Base) {}
}
class Numeric {
    [n: number]: number;
    get [1]() { return "x"; }
    set [2](v: string) {}
    get ["other"]() { return "x"; }
}
""",
        },
    ),
    "interface_inherited_class_contracts": strict_project("""\
class Base { private token = 1; protected state = 0 }
interface Service extends Base { run(): void }
class Missing implements Service {}
class Other implements Service { private token = 1; state = 0; run() {} }
class Valid extends Base implements Service { run() {} }
class Wrong extends Base implements Service { private token = "no"; run() {} }
class State { protected value = 1 }
interface View extends State {}
class Outside implements View { value = 1 }
class Sub extends State implements View {}
interface Public { value: number }
class Hidden extends State implements Public {}
interface Inherited extends Service {}
declare const service: Inherited;
service.token;
const { state } = service;
interface Joined extends Base { run(): void }
interface Joined extends State { ready: boolean }
declare const joined: Joined;
joined.value;
joined.token;
namespace Local {
    class First { private id = 1 }
    class Second { private id = 2 }
    interface Joined extends First { x: number }
    interface Joined extends Second { y: number }
    class Derived extends First implements Joined { x = 1; y = 2 }
    declare const item: Derived;
    item.id;
    item.missing;
}
"""),
    "class_interface_contracts": strict_project("""\
interface Shape { x: number; label?: string; size(): number }
class Missing implements Shape {}
class Hidden implements Shape { private x = 1; size() { return 1 } }
class Wrong implements Shape { x = "no"; size() { return false } }
class Good implements Shape { constructor(public x: number) {} size() { return 1 } }
class Inherited extends Good implements Shape {}
class Derived extends Good { size() { return "no" } }
interface Indexed { [n: number]: string }
class Absent implements Indexed {}
class Present implements Indexed { [n: number]: string }
class Base { #slot = 1; field = 1 }
class DerivedSlot extends Base { #slot = "ok" }
class AbsentField implements Base {}
interface Optional { value?: string }
class Unrelated implements Optional { field = true }
interface RequiredField { value: number }
class Maybe implements RequiredField { value?: number }
"""),
    "rest_signature_compatibility": strict_project("""\
interface Base { apply: (x: number, ...tail: string[]) => number }
interface Wider extends Base { apply: (n: number) => number }
interface WrongTail extends Base { apply: (n: number, ...args: number[]) => number }
interface Fixed extends Base { apply: (n: number, s: string, t: string) => number }
interface WrongFixed extends Base { apply: (n: number, s: string, t: number) => number }
declare let many: (...items: number[]) => void;
declare let pair: (a: number, b: string) => void;
many = pair;
pair = many;
"""),
    "inherited_interface_methods": strict_project("""\
interface Root { run(s: string): number; size(): number }
interface Narrow extends Root { run(s: "ok"): number }
interface Incompatible extends Root { run(n: number): number }
interface Arity extends Root { size(s: string): number }
interface Result extends Root { size(): string }
interface ResultWithInput extends Root { run(s: string): string }
interface Overloaded extends Root { size(s: string): number; size(): number }
"""),
    "interface_property_heritage": strict_project("""\
interface Root { foo: number; bar: string }
interface Middle extends Root {}
interface Good extends Middle { foo: number }
interface Bad extends Middle { foo: string; bar: number }
interface Optional extends Root { foo?: number }
interface Other { foo: boolean }
interface Both extends Root, Other {}
interface Nested { data: { x: number } }
interface Wrong extends Nested { data: { x: string } }
interface Numeric { [index: number]: number }
interface Text { [index: number]: string }
interface Conflict extends Numeric, Text {}
"""),
    "interface_index_heritage": strict_project("""\
interface Numeric { [n: number]: number; "1": string; "01": string; }
interface Middle extends Numeric { ok: string; }
interface Child extends Middle { "2": boolean; NaN: string; "-Infinity": boolean; }
interface Fields { text: string; }
interface Other { [s: string]: boolean; }
interface Mixed extends Fields, Other {}
interface Reversed extends Fields { [key: string]: number; }
interface Further extends Mixed { more: boolean; }
"""),
    "mutable_array_callbacks": strict_project("""\
let values = [1, 2];
values = [3];
values.map(value => { const wrong: string = value; });
let evolving = [];
evolving[0] = 5;
evolving[1] = "hello";
var rows = [{ n: 1 }, { n: 2 }];
rows.filter(row => { const wrong: string = row.n; return row.n; });
const fixed = [{ text: "ok" }];
fixed.map(row => { const wrong: number = row.text; });
function run() {
    let rows = [{ n: true }];
    rows.some(({ n }) => { const wrong: number = n; return n; });
    let unchecked: any = [1];
    unchecked.map(value => value);
}
"""),
    "shared_memory_and_float16": (
        ["-p", "tsconfig.json", "--noEmit"],
        "dist",
        {
            "tsconfig.json": '{"compilerOptions":{"strict":true,"target":"ES2022","lib":["es2022","es2025.float16"]},"files":["main.ts"]}',
            "main.ts": """\
const memory: SharedArrayBuffer = new SharedArrayBuffer(16);
const integers = new Int32Array(memory);
Atomics.store(integers, 0, 1);
const samples: Float16Array = new Float16Array(8);
const wrong: string = samples[0];
const wrongNumber: string = integers[0];
const wrongBigInt: number = new BigInt64Array(4)[0];
const ok: number = samples[0];
""",
        },
    ),
    "local_namespace_alias_scope": strict_project("""\
namespace Outer {
    export namespace Inner {
        export class Item {}
        export const n: number = 1;
        export interface RecordType { count: number }
        export enum Day { Monday, Tuesday }
        export namespace Day { export const weekend = false; }
        interface Private {}
    }
    export import Visible = Inner;
}
namespace Consumer {
    import Local = Outer.Inner;
    import LocalRecord = Outer.Inner.RecordType;
    import LocalClass = Outer.Inner.Item;
    import localNumber = Outer.Inner.n;
    import LocalDay = Outer.Inner.Day;
    const day: LocalDay = LocalDay.Monday;
    const merged: boolean = Outer.Inner.Day.weekend;
    const badDay: LocalDay = 9;
    const badText: string = LocalDay.Tuesday;
    const unknownDay = LocalDay.Missing;
    const record: LocalRecord = { count: false };
    const instance: LocalClass = new LocalClass();
    const badNumber: string = localNumber;
    export const item: Local.Item = new Local.Item();
    const wrong: string = Local.n;
    const invalid: Local.RecordType = { count: "x" };
}
import Visible = Outer.Visible;
import RecordAlias = Outer.Inner.RecordType;
const missing: Outer.Inner.RecordType = {};
const extra: Visible.RecordType = { count: 1, other: 2 };
const invalid: RecordAlias = { count: false };
const item: Visible.Item = new Visible.Item();
const bad: string = Visible.n;
import Missing = Outer.Inner.Private;
"""),
}
