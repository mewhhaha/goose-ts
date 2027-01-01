type Validate<def> = { [K in keyof def]: def[K] extends () => infer R ? () => R : def[K] };
export const $ = scope({
    b: () => $.type("a").pipe(function (n) { return n === 0; }),
});
interface Scope<def> {
}
declare function scope<const def>(def: Validate<def>): Scope<def>;
