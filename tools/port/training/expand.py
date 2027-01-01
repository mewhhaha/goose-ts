"""Write the training program to a directory: the library and each feature under several names.

A large project repeats its patterns with other types. One copy of a feature would mostly measure the library."""
import pathlib
import re
import sys

NAMES = {
    "order": ["order", "invoice", "ticket", "shipment", "refund", "booking"],
    "thread": ["thread", "channel", "review", "notebook"],
}


def expand(target: pathlib.Path) -> None:
    source = pathlib.Path(__file__).parent
    for path in sorted(source.rglob("*")):
        if path.suffix not in (".ts", ".tsx", ".json"):
            continue
        inside = path.relative_to(source)
        feature = path.name.split(".")[0]
        text = path.read_text()
        for name in NAMES.get(feature, [feature]):
            copy = text
            if feature in NAMES:
                copy = re.sub(rf"(?<![a-zA-Z]){feature}", name, copy)
                copy = copy.replace(feature.capitalize(), name.capitalize())
            file = target / inside.with_name(path.name.replace(feature, name, 1))
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(copy)


if __name__ == "__main__":
    expand(pathlib.Path(sys.argv[1]))
