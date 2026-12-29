"""Find hot functions in ts-goose without using the traced runs as benchmarks."""

import argparse
from bisect import bisect_right
from collections import Counter
import io
import json
import os
from pathlib import Path
import re
import subprocess

from compare import check_reference, command, digest, expect, flags_for, project_options, select_projects

HERE = Path(__file__).resolve().parent
HOST = HERE.parents[1] / "tools/port/v8.mjs"


def wasm_names(path):
    def number():
        result = 0
        for shift in range(0, 35, 7):
            byte = stream.read(1)[0]
            result |= (byte & 127) << shift
            if byte < 128:
                return result
        raise ValueError("invalid u32")

    def string():
        return stream.read(number()).decode()

    def sections(end):
        while stream.tell() < end:
            kind = stream.read(1)[0]
            size = number()
            start = stream.tell()
            yield kind, start + size
            stream.seek(start + size)

    data = path.read_bytes()
    stream = io.BytesIO(data)
    if stream.read(8) != b"\0asm\1\0\0\0":
        raise ValueError("invalid module header")
    for section, end in sections(len(data)):
        if section == 0 and string() == "name":
            for subsection, _ in sections(end):
                if subsection == 1:
                    return {number(): string() for _ in range(number())}
    raise ValueError("missing Wasm names, build with PROFILE=1")


def addresses(build, names):
    # The snapshot uses the same machine code and addresses as tsc-plain.
    entries = {}
    for line in (build / "tsc-plain.map").read_text().splitlines():
        pc, index = line.split()
        pc = int(pc, 16)
        entries[pc] = "(shared stub)" if pc in entries else names.get(int(index), f"function[{index}]")
    if not entries:
        raise ValueError("empty function map")
    return list(zip(*sorted(entries.items())))


def native(samples, mapping):
    starts, names = mapping
    weights = Counter()
    processes = {}
    timeline = {}
    for line in samples.read_text().splitlines():
        pid, at, elapsed, address, number, advice = line.split()
        stamp, cpu = int(at), int(elapsed)
        if pid not in processes:
            processes[pid] = Counter()
            timeline[pid] = dict(first_ns=stamp, last_ns=stamp)
        if cpu < 0 or stamp < timeline[pid]["last_ns"]:
            raise ValueError(f"non-monotone clock for process {pid}")
        timeline[pid]["last_ns"] = stamp
        pc = int(address, 16)
        # A map has starts only. PCs in helpers/padding can belong to the preceding function.
        if not pc:
            name = "(unsampled)"
        elif number == "28":  # Linux x86-64 madvise
            kind = {"14": "HUGEPAGE", "15": "NOHUGEPAGE", "22": "POPULATE_READ", "25": "COLLAPSE"}
            name = "kernel: madvise " + kind.get(advice, advice)
        elif number != "-1":
            name = "kernel: syscall " + number
        elif pc < starts[0] or pc >= starts[-1]:
            name = "(outside map)"
        else:
            name = names[bisect_right(starts, pc) - 1]
        weights[name] += cpu
        processes[pid][name] += cpu
    for pid, counts in processes.items():
        timeline[pid]["top_cpu_ns"] = dict(counts.most_common(10))
    totals = {pid: counts.total() for pid, counts in processes.items()}
    return weights, dict(process_cpu_ns=totals, timeline=timeline)


def v8(directory, names):
    # Node records both the launcher, which mostly waits, and the worker.
    weights = Counter()
    inclusive = Counter()
    found = 0
    for path in directory.glob("*.cpuprofile"):
        profile = json.loads(path.read_text())
        frames = {node["id"]: node["callFrame"] for node in profile["nodes"]}
        if not any(frame["url"].startswith("wasm:") for frame in frames.values()):
            continue
        found += 1
        parent = {child: node["id"] for node in profile["nodes"] for child in node.get("children", [])}
        labels = {}
        for node, frame in frames.items():
            label = frame["functionName"] or "(anonymous)"
            if frame["url"].startswith("wasm:"):
                match = re.fullmatch(r"(?:wasm-function\[(\d+)\]|\$func(\d+))", label)
                if match:
                    label = names.get(int(match[1] or match[2]), label)
            else:
                label = "host: " + label
            labels[node] = label
        for leaf, count in Counter(profile["samples"]).items():
            weights[labels[leaf]] += count
            # A recursive call chain contributes only once to each function.
            stack = {labels[leaf]}
            while leaf in parent:
                leaf = parent[leaf]
                stack.add(labels[leaf])
            for label in stack:
                inclusive[label] += count
    if found != 1:
        raise ValueError(f"expected one Wasm worker profile, found {found}")
    return weights, inclusive, json.loads((directory / "trace.json").read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("build", type=Path, help="directory made with PROFILE=1")
    parser.add_argument("--out", type=Path, required=True, help="new directory for raw profiles and summary")
    project_options(parser, one=True)
    parser.add_argument("--node", help="use this Node executable to profile V8 instead of native")
    parser.add_argument("--prepared", action="store_true", help="profile the V8 library.wasm image in BUILD")
    parser.add_argument("--plain", action="store_true", help="profile the native executable before library preparation")
    parser.add_argument("--reference", help="tsc to obtain the exact expected diagnostics (default assumes clean)")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--interval-us", type=int, default=1000, help="mean sampling interval in microseconds")
    parser.add_argument("--single", action="store_true", help="add --singleThreaded")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    if args.prepared and not args.node or args.plain and args.node:
        parser.error("--prepared needs --node and --plain needs a native build")
    if not 100 <= args.interval_us <= 100000:
        parser.error("--interval-us must be between 100 and 100000")
    root, build, out = (p.resolve() for p in (args.root, args.build, args.out))
    projects, configs = select_projects(root, args, parser, one=True)
    (project, config), = projects.items()
    cwd = root / config.parent
    wasm = build / ("library.wasm" if args.prepared else "tsc.wasm")
    binary = build / ("tsc-plain" if args.plain else "tsc")
    names = wasm_names(wasm)
    out.mkdir(parents=True)
    report = dict(wasm_sha256=digest(wasm.read_bytes()), project=project, single=args.single,
                  prepared=args.prepared if args.node else not args.plain,
                  interval_us=args.interval_us, cpus=sorted(os.sched_getaffinity(0)),
                  units="V8 samples" if args.node else "CPU ns", runs=[])
    if not args.node:
        mapping = addresses(build, names)
        report["binary_sha256"] = digest(binary.read_bytes())
        report["map_sha256"] = digest((build / "tsc-plain.map").read_bytes())
        subprocess.run(["cc", "-O2", HERE / "sample.c", "-o", out / "sample"], check=True)
    else:
        report["host_sha256"] = digest(HOST.read_bytes())
        report["node_command"] = command(args.node)
    flags = flags_for(config) + (["--singleThreaded"] if args.single else [])
    report["flags"] = flags
    total = Counter()
    inclusive = Counter()
    with configs:
        expected = (0, b"", b"")
        if args.reference:
            oracle = command(args.reference)
            version = subprocess.run(oracle + ["--version"], capture_output=True, timeout=120)
            expect("reference", (version.returncode, version.stdout, version.stderr), (0, b"Version 7.1.2\n", b""))
            ref = subprocess.run(oracle + flags_for(config), cwd=cwd, capture_output=True, timeout=300)
            expected = (ref.returncode, ref.stdout, ref.stderr)
            check_reference(expected)
        for i in range(args.runs):
            dest = out / str(i)
            dest.mkdir()
            if args.node:
                cmd = [*report["node_command"], "--cpu-prof", f"--cpu-prof-interval={args.interval_us}",
                       f"--cpu-prof-dir={dest}", HOST, wasm]
            else:
                cmd = [out / "sample", dest / "pc.tsv", str(args.interval_us),
                       binary, "--allow-files", "/", "--allow-fork", "--"]
            env = None
            if args.node:
                env = {**os.environ, "TS_GOOSE_TRACE": str(dest / "trace.json")}
            run = subprocess.run(cmd + flags, cwd=cwd, env=env, capture_output=True, timeout=300)
            expect(f"profile run {i}", (run.returncode, run.stdout, run.stderr), expected)
            if args.node:
                weights, callers, details = v8(dest, names)
                inclusive.update(callers)
            else:
                weights, details = native(dest / "pc.tsv", mapping)
            report["runs"].append(dict(total=weights.total(), **details))
            total.update(weights)
    if total.total() == 0:
        raise ValueError("no samples")
    report["self"] = dict(total.most_common())
    if args.node:
        report["inclusive"] = dict(inclusive.most_common())
    else:
        report["sampled_fraction"] = 1 - total["(unsampled)"] / total.total()
    (out / "summary.json").write_text(json.dumps(report, indent=1) + "\n")
    for name, value in total.most_common(30):
        print(f"{100 * value / total.total():5.2f}%  {name}")


if __name__ == "__main__":
    main()
