"""Verify the published graphs without installing a compiler or T3 Code."""

import json
from pathlib import Path
import shutil
import statistics
import sys
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

import analyze
import bench
import charts


class Charts(unittest.TestCase):
    def setUp(self):
        self.settings = json.loads((charts.HERE / "results.json").read_text())
        self.reports = {charts.HERE / s["report"]: analyze.read_report(charts.HERE / s["report"])
                        for s in self.settings.values()}

    def labels(self, key):
        """The bars of a chart. ts-rattle's main branch is not in every run."""
        commands = self.reports[charts.HERE / self.settings[key]["report"]]["commands"]
        return {tool: name for tool, name in charts.LABELS[key].items() if tool != "rattle" or tool in commands}

    def test_published_medians_exclude_warmups_and_controls(self):
        for key, section in self.settings.items():
            report = self.reports[charts.HERE / section["report"]]
            self.assertEqual(list(section["projects"]), bench.PROJECTS)
            for project, results in section["projects"].items():
                self.assertEqual(set(results), set(self.labels(key).values()))
                for tool, name in self.labels(key).items():
                    times = [r["wall_ns"] for r in report["projects"][project]["rows"]
                             if r["tool"] == tool and r["round"] >= 0]
                    self.assertEqual(len(times), section["rounds"])
                    self.assertEqual(results[name]["seconds"], round(statistics.median(times) / 1e9, 6))

    def test_reject_changed_diagnostics_and_control(self):
        native = self.reports[charts.HERE / self.settings["checks"]["report"]]
        with patch.object(analyze, "read_report", self.reports.__getitem__):
            row = native["projects"]["apps/server"]["rows"][-1]
            with patch.dict(row, stdout_sha256="changed"), self.assertRaisesRegex(ValueError, "unexpected command output"):
                charts.from_reports(self.settings)
            native["commands"]["aa"].append("--singleThreaded")
            with self.assertRaisesRegex(ValueError, "baseline and control differ"):
                charts.from_reports(self.settings)

    def test_regeneration_matches_readme_and_all_graphs(self):
        source = charts.HERE
        labels = {key: self.labels(key) for key in charts.LABELS}
        with tempfile.TemporaryDirectory() as work:
            target = Path(work) / "docs" / "speed"
            (target / "evidence").mkdir(parents=True)
            for report in self.reports:
                shutil.copyfile(report, target / "evidence" / report.name)
            for name in ("results.json", "../../README.md"):
                shutil.copyfile(source / name, target / name)
            with patch.object(charts, "HERE", target), patch.object(sys, "argv", ["charts.py", "--reports"]):
                charts.main()
            graphs = list(target.glob("*.svg"))
            self.assertEqual(len(graphs), 2 * len(bench.PROJECTS))
            for graph in graphs:
                svg = ElementTree.parse(graph)
                self.assertEqual(len(svg.findall(".//{*}path[@class='goose']")), 1)
                self.assertEqual(len(svg.findall(".//{*}path[@class='range']")),
                                 len(labels["wasm" if graph.name.startswith("wasm-") else "checks"]))
            for name in ("results.json", "../../README.md", *(graph.name for graph in graphs)):
                self.assertEqual((target / name).read_bytes(), (source / name).read_bytes(), name)
