type t = typeof r; declare let p: t; const a: 0 = p;
type Named = { name: string };
let r: ({ name: alias }: Named, p: typeof alias) => void;
