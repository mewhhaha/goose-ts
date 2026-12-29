"""Summarize Linux sample --resident logs from separate, untimed runs."""

import argparse
import json
from pathlib import Path
import statistics


def summarize(path):
    sweeps = {}
    pids = set()
    previous = -1
    for line in path.read_text().splitlines():
        start, pid, rss, pss, anon, file, shared, duration = map(int, line.split())
        rows = sweeps.setdefault(start, {})
        if start < previous or pid in rows or duration < 0:
            raise ValueError(f"{path}: invalid sweep at {start}")
        rows[pid] = (rss, pss, anon, file, shared, duration)
        pids.add(pid)
        previous = start
    complete = []
    for start, rows in sweeps.items():
        # A process can exit while the kernel is reporting its mappings.
        if any(min(rss, pss) <= 0 or min(anon, file, shared) < 0 for rss, pss, anon, file, shared, _ in rows.values()):
            continue
        columns = list(zip(*rows.values()))
        rss, pss, anon, file, shared = map(sum, columns[:5])
        complete.append(dict(offset_ns=start, sweep_ns=max(columns[5]), processes=len(rows),
                             sum_rss_kib=rss, pss_kib=pss, anonymous_kib=anon, file_kib=file, shared_memory_kib=shared))
    if not complete:
        raise ValueError(f"{path}: no complete sweeps with a PSS breakdown")
    return dict(processes=len(pids), complete=len(complete), incomplete=len(sweeps)-len(complete),
                median_sweep_ns=statistics.median(s["sweep_ns"] for s in complete),
                highest_sampled_pss=max(complete, key=lambda s: s["pss_kib"]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="+", type=Path)
    args = parser.parse_args()
    print(json.dumps({str(log): summarize(log) for log in args.logs}, indent=2))
