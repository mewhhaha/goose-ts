enum T { Baz }
type A<T, P> = P extends void ? { type : T } : { type: T, payload: P }
type R = A<T.Baz, 1> | A<T.Foo, string>;
declare let r: R; const q: never = r;
