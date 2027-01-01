// State, queries, routes and tables, each with types that follow from their description.
import type { Component } from "./ui.ts";

// ---- Stores ----

export interface StoreApi<T> {
  getState(): T;
  setState(partial: T | Partial<T> | ((state: T) => T | Partial<T>), replace?: boolean): void;
  subscribe(listener: (state: T, previous: T) => void): () => void;
}
type Write<T, U> = Omit<T, keyof U> & U;
export interface StoreMutators<S, A> {
  persist: Write<S, { readonly persist: { clear(): void; hydrate(): Promise<void>; readonly options: A } }>;
  selectors: Write<S, { subscribe: { <U>(selector: (state: StateOf<S>) => U, listener: (value: U, previous: U) => void): () => void } }>;
}
export type MutatorId = keyof StoreMutators<unknown, unknown>;
export type Mutate<S, Ms> = number extends Ms["length" & keyof Ms]
  ? S
  : Ms extends []
    ? S
    : Ms extends [[infer Mi, infer Ma], ...infer Mrs]
      ? Mutate<StoreMutators<S, Ma>[Mi & MutatorId], Mrs>
      : never;
export type StateOf<S> = S extends { getState(): infer T } ? T : never;
export type Creator<T, Mis extends [MutatorId, unknown][] = [], Mos extends [MutatorId, unknown][] = [], U = T> = ((
  set: Mutate<StoreApi<T>, Mis> extends { setState: infer F } ? F : never,
  get: () => T,
  store: Mutate<StoreApi<T>, Mis>,
) => U) & { readonly $$mutators?: Mos };
export type UseStore<S extends StoreApi<any>> = { (): StateOf<S>; <U>(selector: (state: StateOf<S>) => U): U } & S;
export declare function create<T>(): <Mos extends [MutatorId, unknown][] = []>(
  creator: Creator<T, [], Mos>,
) => UseStore<Mutate<StoreApi<T>, Mos> & StoreApi<T>>;
export declare function persist<T, Mcs extends [MutatorId, unknown][] = [], U = T>(
  creator: Creator<T, [...Mcs, ["persist", unknown]], []>,
  options: { readonly name: string; readonly version?: number; readonly keep?: (state: T) => U },
): Creator<T, Mcs, [["persist", U]]>;

// ---- Queries ----

export type QueryKey = ReadonlyArray<unknown>;
declare const dataTag: unique symbol;
export type Tagged<K, T> = K & { readonly [dataTag]: T };
export interface QueryContext<K extends QueryKey> {
  readonly queryKey: K;
  readonly signal: AbortSignal;
}
export interface QueryOptions<T = unknown, E = Error, D = T, K extends QueryKey = QueryKey> {
  queryKey: K;
  queryFn?: (context: QueryContext<K>) => T | Promise<T>;
  select?: (data: T) => D;
  enabled?: boolean | ((query: { readonly state: { readonly data: T | undefined } }) => boolean);
  staleTime?: number | "static";
  retry?: boolean | number | ((failures: number, error: E) => boolean);
  initialData?: T | (() => T | undefined);
  placeholderData?: NoInfer<T> | ((previous: NoInfer<T> | undefined) => NoInfer<T> | undefined);
}
interface ResultBase<D, E> {
  readonly data: D | undefined;
  readonly error: E | null;
  readonly isPending: boolean;
  readonly isError: boolean;
  readonly isSuccess: boolean;
  readonly status: "pending" | "error" | "success";
  refetch(): Promise<QueryResult<D, E>>;
}
export interface PendingResult<D, E> extends ResultBase<D, E> {
  readonly data: undefined;
  readonly error: null;
  readonly isPending: true;
  readonly isError: false;
  readonly isSuccess: false;
  readonly status: "pending";
}
export interface ErrorResult<D, E> extends ResultBase<D, E> {
  readonly error: E;
  readonly isPending: false;
  readonly isError: true;
  readonly isSuccess: false;
  readonly status: "error";
}
export interface SuccessResult<D, E> extends ResultBase<D, E> {
  readonly data: D;
  readonly error: null;
  readonly isPending: false;
  readonly isError: false;
  readonly isSuccess: true;
  readonly status: "success";
}
export type QueryResult<D, E = Error> = PendingResult<D, E> | ErrorResult<D, E> | SuccessResult<D, E>;
export declare function queryOptions<T = unknown, E = Error, D = T, const K extends QueryKey = QueryKey>(
  options: QueryOptions<T, E, D, K>,
): QueryOptions<T, E, D, K> & { queryKey: Tagged<K, T> };
export declare function useQuery<T = unknown, E = Error, D = T, const K extends QueryKey = QueryKey>(
  options: QueryOptions<T, E, D, K>,
): QueryResult<NoInfer<D>, E>;
export interface MutationOptions<T, E, V, C> {
  mutationKey?: QueryKey;
  mutationFn: (variables: V) => Promise<T>;
  onMutate?: (variables: V) => Promise<C | undefined> | C | undefined;
  onSuccess?: (data: T, variables: V, context: C | undefined) => unknown;
  onError?: (error: E, variables: V, context: C | undefined) => unknown;
  onSettled?: (data: T | undefined, error: E | null, variables: V, context: C | undefined) => unknown;
}
export declare function useMutation<T = unknown, E = Error, V = void, C = unknown>(
  options: MutationOptions<T, E, V, C>,
): { mutate(variables: V): void; mutateAsync(variables: V): Promise<T>; readonly isPending: boolean; readonly error: E | null };
export interface QueryClient {
  getQueryData<K extends QueryKey>(key: K): (K extends Tagged<unknown, infer T> ? T : unknown) | undefined;
  setQueryData<K extends QueryKey, T = K extends Tagged<unknown, infer U> ? U : unknown>(
    key: K,
    update: NoInfer<T> | undefined | ((previous: NoInfer<T> | undefined) => NoInfer<T> | undefined),
  ): void;
  invalidateQueries(filter: { queryKey: QueryKey; exact?: boolean }): Promise<void>;
  cancelQueries(filter: { queryKey: QueryKey }): Promise<void>;
}
export declare function useQueryClient(): QueryClient;

// ---- Routes ----

type Segments<P extends string> = P extends `${infer A}/${infer B}` ? Segments<A> | Segments<B> : P;
type ParamName<S extends string> = S extends `$${infer N}` ? (N extends "" ? "_splat" : N) : never;
export type ParamsOf<P extends string> = { [K in ParamName<Segments<P>>]: string };
type Join<A extends string, B extends string> = B extends "/" ? A : A extends "/" ? B : `${A}${B}`;
type Expand<T> = T extends object ? (T extends infer O ? (O extends Function ? O : { [K in keyof O]: O[K] }) : never) : T;
export interface Route<Path extends string, Full extends string, Search, Data, Parent, Children = unknown> {
  readonly path: Path;
  readonly fullPath: Full;
  readonly types: { readonly search: Search; readonly data: Data; readonly parent: Parent; readonly children: Children };
  useParams(): Expand<ParamsOf<Full>>;
  useSearch<S = Search>(options?: { readonly select?: (search: Search) => S }): S;
  useLoaderData<S = Data>(options?: { readonly select?: (data: Data) => S }): S;
  addChildren<const C extends ReadonlyArray<AnyRoute>>(children: C): Route<Path, Full, Search, Data, Parent, C>;
}
export type AnyRoute = Route<any, any, any, any, any, any>;
export declare function createRootRoute<Search = {}>(options: {
  readonly component?: Component<{}>;
  readonly validateSearch?: (input: Record<string, unknown>) => Search;
}): Route<"/", "/", Search, undefined, undefined>;
export declare function createRoute<
  Parent extends AnyRoute,
  const Path extends string,
  Search extends object = {},
  Data = undefined,
  Full extends string = Join<Parent["fullPath"], Path>,
>(options: {
  readonly getParentRoute: () => Parent;
  readonly path: Path;
  readonly validateSearch?: (input: Record<string, unknown>) => Search;
  readonly loader?: (context: {
    readonly params: Expand<ParamsOf<Full>>;
    readonly search: Expand<Omit<Parent["types"]["search"], keyof Search> & Search>;
    readonly abort: AbortController;
  }) => Data | Promise<Data>;
  readonly component?: Component<{}>;
}): Route<Path, Full, Expand<Omit<Parent["types"]["search"], keyof Search> & Search>, Data, Parent>;
type RoutesIn<R extends AnyRoute> =
  | R
  | (R["types"]["children"] extends ReadonlyArray<infer C> ? (C extends AnyRoute ? RoutesIn<C> : never) : never);
export type PathsOf<R extends AnyRoute> = RoutesIn<R>["fullPath"];
export type RouteAt<R extends AnyRoute, P> = Extract<RoutesIn<R>, { readonly fullPath: P }>;
export type LinkTo<R extends AnyRoute, P extends PathsOf<R>> = { readonly to: P } & ({} extends ParamsOf<P>
  ? { readonly params?: undefined }
  : { readonly params: Expand<ParamsOf<P>> }) & { readonly search?: Partial<RouteAt<R, P>["types"]["search"]> };
export interface Router<R extends AnyRoute> {
  readonly tree: R;
  navigate<const P extends PathsOf<R>>(link: LinkTo<R, P>): Promise<void>;
  href<const P extends PathsOf<R>>(link: LinkTo<R, P>): string;
}
export declare function createRouter<R extends AnyRoute>(options: { readonly routeTree: R }): Router<R>;

// ---- Tables ----

type Primitive = string | number | boolean | bigint | symbol | null | undefined | Date;
export type DeepKeys<T, Depth extends ReadonlyArray<unknown> = []> = Depth["length"] extends 4
  ? never
  : T extends Primitive
    ? never
    : T extends ReadonlyArray<infer U>
      ? `${number}` | `${number}.${DeepKeys<U, [...Depth, unknown]>}`
      : { [K in keyof T & string]: K | `${K}.${DeepKeys<T[K], [...Depth, unknown]>}` }[keyof T & string];
export type DeepValue<T, P> = P extends `${infer K}.${infer Rest}`
  ? K extends keyof T
    ? DeepValue<NonNullable<T[K]>, Rest>
    : T extends ReadonlyArray<infer U>
      ? DeepValue<U, Rest>
      : never
  : P extends keyof T
    ? T[P]
    : T extends ReadonlyArray<infer U>
      ? U
      : never;
export interface Column<T, V> {
  readonly id: string;
  readonly header: string;
  readonly cell?: (context: { readonly value: V; readonly row: T }) => unknown;
  readonly sort?: (a: V, b: V) => number;
}
export interface ColumnHelper<T> {
  accessor<const P extends DeepKeys<T>>(path: P, column: Omit<Column<T, DeepValue<T, P>>, "id">): Column<T, DeepValue<T, P>>;
  accessor<V>(get: (row: T) => V, column: Column<T, V>): Column<T, V>;
}
export declare function columnsOf<T>(): ColumnHelper<T>;

// ---- Events ----

export type EventMap = Record<string, ReadonlyArray<unknown>>;
export class Emitter<Events extends { [K in keyof Events]: ReadonlyArray<unknown> }> {
  #listeners: { [K in keyof Events]?: Set<(...args: Events[K]) => void> } = {};
  on<K extends keyof Events>(event: K, listener: (...args: Events[K]) => void): () => void {
    const set = (this.#listeners[event] ??= new Set());
    set.add(listener);
    return () => void set.delete(listener);
  }
  emit<K extends keyof Events>(event: K, ...args: Events[K]): boolean {
    const set = this.#listeners[event];
    if (!set) return false;
    for (const listener of [...set]) listener(...args);
    return set.size > 0;
  }
  async once<K extends keyof Events>(event: K, signal?: AbortSignal): Promise<Events[K]> {
    return await new Promise<Events[K]>((resolve, reject) => {
      const off = this.on(event, (...args) => {
        off();
        resolve(args);
      });
      signal?.addEventListener("abort", () => {
        off();
        reject(signal.reason);
      });
    });
  }
}
