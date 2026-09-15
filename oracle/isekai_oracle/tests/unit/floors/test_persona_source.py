"""``RecordedPersonaSource`` is the only ``PersonaSource`` A7 ships.

No test may reach a live model (D-LLM), and A7 deliberately builds no live
client at all -- that lands in A5 (job table) and C2 (provenance logging).
"""

from __future__ import annotations

import json

import pytest

from isekai_oracle.floors import persona_source as persona_source_module
from isekai_oracle.floors.persona_source import PersonaFlavor, RecordedPersonaSource

FLAVOR = PersonaFlavor(floor=3, room_kind="chamber", archetype="lamplighter", rumor_hints=())
OTHER_FLAVOR = PersonaFlavor(floor=19, room_kind="checkpoint", archetype="ledger-keeper", rumor_hints=("a rumor",))


@pytest.fixture
def source() -> RecordedPersonaSource:
    return RecordedPersonaSource()


@pytest.mark.parametrize("count", [1, 3, 5])
def test_returns_exactly_the_requested_number_of_personas(source: RecordedPersonaSource, count: int) -> None:
    assert len(source.personas(seed=7, count=count, flavor=FLAVOR)) == count


def test_the_same_seed_and_count_return_the_same_personas(source: RecordedPersonaSource) -> None:
    assert source.personas(seed=7, count=3, flavor=FLAVOR) == source.personas(seed=7, count=3, flavor=FLAVOR)


def test_a_different_seed_returns_a_different_order(source: RecordedPersonaSource) -> None:
    assert source.personas(seed=7, count=4, flavor=FLAVOR) != source.personas(seed=8, count=4, flavor=FLAVOR)


def test_flavor_changes_selection_deterministically(source: RecordedPersonaSource) -> None:
    """The recorded source folds ``flavor.floor``/``flavor.room_kind`` into its
    selection seed: two calls with the same seed but different flavors pick a
    different order, and the same seed+flavor pair repeats exactly.
    """
    assert source.personas(seed=7, count=3, flavor=FLAVOR) != source.personas(seed=7, count=3, flavor=OTHER_FLAVOR)
    assert source.personas(seed=7, count=3, flavor=FLAVOR) == source.personas(seed=7, count=3, flavor=FLAVOR)


def test_every_persona_is_non_empty_and_within_the_contract_bound(source: RecordedPersonaSource) -> None:
    personas = source.personas(seed=11, count=5, flavor=FLAVOR)

    assert all(text.strip() for text in personas)
    assert all(len(text) <= RecordedPersonaSource.TEXT_MAX_LEN for text in personas)


def test_the_fixture_declares_its_provenance_and_never_leaks_it(source: RecordedPersonaSource) -> None:
    """D-LLM: the fixture says where it came from, and that record never becomes a persona."""
    raw = json.loads(RecordedPersonaSource.DEFAULT_PATH.read_text())

    provenance = raw["_provenance"]
    assert isinstance(provenance, dict)
    assert provenance["source"].startswith("prompt-file:")
    served = source.personas(seed=1, count=12, flavor=FLAVOR)
    assert not any(str(value) in served for value in provenance.values())


def test_never_calls_the_process_randomized_builtin_hash(
    source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
) -> None:
    """``hash(str)`` is salted per-process (``PYTHONHASHSEED``); the fixture's
    selection must be stable across runs, so it uses ``zlib.crc32`` instead.
    Neither existing determinism test can tell the two apart within a single
    pytest process, where ``hash(str)`` happens to be stable for the run --
    this one makes the dependency unmistakable by breaking ``hash`` itself.
    """

    def _raise(_: object) -> int:
        msg = "hash() must not be called by RecordedPersonaSource.personas"
        raise AssertionError(msg)

    monkeypatch.setattr(persona_source_module, "hash", _raise, raising=False)

    assert source.personas(seed=7, count=3, flavor=FLAVOR)


def test_more_personas_than_the_fixture_holds_are_served_by_cycling(source: RecordedPersonaSource) -> None:
    raw = json.loads(RecordedPersonaSource.DEFAULT_PATH.read_text())
    captured = json.loads(raw["response"])["personas"]
    oversubscribed = len(captured) + 2

    served = source.personas(seed=3, count=oversubscribed, flavor=FLAVOR)

    assert len(served) == oversubscribed
    assert set(served) == set(captured)


def test_the_fixture_is_a_real_capture_and_every_persona_fits_the_contract() -> None:
    """The file is the model's own reply, so its shape is evidence, not authorship."""
    document = json.loads(RecordedPersonaSource.DEFAULT_PATH.read_text())
    assert isinstance(document["_provenance"], dict)
    assert document["model"] == "qwen3.8-27b@q3_k_xl"
    texts = json.loads(document["response"])["personas"]
    assert len(texts) == 12
    assert all(0 < len(text) <= RecordedPersonaSource.TEXT_MAX_LEN for text in texts)
    assert "<think>" not in document["response"]
