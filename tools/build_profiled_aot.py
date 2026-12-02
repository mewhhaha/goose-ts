"""Build a Linux x86-64 wtime AOT compiler sized for one or more TypeScript projects."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
GOOSEW = ROOT.parent / "goose-to-wasm/build/bin/goosew"
WTIME = ROOT.parent / "wtime/tools/wtime-aot/target/release/wtime-aot"
PROJECT_FLAGS = ["--noEmit", "--incremental", "false", "--composite", "false", "--pretty", "false"]

# The standalone wtime x64 backend keeps the linear-memory base in R14.
# Goose stores the start and peak in the last two words of each region.
GDB_SCRIPT = """\
set debuginfod enabled off
set startup-with-shell off
set confirm off
catch syscall exit_group exit
run
python
import os
from pathlib import Path

if int(gdb.parse_and_eval("$orig_rax")) not in (60, 231) or int(gdb.parse_and_eval("$rdi")) not in (0, 2):
    raise gdb.GdbError("the project check stopped before normal compiler exit")
memory = gdb.selected_inferior()
base = int(gdb.parse_and_eval("$r14"))
table = int(os.environ["TS_GOOSE_REGION_TABLE"])
count = int(os.environ["TS_GOOSE_REGION_COUNT"])

def word(offset):
    return int.from_bytes(memory.read_memory(base + offset, 8), "little")

lines = []
for index in range(count):
    end = word(table + (index + 1) * 8)
    start = word(end - 16)
    peak = word(end - 8)
    if peak > start:
        lines.append(f"{index} {peak - start}\\n")
if not lines:
    raise gdb.GdbError("the workload recorded no region allocations")
Path(os.environ["TS_GOOSE_REGION_OUTPUT"]).write_text("".join(lines))
end
"""


def capture_profile(wasm, binary, arguments, cwd, directory):
    globals_text = subprocess.check_output(["wasm-objdump", "-x", "-j", "global", wasm], text=True)
    addresses = dict(re.findall(r"<goose\.region_(count|table)> - init i(?:32|64)=(\d+)", globals_text))
    if addresses.keys() != {"count", "table"}:
        raise SystemExit("Missing Goose region globals in the WASM64 instrumentation build")
    profile = directory / "regions.txt"
    profile.unlink(missing_ok=True)
    script = directory / "regions.gdb"
    script.write_text(GDB_SCRIPT)
    command = ["gdb", "--nx", "--quiet", "--batch", "-x", script, "--args", binary, *arguments]
    env = dict(os.environ, TS_GOOSE_REGION_COUNT=addresses["count"], TS_GOOSE_REGION_TABLE=addresses["table"],
               TS_GOOSE_REGION_OUTPUT=str(profile))
    result = subprocess.run(command, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode or not profile.is_file():
        raise SystemExit(result.stdout[-4000:].decode(errors="replace"))
    return profile


def project_arguments(project, allowed):
    return ["--allow-files", allowed, "--", "-p", project.name, *PROJECT_FLAGS]


def verify_project(reference, candidate, project, arguments):
    expected = subprocess.run([reference, *arguments], cwd=project.parent, capture_output=True)
    actual = subprocess.run([candidate, *arguments], cwd=project.parent, capture_output=True)
    if (expected.returncode, expected.stdout, expected.stderr) != (actual.returncode, actual.stdout, actual.stderr):
        raise SystemExit(f"The profiled build differed from WASM64 on {project}.\n"
                         + actual.stderr.decode(errors="replace"))


def build(projects, allowed, output, pgo_train=None):
    allowed = allowed.resolve(strict=True)
    projects = [project.resolve(strict=True) for project in projects]
    workloads = [(project, project_arguments(project, allowed)) for project in projects]
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as temporary:
        directory = Path(temporary)
        # Both compilations must use the same region indices, even during active development.
        source = shutil.copytree(ROOT / "src", directory / "src") / "main.goose"
        compile_wasm = [GOOSEW, source, "--target", "wasm-direct", "-O2"]
        probe = directory / "probe"
        probe_wasm = directory / "probe.wasm"
        subprocess.run([*compile_wasm, "--wasm-memory64", "--wasm-max-pages", "2097152",
                        "--wasm-region-stats", "-o", probe_wasm], check=True)
        subprocess.run([WTIME, probe_wasm, "--backend", "x64", "-o", probe], check=True)
        peaks = {}
        for project, arguments in workloads:
            recorded = capture_profile(probe_wasm, probe, arguments, project.parent, directory)
            for line in recorded.read_text().splitlines():
                region, size = map(int, line.split())
                peaks[region] = max(peaks.get(region, 0), size)

        profile = directory / "combined.profile"
        profile.write_text("".join(f"{region} {size}\n" for region, size in sorted(peaks.items())))
        # Goose adds the mean peak to every region weight. Budget twice the total
        # peak plus 25% headroom and round up to a GiB within the WASM32 limit.
        gib = 1 << 30
        needed_gib = (5 * sum(peaks.values()) + 2 * gib - 1) // (2 * gib)
        pages = min(65535, max(2, needed_gib) * 16384)
        wasm = directory / "compiler.wasm"
        subprocess.run([*compile_wasm, "--wasm-max-pages", str(pages), "--wasm-region-profile",
                        profile, "-o", wasm], check=True)
        binary = directory / "compiler"
        aot = [WTIME, wasm, "--backend", "x64", "--guard-pages"]
        if pgo_train is not None:
            training = pgo_train.resolve(strict=True)
            arguments = project_arguments(training, allowed)
            counters = directory / "calls.pgo"
            instrumented = directory / "instrumented"
            subprocess.run([*aot, "--pgo-gen", counters, "-o", instrumented], check=True)
            verify_project(probe, instrumented, training, arguments)
            aot.extend(["--pgo-use", counters])
            if training not in projects:
                workloads.append((training, arguments))
        subprocess.run([*aot, "-o", binary], check=True)
        for project, arguments in workloads:
            verify_project(probe, binary, project, arguments)
        binary.replace(output)
    print(f"Built {output} with {pages} WASM32 pages for {len(projects)} project(s)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("projects", type=Path, nargs="+", help="TypeScript project configs to check when profiling")
    parser.add_argument("--allow-files", required=True, type=Path, help="root containing the project and its dependencies")
    parser.add_argument("--pgo-train", type=Path, metavar="CONFIG",
                        help="run this TypeScript project to guide wtime's x64 code generation")
    parser.add_argument("-o", "--output", required=True, type=Path, help="standalone AOT executable to write")
    args = parser.parse_args()
    build(args.projects, args.allow_files, args.output, args.pgo_train)
