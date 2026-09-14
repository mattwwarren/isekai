"""Unit tests for the CI step parity detector (`scripts/lib/ci_step_parity.py`).

Fixtures are small, in-memory/temp-file YAML and bash snippets -- not the real
ci.yml/ci-local.sh -- so these tests are deterministic and do not depend on
scripts/ci-local.sh existing yet.
"""

from __future__ import annotations

import io
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

from scripts.lib import ci_step_parity

FIXTURE_CI_YAML = """
jobs:
  fixture:
    steps:
      - uses: actions/checkout@v4
      - name: Bootstrap Only Step
        run: echo bootstrap
      - name: Step One
        run: echo one
      - name: Step Two
        run: echo two
"""

FIXTURE_CI_LOCAL_MATCHED = """#!/usr/bin/env bash
# run_step fixture "Not a real call" is a comment, not a call site.
run_step fixture "Step One" -- echo one
run_step fixture "Step Two" -- echo two
run_step fixture "Extra Step" -- echo extra
"""

FIXTURE_CI_LOCAL_MISSING = """#!/usr/bin/env bash
run_step fixture "Step One" -- echo one
run_step fixture "Extra Step" -- echo extra
"""

FIXTURE_BOOTSTRAP = {"fixture": {"Bootstrap Only Step"}}
FIXTURE_EXTRA = {"fixture": ["Extra Step"]}

FIXTURE_CI_LOCAL_GD_GOOD = """#!/usr/bin/env bash
run_step game "Import Godot project" -- godot --headless --path game --import
run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/tests/*" ":!game/addons/*" | xargs -0 -r gdlint && cd "${REPO_ROOT}/game/tests" && gdlint .'
run_step game "gdformat --check" -- gdformat --check $(git -C "${REPO_ROOT}" ls-files -- "game/*.gd" ":!game/addons/*")
"""

FIXTURE_CI_LOCAL_GD_BAD = """#!/usr/bin/env bash
run_step game "Import Godot project" -- godot --headless --path game --import
run_step game "gdlint" -- bash -c 'find "${REPO_ROOT}/game" -name "*.gd" -not -path "${REPO_ROOT}/game/tests/*" -not -path "${REPO_ROOT}/game/addons/*" -print0 | xargs -0 gdlint && cd "${REPO_ROOT}/game/tests" && gdlint .'
run_step game "gdformat --check" -- gdformat --check game/
"""

FIXTURE_GAME_CI_YAML = """
jobs:
  game:
    steps:
      - uses: actions/checkout@v4
      - name: Import Godot project
        run: godot --headless --path game --import
"""

FIXTURE_GAME_EXTRA = {"game": ["gdlint", "gdformat --check"]}

# A `game` + `contract` pair mirroring the real ci.yml shape: `game`'s extra
# tail steps must be derived from `contract`'s real step names, not a
# hand-typed copy (isekai#144 fix-cycle-1 MUST_FIX).
FIXTURE_GAME_CONTRACT_CI_YAML = """
jobs:
  game:
    steps:
      - uses: actions/checkout@v4
      - name: Import Godot project
        run: godot --headless --path game --import
      - name: gdlint
        run: |
          find game -name '*.gd' | xargs gdlint
      - name: gdformat --check
        run: gdformat --check game/
  contract:
    steps:
      - uses: actions/checkout@v4
      - name: ruff check contract/scripts
        run: uv tool run ruff check contract/scripts
      - name: mypy --strict contract/scripts
        run: uv tool run mypy --strict --config-file contract/pyproject.toml contract/scripts
      - name: Unit test the drift detector
        run: python3 -m unittest contract/scripts/test_diff_fixture_matrix.py
      - name: Diff fixture matrices
        run: |
          python3 contract/scripts/diff_fixture_matrix.py a b
"""

FIXTURE_CI_LOCAL_GAME_CONTRACT_MATCHED = """#!/usr/bin/env bash
run_step game "Import Godot project" -- godot --headless --path game --import
run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint'
run_step game "gdformat --check" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdformat --check'
run_step game "ruff check contract/scripts" -- uv tool run ruff check contract/scripts
run_step game "mypy --strict contract/scripts" -- uv tool run mypy --strict --config-file contract/pyproject.toml contract/scripts
run_step game "Unit test the drift detector" -- python3 -m unittest contract/scripts/test_diff_fixture_matrix.py
run_step game "Diff fixture matrices" -- python3 contract/scripts/diff_fixture_matrix.py a b
"""

# Mirrors the pre-fix ci-local.sh labels -- hand-typed strings that never
# matched ci.yml's real `contract` job step names.
FIXTURE_CI_LOCAL_GAME_CONTRACT_STALE = """#!/usr/bin/env bash
run_step game "Import Godot project" -- godot --headless --path game --import
run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint'
run_step game "gdformat --check" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdformat --check'
run_step game "contract/scripts ruff check" -- uv tool run ruff check contract/scripts
run_step game "contract/scripts mypy --strict" -- uv tool run mypy --strict --config-file contract/pyproject.toml contract/scripts
run_step game "drift detector unit test" -- python3 -m unittest contract/scripts/test_diff_fixture_matrix.py
run_step game "fixture matrix diff" -- python3 contract/scripts/diff_fixture_matrix.py a b
"""


class TmpFileTestCase(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp_path = Path(tmp.name)

    def write(self, name: str, content: str) -> Path:
        path = self.tmp_path / name
        path.write_text(content)
        return path


class ExtractCiYamlStepsTests(TmpFileTestCase):
    def test_excludes_no_run_and_bootstrap_only_steps(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_CI_YAML)

        with mock.patch.dict(ci_step_parity.BOOTSTRAP_ONLY_STEPS, FIXTURE_BOOTSTRAP, clear=True):
            steps = ci_step_parity.extract_ci_yaml_steps(ci_yaml, jobs=("fixture",))

        self.assertEqual(steps, {"fixture": ["Step One", "Step Two"]})


class ExtractLocalStepsTests(TmpFileTestCase):
    def test_extracts_ordered_pairs_ignoring_comments(self) -> None:
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_MATCHED)

        steps = ci_step_parity.extract_local_steps(ci_local_sh)

        self.assertEqual(steps, {"fixture": ["Step One", "Step Two", "Extra Step"]})


class IterRunStepCallsTests(TmpFileTestCase):
    """Shared generator both extract_local_steps and
    extract_game_gd_selection_commands consume (isekai#144 fix-cycle-2
    SHOULD_FIX)."""

    def test_yields_job_label_line_tuples_ignoring_comments(self) -> None:
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_MATCHED)

        calls = list(ci_step_parity._iter_run_step_calls(ci_local_sh))

        self.assertEqual(
            calls,
            [
                ("fixture", "Step One", 'run_step fixture "Step One" -- echo one'),
                ("fixture", "Step Two", 'run_step fixture "Step Two" -- echo two'),
                ("fixture", "Extra Step", 'run_step fixture "Extra Step" -- echo extra'),
            ],
        )


class DiffJobStepsTests(unittest.TestCase):
    def test_none_when_matched(self) -> None:
        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True):
            result = ci_step_parity.diff_job_steps(
                "fixture", ["Step One", "Step Two"], ["Step One", "Step Two", "Extra Step"]
            )

        self.assertIsNone(result)

    def test_reports_missing_step(self) -> None:
        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True):
            result = ci_step_parity.diff_job_steps("fixture", ["Step One", "Step Two"], ["Step One", "Extra Step"])

        assert result is not None
        self.assertIn("Step Two", result)

    def test_reports_extra_step(self) -> None:
        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True):
            result = ci_step_parity.diff_job_steps(
                "fixture",
                ["Step One", "Step Two"],
                ["Step One", "Step Two", "Extra Step", "Surprise Step"],
            )

        assert result is not None
        self.assertIn("Surprise Step", result)

    def test_reports_out_of_order(self) -> None:
        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True):
            result = ci_step_parity.diff_job_steps(
                "fixture",
                ["Step One", "Step Two"],
                ["Step Two", "Step One", "Extra Step"],
            )

        assert result is not None
        self.assertIn("out of order", result)


class ExtractGameGdSelectionCommandsTests(TmpFileTestCase):
    def test_extracts_gdlint_and_gdformat_command_text(self) -> None:
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GD_GOOD)

        commands = ci_step_parity.extract_game_gd_selection_commands(ci_local_sh)

        self.assertIn("gdlint", commands)
        self.assertIn("gdformat --check", commands)
        self.assertIn("ls-files", commands["gdlint"])
        self.assertIn("ls-files", commands["gdformat --check"])


class CheckGameGdFileSelectionTests(unittest.TestCase):
    def test_none_when_both_steps_use_git_ls_files(self) -> None:
        commands = {
            "gdlint": 'bash -c \'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint\'',
            "gdformat --check": 'gdformat --check $(git -C "${REPO_ROOT}" ls-files -- "game/*.gd" ":!game/addons/*")',
        }

        result = ci_step_parity.check_game_gd_file_selection(commands)

        self.assertIsNone(result)

    def test_reports_a_selection_that_does_not_exclude_addons(self) -> None:
        commands = {
            "gdlint": 'bash -c \'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint\'',
            "gdformat --check": 'bash -c \'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" | xargs -0 -r gdformat --check\'',
        }

        result = ci_step_parity.check_game_gd_file_selection(commands)

        assert result is not None
        self.assertIn("gdformat --check", result)
        self.assertIn(":!game/addons/*", result)
        self.assertNotIn("gdlint:", result)

    def test_reports_find_based_gdlint_selection(self) -> None:
        commands = {
            "gdlint": 'bash -c \'find "${REPO_ROOT}/game" -name "*.gd" | xargs -0 gdlint\'',
            "gdformat --check": 'gdformat --check $(git -C "${REPO_ROOT}" ls-files -- "game/*.gd" ":!game/addons/*")',
        }

        result = ci_step_parity.check_game_gd_file_selection(commands)

        assert result is not None
        self.assertIn("gdlint", result)

    def test_reports_bare_directory_gdformat_selection(self) -> None:
        commands = {
            "gdlint": 'bash -c \'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint\'',
            "gdformat --check": "gdformat --check game/",
        }

        result = ci_step_parity.check_game_gd_file_selection(commands)

        assert result is not None
        self.assertIn("gdformat --check", result)

    def test_reports_missing_step(self) -> None:
        commands = {"gdlint": 'git -C "${REPO_ROOT}" ls-files -- "game/*.gd"'}

        result = ci_step_parity.check_game_gd_file_selection(commands)

        assert result is not None
        self.assertIn("gdformat --check", result)


class MainTests(TmpFileTestCase):
    def run_main(self, ci_yaml: Path, ci_local_sh: Path) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = ci_step_parity.main(["--job", "fixture", str(ci_yaml), str(ci_local_sh)])
        return code, out.getvalue(), err.getvalue()

    def test_pass_on_matched_pair(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_MATCHED)

        with (
            mock.patch.dict(ci_step_parity.BOOTSTRAP_ONLY_STEPS, FIXTURE_BOOTSTRAP, clear=True),
            mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True),
        ):
            code, stdout, _ = self.run_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 0)
        self.assertIn("PASS", stdout)

    def test_fail_on_drifted_pair(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_MISSING)

        with (
            mock.patch.dict(ci_step_parity.BOOTSTRAP_ONLY_STEPS, FIXTURE_BOOTSTRAP, clear=True),
            mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_EXTRA, clear=True),
        ):
            code, _, stderr = self.run_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 1)
        self.assertIn("MISMATCH", stderr)

    def run_game_main(self, ci_yaml: Path, ci_local_sh: Path) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = ci_step_parity.main(["--job", "game", str(ci_yaml), str(ci_local_sh)])
        return code, out.getvalue(), err.getvalue()

    def test_pass_on_good_gd_selection(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAME_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GD_GOOD)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_GAME_EXTRA, clear=True):
            code, stdout, _ = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 0)
        self.assertIn("PASS", stdout)

    def test_fail_on_bad_gd_selection(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAME_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GD_BAD)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, FIXTURE_GAME_EXTRA, clear=True):
            code, _, stderr = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 1)
        self.assertIn("MISMATCH", stderr)
        self.assertIn("gdlint", stderr)


class GameContractExtraStepsTests(TmpFileTestCase):
    """`game`'s extra tail steps must come from ci.yml's real `contract` job,
    not a hand-typed EXTRA_LOCAL_STEPS copy (isekai#144 fix-cycle-1 MUST_FIX)."""

    def run_game_main(self, ci_yaml: Path, ci_local_sh: Path) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = ci_step_parity.main(["--job", "game", str(ci_yaml), str(ci_local_sh)])
        return code, out.getvalue(), err.getvalue()

    def test_pass_when_local_labels_match_real_contract_job_step_names(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAME_CONTRACT_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GAME_CONTRACT_MATCHED)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, {}, clear=True):
            code, stdout, _ = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 0)
        self.assertIn("PASS", stdout)

    def test_fail_when_local_labels_are_stale_hand_typed_names(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAME_CONTRACT_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GAME_CONTRACT_STALE)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, {}, clear=True):
            code, _, stderr = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 1)
        self.assertIn("MISMATCH", stderr)
        self.assertIn("ruff check contract/scripts", stderr)


FIXTURE_GAMEPLAY_CI_YAML = """
jobs:
  game:
    steps:
      - uses: actions/checkout@v4
      - name: gdlint
        run: |
          find game -name '*.gd' | xargs gdlint
      - name: gdformat --check
        run: gdformat --check game/
      - name: gdUnit4
        run: godot --headless --path game -s addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode -a tests
      - name: Full-run gameplay integration
        run: ./scripts/gameplay-test.sh
      - name: Contract fixture matrix
        run: godot --headless --path game -s contract_matrix_dump.gd
"""

FIXTURE_CI_LOCAL_GAMEPLAY_MATCHED = """#!/usr/bin/env bash
run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint'
run_step game "gdformat --check" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdformat --check'
run_step game "gdUnit4" -- godot --headless --path game -s addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode -a tests
run_step game "Full-run gameplay integration" -- "${REPO_ROOT}/scripts/gameplay-test.sh"
run_step game "Contract fixture matrix" -- godot --headless --path game -s contract_matrix_dump.gd
"""

# Mirrors the pre-fix ci-local.sh: skips straight from gdUnit4 to Contract
# fixture matrix, never calling the gameplay integration step (isekai#144
# fix-cycle-2 MUST_FIX).
FIXTURE_CI_LOCAL_GAMEPLAY_MISSING = """#!/usr/bin/env bash
run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdlint'
run_step game "gdformat --check" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdformat --check'
run_step game "gdUnit4" -- godot --headless --path game -s addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode -a tests
run_step game "Contract fixture matrix" -- godot --headless --path game -s contract_matrix_dump.gd
"""


class GameplayIntegrationStepTests(TmpFileTestCase):
    """`game` must call the "Full-run gameplay integration" step between
    gdUnit4 and Contract fixture matrix (isekai#144 fix-cycle-2 MUST_FIX)."""

    def run_game_main(self, ci_yaml: Path, ci_local_sh: Path) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = ci_step_parity.main(["--job", "game", str(ci_yaml), str(ci_local_sh)])
        return code, out.getvalue(), err.getvalue()

    def test_pass_when_gameplay_step_present(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAMEPLAY_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GAMEPLAY_MATCHED)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, {}, clear=True):
            code, stdout, _ = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 0)
        self.assertIn("PASS", stdout)

    def test_fail_when_gameplay_step_missing(self) -> None:
        ci_yaml = self.write("ci.yml", FIXTURE_GAMEPLAY_CI_YAML)
        ci_local_sh = self.write("ci-local.sh", FIXTURE_CI_LOCAL_GAMEPLAY_MISSING)

        with mock.patch.dict(ci_step_parity.EXTRA_LOCAL_STEPS, {}, clear=True):
            code, _, stderr = self.run_game_main(ci_yaml, ci_local_sh)

        self.assertEqual(code, 1)
        self.assertIn("MISMATCH", stderr)
        self.assertIn("Full-run gameplay integration", stderr)


if __name__ == "__main__":
    unittest.main()
