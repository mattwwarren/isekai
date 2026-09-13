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


if __name__ == "__main__":
    unittest.main()
