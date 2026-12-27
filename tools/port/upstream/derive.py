#!/usr/bin/env python3
"""Derive a source tree the Goose translator can read from the upstream TypeScript compiler.

  python3 derive.py --source .../tsc --output /home/user/port-src

It copies the packages that cmd/goosetsc needs, replaces the files that have a version in overlay/, adds goosert/ (small
single-threaded stand-ins for the standard and third-party packages) and applies patches.py and common.patch. The result
still builds as Go.
"""

import argparse
import json
from pathlib import Path
import re
import shutil

from patches import DROPPED_FILES, PACKAGES, patch, visit_children, share_answers, share_work, split_checker

HERE = Path(__file__).resolve().parent
MODULE = "github.com/microsoft/TypeScript/tsc"
REPLACED = {
    "fmt": "fmt", "io": "io", "sync": "sync", "sync/atomic": "atomic", "context": "context", "math/big": "big",
    "hash/maphash": "maphash", "encoding/hex": "hex", "encoding/base64": "base64", "github.com/zeebo/xxh3": "xxh3",
}
ALLOWED = {"strings", "strconv", "slices", "maps", "sort", "cmp", "unicode", "unicode/utf8", "unicode/utf16", "errors",
           "math", "math/bits", "iter", "unsafe"}


class Source:
    """One Go file under edit. Every edit must match, so a new upstream version fails here instead of drifting."""

    def __init__(self, name, text):
        self.name, self.text = name, text

    def fail(self, message):
        raise SystemExit(f"{self.name}: {message}")

    def sub(self, old, new, count=1):
        found = self.text.count(old)
        if found != count:
            self.fail(f"expected {count} of {old!r}, found {found}")
        self.text = self.text.replace(old, new)

    def regex(self, pattern, new, count=1):
        self.text, found = re.subn(pattern, new, self.text, flags=re.M)
        if found != count:
            self.fail(f"expected {count} of {pattern!r}, found {found}")

    def drop(self, *names):
        """Remove top-level declarations with their comments. A method is written Type.Name."""
        for name in names:
            receiver, _, method = name.rpartition(".")
            if receiver:
                start = rf"func \((?:\w+ )?\*?{receiver}(?:\[[^\]]*\])?\) {method}\b"
            else:
                start = rf"(?:func|type|var|const) {method}\b"
            found = re.search(rf"^(?://.*\n)*{start}.*\n", self.text, re.M)
            if not found:
                self.fail(f"no declaration of {name}")
            end = found.end()
            line = found[0]
            while re.search(r"[{(]\n$", line):
                closing = re.compile(r"^[})].*\n", re.M).search(self.text, end)
                line, end = closing[0], closing.end()
            self.text = self.text[:found.start()] + self.text[end:].lstrip("\n")

    def body(self, name, body):
        """Give a function or method a new body, keeping its signature."""
        receiver, _, method = name.rpartition(".")
        start = rf"func \((?:\w+ )?\*?{receiver}(?:\[[^\]]*\])?\) {method}\b" if receiver else rf"func {method}\b"
        found = re.search(rf"^{start}(?:.*\{{\n|[^{{}}]*?\n\).*\{{\n)", self.text, re.M)
        if not found:
            self.fail(f"no function {name}")
        end = re.compile(r"^\}\n", re.M).search(self.text, found.end()).start()
        self.text = self.text[:found.end()] + body.strip("\n") + "\n" + self.text[end:]

    def drop_blocks(self, header, count):
        """Remove whole statements whose first line contains header and opens a block."""
        lines = self.text.split("\n")
        kept, found, i = [], 0, 0
        while i < len(lines):
            if header in lines[i] and lines[i].endswith("{"):
                indent = re.match(r"\t*", lines[i])[0]
                end = i + 1
                while not lines[end].startswith(indent + "}"):
                    end += 1
                if lines[end] != indent + "}":
                    self.fail(f"block {header!r} continues with {lines[end].strip()}")
                found += 1
                i = end + 1
            else:
                kept.append(lines[i])
                i += 1
        if found != count:
            self.fail(f"expected {count} blocks {header!r}, found {found}")
        self.text = "\n".join(kept)

    def apply(self, hunk):
        """Apply a hunk of a unified diff. Its lines must occur once, wherever that is."""
        lines = hunk.splitlines(True)[1:]
        self.sub("".join(line[1:] for line in lines if line[0] != "+"), "".join(line[1:] for line in lines if line[0] != "-"))

    def finish(self):
        """Point imports at the stand-ins and remove those that no edit left in use."""
        block = re.search(r'^import (?:\((?:.*?)^\)|(?:\w+ )?"[^"]*")\n', self.text, re.M | re.S)
        if not block:
            return
        rest = self.text[:block.start()] + self.text[block.end():]
        code = re.sub(r"""'(?:[^'\\\n]|\\.[^'\n]*)'|"(?:[^"\\\n]|\\.)*"|`[^`]*`|//.*""", "", rest)
        standard, own = set(), set()
        for alias, path in re.findall(r'^(?:import )?\s*(?:(\w+) )?"([^"]+)"', block[0], re.M):
            if path in REPLACED:
                path = f"{MODULE}/internal/goosert/{REPLACED[path]}"
            name = alias or path.rsplit("/", 1)[-1]
            if name != "_" and not re.search(rf"\b{name}\.", code):
                continue
            if path not in ALLOWED and not path.startswith(MODULE):
                continue  # The name is a variable here, or the build fails and shows the use to patch.
            (own if path.startswith(MODULE) else standard).add((f"{alias} " if alias else "") + f'"{path}"')
        groups = ["\n".join(f"\t{line}" for line in sorted(group)) for group in (standard, own) if group]
        joined = "\n\n".join(groups)
        self.text = (self.text[:block.start()] + (f"import (\n{joined}\n)\n" if groups else "") + self.text[block.end():])


def wanted(path):
    if path.name.endswith("_test.go") or path.name in ("generate.go", "generate_deps.go"):
        return False
    return not re.search(r"_(windows|darwin|wasip1)\.go$", path.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    files = {}
    for package in PACKAGES:
        directory, _, pattern = package.rpartition("/") if package.endswith(".go") else (package, "", "*.go")
        for path in sorted((args.source / "internal" / directory).glob(pattern)):
            name = f"{directory}/{path.name}"
            if wanted(path) and name not in DROPPED_FILES:
                files[name] = Source(name, path.read_text())
    for name in DROPPED_FILES:
        if not (args.source / "internal" / name).is_file():
            raise SystemExit(f"{name}: dropped file is not in the source")
    replaced = set()
    for path in sorted((HERE / "overlay/internal").rglob("*.go")):
        name = str(path.relative_to(HERE / "overlay/internal"))
        files[name] = Source(name, path.read_text())
        replaced.add(name)
    patch(files)
    for change in re.split(r"^--- a/", (HERE / "common.patch").read_text(), flags=re.M)[1:]:
        names, *hunks = re.split(r"^(?=@@ )", change, flags=re.M)
        for hunk in hunks:
            files[names.split("\n")[0]].apply(hunk)
    share_answers(files)
    share_work(files)
    split_checker(files)
    visit_children(files)
    for file in files.values():
        file.finish()

    output = args.output
    shutil.rmtree(output, ignore_errors=True)
    for name, file in files.items():
        target = output / "internal" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(file.text)
    shutil.copytree(HERE / "goosert", output / "internal/goosert")
    shutil.copytree(HERE / "overlay/cmd", output / "cmd")
    libraries = output / "internal/goosert/libs/data"
    libraries.mkdir()
    names = re.findall(r'^\t"(.*)",$', (args.source / "internal/bundled/libs_generated.go").read_text(), re.M)
    for name in names:
        shutil.copy(args.source / "internal/bundled/libs" / name, libraries / name)
    listing = "\n".join(f"\t{json.dumps(name)}," for name in names)
    (output / "internal/goosert/libs/names.go").write_text(
        f"package libs\n\nvar names = []string{{\n{listing}\n}}\n")
    shutil.copy(args.source / "LICENSE", output / "LICENSE")
    (output / "go.mod").write_text(f"module {MODULE}\n\ngo 1.27\n")


if __name__ == "__main__":
    main()
