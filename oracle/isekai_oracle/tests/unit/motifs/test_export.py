"""The shipped-motif mirror the game reads is generated, never hand-written.

``contract/motifs/shipped.json`` is the only motif data the Godot side has
(D-PREDICT), and the YAML in ``isekai_oracle/motifs/`` is its source of truth
(D-MOTIF). Nothing but ``export.py`` may write the mirror, so this suite is the
drift guard: the moment a shipped YAML changes without the mirror being
regenerated, CI fails here rather than at some later behavioural surprise on the
authority.
"""

from __future__ import annotations

import json

from isekai_oracle.motifs import export
from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.loader import load_shipped_motifs


def test_the_checked_in_mirror_matches_what_the_exporter_would_produce_today() -> None:
    checked_in = json.loads(export.SHIPPED_MOTIFS_PATH.read_text())

    assert checked_in == export.build_shipped_motifs_json(), (
        "contract/motifs/shipped.json is stale; regenerate it with "
        "`uv run python -m isekai_oracle.motifs.export > ../contract/motifs/shipped.json`"
    )


def test_every_shipped_motif_appears_under_its_own_id() -> None:
    exported = export.build_shipped_motifs_json()

    assert sorted(exported) == sorted(compiled.motif.id for compiled in load_shipped_motifs())
    for motif_id, doc in exported.items():
        assert doc["id"] == motif_id


def test_each_entry_carries_the_fields_the_authority_matches_on() -> None:
    for doc in export.build_shipped_motifs_json().values():
        assert {"id", "kind", "pattern"} <= set(doc)


def test_no_entry_carries_an_authored_window() -> None:
    """Each side derives the window from the pattern's own turn counts (#442); none is shipped."""
    for doc in export.build_shipped_motifs_json().values():
        assert "window_ticks" not in doc


def test_a_not_condition_is_dumped_under_its_wire_alias() -> None:
    """``NotCondition.not_`` aliases ``not``; a dump without ``by_alias`` would
    emit ``not_``, which neither the JSON Schema nor the game's matcher knows."""
    compiled = compile_motif(
        {
            "id": "not_probe",
            "kind": "context",
            "threshold": 5,
            "decay_half_life_s": 90,
            "pattern": {
                "verb": "dodge",
                "where": {"not": {"field": "enemies_in_range", "op": "eq", "value": 0}},
            },
        }
    )

    dumped = export.motif_document(compiled.motif)

    assert dumped["pattern"]["where"] == {"not": {"field": "enemies_in_range", "op": "eq", "value": 0}}


def test_the_export_is_json_serialisable_as_written() -> None:
    """``mode="json"`` is what turns the enums into the strings the mirror holds."""
    assert json.loads(json.dumps(export.build_shipped_motifs_json())) == export.build_shipped_motifs_json()
