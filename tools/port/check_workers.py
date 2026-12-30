"""Check type identity across processes. Usage: check_workers.py BINARY [TSC]"""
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

        def check(command):
            run = subprocess.run([*command, "-p", "tsconfig.json", "--noEmit", "--pretty", "false", "--checkers", "2"],
                                 cwd=project, capture_output=True, timeout=60)
            actual = run.returncode, run.stdout, run.stderr
            if actual != expected:
                raise AssertionError((command, actual))

        if len(sys.argv) > 2:
            check([Path(sys.argv[2]).resolve()])
        check([binary, "--allow-files", "/", "--"])
        for _ in range(16):
            check([binary, "--allow-files", "/", "--allow-fork", "--"])


if __name__ == "__main__":
    main()
