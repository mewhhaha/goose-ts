// Typed effects: a value that says what it gives, how it fails and which services it needs.

export interface Lambda {
  readonly in: unknown;
  readonly out: unknown;
}
export type Apply<F extends Lambda, A> = (F & { readonly in: A })["out"];

declare const Types: unique symbol;
type Covariant<A> = (_: never) => A;
type Contravariant<A> = (_: A) => void;

export interface Pipeable {
  pipe<A>(this: A): A;
  pipe<A, B>(this: A, ab: (_: A) => B): B;
  pipe<A, B, C>(this: A, ab: (_: A) => B, bc: (_: B) => C): C;
  pipe<A, B, C, D>(this: A, ab: (_: A) => B, bc: (_: B) => C, cd: (_: C) => D): D;
  pipe<A, B, C, D, E>(this: A, ab: (_: A) => B, bc: (_: B) => C, cd: (_: C) => D, de: (_: D) => E): E;
  pipe<A, B, C, D, E, F>(
    this: A,
    ab: (_: A) => B,
    bc: (_: B) => C,
    cd: (_: C) => D,
    de: (_: D) => E,
    ef: (_: E) => F,
  ): F;
  pipe<A, B, C, D, E, F, G>(
    this: A,
    ab: (_: A) => B,
    bc: (_: B) => C,
    cd: (_: C) => D,
    de: (_: D) => E,
    ef: (_: E) => F,
    fg: (_: F) => G,
  ): G;
  pipe<A, B, C, D, E, F, G, H>(
    this: A,
    ab: (_: A) => B,
    bc: (_: B) => C,
    cd: (_: C) => D,
    de: (_: D) => E,
    ef: (_: E) => F,
    fg: (_: F) => G,
    gh: (_: G) => H,
  ): H;
}

export interface Fx<out A, out E = never, out R = never> extends Pipeable {
  readonly [Types]: {
    readonly _A: Covariant<A>;
    readonly _E: Covariant<E>;
    readonly _R: Covariant<R>;
  };
  [Symbol.iterator](): FxIterator<Fx<A, E, R>>;
}

export interface FxIterator<T extends Fx<any, any, any>> {
  next(...args: ReadonlyArray<any>): IteratorResult<T, Success<T>>;
}

export type Success<T> = [T] extends [Fx<infer A, infer _E, infer _R>] ? A : never;
export type Failure<T> = [T] extends [Fx<infer _A, infer E, infer _R>] ? E : never;
export type Needs<T> = [T] extends [Fx<infer _A, infer _E, infer R>] ? R : never;

export type Result<A, E> = Ok<A> | Err<E>;
export interface Ok<out A> {
  readonly _tag: "Ok";
  readonly value: A;
}
export interface Err<out E> {
  readonly _tag: "Err";
  readonly error: E;
}
export type Option<A> = Some<A> | None;
export interface Some<out A> extends Pipeable {
  readonly _tag: "Some";
  readonly value: A;
}
export interface None extends Pipeable {
  readonly _tag: "None";
}

export declare const succeed: <A>(value: A) => Fx<A>;
export declare const fail: <E>(error: E) => Fx<never, E>;
export declare const sync: <A>(evaluate: () => A) => Fx<A>;
export declare const suspend: <A, E, R>(evaluate: () => Fx<A, E, R>) => Fx<A, E, R>;
export declare const none: Fx<Option<never>>;
export { void_ as void };
declare const void_: Fx<void>;

export declare const tryPromise: {
  <A, E>(options: { readonly try: (signal: AbortSignal) => PromiseLike<A>; readonly catch: (error: unknown) => E }): Fx<A, E>;
  <A>(evaluate: (signal: AbortSignal) => PromiseLike<A>): Fx<A, UnknownError>;
};

export declare const map: {
  <A, B>(f: (a: A) => B): <E, R>(self: Fx<A, E, R>) => Fx<B, E, R>;
  <A, E, R, B>(self: Fx<A, E, R>, f: (a: A) => B): Fx<B, E, R>;
};
export declare const as: {
  <B>(value: B): <A, E, R>(self: Fx<A, E, R>) => Fx<B, E, R>;
  <A, E, R, B>(self: Fx<A, E, R>, value: B): Fx<B, E, R>;
};
export declare const flatMap: {
  <A, B, E1, R1>(f: (a: A) => Fx<B, E1, R1>): <E, R>(self: Fx<A, E, R>) => Fx<B, E1 | E, R1 | R>;
  <A, E, R, B, E1, R1>(self: Fx<A, E, R>, f: (a: A) => Fx<B, E1, R1>): Fx<B, E | E1, R | R1>;
};
export declare const tap: {
  <A, X>(f: (a: NoInfer<A>) => X): <E, R>(
    self: Fx<A, E, R>,
  ) => [X] extends [Fx<infer _A1, infer E1, infer R1>] ? Fx<A, E | E1, R | R1> : Fx<A, E, R>;
  <A, E, R, X>(
    self: Fx<A, E, R>,
    f: (a: NoInfer<A>) => X,
  ): [X] extends [Fx<infer _A1, infer E1, infer R1>] ? Fx<A, E | E1, R | R1> : Fx<A, E, R>;
};
export declare const mapError: {
  <E, E2>(f: (e: E) => E2): <A, R>(self: Fx<A, E, R>) => Fx<A, E2, R>;
  <A, E, R, E2>(self: Fx<A, E, R>, f: (e: E) => E2): Fx<A, E2, R>;
};
export declare const orElse: {
  <E, A2, E2, R2>(f: (e: E) => Fx<A2, E2, R2>): <A, R>(self: Fx<A, E, R>) => Fx<A | A2, E2, R | R2>;
  <A, E, R, A2, E2, R2>(self: Fx<A, E, R>, f: (e: E) => Fx<A2, E2, R2>): Fx<A | A2, E2, R | R2>;
};
export type TagsOf<E> = E extends { readonly _tag: string } ? E["_tag"] : never;
export type WithTag<E, K extends string> = Extract<E, { readonly _tag: K }>;
export type WithoutTag<E, K extends string> = Exclude<E, { readonly _tag: K }>;
export declare const catchTag: {
  <const K extends TagsOf<E>, E, A1, E1, R1>(
    tag: K,
    f: (e: NoInfer<WithTag<E, K>>) => Fx<A1, E1, R1>,
  ): <A, R>(self: Fx<A, E, R>) => Fx<A | A1, WithoutTag<E, K> | E1, R | R1>;
  <A, E, R, const K extends TagsOf<E>, A1, E1, R1>(
    self: Fx<A, E, R>,
    tag: K,
    f: (e: WithTag<E, K>) => Fx<A1, E1, R1>,
  ): Fx<A | A1, WithoutTag<E, K> | E1, R | R1>;
};
export declare const catchTags: <
  E,
  Cases extends E extends { readonly _tag: string } ? { [K in E["_tag"]]+?: (error: Extract<E, { _tag: K }>) => Fx<any, any, any> } : {},
>(
  cases: Cases,
) => <A, R>(
  self: Fx<A, E, R>,
) => Fx<
  A | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Fx<infer A, any, any> ? A : never }[keyof Cases],
  | Exclude<E, { _tag: keyof Cases }>
  | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Fx<any, infer E, any> ? E : never }[keyof Cases],
  R | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Fx<any, any, infer R> ? R : never }[keyof Cases]
>;

export declare const gen: {
  <Eff extends Fx<any, any, any>, A>(
    body: () => Generator<Eff, A, never>,
  ): Fx<
    A,
    [Eff] extends [never] ? never : [Eff] extends [Fx<infer _A, infer E, infer _R>] ? E : never,
    [Eff] extends [never] ? never : [Eff] extends [Fx<infer _A, infer _E, infer R>] ? R : never
  >;
};
export declare const fn: {
  (name: string): <Eff extends Fx<any, any, any>, A, Args extends Array<any>>(
    body: (...args: Args) => Generator<Eff, A, never>,
  ) => (...args: Args) => Fx<A, Failure<Eff>, Needs<Eff>>;
  <Eff extends Fx<any, any, any>, A, Args extends Array<any>, B extends Fx<any, any, any>>(
    body: (...args: Args) => Generator<Eff, A, never>,
    then: (_: Fx<A, Failure<Eff>, Needs<Eff>>, ...args: NoInfer<Args>) => B,
  ): (...args: Args) => B;
};

type AllOf<T, Mode> = Mode extends { readonly mode: "result" }
  ? { -readonly [K in keyof T]: T[K] extends Fx<infer A, infer E, any> ? Result<A, E> : never }
  : { -readonly [K in keyof T]: T[K] extends Fx<infer A, any, any> ? A : never };
export declare const all: {
  <
    const T extends ReadonlyArray<Fx<any, any, any>> | Record<string, Fx<any, any, any>>,
    const O extends { readonly concurrency?: number | "unbounded"; readonly mode?: "fail" | "result"; readonly discard?: false },
  >(
    effects: T,
    options?: O,
  ): Fx<
    AllOf<T, O>,
    O extends { readonly mode: "result" } ? never : T[keyof T] extends infer X ? (X extends Fx<any, infer E, any> ? E : never) : never,
    T[keyof T] extends infer X ? (X extends Fx<any, any, infer R> ? R : never) : never
  >;
};
export declare const forEach: {
  <B, E, R, S extends Iterable<any>>(
    f: (a: S extends Iterable<infer A> ? A : never, i: number) => Fx<B, E, R>,
    options?: { readonly concurrency?: number | "unbounded" | undefined },
  ): (self: S) => Fx<Array<B>, E, R>;
  <A, B, E, R>(
    self: Iterable<A>,
    f: (a: A, i: number) => Fx<B, E, R>,
    options?: { readonly concurrency?: number | "unbounded" | undefined },
  ): Fx<Array<B>, E, R>;
};
export declare const match: {
  <E, A2, A, A3>(options: { readonly onFailure: (error: E) => A2; readonly onSuccess: (value: A) => A3 }): <R>(
    self: Fx<A, E, R>,
  ) => Fx<A2 | A3, never, R>;
  <A, E, R, A2, A3>(
    self: Fx<A, E, R>,
    options: { readonly onFailure: (error: E) => A2; readonly onSuccess: (value: A) => A3 },
  ): Fx<A2 | A3, never, R>;
};
export declare const filterOrFail: {
  <A, B extends A, E2>(is: (a: A) => a is B, orFail: (a: A) => E2): <E, R>(self: Fx<A, E, R>) => Fx<B, E | E2, R>;
  <A, E2>(is: (a: A) => boolean, orFail: (a: A) => E2): <E, R>(self: Fx<A, E, R>) => Fx<A, E | E2, R>;
};
export interface Schedule<out Output, in Input = unknown, out R = never> extends Pipeable {
  readonly _Output: Covariant<Output>;
  readonly _Input: Contravariant<Input>;
  readonly _R: Covariant<R>;
}
export declare const exponential: (base: number, factor?: number) => Schedule<number>;
export declare const recurs: (times: number) => Schedule<number>;
export declare const retry: {
  <B, E, R1>(policy: Schedule<B, NoInfer<E>, R1>): <A, R>(self: Fx<A, E, R>) => Fx<A, E, R1 | R>;
  <E, O extends { readonly times?: number; readonly while?: (error: E) => boolean; readonly schedule?: Schedule<any, E, any> }>(
    options: O,
  ): <A, R>(self: Fx<A, E, R>) => Fx<A, E, R | (O["schedule"] extends Schedule<any, any, infer X> ? X : never)>;
};
export declare const timeout: (ms: number) => <A, E, R>(self: Fx<A, E, R>) => Fx<A, E | TimeoutError, R>;
export declare const withSpan: (
  name: string,
  options?: { readonly attributes?: Record<string, unknown> },
) => <A, E, R>(self: Fx<A, E, R>) => Fx<A, E, R>;
export declare const annotateLogs: {
  (values: Record<string, unknown>): <A, E, R>(self: Fx<A, E, R>) => Fx<A, E, R>;
  (key: string, value: unknown): <A, E, R>(self: Fx<A, E, R>) => Fx<A, E, R>;
};
export declare const logInfo: (...message: ReadonlyArray<unknown>) => Fx<void>;
export declare const logWarning: (...message: ReadonlyArray<unknown>) => Fx<void>;

// ---- Services ----

export interface Key<in out Id, in out Service> extends Fx<Service, never, Id> {
  readonly Service: Service;
  readonly Id: Id;
  readonly key: string;
  of(self: Service): Service;
  use<A, E, R>(f: (service: Service) => Fx<A, E, R>): Fx<A, E, R | Id>;
}
export interface ServiceClass<Self, Name extends string, Shape> extends Key<Self, Shape> {
  new (_: never): { readonly _name: Name; readonly _shape: Shape };
}
export declare const Service: <Self, Shape>() => <const Name extends string>(name: Name) => ServiceClass<Self, Name, Shape>;

export interface Layer<in Out, out E = never, out R = never> extends Pipeable {
  readonly _Out: Contravariant<Out>;
  readonly _E: Covariant<E>;
  readonly _R: Covariant<R>;
}
export declare namespace Layer {
  type Any = Layer<never, any, any>;
  type OutOf<T extends Any> = [T] extends [Layer<infer Out, infer _E, infer _R>] ? Out : never;
  type ErrorOf<T extends Any> = T extends Layer<infer _Out, infer E, infer _R> ? E : never;
  type NeedsOf<T extends Any> = T extends Layer<infer _Out, infer _E, infer R> ? R : never;
}
export declare const layer: {
  <I, S, E, R>(key: Key<I, S>, build: Fx<NoInfer<S>, E, R>): Layer<I, E, R>;
};
export declare const layerSucceed: <I, S>(key: Key<I, S>, service: NoInfer<S>) => Layer<I>;
export declare const merge: <const Layers extends readonly [Layer.Any, ...Array<Layer.Any>]>(
  ...layers: Layers
) => Layer<
  { [K in keyof Layers]: Layer.OutOf<Layers[K]> }[number],
  { [K in keyof Layers]: Layer.ErrorOf<Layers[K]> }[number],
  { [K in keyof Layers]: Layer.NeedsOf<Layers[K]> }[number]
>;
export declare const provideTo: {
  <Out2, E2, R2>(that: Layer<Out2, E2, R2>): <Out, E, R>(self: Layer<Out, E, R>) => Layer<Out, E | E2, R2 | Exclude<R, Out2>>;
};
export declare const provide: {
  <Out, E2, R2>(layer: Layer<Out, E2, R2>): <A, E, R>(self: Fx<A, E, R>) => Fx<A, E | E2, R2 | Exclude<R, Out>>;
};
export declare const provideService: {
  <I, S>(key: Key<I, S>, service: NoInfer<S>): <A, E, R>(self: Fx<A, E, R>) => Fx<A, E, Exclude<R, I>>;
};
export declare const runPromise: <A, E>(effect: Fx<A, E>, options?: { readonly signal?: AbortSignal }) => Promise<A>;
export declare const runResult: <A, E>(effect: Fx<A, E>) => Promise<Result<A, E>>;

// ---- Errors ----

export type Equals<X, Y> = (<T>() => T extends X ? 1 : 2) extends <T>() => T extends Y ? 1 : 2 ? true : false;
export declare const TaggedError: <const Tag extends string>(
  tag: Tag,
) => new <A extends Record<string, any> = {}>(
  args: Equals<A, {}> extends true ? void : { readonly [P in keyof A as P extends "_tag" ? never : P]: A[P] },
) => Error & { readonly _tag: Tag } & Readonly<A> & Fx<never, Error & { readonly _tag: Tag } & Readonly<A>>;
export class UnknownError extends TaggedError("UnknownError")<{ readonly cause: unknown }> {}
export class TimeoutError extends TaggedError("TimeoutError")<{ readonly after: number }> {}

// ---- Functions ----

export declare function pipe<A>(a: A): A;
export declare function pipe<A, B>(a: A, ab: (a: A) => B): B;
export declare function pipe<A, B, C>(a: A, ab: (a: A) => B, bc: (b: B) => C): C;
export declare function pipe<A, B, C, D>(a: A, ab: (a: A) => B, bc: (b: B) => C, cd: (c: C) => D): D;
export declare function pipe<A, B, C, D, E>(a: A, ab: (a: A) => B, bc: (b: B) => C, cd: (c: C) => D, de: (d: D) => E): E;
export declare function pipe<A, B, C, D, E, F>(
  a: A,
  ab: (a: A) => B,
  bc: (b: B) => C,
  cd: (c: C) => D,
  de: (d: D) => E,
  ef: (e: E) => F,
): F;
export declare function pipe<A, B, C, D, E, F, G>(
  a: A,
  ab: (a: A) => B,
  bc: (b: B) => C,
  cd: (c: C) => D,
  de: (d: D) => E,
  ef: (e: E) => F,
  fg: (f: F) => G,
): G;

export const identity = <A>(a: A): A => a;
export const constant =
  <A>(a: A) =>
  (): A =>
    a;
export function dual<Last extends (...args: Array<any>) => any, First extends (...args: Array<any>) => any>(
  arity: Parameters<First>["length"],
  body: First,
): Last & First {
  return function (this: unknown, ...args: Array<any>) {
    return args.length >= arity ? body.apply(this, args) : (self: any) => body(self, ...args);
  } as unknown as Last & First;
}

export const Arr = {
  map: dual<
    <S extends ReadonlyArray<any>, B>(f: (a: S[number], i: number) => B) => (self: S) => Array<B>,
    <S extends ReadonlyArray<any>, B>(self: S, f: (a: S[number], i: number) => B) => Array<B>
  >(2, (self, f) => self.map((a, i) => f(a, i))),
  filter: dual<
    {
      <A, B extends A>(is: (a: NoInfer<A>, i: number) => a is B): (self: Iterable<A>) => Array<B>;
      <A>(is: (a: NoInfer<A>, i: number) => boolean): (self: Iterable<A>) => Array<A>;
    },
    {
      <A, B extends A>(self: Iterable<A>, is: (a: A, i: number) => a is B): Array<B>;
      <A>(self: Iterable<A>, is: (a: A, i: number) => boolean): Array<A>;
    }
  >(2, <A>(self: Iterable<A>, is: (a: A, i: number) => boolean) => Array.from(self).filter(is)),
  groupBy: dual<
    <A, K extends string | symbol>(f: (a: A) => K) => (self: Iterable<A>) => Record<K, [A, ...Array<A>]>,
    <A, K extends string | symbol>(self: Iterable<A>, f: (a: A) => K) => Record<K, [A, ...Array<A>]>
  >(2, (self, f) => {
    const out: Record<string | symbol, [any, ...Array<any>]> = {};
    for (const a of self) {
      const key = f(a);
      const group = out[key];
      if (group === undefined) out[key] = [a];
      else group.push(a);
    }
    return out as never;
  }),
  reduce: dual<
    <B, A>(zero: B, f: (b: B, a: A, i: number) => B) => (self: Iterable<A>) => B,
    <A, B>(self: Iterable<A>, zero: B, f: (b: B, a: A, i: number) => B) => B
  >(3, (self, zero, f) => {
    let out = zero;
    let i = 0;
    for (const a of self) out = f(out, a, i++);
    return out;
  }),
  head: <A>(self: ReadonlyArray<A>): Option<A> => (self.length > 0 ? some(self[0]!) : nothing),
};

declare const proto: Pipeable;
export const some = <A>(value: A): Option<A> => Object.assign(Object.create(proto), { _tag: "Some" as const, value });
export const nothing: Option<never> = Object.assign(Object.create(proto), { _tag: "None" as const });
export const isSome = <A>(self: Option<A>): self is Some<A> => self._tag === "Some";
export const getOrElse = dual<
  <B>(orElse: () => B) => <A>(self: Option<A>) => A | B,
  <A, B>(self: Option<A>, orElse: () => B) => A | B
>(2, (self, orElse) => (isSome(self) ? self.value : orElse()));
export const mapOption = dual<
  <A, B>(f: (a: A) => B) => (self: Option<A>) => Option<B>,
  <A, B>(self: Option<A>, f: (a: A) => B) => Option<B>
>(2, (self, f) => (isSome(self) ? some(f(self.value)) : nothing));
