"""The committed E1 evidence is well-formed and scrubbed (RFC 0012 E1, #707).

Not a regeneration check. The whole module skips until the evidence directory
is committed, so it cannot be red before the evidence run publishes it.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.invention import evaluation
from isekai_oracle.tests.helpers.evaluation_rows import IDENTITY, IPV4

REPO_ROOT = Path(__file__).resolve().parents[5]
REPORT_NAME = "2026-10-25-typed-traded-conditioned-skills"
REPORT_DIR = REPO_ROOT / "docs" / "evaluations" / REPORT_NAME
REPORT_MD = REPO_ROOT / "docs" / "evaluations" / f"{REPORT_NAME}.md"
SWEEP_ARMS = ("baseline", "typed", "shape", "offer")
EXPECTED = sorted(
    [
        *(f"{arm}-rows.jsonl" for arm in SWEEP_ARMS),
        *(f"{arm}-aggregate.json" for arm in SWEEP_ARMS),
        "play-aggregate.json",
        "a5-moved-capture.json",
        "a5-moved-play.json",
        "a5-moved-baseline.json",
    ]
)

pytestmark = pytest.mark.skipif(
    not REPORT_DIR.is_dir(),
    reason=f"E1 evidence not committed yet: docs/evaluations/{REPORT_NAME}/ is absent",
)


def _artifacts() -> list[Path]:
    return sorted(REPORT_DIR.iterdir()) if REPORT_DIR.is_dir() else []


def _aggregate(name: str) -> dict[str, Any]:
    loaded = json.loads((REPORT_DIR / name).read_text(encoding="utf-8"))
    assert isinstance(loaded, dict)
    return loaded


def test_the_expected_files_are_present() -> None:
    assert sorted(path.name for path in _artifacts()) == EXPECTED


@pytest.mark.parametrize("path", [*_artifacts(), REPORT_MD], ids=lambda path: path.name)
def test_no_address_no_identity_and_no_local_path(path: Path) -> None:
    if not path.exists():
        pytest.skip(f"{path.name} is absent")
    text = path.read_text(encoding="utf-8")

    assert IPV4.search(text) is None
    assert "http://" not in text
    assert IDENTITY.search(text) is None
    assert "/home/" not in text


@pytest.mark.parametrize("arm", [*SWEEP_ARMS, "play"])
def test_each_aggregate_carries_the_traits_block(arm: str) -> None:
    agg = _aggregate(f"{arm}-aggregate.json")

    assert agg["schema_version"] == 1
    traits = agg["traits"]
    assert isinstance(traits, dict)
    granted = traits["strata"]["granted_in_play"]
    if arm == "play":
        assert granted["applicable"] is True
        assert granted["rows"] > 0
    else:
        assert granted["applicable"] is False


@pytest.mark.parametrize("arm", SWEEP_ARMS)
def test_each_rows_file_parses(arm: str) -> None:
    assert evaluation.read_rows(REPORT_DIR / f"{arm}-rows.jsonl")


@pytest.mark.skipif(not REPORT_MD.exists(), reason=f"docs/evaluations/{REPORT_NAME}.md is absent")
def test_the_report_names_the_proxy_layer() -> None:
    text = REPORT_MD.read_text(encoding="utf-8")

    assert "Implemented-or-reachable (proxy)" in text
    assert "never gameplay usefulness" in text
