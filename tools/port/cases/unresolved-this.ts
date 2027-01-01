function fn(this: Foo) {}
type Test = ThisParameterType<typeof fn>;
declare let a: Test extends object ? [Test] : { no: Test }; const aa: never = a;
declare let b: Foo; const bb: never = b;
declare let c: Foo extends object ? [Foo] : { no: Foo }; const cc: never = c;
declare let d: Test; const dd: never = d;
const fb = fn.bind({ blub: "blub" });
const ff: never = fb;
