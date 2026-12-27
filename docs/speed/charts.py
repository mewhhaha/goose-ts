"""Draws the charts of the README from results.json: python3 -B docs/speed/charts.py

One chart per project compares ts-goose with other compilers, and one does so for compilers that run as WebAssembly. An image on
GitHub cannot ask the page for its theme, so each has a background of its own and follows the system's. The README gets
the charts and the versions between its "speed" comments, in place of the last ones.
"""

import json
import re
from html import escape
from pathlib import Path

HERE = Path(__file__).parent
STYLE = """<style>
.card { fill: #ffffff; stroke: #dddddd }
text { font: 13px -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: #191919 }
.title { font-size: 15px; font-weight: 600 }
.note { fill: #666666; font-size: 12px }
.strong { font-weight: 600 }
.base { stroke: #bbbbbb }
.goose { fill: #257de0 }
.other { fill: #b4b4b4 }
@media (prefers-color-scheme: dark) {
.card { fill: #191919; stroke: #3a3a3a }
text { fill: #efefef }
.note { fill: #9c9c9c }
.base { stroke: #555555 }
.goose { fill: #338ced }
.other { fill: #6b6b6b }
}
</style>"""


def seconds(value):
    return f"{value:.2f} s" if value < 10 else f"{value:.1f} s"


def bar(x, y, width, height, kind):
    """A bar that is square where it starts and rounded where it ends."""
    width = max(width, 2)
    r = min(4, width / 2)
    return (f'<path class="{kind}" d="M{x} {y}h{width - r:.1f}a{r:.1f} {r:.1f} 0 0 1 {r:.1f} {r:.1f}v{height - 2 * r:.1f}'
            f'a{r:.1f} {r:.1f} 0 0 1 -{r:.1f} {r:.1f}h-{width - r:.1f}z"/>')


def draw(path, title, note, rows, width, label_width, description):
    """Rows are (label, seconds or None, note when there is no time, kind)."""
    left = 16 + label_width
    room = width - left - 72
    largest = max(row[1] for row in rows if row[1])
    parts = []
    y = 62
    for row in rows:
        label, value, missing, kind = row
        strong = ' class="strong"' if kind == "goose" else ""
        parts.append(f'<text x="{left - 8}" y="{y + 13}" text-anchor="end"{strong}>{escape(label)}</text>')
        if value is None:
            parts.append(f'<text x="{left + 6}" y="{y + 13}" class="note">{escape(missing)}</text>')
        else:
            length = room * value / largest
            parts.append(bar(left, y, length, 18, kind))
            parts.append(f'<text x="{left + max(length, 2) + 6:.1f}" y="{y + 13}"{strong}>{seconds(value)}</text>')
        y += 24
    height = y + 10
    path.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img">\n'
                    f"<title>{escape(description)}</title>\n{STYLE}\n"
                    f'<rect class="card" x="0.5" y="0.5" width="{width - 1}" height="{height - 1}" rx="8"/>\n'
                    f'<text x="16" y="27" class="title">{escape(title)}</text>\n<text x="16" y="46" class="note">{escape(note)}</text>\n'
                    + "\n".join(parts) + f'\n<path class="base" d="M{left - 0.5} 58V{y - 2}"/>\n</svg>\n')
    return f'<img width="49%" src="docs/speed/{path.name}" alt="{escape(description)}">'


def describe(times):
    return ", ".join(f"{name} {seconds(time)}" if time else f"{name} {missing}" for name, time, missing, _ in times)


def fill(text, name, content):
    """Puts content between the comments <!-- speed:name --> and <!-- /speed:name -->."""
    pattern = re.compile(rf"(<!-- speed:{name} -->\n).*?(<!-- /speed:{name} -->)", re.DOTALL)
    text, count = pattern.subn(lambda match: match[1] + content + "\n" + match[2], text)
    if count != 1:
        raise SystemExit(f"README.md has no place for speed:{name}")
    return text


def conditions(section):
    versions = ", ".join(f"{name} {version}" for name, version in section["versions"].items())
    commit = section["t3code"]
    return (f"<sub>{versions}. [T3 Code {commit[:7]}](https://github.com/pingdotgg/t3code/tree/{commit}). "
            f"{section['processor']}. {section['date']}.</sub>")


def main():
    results = json.loads((HERE / "results.json").read_text())
    checks = []
    for project, tools in results["checks"]["projects"].items():
        rows = [(name, tool.get("seconds"), "did not finish", "goose" if name == "ts-goose" else "other") for name, tool in tools.items()]
        rows.sort(key=lambda row: (row[1] is None, row[1]))
        name = project.split("/")[1]
        checks.append(draw(HERE / f"{name}.svg", project, "Seconds for a full check, less is better", rows, 420, 88,
                           f"Full check of {project}: {describe(rows)}"))
    wasm = []
    for project, tools in results["wasm"]["projects"].items():
        rows = [(name, tool.get("seconds"), "did not finish", "goose" if name.startswith("ts-goose") else "other") for name, tool in tools.items()]
        rows.sort(key=lambda row: (row[1] is None, row[1]))
        name = project.split("/")[1]
        wasm.append(draw(HERE / f"wasm-{name}.svg", project, "Seconds for a full check, less is better", rows, 420, 130,
                         f"WebAssembly on {project}: {describe(rows)}"))
    readme = HERE.parent.parent / "README.md"
    text = readme.read_text()
    for name, images in (("checks", checks), ("wasm", wasm)):
        text = fill(text, name, "<p>\n" + "\n".join(images) + "\n</p>\n\n" + conditions(results[name]))
    readme.write_text(text)


if __name__ == "__main__":
    main()
