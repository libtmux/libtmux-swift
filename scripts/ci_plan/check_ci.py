#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml"]
# ///
"""Check that the docs and the workflows follow the CI manifest.

`scripts/ci_plan/tmux-matrix.json` is the one list of tmux versions. This fails when a
page states a range or a table the manifest does not, when the workflow carries
a version list of its own, and when the workflow structure the plan relies on
has been undone: a dispatch input spliced into a script, a tmate step that is
not pinned or not limited to the actor, an aggregate job that forgot a job, a
workflow that no longer runs on a tag, a script that calls apt-get or apt
instead of the shared apt-get action, a shared action that is not pinned to a
full commit, and a test or refusal job that builds tmux without the shared
build-tmux action.

    uv run scripts/ci_plan/check_ci.py
"""

import argparse
import pathlib
import re
import sys
import tomllib
from typing import Any

import ci_plan as plan
import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]

# Pages that state the whole range the manifest runs.
RANGE_PAGES = (
    "Sources/LibTmux/LibTmux.docc/PlatformSupport.md",
    "Sources/LibTmux/LibTmux.docc/LibTmux.md",
)
# READMEs state the floor a reader can act on, "tmux 3.3a or newer", not the
# range CI happens to run. A range they do state still has to match the manifest.
FLOOR_PAGES = (
    "README.md",
    "Sources/TmuxWorkspaceCLI/README.md",
)
EDGE_PAGES = (".github/CONTRIBUTING.md",)
CONTRIBUTING = ".github/CONTRIBUTING.md"
WORKFLOWS = ".github/workflows"
ACTIONS = ".github/actions"

RANGE_CLAIM = re.compile(r"(\d+\.\d+[a-z]?) through (\d+\.\d+[a-z]?), and (\w+)")
TABLE_ROW = re.compile(r"\| tmux \| ([^|]+?) \|")
TMATE = re.compile(r"uses:\s*mxschmitt/action-tmate@(\S+)")
SPLICED = re.compile(
    r"\$\{\{[^}]*\b("
    r"inputs\.|github\.event\.inputs|needs\.plan\.outputs"
    r"|matrix\.(?:tmux|ref|client|swift|tmate)"
    r"|steps\.[\w-]+\.outputs"
    r")"
)
RUN_KEY = re.compile(r"^(\s*)(?:- )?run:\s*(.*)$")
# `apt-get` or `apt` where a command starts: after a separator, a shell keyword,
# or `sudo`/`env`, their options and any VAR=value words. A path such as
# `./tools/apt-get.sh` and `apt-cache` do not match.
RAW_APT = re.compile(
    r"(?:^|[;&|({]|\b(?:then|do|else|sudo|env|exec|time)\b)"
    r"(?:\s+(?:-\S+|\w+=\S*))*\s*(apt-get|apt)(?![\w./-])"
)
TMATE_ACTION = "mxschmitt/action-tmate@"
TMATE_INPUT_OPTIONS = ["off", "before-tests", "on-failure"]
# A step that uses an action of the shared libtmux/.github repository.
SHARED_ACTION = re.compile(r"uses:\s*libtmux/\.github/actions/([\w-]+)@(\S+)")
BUILD_TMUX = "libtmux/.github/actions/build-tmux@"
STEP_START = re.compile(r"^(\s*)- (?:name|id|if|uses|run|env|with|shell):")
JOB_ID = re.compile(r"^  ([A-Za-z0-9_-]+):\s*$")


def _squash(text: str) -> str:
    return re.sub(r"\s+", " ", text)


def _code(text: str) -> str:
    """Return a workflow without its comment lines."""
    lines = [line for line in text.splitlines() if not line.lstrip().startswith("#")]
    return "\n".join(lines)


def _run_bodies(text: str) -> list[tuple[int, str]]:
    """Return each line of every `run:` script with its line number."""
    lines = text.splitlines()
    bodies: list[tuple[int, str]] = []
    index = 0
    while index < len(lines):
        match = RUN_KEY.match(lines[index])
        index += 1
        if not match:
            continue
        indent, value = len(match[1]), match[2]
        if value and not value.startswith(("|", ">")):
            bodies.append((index, value))
            continue
        while index < len(lines):
            line = lines[index]
            if line.strip() and len(line) - len(line.lstrip()) <= indent:
                break
            bodies.append((index + 1, line))
            index += 1
    return bodies


def _workflow(text: str) -> dict[str, Any]:
    """Parse a workflow, or return an empty one for text that is not a mapping."""
    loaded = yaml.safe_load(text)
    return loaded if isinstance(loaded, dict) else {}


def _mapping(value: object) -> dict[str, Any]:
    """Return `value` when it is a mapping, and an empty one otherwise."""
    return value if isinstance(value, dict) else {}


def _triggers(workflow: dict[str, Any]) -> dict[str, Any]:
    """Return the `on` mapping; YAML 1.1 reads the key `on` as true."""
    return _mapping(workflow.get("on", workflow.get(True)))


def _jobs(workflow: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """Return each top-level job of a workflow, by id."""
    return {name: _mapping(job) for name, job in _mapping(workflow.get("jobs")).items()}


def _steps(job: dict[str, Any]) -> list[dict[str, Any]]:
    """Return the steps of a job."""
    steps = job.get("steps")
    return [_mapping(step) for step in steps] if isinstance(steps, list) else []


def _is_tmate(step: dict[str, Any]) -> bool:
    """Say whether a step runs action-tmate."""
    return str(step.get("uses", "")).startswith(TMATE_ACTION)


def _where(lines: list[str], number: int) -> str:
    """Return the job and step that line `number` (1-based) of a workflow is in."""
    start = next(
        (i for i in range(number - 1, -1, -1) if STEP_START.match(lines[i])), None
    )
    opening = None if start is None else STEP_START.match(lines[start])
    if start is None or opening is None:
        return "outside a step"
    indent = len(opening[1])
    named = re.compile(rf"^ {{{indent}}}(?:- |  )name:\s*(.*?)\s*$")
    end = next(
        (i for i in range(start + 1, len(lines)) if STEP_START.match(lines[i])),
        len(lines),
    )
    step = "unnamed"
    for line in lines[start:end]:
        if match := named.match(line):
            step = repr(match[1].strip("'\""))
            break
    job = ""
    if "jobs:" in lines:
        for line in reversed(lines[:start]):
            if line == "jobs:":
                break
            if match := JOB_ID.match(line):
                job = f"job {match[1]}, "
                break
    return f"{job}step {step}"


def check_apt(text: str, name: str) -> list[str]:
    """Return each `run` line of a workflow or action that calls apt directly."""
    lines = text.splitlines()
    problems: list[str] = []
    for number, body in _run_bodies(text):
        call = None if body.lstrip().startswith("#") else RAW_APT.search(body)
        if call:
            problems.append(
                f"{name}:{number} {_where(lines, number)} calls {call[1]} directly; "
                "use the shared apt-get action of libtmux/.github"
            )
    return problems


def check_shared_actions(text: str, name: str) -> list[str]:
    """Return each shared action a workflow or action pins to less than a commit."""
    return [
        f"{name} uses libtmux/.github/actions/{found[1]} at {found[2]}, "
        "not a full commit"
        for found in SHARED_ACTION.finditer(_code(text))
        if re.fullmatch(r"[0-9a-f]{40}", found[2]) is None
    ]


def check_docs(root: pathlib.Path, manifest: plan.Manifest) -> list[str]:
    """Return where a page disagrees with the manifest."""
    problems: list[str] = []
    preview = next(iter(manifest.preview))
    ends = (manifest.oldest, manifest.newest)
    for page in RANGE_PAGES:
        stated = RANGE_CLAIM.findall(_squash((root / page).read_text()))
        if not stated:
            problems.append(
                f"{page} does not say tmux {ends[0]} through {ends[1]}, and {preview}"
            )
        problems += [
            f"{page} says tmux {first} through {last}, and {name}, "
            f"not {ends[0]} through {ends[1]}, and {preview}"
            for first, last, name in stated
            if (first, last, name) != (*ends, preview)
        ]

    floor = f"tmux {ends[0]} or newer"
    for page in FLOOR_PAGES:
        text = _squash((root / page).read_text())
        if floor not in text:
            problems.append(f"{page} does not say {floor}")
        problems += [
            f"{page} says tmux {first} through {last}, and {name}, "
            f"not {ends[0]} through {ends[1]}, and {preview}"
            for first, last, name in RANGE_CLAIM.findall(text)
            if (first, last, name) != (*ends, preview)
        ]

    contributing = _squash((root / CONTRIBUTING).read_text())
    row = TABLE_ROW.search(contributing)
    wanted = ", ".join([*manifest.released, *manifest.preview])
    if row is None:
        problems.append(f"{CONTRIBUTING} has no tmux row in its compatibility table")
    elif row[1] != wanted:
        problems.append(f"{CONTRIBUTING} lists tmux {row[1]}, not {wanted}")

    edges = f"{ends[0]} and {ends[1]}"
    problems += [
        f"{page} does not say a push tests the edges, {edges}"
        for page in EDGE_PAGES
        if edges not in _squash((root / page).read_text())
    ]
    problems += [
        f"{CONTRIBUTING} does not name the refusal cell {version}"
        for version in manifest.refused
        if not re.search(rf"(?<![\w.]){re.escape(version)}(?![\w.])", contributing)
    ]
    if "gh workflow run ci.yml" not in contributing:
        problems.append(f"{CONTRIBUTING} has no `gh workflow run ci.yml` command")
    return problems


def _check_tmate_step(step: dict[str, Any]) -> str:
    if not _is_tmate(step):
        return "not an action-tmate step"
    pin = str(step["uses"]).removeprefix(TMATE_ACTION)
    if re.fullmatch(r"[0-9a-f]{40}", pin) is None:
        return f"action-tmate is pinned to {pin}, not a full commit"
    if _mapping(step.get("with")).get("limit-access-to-actor") is not True:
        return "an action-tmate step does not limit access to the actor"
    if "timeout-minutes" not in step:
        return "an action-tmate step has no timeout-minutes"
    if "github.event_name == 'workflow_dispatch'" not in str(step.get("if", "")):
        return "an action-tmate step can run outside a workflow_dispatch"
    return ""


def _check_swift_job(job: dict[str, Any], name: str) -> list[str]:
    """Hold installation and later commands to the toolchain the plan selected."""
    problems: list[str] = []
    if _mapping(job.get("env")).get("MISE_SWIFT_VERSION") != "${{ matrix.swift }}":
        problems.append(f"the {name} job does not use the planned Swift toolchain")
    installers = [
        step
        for step in _steps(job)
        if str(step.get("uses", "")).startswith("jdx/mise-action@")
    ]
    if len(installers) != 1 or not re.fullmatch(
        r"jdx/mise-action@[0-9a-f]{40}", str(installers[0].get("uses", ""))
    ):
        problems.append(f"the {name} job needs one pinned mise-action")
    elif _mapping(installers[0].get("with")).get("install_args") != "swift":
        problems.append(f"the {name} job's mise-action must install only Swift")
    return problems


def check_ci(text: str, manifest: plan.Manifest) -> list[str]:
    """Return what is wrong with ci.yml."""
    code = _code(text)
    problems: list[str] = [
        f"ci.yml names tmux {version}; the manifest owns that list"
        for version in (*manifest.released, *manifest.refused)
        if re.search(rf"(?<![\w.]){re.escape(version)}(?![\w.])", code)
    ]
    problems += [
        f"ci.yml pins tmux commit {commit}; the manifest owns that pin"
        for commit in manifest.preview.values()
        if commit in code
    ]
    problems += [
        f"ci.yml:{number} splices an input into a script; use env:"
        for number, body in _run_bodies(text)
        if SPLICED.search(body)
    ]
    workflow = _workflow(text)
    triggers = _triggers(workflow)
    if _mapping(triggers.get("push")).get("tags") != ["*"]:
        problems.append("ci.yml does not run on a tag, so a release is not tested")

    # GitHub reads a bare `off` as false, in the options and in the default. A
    # default that is not one of the options refuses every dispatch that sets
    # nothing, and a bare pair reaches the plan as `false`.
    tmate_input = _mapping(
        _mapping(_mapping(triggers.get("workflow_dispatch")).get("inputs")).get("tmate")
    )
    if (
        tmate_input.get("options") != TMATE_INPUT_OPTIONS
        or tmate_input.get("default") != "off"
    ):
        problems.append(
            "the tmate input must quote 'off': GitHub reads a bare off as false"
        )

    jobs = _jobs(workflow)
    for name in ("test", "refusal"):
        wanted = f"${{{{ fromJSON(needs.plan.outputs.{name}) }}}}"
        job = jobs.get(name, {})
        if _mapping(job.get("strategy")).get("matrix") != wanted:
            problems.append(f"the {name} job does not take its matrix from the plan")
        problems += _check_swift_job(job, name)
        if not any(
            str(step.get("uses", "")).startswith(BUILD_TMUX) for step in _steps(job)
        ):
            problems.append(
                f"the {name} job does not build tmux with the shared build-tmux action"
            )

    needs = jobs.get("required", {}).get("needs", [])
    listed = {needs} if isinstance(needs, str) else set(needs)
    wanted_jobs = set(jobs) - {"required"}
    problems += [
        f"required does not need {job}" for job in sorted(wanted_jobs - listed)
    ]
    problems += [
        f"required needs {job}, which is not a job"
        for job in sorted(listed - wanted_jobs)
    ]

    concurrency = workflow.get("concurrency")
    group = str(_mapping(concurrency).get("group", ""))
    if "github.run_id" not in group or "workflow_dispatch" not in group:
        problems.append("the concurrency group does not separate dispatch runs")

    tmate = [step for step in _steps(jobs.get("test", {})) if _is_tmate(step)]
    if len(tmate) != 2:
        problems.append(
            "the test job needs a before-tests and an on-failure tmate step"
        )
    problems += [_check_tmate_step(step) for step in tmate]
    every_tmate = sum(_is_tmate(step) for job in jobs.values() for step in _steps(job))
    if every_tmate != len(tmate):
        problems.append("action-tmate appears outside the test job")
    return [problem for problem in problems if problem]


def check(root: pathlib.Path) -> list[str]:
    """Return every disagreement between the manifest, the docs and the workflows."""
    manifest = plan.load_manifest(root / "scripts/ci_plan/tmux-matrix.json")
    problems = check_docs(root, manifest)
    mise = tomllib.loads((root / ".mise.toml").read_text())
    if _mapping(mise.get("tools")).get("swift") != manifest.swift:
        problems.append("the CI manifest's default Swift differs from .mise.toml")
    workflows = root / WORKFLOWS
    problems += check_ci((workflows / "ci.yml").read_text(), manifest)
    problems += [
        f"{path.name} runs action-tmate; only ci.yml may"
        for path in sorted(workflows.glob("*.yml"))
        if path.name != "ci.yml" and TMATE.search(path.read_text())
    ]
    scripts = [
        *sorted(workflows.glob("*.y*ml")),
        *sorted((root / ACTIONS).glob("*/action.y*ml")),
    ]
    for path in scripts:
        label = str(path.relative_to(root))
        problems += check_apt(path.read_text(), label)
        problems += check_shared_actions(path.read_text(), label)
    return problems


def main(argv: list[str] | None = None) -> int:
    """Print every disagreement and exit nonzero if there is one."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=pathlib.Path, default=ROOT)
    args = parser.parse_args(argv)
    try:
        problems = check(args.root.resolve())
    except (plan.PlanError, OSError, ValueError) as error:
        problems = [f"cannot check: {error}"]
    for problem in problems:
        print(problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
