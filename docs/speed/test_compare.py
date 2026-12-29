"""python3 -B -m unittest discover -s docs/speed"""

import gzip
import json
import os
from pathlib import Path
import random
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import analyze
import bench
import blocks
import compare
import hotspots
import lanes
import resident
import training
import view
import workdiff


class Comparison(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.project = self.root / "packages/contracts"
        self.project.mkdir(parents=True)
        (self.root / "tsconfig.base.json").write_text(
            '{"extends":"./tsconfig.effect.json","compilerOptions":{"plugins":[{}],"strict":true,}}')
        (self.project / "tsconfig.json").write_text(
            '{"extends":["../../tsconfig.base.json", "../../tsconfig.effect.json"], // note\n'
            '"compilerOptions":{"plugins":[{}]},"include":["src/*"],}')

    def test_training_compares_function_indices(self):
        names = {3: "repeat", 4: "repeat"}
        first = blocks.summarize("body 3 2 2 12 0\ncalls 1 4", names)
        larger = blocks.summarize("body 4 2 3 19 0", names)
        delta = training.difference(first, larger)
        self.assertEqual((delta["instruction_delta"], delta["absolute_deltas"]), (7, 31))
        self.assertEqual([r["index"] for r in delta["largest"]], [4, 3])
        self.assertEqual(training.difference(first, first)["changed_functions"], 0)
        larger["instructions"] += 1
        with self.assertRaisesRegex(ValueError, "breakdown"):
            training.difference(first, larger)

    def test_saved_training_profiles(self):
        wasm = self.root / "compiler.wasm"
        wasm.write_bytes(b"\0asm\1\0\0\0")
        raw = self.root / "blocks"
        raw.write_bytes(b"one")
        packed = self.root / "blocks.gz"
        packed.write_bytes(gzip.compress(raw.read_bytes()))
        reader = self.root / "reader"
        reader.write_bytes(b"wtime")

        def decode(args, *, text):
            self.assertEqual(args[-1].read_bytes(), b"one")
            return "body 4 2 3 19 0"

        with patch("training.subprocess.check_output", side_effect=decode):
            data = training.compare_profiles(wasm, [raw, packed], reader, None, self.root)
        a, b = data["profiles"]
        self.assertEqual(a["counts_sha256"], b["counts_sha256"])
        self.assertEqual(b["relative_to_first"]["instruction_delta"], 0)
        self.assertEqual(a["visits"], 3)

    def test_scoped_config(self):
        with bench.temporary_configs(self.root, ["packages/contracts"]):
            self.assertEqual(json.loads((self.root / bench.BASE).read_text()), {"compilerOptions": {"strict": True}})
            copy = json.loads((self.project / bench.CONFIG).read_text())
            self.assertEqual(copy["extends"], ["../../" + bench.BASE])
            self.assertEqual(copy["include"], ["src/*"])
            self.assertEqual(copy["compilerOptions"], {})
        self.assertFalse((self.root / bench.BASE).exists())
        self.assertFalse((self.project / bench.CONFIG).exists())

    def test_never_delete_existing_config(self):
        path = self.project / bench.CONFIG
        path.write_text("unrelated")
        with self.assertRaises(FileExistsError), bench.temporary_configs(self.root, ["packages/contracts"]):
            pass
        self.assertEqual(path.read_text(), "unrelated")
        self.assertFalse((self.root / bench.BASE).exists())

    def test_project_error_requires_original_diagnostics_and_one_more(self):
        config = Path("packages/contracts/tsconfig.json")
        (self.project / "src").mkdir()
        main = self.project / "src/main.ts"
        main.write_text("export const n: number = 'bad';")
        original = 2, b"src/main.ts(1,14): error TS2322: original\n", b""
        extra = b"src/ts-goose-bench-error.tmp.ts(1,7): error TS2322: extra\n"
        source = main.with_name("ts-goose-bench-error.tmp.ts")
        overlay = self.project / "tsconfig.bench-error.tmp.json"
        roots = ["./src/main.ts"]
        listing = f"{main}\n{source}\n".encode()

        def verify(output, listing=listing, skip_check=False):
            def fake(argv, cwd, limit, *, env=None):
                self.assertEqual(cwd, self.project)
                self.assertTrue(source.is_file())
                self.assertEqual(json.loads(overlay.read_text())["files"], roots + ["src/" + source.name])
                if skip_check and argv[0] == "goose" and "--listFiles" not in argv:
                    return {}, original
                return {}, (2, output + (listing if "--listFiles" in argv else b""), b"")
            with patch.object(compare, "invoke", side_effect=fake):
                return compare.project_error({"reference": ["tsc"], "test": ["goose"]}, self.root, config,
                                             roots, [str(main.relative_to(self.root))], original, 5)

        self.assertEqual(verify(extra + original[1])["files"], 2)
        for output in (original[1], extra, extra + extra + original[1]):
            with self.assertRaises(ValueError):
                verify(output)
        with self.assertRaises(ValueError):
            verify(extra + original[1], f"{source}\n".encode())
        with self.assertRaises(ValueError):
            verify(extra + original[1], skip_check=True)
        self.assertFalse(source.exists())
        self.assertFalse(overlay.exists())
        overlay.write_text("existing")
        with self.assertRaises(FileExistsError):
            verify(extra + original[1])
        self.assertFalse(source.exists())
        self.assertEqual(overlay.read_text(), "existing")
        self.assertEqual(main.read_text(), "export const n: number = 'bad';")

    def test_custom_config(self):
        project = "packages/contracts/tsconfig.full.json"
        config = self.root / project
        config.write_text('{"files":["main.ts"]}')
        main = self.project / "main.ts"
        main.write_text("export const n = 1")
        out = self.root / "trial.json"

        def fake(argv, cwd, limit, *, env=None):
            if "--version" in argv:
                return {}, (0, b"Version 7.1.2\n", b"")
            if cwd != self.project:
                return {}, (2, b"bad.ts(1,1): error TS2322: mismatch\n", b"")
            self.assertEqual(argv[1:3], ["-p", config.name])
            if "--showConfig" in argv:
                return {}, (0, b'{"compilerOptions":{"noEmit":true},"files":["main.ts"]}', b"")
            if argv[-1] in ("--listFiles", "--listFilesOnly"):
                return {}, (0, b"main.ts\n", b"")
            return dict(wall_ns=10, tree_ns=11, user_us=1, system_us=1), (0, b"", b"")

        args = ["compare", str(self.root), "--reference", sys.executable, "--tool", "test=" + sys.executable,
                "--config", project, "--rounds", "2", "--warmups", "1", "--require-order", "--out", str(out)]
        with patch.object(sys, "argv", args), patch.object(compare, "invoke", side_effect=fake), patch("builtins.print"):
            compare.main()
        report = json.loads(out.read_text())
        self.assertTrue(report["complete"])
        self.assertTrue(report["require_order"])
        self.assertEqual(report["versions"]["test"]["stdout"], "Version 7.1.2\n")
        self.assertEqual(report["projects"][project]["flags"][1], config.name)
        self.assertEqual(len(report["projects"][project]["rows"]), 3)
        self.assertEqual(report["projects"][project]["file_order_sha256"],
                         dict.fromkeys(["test", "reference"], compare.digest(b"packages/contracts/main.ts")))
        self.assertEqual(config.read_text(), '{"files":["main.ts"]}')
        with patch.object(sys, "argv", args), patch.object(compare, "invoke", side_effect=fake), self.assertRaises(FileExistsError):
            compare.main()
        self.assertTrue(json.loads(out.read_text())["complete"])

    def test_reference_order_after_timing(self):
        project = "packages/contracts"
        config = Path(project, "tsconfig.json")
        for name in ("a.ts", "b.ts"):
            (self.project / name).write_text("export {}")
        commands = {"reference": ["oracle"], "tool": ["trial"]}
        for listing in (False, True):
            args = SimpleNamespace(limit=5, config=True, list_only=listing, require_order=True,
                                   project_error=False, seed=13, warmups=1, rounds=2)
            calls = []

            def fake(argv, cwd, limit, *, env=None):
                reply = b""
                if "--showConfig" in argv:
                    reply = b'{"compilerOptions":{"noEmit":true},"files":["a.ts","b.ts"]}'
                elif argv[-1] in ("--listFiles", "--listFilesOnly"):
                    if argv[0] == "oracle":
                        calls.append(argv[-1])
                    changed = len(calls) == (2 if listing else 3)
                    reply = b"b.ts\na.ts\n" if changed else b"a.ts\nb.ts\n"
                return {"wall_ns": 10}, (0, reply, b"")

            with patch.object(compare, "invoke", side_effect=fake), patch("builtins.print"):
                with self.assertRaisesRegex(ValueError, "inputs changed"):
                    compare.measure({"projects": {}}, self.root, project, config, commands, args)
            self.assertEqual(calls, ["--listFilesOnly"] + (["--listFilesOnly"] if listing else ["--listFiles"] * 2))

    def test_refuse_project_caches_and_instrumentation(self):
        for flag in ["--check-cache DIR", "--check-image=path", "--parse-cache path", "--noCheck",
                     "--checkerCostCache foo", "--write-image bar", "--prof",
                     "--listFilesOnly", "--cpu-prof", "--generateTrace DIR", "--skipLibCheck", "--noResolve"]:
            with self.assertRaises(ValueError):
                compare.benchmark_command(sys.executable + " " + flag)
        self.assertEqual(compare.benchmark_command(sys.executable + " --fast --checkers 4")[1:],
                         ["--fast", "--checkers", "4"])

    def test_hidden_mode_and_profiling_switches(self):
        for key in ("GOPORT_FAST", "TSRS_FAST", "GOPORT_LOAD_PREP", "GOPORT_TRACE", "NODE_OPTIONS", "TS_GOOSE_TRACE"):
            with self.assertRaisesRegex(ValueError, key):
                compare.check_environment({key: "1"})
        compare.check_environment({"GOPORT_LAUNCH": "0", "GOMAXPROCS": "4"})

    def test_same_error_count_does_not_pass(self):
        expected = 2, b"file.ts(1,1): error TS2322: x", b""
        for wrong in [(1, expected[1], b""), (2, expected[1].replace(b"x", b"y"), b""), (*expected[:2], b"warning")]:
            with self.assertRaises(ValueError):
                compare.expect("broken", wrong, expected)

    def test_reference_requires_successful_check_or_source_error(self):
        compare.check_reference((0, b"", b""))
        compare.check_reference((2, b"scripts/a.ts(23,2): error TS2322: mismatch", b""))
        for bad in [(2, b"", b""), (2, b"error TS5058: missing path", b""),
                    (2, b"tsconfig.json(3,1): error TS6053: missing file", b""),
                    (0, b"", b"warning")]:
            with self.assertRaises(ValueError):
                compare.check_reference(bad)

    def test_check_files(self):
        def files(output):
            with patch.object(compare, "invoke", return_value=({}, (0, output.encode(), b""))):
                return compare.files(["tsc"], self.project, 1, self.root)[0]
        self.assertEqual(files("bundled:///libs/lib.dom.d.ts\nfile.ts\n"),
                         files(f"{self.project}/file.ts\n/compiler/lib.dom.d.ts\n"))
        self.assertNotEqual(files(f"{self.project}/lib.dom.d.ts\nfile.ts\n"),
                            files("bundled:///libs/lib.dom.d.ts\nfile.ts\n"))
        self.assertNotEqual(files("file.ts\nfile.ts\n"), files("file.ts\n"))
        with self.assertRaises(ValueError):
            files("")

    def test_listing_while_checking(self):
        diag = b"main.ts(1,1): error TS2322: mismatch\n"
        listing = b"main.ts\n"
        reference = (2, diag, b"")
        for out in (diag + listing, listing + diag):
            with patch.object(compare, "invoke", return_value=({}, (2, out, b""))) as run:
                self.assertEqual(compare.files(["tsc"], self.project, 1, self.root, reference)[1], listing)
                self.assertEqual(run.call_args.args[0][-1], "--listFiles")
        for result in ((2, listing, b""), (2, diag, b""), (0, diag + listing, b"")):
            with patch.object(compare, "invoke", return_value=({}, result)), self.assertRaises(ValueError):
                compare.files(["tsc"], self.project, 1, self.root, reference)

    def test_file_order(self):
        def listing(output):
            with patch.object(compare, "invoke", return_value=({}, (0, output, b""))):
                return compare.files(["tsc"], self.project, 1, self.root)
        original = listing(b"bundled:///libs/lib.dom.d.ts\nfile.ts\n")
        installed = listing(b"/compiler/lib.dom.d.ts\nfile.ts\n")
        reversed_order = listing(b"file.ts\n/compiler/lib.dom.d.ts\n")
        self.assertEqual(original[2], installed[2])
        self.assertEqual(original[0], reversed_order[0])
        self.assertNotEqual(original[2], reversed_order[2])

    def test_balanced_pairs(self):
        names = ["goose", "rattle", "control"]
        orders = list(compare.schedule(names, 12, random.Random(12)))
        self.assertEqual(orders, list(compare.schedule(names, 12, random.Random(12))))
        for a, b in zip(orders[::2], orders[1::2]):
            self.assertEqual(sorted(a), sorted(names))
            self.assertEqual(a, b[::-1])

    def test_require_order_audits_both_programs(self):
        commands = {"reference": ["tsc"], "tool": ["other"]}
        original = {"reference": "o", "tool": "o"}
        inserted = {"reference": "i", "tool": "i"}
        data = {"file_order_sha256": original, "project_error": {"file_order_sha256": inserted}}
        compare.check_file_order(commands, "p", data)
        report = {"commands": commands, "projects": {"p": data}, "require_order": True, "rounds": 2, "warmups": 1}
        inserted["tool"] = "x"
        with self.assertRaisesRegex(ValueError, "with error.*different order"):
            analyze.check_order(report)
        inserted["tool"] = "i"
        original["tool"] = "x"
        with self.assertRaisesRegex(ValueError, "original.*different order"):
            analyze.check_order(report)
        del original["tool"]
        with self.assertRaisesRegex(ValueError, "missing or extra"):
            analyze.check_order(report)

    def test_inherited_config(self):
        def inspect(options, roots=("file.ts",)):
            data = json.dumps(dict(compilerOptions=options, files=roots)).encode()
            with patch.object(compare, "invoke", return_value=({}, (0, data, b""))):
                return compare.configuration(["tsc"], self.project, 10)

        clean = {"noEmit": True, "incremental": False, "plugins": []}
        self.assertEqual(inspect(clean)["roots"], 1)
        single = inspect({**clean, "singleThreaded": True})
        self.assertEqual(single["semantic_sha256"], inspect(clean)["semantic_sha256"])
        self.assertNotEqual(single["sha256"], inspect(clean)["sha256"])
        self.assertNotEqual(inspect(clean)["semantic_sha256"], inspect({**clean, "strict": True})["semantic_sha256"])
        for key in ("plugins", "composite", "incremental", "noCheck"):
            with self.assertRaises(ValueError):
                inspect({**clean, key: [{}] if key == "plugins" else True})
        with self.assertRaises(ValueError):
            inspect(clean, [])

    def test_only_known_show_config_rejection_is_allowed(self):
        error = (1, b"", b"ts-goose does not support --showConfig\n")
        with patch.object(compare, "invoke", return_value=({}, error)):
            self.assertIsNone(compare.configuration(["goose"], self.project, 10, candidate=True))
            with self.assertRaises(ValueError):
                compare.configuration(["tsc"], self.project, 10)
        with patch.object(compare, "invoke", return_value=({}, (1, b"", b"failed\n"))):
            with self.assertRaises(ValueError):
                compare.configuration(["other"], self.project, 10, candidate=True)

    def test_fingerprint_implicit_artifacts(self):
        launcher = self.project / "ts-goose"
        launcher.write_text("run")
        (self.project / "tsc").write_text("binary")
        package = self.root / "node-module"
        package.mkdir()
        worker = package / "worker.js"
        worker.write_text("host")
        before = compare.fingerprints([[str(launcher)]], [package])
        self.assertEqual(len(before), 3)
        worker.write_text("changed")
        self.assertNotEqual(before, compare.fingerprints([[str(launcher)]], [package]))

    def test_library_sources_and_embedded_bytes(self):
        source = self.root / "lib.d.ts"
        source.write_bytes(b"interface Array<T> {}")
        other = self.project / source.name
        other.write_bytes(source.read_bytes())
        wasm = self.root / "bundled.wasm"
        wasm.write_bytes(b"module" + source.read_bytes() + b"tail")
        checked = compare.libraries([self.root, self.project, wasm])
        self.assertEqual(checked["sha256"][source.name], compare.digest(source.read_bytes()))
        for path in (other, wasm):
            path.write_bytes(b"interface Array<T> { length: number }")
            with self.assertRaises(ValueError):
                compare.libraries([self.root, self.project if path == other else wasm])

    def test_paired_statistics_exclude_warmups(self):
        # The ratio of medians is 1.5. The median of paired ratios is 2.
        runs = [(1, 200), (2, 4), (20, 30), (200, 400), (4, 8), (30, 45), (400, 800)]
        rows = [dict(tool=name, warmup=i == 0, wall_ns=x*1000000, tree_ns=x*1000000, user_us=0, system_us=0)
                for i, pair in enumerate(runs) for name, x in zip("ab", pair)]
        result = compare.summarize(rows, ["a", "b"], 1)
        self.assertEqual(result["b"]["ratio"], 2)
        self.assertEqual(result["b"]["ms"], 37.5)
        self.assertNotIn("interval95", result["b"])
        self.assertEqual(compare.paired([1] * 24, 1)["interval95"], [1, 1])
        self.assertAlmostEqual(compare.paired([.5, 2], 1)["ratio"], 1)

    def test_timeout_and_child_reaping(self):
        compare.subreaper()
        with self.assertRaises(TimeoutError):
            compare.invoke([sys.executable, "-c", "import time; time.sleep(10)"], self.root, .05)
        # Descendant retains the output file and writes after the leader exits.
        row, actual = compare.invoke([sys.executable, "-c",
            "import os,time\nif os.fork(): os._exit(2)\ntime.sleep(.04)\nprint('worker')"], self.root, 5)
        self.assertEqual(actual, (2, b"worker\n", b""))
        self.assertEqual(row["orphans"], 1)
        self.assertGreaterEqual(row["tree_ns"], row["wall_ns"])
        self.assertEqual(sum(d[2] for d in row["cpu_ticks"]), row["steal_ticks"])

    def test_guest_and_stolen_ticks_on_allowed_cpus(self):
        from unittest.mock import mock_open
        data = "cpu 100 0 0 0 0 0 0 0\ncpu0 10 1 5 4 2 3 2 8 1 0\ncpu1 4 1 0 5 0 0 0 7 0 0\n"
        with patch("builtins.open", mock_open(read_data=data)), patch("os.sched_getaffinity", return_value={0}):
            self.assertEqual(compare.cpu_ticks(), [(21, 6, 8)])

    def test_analysis_uses_round_keys_and_rejects_gaps(self):
        rows = [dict(tool=tool, round=i, warmup=False, wall_ns=10*i+t, tree_ns=20*i+t,
                     user_us=10*i+t, system_us=3) for i in [0, 1] for tool, t in zip("ab", [1, 2])]
        report = dict(complete=True, rounds=2, projects={"p": {"rows": rows[::-1]}})
        self.assertEqual(list(analyze.pairs(report, "b", "a", "tree")), [("p", [(2, 1), (22, 21)])])
        self.assertEqual(list(analyze.pairs(report, "b", "a", "cpu"))[0][1][0], (5000, 4000))
        runs = [[(2, 1)]*12, [(1, 2)]*12]
        self.assertEqual(analyze.overall(runs, 2), {"ratio": 1, "interval95": [1, 1]})
        for bad in [rows[:-1], [*rows, rows[1]]]:
            report["projects"]["p"]["rows"] = bad
            with self.assertRaises(ValueError):
                list(analyze.pairs(report, "b", "a", "wall"))
        with self.assertRaises(ValueError):
            list(analyze.pairs({"complete": False}, "b", "a", "wall"))

    def test_noise_uses_whole_tree_and_cpu_set(self):
        trial = dict(tool="a", round=0, warmup=False, wall_ns=990_000_000, tree_ns=1_000_000_000,
                     orphans=2, major_faults=1, steal_ticks=30, cgroup_nr_throttled=3)
        rows = [trial, {**trial, "warmup": True}, {**trial, "tool": "b"}]
        report = dict(cpus=[1, 4], ticks_per_second=100, projects={"pkg": {"rows": rows}})
        self.assertEqual(analyze.noise(report, "pkg", "a"),
                         dict(steal=.15, throttled=1, major=1, orphans=2, drain_ms=10, cgroup_gap=None))

    def test_cpu_gap_uses_totals_and_points_to_the_largest_fraction(self):
        short = dict(round=1, user_us=800, system_us=200, cgroup_usage_usec=1500)
        long = dict(round=0, user_us=8500, system_us=500, cgroup_usage_usec=9600)
        self.assertEqual(analyze.cgroup_gap([long, short]), dict(total=.11, peak=.5, round=1))
        # A delayed charge can make the measured interval look low.
        self.assertEqual(analyze.cgroup_gap([dict(short, cgroup_usage_usec=950)])["total"], -.05)
        self.assertIsNone(analyze.cgroup_gap([short, dict(long, user_us=0, system_us=0)]))
        self.assertIsNone(analyze.cgroup_gap([short, {}]))

    def test_raw_and_compressed_reports(self):
        trial = self.root / "trial.json"
        data = b'{"complete":false}'
        for contents in [data, gzip.compress(data)]:
            trial.write_bytes(contents)
            self.assertEqual(analyze.read_report(trial), {"complete": False})

    def test_recorded_exit_code(self):
        rows = [dict(tool="test", warmup=False, round=i, start_ns=20*i, wall_ns=10, tree_ns=19, exit=0)
                for i in range(2)]
        project = dict(flags=["--listFilesOnly"], reference_exit=2, rows=rows)
        report = dict(commands={"test": [], "reference": []}, projects={"p": project}, rounds=2, warmups=0)
        analyze.check_order(report)
        project["flags"] = []
        with self.assertRaisesRegex(ValueError, "exit status"):
            analyze.check_order(report)

    def test_audit_warmup_and_measured_output(self):
        error = "test.ts(1,2): error TS1234: source error\n"
        rows = [dict(tool="test", warmup=i < 0, round=i, start_ns=20*(i+1), wall_ns=10, tree_ns=19,
                     exit=2, stdout_sha256=compare.digest(error.encode()), stderr_sha256=compare.digest(b""))
                for i in range(-1, 2)]
        project = dict(flags=[], reference_exit=2, diagnostics=error, rows=rows)
        report = dict(commands={"test": [], "reference": []}, projects={"p": project},
                      rounds=2, warmups=1, output_hashes="sha256")
        analyze.check_order(report)
        rows[0]["stdout_sha256"] = compare.digest(b"another error")
        with self.assertRaisesRegex(ValueError, "command output"):
            analyze.check_order(report)
        project["flags"] = ["--listFilesOnly"]
        project["listing_sha256"] = {"test": compare.digest(b"test.ts\n")}
        for row in rows:
            row.update(exit=0, stdout_sha256=project["listing_sha256"]["test"])
        analyze.check_order(report)
        rows[2]["stderr_sha256"] = compare.digest(b"unexpected warning")
        with self.assertRaisesRegex(ValueError, "command output"):
            analyze.check_order(report)

    def test_recorded_order_and_no_overlap(self):
        rows = [dict(tool=name, warmup=False, round=i//2, start_ns=20*i, wall_ns=10, tree_ns=19)
                for i, name in enumerate("abba")]
        report = dict(commands={"a": [], "b": [], "reference": []}, projects={"p": {"rows": rows}},
                      rounds=2, warmups=0, complete=True, seed=2)
        analyze.check_order(report)
        result = analyze.compare(report, "b", "a", balanced=True)
        self.assertEqual(result["projects"]["p"], dict(ratio=1, candidate_ms=1e-5, baseline_ms=1e-5))
        self.assertEqual(result["overall"], dict(ratio=1))
        rows[1]["tree_ns"] = 21
        with self.assertRaisesRegex(ValueError, "overlapping"):
            analyze.check_order(report)
        rows[1]["tree_ns"] = 20
        rows[-1]["tool"], rows[-2]["tool"] = "b", "a"
        with self.assertRaisesRegex(ValueError, "reverse"):
            analyze.check_order(report)

    def test_identical_control_and_whole_field(self):
        argv = {"new": ["v2"], "old": ["v1"], "other": ["other"], "repeat": ["v1"]}
        rows = []
        for i, order in enumerate(compare.planned_orders(argv, "p", 8, 1, 2), start=-1):
            for name in order:
                duration = 9 if name == "new" else 10
                rows.append(dict(tool=name, warmup=i < 0, round=i, start_ns=20*len(rows),
                                 wall_ns=duration, tree_ns=14))
        report = dict(commands={**argv, "reference": ["tsc"]}, projects={"p": {"rows": rows}},
                      rounds=2, seed=8, warmups=1, complete=True, order_scheme="seeded-reverse")
        result = analyze.field(report, "new", "old", "repeat", balanced=True)
        self.assertEqual(result["identical"]["ratio"], 1)
        self.assertEqual(set(result["comparisons"]), {"old", "other"})
        self.assertAlmostEqual(result["comparisons"]["other"]["ratio"], 0.9)
        self.assertEqual(result["comparisons"]["old"]["assessment"], "too few blocks")
        with self.assertRaisesRegex(ValueError, "differ in commands"):
            analyze.field(report, "new", "old", "other")
        with self.assertRaisesRegex(ValueError, "distinct"):
            analyze.field(report, "new", "old", "old")
        report["versions"] = {"repeat": "unknown", "old": "1"}
        with self.assertRaisesRegex(ValueError, "differ in versions"):
            analyze.field(report, "new", "old", "repeat")

    def test_joint_draws_reuse_orders_and_keep_adjacent_blocks(self):
        # A pair of adjacent blocks must contain both signs, even at wraparound.
        alternating = [-1., 1.] * 6
        one = analyze.joint_width([[alternating]], 7, 1, repeats=100)
        self.assertEqual(one, 1.)
        self.assertEqual(analyze.joint_width([[alternating]], 7, 2, repeats=100), 0.)
        # A second column with opposite shifts has the same absolute error
        # for every draw, so it leaves the joint width unchanged.
        ratios = [float(2**i) for i in range(12)]
        width = analyze.joint_width([[ratios]], 7, 1, repeats=200)
        joint = analyze.joint_width([[ratios, [-x for x in ratios]]], 7, 1, repeats=200)
        self.assertEqual(joint, width)
        self.assertEqual(analyze.joint_width([[ratios, [2*x for x in ratios]]], 7, 1, repeats=200), 2*width)
        with self.assertRaisesRegex(ValueError, "at least six"):
            analyze.joint_width([[ratios[:-1]]], 7, 2)

    def test_joint_bands_and_project_sensitivity(self):
        argv = {"new": ["v2"], "old": ["v1"], "other": ["other"], "repeat": ["v1"]}
        report = dict(commands={**argv, "reference": ["tsc"]}, projects={}, rounds=12, seed=3,
                      warmups=1, complete=True, order_scheme="seeded-reverse")
        start = 0
        for project, elapsed in [("p", 8), ("q", 18)]:
            rows = []
            for i, order in enumerate(compare.planned_orders(argv, project, 3, 1, 12), start=-1):
                for name in order:
                    duration = {"new": elapsed, "other": 20}.get(name, 10)
                    rows.append(dict(tool=name, warmup=i < 0, round=i, start_ns=start,
                                     wall_ns=1 if i < 0 else duration, tree_ns=24))
                    start += 24
            report["projects"][project] = {"rows": rows}
        with self.assertRaisesRegex(ValueError, "require --balanced"):
            analyze.field(report, "new", "old", "repeat", simultaneous=1)
        result = analyze.field(report, "new", "old", "repeat", balanced=True, simultaneous=1)
        self.assertNotIn("simultaneous95", result["identical"])
        for name, ratio in [("old", 1.2), ("other", .6)]:
            row = result["comparisons"][name]
            self.assertAlmostEqual(row["ratio"], ratio)
            for limit in row["simultaneous95"]:
                self.assertAlmostEqual(limit, ratio)
            self.assertAlmostEqual(row["without"]["p"], ratio*1.5)
            self.assertAlmostEqual(row["without"]["q"], ratio/1.5)

    def test_independent_interval_check(self):
        try:
            import verify_intervals
        except ModuleNotFoundError as e:
            if e.name == "numpy":
                self.skipTest("the independent interval check uses NumPy")
            raise
        commands = {"reference": ["tsc"], "one": ["v1"], "two": ["v2"], "again": ["v1"]}
        report = dict(commands=commands, projects={}, rounds=24, seed=201, warmups=1, complete=True)
        start = 0
        for project in ("p", "q"):
            rows = []
            for i in range(-1, 24):
                order = ["one", "two", "again"]
                for name in order if i % 2 == 0 else reversed(order):
                    duration = 1 if i < 0 else 40 + (i // 2 if name == "two" else 0)
                    rows.append(dict(tool=name, warmup=i < 0, round=i, start_ns=start,
                                     wall_ns=duration, tree_ns=duration))
                    start += duration
            report["projects"][project] = {"rows": rows}
        result = analyze.field(report, "two", "one", "again", balanced=True, simultaneous=2)
        verify_intervals.audit(report, result)
        row = result["comparisons"]["one"]
        for field in ("interval95", "simultaneous95"):
            with self.subTest(field=field), patch.dict(row, {field: [1, 1]}):
                with self.assertRaises(AssertionError):
                    verify_intervals.audit(report, result)

    def test_identical_control_decision(self):
        lead = dict(ratio=.95, interval95=[.92, .99])
        loss = dict(ratio=1.05, interval95=[1.01, 1.08])
        same = dict(ratio=1, interval95=[.98, 1.01])
        self.assertEqual(analyze.assessment(lead, same), "less time")
        self.assertEqual(analyze.assessment(loss, same), "more time")
        self.assertEqual(analyze.assessment(same, same), "includes tie")
        self.assertEqual(analyze.assessment(lead, loss), "control excludes tie")
        shift = dict(ratio=1.06, interval95=[.98, 1.09])
        self.assertEqual(analyze.assessment(lead, shift), "within control shift")

    def test_view_uses_verified_pairs_and_treats_labels_as_text(self):
        project = "p</script><script>unexpected()"
        commands = {"goose": ["fast"], "rust": ["other"], "again": ["other"]}
        rows = []
        for i, order in enumerate(compare.planned_orders(commands, project, 42, 1, 2), start=-1):
            for name in order:
                ms = 100 if i < 0 else 8 if name == "goose" else 10
                rows.append(dict(tool=name, warmup=i < 0, round=i, start_ns=200_000_000*len(rows),
                                 wall_ns=ms*1_000_000, tree_ns=ms*2_000_000, user_us=ms*1000, system_us=1000))
        report = dict(commands={**commands, "reference": ["tsc"]}, projects={project: {"rows": rows}},
                      rounds=2, seed=42, warmups=1, complete=True, order_scheme="seeded-reverse")
        entry = view.suite("Test", report, "goose", "rust", "again")
        field = entry["metrics"]["wall"]
        row = field["comparisons"][0]["projects"][project]
        self.assertEqual(row["blocks"], [.8])
        self.assertEqual(row["rounds"], [[8, 10, row["rounds"][0][2]], [8, 10, not row["rounds"][0][2]]])
        self.assertEqual(field["check"]["overall"], {"ratio": 1})
        self.assertAlmostEqual(entry["metrics"]["cpu"]["comparisons"][0]["overall"]["ratio"], 9/11)
        page = view.render([entry])
        self.assertNotIn(project, page)
        data = page.split('id="data">', 1)[1].split('</script>', 1)[0]
        self.assertEqual(json.loads(data), [entry])
        rows[-1]["start_ns"] = 0
        with self.assertRaisesRegex(ValueError, "overlap"):
            view.suite("Test", report, "goose", "rust", "again")

    def test_seed_audit_includes_warmups(self):
        names = ["goose", "other", "control"]
        rows = []
        for i, order in enumerate(compare.planned_orders(names, "demo", 37, 2, 4), start=-2):
            for name in order:
                rows.append(dict(tool=name, warmup=i < 0, round=i, start_ns=20*len(rows), wall_ns=10, tree_ns=14))
        report = dict(commands=dict.fromkeys(names), projects={"demo": {"rows": rows}},
                      rounds=4, warmups=2, seed=37, order_scheme="seeded-reverse")
        analyze.check_order(report)
        # A different valid permutation still fails if it was not the one drawn.
        rows[0]["tool"], rows[1]["tool"] = rows[1]["tool"], rows[0]["tool"]
        with self.assertRaisesRegex(ValueError, "recorded seed"):
            analyze.check_order(report)

    def test_cross_report_inputs(self):
        gate = dict(flags=["-p", "overlay"], files=3, config_sha256="overlay", source_sha256="sentinel",
                    file_order_sha256={"reference": "012"}, exit=2, stdout_sha256="error")
        project = dict(flags=["-p", "app"], config={"roots": 2}, inputs_sha256="source", files=2,
                       files_sha256="files", reference_exit=0, diagnostics="", project_error=gate,
                       file_order_sha256={"reference": "01"})
        first = dict(complete=True, commands={"reference": ["/bin/tsc"]}, sha256={"/bin/tsc": "tsc"},
                     revision="abc", preflight="--listFiles", reference_version="7.1.2", workload="custom",
                     libraries={"sha256": {"lib.d.ts": "lib"}}, projects={"app": project})
        second = json.loads(json.dumps(first))
        second.update(commands={"reference": ["another/tsc"], "test": ["new"]}, sha256={"another/tsc": "tsc"})
        second["projects"]["app"]["file_order_sha256"]["test"] = "01"
        analyze.check_inputs(first, second)
        for obj, key in [(first, "revision"), (project, "inputs_sha256"), (gate, "stdout_sha256"),
                         (first["libraries"], "sha256"), (first["sha256"], "/bin/tsc")]:
            with patch.dict(obj, {key: "changed"}), self.assertRaisesRegex(ValueError, "different"):
                analyze.check_inputs(first, second)
        del project["project_error"]
        with self.assertRaisesRegex(ValueError, "different"):
            analyze.check_inputs(first, second)
        first["libraries"] = None
        with self.assertRaisesRegex(ValueError, "library"):
            analyze.check_inputs(first, second)

    def test_reverse_order_balance_and_sign_interval(self):
        runs = [(1, 2), (2, 1)] * 6
        self.assertEqual(analyze.balanced_median(runs), {"ratio": 1, "interval95": [1, 1]})
        self.assertEqual(analyze.overall([runs], 13, balanced=True), {"ratio": 1, "interval95": [1, 1]})
        self.assertNotIn("interval95", analyze.balanced_median(runs[:-2]))
        many = [(i, 1) for i in range(1, 13) for _ in range(2)]
        low, high = analyze.balanced_median(many)["interval95"]
        self.assertAlmostEqual(low, 3)
        self.assertAlmostEqual(high, 10)

    def test_profile(self):
        module = self.root / "test.wasm"
        module.write_bytes(b"\0asm\1\0\0\0\0\x0d\x04name\x01\x06\x01\x02\x03foo")
        self.assertEqual(hotspots.wasm_names(module), {2: "foo"})
        (self.root / "tsc-plain.map").write_text("4000 3\n1000 2\n")
        samples = self.root / "pc.tsv"
        samples.write_text("5 10 5 1000 -1 -1\n5 80 20 100a -1 -1\n6 100 8 0 -1 -1\n"
                           "6 300 15 5000 -1 -1\n5 350 13 1005 28 25\n")
        counts, info = hotspots.native(samples, hotspots.addresses(self.root, {2: "foo"}))
        self.assertEqual(counts, {"foo": 25, "(outside map)": 15, "(unsampled)": 8, "kernel: madvise COLLAPSE": 13})
        self.assertEqual(info["process_cpu_ns"], {"5": 38, "6": 23})
        self.assertEqual(info["timeline"]["5"], dict(first_ns=10, last_ns=350,
                         top_cpu_ns={"foo": 25, "kernel: madvise COLLAPSE": 13}))
        for data in ("5 10 5 1000 -1 -1\n5 9 2 100a -1 -1\n", "5 10 -1 1000 -1 -1\n"):
            samples.write_text(data)
            with self.assertRaisesRegex(ValueError, "clock"):
                hotspots.native(samples, hotspots.addresses(self.root, {2: "foo"}))

    def test_native_snapshot_must_match_the_mapped_code(self):
        plain, image = self.root / "tsc-plain", self.root / "tsc"
        data = bytearray(120)
        data[:7] = b"\x7fELF\x02\x01\x01"
        struct.pack_into("<HHIQQ", data, 16, 2, 62, 1, 0x401000, 64)
        struct.pack_into("<HH", data, 54, 56, 1)
        struct.pack_into("<IIQQQQQQ", data, 64, 1, 5, 120, 0x401000, 0, 4, 4, 1)
        plain.write_bytes(data + b"code")
        image.write_bytes(data + b"code and data")
        starts = [0x401000, 0x401003]
        result = hotspots.verify_code(plain, image, starts)
        self.assertEqual(result["segments"][0]["sha256"], compare.digest(b"code"))
        with self.assertRaisesRegex(ValueError, "map points outside"):
            hotspots.verify_code(plain, image, [0x401004])
        image.write_bytes(data + b"else")
        with self.assertRaisesRegex(ValueError, "different code"):
            hotspots.verify_code(plain, image, starts)
        image.write_bytes(data + b"cut")
        with self.assertRaisesRegex(ValueError, "invalid executable segment"):
            hotspots.verify_code(plain, image, starts)
        struct.pack_into("<Q", data, 24, 0x401004)
        image.write_bytes(data + b"code")
        with self.assertRaisesRegex(ValueError, "entry outside"):
            hotspots.verify_code(plain, image, starts)

    def test_profile_names_must_match_the_actual_module(self):
        module = self.root / "release.wasm"
        named = self.root / "named.wasm"
        header = b"\0asm\1\0\0\0"
        names = b"\0\x0d\x04name\x01\x06\x01\x02\x03foo"
        extra = b"\0\x04\x03tag"
        module.write_bytes(header + extra)
        for data in (header + extra + names, header + names + extra):
            named.write_bytes(data)
            self.assertEqual(hotspots.wasm_names(module, names_from=named), {2: "foo"})
        named.write_bytes(header + names + extra.replace(b"tag", b"TAG"))
        with self.assertRaisesRegex(ValueError, "differs"):
            hotspots.wasm_names(module, names_from=named)
        for bad in (header + names[:-1], header + names + names, header + names.replace(b"\x03foo", b"\x04foo"),
                    header + b"\x00\x80", header + b"\x00\xff\xff\xff\xff\x10"):
            named.write_bytes(bad)
            with self.assertRaises(ValueError):
                hotspots.wasm_names(named)

    @unittest.skipUnless(hasattr(os, "memfd_create"), "needs a Linux memory file")
    def test_shared_file_charges_only_allocated_blocks(self):
        size = 1 << 30
        with os.fdopen(os.memfd_create("l"), "wb") as file:
            self.assertIsNone(lanes.backing(os.getpid()))
            os.ftruncate(file.fileno(), size)
            os.pwrite(file.fileno(), b"x", size - 1)
            with os.fdopen(os.dup(file.fileno()), "wb"):
                key, span, used = lanes.backing(os.getpid())
                info = os.fstat(file.fileno())
                self.assertEqual(key, (info.st_dev, info.st_ino))
                self.assertEqual((span, used), (size, info.st_blocks * 512))
                self.assertTrue(0 < used < span)
            with os.fdopen(os.memfd_create("l"), "wb") as second:
                os.ftruncate(second.fileno(), size)
                with self.assertRaisesRegex(ValueError, "ambiguous"):
                    lanes.backing(os.getpid())
        self.assertIsNone(lanes.backing(os.getpid()))

    def test_shared_memory_is_charged_proportionally(self):
        path = self.root / "resident.tsv"
        path.write_text("0 10 70 70 60 10 0 500\n"
                        "1000 10 110 60 10 0 50 100\n1000 11 120 70 20 0 50 240\n"
                        "2000 10 300 290 0 0 290 200\n2000 11 -1 -1 -1 -1 -1 220\n")
        report = resident.summarize(path)
        self.assertEqual((report["complete"], report["incomplete"]), (2, 1))
        peak = report["highest_sampled_pss"]
        self.assertEqual((peak["sum_rss_kib"], peak["pss_kib"], peak["shared_memory_kib"]), (230, 130, 100))
        self.assertEqual(peak["sweep_ns"], 240)
        self.assertIsNone(report["highest_interior_pss"])
        path.write_text("0 10 70 70 60 10 0 500\n"
                        "1000 10 100 100 90 10 0 240\n"
                        "2000 10 130 130 120 10 0 270\n"
                        "3000 11 180 180 170 10 0 280\n"
                        "4000 11 150 150 140 10 0 290\n"
                        "5000 11 -1 -1 -1 -1 -1 100\n")
        report = resident.summarize(path)
        self.assertEqual(report["interior"], 1)
        self.assertEqual(report["highest_sampled_pss"]["pss_kib"], 180)
        self.assertEqual(report["highest_interior_pss"]["pss_kib"], 100)
        path.write_text("0 10 -1 -1 -1 -1 -1 0\n")
        with self.assertRaisesRegex(ValueError, "no complete"):
            resident.summarize(path)

    def test_v8_recursion_and_launcher(self):
        def frame(i, name, url, children):
            return {"id": i, "callFrame": {"url": url, "functionName": name}, "children": children}
        launcher = frame(1, "main", "file:///v8.mjs", [])
        worker = [frame(1, "run", "file:///v8.mjs", [2]), frame(2, "wasm-function[3]", "wasm://m", [3]),
                  frame(3, "$func3", "wasm://m", [4]), frame(4, "leaf", "wasm://m", [])]
        for name, nodes, samples in [("launch", [launcher], [1]), ("worker", worker, [3, 4, 4])]:
            (self.root / (name + ".cpuprofile")).write_text(json.dumps({"nodes": nodes, "samples": samples}))
        (self.root / "trace.json").write_text("{}")
        weights, inclusive, _ = hotspots.v8(self.root, {3: "rec"})
        self.assertEqual(weights, {"leaf": 2, "rec": 1})
        self.assertEqual(inclusive, {"leaf": 2, "rec": 3, "host: run": 3})

    def test_v8_tiers_count_each_compilation_but_each_body_once(self):
        baseline = ("Compiled function 0xab#3 using Liftoff, took 4 μs and 52 bytes; "
                    "bodysize 72 codesize 324\n").encode()
        optimized = ("Compiled function 0xab#3 using TurboFan, took 200 μs and 42 / 88 max/total bytes; "
                     "bodysize 72 codesize 140 name wasm-function#3\n").encode()
        diagnostic = b"main.ts(1,7): error TS2322: Compiled function 0xab#3 using Liftoff\n"
        log = baseline + diagnostic + optimized * 2
        out, code, stats = hotspots.compilations(log, {3: "check"})
        self.assertEqual(out, diagnostic)
        self.assertEqual(code, {"Liftoff: check": 324, "TurboFan: check": 280})
        self.assertEqual(stats["distinct_functions"], 1)
        self.assertEqual(stats["body_bytes"], 72)
        self.assertEqual(stats["tiers"]["TurboFan"], {"functions": 1, "events": 2, "code_bytes": 280})
        self.assertEqual(stats["log_sha256"], compare.digest(log))
        self.assertEqual(hotspots.compilations(baseline, {})[1], {"Liftoff: function[3]": 324})
        with self.assertRaisesRegex(ValueError, "no V8"):
            hotspots.compilations(diagnostic, {})
        for bad in (baseline.replace(b"0xab", b"0xbc"), baseline.replace(b"72", b"73")):
            with self.assertRaisesRegex(ValueError, "inconsistent"):
                hotspots.compilations(bad + optimized, {})

    def test_v8_wrappers_are_separate_from_wasm_bodies(self):
        body = "Compiled function 0xab#3 using Liftoff, took 4 μs and 52 bytes; bodysize 72 codesize 324\n".encode()
        wrapper = "Compiled WasmToJS wrapper wasm-to-js-5-llll-l, took 225 μs; codesize 520\n".encode()
        diagnostic = b"main.ts(1,7): error TS2322: " + wrapper
        out, code, stats = hotspots.compilations(body + wrapper * 2 + diagnostic + wrapper.rstrip(), {})
        self.assertEqual(out, diagnostic + wrapper.rstrip())
        self.assertEqual(code, {"Liftoff: function[3]": 324})
        self.assertEqual(stats["body_bytes"], 72)
        self.assertEqual(stats["wasm_to_js"], {"events": 2, "code_bytes": 1040})

    def test_allocation_weights_and_cross_check(self):
        names = {3: "new_words", 4: "make_table", 5: "load"}
        frames = [f"wasm://m:wasm-function[{i}]:0x100" for i in names]
        data = dict(offset=1, step=8192, requests=25, words=32767, marks=4, frames=frames,
                    sites=[dict(stack=[0, 1, 1, 2], events=1, marks=3, largeWords=24576),
                           dict(stack=[2], events=1, marks=1, largeWords=0)])
        path = self.root / "trace.json"
        path.write_text(json.dumps({"allocations": data}))
        weights, inclusive, details = hotspots.allocations(self.root, names)
        self.assertEqual(weights, {"make_table": 3, "load": 1})
        self.assertEqual(inclusive, {"make_table": 3, "new_words": 3, "load": 4})
        self.assertEqual(details["allocations"]["sampled_requests"], 2)
        self.assertEqual(details["allocations"]["large_words"], 24576)
        self.assertEqual(details["trace_sha256"], compare.digest(path.read_bytes()))
        self.assertEqual(details["allocations"]["top_paths"], [
            {"stack": ["make_table", "make_table"], "marks": 3, "large_words": 24576},
            {"stack": ["load"], "marks": 1, "large_words": 0}])
        names[4] = "words_slice_new"
        _, _, grouped = hotspots.allocations(self.root, names)
        self.assertEqual(grouped["allocations"]["top_paths"],
                         [{"stack": ["load"], "marks": 4, "large_words": 24576}])
        data["words"] -= 1
        path.write_text(json.dumps({"allocations": data}))
        with self.assertRaisesRegex(ValueError, "count mismatch"):
            hotspots.allocations(self.root, names)

    def test_profile_verifies_candidate_inputs_and_rechecks_afterwards(self):
        config = Path("packages/contracts/tsconfig.json")
        src = self.project / "a.ts"
        src.write_text("export {}")
        ref = [sys.executable]
        def verify():
            return compare.profile_inputs(self.root, config, False, ref, ["candidate"], ["--singleThreaded"], 1)

        with patch.object(compare, "files", return_value=(["packages/contracts/a.ts"], b"", "order")) as listing, \
                patch.object(compare, "invoke", return_value=({}, (0, b"", b""))):
            with verify() as (expected, info):
                self.assertEqual(expected, (0, b"", b""))
                self.assertEqual(info["candidate_order_sha256"], "order")
                self.assertEqual(info["reference_exit"], 0)
                self.assertEqual(info["stdout_sha256"], compare.digest(b""))
            self.assertEqual(listing.call_args_list[1].args[0], ["candidate"])
            self.assertEqual(listing.call_args_list[1].kwargs["flags"], ["--singleThreaded"])
            with self.assertRaisesRegex(ValueError, "inputs changed"), verify():
                src.write_text("export const x = 1")
            listing.side_effect = [listing.return_value, (["different.ts"], b"", "order")]
            with self.assertRaisesRegex(ValueError, "lists different files"), verify():
                self.fail("profiling started before checking the candidate")

    def test_work_comparison_uses_names_and_matching_inputs(self):
        meta = dict(project="p", command=["old", "--singleThreaded"], repeated=True,
                    inputs_sha256="same", file_order_sha256="same", candidate_order_sha256="same",
                    reference_sha256="same", stdout_sha256="same", reference_exit=2)
        before = dict(meta, **blocks.summarize("body 0 1 1 4 0\nbody 1 1 1 6 0", {0: "a", 1: "a"}))
        after = dict(meta, **blocks.summarize("body 0 1 1 3 0\nbody 5 1 1 8 0", {0: "b", 5: "a"}))
        after["command"] = ["new", "--singleThreaded"]
        self.assertEqual(workdiff.changes(before, after, "instructions"),
                         (10, 11, [(3, "b", 0, 3), (-2, "a", 10, 8)]))
        gap = dict(before, coverage={"gaps": [{"index": 1, "deficit": 1}], "entry_deficit": 1})
        with self.assertRaisesRegex(ValueError, "more direct calls"):
            workdiff.changes(after, gap, "instructions")
        self.assertEqual(workdiff.changes(gap, after, "instructions", allow_incomplete=True),
                         workdiff.changes(before, after, "instructions"))
        for key in [*meta, "instructions"]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                workdiff.changes(before, {**after, key: False if key != "command" else ["new"]}, "instructions")
        with self.assertRaisesRegex(ValueError, "opcode counts"):
            workdiff.changes(before, after, "opcodes")
        before["opcodes"] = {"0x20": 8, "0xfc0a": 2}
        after["opcodes"] = {"0x20": 11}
        self.assertEqual(workdiff.changes(before, after, "opcodes"),
                         (10, 11, [(3, "0x20", 8, 11), (-2, "0xfc0a", 2, 0)]))

    def test_instruction_mix_agrees_with_bodies(self):
        body = "body 1 1 1 12 4\ncalls 0 2\ncaller 0 1 2\n"
        mix = "opcode 16 1\nopcode 18 1\nopcode 40 3\nopcode 62 1\nopcode 64 1\nopcode 64522 5\n"
        counts = blocks.summarize(body + mix, {})["opcodes"]
        self.assertEqual(counts, {"0x10": 1, "0x12": 1, "0x28": 3, "0x3e": 1, "0x40": 1, "0xfc0a": 5})
        for old, new, error in [("16 1", "18 1", "invalid"), ("64 1", "65536 1", "invalid"),
                                ("64 1", "64 0", "invalid"), ("64 1", "64 2", "instruction total"),
                                ("62 1", "63 1", "memory"), ("18 1", "17 1", "direct_calls")]:
            with self.subTest(change=new), self.assertRaisesRegex(ValueError, error):
                blocks.summarize(body + mix.replace(old, new), {})

    def test_direct_calls_check_defined_entries_only(self):
        table = ("functions 1 4\nbody 1 1 2 24 0\nbody 2 5 5 10 0\nbody 3 2 3 16 1\n"
                 "calls 0 7\ncaller 0 1 7\ncalls 2 3\ncaller 2 1 3\n"
                 "calls 3 3\ncaller 3 1 3\ncalls 4 4\ncaller 4 1 4\n")
        names = {3: "short", 4: "missing"}
        coverage = blocks.summarize(table, names)["coverage"]
        self.assertEqual(coverage, dict(imports=1, defined=4, entry_deficit=5,
                                        gaps=[dict(index=4, name="missing", deficit=4),
                                              dict(index=3, name="short", deficit=1)]))
        complete = table.replace("body 3 2", "body 3 3") + "body 4 4 4 8 0\n"
        self.assertEqual(blocks.summarize(complete, names)["coverage"]["gaps"], [])
        for invalid in ("functions 1 4", "body 0 1 1 1 0", "body 1 1 1 1 0", "body 5 1 1 1 0",
                        "calls 2 1", "calls 1 2", "caller 4 2 -1", "calls 1 1\ncaller 1 4 1"):
            with self.subTest(extra=invalid), self.assertRaises(ValueError):
                blocks.summarize(table + invalid, names)

    def test_work_counts(self):
        data = "body 0 7 7 49 14\nbody 1 1 10 47 0\ncalls 0 7\ncalls 2 3\n"
        data += "caller 0 1 3\ncaller 0 1 4\ncaller 2 1 1\ncaller 2 0 2\n"
        report = blocks.summarize(data, {0: "touch", 1: "main", 2: "host"})
        self.assertEqual(report["instructions"], 96)
        first, second, last = report["bodies"]
        self.assertEqual((first["name"], first["direct_calls"], first["memory"]), ("touch", 7, 14))
        self.assertEqual((second["name"], second["visits"]), ("main", 10))
        self.assertEqual(first["callers"], [dict(index=1, name="main", calls=7)])
        self.assertEqual([x["calls"] for x in last["callers"]], [2, 1])
        self.assertNotIn("entries", last)
        with self.assertRaisesRegex(ValueError, "caller counts"):
            blocks.summarize(data + "caller 0 1 1\n", {})
        with self.assertRaises(ValueError):
            blocks.summarize("", {})


if __name__ == "__main__":
    unittest.main()
