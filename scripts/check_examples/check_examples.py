#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Map every documented Swift example to consumer code and live-test call sites.

An example can name a package identity SwiftPM does not use, or compile with a
warning, and a reader cannot tell either from the page.

`Examples/` is a package of its own that depends on this one, so
`swift test --package-path Examples` compiles it the way a reader does: through
the products, with no `@testable`. This script does not invoke Swift. It checks
that each ```swift block in the repository README, product READMEs, DocC
catalogue, and `///` doc comments appears there rather than being a copy that
drifted away from it.

Every example lives in a function, so a call from `Examples/Tests/` identifies
the examples the live suite reaches. Running that suite is what proves they
compile and execute.

    uv run scripts/check_examples/check_examples.py
    uv run scripts/check_examples/check_examples.py --min-executed <count>

Matching is by line sequence after removing each block's own indentation, so an
example may be shown on its own and kept inside a function. A block may open
with `import` lines, so a reader can paste it into a file: the lines after them
must match as above, and each `import` must be one the same file makes.
"""

import argparse
import pathlib
import re
import sys
import textwrap

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "Examples" / "Sources"
TESTS = ROOT / "Examples" / "Tests"
DOCUMENTS = [
    ROOT / "README.md",
    *sorted((ROOT / "Sources").glob("*/README.md")),
    *sorted((ROOT / "Sources").rglob("*.docc/*.md")),
    *sorted((ROOT / "Sources").rglob("*.swift")),
]

# Excerpts from a consumer's `Package.swift`. They are Swift, and they are
# fenced as Swift so they highlight, but none is a statement that can compile on
# its own. They are listed, so adding one is explicit.
MANIFEST_EXCERPTS = {
    '.package(url: "https://github.com/libtmux/libtmux-swift.git", branch: "master")',
    '.product(name: "LibTmux", package: "libtmux-swift")',
    '.product(name: "LibTmuxMCP", package: "libtmux-swift")',
    '.product(name: "TmuxWorkspace", package: "libtmux-swift")',
    '.package(url: "https://github.com/libtmux/libtmux-swift.git", from: "0.1.0")',
    (
        ".package(\n"
        '    url: "https://github.com/libtmux/libtmux-swift.git",\n'
        '    from: "0.1.0",\n'
        '    traits: ["YAMLWorkspaces"]\n'
        ")"
    ),
}

FENCE = re.compile(r"```swift\n(.*?)```", re.DOTALL)
DOC_FENCE = re.compile(
    r"^[ \t]*///[ \t]?```swift\n((?:[ \t]*///.*\n)*?)[ \t]*///[ \t]?```",
    re.MULTILINE,
)
FUNCTION = re.compile(r"^(?:public )?func (\w+)")
IMPORT = re.compile(r"^import \w+$")


def doc_fences(text: str) -> list[str]:
    """Return the body of every ```swift fence inside `///` comments."""
    return [
        "\n".join(re.sub(r"^[ \t]*/// ?", "", ln) for ln in m.group(1).splitlines())
        for m in DOC_FENCE.finditer(text)
    ]


def blocks_of(document: pathlib.Path) -> list[str]:
    """Every swift block a document carries, whatever its comment syntax."""
    text = document.read_text()
    if document.suffix == ".swift":
        return doc_fences(text)
    return [m.group(1) for m in FENCE.finditer(text)]


def lines_of(text: str) -> list[str]:
    """Reduce a block to comparable lines: no shared indent, no trailing space."""
    return [line.rstrip() for line in textwrap.dedent(text).strip("\n").split("\n")]


def contains(snippet: list[str], block: list[str]) -> bool:
    """Whether `block` appears in `snippet`, ignoring how far it is indented."""
    for start in range(len(snippet) - len(block) + 1):
        window = snippet[start : start + len(block)]
        if lines_of("\n".join(window)) == block:
            return True
    return False


def units() -> tuple[dict[str, list[str]], dict[str, set[str]]]:
    """Map each example's name to its lines, and to the imports of its file.

    A unit is one function, because that is what a test can call. Top-level code
    has no function to name, so `main.swift` takes the name of the executable it
    builds, which a test runs and does not call.
    """
    found: dict[str, list[str]] = {}
    imports: dict[str, set[str]] = {}
    for path in sorted(EXAMPLES.rglob("*.swift")):
        current = path.parent.name if path.name == "main.swift" else path.stem
        names = {current}
        found.setdefault(current, [])
        lines = path.read_text().splitlines()
        for line in lines:
            match = FUNCTION.match(line)
            if match:
                current = match.group(1)
                names.add(current)
                found.setdefault(current, [])
            found[current].append(line.rstrip())
        file_imports = {line.strip() for line in lines if IMPORT.match(line.strip())}
        for name in names:
            imports.setdefault(name, set()).update(file_imports)
    return found, imports


def homes_of(
    wanted: list[str],
    written: dict[str, list[str]],
    imports: dict[str, set[str]],
) -> list[str]:
    """Name the examples that contain `wanted`.

    A block that opens with `import` lines matches when the lines after them are
    in an example and every `import` is one that example's file makes.
    """
    homes = [name for name, body in written.items() if contains(body, wanted)]
    if homes:
        return homes
    opening = 0
    while opening < len(wanted) and IMPORT.match(wanted[opening]):
        opening += 1
    rest = wanted[opening:]
    while rest and not rest[0]:
        rest = rest[1:]
    if not opening or not rest:
        return []
    return [
        name
        for name, body in written.items()
        if contains(body, rest) and set(wanted[:opening]) <= imports[name]
    ]


def called() -> set[str]:
    """Every name a test reaches for, by call or by string.

    A function has a live-test call site when a test calls it; an executable
    has one when a test names and spawns it.
    """
    text = "\n".join(p.read_text() for p in TESTS.rglob("*.swift"))
    return set(re.findall(r"\b(\w+)\s*\(", text)) | set(re.findall(r'"(\w+)"', text))


def report_missing(missing: dict[pathlib.Path, list[list[str]]]) -> None:
    """Print each documented example no consumer file contains."""
    print(
        f"{sum(len(b) for b in missing.values())} documented example(s) that "
        f"no file in {EXAMPLES.relative_to(ROOT)} contains:",
        file=sys.stderr,
    )
    for document, blocks in missing.items():
        print(f"\n  {document.relative_to(ROOT)}:", file=sys.stderr)
        for block in blocks:
            for line in block:
                print(f"    {line}", file=sys.stderr)
    print(
        "\nAdd each to a file under Examples/Sources/ instead of writing it twice.",
        file=sys.stderr,
    )


def main() -> int:
    """Report any documented example absent from the consumer package."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--min-executed",
        type=int,
        default=0,
        help="fail unless this many examples have live-test call sites",
    )
    arguments = parser.parse_args()

    written, imports = units()
    if not written:
        print(f"no examples in {EXAMPLES}", file=sys.stderr)
        return 1
    invoked = called()

    missing: dict[pathlib.Path, list[list[str]]] = {}
    total = executed = 0
    for document in DOCUMENTS:
        for raw in blocks_of(document):
            block = textwrap.dedent(raw).strip()
            if block in MANIFEST_EXCERPTS:
                continue
            total += 1
            wanted = lines_of(block)
            homes = homes_of(wanted, written, imports)
            if not homes:
                missing.setdefault(document, []).append(wanted)
            elif any(name in invoked for name in homes):
                executed += 1

    if missing:
        report_missing(missing)
        return 1

    print(f"{total} documented examples mapped to consumer sources")
    print(f"{executed} have live-test call sites")
    if executed < arguments.min_executed:
        print(
            f"expected at least {arguments.min_executed} live-test call sites, "
            f"found {executed}",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
