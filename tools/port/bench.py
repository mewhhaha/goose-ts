"""Times compilers on a project: a full check, a repeat without a change, and checks after edits.

python3 -B tools/port/bench.py PROJECT --compiler tsc=.../tsc --compiler tsc-rs=".../tsc-rs --fast" --goose build/port

There are three kinds of edits. The first adds a constant inside a random function and stays for the next one. The second
adds one with an error, and the third a member to a random exported interface. These two are taken back, which is not timed.
The compilers take turns.
They keep what they know of the last run in a .tsbuildinfo file, and ts-goose in its cache. Before each edit, ts-goose may
finish what it does after a run. The project's files are
restored at the end. Use an idle machine.
"""

import argparse
import json
import os
import random
import re
import shlex
import statistics
import subprocess
import time
from pathlib import Path
from tempfile import TemporaryDirectory

PLACE = re.compile(r"\n( +)(?:return |const )[^\n]*;\r?\n")
INTERFACE = re.compile(r"\nexport interface \w+[^{\n]*\{\r?\n")


def add_constant(place, number):
    return place.start() + 1, place[1] + f"const added{number} = 1;\n"


def add_error(place, number):
    return place.start() + 1, place[1] + f"const added{number}: string = 1;\n"


def add_member(place, number):
    return place.end(), f"  added{number}?: number;\n"


STRING = r'("(?:\\.|[^"\\])*")'


def without_plugins(config):
    """Writes copies of a configuration and of those that it extends, without plugins, beside them. Returns the copies, that
    of config first. An empty list of plugins is not enough: tsc-rs and ts-rattle then still run the rules of Effect."""
    text = re.sub(STRING + r"|//[^\n]*|/\*.*?\*/", r"\1", config.read_text(), flags=re.DOTALL)
    settings = json.loads(re.sub(STRING + r"|,(?=\s*[}\]])", r"\1", text))
    settings.get("compilerOptions", {}).pop("plugins", None)
    copies = [config.with_name(f"{config.stem}.bench.tmp.json")]
    extended = settings.get("extends", [])
    names = []
    for name in [extended] if isinstance(extended, str) else extended:
        path = config.parent / name
        path = path if path.is_file() else path.with_name(path.name + ".json")
        if name.startswith(".") and path.is_file():
            more = without_plugins(path.resolve())
            name = os.path.relpath(more[0], config.parent)
            name = name if name.startswith(".") else "./" + name
            copies += more
        names.append(name)
    if names:
        settings["extends"] = names[0] if isinstance(extended, str) else names
    copies[0].write_text(json.dumps(settings))
    return copies


KINDS = {"edit": (PLACE, add_constant), "error": (PLACE, add_error), "member": (INTERFACE, add_member)}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("project", type=Path)
    parser.add_argument("--compiler", action="append", default=[], help="NAME=COMMAND")
    parser.add_argument("--goose", type=Path, required=True, help="the directory with ts-goose")
    parser.add_argument("--edits", type=int, default=20)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    project = args.project.resolve()
    configs = without_plugins(project / "tsconfig.json")
    config = configs[0]
    shared = ["-p", config.name, "--noEmit", "--pretty", "false", "--composite", "false"]
    names = [item.partition("=")[0] for item in args.compiler]
    undo = {}

    def run(command):
        start = time.perf_counter()
        result = subprocess.run(command, cwd=project, capture_output=True, text=True)
        return time.perf_counter() - start, result

    try:
        with TemporaryDirectory(prefix="bench", ignore_cleanup_errors=True) as scratch:
            goose = str(args.goose.resolve() / "ts-goose")
            full = {"ts-goose": [goose, *shared, "--incremental", "false"]}
            kept = {"ts-goose": [goose, "--check-cache", scratch + "/cache", *shared, "--incremental", "false"]}
            for item in args.compiler:
                name, _, command = item.partition("=")
                full[name] = [*shlex.split(command), *shared, "--incremental", "false"]
                kept[name] = [*shlex.split(command), *shared, "--incremental", "--tsBuildInfoFile", f"{scratch}/{name}.tsbuildinfo"]
            times = {name: {"full": [], "same": [], **{kind: [] for kind in KINDS}} for name in full}
            for _ in range(args.runs):
                for name, command in full.items():
                    seconds, result = run(command)
                    times[name]["full"].append(seconds)
                    errors = result.stdout.count(": error ")
                    if errors:
                        times[name]["errors"] = errors
            def settle():
                # ts-goose writes its images after it ended, within the time that a person needs for the next edit.
                time.sleep(0.5)
                deadline = time.monotonic() + 20
                while not any(path.read_text() in ("ready", "due") for path in Path(scratch, "cache").glob("*.state")) and time.monotonic() < deadline:
                    time.sleep(0.05)

            for command in kept.values():
                run(command)
            time.sleep(1)
            settle()
            for _ in range(args.runs):
                for name, command in kept.items():
                    times[name]["same"].append(run(command)[0])

            chance = random.Random(args.seed)
            files = [path for path in sorted((project / "src").rglob("*.ts*")) if not re.search(r"\.(test|d)\.tsx?$", path.name)]
            for kind, (pattern, add) in KINDS.items():
                for number in range(args.edits):
                    places = []
                    while not places:
                        path = chance.choice(files)
                        text = path.read_bytes().decode()
                        places = list(pattern.finditer(text))
                    at, line = add(chance.choice(places), number)
                    undo.setdefault(path, text)
                    path.write_bytes((text[:at] + line + text[at:]).encode())
                    settle()
                    results = {}
                    for name, command in kept.items():
                        seconds, results[name] = run(command)
                        times[name][kind].append(seconds)
                    if any(result.returncode > 2 for result in results.values()):
                        print("a compiler failed", path)
                    if kind != "edit":
                        path.write_bytes(text.encode())
                        settle()
                        for command in kept.values():
                            run(command)
            print(project.name)
            for name in [*names, "ts-goose"]:
                row = times[name]
                print(f"  {name:12} full {statistics.median(row['full']):.2f}  same {statistics.median(row['same']):.3f}  "
                      + "  ".join(f"{kind} {statistics.median(row[kind]):.3f} (at most {max(row[kind]):.2f})" for kind in KINDS)
                      + f"  errors {row.get('errors', 0)}")
    finally:
        for copy in configs:
            copy.unlink(missing_ok=True)
        for path, text in undo.items():
            path.write_bytes(text.encode())


if __name__ == "__main__":
    main()
