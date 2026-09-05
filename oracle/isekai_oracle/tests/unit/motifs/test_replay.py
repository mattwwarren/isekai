"""Replaying a recorded stream against the shipped motifs is deterministic (D-TEST)."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs import replay

FIXTURE_DIR = Path(__file__).resolve().parents[2] / "fixtures" / "motif_replay"


def _events() -> list[Event]:
    raw: list[dict[str, Any]] = json.loads((FIXTURE_DIR / "events.json").read_text())
    return [Event.model_validate(doc) for doc in raw]


def _expected() -> list[dict[str, Any]]:
    expected: list[dict[str, Any]] = json.loads((FIXTURE_DIR / "expected_crossings.json").read_text())
    return expected


def test_replay_reproduces_the_pinned_crossings() -> None:
    crossings = replay(_events())
    expected = _expected()

    assert len(crossings) == len(expected)
    for actual, want in zip(crossings, expected, strict=True):
        assert actual.actor == want["actor"]
        assert actual.motif_id == want["motif_id"]
        assert actual.difficulty_tier == want["difficulty_tier"]
        assert actual.event_ids == tuple(want["event_ids"])
        assert actual.score == pytest.approx(want["score"])


def test_replay_is_identical_across_runs() -> None:
    events = _events()

    assert replay(events) == replay(events)


def test_replay_sorts_the_stream_before_folding() -> None:
    events = _events()

    assert replay(list(reversed(events))) == replay(events)


def test_replay_accepts_an_explicit_motif_set() -> None:
    assert replay(_events(), motifs=[]) == []
