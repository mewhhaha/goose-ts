"""Drive conformance work in parallel. Run every comparison in seconds and hand out failing groups.

  prepare  write each input and the TypeScript result once, for every checkout to share
  build    translate TypeScript and compile it through goosew and wtime-aot
  run      check the prepared inputs with the AOT executable or --v8 MODULE, list changes and write a report
  claim    reserve the most common failure nobody else holds
  release  give a reserved failure back

Set CONFORM_STORE to one directory when several git worktrees work at once.
"""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from fnmatch import fnmatch
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory, TemporaryFile, mkdtemp
from threading import local
from time import perf_counter, time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from compare_conformance import case_configs, write_inputs
from oracle_cache import Oracle
from rank_conformance import rank

STORE = Path(os.environ.get("CONFORM_STORE", ROOT / "build/conform")).resolve()
ARGUMENTS = ["--pretty", "false", "-p", "tsconfig.json"]
SUITES = {"single": False, "multi": True}
WORKER = local()


# TypeScript prints where it is installed. The compiler here carries the library inside, so that path differs.
LIBRARY = re.compile(r"(?:[^\s'\"(]*/node_modules/@typescript/[^/\s]+/lib|bundled:///libs)/(lib\.[\w.]*d\.ts)")
HEADLINE = re.compile(r"^(?=\S)", re.MULTILINE)


def without_library_path(result):
    """Name library files alike and, as reports are sorted by path, compare such output in any order."""
    text, count = LIBRARY.subn(r"<library>/\1", result["stdout"])
    if count:
        text = "".join(sorted(HEADLINE.split(text)))
    return {**result, "stdout": text}


def load(path):
    with path.open(encoding="utf-8") as file:
        return [json.loads(line) for line in file]


def save(path, rows):
    partial = path.with_suffix(f".{os.getpid()}.partial")
    with partial.open("w", encoding="utf-8") as file:
        file.writelines(json.dumps(row) + "\n" for row in rows)
    partial.replace(path)


def prepare(args):
    corpus = args.corpus.resolve(strict=True)
    cases = STORE / "cases"
    cases.mkdir(parents=True, exist_ok=True)
    index = STORE / "index.jsonl"
    # Expected results belong to one TypeScript version and one state of the corpus.
    source = sha256(subprocess.run([args.typescript, "--version"], capture_output=True, check=True).stdout)
    for family in ("compiler", "conformance"):
        for path in sorted((corpus / family).rglob("*")):
            if path.is_file():
                source.update(f"{path.relative_to(corpus)}\0".encode() + sha256(path.read_bytes()).digest())
    stamp = STORE / "source.txt"
    current = stamp.is_file() and stamp.read_text() == source.hexdigest()
    known = {row["id"]: row for row in load(index)} if current and index.is_file() else {}
    wanted = []
    for suite, multi_file in SUITES.items():
        for family in ("compiler", "conformance"):
            for path in sorted((corpus / family).rglob("*")):
                if path.suffix in (".ts", ".tsx") and not path.name.endswith(".d.ts"):
                    for options in case_configs(path, multi_file)[0]:
                        name = str(path.relative_to(corpus))
                        digest = sha256(json.dumps([suite, name, options], sort_keys=True).encode()).hexdigest()[:16]
                        wanted.append((digest, suite, name, options, path))
    reference = args.typescript.absolute()

    def observe(item):
        digest, suite, name, options, path = item
        if digest in known and (cases / digest).is_dir():
            return known[digest]
        if not hasattr(WORKER, "oracle"):
            WORKER.oracle = Oracle(reference, ROOT / "build/typescript-reference.sqlite3")
        directory = Path(mkdtemp())
        roots = write_inputs(path, directory, options, SUITES[suite])
        config = {"compilerOptions": {"types": [], **options, "noEmit": True}, "files": roots}
        (directory / "tsconfig.json").write_text(json.dumps(config))
        code, stdout, stderr = WORKER.oracle.observe(ARGUMENTS, directory)
        prefix = str(directory).encode() + b"/"
        shutil.rmtree(cases / digest, ignore_errors=True)
        shutil.move(directory, cases / digest)
        return {"id": digest, "suite": suite, "case": name, "options": options, "exit": code,
                "stdout": stdout.replace(prefix, b"<project>/").decode(errors="replace"),
                "stderr": stderr.replace(prefix, b"<project>/").decode(errors="replace")}

    with ThreadPoolExecutor(args.jobs) as pool:
        save(index, pool.map(observe, wanted))
    stamp.write_text(source.hexdigest())
    print(len(wanted), "configurations in", STORE)
    return 0


def build(args):
    start = perf_counter()
    output = ROOT / "build/port"
    subprocess.run([ROOT / "tools/port/build.sh", args.source, output], check=True)
    print(f"{output / 'tsc'} in {perf_counter() - start:.1f} s")
    return 0


def check_many(command, directories):
    """Reuse the V8 compiler, never the state of a previous type check."""
    node, launcher, module, *flags = command
    with TemporaryDirectory() as work, TemporaryFile() as out, TemporaryFile() as err:
        index = Path(work) / "index.json"
        result = subprocess.run([node, launcher.with_name("check-v8.mjs"), module, index, *flags, *ARGUMENTS],
                                input=json.dumps(directories).encode(), stdout=out, stderr=err,
                                timeout=30 * len(directories) + 60)
        if result.returncode:
            err.seek(max(0, err.tell() - 2048))
            raise ValueError(f"V8 verification process exited {result.returncode}: {err.read()!r}")
        out.seek(0)
        err.seek(0)
        for directory, (cwd, code, stdout, stderr) in zip(directories, json.loads(index.read_bytes()), strict=True):
            if directory != cwd or out.tell() > stdout or err.tell() > stderr:
                raise ValueError(f"invalid V8 result for {directory}")
            yield code, out.read(stdout - out.tell()), err.read(stderr - err.tell())
            if out.tell() != stdout or err.tell() != stderr:
                raise ValueError(f"short V8 result for {directory}")
        if out.read(1) or err.read(1):
            raise ValueError("unexpected output after the last V8 check")


def run(args):
    if args.v8_batch is not None and (not args.v8 or args.v8_batch < 1):
        raise SystemExit("--v8-batch needs --v8 and a positive number of cases")
    if args.v8:
        node = shutil.which(args.node)
        if not node:
            raise SystemExit(f"cannot find Node executable: {args.node}")
        command = [Path(node).absolute(), ROOT / "tools/port/v8.mjs", args.v8.resolve(strict=True)]
    else:
        command = [args.aot.resolve(strict=True), "--allow-files", "/", "--allow-fork", "--"]
    if args.single:
        command.append("--singleThreaded")
    baseline = {row["id"]: row["exact_match"] for row in load(args.baseline)} if args.baseline else {}
    rows = load(STORE / "index.jsonl")
    if args.suite != "all":
        rows = [row for row in rows if row["suite"] == args.suite]
    if args.case:
        rows = [row for row in rows if any(fnmatch(row["case"], pattern) for pattern in args.case)]
    if args.failing:
        rows = [row for row in rows if not baseline[row["id"]]]
    if not rows:
        raise SystemExit("no prepared input matches")

    def check(row):
        directory = STORE / "cases" / row["id"]
        try:
            result = subprocess.run([*command, *ARGUMENTS], cwd=directory,
                                    capture_output=True, timeout=30)
            code, stdout, stderr = result.returncode, result.stdout, result.stderr
        except subprocess.TimeoutExpired:
            code, stdout, stderr = None, b"", b"candidate timed out"
        return compare(row, code, stdout, stderr)

    def batch(group):
        directories = [str(STORE / "cases" / row["id"]) for row in group]
        replies = check_many(command, directories)
        return [compare(row, *reply) for row, reply in zip(group, replies, strict=True)]

    def compare(row, code, stdout, stderr):
        prefix = str(STORE / "cases" / row["id"]).encode() + b"/"
        candidate = {"exit": code, "stdout": stdout.replace(prefix, b"<project>/").decode(errors="replace"),
                     "stderr": stderr.replace(prefix, b"<project>/").decode(errors="replace")}
        reference = {key: row[key] for key in candidate}
        same = without_library_path(candidate) == without_library_path(reference)
        crashed = bool(candidate["stderr"]) or code not in (0, 1, 2)
        report = {"id": row["id"], "suite": row["suite"], "case": row["case"], "options": row["options"],
                  "status": "match" if same else "candidate failure" if crashed else "mismatch", "exact_match": same,
                  "clean": not row["stdout"]}
        return report if same else {**report, "reference": reference, "candidate": candidate}

    start = perf_counter()
    with ThreadPoolExecutor(args.jobs) as pool:
        if args.v8_batch:
            size = args.v8_batch
            groups = (rows[i:i+size] for i in range(0, len(rows), size))
            results = [r for group in pool.map(batch, groups) for r in group]
        else:
            results = list(pool.map(check, rows))
    if args.report:
        save(args.report, results)
    for suite in SUITES:
        part = [row for row in results if row["suite"] == suite]
        erring = [row for row in part if not row["clean"]]
        if part:
            exact = sum(row["exact_match"] for row in part)
            print(f"{suite:7} {exact}/{len(part)} exact ({exact / len(part):.1%}), with expected errors "
                  f"{sum(row['exact_match'] for row in erring)}/{len(erring)}, "
                  f"{sum(row['status'] == 'candidate failure' for row in part)} crashes or timeouts")
    print(f"{perf_counter() - start:.1f} s")
    changes = Counter()
    for row in results:
        if row["id"] in baseline and row["exact_match"] != baseline[row["id"]]:
            changes[row["exact_match"]] += 1
            if not row["exact_match"]:
                print("regressed", row["id"], row["case"], json.dumps(row["options"], sort_keys=True))
    if baseline:
        print(changes[True], "fixed,", changes[False], "regressed")
        return int(changes[False] > 0)
    return int(any(not row["exact_match"] for row in results))


def claim_path(cluster):
    key = json.dumps([cluster["side"], cluster["code"], cluster["cause"]])
    return STORE / "claims" / sha256(key.encode()).hexdigest()[:16]


def claim(args):
    (STORE / "claims").mkdir(parents=True, exist_ok=True)
    clusters = rank(load(args.report))["clusters"]
    for cluster in clusters:
        path = claim_path(cluster)
        if path.is_file() and time() - path.stat().st_mtime > args.expire * 60:
            path.unlink(missing_ok=True)
        try:
            with path.open("x") as file:
                file.write(args.worker + "\n")
        except FileExistsError:
            continue
        print(path.name, cluster["side"], cluster["code"], cluster["cause"])
        print(cluster["configurations"], "configurations,", cluster["only"], "with no other difference")
        for case in sorted(cluster["cases"], key=lambda item: (not item["only"], item["count"]))[:args.limit]:
            print(" ", "only" if case["only"] else "also", case["case"], json.dumps(case["options"], sort_keys=True))
        return 0
    print("every remaining failure is reserved" if clusters else "nothing fails")
    return 1


def release(args):
    (STORE / "claims" / args.claim).unlink(missing_ok=True)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    cores = os.cpu_count() or 1
    sub = commands.add_parser("prepare")
    sub.add_argument("--corpus", type=Path, required=True, help="TypeScript tests/cases directory")
    sub.add_argument("--typescript", type=Path, default=ROOT / "build/compat/node_modules/.bin/tsc")
    sub.add_argument("--jobs", type=int, default=cores)
    sub.set_defaults(action=prepare)
    sub = commands.add_parser("build")
    sub.add_argument("source", type=Path, help="the tsc directory of a TypeScript 7.1.2 checkout")
    sub.set_defaults(action=build)
    sub = commands.add_parser("run")
    tool = sub.add_mutually_exclusive_group()
    tool.add_argument("--aot", type=Path, default=ROOT / "build/port/tsc")
    tool.add_argument("--v8", type=Path, metavar="MODULE", help="run this Wasm module through tools/port/v8.mjs")
    sub.add_argument("--node", default="node", help="Node executable for --v8")
    sub.add_argument("--v8-batch", type=int, metavar="N",
                     help="verify N cases per Node process, with a new Wasm instance for each (requires --v8)")
    sub.add_argument("--single", action="store_true", help="pass --singleThreaded to the candidate")
    sub.add_argument("--suite", choices=("all", *SUITES), default="all")
    sub.add_argument("--case", action="append", metavar="PATTERN")
    sub.add_argument("--baseline", type=Path, help="earlier report; exit 1 if any of its matches now differs")
    sub.add_argument("--failing", action="store_true", help="check only what the baseline failed")
    sub.add_argument("--report", type=Path)
    sub.add_argument("--jobs", type=int, default=cores)
    sub.set_defaults(action=run)
    sub = commands.add_parser("claim")
    sub.add_argument("report", type=Path)
    sub.add_argument("--worker", required=True)
    sub.add_argument("--limit", type=int, default=20, help="number of inputs to list")
    sub.add_argument("--expire", type=float, default=120, help="minutes before a claim lapses")
    sub.set_defaults(action=claim)
    sub = commands.add_parser("release")
    sub.add_argument("claim")
    sub.set_defaults(action=release)
    args = parser.parse_args()
    if getattr(args, "failing", False) and not args.baseline:
        parser.error("--failing needs --baseline")
    return args.action(args)


if __name__ == "__main__":
    raise SystemExit(main())
