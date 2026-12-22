"""Rank diagnostic differences and suggest guards from a compare_conformance.py JSONL report.

Counts overlap when a configuration has several different causes. "Only" counts
configurations with just the indicated diagnostic difference, a useful starting
point for focused checks. Always rerun the full comparison before publishing.
"""

import argparse
from collections import Counter, defaultdict
import json
from os.path import commonprefix
from pathlib import Path
import re


HEADER = re.compile(r"^(?:.*\(\d+,\d+\): )?error (TS\d+): (.*)$", re.MULTILINE)
PRIMITIVES = set("any bigint boolean never null number object string symbol this undefined unknown void".split())


def diagnostics(output):
    """Count complete messages, including position and indented explanations."""
    headers = list(HEADER.finditer(output))
    ends = [h.start() for h in headers[1:]] + [len(output)]
    return Counter(output[h.start():end].rstrip("\r\n") for h, end in zip(headers, ends))


def normalize(message):
    def quoted(match):
        atom = match[1]
        if atom in PRIMITIVES:
            return atom
        if atom.endswith("[]"):
            return "<array>"
        if atom.startswith("{"):
            return "<object>"
        if " | " in atom:
            return "<union>"
        if "=>" in atom:
            return "<function>"
        return "_"

    return re.sub(r"\b\d+\b", "#", re.sub(r"'([^']*)'", quoted, message))


def differences(row):
    expected, actual = row["reference"], row["candidate"]
    left, right = diagnostics(expected["stdout"]), diagnostics(actual["stdout"])
    result = Counter()
    for side, delta in (("missing", left - right), ("extra", right - left)):
        for message, count in delta.items():
            code, title = HEADER.match(message).groups()
            result[side, code, normalize(title)] += count
    if not result:
        if expected["stderr"] != actual["stderr"]:
            reason = "stderr"
        elif expected["stdout"] != actual["stdout"]:
            reason = "order or other output"
        else:
            reason = "exit" if expected["exit"] != actual["exit"] else "raw bytes"
        result["other", "", reason] = 1
    return result


def family(case):
    path = Path(case)
    # The flat compiler directory holds many unrelated tests. Prefer siblings
    # sharing a name prefix there, even when thousands have identical options.
    words = re.sub(r"([a-z])([A-Z])", r"\1 \2", path.stem)
    return str(path.parent), re.findall("[a-z]+", words.lower())


def rank(rows, guard_count=2):
    counts = Counter()
    matched = defaultdict(list)
    different = []
    for row in rows:
        counts[row["status"]] += 1
        flags = json.dumps(row["options"], sort_keys=True)
        folder, words = family(row["case"])
        key = (flags, folder, words[0] if folder == "compiler" and words else "")
        if not row["exact_match"]:
            different.append((row["case"], key, words, row))
        elif row["status"] == "match":
            matched[key].append((words, row["case"]))

    groups = defaultdict(list)
    for case, key, words, row in sorted(different, key=lambda item: item[:2]):
        nearby = []
        for other, path in matched[key]:
            if path == case:
                continue
            prefix = commonprefix([words, other])
            if prefix or key[1].startswith("conformance/"):
                nearby.append((-len(prefix), len(other), path))
        guards = [path for _, _, path in sorted(nearby)[:guard_count]]
        delta = differences(row)
        for cause, count in delta.items():
            groups[cause].append({"case": case, "options": row["options"], "status": row["status"],
                                  "count": count, "only": len(delta) == 1, "guards": guards})

    clusters = []
    for (side, code, cause), cases in groups.items():
        clusters.append({"side": side, "code": code, "cause": cause, "configurations": len(cases),
                         "only": sum(c["only"] for c in cases), "occurrences": sum(c["count"] for c in cases),
                         "cases": cases})
    clusters.sort(key=lambda c: (-c["only"], -c["configurations"], c["occurrences"],
                                 c["side"], c["code"], c["cause"]))
    return {"statuses": dict(counts), "different": len(different), "clusters": clusters}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--guards", type=int, default=2, help="exact matches per case with identical options")
    parser.add_argument("--limit", type=int, default=12, help="number of clusters in the text preview")
    parser.add_argument("--json", action="store_true", help="print all clusters, cases and guards")
    args = parser.parse_args()
    if args.guards < 0 or args.limit < 1:
        parser.error("require --guards >= 0 and --limit >= 1")
    with args.report.open(encoding="utf-8") as file:
        result = rank(map(json.loads, file), args.guards)
    if args.json:
        print(json.dumps(result, sort_keys=True))
        return
    print(result["different"], "differing configurations", json.dumps(result["statuses"], sort_keys=True))
    for c in result["clusters"][:args.limit]:
        print(f'{c["configurations"]:4} rows ({c["only"]} only, {c["occurrences"]} occurrences)'
              f' {c["side"]} {c["code"]} {c["cause"]}')
        example = min(c["cases"], key=lambda r: (not r["only"], r["count"]))
        print("    ", example["case"], json.dumps(example["options"], sort_keys=True))
        for guard in example["guards"]:
            print("      guard", guard)


if __name__ == "__main__":
    main()
