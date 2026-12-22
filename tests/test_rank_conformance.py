import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from rank_conformance import differences, rank


MESSAGE = "input.ts(4,2): error TS2322: Type 'A' is not assignable to type 'B'.\n"


def mismatch(case="compiler/readKey1.ts", reference=MESSAGE, candidate=""):
    return {"case": case, "options": {"strict": True, "lib": ["es2018"]},
            "status": "mismatch", "exact_match": False,
            "reference": {"exit": 2, "stdout": reference, "stderr": ""},
            "candidate": {"exit": 2, "stdout": candidate, "stderr": ""}}


class RankTest(unittest.TestCase):
    def test_duplicates_and_normalized_names(self):
        a = mismatch(reference=MESSAGE * 3, candidate=MESSAGE)
        b = mismatch("compiler/writeKey.ts", MESSAGE.replace("'A'", "'Other'"))
        result = rank([a, b])
        self.assertEqual(len(result["clusters"]), 1)
        cluster = result["clusters"][0]
        self.assertEqual((cluster["configurations"], cluster["only"], cluster["occurrences"]), (2, 2, 3))
        self.assertEqual([r["count"] for r in cluster["cases"]], [2, 1])

    def test_locations_and_nested_details_are_matched_before_normalizing(self):
        for changed in [MESSAGE.replace("4,2", "4,3"), MESSAGE + "  Some detail.\n"]:
            result = rank([mismatch(candidate=changed)])
            self.assertEqual({(c["side"], c["only"]) for c in result["clusters"]},
                             {("extra", 0), ("missing", 0)})

    def test_other_mismatches_remain_visible(self):
        second = "error TS1234: Another error.\n"
        order = mismatch(reference=MESSAGE + second, candidate=second + MESSAGE)
        self.assertEqual(differences(order), {("other", "", "order or other output"): 1})
        status = mismatch(candidate=MESSAGE)
        status["candidate"]["exit"] = 1
        self.assertEqual(differences(status), {("other", "", "exit"): 1})
        status["candidate"]["stderr"] = "timeout"
        self.assertEqual(differences(status), {("other", "", "stderr"): 1})

    def test_family_and_flags_exclude_configuration_diagnostics(self):
        bad = mismatch()
        similar = {"case": "compiler/readKey2.ts", "exact_match": True, "status": "match",
                   "options": {"lib": ["es2018"], "strict": True}}
        rows = [bad, similar, dict(similar, case="compiler/readOther.ts"),
                dict(similar, case="compiler/unrelated.ts"),
                dict(similar, case="compiler/readKey3.ts", options={"strict": False}),
                dict(similar, case="compiler/readKey4.ts", status="reference configuration diagnostic")]
        result = rank(rows, 5)
        self.assertEqual(result["different"], 1)
        self.assertEqual(result["clusters"][0]["cases"][0]["guards"],
                         ["compiler/readKey2.ts", "compiler/readOther.ts"])
        self.assertEqual(result, rank(reversed(rows), 5))

    def test_cli_json_retains_all_clusters_and_orders_isolated_rows_first(self):
        extra = "error TS2345: Bad argument.\n"
        rows = [mismatch(candidate=extra), mismatch("compiler/other.ts", MESSAGE.replace("'A'", "'number'"))]
        with TemporaryDirectory() as directory:
            report = Path(directory) / "report.jsonl"
            report.write_text("".join(json.dumps(r) + "\n" for r in rows))
            result = json.loads(subprocess.check_output(
                [sys.executable, "-B", Path(__file__).with_name("rank_conformance.py"), report, "--limit", "1", "--json"]
            ))
        self.assertEqual([c["only"] for c in result["clusters"]], [1, 0, 0])
        self.assertIn("number", result["clusters"][0]["cause"])


if __name__ == "__main__":
    unittest.main()
