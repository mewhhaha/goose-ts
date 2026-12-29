"""Check CPU balance before timing compilers. Never adjust times by these numbers."""

import argparse
import json
import os
from pathlib import Path
import random
import statistics
import subprocess
import tempfile

import compare


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--group", action="append", required=True, help="comma-separated logical CPUs, e.g. 0,1,2,3")
    parser.add_argument("--rounds", default=4, type=int)
    parser.add_argument("--seed", default=2911, type=int)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    cpus = sorted(os.sched_getaffinity(0))
    groups = []
    for text in args.group:
        try:
            group = sorted(map(int, text.split(",")))
        except ValueError:
            parser.error(f"invalid CPU group {text!r}")
        if len(set(group)) != len(group) or not set(group) <= set(cpus) or group in groups:
            parser.error(f"need distinct CPU sets within the current affinity {cpus}")
        groups.append(group)
    if args.rounds < 1:
        parser.error("need at least one round")

    compare.subreaper()
    results = []
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp, args.out.open("x") as stream:
        binary = Path(tmp).resolve() / "calibrate"
        source = Path(__file__).with_suffix(".c")
        subprocess.run(["cc", "-O2", source, "-o", binary], check=True)
        for i in range(args.rounds):
            for group in random.Random(args.seed + i).sample(groups, len(groups)):
                row, (code, out, err) = compare.invoke([str(binary), *map(str, group)], Path.cwd(), 120)
                processes = sorted([int(x) for x in line.split()] for line in out.splitlines())
                if code or err or [p[0] for p in processes] != group or any(len(p) != 4 for p in processes):
                    raise ValueError(f"calibration failed for CPUs {group}, exit {code}, {err!r}")
                results.append(dict(group=group, processes=processes, **row))
        json.dump(dict(cpus=cpus, cpu=compare.processor(), cpu_max=compare.read(compare.CGROUP / "cpu.max"),
                       rounds=args.rounds, seed=args.seed, ticks_per_second=os.sysconf("SC_CLK_TCK"),
                       source_sha256=compare.digest(source.read_bytes()), binary_sha256=compare.digest(binary.read_bytes()),
                       results=results), stream, indent=1)
        stream.write("\n")

    for group in groups:
        samples = [r["processes"] for r in results if r["group"] == group]
        print(f"CPUs {group}, median wall ms",
              [round(statistics.median(p[1] for p in runs) / 1e6, 1) for runs in zip(*samples)])


if __name__ == "__main__":
    main()
