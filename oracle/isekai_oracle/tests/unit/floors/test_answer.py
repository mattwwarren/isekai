"""The world's answer to a wipe, derived from the dead run's record (RFC 0013 A4, #802).

Proposal D-ANSWER and D-KILLS, not yet in ARCHITECTURE.md. ``floors.answer``
folds the record's ``weighted_kills`` across floors: the dominant killing verb,
opposed through the contract's opposition table, sized by its share of every
kill, and typed only when typed kills dominated. An answer nothing reinforces
decays one strength step per wipe and is dropped at zero; a fresh derivation
replaces it whole. Pure: every record here goes through the real fold
(``tests/helpers/run_records.py``), and nothing touches a model (D-LLM).
"""

from __future__ import annotations

import json
from collections.abc import Iterable

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.rotation import (
    ANSWER_STRENGTH_MAX,
    ANSWER_STRENGTH_MIN,
    Answer,
    Rotation,
    StoredRotation,
)
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord, VerbUsed
from isekai_oracle.floors.answer import (
    ANSWER_SHARE_FIRM,
    ANSWER_SHARE_STRONG,
    ANSWER_TYPE_DOMINANCE,
    SettledAnswer,
    decay_answer,
    derive_answer,
    next_answer,
)
from isekai_oracle.floors.rotation_moves import RefusalCode, StoredMoves, dump_moves, load_moves, validate_reply
from isekai_oracle.tests.helpers.opposition import doctored_load_schema
from isekai_oracle.tests.helpers.run_records import fold_facts, shaped, weighted_kill


def _record(*facts: Iterable[Fact]) -> RunRecord:
    return fold_facts(fact for group in facts for fact in group)


def _answer(verb: str = "strike", strength: int = 3, damage_type: str | None = None) -> Answer:
    document: dict[str, object] = {"op": "answer", "verb": verb, "attribute": "con", "strength": strength}
    if damage_type is not None:
        document["damage_type"] = damage_type
    return Answer.model_validate(document)


def _derived(record: RunRecord) -> Answer:
    derived = derive_answer(record)
    assert derived is not None
    return derived


CORE = _record(
    weighted_kill(1, Verb.STRIKE, "shock", overkill=2.5),
    weighted_kill(1, Verb.BLOCK, overkill=1.5),
)
"""Strike 2.5 of 4.0 (share 0.625, strength 2), typed shock 2.5 of 4.0 (0.625, typed)."""


class TestTheTuning:
    def test_the_thresholds_are_the_named_constants(self) -> None:
        assert (ANSWER_SHARE_FIRM, ANSWER_SHARE_STRONG, ANSWER_TYPE_DOMINANCE) == (0.5, 0.75, 0.5)

    def test_the_overkill_used_here_sits_below_the_folds_cap(self) -> None:
        """2.5 is stored as 2.5: the cap is the A3 fold's, and A4 never re-caps."""
        assert run_record.weighted_kills(CORE)[1]["verbs"] == {"block": 1.5, "strike": 2.5}


class TestTheDominantVerb:
    def test_verbs_are_summed_across_floors(self) -> None:
        record = _record(
            weighted_kill(1, Verb.PERSUADE, overkill=2.0),
            weighted_kill(2, Verb.STRIKE, overkill=1.5),
            weighted_kill(3, Verb.STRIKE, overkill=1.5),
        )

        assert _derived(record).verb is Verb.STRIKE

    def test_a_tie_breaks_by_verb_name_ascending(self) -> None:
        record = _record(weighted_kill(2, Verb.STRIKE, overkill=2.0), weighted_kill(1, Verb.BLOCK, overkill=2.0))

        assert _derived(record).verb is Verb.BLOCK

    def test_the_tie_break_does_not_depend_on_floor_or_fold_order(self) -> None:
        one = _record(weighted_kill(1, Verb.STRIKE, overkill=2.0), weighted_kill(2, Verb.BLOCK, overkill=2.0))
        other = _record(weighted_kill(2, Verb.BLOCK, overkill=2.0), weighted_kill(1, Verb.STRIKE, overkill=2.0))

        assert _derived(one) == _derived(other)
        assert _derived(one).verb is Verb.BLOCK

    def test_a_verb_key_outside_the_thirteen_is_skipped_never_raised_on(self) -> None:
        record = _record(weighted_kill(1, Verb.STRIKE, overkill=1.0))
        record["weighted_kills"]["1"]["verbs"]["fireball"] = 50.0

        derived = _derived(record)

        assert derived.verb is Verb.STRIKE
        assert derived.strength == ANSWER_STRENGTH_MAX

    def test_weights_are_compared_in_milli_units_so_float_noise_cannot_flip_a_tie(self) -> None:
        """1.1 + 2.2 is 3.3000000000000003 as floats; in milli-units it ties 3.3 exactly, and the name breaks it."""
        record = _record(
            weighted_kill(1, Verb.STRIKE, overkill=1.1),
            weighted_kill(2, Verb.STRIKE, overkill=2.2),
            weighted_kill(1, Verb.BLOCK, overkill=3.3),
        )

        assert 1.1 + 2.2 > 3.3
        assert _derived(record).verb is Verb.BLOCK


class TestShareToStrength:
    @pytest.mark.parametrize(
        ("facts", "strength"),
        [
            pytest.param(CORE, 2, id="strike-2.5-of-4.0-is-0.625"),
            pytest.param(
                _record(weighted_kill(1, Verb.STRIKE, overkill=3.0), weighted_kill(1, Verb.OBSERVE, overkill=1.0)),
                3,
                id="strike-3.0-of-4.0-is-exactly-0.75",
            ),
            pytest.param(
                _record(
                    weighted_kill(1, Verb.STRIKE, overkill=2.0),
                    weighted_kill(1, Verb.OBSERVE, overkill=1.0),
                    weighted_kill(1, Verb.SOOTHE, overkill=1.0),
                ),
                2,
                id="strike-2.0-of-4.0-is-exactly-0.5",
            ),
            pytest.param(
                _record(
                    weighted_kill(1, Verb.STRIKE, overkill=1.5),
                    weighted_kill(1, Verb.OBSERVE, overkill=1.0),
                    weighted_kill(1, Verb.SOOTHE, overkill=1.0),
                ),
                1,
                id="strike-1.5-of-3.5-is-about-0.43",
            ),
            pytest.param(_record(weighted_kill(1, Verb.STRIKE, overkill=1.0)), 3, id="one-verb-is-share-1.0"),
        ],
    )
    def test_the_dominant_share_sets_the_strength(self, facts: RunRecord, strength: int) -> None:
        derived = _derived(facts)

        assert derived.verb is Verb.STRIKE
        assert derived.strength == strength

    @pytest.mark.parametrize("top", range(1, 21))
    def test_every_share_gives_a_strength_inside_the_contracts_clamp(self, top: int) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, overkill=float(top) / 4),
            weighted_kill(1, Verb.OBSERVE, overkill=1.0),
            weighted_kill(1, Verb.SOOTHE, overkill=1.0),
            weighted_kill(1, Verb.PERSUADE, overkill=1.0),
        )

        derived = derive_answer(record)

        if derived is not None:
            assert ANSWER_STRENGTH_MIN <= derived.strength <= ANSWER_STRENGTH_MAX


class TestTheOpposingAttribute:
    @pytest.mark.parametrize("verb", [Verb.STRIKE, Verb.BLOCK, Verb.SPRINT])
    def test_a_str_governed_verb_is_opposed_by_con(self, verb: Verb) -> None:
        derived = _derived(_record(weighted_kill(1, verb, overkill=2.0)))

        assert derived.attribute == "con"
        assert derived.verb is verb

    @pytest.mark.parametrize("verb", [Verb.DODGE, Verb.OBSERVE, Verb.PERSUADE, Verb.DECEIVE])
    def test_a_verb_whose_governing_attributes_have_no_row_gives_no_answer(self, verb: Verb) -> None:
        assert derive_answer(_record(weighted_kill(1, verb, overkill=2.0))) is None

    def test_a_multi_governed_verb_uses_the_first_governing_attribute_with_a_row(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``deceive`` is governed by wis, then cha (``GOVERNING_VERBS``' order): wis has no row here, cha does."""
        monkeypatch.setattr(validate, "load_schema", doctored_load_schema({"str": "con", "cha": "lck"}))

        derived = _derived(_record(weighted_kill(1, Verb.DECEIVE, overkill=2.0)))

        assert derived.attribute == "lck"

    def test_with_both_governing_attributes_tabled_the_first_wins(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(validate, "load_schema", doctored_load_schema({"wis": "dex", "cha": "lck"}))

        assert _derived(_record(weighted_kill(1, Verb.DECEIVE, overkill=2.0))).attribute == "dex"

    def test_the_attribute_is_read_from_the_contract_not_restated(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(validate, "load_schema", doctored_load_schema({"str": "wis"}))

        assert _derived(CORE).attribute == "wis"


class TestTheDamageType:
    def test_a_dominant_type_is_carried(self) -> None:
        assert _derived(CORE).damage_type is DamageType.SHOCK

    def test_spread_types_carry_none(self) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, "heat", overkill=1.0),
            weighted_kill(1, Verb.STRIKE, "chill", overkill=1.0),
            weighted_kill(1, Verb.STRIKE, "shock", overkill=1.0),
            weighted_kill(1, Verb.STRIKE, overkill=1.0),
        )

        assert _derived(record).damage_type is None

    def test_dominant_untyped_kills_carry_none(self) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, "heat", overkill=1.0), weighted_kill(1, Verb.STRIKE, overkill=3.0)
        )

        assert _derived(record).damage_type is None

    def test_exactly_the_dominance_threshold_is_typed(self) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, "chill", overkill=2.0), weighted_kill(1, Verb.BLOCK, overkill=2.0)
        )

        assert _derived(record).damage_type is DamageType.CHILL

    def test_a_type_that_does_not_dominate_is_absent_from_the_dump_never_null(self) -> None:
        dumped = _derived(_record(weighted_kill(1, Verb.STRIKE, overkill=2.0))).model_dump(mode="json")

        assert dumped == {"op": "answer", "verb": "strike", "attribute": "con", "strength": 3}
        assert "damage_type" not in dumped

    def test_a_type_key_outside_the_vocabulary_is_ignored(self) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, "heat", overkill=2.0), weighted_kill(1, Verb.BLOCK, overkill=2.0)
        )
        record["weighted_kills"]["1"]["types"]["plasma"] = 4.0

        assert _derived(record).damage_type is DamageType.HEAT

    def test_a_type_tie_breaks_by_name_ascending(self) -> None:
        record = _record(
            weighted_kill(1, Verb.STRIKE, "shock", overkill=2.0), weighted_kill(2, Verb.STRIKE, "heat", overkill=2.0)
        )

        assert _derived(record).damage_type is DamageType.HEAT


class TestNoKills:
    @pytest.mark.parametrize(
        "record",
        [
            pytest.param(run_record.empty_record(), id="empty"),
            pytest.param(fold_facts([VerbUsed(floor=2, verb=Verb.PERSUADE, break_state=None)]), id="only-floors"),
            pytest.param(fold_facts(shaped(2, "heat")), id="only-shaped"),
        ],
    )
    def test_a_record_with_no_kills_derives_no_answer(self, record: RunRecord) -> None:
        assert derive_answer(record) is None


class TestDecay:
    def test_an_unreinforced_answer_loses_one_step_per_wipe_and_drops_at_zero(self) -> None:
        empty = run_record.empty_record()

        second = next_answer(empty, _answer(strength=3))
        assert second is not None
        third = next_answer(empty, second.answer)
        assert third is not None

        assert (second.answer.strength, third.answer.strength) == (2, 1)
        assert (second.carried, third.carried) == (True, True)
        assert next_answer(empty, third.answer) is None

    def test_decay_keeps_the_whole_move_and_lowers_only_the_strength(self) -> None:
        decayed = decay_answer(_answer(strength=3, damage_type="shock"))

        assert decayed == _answer(strength=2, damage_type="shock")

    def test_decay_of_an_untyped_answer_stays_untyped_in_the_dump(self) -> None:
        decayed = decay_answer(_answer(strength=2))

        assert decayed is not None
        assert decayed.model_dump(mode="json") == {"op": "answer", "verb": "strike", "attribute": "con", "strength": 1}

    def test_decay_below_the_minimum_is_dropped(self) -> None:
        assert decay_answer(_answer(strength=ANSWER_STRENGTH_MIN)) is None

    def test_a_fresh_derivation_drops_a_carried_damage_type(self) -> None:
        settled = next_answer(_record(weighted_kill(1, Verb.STRIKE, overkill=2.0)), _answer(damage_type="shock"))

        assert settled == SettledAnswer(answer=_answer(strength=3), carried=False)
        assert settled is not None
        assert "damage_type" not in settled.answer.model_dump(mode="json")

    def test_a_fresh_derivation_with_another_verb_and_type_replaces_the_answer_whole(self) -> None:
        fresh = _record(
            weighted_kill(1, Verb.BLOCK, "heat", overkill=3.0), weighted_kill(1, Verb.OBSERVE, overkill=1.0)
        )

        settled = next_answer(fresh, _answer(damage_type="shock"))

        assert settled == SettledAnswer(answer=_answer("block", 3, "heat"), carried=False)

    def test_a_fresh_derivation_of_the_same_verb_takes_its_own_strength_not_the_max(self) -> None:
        fresh = _record(weighted_kill(1, Verb.STRIKE, overkill=3.0), weighted_kill(1, Verb.PERSUADE, overkill=2.0))

        settled = next_answer(fresh, _answer(strength=3))

        assert settled == SettledAnswer(answer=_answer(strength=2), carried=False)

    def test_kills_with_no_derivable_opposition_carry_the_decayed_previous(self) -> None:
        settled = next_answer(
            _record(weighted_kill(1, Verb.DODGE, overkill=4.0)), _answer(strength=3, damage_type="heat")
        )

        assert settled == SettledAnswer(answer=_answer(strength=2, damage_type="heat"), carried=True)

    def test_no_readable_record_decays_the_previous(self) -> None:
        assert next_answer(None, _answer(strength=2)) == SettledAnswer(answer=_answer(strength=1), carried=True)

    def test_nothing_to_derive_or_carry_is_none(self) -> None:
        assert next_answer(None, None) is None
        assert next_answer(run_record.empty_record(), None) is None

    def test_a_fresh_derivation_with_no_previous_is_not_carried(self) -> None:
        assert next_answer(CORE, None) == SettledAnswer(answer=_answer(strength=2, damage_type="shock"), carried=False)


GOLDEN = json.loads('{"op": "answer", "verb": "strike", "attribute": "con", "strength": 2, "damage_type": "shock"}')
"""``CORE``'s answer as stored: an inline recorded-style vector, not a capture (the derivation is the oracle's own)."""


class TestTheProducedAnswerIsTheContracts:
    @pytest.mark.parametrize(
        "derived",
        [
            pytest.param(_derived(CORE), id="typed"),
            pytest.param(_derived(_record(weighted_kill(1, Verb.STRIKE, overkill=2.0))), id="untyped"),
        ],
    )
    def test_both_validators_accept_it_and_the_offered_grammar_refuses_it(self, derived: Answer) -> None:
        document: JsonValue = {"moves": [derived.model_dump(mode="json")]}

        check = validate.check_document("rotation", document)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail
        assert StoredRotation.model_validate(document).moves == [derived]
        with pytest.raises(ValidationError):
            Rotation.model_validate(document)
        verdict = validate_reply(json.dumps(document), lineages={})
        assert [refusal.code for refusal in verdict.refusals] == [RefusalCode.OP_OUTSIDE_ENUM]

    def test_the_core_answer_matches_its_golden_vector(self) -> None:
        assert _derived(CORE).model_dump(mode="json") == GOLDEN

    @pytest.mark.parametrize("damage_type", [None, "shock"], ids=["untyped", "typed"])
    def test_a_stored_answer_reads_back_through_the_codec(self, damage_type: str | None) -> None:
        derived = _answer(strength=2, damage_type=damage_type)

        stored = dump_moves(1, [derived])

        assert load_moves(stored) == StoredMoves(rotation=1, moves=[derived])
        assert ("damage_type" in json.loads(stored)["moves"][0]) is (damage_type is not None)
