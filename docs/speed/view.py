"""Write a self-contained, interactive view of one or more audited timing reports."""

import argparse
import json
import math
from pathlib import Path
import shlex

import analyze


def series(report, candidate, baseline, metric):
    result = analyze.compare(report, candidate, baseline, metric, balanced=True)
    for project, runs in analyze.pairs(report, candidate, baseline, metric):
        data = result["projects"][project]
        data["blocks"] = [math.exp(value) for value in analyze.balanced_logs(runs)]
        starts = {(r["round"], r["tool"]): r["start_ns"] for r in report["projects"][project]["rows"]
                  if not r["warmup"]}
        data["rounds"] = [[a/1e6, b/1e6, starts[i, candidate] < starts[i, baseline]]
                          for i, (a, b) in enumerate(runs)]
    return result


def suite(title, report, candidate, baseline, control):
    labels = analyze.control_labels(report, candidate, baseline, control)
    metrics = {}
    for metric in ("wall", "tree", "cpu"):
        check = series(report, control, baseline, metric)
        others = [series(report, candidate, name, metric) for name in labels]
        for entry in others:
            entry["assessment"] = analyze.assessment(entry["overall"], check["overall"])
        metrics[metric] = dict(check=check, comparisons=others)
    commands = {k: shlex.join(v) for k, v in report["commands"].items()}
    projects = [dict(name=p, files=d.get("files"), flags=shlex.join(d.get("flags", [])),
                     inputs=d.get("inputs_sha256")) for p, d in report["projects"].items()]
    return dict(title=title, candidate=candidate, baseline=baseline, control=control, commands=commands,
                projects=projects, metrics=metrics, rounds=report["rounds"], warmups=report["warmups"],
                cpus=report.get("cpus"), seed=report["seed"], revision=report.get("revision"))


def render(suites):
    # Project names, commands and labels can contain HTML, including a closing script tag.
    data = json.dumps(suites, allow_nan=False, separators=(",", ":")).replace("<", r"\u003c")
    return Path(__file__).with_name("view.html").read_text().replace("<!--REPORTS-->", data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", nargs=5, action="append", required=True,
                        metavar=("TITLE", "REPORT", "CANDIDATE", "BASELINE", "CONTROL"))
    parser.add_argument("--same-inputs", action="store_true", help="require the same workload in all reports")
    parser.add_argument("--out", type=Path, required=True, help="new HTML file")
    args = parser.parse_args()
    reports = [analyze.read_report(Path(run[1])) for run in args.run]
    if args.same_inputs:
        for report in reports[1:]:
            analyze.check_inputs(reports[0], report)
    page = render([suite(title, report, *labels)
                   for (title, _, *labels), report in zip(args.run, reports, strict=True)])
    with args.out.open("x", encoding="utf-8") as out:
        out.write(page)


if __name__ == "__main__":
    main()
