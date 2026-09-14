#!/usr/bin/env python3
"""Detects drift between `.github/workflows/ci.yml` and `scripts/ci-local.sh`.

The two cannot be diffed line-for-line: the game job mixes GHA-bootstrap-only
steps (installing Godot, adding it to PATH) that a local run assumes are
already present, and `ci-local.sh` folds in the `contract` job's checks as
extra tail steps ci.yml runs as a separate job. So this compares ordered step
*names* per job, after excluding a job's declared bootstrap-only steps from
ci.yml and appending a job's declared extra local steps to the expectation.

Depends on PyYAML, which is not a project dependency anywhere in this repo --
run via `uv tool run --with pyyaml python3 scripts/lib/ci_step_parity.py`,
mirroring the ephemeral-tool-fetch pattern ci.yml's own `contract` job uses
for `ruff`/`mypy` against `contract/scripts`.
"""

from __future__ import annotations

import argparse
import re
import sys
from collections.abc import Iterator
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CI_YAML = REPO_ROOT / ".github" / "workflows" / "ci.yml"
DEFAULT_CI_LOCAL_SH = REPO_ROOT / "scripts" / "ci-local.sh"
DEFAULT_JOBS = ("oracle", "viewer", "scripts", "game")

# ci.yml steps that exist only to prepare the GitHub Actions runner itself.
# ci-local.sh assumes a developer machine already has these tools, so they
# have no local equivalent to check parity against.
BOOTSTRAP_ONLY_STEPS: dict[str, set[str]] = {
    "game": {"Download Godot", "Add Godot to PATH", "Install gdtoolkit"},
}

# Fallback extra-steps-per-job map, consulted only when a job has no
# corresponding real derivation (see `game`'s handling in `main`, which pulls
# the `contract` job's real step names from ci.yml instead of using this).
EXTRA_LOCAL_STEPS: dict[str, list[str]] = {}

_RUN_STEP_RE = re.compile(r'^\s*run_step\s+(\w+)\s+"([^"]+)"')

# The game job's .gd file selection steps -- see check_game_gd_file_selection.
GAME_GD_SELECTION_LABELS = ("gdlint", "gdformat --check")
ADDONS_EXCLUSION = ":!game/addons/*"


def extract_ci_yaml_steps(ci_yaml_path: Path, jobs: tuple[str, ...] = DEFAULT_JOBS) -> dict[str, list[str]]:
    """Ordered run-bearing step names per job, minus that job's bootstrap-only steps."""
    workflow = yaml.safe_load(ci_yaml_path.read_text())
    all_jobs = workflow.get("jobs", {})

    result: dict[str, list[str]] = {}
    for job in jobs:
        skip = BOOTSTRAP_ONLY_STEPS.get(job, set())
        steps: list[str] = []
        for step in all_jobs.get(job, {}).get("steps", []):
            if "run" not in step:
                continue
            name = step.get("name")
            if name is None or name in skip:
                continue
            steps.append(name)
        result[job] = steps
    return result


def _iter_run_step_calls(path: Path) -> Iterator[tuple[str, str, str]]:
    """Yields `(job, label, line)` for each `run_step <job> "<label>"` call site."""
    for line in path.read_text().splitlines():
        match = _RUN_STEP_RE.match(line)
        if match is None:
            continue
        job, label = match.group(1), match.group(2)
        yield job, label, line


def extract_local_steps(ci_local_sh_path: Path) -> dict[str, list[str]]:
    """Ordered step labels per job from `run_step <job> "<label>"` call sites."""
    result: dict[str, list[str]] = {}
    for job, label, _line in _iter_run_step_calls(ci_local_sh_path):
        result.setdefault(job, []).append(label)
    return result


def extract_game_gd_selection_commands(
    ci_local_sh_path: Path, labels: tuple[str, ...] = GAME_GD_SELECTION_LABELS
) -> dict[str, str]:
    """Raw `run_step game "<label>"` call-site text for the game job's `.gd`
    file-selection steps, keyed by label.

    Captures the full call-site line (its trailing `&&` chain connector
    stripped), on the assumption -- true of ci-local.sh today -- that each of
    these steps is written as a single physical line. Not general-purpose
    shell parsing.
    """
    result: dict[str, str] = {}
    for job, label, line in _iter_run_step_calls(ci_local_sh_path):
        if job != "game" or label not in labels:
            continue
        result[label] = line.strip().removesuffix("&&").strip()
    return result


def check_game_gd_file_selection(
    commands: dict[str, str], labels: tuple[str, ...] = GAME_GD_SELECTION_LABELS
) -> str | None:
    """None when each of `labels` selects `.gd` files via `git ls-files`; else
    a mismatch string naming the offending step(s).

    A real CI checkout only ever has git-tracked files on disk, but a
    developer machine can have gitignored `.gd` files lying around (e.g.
    stray gdUnit4 output under game/reports/, isekai#144). A `find`-based (or
    unfiltered bare-directory) selection picks those up too; `git ls-files`
    does not.

    Both steps must also exclude `game/addons/`: the vendored gdUnit4 sources
    are tracked, so `git ls-files` returns them, but CI's `gdformat --check
    game/` walks the directory and skips them and CI's gdlint excludes them by
    path. Without the exclusion the mirror fails on 212 vendored files before
    gdUnit4 ever runs (isekai#149).
    """
    problems = []
    for label in labels:
        command = commands.get(label)
        if command is None:
            problems.append(f"{label}: step not found")
            continue
        if "ls-files" not in command:
            problems.append(f"{label}: does not use git ls-files for .gd file selection: {command!r}")
        elif re.search(r"\bfind\s", command):
            problems.append(f"{label}: still uses find for .gd file selection: {command!r}")
        elif ADDONS_EXCLUSION not in command:
            problems.append(f"{label}: does not exclude {ADDONS_EXCLUSION!r} from .gd file selection: {command!r}")

    if not problems:
        return None
    return f"game: .gd file selection drift: {'; '.join(problems)}"


def diff_job_steps(
    job: str, ci_steps: list[str], local_steps: list[str], extra_steps: list[str] | None = None
) -> str | None:
    """None when local_steps == ci_steps + extra_steps, in order; else a mismatch string.

    `extra_steps` defaults to `EXTRA_LOCAL_STEPS.get(job, [])` when not given explicitly.
    """
    if extra_steps is None:
        extra_steps = EXTRA_LOCAL_STEPS.get(job, [])
    expected = [*ci_steps, *extra_steps]
    if local_steps == expected:
        return None

    missing = [step for step in expected if step not in local_steps]
    if missing:
        return f"{job}: missing step(s) {missing!r}; expected {expected!r}, got {local_steps!r}"

    extra = [step for step in local_steps if step not in expected]
    if extra:
        return f"{job}: unexpected step(s) {extra!r}; expected {expected!r}, got {local_steps!r}"

    return f"{job}: steps out of order; expected {expected!r}, got {local_steps!r}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ci_yaml", nargs="?", type=Path, default=DEFAULT_CI_YAML)
    parser.add_argument("ci_local_sh", nargs="?", type=Path, default=DEFAULT_CI_LOCAL_SH)
    parser.add_argument("--job", default=None, help="restrict the check to a single job (for testing)")
    args = parser.parse_args(argv)

    jobs = (args.job,) if args.job else DEFAULT_JOBS

    ci_steps_by_job = extract_ci_yaml_steps(args.ci_yaml, jobs=jobs)
    local_steps_by_job = extract_local_steps(args.ci_local_sh)

    # `game` folds in the `contract` job's checks as extra tail steps (see
    # module docstring); pull `contract`'s real step names from ci.yml so this
    # expectation cannot drift from a hand-typed copy. Falls back to
    # EXTRA_LOCAL_STEPS when ci.yml has no `contract` job (e.g. test fixtures).
    game_extra_steps = None
    if "game" in jobs:
        contract_steps = extract_ci_yaml_steps(args.ci_yaml, jobs=("contract",)).get("contract", [])
        if contract_steps:
            game_extra_steps = contract_steps

    mismatches = []
    for job in jobs:
        extra_steps = game_extra_steps if job == "game" else None
        mismatch = diff_job_steps(job, ci_steps_by_job.get(job, []), local_steps_by_job.get(job, []), extra_steps)
        if mismatch is not None:
            mismatches.append(mismatch)

    if "game" in jobs:
        gd_commands = extract_game_gd_selection_commands(args.ci_local_sh)
        gd_mismatch = check_game_gd_file_selection(gd_commands)
        if gd_mismatch is not None:
            mismatches.append(gd_mismatch)

    if mismatches:
        for mismatch in mismatches:
            print(f"ci step parity: MISMATCH {mismatch}", file=sys.stderr)
        return 1

    print("ci step parity: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
