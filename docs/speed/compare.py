"""Measure fresh project checks, retaining every observation and checking the output against tsc.

Run on Linux with no other jobs. See profile.md for commands. No timing from a
failed comparison is used, including earlier rounds of the same experiment.
"""

import argparse
from collections import Counter
from contextlib import ExitStack, contextmanager, nullcontext
import ctypes
import datetime
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import re
import shlex
import shutil
import signal
import statistics
import subprocess
import tempfile
import time

from bench import BASE, CONFIG, PROJECTS, processor, temporary_configs

FLAGS = ["-p", CONFIG, "--noEmit", "--incremental", "false", "--composite", "false", "--pretty", "false"]
CGROUP = Path("/sys/fs/cgroup")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def project_options(parser, one=False):
    selection = parser.add_mutually_exclusive_group(required=one)
    selection.add_argument("--project", action="append", choices=PROJECTS, help="a T3 Code project")
    selection.add_argument("--config", type=Path, action="append",
                           help="an existing tsconfig relative to root, used as is instead of generating T3 configs")


def select_projects(root, args, parser, one=False):
    if args.config:
        paths = [(root / p).resolve(strict=True).relative_to(root) for p in args.config]
        if not all((root / p).is_file() for p in paths):
            parser.error("--config must name a file")
        selected = [(str(p), p) for p in paths]
    else:
        selected = [(p, Path(p) / CONFIG) for p in args.project or PROJECTS]
    if len(dict(selected)) != len(selected) or (one and len(selected) != 1):
        parser.error("expected one project" if one else "duplicate project")
    projects = dict(selected)
    return projects, nullcontext() if args.config else temporary_configs(root, projects)


def flags_for(config):
    return ["-p", config.name, *FLAGS[2:]]


def command(text):
    words = shlex.split(text)
    if not words or not (exe := shutil.which(words[0])):
        raise ValueError(f"missing executable in {text!r}")
    # Project checks run in a different directory.
    return [os.path.abspath(exe), *(os.path.abspath(w) if Path(w).is_file() else w for w in words[1:])]


def benchmark_command(text):
    argv = command(text)
    for arg in argv[1:]:
        if arg.partition("=")[0].lower() in {
            "--check-cache", "--check-image", "--parse-cache", "--checkercostcache", "--write-image",
            "--nocheck", "--listfilesonly", "--watch", "--cpu-prof", "--prof", "--generatecpuprofile", "--generatetrace",
            "--skiplibcheck", "--skipdefaultlibcheck", "--noresolve", "--noemitonerror"
        }:
            raise ValueError(f"{arg} does not belong in a full-check command")
    return argv


def check_environment(env):
    # In particular, GOPORT_FAST can turn a reported default run into
    # the same command as the explicit --fast entry in the experiment.
    for key in ("TS_GOOSE_TRACE", "NODE_V8_COVERAGE", "NODE_COMPILE_CACHE", "NODE_OPTIONS",
                "TSRS_WASM", "TSRS_FAST", "GOPORT_FAST", "GOPORT_SAVE_LIBRARY", "GOPORT_LOAD_PREP",
                "GOPORT_TRACE", "GOPORT_CENSUS", "GOPORT_STORE_STATS", "TSGO_BIN", "TSGO_EFFECT_API"):
        if env.get(key):
            raise ValueError(f"unset {key} before benchmarking")


def versions(commands, cwd, limit):
    """Keep the CLI's actual reply, which can differ from its package version."""
    replies = {}
    for name, cmd in commands.items():
        _, (code, out, err) = invoke(cmd + ["--version"], cwd, limit)
        replies[name] = dict(exit=code, stdout=out.decode(errors="replace"), stderr=err.decode(errors="replace"))
    return replies


def fingerprints(commands, artifacts):
    paths = {Path(arg) for cmd in commands for arg in cmd if os.path.isabs(arg) and Path(arg).is_file()}
    # ts-goose is a shell script. Its sibling is the compiler actually run.
    paths.update(p.resolve().with_name("tsc") for p in list(paths) if p.name == "ts-goose")
    for path in artifacts:
        artifact = path.resolve(strict=True)
        if artifact.is_dir():
            contents = [p for p in artifact.rglob("*") if p.is_file()]
            if not contents:
                raise ValueError(f"empty artifact directory {artifact}")
            paths.update(contents)
        else:
            paths.add(artifact)
    return {str(p): digest(p.read_bytes()) for p in sorted(paths)}


def libraries(paths):
    """Compare external libraries by name and content, or find their bytes in an uncompressed module."""
    if not paths:
        return None
    root, *others = [p.resolve(strict=True) for p in paths]
    reference = {p.name: p.read_bytes() for p in sorted(root.glob("lib*.d.ts"))}
    if "lib.d.ts" not in reference or not all(reference.values()):
        raise ValueError(f"{root} must be the directory of TypeScript's declarations")
    for path in others:
        if path.is_dir():
            candidate = {p.name: p.read_bytes() for p in path.glob("lib*.d.ts")}
            different = sorted(n for n in reference.keys() | candidate.keys() if reference.get(n) != candidate.get(n))
        else:
            data = path.read_bytes()
            different = [n for n, lib in reference.items() if lib not in data]
        if different:
            raise ValueError(f"{path} differs from {root} in {different[:5]}")
    return dict(reference=str(root), checked=list(map(str, others)),
                sha256={name: digest(data) for name, data in reference.items()})


def read(path):
    return path.read_text().strip() if path.exists() else None


def cpu_stat():
    return dict((key, int(value)) for key, value in
                (line.split() for line in (read(CGROUP / "cpu.stat") or "").splitlines()))


def cpu_ticks():
    """Guest busy, idle (including I/O wait), and stolen ticks per selected logical CPU."""
    cpus = sorted(os.sched_getaffinity(0))
    with open("/proc/stat") as stats:
        counters = {}
        for line in stats:
            if not line.startswith("cpu"):
                break
            fields = line.split()
            counters[fields[0]] = fields[1:9]
    result = []
    for i in cpus:
        user, nice, system, idle, wait, irq, softirq, stolen = map(int, counters[f"cpu{i}"])
        result.append((user + nice + system + irq + softirq, idle + wait, stolen))
    return result


def subreaper():
    # Some tools return an exit code before a worker finishes unmapping its heap.
    # Collect those workers here so no two runs overlap, even in a container.
    if ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0):  # PR_SET_CHILD_SUBREAPER
        raise OSError(ctypes.get_errno(), "prctl(PR_SET_CHILD_SUBREAPER)")


def invoke(argv, cwd, limit, *, env=None):
    def expired(*_):
        raise TimeoutError(f"{shlex.join(argv)} took over {limit}s")

    def reap():
        while True:
            try:
                _, _, usage = os.wait4(-1, 0)
                usages.append(usage)
            except ChildProcessError:
                return

    # Regular files avoid pipe backpressure and waiting for inherited descriptors.
    # wait4 blocks until exit. Popen.wait(timeout=...) can add tens of ms of polling.
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        usages = []
        ticks = cpu_ticks()
        before = cpu_stat()
        start = time.perf_counter_ns()
        child = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                 start_new_session=True)
        previous = signal.signal(signal.SIGALRM, expired)
        try:
            signal.setitimer(signal.ITIMER_REAL, limit)
            _, status, usage = os.wait4(child.pid, 0)
            end = time.perf_counter_ns()
            child.returncode = os.waitstatus_to_exitcode(status)
            usages.append(usage)
            reap()
            drained = time.perf_counter_ns()
        except BaseException:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            child.wait()
            reap()
            raise
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, previous)
        after = cpu_stat()
        deltas = [[b - a for a, b in zip(x, y)] for x, y in zip(ticks, cpu_ticks(), strict=True)]
        row = dict(start_ns=start, wall_ns=end-start, tree_ns=drained-start,
                   orphans=len(usages)-1, cpu_ticks=deltas, steal_ticks=sum(d[2] for d in deltas),
                   user_us=round(sum(u.ru_utime for u in usages)*1e6),
                   system_us=round(sum(u.ru_stime for u in usages)*1e6),
                   max_rss_kib=max(u.ru_maxrss for u in usages),
                   major_faults=sum(u.ru_majflt for u in usages),
                   minor_faults=sum(u.ru_minflt for u in usages),
                   involuntary_switches=sum(u.ru_nivcsw for u in usages))
        for key in ("usage_usec", "throttled_usec", "nr_throttled"):
            if key in before and key in after:
                row["cgroup_" + key] = after[key] - before[key]
        out.seek(0)
        err.seek(0)
        return row, (child.returncode, out.read(), err.read())


def expect(name, actual, expected):
    for key, a, b in zip(("exit", "stdout", "stderr"), actual, expected):
        if a != b:
            if key == "exit":
                raise ValueError(f"{name} exited {a}, expected {b}, output {actual[1][:250]!r} {actual[2][:250]!r}")
            at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
            raise ValueError(f"{name} {key} differs at byte {at}, got {a[at:at+250]!r}, expected {b[at:at+250]!r}")


def check_reference(result):
    # Server has a source error at the pinned T3 revision. A project/configuration
    # error, empty failing run or crash must never become the expected result.
    code, out, err = result
    if result == (0, b"", b""):
        return
    if code == 2 and not err and re.match(rb"[^\r\n]+\.[cm]?tsx?\(\d+,\d+\): error TS\d+: ", out):
        return
    raise ValueError(f"invalid project reference: {code} {out[:500]!r} {err[:500]!r}")


def sentinel(commands, limit):
    """An empty response on a clean project alone cannot prove checking was enabled."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        (path / CONFIG).write_text('{"compilerOptions":{"types":[],"skipLibCheck":true},"files":["bad.ts"]}')
        (path / "bad.ts").write_text('const x: number = "bad";\n')
        expected = None
        for name, cmd in commands.items():
            _, result = invoke(cmd + FLAGS, path, limit)
            if expected is None:
                if result[0] != 2 or b"TS2322" not in result[1] or result[2]:
                    raise ValueError(f"invalid reference result on bad.ts: {result!r}")
                expected = result
            expect(name + " on bad.ts", result, expected)


def files(cmd, cwd, limit, root, reference=None, flags=FLAGS, *, env=None):
    # --listFilesOnly can skip semantic checking. For a full-check experiment
    # verify the actual program with diagnostics and the listing in one run.
    flag = "--listFiles" if reference else "--listFilesOnly"
    _, (code, out, err) = invoke([*cmd, *flags, flag], cwd, limit, env=env)
    if reference and reference[1]:
        # Compilers can print the list before or after the diagnostics.
        if out.startswith(reference[1]):
            out = out[len(reference[1]):]
        elif out.endswith(reference[1]):
            out = out[:-len(reference[1])]
        else:
            raise ValueError(f"{cmd[0]} {flag} did not reproduce the source diagnostics")
    if code != (reference[0] if reference else 0) or err or not out:
        raise ValueError(f"invalid {flag} from {cmd[0]}: {code} {err[:250]!r} {out[:250]!r}")
    names = []
    for line in out.decode().splitlines():
        # The standard library may be bundled. Keep its file names and multiplicities.
        path = Path(os.path.normpath(cwd / line))
        library = (line.startswith("bundled:///libs/") or not path.is_relative_to(root)
                   or re.search(r"/node_modules/@typescript/[^/]+/lib/", line))
        if library and re.fullmatch(r"lib(?:\.[\w.]+)?\.d\.ts", path.name):
            names.append("<lib>/" + path.name)
        else:
            names.append(str(path.relative_to(root)))
    if not any(not name.startswith("<lib>/") for name in names):
        raise ValueError("no project files")
    # Discovery order can change checker scheduling even for identical inputs.
    # Compare multiplicities, and keep the original normalized order auditable.
    return sorted(names), out, digest("\n".join(names).encode())


def inputs(root, config, names, generated):
    paths = [str(config), *(n for n in names if not n.startswith("<lib>/"))]
    if generated:
        paths.insert(0, BASE)
    for path in ["pnpm-lock.yaml", "package-lock.json", "yarn.lock", "bun.lock",
                 "package.json", str(config.parent / "package.json")]:
        if (root / path).is_file() and path not in paths:
            paths.append(path)
    return digest(json.dumps([(p, digest((root / p).read_bytes())) for p in paths]).encode())


@contextmanager
def profile_inputs(root, config, generated, ref, tool, flags, limit, *, env=None):
    """Keep the listing checks out of the samples and counters."""
    cwd = root / config.parent
    expected_flags = flags_for(config)
    listed, _, order = files(ref, cwd, limit, root, flags=expected_flags)
    before = inputs(root, config, listed, generated)
    found, _, actual_order = files(tool, cwd, limit, root, flags=flags, env=env)
    if listed != found:
        raise ValueError(f"{config}: profiled compiler lists different files")
    _, expected = invoke(ref + expected_flags, cwd, limit)
    check_reference(expected)
    yield expected, dict(inputs_sha256=before, files=len(listed), file_order_sha256=order,
                         candidate_order_sha256=actual_order, reference_sha256=digest(Path(ref[0]).read_bytes()),
                         reference_exit=expected[0], stdout_sha256=digest(expected[1]))
    if (before != inputs(root, config, listed, generated)
            or order != files(ref, cwd, limit, root, flags=expected_flags)[2]):
        raise ValueError(f"{config}: inputs changed during profiling")


def configuration(cmd, cwd, limit, flags=FLAGS, *, candidate=False, roots=None):
    # Mobile extends Expo's config in node_modules. Inspect inherited options
    # after applying the command line, including on projects without plugins
    # in either of the two files that we wrote.
    _, (code, out, err) = invoke(cmd + flags + ["--showConfig"], cwd, limit)
    if candidate and (code, out, err) == (1, b"", b"ts-goose does not support --showConfig\n"):
        return None
    if code or err:
        raise ValueError(f"cannot resolve configuration in {cwd}: {code} {out[:150]!r} {err[:150]!r}")
    config = json.loads(out)
    options = config["compilerOptions"]
    if not options.get("noEmit") or any(options.get(key) for key in ("noCheck", "incremental", "composite", "plugins")):
        raise ValueError(f"unexpected compiler options in {cwd}: {options}")
    if not config.get("files"):
        raise ValueError(f"no root files in {cwd}")
    if roots is not None:
        roots.extend(config["files"])
    original = digest(json.dumps(config, sort_keys=True).encode())
    # Keep checker scheduling explicit, but allow it to differ between commands.
    scheduling = {k: options.pop(k) for k in ("singleThreaded", "checkers") if k in options}
    return dict(sha256=original, roots=len(config["files"]), scheduling=scheduling,
                semantic_sha256=digest(json.dumps(config, sort_keys=True).encode()),
                skip_lib_check=bool(options.get("skipLibCheck")))


def project_error(commands, root, config, roots, names, original, limit):
    """Verify a semantic error in this particular project, without editing its sources."""
    cwd = root / config.parent
    directory = next((p.parent for file in roots if (p := (cwd / file).resolve()).is_relative_to(cwd)
                      and "node_modules" not in p.parts and p.suffix in (".ts", ".tsx", ".mts", ".cts")
                      and not p.name.endswith((".d.ts", ".d.mts", ".d.cts"))), None)
    if not directory:
        raise ValueError(f"no local source directory in {config}")
    source = directory / "ts-goose-bench-error.tmp.ts"
    overlay = cwd / "tsconfig.bench-error.tmp.json"
    text = 'const check: number = "bad";\nvoid check;\nexport {};\n'
    settings = {"extends": "./" + config.name, "include": [],
                "files": [*roots, str(source.relative_to(cwd))]}
    with ExitStack() as cleanup:
        for path, content in ((source, text), (overlay, json.dumps(settings))):
            with path.open("x") as stream:
                cleanup.callback(path.unlink, missing_ok=True)
                stream.write(content)
        flags = flags_for(overlay)
        _, result = invoke(commands["reference"] + flags, cwd, limit)
        check_reference(result)
        lines = result[1].splitlines(keepends=True)
        added = [line for line in lines if source.name.encode() + b"(1,7): error TS2322: " in line]
        if len(added) != 1 or result[1].replace(added[0], b"") != original[1]:
            raise ValueError(f"{config}: adding a type error did not produce exactly one extra TS2322")
        expected = sorted([*names, str(source.relative_to(root))])
        orders = {}
        for name, cmd in commands.items():
            # Asking for a listing can change the path a compiler takes.
            if name != "reference":
                _, reply = invoke(cmd + flags, cwd, limit)
                expect(f"{name} with a type error in {config}", reply, result)
            found, _, orders[name] = files(cmd, cwd, limit, root, result, flags)
            if found != expected:
                raise ValueError(f"{name}: file set changed while testing a type error in {config}")
        return dict(flags=flags, files=len(expected), file_order_sha256=orders, error=added[0].decode(),
                    exit=result[0], stdout_sha256=digest(result[1]), source_sha256=digest(text.encode()),
                    config_sha256=digest(overlay.read_bytes()))


def check_file_order(commands, project, data):
    """Same sorted list need not mean the same traversal order."""
    for label, record in (("original", data), ("with error", data.get("project_error"))):
        if record is None:
            continue
        orders = record.get("file_order_sha256", {})
        if not orders.get("reference") or orders.keys() != commands.keys():
            raise ValueError(f"{project} ({label}): missing or extra file order evidence")
        for name, order in orders.items():
            if order != orders["reference"]:
                raise ValueError(f"{project} ({label}): {name} lists files in a different order")


def schedule(names, rounds, rng):
    # A random order and its reverse put each tool equally often before every other tool.
    for _ in range(rounds // 2):
        order = rng.sample(list(names), len(names))
        yield order
        yield order[::-1]


def planned_orders(names, project, seed, warmups, rounds):
    rng = random.Random(f"{seed}/{project}")
    for _ in range(warmups):
        yield rng.sample(list(names), len(names))
    yield from schedule(names, rounds, rng)


def paired(values, seed):
    """Median paired log ratio, resampling forward/reverse blocks for a percentile interval."""
    logs = [math.log(x) for x in values]
    result = {"ratio": math.exp(statistics.median(logs))}
    blocks = list(zip(logs[::2], logs[1::2], strict=True))
    if len(blocks) >= 6:
        rng = random.Random(seed)
        boot = sorted(statistics.median(x for pair in rng.choices(blocks, k=len(blocks)) for x in pair)
                      for _ in range(10000))
        result["interval95"] = [math.exp(boot[249]), math.exp(boot[9749])]
    return result


def summarize(rows, names, seed):
    by_tool = {name: [r for r in rows if r["tool"] == name and not r["warmup"]] for name in names}
    first = next(iter(by_tool.values()))
    summary = {}
    for name, runs in by_tool.items():
        times = [r["wall_ns"] / 1e6 for r in runs]
        q1, median, q3 = statistics.quantiles(times, n=4, method="inclusive")
        summary[name] = dict(ms=median, iqr_ms=[q1, q3],
                             cpu_ms=statistics.median((r["user_us"] + r["system_us"])/1000 for r in runs),
                             tree_ms=statistics.median(r["tree_ns"]/1e6 for r in runs),
                             throttled_runs=sum(r.get("cgroup_nr_throttled", 0) > 0 for r in runs),
                             **paired([a["wall_ns"]/b["wall_ns"] for a, b in zip(runs, first, strict=True)], seed))
    return summary


def measure(report, root, project, config, commands, args):
    cwd = root / config.parent
    flags = flags_for(config)
    roots = []
    settings = configuration(commands["reference"], cwd, args.limit, flags, roots=roots)
    names, _, order = files(commands["reference"], cwd, args.limit, root, flags=flags)
    before = inputs(root, config, names, not args.config)
    _, reference = invoke(commands["reference"] + flags, cwd, args.limit)
    check_reference(reference)
    if not args.list_only:
        full, _, order = files(commands["reference"], cwd, args.limit, root, reference, flags)
        if names != full:
            raise ValueError(f"{project}: reference lists different files during a full check")
    file_order = {"reference": order}
    tools = {k: v for k, v in commands.items() if k != "reference"}
    expected = {}
    configs = {}
    for name, cmd in tools.items():
        resolved = configuration(cmd, cwd, args.limit, flags, candidate=True)
        if resolved and resolved["semantic_sha256"] != settings["semantic_sha256"]:
            raise ValueError(f"{name} --showConfig differs from TypeScript in {project}")
        configs[name] = resolved
        found, listing, file_order[name] = files(cmd, cwd, args.limit, root, None if args.list_only else reference, flags)
        expected[name] = (0, listing, b"") if args.list_only else reference
        if names != found:
            missing = list((Counter(names) - Counter(found)).elements())
            extra = list((Counter(found) - Counter(names)).elements())
            raise ValueError(f"{name} differs in {project}, missing {missing[:5]} extra {extra[:5]}")
    timed = flags + (["--listFilesOnly"] if args.list_only else [])
    data = report["projects"][project] = dict(config=settings, tool_configs=configs,
                                              files=len(names), files_sha256=digest("\n".join(names).encode()),
                                              file_order_sha256=file_order,
                                              reference_exit=reference[0], diagnostics=reference[1].decode(),
                                              flags=timed, inputs_sha256=before, rows=[])
    if args.list_only:
        data["listing_sha256"] = {name: digest(reply[1]) for name, reply in expected.items()}
    if args.project_error:
        data["project_error"] = project_error(commands, root, config, roots, names, reference, args.limit)
    if args.require_order:
        check_file_order(commands, project, data)
    orders = planned_orders(tools, project, args.seed, args.warmups, args.rounds)
    print(project, len(names), "files verified", flush=True)
    for i, order in enumerate(orders):
        for name in order:
            row, result = invoke(tools[name] + timed, cwd, args.limit)
            data["rows"].append(dict(tool=name, warmup=i < args.warmups, round=i-args.warmups,
                                     exit=result[0], stdout_sha256=digest(result[1]),
                                     stderr_sha256=digest(result[2]), **row))
            expect(f"{name} {project} round {i-args.warmups}", result, expected[name])
    # Repeat the same listing mode. A sorted list alone can miss changes
    # to traversal order, and --listFilesOnly does not verify diagnostics.
    final_names, _, final_order = files(commands["reference"], cwd, args.limit, root,
                                        None if args.list_only else reference, flags)
    if (names != final_names or file_order["reference"] != final_order
            or before != inputs(root, config, names, not args.config)
            or settings != configuration(commands["reference"], cwd, args.limit, flags)):
        raise ValueError(f"inputs changed during {project}")
    data["summary"] = summarize(data["rows"], tools, args.seed)
    for name, s in data["summary"].items():
        bounds = " ".join(f"{n:.3f}" for n in s.get("interval95", []))
        print(f"  {name:18} {s['ms']:8.2f} ms  {s['ratio']:.3f}  {bounds}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--reference", required=True, help="path to native TypeScript tsc")
    parser.add_argument("--tool", action="append", required=True, help="NAME=COMMAND, first tool is denominator")
    project_options(parser)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--artifact", type=Path, action="append", default=[], help="extra file or package directory to fingerprint")
    parser.add_argument("--library", type=Path, action="append", default=[],
                        help="tsc lib directory first, then other directories or uncompressed binaries to verify")
    parser.add_argument("--list-only", action="store_true", help="time --listFilesOnly instead of a full check")
    parser.add_argument("--project-error", action="store_true",
                        help="also check a temporary type error in each real project before timing")
    parser.add_argument("--require-order", action="store_true",
                        help="also require each compiler to list files in exactly the reference order")
    parser.add_argument("--rounds", type=int, default=24, help="even number, at least 12 for intervals")
    parser.add_argument("--warmups", type=int, default=2)
    parser.add_argument("--limit", type=float, default=120)
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    if args.rounds < 2 or args.rounds % 2 or args.warmups < 1 or not 0 < args.limit < math.inf:
        parser.error("need positive, even rounds, at least one warmup, and a positive finite timeout")
    try:
        check_environment(os.environ)
    except ValueError as exc:
        parser.error(str(exc))
    commands = {"reference": benchmark_command(args.reference)}
    for item in args.tool:
        name, _, cmd = item.partition("=")
        if not name or not cmd or name in commands:
            parser.error("expected a unique NAME=COMMAND")
        commands[name] = benchmark_command(cmd)
    root = args.root.resolve(strict=True)
    projects, configs = select_projects(root, args, parser)
    subreaper()
    _, version = invoke(commands["reference"] + ["--version"], root, args.limit)
    expect("reference", version, (0, b"Version 7.1.2\n", b""))
    revision = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, text=True, capture_output=True)
    if not args.config:
        revision.check_returncode()
    report = dict(complete=False, started=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                  revision=revision.stdout.strip() or None, workload="custom" if args.config else "t3code",
                  cpu=processor(), cpus=sorted(os.sched_getaffinity(0)), cpu_max=read(CGROUP / "cpu.max"),
                  ticks_per_second=os.sysconf("SC_CLK_TCK"), limit_s=args.limit,
                  memory_max=read(CGROUP / "memory.max"), kernel=platform.release(), python=platform.python_version(),
                  gomaxprocs=os.environ.get("GOMAXPROCS"), clock=time.get_clock_info("perf_counter").implementation,
                  goport_launch=os.environ.get("GOPORT_LAUNCH"), rayon_num_threads=os.environ.get("RAYON_NUM_THREADS"),
                  tuning={key: os.environ[key] for key in (
                      "GOGC", "GOMEMLIMIT", "GOPORT_PARSE_THREADS", "GOPORT_BIND_THREADS",
                      "GOPORT_STORE_THREADS", "GOPORT_STORE_WORKERS", "GOPORT_MAPPED_THREADS",
                      "GOPORT_RESOLVE_AHEAD_THREADS", "GOPORT_EMIT_THREADS") if key in os.environ},
                  reference_version=version[1].decode().strip(), commands=commands,
                  harness_sha256={f: digest(Path(__file__).with_name(f).read_bytes()) for f in ("compare.py", "bench.py")},
                  preflight="--listFilesOnly" if args.list_only else "--listFiles",
                  sha256=fingerprints(commands.values(), args.artifact), libraries=libraries(args.library),
                  output_hashes="sha256", order_scheme="seeded-reverse", require_order=args.require_order,
                  rounds=args.rounds, warmups=args.warmups, seed=args.seed, projects={})
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("x") as stream:
        def save():
            # A long run can be inspected between projects. Leave it marked
            # incomplete until all commands and libraries have been rechecked.
            stream.seek(0)
            json.dump(report, stream, indent=1)
            stream.write("\n")
            stream.truncate()
            stream.flush()

        try:
            save()
            report["versions"] = versions(commands, root, args.limit)
            sentinel(commands, args.limit)
            print("Tool, median wall ms, paired ratio to", list(commands)[1], "and 95% interval")
            with configs:
                for project, config in projects.items():
                    measure(report, root, project, config, commands, args)
                    save()
            if report["sha256"] != fingerprints(commands.values(), args.artifact):
                raise ValueError("the measured commands changed")
            if report["libraries"] != libraries(args.library):
                raise ValueError("the standard library changed")
            report["geomean"] = {name: statistics.geometric_mean(
                project["summary"][name]["ratio"] for project in report["projects"].values()
            ) for name in list(commands)[1:]}
            report["complete"] = True
        except BaseException as e:
            report["failure"] = str(e)
            raise
        finally:
            report["finished"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
            save()


if __name__ == "__main__":
    main()
