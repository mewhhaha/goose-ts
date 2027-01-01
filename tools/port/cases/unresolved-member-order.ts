enum T { Baz }
type A<T, P> = P extends void ? 1 : { type: T, payload: P }
type R = A<T.Foo, string> | A<T.Baz, 1>;
declare let r: R; const q: never = r;
