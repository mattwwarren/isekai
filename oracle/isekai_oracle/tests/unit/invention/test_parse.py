"""Reading a skill document out of whatever prose the model wrapped it in.

Five fields are the oracle's own facts -- a unique id, the motif that fired,
the events that earned it, the prompt that produced it -- so the parser
overwrites them rather than trusting a model that has no way to know them.
"""

from __future__ import annotations

import json

import pytest

from isekai_oracle.invention.parse import parse_skill_document, strip_wrapper
from isekai_oracle.tests.helpers.effects import make_skill_doc

MOTIF_ID = "dodge_then_strike"
EVENT_IDS = ("event:7", "event:8")
PROMPT_HASH = "abc123def4567890"


def _wrapped(document: dict[str, object]) -> str:
    return f"Sure, here you go:\n```json\n{json.dumps(document)}\n```\nHope that helps!"


class TestStripWrapper:
    def test_it_removes_leading_prose_and_a_fenced_block(self) -> None:
        assert strip_wrapper('Sure:\n```json\n{"a": 1}\n```') == '{"a": 1}'

    def test_it_handles_an_unlabelled_fence(self) -> None:
        assert strip_wrapper('Here:\n```\n{"a": 1}\n```') == '{"a": 1}'

    def test_it_handles_bare_prose_around_an_object(self) -> None:
        assert strip_wrapper('Certainly! {"a": 1} -- let me know.') == '{"a": 1}'

    def test_a_bare_object_passes_through(self) -> None:
        assert strip_wrapper('{"a": 1}') == '{"a": 1}'

    def test_text_with_no_object_at_all_is_refused(self) -> None:
        with pytest.raises(ValueError, match="no JSON object"):
            strip_wrapper("I would rather not.")


class TestParseSkillDocument:
    def test_it_parses_a_prose_wrapped_document(self) -> None:
        document = parse_skill_document(
            _wrapped(make_skill_doc(name="Answering Step")),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
        )

        assert document["name"] == "Answering Step"

    def test_it_overwrites_every_pipeline_owned_field(self) -> None:
        model_authored = make_skill_doc(
            id="skill:the-model-picked-this",
            trigger="whatever-it-felt-like",
            lineage=["skill:invented-ancestor"],
            provenance={"motif_id": "wrong", "event_ids": ["event:0"], "prompt_hash": "0" * 16},
            proficiency=99.0,
        )

        document = parse_skill_document(
            _wrapped(model_authored),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
        )

        assert document["id"] != "skill:the-model-picked-this"
        assert str(document["id"]).startswith("skill:")
        assert document["trigger"] == MOTIF_ID
        assert document["lineage"] == []
        assert document["provenance"] == {
            "motif_id": MOTIF_ID,
            "event_ids": list(EVENT_IDS),
            "prompt_hash": PROMPT_HASH,
        }
        assert document["proficiency"] == 0.0

    def test_two_parses_of_one_response_get_two_ids(self) -> None:
        raw = _wrapped(make_skill_doc())
        kwargs = {"motif_id": MOTIF_ID, "event_ids": EVENT_IDS, "prompt_hash": PROMPT_HASH}

        first = parse_skill_document(raw, **kwargs)  # type: ignore[arg-type]
        second = parse_skill_document(raw, **kwargs)  # type: ignore[arg-type]

        assert first["id"] != second["id"]

    def test_a_reply_with_no_object_in_it_is_refused(self) -> None:
        with pytest.raises(ValueError, match="no JSON object"):
            parse_skill_document("[1, 2, 3]", motif_id=MOTIF_ID, event_ids=EVENT_IDS, prompt_hash=PROMPT_HASH)

    def test_a_broken_object_is_refused(self) -> None:
        with pytest.raises(json.JSONDecodeError):
            parse_skill_document('{"name": }', motif_id=MOTIF_ID, event_ids=EVENT_IDS, prompt_hash=PROMPT_HASH)


class TestLineage:
    """A6 evolves a skill from a parent, so the lineage the parser writes is no longer always empty."""

    def test_an_omitted_lineage_still_defaults_to_empty(self) -> None:
        document = parse_skill_document(
            _wrapped(make_skill_doc()),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
        )

        assert document["lineage"] == []

    def test_a_supplied_lineage_is_written_through(self) -> None:
        document = parse_skill_document(
            _wrapped(make_skill_doc()),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
            lineage=("skill:grandparent", "skill:parent"),
        )

        assert document["lineage"] == ["skill:grandparent", "skill:parent"]

    def test_a_supplied_lineage_still_overwrites_the_models_own(self) -> None:
        model_authored = make_skill_doc(lineage=["skill:invented-ancestor"])

        document = parse_skill_document(
            _wrapped(model_authored),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
            lineage=("skill:parent",),
        )

        assert document["lineage"] == ["skill:parent"]


TEACHER_PERSONA_ID = "persona:3:1"


class TestTaughtBy:
    """C4: a skill a broken NPC taught names that NPC, and one nobody taught names nobody."""

    def test_it_records_the_teacher_on_the_provenance(self) -> None:
        document = parse_skill_document(
            _wrapped(make_skill_doc()),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
            taught_by=TEACHER_PERSONA_ID,
        )

        assert document["provenance"] == {
            "motif_id": MOTIF_ID,
            "event_ids": list(EVENT_IDS),
            "prompt_hash": PROMPT_HASH,
            "taught_by": TEACHER_PERSONA_ID,
        }

    def test_omitting_it_leaves_the_key_absent(self) -> None:
        """Backward compatible: every existing capture's provenance has exactly three keys."""
        document = parse_skill_document(
            _wrapped(make_skill_doc()),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
        )

        assert document["provenance"] == {
            "motif_id": MOTIF_ID,
            "event_ids": list(EVENT_IDS),
            "prompt_hash": PROMPT_HASH,
        }

    def test_a_model_authored_teacher_is_overwritten_like_every_other_provenance_field(self) -> None:
        model_authored = make_skill_doc(
            provenance={"motif_id": "wrong", "event_ids": ["event:0"], "prompt_hash": "0" * 16}
        )

        document = parse_skill_document(
            _wrapped(model_authored),
            motif_id=MOTIF_ID,
            event_ids=EVENT_IDS,
            prompt_hash=PROMPT_HASH,
            taught_by=TEACHER_PERSONA_ID,
        )

        assert document["provenance"] == {
            "motif_id": MOTIF_ID,
            "event_ids": list(EVENT_IDS),
            "prompt_hash": PROMPT_HASH,
            "taught_by": TEACHER_PERSONA_ID,
        }
