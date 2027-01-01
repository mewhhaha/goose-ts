// @target: es2015
type __p707510t = typeof ooo; declare let __p707510: __p707510t; const __p707510a: 0 = __p707510;
with (ooo.eee.oo.ah_ah.ting.tang.walla.walla) { // error
    bing = true; // no error
    bang = true; // no error

    function bar() {} // no error

    bar(); // no error

    class C {} // error

    interface I {} // error

    namespace M {} // error

}
