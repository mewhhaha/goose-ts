"""Compare standalone upstream TypeScript inputs against ts-rust or TypeScript in check-only mode."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from itertools import product
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from threading import local

from oracle_cache import Oracle

ROOT = Path(__file__).resolve().parents[1]
DIRECTIVE = re.compile(r"^[ \t]*//[ \t]*@(\w+)[ \t]*:[ \t]*(.*)$", re.MULTILINE)
# These harness flags select baselines, and have no effect on a no-emit invocation.
BASELINE_ONLY = {"notypesandsymbols", "fullemitpaths"}
BOOLEAN = """strict noImplicitAny strictNullChecks noImplicitThis strictPropertyInitialization
    strictFunctionTypes strictBindCallApply useUnknownInCatchVariables alwaysStrict noUnusedLocals
    noUnusedParameters noImplicitReturns noFallthroughCasesInSwitch noUncheckedIndexedAccess
    exactOptionalPropertyTypes noPropertyAccessFromIndexSignature noImplicitOverride allowJs
    checkJs skipLibCheck skipDefaultLibCheck allowUnreachableCode allowUnusedLabels
    experimentalDecorators emitDecoratorMetadata useDefineForClassFields noEmitHelpers importHelpers
    esModuleInterop isolatedModules removeComments declaration sourceMap noEmit downlevelIteration
    verbatimModuleSyntax isolatedDeclarations declarationMap preserveConstEnums resolveJsonModule
    allowImportingTsExtensions allowSyntheticDefaultImports noLib noResolve noErrorTruncation
    allowArbitraryExtensions noUncheckedSideEffectImports noEmitOnError""".split()
SCALAR = """target module jsx moduleResolution moduleDetection jsxFactory jsxFragmentFactory
    jsxImportSource""".split()
OPTIONS = {name.lower(): name for name in [*BOOLEAN, *SCALAR, "lib", "types"]}
# Harness bookkeeping and output locations that a no-emit project check does not use.
MULTI_FILE_IGNORED = {"filename", "outdir", "outfile", "traceresolution", "noimplicitreferences",
                      "emitdeclarationonly", "declarationdir", "sourceroot", "maproot", "inlinesourcemap",
                      "inlinesources", "currentdirectory", "tsbuildinfofile", "out"}
FILENAME = re.compile(r"^[ \t]*//[ \t]*@filename[ \t]*:[ \t]*(.*?)[ \t]*\r?$", re.MULTILINE | re.IGNORECASE)
SOURCE_SUFFIXES = (".ts", ".tsx", ".mts", ".cts")
SCRIPT_SUFFIXES = (".js", ".jsx", ".mjs", ".cjs")
WORKER = local()


def read_source(path):
    raw = path.read_bytes()
    encoding = "utf-16" if raw.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
    return raw.decode(encoding, errors="replace")


def virtual_files(path):
    """Split a multi-file input at its @filename directives, rooted at the project directory."""
    source = read_source(path)
    markers = list(FILENAME.finditer(source))
    files = {}
    for marker, following in zip(markers, [*markers[1:], None]):
        name = marker[1].replace("\\", "/")
        name = re.sub(r"^(?:[A-Za-z]:)?/+", "", name)
        parts = [part for part in name.split("/") if part not in ("", ".")]
        if not parts or ".." in parts or parts == ["tsconfig.json"]:
            return None
        body = source[marker.end():following.start() if following else len(source)]
        files["/".join(parts)] = body.removeprefix("\n")
    return files


def case_configs(path, multi_file=False):
    source = read_source(path)
    directives = [(name.lower(), value.strip()) for name, value in DIRECTIVE.findall(source)]
    ignored = BASELINE_ONLY | MULTI_FILE_IGNORED if multi_file else BASELINE_ONLY
    unsupported = sorted({name for name, _ in directives if name not in OPTIONS and name not in ignored})
    if unsupported:
        return [], ", ".join(unsupported)
    if multi_file and not any(name == "filename" for name, _ in directives):
        return [], "single input"
    if multi_file and virtual_files(path) is None:
        return [], "virtual path outside the project or its own tsconfig"
    if not multi_file and re.search(r'^\s*///\s*<reference\s+(?:path|types)\s*=', source, re.MULTILINE):
        return [], "reference to another input"
    variants = {}
    for key, value in directives:
        if key in ignored or key == "noemit":
            continue
        name = OPTIONS[key]
        values = [item.strip() for item in value.split(",")]
        if name in ("lib", "types"):
            variants[name] = [[item for item in values if item]]
        elif name in BOOLEAN:
            if any(item.lower() not in ("false", "true") for item in values):
                return [], "non-boolean setting"
            variants[name] = [item.lower() == "true" for item in values]
        else:
            variants[name] = values
    return [dict(zip(variants, values)) for values in product(*variants.values())], ""


def write_inputs(path, directory, options, multi_file):
    if not multi_file:
        (directory / path.name).write_bytes(path.read_bytes())
        return [path.name]
    files = virtual_files(path)
    for name, body in files.items():
        target = directory / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(body, encoding="utf-8", newline="")
    suffixes = SOURCE_SUFFIXES + (SCRIPT_SUFFIXES if options.get("allowJs") or options.get("checkJs") else ())
    return [name for name in files if name.endswith(suffixes) and "node_modules" not in name.split("/")]


def compare(case, binary, reference, cache, flags, multi_file=False):
    path, relative, options = case
    if not hasattr(WORKER, "oracle"):
        WORKER.oracle = Oracle(reference, cache)
    with TemporaryDirectory() as temporary:
        directory = Path(temporary)
        roots = write_inputs(path, directory, options, multi_file)
        config = {"compilerOptions": {"types": [], **options, "noEmit": True}, "files": roots}
        (directory / "tsconfig.json").write_text(json.dumps(config))
        arguments = ["--pretty", "false", "-p", "tsconfig.json"]
        expected = WORKER.oracle.observe(arguments, directory)
        try:
            run = subprocess.run([binary, "--allow-files", directory, "--", *flags, *arguments], cwd=directory,
                                 capture_output=True, timeout=30)
            observed = run.returncode, run.stdout, run.stderr
        except subprocess.TimeoutExpired:
            observed = None, b"", b"candidate timed out"
        prefix = str(directory).encode() + b"/"

        def normalized(result):
            return (result[0], *(value.replace(prefix, b"<project>/") for value in result[1:]))

        expected, observed = normalized(expected), normalized(observed)
        status = "match" if expected == observed else "mismatch"
        if observed[2] or observed[0] not in (0, 1, 2):
            status = "candidate failure"
        if re.search(rb"(?:^|\n)(?:tsconfig.json[^\n]*?: |)error TS(?:5\d{3}):", expected[1]):
            status = "reference configuration diagnostic"
        row = {"case": relative, "options": options, "status": status, "exact_match": expected == observed}
        if status != "match":
            for name, result in (("reference", expected), ("candidate", observed)):
                row[name] = {"exit": result[0], "stdout": result[1].decode(errors="replace"),
                             "stderr": result[2].decode(errors="replace")}
        return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", type=Path, required=True, help="TypeScript tests/cases directory")
    parser.add_argument("--aot", type=Path, required=True)
    parser.add_argument("--typescript", type=Path, metavar="TSC", help="compare the default mode with TypeScript 7.1")
    parser.add_argument("--report", type=Path, required=True, help="write one JSON record per comparison")
    parser.add_argument("--multi-file", action="store_true",
                        help="check inputs that hold several @filename sections, instead of standalone inputs")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--sample-per-directory", type=int, help="deterministic number of inputs per directory")
    args = parser.parse_args()
    if args.jobs < 1 or (args.sample_per_directory is not None and args.sample_per_directory < 1):
        parser.error("jobs and sample size must be positive")
    binary = args.aot.resolve(strict=True)
    groups = {}
    skipped = Counter()
    for family in ("compiler", "conformance"):
        base = args.corpus / family
        if not base.is_dir():
            parser.error(f"missing corpus directory {base}")
        for path in sorted(base.rglob("*")):
            if path.suffix not in (".ts", ".tsx") or path.name.endswith(".d.ts"):
                continue
            configs, reason = case_configs(path, args.multi_file)
            if reason:
                skipped[reason] += 1
                continue
            groups.setdefault(path.parent, []).append((path, configs))
    cases = []
    for group in groups.values():
        if args.sample_per_directory:
            group.sort(key=lambda item: sha256(str(item[0].relative_to(args.corpus)).encode()).digest())
            group = group[:args.sample_per_directory]
        for path, configs in group:
            cases.extend((path, str(path.relative_to(args.corpus)), options) for options in configs)
    counts = Counter()
    exact_matches = 0
    reference = args.typescript.absolute() if args.typescript else ROOT / "build/oracle/node_modules/.bin/tsc-rs"
    cache = ROOT / "build" / ("typescript-reference.sqlite3" if args.typescript else "oracle-reference.sqlite3")
    flags = [] if args.typescript else ["--ts-rust"]
    with ThreadPoolExecutor(max_workers=args.jobs) as pool, args.report.open("w") as report:
        for result in pool.map(lambda case: compare(case, binary, reference, cache, flags, args.multi_file), cases):
            counts[result["status"]] += 1
            exact_matches += result["exact_match"]
            report.write(json.dumps(result, ensure_ascii=True) + "\n")
            report.flush()
    print(json.dumps({"eligible_inputs": sum(map(len, groups.values())), "tested_inputs": len({p for p, _, _ in cases}),
                      "configurations": len(cases), "exact_matches": exact_matches, "results": counts,
                      "excluded_inputs": sum(skipped.values()),
                      "excluded_by_directive": skipped}, indent=2))
    return int(exact_matches != len(cases))


if __name__ == "__main__":
    raise SystemExit(main())
