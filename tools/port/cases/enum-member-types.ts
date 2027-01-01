export {};
enum E {
    A = 0,
    B = "x".length,
    C = 1,
}
const member: 1 extends E.C ? 1 : 2 = 1;
const m2: E.C extends 1 ? 1 : 2 = 1;
const m3: E.C = 1;
const m4: 1 = E.C;
