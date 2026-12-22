import unittest

from compare_oracle import fixture_shards


class FixtureShardsTest(unittest.TestCase):
    def test_balanced_and_complete(self):
        projects = {f"p{i}": i for i in range(7)}
        sources = {"nested_entry": "app/input.ts", "other": "input.ts"}
        groups = fixture_shards(projects, sources, 3)
        self.assertEqual([(len(p), len(s)) for p, s in groups], [(3, 1), (2, 1), (2, 0)])
        self.assertEqual(groups, fixture_shards(projects, sources, 3))
        for kind, original in enumerate((projects, sources)):
            entries = [item for group in groups for item in group[kind].items()]
            self.assertCountEqual(entries, original.items())

    def test_small_selections(self):
        self.assertEqual(fixture_shards({}, {}, 3), [])
        self.assertEqual(fixture_shards({}, {"nested_entry": 1}, 4), [({}, {"nested_entry": 1})])
        self.assertEqual(fixture_shards({"x": 1}, {"x": 2}, 2), [({"x": 1}, {"x": 2})])


if __name__ == "__main__":
    unittest.main()
