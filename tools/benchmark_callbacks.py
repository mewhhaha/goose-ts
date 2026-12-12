"""Time contextual typing in a large file with many unrelated declarations."""

import argparse
from pathlib import Path
from statistics import median
import subprocess
from tempfile import TemporaryDirectory
from time import perf_counter

from benchmark_t3 import ROOT, native_oracle


CASES = {
    "array": (
        "interface Row { value: string }\ninterface Data { rows: ReadonlyArray<Row> }\ndeclare const data: Data;\n",
        "data.rows.map(x => x.value);\n",
        "data.rows.map(x => { const wrong: number = x.value; });\n",
    ),
    "promise": (
        "interface API<T> { get(): Promise<T> }\ndeclare const api: API<number>;\n",
        "api.get().then(x => x + 1);\n",
        "api.get().then(x => { const wrong: string = x; });\n",
    ),
    "imported": (
        'import { Store } from "./store";\ndeclare const store: Store;\n',
        "store.get().rows.map(x => x.value);\n",
        "store.get().rows.map(x => { const wrong: number = x.value; });\n",
    ),
    "paired": (
        'import { Box, zip } from "./ops";\ndeclare const left: Box<number>;\ndeclare const right: Box<string>;\n',
        "zip(left, right, (a, b) => [a, b]);\n",
        "zip(left, right, (a, b) => { const x: string = a; const y: number = b; });\n",
    ),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--aot", type=Path, required=True, help="ts-goose AOT executable with enough memory for the benchmark")
    parser.add_argument("--typescript", type=Path, help="TypeScript 7 compiler")
    parser.add_argument("--case", choices=CASES, action="append")
    parser.add_argument("--samples", type=int, default=9)
    parser.add_argument("--diagnostics", action="store_true", help="keep a type error in the last callback while timing")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    rust = native_oracle(ROOT / "build/oracle/node_modules/.bin/tsc-rs")
    if rust is None:
        parser.error("install the pinned ts-rust oracle as described in README.md")
    with TemporaryDirectory() as temporary:
        directory = Path(temporary)
        commands = {"ts-goose": [args.aot.resolve(strict=True), "--allow-files", directory, "--"],
                    "ts-rust": [rust]}
        if args.typescript:
            commands["ts-goose-ts"] = [*commands["ts-goose"], "--typescript"]
            commands["typescript"] = [native_oracle(args.typescript) or args.typescript.resolve(strict=True)]
        (directory / "tsconfig.json").write_text(
            '{"compilerOptions":{"target":"ES2022","strict":true,"skipLibCheck":true,"noEmit":true},'
            '"files":["main.ts"]}'
        )
        prefix = "".join(f"interface Item{i} {{ value: string }}\n" for i in range(4000))
        (directory / "store.d.ts").write_text(prefix + """\
interface Row { value: string }
interface Result { rows: ReadonlyArray<Row> }
export interface Store { get(): Result }
""")
        (directory / "ops.d.ts").write_text("""\
export interface Box<T> { value: T }
export const zip: {
    <A, B, R>(other: Box<B>, f: (a: A, b: B) => R, options?: { async?: boolean }): (self: Box<A>) => Box<R>;
    <A, B, R>(self: Box<A>, other: Box<B>, f: (a: A, b: B) => R, options?: { async?: boolean }): Box<R>;
};
""")
        def check(name):
            run = subprocess.run([*commands[name], "--pretty", "false", "-p", "tsconfig.json"],
                                 cwd=directory, capture_output=True)
            return run.returncode, run.stdout, run.stderr

        for case in args.case or CASES:
            declarations, call, invalid = CASES[case]
            body = prefix + declarations + call * 999
            (directory / "main.ts").write_text(body + invalid)
            expected = {}
            for candidate, reference in [("ts-goose", "ts-rust"), ("ts-goose-ts", "typescript")]:
                if reference not in commands:
                    continue
                result = check(reference)
                if result[0] not in (1, 2) or b"error TS2322:" not in result[1] or result[2]:
                    raise SystemExit(f"{case} missing expected assignment error from {reference} {result!r}")
                observed = check(candidate)
                if observed != result:
                    raise SystemExit(f"{case} mismatch\n{reference} {result!r}\n{candidate} {observed!r}")
                expected[candidate] = expected[reference] = result if args.diagnostics else (0, b"", b"")
            if not args.diagnostics:
                (directory / "main.ts").write_text(body + call)
            samples = {name: [] for name in commands}
            order = list(commands)
            for iteration in range(args.samples + 1):
                for name in order:
                    start = perf_counter()
                    observed = check(name)
                    elapsed = perf_counter() - start
                    if observed != expected[name]:
                        raise SystemExit(f"{case} failed for {name}\n{observed!r}")
                    if iteration:
                        samples[name].append(elapsed)
                order = order[1:] + order[:1]
            for name, times in samples.items():
                print(f"{case:8} {name:12} {median(times) * 1000:8.2f} ms")


if __name__ == "__main__":
    main()
