"""The shipped motif set is pinned here, so editing a YAML file by accident fails loudly."""

from __future__ import annotations

import importlib.resources
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.motifs import MOTIFS_PACKAGE, MotifCompileError, load_shipped_motifs

SHIPPED: dict[str, dict[str, Any]] = {
    "dodge_then_strike": {
        "id": "dodge_then_strike",
        "kind": "sequence",
        "window_ms": 2000,
        "threshold": 12.0,
        "decay_half_life_s": 120.0,
        "pattern": {
            "steps": [{"verb": "dodge", "outcome": None}, {"verb": "strike", "outcome": None}],
            "max_gap_ms": 500,
        },
    },
    "dodge_low_hp": {
        "id": "dodge_low_hp",
        "kind": "context",
        "window_ms": 1000,
        "threshold": 8.0,
        "decay_half_life_s": 180.0,
        "pattern": {"verb": "dodge", "outcome": None, "where": {"field": "hp_pct", "op": "lt", "value": 25}},
    },
    "dodge_burst": {
        "id": "dodge_burst",
        "kind": "frequency",
        "window_ms": 2000,
        "threshold": 10.0,
        "decay_half_life_s": 90.0,
        "pattern": {"verb": "dodge", "count": 3, "span_ms": 2000},
    },
    "parry_then_strike": {
        "id": "parry_then_strike",
        "kind": "sequence",
        "window_ms": 2000,
        "threshold": 8.0,
        "decay_half_life_s": 120.0,
        "pattern": {
            "steps": [{"verb": "parry", "outcome": None}, {"verb": "strike", "outcome": None}],
            "max_gap_ms": 700,
        },
    },
    "observe_then_persuade": {
        "id": "observe_then_persuade",
        "kind": "social",
        "window_ms": 8000,
        "threshold": 6.0,
        "decay_half_life_s": 240.0,
        "pattern": {
            "steps": [{"verb": "observe"}, {"verb": "persuade"}],
            "same_target": True,
            "max_gap_ms": 4000,
        },
    },
    "observe_then_intimidate": {
        "id": "observe_then_intimidate",
        "kind": "social",
        "window_ms": 8000,
        "threshold": 6.0,
        "decay_half_life_s": 240.0,
        "pattern": {
            "steps": [{"verb": "observe"}, {"verb": "intimidate"}],
            "same_target": True,
            "max_gap_ms": 4000,
        },
    },
    "deceive_after_soothe": {
        "id": "deceive_after_soothe",
        "kind": "social",
        "window_ms": 12000,
        "threshold": 5.0,
        "decay_half_life_s": 300.0,
        "pattern": {
            "steps": [{"verb": "soothe"}, {"verb": "deceive"}],
            "same_target": True,
            "max_gap_ms": 6000,
        },
    },
    "crowd_intimidate": {
        "id": "crowd_intimidate",
        "kind": "context",
        "window_ms": 1000,
        "threshold": 6.0,
        "decay_half_life_s": 180.0,
        "pattern": {
            "verb": "intimidate",
            "outcome": None,
            "where": {"field": "enemies_in_range", "op": "ge", "value": 3},
        },
    },
    "jump_over_sweep": {
        "id": "jump_over_sweep",
        "kind": "context",
        "window_ms": 1000,
        "threshold": 8.0,
        "decay_half_life_s": 120.0,
        "pattern": {
            "verb": "jump",
            "outcome": "success",
            "where": {"field": "telegraph_tier", "op": "ge", "value": 1},
        },
    },
    "sneak_observe": {
        "id": "sneak_observe",
        "kind": "sequence",
        "window_ms": 3000,
        "threshold": 10.0,
        "decay_half_life_s": 200.0,
        "pattern": {
            "steps": [{"verb": "sneak", "outcome": None}, {"verb": "observe", "outcome": None}],
            "max_gap_ms": 1500,
        },
    },
}

SOCIAL_VERBS = {"persuade", "intimidate", "deceive", "soothe"}


def test_every_yaml_file_compiles() -> None:
    compiled = load_shipped_motifs()

    assert [c.motif.id for c in compiled] == sorted(SHIPPED)


def test_one_file_per_shipped_motif() -> None:
    resources = importlib.resources.files(MOTIFS_PACKAGE)
    stems = sorted(r.name.removesuffix(".yaml") for r in resources.iterdir() if r.name.endswith(".yaml"))

    assert stems == sorted(SHIPPED)


@pytest.mark.parametrize("motif_id", sorted(SHIPPED))
def test_shipped_values_match_the_pinned_table(motif_id: str) -> None:
    compiled = {c.motif.id: c for c in load_shipped_motifs()}

    assert compiled[motif_id].motif.model_dump(mode="json", by_alias=True) == SHIPPED[motif_id]


def test_a_yaml_file_that_is_not_a_mapping_is_refused(tmp_path: Path) -> None:
    (tmp_path / "listy.yaml").write_text("- one\n- two\n")

    with pytest.raises(MotifCompileError, match="expected a mapping"):
        load_shipped_motifs(tmp_path)


def test_a_filename_that_disagrees_with_the_id_is_refused(tmp_path: Path) -> None:
    (tmp_path / "misnamed.yaml").write_text("id: dodge_burst\nkind: frequency\n")

    with pytest.raises(MotifCompileError, match="does not match the filename"):
        load_shipped_motifs(tmp_path)


def test_the_shipped_set_spans_the_social_verbs() -> None:
    verbs = {
        step["verb"]
        for doc in SHIPPED.values()
        for step in doc["pattern"].get("steps", [])
        if step["verb"] in SOCIAL_VERBS
    } | {doc["pattern"]["verb"] for doc in SHIPPED.values() if doc["pattern"].get("verb") in SOCIAL_VERBS}

    assert verbs == SOCIAL_VERBS
