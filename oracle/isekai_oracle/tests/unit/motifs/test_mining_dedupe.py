"""Duplicate detection for a mined motif, by id and by pattern (C3, R6).

Two motifs can collide in two different ways, and only one of them is visible
in the id. A model that answers with a new name for a pattern the actor already
has named is the case an id check alone would let through, so the canonical
pattern is compared as well.

Pure functions over compiled motifs, so no database: which rows are *offered*
as the existing set is ``services/mining_service.py``'s problem and is covered
in ``tests/integration/test_mining_service.py``.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.dedupe import canonical_pattern, is_duplicate
from isekai_oracle.motifs.loader import load_shipped_motifs

SHIPPED_ID = "dodge_then_strike"

DODGE_THEN_STRIKE: dict[str, Any] = {
    "id": SHIPPED_ID,
    "kind": "sequence",
    "window_ticks": 2000,
    "threshold": 12,
    "decay_half_life_s": 120,
    "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_turns": 1},
}

NOVEL: dict[str, Any] = {
    "id": "mined:strike_then_parry",
    "kind": "sequence",
    "window_ticks": 2000,
    "threshold": 6,
    "decay_half_life_s": 120,
    "pattern": {"steps": [{"verb": "strike"}, {"verb": "parry"}], "max_gap_turns": 1},
}


def _shipped() -> list[CompiledMotif]:
    return load_shipped_motifs()


class TestCanonicalPattern:
    def test_the_same_pattern_under_a_different_id_canonicalises_the_same(self) -> None:
        renamed = {**DODGE_THEN_STRIKE, "id": "mined:something_else"}

        assert canonical_pattern(compile_motif(renamed).motif) == canonical_pattern(
            compile_motif(DODGE_THEN_STRIKE).motif
        )

    def test_a_different_pattern_canonicalises_differently(self) -> None:
        assert canonical_pattern(compile_motif(NOVEL).motif) != canonical_pattern(
            compile_motif(DODGE_THEN_STRIKE).motif
        )

    def test_the_scoring_fields_are_not_part_of_the_pattern(self) -> None:
        """Threshold and decay are how hard a motif is to earn, not what it matches."""
        retuned = {**DODGE_THEN_STRIKE, "threshold": 99, "decay_half_life_s": 1}

        assert canonical_pattern(compile_motif(retuned).motif) == canonical_pattern(
            compile_motif(DODGE_THEN_STRIKE).motif
        )

    def test_two_kinds_with_the_same_verbs_are_not_the_same_pattern(self) -> None:
        social = {
            **NOVEL,
            "kind": "social",
            "pattern": {"steps": [{"verb": "strike"}, {"verb": "parry"}], "same_target": True, "max_gap_turns": 1},
        }

        assert canonical_pattern(compile_motif(social).motif) != canonical_pattern(compile_motif(NOVEL).motif)


class TestIsDuplicate:
    def test_an_id_colliding_with_a_shipped_motif_is_a_duplicate(self) -> None:
        candidate = compile_motif({**NOVEL, "id": SHIPPED_ID}).motif

        assert is_duplicate(candidate, existing=[compiled.motif for compiled in _shipped()])

    def test_an_id_colliding_with_an_active_mined_motif_is_a_duplicate(self) -> None:
        active = compile_motif(NOVEL).motif
        candidate = compile_motif({**NOVEL, "pattern": {**NOVEL["pattern"], "max_gap_turns": 2}}).motif

        assert is_duplicate(candidate, existing=[active])

    def test_a_new_id_over_a_shipped_pattern_is_a_duplicate(self) -> None:
        """The case an id check alone would miss: the same play, renamed."""
        candidate = compile_motif({**DODGE_THEN_STRIKE, "id": "mined:rolling_punish"}).motif

        assert is_duplicate(candidate, existing=[compiled.motif for compiled in _shipped()])

    def test_a_new_id_and_a_new_pattern_is_not_a_duplicate(self) -> None:
        candidate = compile_motif(NOVEL).motif

        assert not is_duplicate(candidate, existing=[compiled.motif for compiled in _shipped()])

    def test_an_empty_existing_set_never_duplicates(self) -> None:
        assert not is_duplicate(compile_motif(NOVEL).motif, existing=[])

    def test_only_the_offered_existing_set_gates(self) -> None:
        """A dropped mined motif is simply not offered, so its id is free to be reused.

        Which rows reach ``existing`` is the service's decision (active rows
        only); this pins that nothing else is consulted behind the caller's back.
        """
        candidate = compile_motif(NOVEL).motif

        assert not is_duplicate(candidate, existing=[])
        assert is_duplicate(candidate, existing=[candidate])
