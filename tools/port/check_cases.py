"""Checks small programs that a faster way of this port once got wrong, each in a full check.

python3 -B tools/port/check_cases.py DIRECTORY-OF-BUILD
python3 -B tools/port/check_cases.py --renew TSC

The second form writes what the original TypeScript 7.1.2 compiler prints next to each program in cases/. Most of them
assign a type to another one, so that the error names it. They came from comparing types in TypeScript's own test
programs, which report few of them.
"""

import argparse
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

CASES = Path(__file__).resolve().parent / "cases"
OPTIONS = ("--pretty false --ignoreConfig --noEmit --strict --target esnext --module esnext --moduleResolution bundler "
           "--moduleDetection force --jsx preserve --experimentalDecorators").split() + ["--types", ""]


def check(program, case, *options):
    done = subprocess.run([program, *OPTIONS, *options, case.name], cwd=CASES, capture_output=True, text=True, timeout=60)
    return f"{done.stdout}{done.stderr}exit {done.returncode}\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", type=Path, nargs="?")
    parser.add_argument("--renew", type=Path, metavar="TSC")
    arguments = parser.parse_args()
    cases = sorted(CASES.glob("*.ts"))
    if arguments.renew:
        for case in cases:
            case.with_suffix(".txt").write_text(check(arguments.renew.resolve(), case))
        return
    if not arguments.build:
        parser.error("name a build")
    program = arguments.build.resolve() / "ts-goose"
    runs = [(case, options) for case in cases for options in ((), ("--singleThreaded",))]
    with ThreadPoolExecutor(4) as pool:
        found = pool.map(lambda run: check(program, run[0], *run[1]), runs)
    wrong = 0
    for (case, options), output in zip(runs, found):
        expected = case.with_suffix(".txt").read_text()
        if output != expected:
            wrong += 1
            print(f"{case.name} {' '.join(options)}\n  found    {output!r}\n  expected {expected!r}")
    print(f"{wrong} of {len(runs)} failed" if wrong else f"All {len(runs)} matched")
    raise SystemExit(wrong > 0)


if __name__ == "__main__":
    main()
