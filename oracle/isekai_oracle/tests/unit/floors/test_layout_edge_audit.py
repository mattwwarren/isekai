"""The room-graph edge audit over the oracle's generator (#864).

The shared vectors in ``contract/fixtures/floor_openings/`` hold the predicate
to the game's twin (``game/tests/test_floor_openings.gd``): the same codes, the
same strings. The two generators cannot draw equal graphs, so the oracle side
also sweeps its own generator here, over every rotation's seed, and the game
side sweeps its mirror.

A ``02`` document marked ``current output`` or ``post-fix output`` must still be
exactly what ``generate_layout`` plus ``room_size`` emits; on a mismatch the
expected JSON is printed, which is how the file is regenerated.
"""

from __future__ import annotations

import json
from typing import Any

import pytest

from isekai_oracle.floors import layout, seed_for_rotation
from isekai_oracle.tests.helpers.floor_edges import (
    EDGE_AUDIT_FILE,
    EMBEDDING_REGRESSIONS_FILE,
    FLOOR_OPENINGS_DIR,
    edge_offenders,
    load_vectors,
)

SWEEP_ROTATIONS = 4
SWEEP_FLOORS = 60
SWEEP_SEEDS = 100
"""4 x 60 x 100 = 24,000 floors, pure graph: a few seconds, so not behind ``slow``."""

SWEEP_REPORTED = 20
REGENERATED_STATES = ("current output", "post-fix output")


def _edge_cases() -> list[dict[str, Any]]:
    cases: list[dict[str, Any]] = load_vectors(EDGE_AUDIT_FILE)["cases"]
    return cases


def _embedding_cases() -> list[dict[str, Any]]:
    cases: list[dict[str, Any]] = load_vectors(EMBEDDING_REGRESSIONS_FILE)["cases"]
    return cases


def _room_ids(case: dict[str, Any]) -> list[str]:
    return [str(room["id"]) for room in case["rooms"]]


def _generated(floor: int, seed: int) -> dict[str, Any]:
    """``generate_layout``'s graph as a ``02`` case holds it: rooms with real sizes and kinds, edges as listed."""
    graph = layout.generate_layout(floor, seed)
    return {
        "rooms": [{"id": room.id, "w": room.w, "h": room.h, "kind": room.kind.value} for room in graph.rooms],
        "edges": [list(edge) for edge in graph.edges],
    }


def test_directory_holds_exactly_the_two_files() -> None:
    names = sorted(path.name for path in FLOOR_OPENINGS_DIR.iterdir())

    assert names == [EDGE_AUDIT_FILE, EMBEDDING_REGRESSIONS_FILE]


@pytest.mark.parametrize("case", _edge_cases(), ids=lambda case: str(case["id"]))
def test_an_edge_audit_vector_reports_exactly_its_offenders(case: dict[str, Any]) -> None:
    assert edge_offenders(case["rooms"], case["edges"]) == case["offenders"]


@pytest.mark.parametrize("case", _embedding_cases(), ids=lambda case: str(case["id"]))
def test_an_embedding_regression_reports_exactly_its_edge_offenders(case: dict[str, Any]) -> None:
    assert edge_offenders(_room_ids(case), case["edges"]) == case["edge_offenders"]


@pytest.mark.parametrize(
    "case",
    [case for case in _embedding_cases() if case["provenance"]["state"] in REGENERATED_STATES],
    ids=lambda case: str(case["id"]),
)
def test_an_embedding_regression_is_still_what_the_generator_emits(case: dict[str, Any]) -> None:
    provenance = case["provenance"]
    assert provenance["generator"] == "oracle"
    seed = seed_for_rotation(int(provenance["seed"]), int(provenance["rotation"]))
    expected = _generated(int(provenance["floor"]), seed)

    actual = {"rooms": case["rooms"], "edges": case["edges"]}
    assert actual == expected, f"{case['id']} drifted from the generator. Expected:\n{json.dumps(expected)}"


def test_no_generated_floor_breaks_the_room_graph_contract() -> None:
    """The class-A red test: every rotation's floors 0..59 over 100 seeds, audited whole."""
    offending_floors = 0
    reported: list[str] = []
    for rotation in range(SWEEP_ROTATIONS):
        for floor in range(SWEEP_FLOORS):
            for world_seed in range(SWEEP_SEEDS):
                seed = seed_for_rotation(world_seed, rotation)
                graph = layout.generate_layout(floor, seed)
                offenders = edge_offenders([room.id for room in graph.rooms], graph.edges)
                if not offenders:
                    continue
                offending_floors += 1
                for offender in offenders:
                    if len(reported) < SWEEP_REPORTED:
                        reported.append(_sweep_line(floor, seed, rotation, offender))

    total = SWEEP_ROTATIONS * SWEEP_FLOORS * SWEEP_SEEDS
    assert offending_floors == 0, f"{offending_floors} of {total} floors offend; first:\n" + "\n".join(reported)


def _sweep_line(floor: int, seed: int, rotation: int, offender: str) -> str:
    code, subject = offender.split("@", 1)
    where = "edge=({})".format(",".join(subject.split(">"))) if ">" in subject else f"room={subject}"
    return f"oracle floor={floor} seed={seed} rotation={rotation} {where} code={code}"
