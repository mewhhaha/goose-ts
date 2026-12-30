"""Cross-check analyze.py --balanced --control AA --simultaneous N --json.
Use Python 3 and NumPy. Pass a raw comparison and its JSON analysis, in that order.
"""
import argparse
import gzip
import json
import math
from pathlib import Path
import random
import numpy as np


def read(path):
    data = Path(path).read_bytes()
    if data.startswith(b"\x1f\x8b"):
        data = gzip.decompress(data)
    return json.loads(data)


def close(actual, expected):
    assert np.shape(actual) == np.shape(expected)
    np.testing.assert_allclose(actual, expected, rtol=1e-12, atol=0)


def resample(blocks, seed, span):
    # Simulate the draws with a stream of uniform deviates. Preserve the
    # whole vector of competitors for each project and forward/reverse pair.
    projects, count, _ = blocks.shape
    shape = 10_000, projects, math.ceil(count / span)
    rng = random.Random(seed)
    stream = np.fromiter((rng.random() for _ in range(math.prod(shape))), float)
    heads = np.floor(count * stream.reshape(shape)).astype(int)
    positions = (heads[..., None] + np.arange(span)) % count
    index = positions.reshape(*shape[:2], -1)[..., :count]
    values = blocks[np.arange(projects)[None, :, None], index]
    return np.median(values, axis=2).mean(axis=1)


def audit(raw, result):
    x, ref, control = [result[k] for k in ("candidate", "baseline", "control")]
    span = result["blocks_per_draw"]
    assert len({x, ref, control, "reference"}) == 4
    assert {x, ref, control} <= raw["commands"].keys()
    assert span in [1, 2] and result["method"] == "balanced"
    assert raw["complete"] is True and list(raw["projects"]) == result["projects"]
    assert raw["commands"][control] == raw["commands"][ref]
    labels = [k for k in raw["commands"] if k not in ("reference", x, control)]
    assert set(labels) == set(result["comparisons"])
    projects = len(raw["projects"])
    rounds = raw["rounds"]
    assert rounds == result["rounds"] and not rounds % 2 and rounds >= 12 * span
    values = np.empty((projects, rounds, len(labels) + 2))
    names = [x, *labels, control]
    metric = result["metric"]
    assert metric in ("wall", "cpu", "tree")
    for i, data in enumerate(raw["projects"].values()):
        table = {}
        for row in data["rows"]:
            if row["warmup"]:
                continue
            key = row["round"], row["tool"]
            assert key not in table and key[0] in range(rounds) and key[1] in names
            table[key] = (row["user_us"] + row["system_us"]) * 1000 if metric == "cpu" else row[metric + "_ns"]
        values[i] = [[table[j, name] for name in names] for j in range(rounds)]
    assert np.all(np.isfinite(values)) and values.min() > 0
    # Subtract logs directly. Treat the repeated control as a separate
    # cross-check, outside the simultaneous confidence bands.
    logs = np.log(values)
    ratios = logs[:, :, :1] - logs[:, :, 1:]
    ratios[:, :, -1] = logs[:, :, -1] - logs[:, :, names.index(ref)]
    blocks = ratios.reshape(projects, rounds // 2, 2, -1).mean(axis=2)
    per_project = np.median(blocks, axis=1)
    point = per_project.mean(axis=0)
    draws = resample(blocks, raw["seed"], 1)
    percentiles = np.sort(draws, axis=0)[[249, 9749]]
    joint = draws if span == 1 else resample(blocks, raw["seed"], span)
    error = np.abs(joint[:, :-1] - point[:-1])
    width = np.sort(np.max(error, axis=1))[9499]
    for j, label in enumerate([*labels, control]):
        item = result["identical"] if label == control else result["comparisons"][label]
        close(item["ratio"], np.exp(point[j]))
        close(item["interval95"], np.exp(percentiles[:, j]))
        if label == control:
            continue
        close(item["simultaneous95"], np.exp([point[j] - width, point[j] + width]))
        if projects > 1:
            assert list(item["without"]) == list(raw["projects"])
            for i, key in enumerate(raw["projects"]):
                close(item["without"][key], np.exp(np.delete(per_project[:, j], i).mean()))
    return f"Verified {projects} projects, {rounds} rounds, {len(labels)} comparisons and control, span {span}"


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run Python without -O to keep the integrity checks enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path, help="complete compare.py report")
    parser.add_argument("analysis", type=Path, help="balanced simultaneous analysis in JSON")
    args = parser.parse_args()
    print(audit(read(args.raw), read(args.analysis)))
