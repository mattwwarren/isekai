"""The committed call-spend evaluation reproduces from the committed E1 rows (#862).

A regeneration check, not a skip-when-absent check: the E1 rows it reads are
committed, so a moved input or a hand-edited ``results.json`` fails here.
"""

from __future__ import annotations

import json
import re
from functools import cache
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.invention import evaluation_spend
from isekai_oracle.invention.evaluation_spend import apply_bar, render_block
from isekai_oracle.tests.helpers.evaluation_rows import IDENTITY, IPV4, walk_keys

REPO_ROOT = Path(__file__).resolve().parents[5]
EVALUATIONS = REPO_ROOT / "docs" / "evaluations"
E1_DIR = EVALUATIONS / "2026-10-25-typed-traded-conditioned-skills"
SPEND_NAME = "2026-10-26-dominant-call-spend"
SPEND_DIR = EVALUATIONS / SPEND_NAME
RESULTS = SPEND_DIR / "results.json"
REPORT_MD = EVALUATIONS / f"{SPEND_NAME}.md"
ARMS = ("baseline", "typed", "shape", "offer")
TOP_LEVEL = ["schema_version", "bar", "arms", "measured", "profile", "notes", "recommendation"]


@cache
def _results() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads(RESULTS.read_text(encoding="utf-8"))
    return loaded


def _report() -> str:
    return REPORT_MD.read_text(encoding="utf-8")


def _section(heading: str) -> str:
    match = re.search(rf"^## {re.escape(heading)}\n(.*?)(?=^## |\Z)", _report(), re.MULTILINE | re.DOTALL)
    assert match is not None, heading
    return match.group(1)


def _regenerate_argv(out: Path) -> list[str]:
    argv: list[str] = []
    for arm in ARMS:
        argv += ["--rows", f"{arm}={E1_DIR / f'{arm}-rows.jsonl'}"]
    return [*argv, "--out", str(out)]


def _arm_cells() -> list[tuple[str, str, str, dict[str, Any]]]:
    return [
        (candidate, variant, arm, cells[arm])
        for candidate, grid in _results()["measured"].items()
        for variant, cells in grid.items()
        for arm in ARMS
    ]


def test_the_expected_files_exist() -> None:
    assert sorted(path.name for path in SPEND_DIR.iterdir()) == ["results.json"]
    assert REPORT_MD.is_file()
    for arm in ARMS:
        assert (E1_DIR / f"{arm}-rows.jsonl").is_file()


def test_results_regenerate_from_the_e1_rows(tmp_path: Path) -> None:
    out = tmp_path / "results.json"

    assert evaluation_spend.main(_regenerate_argv(out)) == 0

    assert json.loads(out.read_text(encoding="utf-8")) == _results()


def test_results_have_the_schema() -> None:
    results = _results()

    assert list(results) == TOP_LEVEL
    assert "effect" not in set(walk_keys(results))
    for candidate, grid in results["measured"].items():
        for variant, cells in grid.items():
            assert set(ARMS) <= set(cells), (candidate, variant)
            for cell in cells.values():
                for key in ("calls_saved", "grants_lost"):
                    value = cell[key]
                    if "status" in value:
                        assert value["status"] in {"not_evaluable", "not_measurable"}
                        assert value["reason"]
                    else:
                        assert {"numerator", "denominator", "rate", "wilson_95"} <= set(value)


@pytest.mark.parametrize("path", [RESULTS, REPORT_MD], ids=lambda path: path.name)
def test_no_address_no_identity_and_no_local_path(path: Path) -> None:
    text = path.read_text(encoding="utf-8")

    assert IPV4.search(text) is None
    assert "http://" not in text
    assert IDENTITY.search(text) is None
    assert "/home/" not in text


def test_the_report_keeps_the_rubric_layers_apart() -> None:
    text = _report()

    for heading in ("## Not measurable offline", "## What this does not claim"):
        assert heading in text
    for layer in ("schema-valid", "engine-valid", "balanced", "implemented or reachable"):
        assert layer in text
    assert "balanced is not implemented or reachable" in text
    assert "a call is not a grant" in text
    assert "implemented-or-reachable is not measured" in text


def test_the_recommendation_section_prints_the_bar_and_every_raw_number() -> None:
    section = _section("Recommendation")

    assert "the bar this report used" in section
    assert "may apply another" in section
    assert "baseline arm" in section
    assert "230" in section
    assert "under 30" in section
    for candidate, variant, arm, cell in _arm_cells():
        for key in ("calls_saved", "grants_lost"):
            assert render_block(cell[key]) in section, (candidate, variant, arm, key)
    assert "n/a (not evaluable)" in section
    assert "n/a (not measurable)" in section


def test_the_recommendation_is_the_bar_applied_to_the_results() -> None:
    results = _results()
    recommendation = results["recommendation"]

    assert recommendation == apply_bar(results["measured"])
    assert f"Outcome under the bar: `{recommendation['candidate']}`" in _section("Recommendation")


def test_sanity_pins_against_the_hand_check() -> None:
    results = _results()
    profile = results["profile"]
    measured = results["measured"]

    assert [results["arms"][arm]["rows"] for arm in ARMS] == [100, 50, 50, 30]
    outcomes = profile["baseline"]["outcomes"]
    assert (outcomes["dominant"], outcomes["grant"], outcomes["harmful"]) == (41, 38, 21)
    dominant = sum(profile[arm]["dominant"] for arm in ARMS)
    unscaled = sum(profile[arm]["unscaled"]["numerator"] for arm in ARMS)
    assert (unscaled, dominant) == (92, 93)
    offer_before = measured["fewer_candidates"]["static_k2"]["offer"]["detail"]["menus_with_deliverable_before"]
    assert (offer_before["numerator"], offer_before["denominator"]) == (8, 10)
    skip = measured["skip_motif"]
    for variant, saved in (("n2", 32), ("n3", 28), ("n5", 20), ("n3_probe5", 24)):
        assert render_block(skip[variant]["baseline"]["calls_saved"]).startswith(f"{saved}/100 ")
        assert render_block(skip[variant]["baseline"]["grants_lost"]) == "0/38 [0.000, 0.092]"
    probe = skip["n3_probe5"]
    assert [probe[arm]["calls_saved"]["numerator"] for arm in ("typed", "shape", "offer")] == [8, 8, 1]
    assert [probe[arm]["grants_lost"]["numerator"] for arm in ARMS] == [0, 0, 0, 0]
    assert render_block(measured["retry"]["blind_retry"]["baseline"]["calls_saved"]) == "-62/100"
