"""Compare two verified blocks.py summaries by function name."""

import argparse
from collections import Counter
from pathlib import Path
import sys

from analyze import read_report


def changes(before, after, metric, *, allow_incomplete=False):
    for key in ("project", "inputs_sha256", "file_order_sha256", "candidate_order_sha256",
                "reference_sha256", "stdout_sha256"):
        if not before.get(key) or before[key] != after.get(key):
            raise ValueError(f"missing or different {key}")
    if before.get("reference_exit") not in (0, 2) or before["reference_exit"] != after.get("reference_exit"):
        raise ValueError("missing or different reference exit status")
    if before["command"][1:] != after["command"][1:]:
        raise ValueError("different flags")

    def totals(data):
        if not data.get("repeated") or "--singleThreaded" not in data["command"]:
            raise ValueError("use blocks.py --single --verify for both counts")
        if data.get("coverage", {}).get("gaps") and not allow_incomplete:
            raise ValueError("more direct calls than entries. Check coverage.gaps or use --allow-incomplete to diagnose")
        if metric == "opcodes":
            counts = Counter(data.get("opcodes", {}))
            if not counts or counts.total() != data["instructions"]:
                raise ValueError("missing or incomplete opcode counts")
            return counts
        # A name may label several generated bodies. Function indices change
        # between builds, so even equal indices cannot match unnamed bodies.
        counts = Counter()
        for body in data["bodies"]:
            name = body["name"]
            counts["(unnamed)" if name.startswith("function[") else name] += body.get(metric, 0)
        if metric == "instructions" and counts.total() != data["instructions"]:
            raise ValueError("instruction total differs from its breakdown")
        return counts

    old, new = totals(before), totals(after)
    rows = [(new[k] - old[k], k, old[k], new[k]) for k in sorted(old.keys() | new.keys()) if new[k] != old[k]]
    return old.total(), new.total(), sorted(rows, key=lambda row: -abs(row[0]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--allow-incomplete", action="store_true", help="diagnose profiles with missing entry counts")
    parser.add_argument("--metric", default="instructions",
                        choices=["instructions", "memory", "entries", "visits", "direct_calls", "opcodes"])
    args = parser.parse_args()
    before, after = read_report(args.before), read_report(args.after)
    for path, data in ((args.before, before), (args.after, after)):
        if "coverage" not in data:
            print(f"{path}: no entry coverage check in this profile", file=sys.stderr)
        elif data["coverage"]["gaps"]:
            print(f"{path}: entry deficit {data['coverage']['entry_deficit']:,}", file=sys.stderr)
    old, new, rows = changes(before, after, args.metric, allow_incomplete=args.allow_incomplete)
    change = f" ({new / old - 1:+.2%})" if old else ""
    print(f'{before["project"]} {args.metric}  {old:,} -> {new:,}{change}')
    print("         before           after           delta  name")
    for delta, name, a, b in rows[:20]:
        print(f"{a:15,} {b:15,} {delta:+15,}  {name}")


if __name__ == "__main__":
    main()
