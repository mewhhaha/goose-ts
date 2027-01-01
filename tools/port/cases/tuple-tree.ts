export {};
type Deep<N extends 0[]> = N['length'] extends 20 ? never : Deep<[...N, 0]> | N['length'];
declare let all: Deep<[]>;
const none: never = all;
type Nested<T> = T extends [infer A, ...infer Rest] ? [Nested<A>, ...Nested<Rest>] : T;
declare let nested: Nested<[[1, [2, 3]], [4, [5, [6]]]]>;
const other: 0 = nested;
type Paths<T> = T extends readonly (infer E)[] ? [number, ...Paths<E>] | [] : [];
const path: Paths<number[][][]> = [1, 2, "3"];
