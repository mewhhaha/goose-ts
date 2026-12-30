"""Find hot functions in ts-goose without using the traced runs as benchmarks."""

import argparse
from bisect import bisect_right
from collections import Counter
from contextlib import ExitStack
import io
import json
import os
from pathlib import Path
import random
import re
import struct
import subprocess

from compare import command, digest, expect, flags_for, profile_inputs, project_options, select_projects, subreaper

HERE = Path(__file__).resolve().parent
HOST = HERE.parents[1] / "tools/port/v8.mjs"


def source_hashes(**paths):
    return {f"{key}_sha256": digest(path.read_bytes()) for key, path in paths.items() if path is not None}


def wasm_names(path, *, required=True, names_from=None):
    """Resolve function indices, optionally from the same binary with a name section."""
    def byte():
        value = stream.read(1)
        if not value:
            raise ValueError("truncated Wasm section")
        return value[0]

    def number():
        result = 0
        for shift in range(0, 35, 7):
            part = byte()
            result |= (part & 127) << shift
            if part < 128 and result < 1 << 32:
                return result
        raise ValueError("invalid u32")

    def string(end):
        size = number()
        if stream.tell() + size > end:
            raise ValueError("truncated Wasm name")
        return stream.read(size).decode()

    def sections(end):
        while stream.tell() < end:
            start = stream.tell()
            kind = byte()
            size = number()
            stop = stream.tell() + size
            if stop > end:
                raise ValueError("truncated Wasm section")
            yield kind, start, stop
            stream.seek(stop)

    data = (names_from or path).read_bytes()
    stream = io.BytesIO(data)
    if stream.read(8) != b"\0asm\1\0\0\0":
        raise ValueError("invalid module header")
    names = None
    for section, start, end in sections(len(data)):
        if section == 0 and string(end) == "name":
            if names_from and data[:start] + data[end:] != path.read_bytes():
                raise ValueError("--names-from differs from the profiled module outside its name section")
            for subsection, _, stop in sections(end):
                if subsection == 1:
                    if names is not None:
                        raise ValueError("duplicate Wasm function name table")
                    size = number()
                    names = {number(): string(stop) for _ in range(size)}
                    if len(names) != size or stream.tell() != stop:
                        raise ValueError("invalid Wasm function name table")
    if names:
        return names
    if required or names_from:
        raise ValueError("missing Wasm names, build with PROFILE=1")
    return {}


def executable_segments(path):
    """Identify the executable load segments of a fixed-address x64 wtime binary."""
    data = path.read_bytes()
    if (len(data) < 64 or data[:7] != b"\x7fELF\x02\x01\x01"
            or struct.unpack_from("<HH", data, 16) != (2, 62)):
        raise ValueError(f"{path}: expected an x86-64 ELF executable")
    entry, offset = struct.unpack_from("<QQ", data, 24)
    size, count = struct.unpack_from("<HH", data, 54)
    if size != 56 or offset + size * count > len(data):
        raise ValueError(f"{path}: invalid program headers")
    segments = []
    for i in range(count):
        kind, flags, start, address, _, length, memory, _ = struct.unpack_from("<IIQQQQQQ", data, offset + i*size)
        if kind == 1 and flags & 1:  # PT_LOAD with PF_X
            if not 0 < length <= memory or start + length > len(data):
                raise ValueError(f"{path}: invalid executable segment")
            segments.append((address, address + length, digest(data[start:start+length])))
    if not any(start <= entry < end for start, end, _ in segments):
        raise ValueError(f"{path}: entry outside executable segments")
    return entry, sorted(segments)


def verify_code(plain, binary, starts):
    entry, segments = executable_segments(plain)
    if binary != plain and (entry, segments) != executable_segments(binary):
        raise ValueError("the snapshot and plain executable have different code or addresses")
    if not all(any(start <= pc < end for start, end, _ in segments) for pc in starts):
        raise ValueError("function map points outside executable code")
    return dict(entry=entry, segments=[dict(start=a, end=b, sha256=h) for a, b, h in segments])


def addresses(build, names):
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
    trace = json.loads((directory / "trace.json").read_text())
    if "allocations" in trace:
        raise ValueError("use --allocations for an instrumented module")
    return weights, inclusive, trace


def compilations(output, names):
    """Separate complete V8 compilation records from the compiler's diagnostics."""
    event = re.compile(
        rb"Compiled function (0x[0-9a-f]+)#(\d+) using (Liftoff|TurboFan), took \d+ \xce\xbcs and "
        rb"\d+(?: / \d+ max/total)? bytes; bodysize (\d+) codesize (\d+)(?: name [^\r\n]+)?\n")
    wrapper = re.compile(
        rb"Compiled WasmToJS wrapper wasm-to-js-\d+-[a-z]+-[a-z]+, took \d+ \xce\xbcs; codesize (\d+)\n")
    diagnostics = bytearray()
    sizes, modules = {}, set()
    code = Counter()
    tiers = {}
    wrappers = dict(events=0, code_bytes=0)
    for line in output.splitlines(keepends=True):
        match = event.fullmatch(line)
        if not match:
            if bridge := wrapper.fullmatch(line):
                wrappers["events"] += 1
                wrappers["code_bytes"] += int(bridge[1])
            else:
                diagnostics.extend(line)
            continue
        module, index, tier, body, generated = match.groups()
        index, body, generated = int(index), int(body), int(generated)
        tier = tier.decode()
        modules.add(module)
        if len(modules) != 1 or sizes.setdefault(index, body) != body:
            raise ValueError("inconsistent Wasm module or function size in V8 trace")
        code[f"{tier}: {names.get(index, f'function[{index}]')}"] += generated
        counts = tiers.setdefault(tier, dict(events=0, functions=set(), code_bytes=0))
        counts["events"] += 1
        counts["functions"].add(index)
        counts["code_bytes"] += generated
    if not code:
        raise ValueError("no V8 compilation records")
    for counts in tiers.values():
        counts["functions"] = len(counts["functions"])
    return bytes(diagnostics), code, dict(tiers=tiers, wasm_to_js=wrappers, distinct_functions=len(sizes),
                                         body_bytes=sum(sizes.values()), log_sha256=digest(output))


def allocations(directory, names):
    raw = (directory / "trace.json").read_bytes()
    trace = json.loads(raw)
    trace["trace_sha256"] = digest(raw)
    if "allocations" not in trace:
        raise ValueError("--allocations requires V8=1 ALLOC_PROFILE=1")
    data = trace["allocations"]
    if data["step"] != 8192 or not 0 <= data["offset"] < data["step"]:
        raise ValueError("invalid allocation sampling interval or offset")
    labels = []
    for frame in data.pop("frames"):
        i = int(re.search(r"wasm-function\[(\d+)\]", frame)[1])
        labels.append(names.get(i, f"wasm-function[{i}]"))
    weights, inclusive = Counter(), Counter()
    paths, large_by_path = Counter(), Counter()
    allocator = {"word_request", "new_words", "extend_words"}
    helpers = allocator | {"words_slice_new", "words_append_grown", "words_append_all"}
    events = large = 0
    for site in data.pop("sites"):
        hits = site["marks"]
        if not 0 < site["events"] <= hits or not 0 <= site["largeWords"] < (hits + site["events"]) * data["step"]:
            raise ValueError("invalid number of sampled requests")
        # A request that crosses several marks still calls the observer only once.
        events += site["events"]
        large += site["largeWords"]
        if not site["stack"] or not all(0 <= i < len(labels) for i in site["stack"]):
            raise ValueError("invalid allocation stack")
        stack = [labels[i] for i in site["stack"]]
        caller = next((f for f in stack if f not in allocator), "(allocator)")
        weights[caller] += hits
        # Slice helpers can account for very different allocations. Preserve
        # the two innermost application frames and the exact large requests.
        path = tuple(f for f in stack if f not in helpers)[:2] or (caller,)
        paths[path] += hits
        large_by_path[path] += site["largeWords"]
        for label in set(stack):
            inclusive[label] += hits
    if (weights.total() != data["marks"] or events > data["requests"] or large > data["words"]
            or data["marks"] != (data["words"] + data["offset"]) // data["step"]):
        raise ValueError("allocation sample count mismatch")
    data.update(sampled_requests=events, large_words=large,
                top_paths=[dict(stack=list(path), marks=n, large_words=large_by_path[path])
                           for path, n in paths.most_common(20)])
    return weights, inclusive, trace


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("build", type=Path, help="build directory, normally made with PROFILE=1")
    parser.add_argument("--out", type=Path, required=True, help="new directory for raw profiles and summary")
    project_options(parser, one=True)
    parser.add_argument("--node", help="use this Node executable to profile V8 instead of native")
    parser.add_argument("--names-from", type=Path, help="copy of the exact module with a Wasm name section")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--allocations", action="store_true", help="sample requests for words instead of CPU time")
    mode.add_argument("--compilations", action="store_true", help="count Wasm code generated by each V8 tier")
    parser.add_argument("--seed", type=int, default=1, help="seed for allocation sample offsets")
    parser.add_argument("--limit", type=int, default=300, help="maximum seconds for each run")
    parser.add_argument("--prepared", action="store_true", help="profile the V8 library.wasm image in BUILD")
    parser.add_argument("--plain", action="store_true", help="profile the native executable before library preparation")
    parser.add_argument("--reference", help="tsc to obtain the exact expected diagnostics (default assumes clean)")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--interval-us", type=int, default=1000, help="mean sampling interval in microseconds")
    parser.add_argument("--single", action="store_true", help="add --singleThreaded")
    args = parser.parse_args()
    if args.runs < 1 or args.limit < 1:
        parser.error("--runs and --limit must be positive")
    if args.allocations and (not args.node or args.prepared or args.runs > 8192):
        parser.error("--allocations needs --node, an unprepared module and at most 8192 runs")
    if args.compilations and not args.node:
        parser.error("--compilations needs --node")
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
    sources = dict(wasm=wasm, names=args.names_from)
    report = dict(project=project, single=args.single,
                  prepared=args.prepared if args.node else not args.plain,
                  interval_us=args.interval_us, cpus=sorted(os.sched_getaffinity(0)),
                  units="V8 samples" if args.node else "CPU ns", runs=[])
    if args.node:
        report["node_command"] = command(args.node)
        sources.update(host=HOST, node=Path(report["node_command"][0]))
        if args.allocations:
            sources["observer"] = HOST.with_name("allocations.mjs")
    else:
        sources.update(binary=binary, plain=build / "tsc-plain", map=build / "tsc-plain.map")
    original = source_hashes(**sources)
    names = wasm_names(wasm, required=not args.compilations, names_from=args.names_from)
    if not args.node:
        mapping = addresses(build, names)
        report["code"] = verify_code(sources["plain"], binary, mapping[0])
    out.mkdir(parents=True)
    if not args.node:
        subprocess.run(["cc", "-O2", HERE / "sample.c", "-o", out / "sample"], check=True)
    if args.compilations:
        del report["interval_us"]
        report["units"] = "generated code bytes"
    if args.allocations:
        del report["interval_us"]
        report.update(units="word marks", seed=args.seed)
        offsets = random.Random(args.seed).sample(range(8192), args.runs)
    flags = flags_for(config) + (["--singleThreaded"] if args.single else [])
    report["flags"] = flags
    total = Counter()
    inclusive = Counter()
    subreaper()
    with configs, ExitStack() as checks:
        expected = (0, b"", b"")
        if args.reference:
            oracle = command(args.reference)
            version = subprocess.run(oracle + ["--version"], capture_output=True, timeout=120)
            expect("reference", (version.returncode, version.stdout, version.stderr), (0, b"Version 7.1.2\n", b""))
            tool = ([*report["node_command"], str(HOST), str(wasm)] if args.node else
                    [str(binary), "--allow-files", "/", "--allow-fork", "--"])
            env = {**os.environ, "TS_GOOSE_TRACE": str(out / "listing.json")} if args.node else None
            expected, info = checks.enter_context(
                profile_inputs(root, config, not args.config, oracle, tool, flags, args.limit, env=env))
            report.update(info)
        for i in range(args.runs):
            dest = out / str(i)
            dest.mkdir()
            if args.compilations:
                cmd = [*report["node_command"], "--trace-wasm-compilation-times", HOST, wasm]
            elif args.allocations:
                cmd = [*report["node_command"], HOST, wasm]
            elif args.node:
                cmd = [*report["node_command"], "--cpu-prof", f"--cpu-prof-interval={args.interval_us}",
                       f"--cpu-prof-dir={dest}", HOST, wasm]
            else:
                cmd = [out / "sample", dest / "pc.tsv", str(args.interval_us),
                       binary, "--allow-files", "/", "--allow-fork", "--"]
            env = None
            if args.node:
                env = {**os.environ, "TS_GOOSE_TRACE": str(dest / "trace.json")}
                if args.allocations:
                    env["TS_GOOSE_ALLOC_OFFSET"] = str(offsets[i])
            run = subprocess.run(cmd + flags, cwd=cwd, env=env, capture_output=True, timeout=args.limit)
            stdout = run.stdout
            if args.compilations:
                (dest / "compilations.log").write_bytes(stdout)
                stdout, weights, stats = compilations(stdout, names)
            expect(f"profile run {i}", (run.returncode, stdout, run.stderr), expected)
            if args.compilations:
                details = json.loads((dest / "trace.json").read_text())
                if "allocations" in details:
                    raise ValueError("use --allocations for an instrumented module")
                details.update(stats)
            elif args.node:
                weights, callers, details = (allocations if args.allocations else v8)(dest, names)
                if args.allocations and details["allocations"]["offset"] != offsets[i]:
                    raise ValueError("wrong allocation offset")
                inclusive.update(callers)
            else:
                weights, details = native(dest / "pc.tsv", mapping)
            report["runs"].append(dict(total=weights.total(), **details))
            total.update(weights)
    if total.total() == 0:
        raise ValueError("no samples")
    report["self"] = dict(total.most_common())
    if args.node and not args.compilations:
        report["inclusive"] = dict(inclusive.most_common())
    elif not args.node:
        report["sampled_fraction"] = 1 - total["(unsampled)"] / total.total()
    if original != source_hashes(**sources):
        raise ValueError("build or symbols changed while profiling")
    report.update(original)
    (out / "summary.json").write_text(json.dumps(report, indent=1) + "\n")
    for name, value in total.most_common(30):
        print(f"{100 * value / total.total():5.2f}%  {name}")


if __name__ == "__main__":
    main()
