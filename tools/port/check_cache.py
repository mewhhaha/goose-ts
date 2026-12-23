"""Check that --check-cache repeats results only while they are right. Usage: check_cache.py BINARY"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

BINARY = Path(sys.argv[1]).resolve()


def main():
    with tempfile.TemporaryDirectory() as tmp:
        project = Path(tmp).resolve() / "project"
        cache = Path(tmp).resolve() / "cache"
        (project / "src").mkdir(parents=True)

        def write(name, text):
            path = project / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)

        def compile(*arguments):
            out = subprocess.run([BINARY, "--allow-files", "/", "--allow-fork", "--", *arguments], cwd=project,
                                 capture_output=True, text=True, timeout=60)
            assert not out.stderr, out.stderr
            return out.returncode, out.stdout

        def entries():
            return {path: path.stat().st_mtime_ns for path in cache.glob("*")}

        def step(name, *arguments, hit, changed=None):
            before = entries()
            found = compile("--check-cache", str(cache), "-p", ".", "--pretty", "false", *arguments)
            assert found == compile("-p", ".", "--pretty", "false", *arguments), (name, found)
            assert (entries() == before) == hit, f"{name}: expected a {'repeat' if hit else 'full check'}"
            if changed is not None:
                assert (found != step.last) == changed, (name, found)
            step.last = found

        def age(when=1_600_000_000):
            for path in project.rglob("*"):
                os.utime(path, (when, when))

        write("tsconfig.json", '{"compilerOptions": {"noEmit": true, "strict": true}, "include": ["src"]}')
        write("src/a.ts", 'import { value } from "./b";\nexport const text: string = value;\n')
        write("src/b/index.ts", "export const value = 1;\n")
        age()
        step("first run", hit=False)
        step("no change", hit=True, changed=False)
        step("changed options", "--strict", "false", hit=False)
        step("options again", "--strict", "false", hit=True)
        step("first options", hit=True)

        # ./b now means a file that did not exist.
        write("src/b.ts", 'export const value = "";\n')
        age()
        step("file that changes resolution", hit=False, changed=True)
        step("no change", hit=True, changed=False)
        (project / "src/b.ts").unlink()
        step("file removed", hit=False, changed=True)

        # The same size and modification time.
        write("src/b/index.ts", "export const value = 2;\n")
        age()
        step("edit with the same size and time", hit=False, changed=False)
        write("src/a.ts", 'import { value } from "./b";\nexport const text: number = value;\n')
        age()
        step("edit that fixes the error", hit=False, changed=True)
        assert step.last == (0, "")

        os.utime(project / "src/a.ts")
        step("new time, same text", hit=True)
        write("src/new.ts", "export const wrong: string = 1;\n")
        step("file that the pattern includes", hit=False, changed=True)
        write("tsconfig.json", '{"compilerOptions": {"noEmit": true, "strict": true}, "files": ["src/a.ts"]}')
        step("changed project file", hit=False, changed=True)

        # A package that a parent directory provides, through a symbolic link.
        write("src/a.ts", 'import { value } from "pack";\nexport const text: number = value;\n')
        step("missing package", hit=False, changed=True)
        for version in "1", "2":
            write(f"../store/{version}/index.d.ts", f"export const value: {'number' if version == '1' else 'string'};\n")
        (project.parent / "node_modules").mkdir()
        link = project.parent / "node_modules/pack"
        link.symlink_to("../store/1")
        step("package appears", hit=False, changed=True)
        step("no change", hit=True)
        link.unlink()
        link.symlink_to("../store/2")
        step("link to another version", hit=False, changed=True)

        # Damaged entries are not used.
        for path in cache.glob("*"):
            data = path.read_bytes()
            path.write_bytes(data.replace(b"a.ts(", b"x.ts("))
        step("damaged entry", hit=False, changed=False)
        for path in cache.glob("*"):
            path.write_bytes(path.read_bytes()[:-9])
        step("short entry", hit=False, changed=False)

        # Emitted files must exist after every run.
        emit = "--noEmit", "false", "--outDir", "out"
        step("emit", *emit, hit=False)
        output = next((project / "out").rglob("a.js"))
        output.unlink()
        compile("--check-cache", str(cache), "-p", ".", *emit)
        assert output.exists()

        # A cache inside a directory that the project lists.
        cache = project / "src/cache"
        write("tsconfig.json", '{"compilerOptions": {"noEmit": true}, "include": ["src"]}')
        step("cache in the project", hit=False)
        step("cache in the project", hit=True)

        # The cache holds only standard output, so a refusal on standard error is said every time.
        for _ in range(2):
            out = subprocess.run([BINARY, "--allow-files", "/", "--", "--check-cache", str(cache), "--build"], cwd=project,
                                 capture_output=True, text=True, timeout=60)
            assert out.returncode == 1 and "does not support --build" in out.stderr, out
    print("Every repeated result matched a full check")


if __name__ == "__main__":
    main()
