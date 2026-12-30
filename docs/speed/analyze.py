"""Recompute any paired comparison from a complete compare.py report."""

import argparse
import gzip
import json
import math
from pathlib import Path
import random
import statistics

from compare import check_file_order, digest, paired, planned_orders


def read_report(path):
    with path.open("rb") as stream:
        if stream.peek(2).startswith(b"\x1f\x8b"):
            with gzip.GzipFile(fileobj=stream) as data:
                return json.load(data)
        return json.load(stream)


def check_order(report):
    """Audit the observations in execution order, including warmups."""
    names = [name for name in report["commands"] if name != "reference"]
    tools = set(names)
    rounds, warmups = report["rounds"], report["warmups"]
    if not tools or rounds < 2 or rounds % 2 or warmups < 0:
        raise ValueError("need tools and complete forward/reverse blocks")
    if report.get("order_scheme") not in (None, "seeded-reverse"):
        raise ValueError("unknown order scheme")
    previous_end = 0
    for project, data in report["projects"].items():
        if report.get("require_order"):
            check_file_order(report["commands"], project, data)
        rows = data["rows"]
        if len(rows) != len(tools) * (rounds + warmups):
            raise ValueError(f"{project}: unexpected number of observations")
        planned = planned_orders(names, project, report.get("seed"), warmups, rounds)
        for i in range(-warmups, rounds):
            start = (i + warmups) * len(tools)
            runs = rows[start:start + len(tools)]
            order = [row["tool"] for row in runs]
            if set(order) != tools or any(r["round"] != i or r["warmup"] != (i < 0) for r in runs):
                raise ValueError(f"{project}: invalid observations in round {i}")
            if report.get("order_scheme") and order != next(planned):
                raise ValueError(f"{project}: round {i} does not match the recorded seed")
            if i >= 0:
                if i % 2 == 0:
                    reverse = order[::-1]
                elif order != reverse:
                    raise ValueError(f"{project}: round {i} did not reverse the previous order")
            for row in runs:
                if "reference_exit" in data:
                    expected = 0 if "--listFilesOnly" in data.get("flags", []) else data["reference_exit"]
                    if row["exit"] != expected:
                        raise ValueError(f"{project}: unexpected exit status in round {i}")
                if report.get("output_hashes") == "sha256":
                    if "--listFilesOnly" in data["flags"]:
                        expected_out = data["listing_sha256"][row["tool"]]
                    else:
                        expected_out = digest(data["diagnostics"].encode())
                    if row.get("stdout_sha256") != expected_out or row.get("stderr_sha256") != digest(b""):
                        raise ValueError(f"{project}: unexpected command output in round {i}")
                if "start_ns" not in row:
                    raise ValueError(f"{project}: missing start timestamps, cannot verify non-overlap")
                if row["start_ns"] < previous_end or not 0 < row["wall_ns"] <= row["tree_ns"]:
                    raise ValueError(f"{project}: overlapping or invalid times in round {i}")
                previous_end = row["start_ns"] + row["tree_ns"]


def workload(report):
    """Keep the reference inputs and answers, independent of the tools and host."""
    if report.get("complete") is not True or not report["projects"]:
        raise ValueError("incomplete experiment")
    if not report.get("libraries"):
        raise ValueError("comparing inputs requires --library in both experiments")
    try:
        exe, *args = report["commands"]["reference"]
        common = {k: report[k] for k in ("workload", "revision", "preflight", "reference_version")}
        common.update(reference_sha256=report["sha256"][exe], reference_args=args,
                      libraries=report["libraries"]["sha256"])
        projects = {}
        for project, data in report["projects"].items():
            spec = {k: data[k] for k in ("flags", "config", "inputs_sha256", "files", "files_sha256",
                                         "reference_exit", "diagnostics")}
            spec["reference_order"] = data["file_order_sha256"]["reference"]
            if "project_error" in data:
                gate = data["project_error"]
                spec["project_error"] = {k: gate[k] for k in ("flags", "files", "config_sha256", "source_sha256",
                                                               "exit", "stdout_sha256")}
                spec["error_order"] = gate["file_order_sha256"]["reference"]
            projects[project] = spec
        return common, projects
    except KeyError as exc:
        raise ValueError(f"missing workload evidence for {exc}") from exc


def check_inputs(report, other):
    def equal(context, left, right):
        for key in sorted(left.keys() | right.keys()):
            if key not in left or key not in right or left[key] != right[key]:
                raise ValueError(f"{context}: different {key}")

    common, projects = workload(report)
    also, others = workload(other)
    equal("workload", common, also)
    if projects.keys() != others.keys():
        raise ValueError("different project sets")
    for project, data in projects.items():
        equal(project, data, others[project])


def duration(row, metric):
    if metric == "cpu":
        return (row["user_us"] + row["system_us"]) * 1000
    return row[metric + "_ns"]


def pairs(report, candidate, baseline, metric):
    if report.get("complete") is not True:
        raise ValueError("incomplete experiment")
    if candidate == baseline or not report["projects"]:
        raise ValueError("need two different tools and at least one project")
    for project, observations in report["projects"].items():
        times = {}
        for row in observations["rows"]:
            if not row["warmup"] and row["tool"] in (candidate, baseline):
                key = (row["round"], row["tool"])
                if key in times:
                    raise ValueError(f"{project}: duplicate observation for {key}")
                times[key] = duration(row, metric)
        expected = [(i, tool) for i in range(report["rounds"]) for tool in (candidate, baseline)]
        if times.keys() != set(expected) or min(times.values()) <= 0:
            raise ValueError(f"{project}: missing, extra or nonpositive times")
        yield project, [(times[i, candidate], times[i, baseline]) for i in range(report["rounds"])]


def balanced_logs(runs):
    logs = [math.log(a/b) for a, b in runs]
    return [(x + y)/2 for x, y in zip(logs[::2], logs[1::2], strict=True)]


def balanced_median(runs):
    """Median of forward/reverse log means and a distribution-free interval.

    Under independent blocks with a common median the number below that
    median is binomial(n, 1/2). Use the tightest symmetric ranks covering
    at least 95%. With fewer than six blocks there are no finite ranks.
    """
    ordered = sorted(balanced_logs(runs))
    result = {"ratio": math.exp(statistics.median(ordered))}
    n = len(ordered)
    tail = 0
    for k in range(n // 2):
        tail += math.comb(n, k)
        if 40 * tail > 2**n:
            break
        result["interval95"] = [math.exp(ordered[k]), math.exp(ordered[-1-k])]
    return result


def overall(projects, seed, balanced=False):
    # The projects are fixed. Independently resample each project's pairs of
    # rounds, then take the geometric mean across projects in every replicate.
    blocks = []
    for runs in projects:
        if balanced:
            blocks.append([(v,) for v in balanced_logs(runs)])
        else:
            logs = [math.log(a/b) for a, b in runs]
            blocks.append(list(zip(logs[::2], logs[1::2], strict=True)))
    value = math.exp(statistics.mean(statistics.median(x for pair in p for x in pair) for p in blocks))
    if min(map(len, blocks)) < 6:
        return {"ratio": value}
    rng = random.Random(seed)
    estimates = []
    for _ in range(10000):
        medians = [statistics.median(x for block in rng.choices(p, k=len(p)) for x in block) for p in blocks]
        estimates.append(math.exp(sum(medians) / len(medians)))
    estimates.sort()
    return {"ratio": value, "interval95": [estimates[249], estimates[9749]]}


def cgroup_gap(rows):
    """Compare CPU charged to the cgroup with CPU collected for the child tree."""
    if not rows or not all("cgroup_usage_usec" in r for r in rows):
        return None
    expected = [r["user_us"] + r["system_us"] for r in rows]
    if min(expected) <= 0:
        return None
    extra = [r["cgroup_usage_usec"] - t for r, t in zip(rows, expected)]
    ratios = [n / t for n, t in zip(extra, expected)]
    i = max(range(len(rows)), key=ratios.__getitem__)
    return dict(total=sum(extra) / sum(expected), peak=ratios[i], round=rows[i]["round"])


def noise(report, project, name):
    rows = [r for r in report["projects"][project]["rows"] if r["tool"] == name and not r["warmup"]]
    ticks = sum(r["steal_ticks"] for r in rows)
    available = sum(r["tree_ns"] for r in rows) * len(report["cpus"]) * report["ticks_per_second"] / 1e9
    throttled = (sum(r["cgroup_nr_throttled"] > 0 for r in rows)
                 if all("cgroup_nr_throttled" in r for r in rows) else None)
    return dict(steal=ticks / available, throttled=throttled, cgroup_gap=cgroup_gap(rows),
                major=sum(r["major_faults"] for r in rows),
                orphans=sum(r["orphans"] for r in rows),
                drain_ms=statistics.median(r["tree_ns"] - r["wall_ns"] for r in rows) / 1e6)


def compare(report, candidate, baseline, metric="wall", balanced=False, show_noise=False):
    check_order(report)
    projects = dict(pairs(report, candidate, baseline, metric))
    stats = {}
    for project, data in projects.items():
        result = balanced_median(data) if balanced else paired([x/y for x, y in data], report["seed"])
        result["candidate_ms"], result["baseline_ms"] = (statistics.median(values) / 1e6 for values in zip(*data))
        if show_noise:
            result["noise"] = {name: noise(report, project, name) for name in (candidate, baseline)}
        stats[project] = result
    return dict(candidate=candidate, baseline=baseline, metric=metric, rounds=report["rounds"],
                method="balanced" if balanced else "paired", projects=stats,
                overall=overall(projects.values(), report["seed"], balanced))


def assessment(result, control):
    """Apply the predeclared rule to the aggregate. Compare distances from a tie symmetrically."""
    if "interval95" not in result or "interval95" not in control:
        return "too few blocks"
    low, high = control["interval95"]
    if not low <= 1 <= high:
        return "control excludes tie"
    low, high = result["interval95"]
    if low <= 1 <= high:
        return "includes tie"
    if abs(math.log(control["ratio"])) >= abs(math.log(result["ratio"])):
        return "within control shift"
    return "less time" if high < 1 else "more time"


def control_labels(report, candidate, baseline, control):
    names = [name for name in report["commands"] if name != "reference"]
    labels = {candidate, baseline, control}
    if len(labels) != 3 or not labels.issubset(names):
        raise ValueError("need three distinct, measured labels for candidate, baseline and control")
    for key in ("commands", "versions"):
        if key in report and report[key][baseline] != report[key][control]:
            raise ValueError(f"baseline and control differ in {key}")
    return [name for name in names if name not in (candidate, control)]


def joint_width(projects, seed, span, repeats=10000):
    """Approximate simultaneous 95% half-width on the log scale.

    Each project has one vector of balanced log ratios per competitor.
    Draw the same blocks for all competitors to preserve the shared
    candidate, execution order and changes in load across commands.
    """
    count = len(projects[0][0])
    if span not in (1, 2) or count < 6 * span:
        raise ValueError("need at least six groups of the requested length")
    rng = random.Random(seed)
    centered = []
    for project in projects:
        columns = []
        for ratios in project:
            median = statistics.median(ratios)
            columns.append([x - median for x in ratios])
        centered.append(columns)
    maxima = []
    for _ in range(repeats):
        sums = [0.] * len(centered[0])
        for project in centered:
            # Circular moving blocks. A start at the last block can wrap
            # around to the first, so every block has equal inclusion odds.
            starts = rng.choices(range(count), k=math.ceil(count / span))
            draw = [(s + i) % count for s in starts for i in range(span)][:count]
            for i, ratios in enumerate(project):
                sums[i] += statistics.median(ratios[j] for j in draw)
        maxima.append(max(map(abs, sums)) / len(projects))
    return sorted(maxima)[math.ceil(.95 * repeats) - 1]


def field(report, candidate, baseline, control, metric="wall", balanced=False, simultaneous=None):
    names = control_labels(report, candidate, baseline, control)
    check = compare(report, control, baseline, metric, balanced)
    comparisons = {}
    for name in names:
        summary = compare(report, candidate, name, metric, balanced)["overall"]
        comparisons[name] = dict(**summary, assessment=assessment(summary, check["overall"]))
    result = dict(candidate=candidate, baseline=baseline, control=control, metric=metric,
                  method=check["method"], rounds=report["rounds"], projects=list(report["projects"]),
                  identical=check["overall"], comparisons=comparisons)
    if simultaneous is not None:
        if not balanced:
            raise ValueError("simultaneous bands require --balanced")
        columns = [[balanced_logs(runs) for _, runs in pairs(report, candidate, name, metric)] for name in names]
        width = joint_width(list(zip(*columns, strict=True)), report["seed"], simultaneous)
        result["blocks_per_draw"] = simultaneous
        for item, column in zip(comparisons.values(), columns, strict=True):
            center = math.log(item["ratio"])
            item["simultaneous95"] = [math.exp(center - width), math.exp(center + width)]
            if len(column) > 1:
                medians = list(map(statistics.median, column))
                item["without"] = {p: math.exp(statistics.mean(medians[:i] + medians[i+1:]))
                                   for i, p in enumerate(report["projects"])}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="compare.py report in JSON or gzipped JSON")
    parser.add_argument("candidate")
    parser.add_argument("baseline")
    parser.add_argument("--metric", choices=["wall", "tree", "cpu"], default="wall")
    parser.add_argument("--noise", action="store_true", help="also show host contention and worker cleanup")
    parser.add_argument("--balanced", action="store_true", help="combine each order and its reverse before taking medians")
    parser.add_argument("--control", help="label duplicating the baseline. Compare the candidate with the whole field")
    parser.add_argument("--simultaneous", type=int, choices=[1, 2], metavar="BLOCKS",
                        help="also estimate joint bands, sampling 1 or 2 adjacent forward/reverse blocks at a time")
    parser.add_argument("--same-inputs", type=Path, action="append", default=[],
                        help="also audit another complete report and require the same reference workload")
    parser.add_argument("--json", action="store_true", help="write the comparison to stdout as JSON")
    args = parser.parse_args()
    if args.simultaneous and not (args.balanced and args.control):
        parser.error("--simultaneous requires --balanced and --control")
    report = read_report(args.report)
    for path in args.same_inputs:
        other = read_report(path)
        check_order(other)
        check_inputs(report, other)
    if args.control is not None:
        if args.noise:
            parser.error("use --noise on a pair without --control")
        table = field(report, args.candidate, args.baseline, args.control, args.metric, args.balanced, args.simultaneous)
        if args.json:
            print(json.dumps(table, indent=1))
            return
        print(f"{args.metric} geometric mean, {table['method']} ratio and 95% interval")
        for label, item in [(f"{args.control} / {args.baseline}", table["identical"]),
                            *((f"{args.candidate} / {n}", r) for n, r in table["comparisons"].items())]:
            bounds = " ".join(f"{n:.3f}" for n in item.get("interval95", []))
            print(f"{label:30} {item['ratio']:.3f}  {bounds:13}  {item.get('assessment', 'identical command')}")
        if args.simultaneous:
            unit = "block" if args.simultaneous == 1 else "blocks"
            print(f"Joint 95% bands ({args.simultaneous} {unit} per draw), range after omitting one project")
            for name, item in table["comparisons"].items():
                lo, hi = item["simultaneous95"]
                omitted = list(item.get("without", {}).values())
                span = f"{min(omitted):.3f}–{max(omitted):.3f}" if omitted else ""
                print(f"{args.candidate + ' / ' + name:30} {lo:.3f}–{hi:.3f}   {span}")
        return
    comparison = compare(report, args.candidate, args.baseline, args.metric, args.balanced, args.noise)
    if args.json:
        print(json.dumps(comparison, indent=1))
        return
    projects = comparison["projects"]
    print(f"{args.metric} ms   {args.candidate} / {args.baseline}   ({comparison['method']} ratio, 95% interval)")
    for project, result in [*projects.items(), ("geometric mean", comparison["overall"])]:
        times = " " * 19
        if "candidate_ms" in result:
            times = f"{result['candidate_ms']:9.2f} {result['baseline_ms']:9.2f}"
        interval = " ".join(f"{n:.3f}" for n in result.get("interval95", []))
        print(f"{project:26} {times}  {result['ratio']:.3f}  {interval}")
    if args.noise:
        print("project                    tool               steal   throttled   majflt  adopted  drain ms   CPU gap  peak @ round")
        for project, data in projects.items():
            for name, stats in data["noise"].items():
                count = stats["throttled"]
                throttle = "-" if count is None else f"{count}/{report['rounds']}"
                gap = stats["cgroup_gap"]
                extra = "-" if gap is None else f"{gap['total']:8.1%} {gap['peak']:7.1%} @ {gap['round']}"
                print(f"{project:26} {name:16} {stats['steal']:7.1%} {throttle:>11} {stats['major']:8} "
                      f"{stats['orphans']:8} {stats['drain_ms']:9.3f} {extra}")


if __name__ == "__main__":
    main()
