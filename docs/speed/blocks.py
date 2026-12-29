"""Count work in a separate wtime build. Never time the instrumented binary."""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from compare import (command, digest, expect, flags_for, invoke, profile_inputs, project_options,
                     select_projects, subreaper)
from hotspots import source_hashes, wasm_names

HERE = Path(__file__).resolve().parent


def build_reader(wtime, out):
    # Use wtime's own decoder, hash check and control-flow graph. Copy the
    # sources to give the reader the same import root without editing wtime.
    with tempfile.TemporaryDirectory() as tmp, (out / "build.log").open("w") as log:
        def run(*cmd):
            subprocess.run(cmd, check=True, stdout=log, stderr=subprocess.STDOUT)

        src = Path(tmp) / "src"
        shutil.copytree(wtime / "src", src)
        shutil.copy(HERE / "blocks.goose", src)
        run("goosew", src / "blocks.goose", "-O2", "--wasm-memory64", "--wasm-fixed-regions",
            "--target", "wasm-direct", "--wasm-max-pages", "1048576", "--wasm-outline",
            "--reachable-program", "-o", out / "reader.wasm")
        run("wtime-aot", out / "reader.wasm", "-o", out / "reader", "--backend", "x64")


def build_counter(wasm, out):
    with (out / "build.log").open("a") as log:
        subprocess.run(["wtime-aot", wasm, "--backend", "x64", "--target-cpu", "x86-64-v3", "--whole-program",
                        "--optimize", "--native-stack-mib", "4096", "--huge-pages", "--unsafe-no-memory-checks",
                        "--count-blocks", out / "current", "-o", out / "counting"], check=True, stdout=log, stderr=log)


def summarize(table, names):
    rows = {}
    callers = defaultdict(Counter)
    opcodes = {}
    imports = None
    for line in table.splitlines():
        kind, index, *values = line.split()
        i = int(index)
        if kind == "functions":
            if imports is not None or i < 0 or len(values) != 1 or int(values[0]) <= 0:
                raise ValueError(f"invalid function counts: {line}")
            imports, defined = i, int(values[0])
            continue
        if kind == "opcode":
            if not 0 <= i <= 65535 or i in opcodes or len(values) != 1 or int(values[0]) <= 0:
                raise ValueError(f"invalid opcode row: {line}")
            opcodes[i] = int(values[0])
            continue
        row = rows.setdefault(i, dict(index=i, name=names.get(i, f"function[{i}]")))
        if kind == "body":
            if "entries" in row:
                raise ValueError(f"duplicate body: {i}")
            row.update(zip(("entries", "visits", "instructions", "memory"), map(int, values), strict=True))
        elif kind == "calls":
            if "direct_calls" in row or len(values) != 1 or int(values[0]) <= 0:
                raise ValueError(f"invalid direct calls: {line}")
            row["direct_calls"] = int(values[0])
        elif kind == "caller":
            caller, count = map(int, values)
            if count <= 0:
                raise ValueError(f"invalid caller: {line}")
            callers[i][caller] += count
        else:
            raise ValueError(f"unknown row: {line}")
    for i, sources in callers.items():
        if sources.total() != rows[i].get("direct_calls"):
            raise ValueError(f"caller counts disagree for function {i}")
        rows[i]["callers"] = [dict(index=j, name=names.get(j, f"function[{j}]"), calls=n)
                              for j, n in sources.most_common()]
    total = sum(row.get("instructions", 0) for row in rows.values())
    if not total:
        raise ValueError("no block counts")
    result = dict(instructions=total, bodies=sorted(rows.values(), key=lambda row: -row.get("instructions", 0)))
    if imports is not None:
        # A call to an import has no Wasm entry to count. Conversely a
        # function may have *more* entries than direct calls (indirect calls,
        # exports). The reverse is evidence to investigate, even if a repeat
        # produced exactly the same bytes.
        missing = []
        for i, row in rows.items():
            if not 0 <= i < imports + defined or (i < imports and "entries" in row):
                raise ValueError(f"invalid function index: {i}")
            if "direct_calls" in row and "callers" not in row:
                raise ValueError(f"missing callers for function {i}")
            for caller in row.get("callers", []):
                if "entries" not in rows.get(caller["index"], {}):
                    raise ValueError(f"missing caller body: {caller['index']}")
            gap = row.get("direct_calls", 0) - row.get("entries", 0)
            if i >= imports and gap > 0:
                missing.append(dict(index=i, name=row["name"], deficit=gap))
        missing.sort(key=lambda r: (-r["deficit"], r["index"]))
        result["coverage"] = dict(imports=imports, defined=defined, gaps=missing,
                                  entry_deficit=sum(r["deficit"] for r in missing))
    if opcodes:
        if sum(opcodes.values()) != total:
            raise ValueError("opcode counts disagree with instruction total")
        for field, codes in (("memory", range(0x28, 0x3f)), ("direct_calls", (0x10, 0x12))):
            if sum(opcodes.get(code, 0) for code in codes) != sum(r.get(field, 0) for r in rows.values()):
                raise ValueError(f"opcode counts disagree with {field}")
        result["opcodes"] = {f"0x{code:02x}": n for code, n in opcodes.items()}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("build", type=Path, help="build directory or exact .wasm file to instrument")
    parser.add_argument("--names-from", type=Path, help="copy of the exact module with a Wasm name section")
    parser.add_argument("--out", type=Path, required=True, help="new directory for binaries, raw counts and summaries")
    parser.add_argument("--wtime", type=Path, default=HERE.parents[2] / "wtime", help="sources matching wtime-aot")
    parser.add_argument("--reference", required=True, help="native TypeScript 7.1.2 tsc")
    project_options(parser)
    parser.add_argument("--single", action="store_true", help="count a single checker without fork")
    parser.add_argument("--limit", type=int, default=600, help="maximum seconds for each invocation")
    parser.add_argument("--verify", action="store_true", help="repeat a single-checker run and require identical counters")
    parser.add_argument("--callers", action="append", default=[], metavar="FUNCTION",
                        help="also print the largest sources of direct calls to a named function")
    args = parser.parse_args()
    if args.limit < 1:
        parser.error("--limit must be positive")
    if args.verify and not args.single:
        parser.error("--verify needs --single because the order of parallel work can change")
    root, out = args.root.resolve(), args.out.resolve()
    wasm = args.build.resolve(strict=True)
    if wasm.is_dir():
        wasm /= "tsc.wasm"
    original = source_hashes(wasm=wasm, names=args.names_from)
    names = wasm_names(wasm, names_from=args.names_from)
    projects, configs = select_projects(root, args, parser)
    subreaper()
    out.mkdir(parents=True)
    build_reader(args.wtime, out)
    build_counter(wasm, out)
    empty = (out / "current").read_bytes()
    ref = command(args.reference)
    expect("reference", invoke(ref + ["--version"], root, 120)[1], (0, b"Version 7.1.2\n", b""))
    flags = ["--", "--singleThreaded"] if args.single else ["--allow-fork", "--"]
    with configs:
        for project, config in projects.items():
            cwd = root / config.parent
            tool = [str(out / "counting"), "--allow-files", "/", *flags]
            cmd = tool + flags_for(config)
            dest = out / project
            dest.mkdir(parents=True)
            print(project, flush=True)
            counts = dest / "counts"
            with profile_inputs(root, config, not args.config, ref, tool, flags_for(config), args.limit) as (expected, info):
                # The candidate's listing also runs the counting binary.
                # Reset its backing file before collecting any observations.
                for path in [counts, dest / "repeat"] if args.verify else [counts]:
                    (out / "current").write_bytes(empty)
                    _, actual = invoke(cmd, cwd, args.limit)
                    expect(project, actual, expected)
                    (out / "current").rename(path)
                (out / "current").write_bytes(empty)
            if args.verify and counts.read_bytes() != (dest / "repeat").read_bytes():
                raise ValueError(f"{project}: single-checker block counts changed between runs")
            table = subprocess.check_output([out / "reader", "--allow-files", "/", "--", wasm, counts], text=True)
            report = summarize(table, names)
            coverage = report["coverage"]
            if coverage["gaps"]:
                print(f"{project}: {coverage['entry_deficit']:,} more direct calls than entries across "
                      f"{len(coverage['gaps'])} defined functions. Check coverage.gaps before comparing.",
                      file=sys.stderr)
            if original != source_hashes(wasm=wasm, names=args.names_from):
                raise ValueError("module or symbols changed while counting")
            report.update(info, **original, command=cmd, project=project,
                          counts_sha256=digest(counts.read_bytes()), repeated=args.verify)
            (dest / "summary.json").write_text(json.dumps(report, indent=1) + "\n")
            for row in report["bodies"][:15]:
                print(f'{row.get("instructions", 0):12} {row["name"]}')
            for row in report["bodies"]:
                if row["name"] in args.callers:
                    print(f'Direct calls to {row["name"]} [{row["index"]}]')
                    for caller in row.get("callers", [])[:10]:
                        print(f'{caller["calls"]:12} {caller["name"]}')


if __name__ == "__main__":
    main()
