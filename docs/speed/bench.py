"""Measure the README charts on an idle Linux host.

For the published charts use `bench.py record` with the commands in reproduce.md.
This runs compare.py on the six T3 projects with ordered file and project error
checks. Use charts.py --reports to audit the two reports and regenerate the
medians, SVGs and README together.

The older --chart mode only compares error counts. It writes results.json
directly and accepts several candidate commands under a single tool name,
keeping the fastest median for each project. For example, with absolute paths

python3 -B docs/speed/bench.py T3_CODE --chart checks --rounds 7 --tool "ts-goose=.../ts-goose" --tool "tsc=.../tsc"

Both paths disable the Effect plugin and composite builds so every launch
checks the project with no saved project state.
"""

import argparse
from contextlib import contextmanager, ExitStack
import datetime
import json
import os
import re
import shlex
import statistics
import subprocess
import sys
import time
from pathlib import Path

PROJECTS = ["packages/contracts", "packages/shared", "packages/client-runtime", "apps/mobile", "apps/web", "apps/server"]
CONFIG = "tsconfig.bench.tmp.json"
BASE = "tsconfig.base.bench.tmp.json"
RESULTS = Path(__file__).with_name("results.json")
# A string, which stays, or a comment, which goes.
COMMENT = re.compile(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/', re.DOTALL)
TRAILING_COMMA = re.compile(r'("(?:\\.|[^"\\])*")|,(?=\s*[}\]])')


def read_config(path):
    text = path.read_text()
    for pattern in (COMMENT, TRAILING_COMMA):
        text = pattern.sub(lambda match: match[1] or "", text)
    config = json.loads(text)
    config.get("compilerOptions", {}).pop("plugins", None)
    return config


def configurations(root, projects):
    base = read_config(root / "tsconfig.base.json")
    # In newer versions the plugin has a file of its own.
    if base.get("extends") == "./tsconfig.effect.json":
        del base["extends"]
    yield root / BASE, base
    for project in projects:
        config = read_config(root / project / "tsconfig.json")
        extends = config.get("extends", [])
        extends = [extends] if isinstance(extends, str) else extends
        config["extends"] = [name.replace("tsconfig.base.json", BASE) if name.startswith("../../") else name
                             for name in extends if name != "../../tsconfig.effect.json"]
        yield root / project / CONFIG, config


@contextmanager
def temporary_configs(root, projects):
    """Keep the original resolution directories. Never overwrite another run's files."""
    with ExitStack() as stack:
        for path, config in configurations(root, projects):
            with path.open("x") as stream:
                stack.callback(path.unlink, missing_ok=True)
                json.dump(config, stream)
        yield


def processor():
    match = re.search(r"model name\s*: (.*)", Path("/proc/cpuinfo").read_text())
    return match[1] if match else "unknown"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("root", type=Path)
    parser.add_argument("--chart", choices=["checks", "wasm"], required=True)
    parser.add_argument("--tool", action="append", required=True, help="NAME=COMMAND")
    parser.add_argument("--version", action="append", default=[], help="NAME=TEXT")
    parser.add_argument("--project", action="append", choices=PROJECTS, help="only these projects, and keep the times of the others")
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--limit", type=float, default=120, help="seconds until a run has failed")
    args = parser.parse_args()
    root = args.root.resolve()
    tools = [(name, shlex.split(command)) for name, _, command in (item.partition("=") for item in args.tool)]
    results = json.loads(RESULTS.read_text()) if RESULTS.exists() else {}
    if not args.project:
        results.pop(args.chart, None)
    section = results.setdefault(args.chart, {"projects": {}})
    section["date"] = datetime.date.today().isoformat()
    section["processor"] = f"{processor()}, {os.cpu_count()} threads"
    section["versions"] = dict(item.split("=", 1) for item in args.version)
    section["t3code"] = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, capture_output=True, text=True, check=True).stdout.strip()
    with temporary_configs(root, args.project or PROJECTS):
        for project in args.project or PROJECTS:
            shared = ["-p", CONFIG, "--noEmit", "--incremental", "false", "--composite", "false"]
            times = [[] for _ in tools]
            failures = {}
            late = set()
            expected = None
            # The first round fills the caches of the system.
            for turn in range(args.rounds + 1):
                for number, (name, command) in enumerate(tools):
                    if number in failures:
                        continue
                    pretty = ["--no-pretty"] if "check" in command else ["--pretty", "false"]
                    start = time.perf_counter()
                    try:
                        run = subprocess.run([*command, *shared, *pretty], cwd=root / project, capture_output=True, text=True, timeout=args.limit)
                    except subprocess.TimeoutExpired:
                        # tsc hung once in some hundred runs, so only the second time counts.
                        if number in late:
                            failures[number] = f"no result after {args.limit:.0f} s"
                        late.add(number)
                        continue
                    seconds = time.perf_counter() - start
                    # bun check ends with 1 where tsc ends with 2.
                    result = (run.returncode != 0, len(re.findall(r"\berror TS\d+", run.stdout)))
                    expected = expected or result
                    if result != expected:
                        failures[number] = f"exit code {run.returncode} and {result[1]} errors, not {expected[1]} errors"
                    elif turn > 0:
                        times[number].append(seconds)
            row = {}
            for number, (name, command) in enumerate(tools):
                options = " ".join(part for part in command[1:] if part.startswith("--") or part.isdigit())
                if number in failures:
                    row.setdefault(name, {"failed": failures[number]})
                    print(f"{project} {name}: {failures[number]}", flush=True)
                    continue
                median = statistics.median(times[number])
                print(f"{project} {name} {options}: {median:.3f} ({min(times[number]):.3f} to {max(times[number]):.3f})", flush=True)
                if median < row.get(name, {}).get("seconds", float("inf")):
                    row[name] = {"seconds": round(median, 4), "options": options}
            section["projects"][project] = row
    section["projects"] = {name: section["projects"][name] for name in PROJECTS if name in section["projects"]}
    RESULTS.write_text(json.dumps(results, indent=1) + "\n")


if __name__ == "__main__":
    if sys.argv[1:2] == ["record"]:
        import compare
        sys.argv[1:2] = ["--require-order", "--project-error"]
        compare.main()
    else:
        main()
