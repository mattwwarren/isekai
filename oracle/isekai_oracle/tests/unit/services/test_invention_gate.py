"""The once-per-(source, kind) log of a withheld invention (#869), DB-free.

``invention_gate`` owns the dedupe state the crossing, evolution and teaching
gates share; the integration suites pin that each gate calls it, and this one
pins what it logs and when it stays quiet.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator

import pytest

from isekai_oracle.services import invention_gate
from isekai_oracle.tests.helpers.invention_actors import WITHHELD_KINDS
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text

SOURCES = (invention_gate.SOURCE_CROSSING, invention_gate.SOURCE_EVOLUTION, invention_gate.SOURCE_TEACHING)


@pytest.fixture(autouse=True)
def fresh_gate_log() -> Iterator[None]:
    """The dedupe set is process-lifetime; each case starts and leaves it empty."""
    invention_gate.reset()
    yield
    invention_gate.reset()


def _gated(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, invention_gate.INVENTION_GATED)


class TestLogWithheldOnce:
    def test_the_first_sight_of_a_source_and_kind_logs_one_info_record(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:room:1:0:0", "m", 7.5)

        [record] = _gated(records)
        assert record.levelno == logging.INFO
        assert logged_extra_fields(record) == {"source", "actor", "motif_id", "score", "actor_kind", "reason"}
        assert logged_text(record, "source") == invention_gate.SOURCE_CROSSING
        assert logged_text(record, "actor") == "enemy:room:1:0:0"
        assert logged_text(record, "motif_id") == "m"
        assert record.__dict__["score"] == 7.5
        assert logged_text(record, "actor_kind") == "enemy"
        assert logged_text(record, "reason") == invention_gate.REASON_ACTOR_KIND

    def test_a_repeat_or_another_actor_of_the_same_pair_logs_nothing(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:a", "m", 1.0)
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:a", "m", 1.0)
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:b", "n", 2.0)

        [record] = _gated(records)
        assert logged_text(record, "actor") == "enemy:a"

    def test_another_kind_or_another_source_logs_again(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:a", "m", 1.0)
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "npc", "npc:a", "m", 1.0)
            invention_gate.log_withheld_once(invention_gate.SOURCE_EVOLUTION, "enemy", "enemy:a", "m")

        assert [(logged_text(r, "source"), logged_text(r, "actor_kind")) for r in _gated(records)] == [
            (invention_gate.SOURCE_CROSSING, "enemy"),
            (invention_gate.SOURCE_CROSSING, "npc"),
            (invention_gate.SOURCE_EVOLUTION, "enemy"),
        ]

    def test_every_kind_logs_once_per_source_and_no_more(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for source in SOURCES:
                for kind in WITHHELD_KINDS:
                    invention_gate.log_withheld_once(source, kind, f"{kind}:x", None)
            invention_gate.log_withheld_once(invention_gate.SOURCE_TEACHING, WITHHELD_KINDS[0], "again", None)

        gated = _gated(records)
        assert len(gated) == len(SOURCES) * len(WITHHELD_KINDS) == 15
        assert {(logged_text(r, "source"), logged_text(r, "actor_kind")) for r in gated} == {
            (source, kind) for source in SOURCES for kind in WITHHELD_KINDS
        }

    def test_the_offer_source_logs_once_per_kind_across_six_kinds_and_re_arms_on_reset(self) -> None:
        """The offer withholds the boss too (#879), so its set is the five invention kinds plus ``boss``."""
        kinds = (*WITHHELD_KINDS, "boss")
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            for kind in kinds:
                invention_gate.log_withheld_once(invention_gate.SOURCE_OFFER, kind, f"{kind}:x", None)
                invention_gate.log_withheld_once(invention_gate.SOURCE_OFFER, kind, f"{kind}:y", None)
            invention_gate.reset()
            invention_gate.log_withheld_once(invention_gate.SOURCE_OFFER, "boss", "enemy:boss", None)

        gated = _gated(records)
        assert invention_gate.SOURCE_OFFER == "offer"
        assert len(gated) == len(kinds) + 1 == 7
        assert {logged_text(r, "source") for r in gated} == {invention_gate.SOURCE_OFFER}
        assert [logged_text(r, "actor_kind") for r in gated[:-1]] == list(kinds)

    def test_reset_re_arms_every_pair(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:a", "m", 1.0)
            invention_gate.reset()
            invention_gate.log_withheld_once(invention_gate.SOURCE_CROSSING, "enemy", "enemy:a", "m", 1.0)

        assert len(_gated(records)) == 2

    def test_an_evolution_carries_no_score_and_a_teaching_no_motif_either(self) -> None:
        with capture_logs(invention_gate.LOGGER, logging.INFO) as records:
            invention_gate.log_withheld_once(invention_gate.SOURCE_EVOLUTION, "npc", "npc:a", "dodge_then_strike")
            invention_gate.log_withheld_once(invention_gate.SOURCE_TEACHING, "npc", "npc:a", None)

        evolution, teaching = _gated(records)
        assert logged_text(evolution, "motif_id") == "dodge_then_strike"
        assert evolution.__dict__["score"] is None
        assert teaching.__dict__["motif_id"] is None
        assert teaching.__dict__["score"] is None
