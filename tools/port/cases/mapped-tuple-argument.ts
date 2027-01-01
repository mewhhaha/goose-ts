export {};
type Wide<N extends 0[], I> = N["length"] extends 2 ? I : { [J in "a" | "b"]: Wide<[...N, 0], [J, I][0]> }["a" | "b"];
type W = Wide<[], "">;
