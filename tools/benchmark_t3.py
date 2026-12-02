"""Time the five T3 project checks with ts-goose AOT and the pinned ts-rust binary."""

import argparse
from hashlib import sha256
from itertools import zip_longest
import json
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
from time import perf_counter

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from oracle_cache import native_oracle

PROJECTS = ("apps/server", "apps/web", "apps/mobile", "packages/client-runtime", "packages/shared")
CHECK_FLAGS = ("--noEmit", "--incremental", "false", "--composite", "false", "--pretty", "false")


def benchmark_project(directory, commands, samples, project_index, flags):
    observations = {}
    times = {name: [] for name in commands}
    runs = []
    stable = True
    for round_index in range(samples + 1):
        order = list(commands)
        if (project_index + round_index) % 2:
            order.reverse()
        for name in order:
            start = perf_counter()
            process = subprocess.run([*commands[name], *flags], cwd=directory, capture_output=True)
            elapsed = perf_counter() - start
            observation = (process.returncode, process.stdout, process.stderr)
            baseline = observations.setdefault(name, observation)
            if round_index:
                times[name].append(elapsed)
            diagnostics = re.findall(rb"\b(error|warning|suggestion|message) TS\d+:", process.stdout + process.stderr)
            runs.append({
                "round": round_index, "compiler": name, "wall_seconds": elapsed, "exit": process.returncode,
                "diagnostics": len(diagnostics), "errors": diagnostics.count(b"error"),
                "stdout_sha256": sha256(process.stdout).hexdigest(), "stderr_sha256": sha256(process.stderr).hexdigest(),
            })
            if observation != baseline:
                stable = False
                for stream, before, after in zip(("stdout", "stderr"), baseline[1:], observation[1:]):
                    if before == after:
                        continue
                    lines = zip_longest(before.splitlines(keepends=True), after.splitlines(keepends=True))
                    for line, (original, current) in enumerate(lines, 1):
                        if original != current:
                            runs[-1][stream + "_first_change"] = {
                                "line": line,
                                "warmup": original.decode(errors="replace") if original is not None else None,
                                "sample": current.decode(errors="replace") if current is not None else None,
                            }
                            break
    matches = observations["ts-goose"] == observations["ts-rust"]
    return {"medians": {name: median(values) for name, values in times.items()}, "stable": stable,
            "matches": matches, "runs": runs}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path, help="installed T3 Code checkout")
    parser.add_argument("--aot", type=Path, required=True, help="standalone ts-goose wtime executable")
    parser.add_argument("--samples", type=int, default=3, help="measured runs after one warmup (default 3)")
    parser.add_argument("--config", choices=("tsconfig.json", "tsconfig.noeffect.json"), default="tsconfig.json",
                        help="per-project config prepared by the T3 benchmark")
    parser.add_argument("--json", type=Path, help="write per-run times, statuses and stream hashes")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be at least 1")
    checkout = args.checkout.resolve(strict=True)
    flags = ("-p", args.config, *CHECK_FLAGS)
    for project in PROJECTS:
        if not (checkout / project / args.config).is_file():
            parser.error(f"missing {project}/{args.config} in {checkout}")
    oracle = native_oracle(ROOT / "build/oracle/node_modules/.bin/tsc-rs")
    if oracle is None:
        parser.error("install the pinned ts-rust oracle as described in README.md")
    commands = {"ts-goose": [args.aot.resolve(strict=True), "--allow-files", checkout, "--"], "ts-rust": [oracle]}
    results = {}
    print(f"{'Project':24} {'Goose (s)':>10} {'Rust (s)':>10}  Exit G/R  Diagnostics G/R  Output/status", flush=True)
    for index, project in enumerate(PROJECTS):
        row = benchmark_project(checkout / project, commands, args.samples, index, flags)
        results[project] = row
        first = {run["compiler"]: run for run in row["runs"] if run["round"] == 0}
        goose, rust = first["ts-goose"], first["ts-rust"]
        parity = "unstable" if not row["stable"] else ("match" if row["matches"] else "differ")
        print(f"{project:24} {row['medians']['ts-goose']:10.3f} {row['medians']['ts-rust']:10.3f}  "
              f"{goose['exit']}/{rust['exit']:<7} {goose['diagnostics']}/{rust['diagnostics']:<7}  {parity}", flush=True)
    totals = {name: sum(row["medians"][name] for row in results.values()) for name in commands}
    print(f"{'Sum of medians':24} {totals['ts-goose']:10.3f} {totals['ts-rust']:10.3f}")
    if args.json:
        args.json.write_text(json.dumps({"flags": flags, "projects": results, "sums": totals}, indent=2) + "\n")
    return 0 if all(row["stable"] and row["matches"] for row in results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
