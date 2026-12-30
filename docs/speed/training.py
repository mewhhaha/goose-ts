"""Compare saved wtime training counts for one exact Wasm module."""

import argparse
import gzip
import json
from pathlib import Path
import subprocess
import tempfile

from blocks import HERE, build_reader, summarize
from compare import digest
from hotspots import source_hashes, wasm_names


def difference(before, after):
    # Both files went through wtime's module check. Indices therefore
    # identify the same functions, even when two names happen to match.
    def totals(data):
        return {r["index"]: r["instructions"] for r in data["bodies"] if "instructions" in r}

    a, b = totals(before), totals(after)
    names = {r["index"]: r["name"] for data in (before, after) for r in data["bodies"]}
    changes = []
    for i in sorted(a.keys() | b.keys()):
        x, y = a.get(i, 0), b.get(i, 0)
        if x != y:
            changes.append(dict(index=i, name=names[i], before=x, after=y, delta=y - x))
    changes.sort(key=lambda row: -abs(row["delta"]))
    delta = after["instructions"] - before["instructions"]
    if sum(r["delta"] for r in changes) != delta:
        raise ValueError("instruction total differs from its breakdown")
    return dict(instruction_delta=delta, absolute_deltas=sum(abs(r["delta"]) for r in changes),
                changed_functions=len(changes), largest=changes[:20])


def compare_profiles(wasm, files, reader, names_from, tmp):
    sources = dict(wasm=wasm, names=names_from, reader=reader)
    hashes = source_hashes(**sources)
    names = wasm_names(wasm, required=False, names_from=names_from)
    profiles = []
    for path in files:
        data = path.read_bytes()
        if path.suffix == ".gz":
            data = gzip.decompress(data)
        # Decode an immutable copy. The training binary adds to its own
        # file on each invocation, even when just listing project files.
        counts = tmp / "counts"
        counts.write_bytes(data)
        table = subprocess.check_output([reader, "--allow-files", "/", "--", wasm, counts], text=True)
        result = summarize(table, names)
        row = dict(path=str(path), counts_sha256=digest(data), instructions=result["instructions"],
                   visits=sum(r.get("visits", 0) for r in result["bodies"]))
        if "coverage" in result:
            row["coverage"] = result["coverage"]
        if profiles:
            row["relative_to_first"] = difference(first, result)
        else:
            first = result
        profiles.append(row)
    if hashes != source_hashes(**sources):
        raise ValueError("module, reader or symbols changed during analysis")
    return dict(**hashes, profiles=profiles)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wasm", type=Path)
    parser.add_argument("counts", type=Path, nargs="+", help="completed training files, optionally gzipped")
    parser.add_argument("--names-from", type=Path, help="copy of this module with a Wasm name section")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--wtime", type=Path, help="source directory matching the installed wtime-aot")
    source.add_argument("--reader", type=Path, help="reuse a reader from blocks.py built with the same wtime")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        if args.reader:
            reader = args.reader.resolve()
        else:
            build_reader(args.wtime or HERE.parents[2] / "wtime", tmp)
            reader = tmp / "reader"
        report = compare_profiles(args.wasm.resolve(), args.counts, reader, args.names_from, tmp)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
