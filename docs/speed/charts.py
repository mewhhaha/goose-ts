"""Draw the README charts from results.json.

With --reports, read only the report paths and package versions from results.json.
Audit both raw reports together and recalculate all plotted numbers before drawing.
"""

import argparse
import json
import re
import statistics
from html import escape
from pathlib import Path

import analyze
import bench
from compare import FLAGS

HERE = Path(__file__).parent
LABELS = {
    "checks": {"rattle": "ts-rattle", "goose": "ts-goose", "rusty": "ts-rattle (Rust)",
               "tsc-rs": "tsc-rs", "tsrs": "tsrs", "tsc": "tsc"},
    "wasm": {"tsrs": "tsrs", "goose": "ts-goose", "tsc-rs": "tsc-rs (speed)", "small": "tsc-rs (size)"},
}
STYLE = """<style>
.card { fill: #ffffff; stroke: #dddddd }
text { font: 13px -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: #191919 }
.title { font-size: 15px; font-weight: 600 }
.note { fill: #666666; font-size: 12px }
.strong { font-weight: 600 }
.base { stroke: #bbbbbb }
.range { stroke: #18212d; stroke-width: 1.5 }
.goose { fill: #257de0 }
.other { fill: #b4b4b4 }
@media (prefers-color-scheme: dark) {
.card { fill: #191919; stroke: #3a3a3a }
text { fill: #efefef }
.note { fill: #9c9c9c }
.base { stroke: #555555 }
.range { stroke: #f0f3f8 }
.goose { fill: #338ced }
.other { fill: #6b6b6b }
}
</style>"""


def from_reports(settings):
    reports = {key: analyze.read_report(HERE / settings[key]["report"]) for key in LABELS}
    native, wasm = reports["checks"], reports["wasm"]
    analyze.check_inputs(native, wasm)
    for field in ("cpu", "cpus", "cpu_max", "memory_max", "kernel", "gomaxprocs", "harness_sha256", "rounds", "warmups"):
        if native[field] != wasm[field]:
            raise ValueError(f"chart runs differ in {field}")
    results = {}
    for key, report in reports.items():
        labels = LABELS[key]
        if key == "checks" and "rattle" not in report["commands"]:
            labels = {name: label for name, label in labels.items() if name != "rattle"}
        if (report["workload"] != "t3code" or list(report["projects"]) != bench.PROJECTS
                or report["preflight"] != "--listFiles" or not report["require_order"]
                or report["output_hashes"] != "sha256" or report["order_scheme"] != "seeded-reverse"
                or report["warmups"] < 1 or report["rounds"] < 6
                or set(report["commands"]) != set(labels) | {"aa", "reference"}):
            raise ValueError(f"expected a complete {key} chart run")
        analyze.check_order(report)
        baseline = ("rattle" if "rattle" in labels else "rusty") if key == "checks" else "tsrs"
        analyze.control_labels(report, "goose", baseline, "aa")
        projects = {}
        for project, data in report["projects"].items():
            if data["flags"] != FLAGS or not data.get("project_error"):
                raise ValueError(f"missing full check or project error in {project}")
            row = projects[project] = {}
            for name, label in labels.items():
                # Never pool the control, choose a mode per project or use a cached summary.
                times = [r["wall_ns"] for r in data["rows"] if not r["warmup"] and r["tool"] == name]
                q1, median, q3 = statistics.quantiles(times, n=4, method="inclusive")
                options = [s for s in report["commands"][name][1:] if s.startswith("--") or s.isdigit()]
                row[label] = dict(seconds=round(median / 1e9, 6), iqr=[round(q / 1e9, 6) for q in (q1, q3)],
                                  options=" ".join(options))
        results[key] = dict(report=settings[key]["report"], versions=settings[key]["versions"],
                            date=report["started"][:10], processor=f"{report['cpu']}, {len(report['cpus'])} vCPUs",
                            t3code=report["revision"], rounds=report["rounds"], warmups=report["warmups"],
                            projects=projects)
    return results


def seconds(value):
    return f"{value:.2f} s" if value < 10 else f"{value:.1f} s"


def bar(x, y, width, height, kind):
    """A bar that is square where it starts and rounded where it ends."""
    width = max(width, 2)
    r = min(4, width / 2)
    return (f'<path class="{kind}" d="M{x} {y}h{width - r:.1f}a{r:.1f} {r:.1f} 0 0 1 {r:.1f} {r:.1f}v{height - 2 * r:.1f}'
            f'a{r:.1f} {r:.1f} 0 0 1 -{r:.1f} {r:.1f}h-{width - r:.1f}z"/>')


def draw(path, title, rows, description, width=420, label_width=104):
    """Draw the median as a bar with whiskers at the first and third quartiles."""
    left = 16 + label_width
    room = width - left - 72
    largest = max((iqr[1] if iqr else value) for _, value, iqr in rows if value)
    note = "Median seconds and middle 50% · lower is better" if all(r[2] for r in rows) else "Median seconds · lower is better"
    parts = []
    y = 62
    for label, value, iqr in rows:
        kind = "goose" if label.startswith("ts-goose") else "other"
        strong = ' class="strong"' if kind == "goose" else ""
        parts.append(f'<text x="{left - 8}" y="{y + 13}" text-anchor="end"{strong}>{escape(label)}</text>')
        if value is None:
            parts.append(f'<text x="{left + 6}" y="{y + 13}" class="note">no matching result</text>')
        else:
            length = room * value / largest
            parts.append(bar(left, y, length, 18, kind))
            if iqr:
                lo, hi = (left + room * q / largest for q in iqr)
                parts.append(f'<path class="range" d="M{lo:.1f} {y + 4}v10m0 -5H{hi:.1f}m0 -5v10"/>')
                length = hi - left
            parts.append(f'<text x="{left + max(length, 2) + 6:.1f}" y="{y + 13}"{strong}>{seconds(value)}</text>')
        y += 24
    height = y + 10
    path.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img">\n'
                    f"<title>{escape(description)}</title>\n{STYLE}\n"
                    f'<rect class="card" x="0.5" y="0.5" width="{width - 1}" height="{height - 1}" rx="8"/>\n'
                    f'<text x="16" y="27" class="title">{escape(title)}</text>\n<text x="16" y="46" class="note">{escape(note)}</text>\n'
                    + "\n".join(parts) + f'\n<path class="base" d="M{left - 0.5} 58V{y - 2}"/>\n</svg>\n')
    return f'<img width="49%" src="docs/speed/{path.name}" alt="{escape(description)}">'


def describe(times):
    return ", ".join(f"{name} {seconds(time)}" if time else f"{name} no matching result" for name, time, _ in times)


def fill(text, name, content):
    """Puts content between the comments <!-- speed:name --> and <!-- /speed:name -->."""
    pattern = re.compile(rf"(<!-- speed:{name} -->\n).*?(<!-- /speed:{name} -->)", re.DOTALL)
    text, count = pattern.subn(lambda match: match[1] + content + "\n" + match[2], text)
    if count != 1:
        raise SystemExit(f"README.md has no place for speed:{name}")
    return text


def conditions(section):
    versions = ", ".join(f"{name} {version}" for name, version in section["versions"].items())
    commit = section["t3code"]
    return (f"<sub>{versions}. [T3 Code {commit[:7]}](https://github.com/pingdotgg/t3code/tree/{commit}). "
            f"{section['processor']}. {section['date']}.</sub>")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reports", action="store_true", help="recompute results.json from the two raw reports")
    args = parser.parse_args()
    path = HERE / "results.json"
    results = json.loads(path.read_text())
    if args.reports:
        results = from_reports(results)
    readme = HERE.parent.parent / "README.md"
    text = readme.read_text()
    for name, prefix, runtime in (("checks", "", "Native"), ("wasm", "wasm-", "V8")):
        images = []
        for project, tools in results[name]["projects"].items():
            rows = [(label, tool.get("seconds"), tool.get("iqr")) for label, tool in tools.items()]
            rows.sort(key=lambda row: (row[1] is None, row[1]))
            file = HERE / f"{prefix}{project.split('/')[1]}.svg"
            images.append(draw(file, project, rows, f"{runtime} medians for {project}: {describe(rows)}"))
        text = fill(text, name, "<p>\n" + "\n".join(images) + "\n</p>\n\n" + conditions(results[name]))
    if args.reports:
        path.write_text(json.dumps(results, indent=1) + "\n")
    readme.write_text(text)


if __name__ == "__main__":
    main()
