"""Sample space allocated in wtime's shared file for fork lanes, on Linux."""

import argparse
import json
from pathlib import Path
import subprocess
import time


def backing(pid):
    # wt_lanes_open keeps its memfd in the parent. Workers share that file,
    # including pages still allocated after a parser has unmapped them.
    found = None
    try:
        for fd in (Path("/proc") / str(pid) / "fd").iterdir():
            try:
                if str(fd.readlink()) != "/memfd:l (deleted)":
                    continue
                info = fd.stat()
                if not info.st_size or str(fd.readlink()) != "/memfd:l (deleted)":
                    continue  # between memfd_create and ftruncate, or already closed
                key = info.st_dev, info.st_ino
                if found is not None and found[0] != key:
                    raise ValueError("ambiguous lane files")
                found = key, info.st_size, info.st_blocks * 512
            except FileNotFoundError:
                continue  # transient descriptors, including while loading the program
    except (FileNotFoundError, ProcessLookupError):
        pass
    return found


def sample(command, interval_ms):
    start = time.monotonic_ns()
    rows = []
    opened = None
    with subprocess.Popen(command) as child:
        while child.poll() is None:
            current = backing(child.pid)
            if current is not None:
                key, span, allocated = current
                if opened is not None and opened != (key, span):
                    raise ValueError("the parent changed its lane file")
                opened = key, span
                rows.append([time.monotonic_ns() - start, allocated])
            time.sleep(interval_ms / 1000)
    return dict(command=command, interval_ms=interval_ms, exit=child.returncode,
                file_bytes=opened[1] if opened else None,
                peak_allocated_bytes=max((n for _, n in rows), default=None), samples=rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--interval-ms", type=int, default=10)
    parser.add_argument("log", type=Path)
    parser.add_argument("program", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.interval_ms < 1 or not args.program:
        parser.error("provide a positive interval and the command to run")
    with args.log.open("x") as out:
        report = sample(args.program, args.interval_ms)
        json.dump(report, out, separators=(",", ":"))
        print(file=out)
    status = report["exit"]
    raise SystemExit(128 - status if status < 0 else status)


if __name__ == "__main__":
    main()
