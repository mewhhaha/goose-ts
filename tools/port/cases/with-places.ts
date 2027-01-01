declare var ooo: { a: string | number, b: string | number };
declare var xx: string | number;
with (ooo) {
    if (bing1) { bang1 = 1; } else if (typeof bing2 === "string") { }
    switch (bing3) { case 1: break; }
    bing4.a = 1;
    bing5.c = 1;
    bing6(bing7);
    while (bing8 === 1) bing9 = 2;
    (bing10) = 1; [bing11] = [1]; ({ bing12 } = { bing12: 1 });
    bing13 ??= 1; bing14++; for (bing15 of []) { } for (bing16 in {}) { }
    if (bing17 && !bing18 || bing19 == null) { }
    if (bing20.a === bing21.b) { }
    if (bing22 instanceof bing23) { } if ("a" in bing24) { }
    bing25.push(1); bing26[0] = 1;
}
const q: never = ooo.a;
const r: never = xx;
function f() { const q: never = xx; with (ooo) { bong1 = 1 } return xx; }
export { }
