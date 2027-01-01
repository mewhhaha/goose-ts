export {};
enum A { CAT = "cat", DOG = "dog" }
enum B { CAT = "cat" }
type Both = { [V in A | B]: V[] };
declare let both: Both;
const whole: never = both.cat;
declare let optional: Partial<Both>;
const first: never = optional.cat;
const second: never = optional.dog;
declare let same: { [K in keyof Both]: Both[K] };
const third: never = same.cat;
declare let twice: Readonly<Required<Both>>;
const fourth: never = twice.cat;
const spread = { ...both, more: 1 };
declare let spreadOptional: Partial<typeof spread>;
const fifth: never = spreadOptional.cat;
interface Extends extends Both { own: 1 }
declare let inherited: Partial<Extends>;
const sixth: never = inherited.cat;
const seventh: never = inherited.own;
declare const Base: new () => Both;
class Derived extends Base { own = 1 }
declare let derived: Partial<Derived>;
const eighth: never = derived.cat;
declare let crossed: Partial<Both & { x: 1 }>;
const ninth: never = crossed.cat;
const given: Partial<Record<A | B, number>> = { cat: 1, dog: 2 };
declare function unbox<T>(x: { [K in keyof T]: T[K][] }): T;
const unboxed = unbox(both);
const tenth: never = unboxed.cat;
