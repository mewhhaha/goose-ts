type V<d> = { [K in keyof d]: d[K] extends () => infer R ? () => R : d[K] };
const $ = scope({ c: [1], b: () => $.x });
interface Scope<def> { d: def }
declare function scope<const def>(def: V<def>): Scope<def>;
const q: 0 = $;
