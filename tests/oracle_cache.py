"""Run the pinned reference compiler and cache its effects on a test fixture."""

from base64 import b64decode, b64encode
from hashlib import sha256
import json
import os
from pathlib import Path
import sqlite3
import subprocess


# Changing the key or payload format invalidates old rows.
CACHE_VERSION = 1


def native_oracle(launcher):
    resolver = launcher.resolve().parent.parent / "lib/getExePath.js"
    if not resolver.is_file():
        return None
    try:
        result = subprocess.run(
            ["node", "--input-type=module", "-e",
             "import fs from 'node:fs'; import module from 'node:module';"
             "import path from 'node:path'; import url from 'node:url';"
             "const { default: resolve } = await import(url.pathToFileURL(process.argv[1]));"
             "console.log(resolve({ fs, module, path, url }));", str(resolver)],
            capture_output=True, text=True, check=True,
        )
        executable = Path(result.stdout.rstrip("\r\n"))
        if executable.is_absolute() and executable.is_file():
            return executable.resolve()
    except (OSError, subprocess.CalledProcessError):
        pass
    return None


def hash_field(digest, value):
    digest.update(len(value).to_bytes(8, "little"))
    digest.update(value)


def compiler_fingerprint(executable):
    # The npm platform package installs tsc and its standard libraries together.
    digest = sha256()
    hash_field(digest, os.fsencode(executable))
    for path in sorted(executable.parent.rglob("*")):
        if path.is_file():
            hash_field(digest, os.fsencode(path.relative_to(executable.parent)))
            contents = sha256()
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    contents.update(chunk)
            digest.update(contents.digest())
    return digest.hexdigest()


def fixture_tree(directory):
    tree = {}
    for path in sorted(directory.rglob("*")):
        if path.is_symlink():
            return None
        name = path.relative_to(directory).as_posix()
        if path.is_dir():
            tree[name] = None
        elif path.is_file():
            tree[name] = path.read_bytes()
        else:
            return None
    return tree


def cache_key(identity, arguments, parent, tree):
    digest = sha256()
    hash_field(digest, json.dumps([identity, arguments, str(parent)]).encode())
    for name, contents in tree.items():
        hash_field(digest, os.fsencode(name))
        digest.update(b"d" if contents is None else b"f")
        if contents is not None:
            hash_field(digest, contents)
    return digest.digest()


def encoded(data):
    return b64encode(data).decode("ascii")


def cache_record(result, before, after, directory):
    if after is None or result.returncode < 0:
        return None
    changed = {name: data for name, data in after.items() if name not in before or before[name] != data}
    # A case with an absolute fixture path in an output needs a fresh reference run.
    paths = {os.fsencode(directory), os.fsencode(directory.resolve())}
    outputs = (result.stdout, result.stderr, *changed.values())
    if any(path in output for output in outputs if output is not None for path in paths):
        return None
    removed = [name for name in before if name not in after]
    return json.dumps([
        result.returncode, encoded(result.stdout), encoded(result.stderr), removed,
        {name: None if data is None else encoded(data) for name, data in changed.items()},
    ])


def replay(record, directory, before):
    code, stdout, stderr, removed, changed = json.loads(record)
    for name in (*removed, *changed):
        path = Path(name)
        if not name or path.anchor or ".." in path.parts or path == Path("."):
            raise ValueError(f"invalid fixture path in oracle cache: {name!r}")
    replaced = [
        name for name, contents in changed.items()
        if name in before and (contents is None) != (before[name] is None)
    ]
    for name in sorted(removed + replaced, key=lambda name: name.count("/"), reverse=True):
        path = directory / name
        if before[name] is None:
            path.rmdir()
        else:
            path.unlink()
    for name, contents in sorted(changed.items()):
        path = directory / name
        if contents is None:
            path.mkdir(exist_ok=True)
        else:
            path.write_bytes(b64decode(contents))
    return code, b64decode(stdout), b64decode(stderr)


class Oracle:
    def __init__(self, launcher, cache_path):
        native = native_oracle(launcher)
        self.executable = native or launcher
        self.hits = 0
        self.misses = 0
        self.connection = None
        self.ambient_packages = {}
        if native is not None and cache_path is not None:
            self.identity = [
                CACHE_VERSION, compiler_fingerprint(native),
                {name: value for name, value in sorted(os.environ.items())
                 if name.startswith(("LC_", "TS", "RUST_")) or name == "LANG"},
            ]
            self.connection = sqlite3.connect(cache_path, timeout=30, isolation_level=None)
            self.connection.execute(
                "CREATE TABLE IF NOT EXISTS reference_results "
                "(key BLOB PRIMARY KEY, observation TEXT NOT NULL)"
            )

    def __enter__(self):
        return self

    def __exit__(self, *_):
        if self.connection is not None:
            self.connection.close()

    def run(self, arguments, directory):
        return subprocess.run([self.executable, *arguments], cwd=directory, capture_output=True)

    def observe(self, arguments, directory):
        if self.connection is None:
            result = self.run(arguments, directory)
            return result.returncode, result.stdout, result.stderr

        parent = directory.parent.resolve()
        if parent not in self.ambient_packages:
            # Fixture-local packages are part of the key. Ancestor packages
            # are external inputs, so use the compiler directly if present.
            self.ambient_packages[parent] = any(
                (path / "node_modules").exists() for path in (parent, *parent.parents)
            )
        before = None if self.ambient_packages[parent] else fixture_tree(directory)
        if before is not None:
            key = cache_key(self.identity, arguments, parent, before)
            row = self.connection.execute(
                "SELECT observation FROM reference_results WHERE key = ?", (key,)
            ).fetchone()
            if row is not None:
                self.hits += 1
                return replay(row[0], directory, before)

        self.misses += 1
        result = self.run(arguments, directory)
        if before is not None:
            record = cache_record(result, before, fixture_tree(directory), directory)
            if record is not None:
                self.connection.execute(
                    "INSERT OR IGNORE INTO reference_results (key, observation) VALUES (?, ?)",
                    (key, record),
                )
        return result.returncode, result.stdout, result.stderr
