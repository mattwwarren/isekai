"""Unit tests for the drift detector that gates the `contract` CI job.

Stdlib ``unittest`` on purpose: the CI job that runs this installs neither uv
nor Godot, so the detector's own tests must not add a dependency to it.
"""

from __future__ import annotations

import importlib.util
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from typing import Any

# Loaded by path: `contract/scripts/` is a bare script directory, not a package,
# so neither a plain import nor a package-relative one resolves here.
_SCRIPT = Path(__file__).resolve().parent / "diff_fixture_matrix.py"
_spec = importlib.util.spec_from_file_location("diff_fixture_matrix", _SCRIPT)
assert _spec is not None and _spec.loader is not None
diff_fixture_matrix = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(diff_fixture_matrix)

KEY = "event/valid/basic.json"
OTHER_KEY = "motif/invalid/missing_kind.json"


class DiffTests(unittest.TestCase):
    def test_diff_reports_verdict_mismatch(self) -> None:
        problems = diff_fixture_matrix.diff(oracle={KEY: True}, game={KEY: False})

        self.assertEqual(problems, [f"{KEY}: oracle=True game=False"])

    def test_diff_reports_oracle_only_key(self) -> None:
        problems = diff_fixture_matrix.diff(oracle={KEY: True, OTHER_KEY: False}, game={KEY: True})

        self.assertEqual(problems, [f"only the oracle judged {OTHER_KEY}"])

    def test_diff_reports_game_only_key(self) -> None:
        problems = diff_fixture_matrix.diff(oracle={KEY: True}, game={KEY: True, OTHER_KEY: False})

        self.assertEqual(problems, [f"only the game judged {OTHER_KEY}"])

    def test_diff_agrees_on_matching_matrices(self) -> None:
        matrix = {KEY: True, OTHER_KEY: False}

        self.assertEqual(diff_fixture_matrix.diff(oracle=dict(matrix), game=dict(matrix)), [])


class MatrixFileTestCase(unittest.TestCase):
    """Writes matrix JSON into a temp dir that is cleaned up per test."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp_path = Path(tmp.name)

    def write_matrix(self, name: str, matrix: dict[str, Any]) -> Path:
        path = self.tmp_path / name
        path.write_text(json.dumps(matrix))
        return path

    def write_pair(self, oracle: dict[str, bool], game: dict[str, bool]) -> tuple[Path, Path]:
        oracle_path = self.write_matrix(
            "oracle.json", {key: {diff_fixture_matrix.ORACLE_FIELD: value} for key, value in oracle.items()}
        )
        game_path = self.write_matrix(
            "game.json", {key: {diff_fixture_matrix.GAME_FIELD: value} for key, value in game.items()}
        )
        return oracle_path, game_path


class LoadTests(MatrixFileTestCase):
    def test_load_reads_field_and_casts_bool(self) -> None:
        oracle_path, game_path = self.write_pair(
            oracle={KEY: True, OTHER_KEY: False}, game={KEY: True, OTHER_KEY: False}
        )

        oracle = diff_fixture_matrix._load(oracle_path, diff_fixture_matrix.ORACLE_FIELD)
        game = diff_fixture_matrix._load(game_path, diff_fixture_matrix.GAME_FIELD)

        self.assertEqual(oracle, {KEY: True, OTHER_KEY: False})
        self.assertEqual(game, {KEY: True, OTHER_KEY: False})

    def test_load_raises_on_missing_field(self) -> None:
        path = self.write_matrix("oracle.json", {KEY: {"something_else": True}})

        with self.assertRaises(SystemExit) as caught:
            diff_fixture_matrix._load(path, diff_fixture_matrix.ORACLE_FIELD)

        expected = f"{path}: entry {KEY!r} has no {diff_fixture_matrix.ORACLE_FIELD!r} field"
        self.assertEqual(str(caught.exception), expected)

    def test_load_rejects_the_same_matrix_handed_to_both_sides(self) -> None:
        """The differing field names are the anti-footgun; prove they bite."""
        oracle_path, _ = self.write_pair(oracle={KEY: True}, game={KEY: True})

        with self.assertRaises(SystemExit):
            diff_fixture_matrix._load(oracle_path, diff_fixture_matrix.GAME_FIELD)


class MainTests(MatrixFileTestCase):
    def run_main(self, oracle_path: Path, game_path: Path) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = diff_fixture_matrix.main([str(oracle_path), str(game_path)])
        return code, out.getvalue(), err.getvalue()

    def test_main_returns_zero_and_prints_agreement(self) -> None:
        oracle_path, game_path = self.write_pair(
            oracle={KEY: True, OTHER_KEY: False}, game={KEY: True, OTHER_KEY: False}
        )

        code, stdout, _ = self.run_main(oracle_path, game_path)

        self.assertEqual(code, 0)
        self.assertIn("2 fixtures, both sides agree", stdout)

    def test_main_returns_one_on_mismatch(self) -> None:
        oracle_path, game_path = self.write_pair(oracle={KEY: True}, game={KEY: False})

        code, _, stderr = self.run_main(oracle_path, game_path)

        self.assertEqual(code, 1)
        self.assertIn("contract drift between the oracle and the game:", stderr)
        self.assertIn(f"{KEY}: oracle=True game=False", stderr)

    def test_main_returns_one_on_empty_oracle_matrix(self) -> None:
        oracle_path, game_path = self.write_pair(oracle={}, game={KEY: True})

        code, _, stderr = self.run_main(oracle_path, game_path)

        self.assertEqual(code, 1)
        self.assertIn("no fixtures were judged; the matrices are empty", stderr)


if __name__ == "__main__":
    unittest.main()
