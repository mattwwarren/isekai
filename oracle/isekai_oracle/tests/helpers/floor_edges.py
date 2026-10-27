"""The room-graph edge audit both sides of the floor contract run (#864).

``edge_offenders`` is the oracle half of a predicate the game's
``FloorFixtures.edge_offenders`` (``game/tests/floor_fixtures.gd``) implements
with the same codes, check order and strings; the two are held together by the
shared vectors in ``contract/fixtures/floor_openings/`` (``contract/README.md``,
"Floor opening vectors"). The generators cannot draw equal graphs -- Python's
``random`` is not bit-portable -- so parity is the same predicate and the same
offender strings, not the same floors.

Each offender is ``code@subject``: an edge's subject is ``a>b`` as listed, a
room's is its id. Per edge the checks run unknown room, self loop, tree prefix
(the first ``rooms - 1`` edges only) and duplicate, and an edge flagged by one is
not flagged again. ``room_unreachable`` comes last, in room order.

``reachable`` replaces ``test_layout``'s private BFS, so reachability has one
implementation in the tests rather than two.
"""

from __future__ import annotations

import json
from collections import deque
from collections.abc import Iterable, Sequence
from typing import Any

from isekai_oracle.contract import validate

FLOOR_OPENINGS_DIR = validate.FIXTURE_DIR / "floor_openings"
EDGE_AUDIT_FILE = "01_edge_audit.json"
EMBEDDING_REGRESSIONS_FILE = "02_embedding_regressions.json"

EDGE_SELF_LOOP = "edge_self_loop"
EDGE_UNKNOWN_ROOM = "edge_unknown_room"
TREE_PREFIX_NOT_PARENT_FIRST = "tree_prefix_not_parent_first"
EDGE_DUPLICATE = "edge_duplicate"
ROOM_UNREACHABLE = "room_unreachable"


def reachable(entry: str, edges: Iterable[Sequence[str]]) -> set[str]:
    """Every room a breadth-first walk from ``entry`` over ``edges`` arrives at, ``entry`` included."""
    adjacency: dict[str, list[str]] = {}
    for left, right in edges:
        adjacency.setdefault(left, []).append(right)
        adjacency.setdefault(right, []).append(left)
    seen = {entry}
    queue = deque([entry])
    while queue:
        for neighbour in adjacency.get(queue.popleft(), []):
            if neighbour not in seen:
                seen.add(neighbour)
                queue.append(neighbour)
    return seen


def edge_offenders(room_ids: Sequence[str], edges: Sequence[Sequence[str]]) -> list[str]:
    """Every way ``edges`` breaks the room-graph contract over ``room_ids``, in document order.

    The tree prefix rule is the oracle's own construction: edge ``k`` below
    ``rooms - 1`` is ``(parent, rooms[k + 1])`` with the parent already among
    ``rooms[0..k]``, which is what ``FloorBuilder._place_tree_edges`` relies
    on to rebuild the spanning tree in one pass. A duplicate is an unordered
    pair already listed, the tree prefix included: ``frozenset`` rather than a
    sorted tuple, since a string sort is not the generator's index order.
    """
    seen: set[frozenset[str]] = set()
    offenders: list[str] = []
    for index, edge in enumerate(edges):
        left, right = str(edge[0]), str(edge[1])
        pair = frozenset((left, right))
        code = _edge_code(index, (left, right), room_ids, repeated=pair in seen)
        seen.add(pair)
        if code is not None:
            offenders.append(f"{code}@{left}>{right}")
    if room_ids:
        visited = reachable(room_ids[0], [(str(edge[0]), str(edge[1])) for edge in edges])
        offenders.extend(f"{ROOM_UNREACHABLE}@{room_id}" for room_id in room_ids if room_id not in visited)
    return offenders


def _edge_code(index: int, edge: tuple[str, str], room_ids: Sequence[str], *, repeated: bool) -> str | None:
    left, right = edge
    if left not in room_ids or right not in room_ids:
        return EDGE_UNKNOWN_ROOM
    if left == right:
        return EDGE_SELF_LOOP
    if index < len(room_ids) - 1 and (right != room_ids[index + 1] or left not in room_ids[: index + 1]):
        return TREE_PREFIX_NOT_PARENT_FIRST
    if repeated:
        return EDGE_DUPLICATE
    return None


def load_vectors(file_name: str) -> dict[str, Any]:
    """One file of ``contract/fixtures/floor_openings/``, parsed."""
    loaded: dict[str, Any] = json.loads((FLOOR_OPENINGS_DIR / file_name).read_text(encoding="utf-8"))
    return loaded
