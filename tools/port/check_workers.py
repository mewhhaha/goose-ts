"""Check shared types across processes. Usage: check_workers.py BINARY_OR_WASM [TSC]"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    binary = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        project = Path(tmp)
        project.joinpath("tsconfig.json").write_text("""{
    "compilerOptions": {"noLib": true, "strict": true, "types": []},
    "files": ["globals.d.ts", "a.ts", "b.ts"]
}""")
        # Leave only the two source files with enough work to assign to different checkers.
        names = "Array<T> ReadonlyArray<T> Boolean CallableFunction NewableFunction Function IArguments Number Object RegExp String"
        project.joinpath("globals.d.ts").write_text("".join(f"interface {n} {{}}\n" for n in names.split()))
        # Get past minForkWeight. Both files have an error, so their owners recheck them.
        project.joinpath("a.ts").write_text("""import { source } from "./b.js";
export const first = { payload: source };
export const wrongA: number = "";
""" + "/*" + " " * 410000 + "*/\n")
        # Give the first process time to publish 'first' before this checker needs it.
        padding = "const padding = [" + "{value: 1}," * 1500 + "];\n"
        project.joinpath("b.ts").write_text(padding + """import { first } from "./a.js";
export const source = { prop: 0 };
const second = { payload: source };
declare function accept(arg: never): void;
declare const x: typeof first | typeof second;
accept(x.payload);
""")
        expected = (2, b"""a.ts(3,14): error TS2322: Type 'string' is not assignable to type 'number'.
b.ts(7,8): error TS2345: Argument of type '{ prop: number; }' is not assignable to parameter of type 'never'.
""", b"")

        def check(command, expected):
            run = subprocess.run([*command, "-p", "tsconfig.json", "--noEmit", "--pretty", "false", "--checkers", "2"],
                                 cwd=project, capture_output=True, timeout=60,
                                 env=dict(os.environ, TS_GOOSE_FORK_ERRORS="1"))
            actual = run.returncode, run.stdout, run.stderr
            if actual != expected:
                raise AssertionError((command, actual))

        if binary.suffix == ".wasm":
            parallel = [os.environ.get("NODE", "node"), Path(__file__).with_name("v8.mjs"), binary]
        else:
            check([binary, "--allow-files", "/", "--"], expected)
            parallel = [binary, "--allow-files", "/", "--allow-fork", "--"]

        def repeat(output):
            if len(sys.argv) > 2:
                check([Path(sys.argv[2]).resolve()], output)
            for _ in range(16):
                check(parallel, output)

        repeat(expected)

        # Enough files to fork parsers, then ask different workers about the same discriminant and recursive type.
        project.joinpath("tsconfig.json").write_text("""{
    "compilerOptions": {"strict": true, "types": []},
    "include": ["result.ts", "consumer*.ts"]
}""")
        project.joinpath("result.ts").write_text("""
export declare function get(): { status: "ok", config: number } | { status: "missing" | "pending" };
type Wrapper<T> = { next: Wrapper<Wrapper<T>>, readonly x: T };
export declare function infer<T>(make: () => Wrapper<T>): T;
export declare function make<T>(value: T): Wrapper<T>;
""")
        body = """{
    const r = get();
    if (r.status === "ok") return infer(() => make(r.config));
    return 0;
}
"""
        for i in range(32):
            project.joinpath(f"consumer{i}.ts").write_text(
                'import { get, infer, make } from "./result";\n' +
                "".join(f"export function f{j}(): number {body}" for j in range(10)))
        repeat((0, b"", b""))
        project.joinpath("consumerBad.ts").write_text(
            'import { get } from "./result";\nconst r = get();\nif (r.status === "pending") r.config;\n')
        repeat((2, b"""consumerBad.ts(3,31): error TS2339: Property 'config' does not exist on type '{ status: "missing" | "pending"; }'.
""", b""))


if __name__ == "__main__":
    main()
