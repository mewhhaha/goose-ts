// Descriptions of data that give its type, its encoded form and a decoder.
import type { Fx } from "./fx.ts";
import { TaggedError } from "./fx.ts";

type Simplify<T> = { [K in keyof T]: T[K] } & {};
type Mutable<T> = { -readonly [K in keyof T]: T[K] };

export interface Top {
  readonly Type: unknown;
  readonly Encoded: unknown;
  readonly Needs: unknown;
  readonly "~optional": "required" | "optional";
  readonly "~mutable": "readonly" | "mutable";
  readonly "~default": "none" | "default";
  readonly make: unknown;
}

export interface Schema<in out T, in out E = T, out R = never> extends Top {
  readonly Type: T;
  readonly Encoded: E;
  readonly Needs: R;
  annotate(annotations: Annotations<T>): this;
  check(...checks: readonly [Check<T>, ...Array<Check<T>>]): this;
  brand<const B extends string>(brand: B): Brand<this, B>;
  optional(): Optional<this>;
  withDefault(value: () => T): WithDefault<this>;
}
export interface Annotations<T> {
  readonly title?: string;
  readonly description?: string;
  readonly examples?: ReadonlyArray<T>;
  readonly message?: (value: unknown) => string;
}
export interface Check<in T> {
  readonly _tag: "Check";
  readonly run: (value: T) => string | undefined;
}

export interface Plain<T, E = T> extends Schema<T, E> {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: T;
}
export interface String extends Plain<string> {}
export interface Number extends Plain<number> {}
export interface Boolean extends Plain<boolean> {}
export interface Unknown extends Plain<unknown> {}
export interface Date extends Plain<globalThis.Date, string> {}
export declare const String: String;
export declare const Number: Number;
export declare const Boolean: Boolean;
export declare const Unknown: Unknown;
export declare const Date: Date;
export declare const Trimmed: String;
export declare const NonEmpty: String;
export declare const Int: Number;
export declare const Url: Plain<URL, string>;

export type LiteralValue = string | number | boolean | null | bigint;
export interface Literal<L extends LiteralValue> extends Plain<L> {
  readonly literal: L;
}
export declare const Literal: <const L extends LiteralValue>(literal: L) => Literal<L>;
export interface Literals<L extends ReadonlyArray<LiteralValue>> extends Plain<L[number]> {
  readonly literals: L;
  pick<const P extends ReadonlyArray<L[number]>>(literals: P): Literals<P>;
}
export declare const Literals: <const L extends ReadonlyArray<LiteralValue>>(literals: L) => Literals<L>;

declare const BrandKey: unique symbol;
export type Branded<B extends string> = { readonly [BrandKey]: { readonly [K in B]: B } };
export interface Brand<S extends Top, B extends string> extends Schema<S["Type"] & Branded<B>, S["Encoded"], S["Needs"]> {
  readonly "~optional": S["~optional"];
  readonly "~mutable": S["~mutable"];
  readonly "~default": S["~default"];
  readonly make: S["Type"] & Branded<B>;
  makeUnsafe(value: S["Type"]): S["Type"] & Branded<B>;
}
export interface Optional<S extends Top> extends Schema<S["Type"] | undefined, S["Encoded"] | undefined, S["Needs"]> {
  readonly "~optional": "optional";
  readonly "~mutable": S["~mutable"];
  readonly "~default": S["~default"];
  readonly make: S["make"] | undefined;
}
export interface WithDefault<S extends Top> extends Schema<S["Type"], S["Encoded"], S["Needs"]> {
  readonly "~optional": S["~optional"];
  readonly "~mutable": S["~mutable"];
  readonly "~default": "default";
  readonly make: S["make"];
}
export interface ArrayOf<S extends Top> extends Schema<ReadonlyArray<S["Type"]>, ReadonlyArray<S["Encoded"]>, S["Needs"]> {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: ReadonlyArray<S["make"]>;
  readonly item: S;
}
export declare const Array: <S extends Top>(item: S) => ArrayOf<S>;
export interface NullOr<S extends Top> extends Schema<S["Type"] | null, S["Encoded"] | null, S["Needs"]> {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: S["make"] | null;
}
export declare const NullOr: <S extends Top>(item: S) => NullOr<S>;

export type Fields = { readonly [x: PropertyKey]: Top };
type OptionalKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly "~optional": "optional" } ? K : never }[keyof F];
type DefaultKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly "~default": "default" } ? K : never }[keyof F];
type MutableKeys<F extends Fields> = { [K in keyof F]: F[K] extends { readonly "~mutable": "mutable" } ? K : never }[keyof F];
export type TypeOf<F extends Fields, O extends keyof F = OptionalKeys<F>, M extends keyof F = MutableKeys<F>> = Simplify<
  { readonly [K in Exclude<keyof F, O | M>]: F[K]["Type"] } & { readonly [K in Exclude<O, M>]?: F[K]["Type"] } & {
    -readonly [K in Exclude<M, O>]: F[K]["Type"];
  } & { -readonly [K in O & M]?: F[K]["Type"] }
>;
export type EncodedOf<F extends Fields, O extends keyof F = OptionalKeys<F>> = Simplify<
  { readonly [K in Exclude<keyof F, O>]: F[K]["Encoded"] } & { readonly [K in O]?: F[K]["Encoded"] }
>;
export type MakeOf<F extends Fields, O extends keyof F = OptionalKeys<F> | DefaultKeys<F>> = Simplify<
  { readonly [K in Exclude<keyof F, O>]: F[K]["make"] } & { readonly [K in O]?: F[K]["make"] }
>;
export interface Struct<F extends Fields> extends Schema<TypeOf<F>, EncodedOf<F>, F[keyof F]["Needs"]> {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: TypeOf<F>;
  readonly fields: F;
  makeUnsafe(input: MakeOf<F>): TypeOf<F>;
  extend<const G extends Fields>(fields: G): Struct<Simplify<Omit<F, keyof G> & G>>;
  pick<const K extends ReadonlyArray<keyof F>>(keys: K): Struct<Simplify<Pick<F, K[number]>>>;
  omit<const K extends ReadonlyArray<keyof F>>(keys: K): Struct<Simplify<Omit<F, K[number]>>>;
}
export declare const Struct: <const F extends Fields>(fields: F) => Struct<F>;
export declare const TaggedStruct: <const Tag extends LiteralValue, const F extends Fields>(
  tag: Tag,
  fields: F,
) => Struct<Simplify<{ readonly _tag: WithDefault<Literal<Tag>> } & F>>;

export interface Union<M extends ReadonlyArray<Top>>
  extends Schema<{ [K in keyof M]: M[K]["Type"] }[number], { [K in keyof M]: M[K]["Encoded"] }[number], M[number]["Needs"]> {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: { [K in keyof M]: M[K]["make"] }[number];
  readonly members: M;
}
export declare const Union: <const M extends ReadonlyArray<Top>>(members: M) => Union<M>;
type TagOfMember<S extends Top> = S["Type"] extends { readonly _tag: infer T extends string } ? T : never;
export interface TaggedUnion<M extends ReadonlyArray<Top>> extends Union<M> {
  readonly cases: { [S in M[number] as TagOfMember<S>]: S };
  match<Cases extends { [S in M[number] as TagOfMember<S>]: (value: S["Type"]) => any }>(
    cases: Cases,
  ): (value: this["Type"]) => { [K in keyof Cases]: Cases[K] extends (...args: any) => infer A ? A : never }[keyof Cases];
  readonly guards: { [S in M[number] as TagOfMember<S>]: (value: unknown) => value is S["Type"] };
}
export declare const TaggedUnion: <const M extends ReadonlyArray<Top>>(members: M) => TaggedUnion<M>;
export interface RecordOf<K extends Top, V extends Top>
  extends Schema<
    { readonly [P in K["Type"] & string]: V["Type"] },
    { readonly [P in K["Encoded"] & string]: V["Encoded"] },
    K["Needs"] | V["Needs"]
  > {
  readonly "~optional": "required";
  readonly "~mutable": "readonly";
  readonly "~default": "none";
  readonly make: { readonly [P in K["Type"] & string]: V["Type"] };
}
export declare const Record: <K extends Top, V extends Top>(key: K, value: V) => RecordOf<K, V>;

export class SchemaError extends TaggedError("SchemaError")<{
  readonly issues: ReadonlyArray<{ readonly path: ReadonlyArray<PropertyKey>; readonly message: string }>;
}> {}
export declare const decodeUnknown: <S extends Top>(
  schema: S,
  options?: { readonly errors?: "first" | "all"; readonly onExcess?: "ignore" | "error" },
) => (input: unknown) => Fx<S["Type"], SchemaError, S["Needs"]>;
export declare const decode: <T, E, R>(schema: Schema<T, E, R>) => (input: E) => Fx<T, SchemaError, R>;
export declare const encode: <T, E, R>(schema: Schema<T, E, R>) => (value: T) => Fx<E, SchemaError, R>;
export declare const is: <T>(schema: Schema<T, any, any>) => (value: unknown) => value is T;
export declare const transform: <From extends Top, To extends Top>(
  from: From,
  to: To,
  through: { readonly decode: (value: From["Type"]) => To["Encoded"]; readonly encode: (value: To["Encoded"]) => From["Type"] },
) => Schema<To["Type"], From["Encoded"], From["Needs"] | To["Needs"]> & { readonly "~optional": "required" };
export declare const minLength: (n: number) => Check<string | ReadonlyArray<unknown>>;
export declare const maxLength: (n: number) => Check<string | ReadonlyArray<unknown>>;
export declare const between: (min: number, max: number) => Check<number>;
export declare const pattern: (regex: RegExp) => Check<string>;
export type { Mutable };
