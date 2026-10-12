"""Judge the rotation grammar's moves, store them, and say what they mean for one floor (RFC 0010 A5).

The grammar is the contract's (``contract.rotation``): a reply is
``{"moves": [...]}`` of ``roster_mix`` and ``add_standing``. This module adds
what the contract leaves out on purpose -- the budget of ``MOVE_BUDGET`` moves
per rotation, and that an ``add_standing`` names somebody the previous run's
record shows killed on the move's own floor -- and refuses a reply whole, as
``skills.validator`` refuses a skill: one bad move and none of them land. RFC
0010 D-GROW (proposed; ARCHITECTURE.md entry pending #538).

Pure: no I/O, and it imports no service. Its one import outside ``floors/``
and the contract is ``invention.parse.strip_wrapper``, a leaf, so a fenced or
prose-wrapped reply is read the way every other model reply is.

Two readers share one recheck. ``validate_reply`` judges a model reply when
the rotation job gets it; ``check_moves`` judges moves already stored, when a
floor of the rotation is generated (``floors.service``), so a stored value
that never passed this module's checks -- one written by hand, or over the
budget -- is refused there too, and fails closed.
"""

from __future__ import annotations

import enum
import json
import logging
from collections.abc import Mapping, Sequence
from dataclasses import dataclass

import pydantic
from pydantic import BaseModel, ConfigDict
from pydantic_core import ErrorDetails

from isekai_oracle.contract.rotation import ROSTER_SHIFT_LIMIT, AddStanding, RosterMix, Rotation, RotationMove
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import RunRecord
from isekai_oracle.invention.parse import strip_wrapper

LOGGER = logging.getLogger(__name__)

MOVE_BUDGET = 2
"""How many moves one rotation may carry. A budget, not the contract's shape (``rotation.json`` holds none)."""


class RefusalCode(enum.StrEnum):
    """Why a reply was refused: one code per refusal, the first of them the job's ``error``."""

    UNREADABLE = "unreadable"
    OVER_BUDGET = "over_budget"
    OP_OUTSIDE_ENUM = "op_outside_enum"
    EXTRA_PROPERTY = "extra_property"
    PARAMETER_OUTSIDE_CLAMP = "parameter_outside_clamp"
    MALFORMED_MOVE = "malformed_move"
    UNKNOWN_LINEAGE = "unknown_lineage"


REFUSAL_MESSAGES: dict[RefusalCode, str] = {
    RefusalCode.UNREADABLE: "The reply is not one JSON object.",
    RefusalCode.OVER_BUDGET: f"The reply carries more than {MOVE_BUDGET} moves.",
    RefusalCode.OP_OUTSIDE_ENUM: "A move names an op the grammar does not have.",
    RefusalCode.EXTRA_PROPERTY: "The reply or a move carries a key the grammar does not have.",
    RefusalCode.PARAMETER_OUTSIDE_CLAMP: "A move carries a value outside its clamp.",
    RefusalCode.MALFORMED_MOVE: "The reply or a move is missing a field or carries one of the wrong type.",
    RefusalCode.UNKNOWN_LINEAGE: "An add_standing names nobody the record shows killed on its floor.",
}
"""One fixed sentence per code. Never pydantic's ``msg`` or ``input``: both echo what the model wrote."""

_PYDANTIC_CODES: dict[str, RefusalCode] = {
    "union_tag_invalid": RefusalCode.OP_OUTSIDE_ENUM,
    "union_tag_not_found": RefusalCode.OP_OUTSIDE_ENUM,
    "extra_forbidden": RefusalCode.EXTRA_PROPERTY,
    "less_than_equal": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "greater_than_equal": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "string_too_long": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
    "string_too_short": RefusalCode.PARAMETER_OUTSIDE_CLAMP,
}
"""Pydantic's error ``type`` to a refusal code; any other type is ``malformed_move``."""


@dataclass(frozen=True, slots=True)
class Refusal:
    """One refusal, addressed to where it is: pydantic's ``loc`` joined with ``.``, or ``""`` for the whole reply."""

    code: RefusalCode
    path: str

    @property
    def message(self) -> str:
        return REFUSAL_MESSAGES[self.code]

    def as_json(self) -> dict[str, str]:
        """The refusal as a job's ``response_json`` keeps it."""
        return {"code": self.code.value, "path": self.path, "message": self.message}


@dataclass(frozen=True, slots=True)
class MovesVerdict:
    """The verdict on one reply: the accepted moves, or every reason they were refused (``ValidationResult``)."""

    accepted: Rotation | None
    refusals: list[Refusal]


def normalise_lineage(text: str) -> str:
    """A name with every run of whitespace collapsed to one space and the ends stripped.

    What a lineage is matched on, both sides, and what an extra persona's
    ``lineage`` is stored as. A stored move keeps what the model said.
    """
    return " ".join(text.split())


def validate_reply(raw: str, *, lineages: Mapping[int, frozenset[str]]) -> MovesVerdict:
    """Judge one model reply whole, against the grammar, the budget and ``lineages`` (``record_lineages``).

    In order: text that holds no JSON object is ``unreadable`` and nothing else
    is said; ``moves`` absent, null or not a list is one ``malformed_move``; a
    list over the budget is ``over_budget``, listed first and not stopping the
    rest; then every grammar error pydantic finds, in its order; and only when
    the grammar holds, every ``add_standing`` whose lineage the record does not
    show killed on its floor. The first refusal is the primary one. A refused
    reply logs ``rotation_rejected`` once, with counts only.
    """
    refusals, move_count, rotation = _judge(raw, lineages)
    if not refusals:
        return MovesVerdict(accepted=rotation, refusals=[])
    LOGGER.warning(
        "rotation_rejected",
        extra={
            **get_logging_context(),
            "codes": list(dict.fromkeys(refusal.code.value for refusal in refusals)),
            "move_count": move_count,
            "length": len(raw),
        },
    )
    return MovesVerdict(accepted=None, refusals=refusals)


def _judge(raw: str, lineages: Mapping[int, frozenset[str]]) -> tuple[list[Refusal], int, Rotation | None]:
    """The refusals, the number of moves the reply carried, and the accepted moves when there is no refusal."""
    try:
        document: object = json.loads(strip_wrapper(raw))
    except ValueError:
        return [Refusal(RefusalCode.UNREADABLE, "")], 0, None
    if not isinstance(document, dict):
        return [Refusal(RefusalCode.UNREADABLE, "")], 0, None
    moves = document.get("moves")
    if not isinstance(moves, list):
        return [Refusal(RefusalCode.MALFORMED_MOVE, "moves")], 0, None

    refusals = _budget(len(moves))
    try:
        rotation = Rotation.model_validate(document)
    except pydantic.ValidationError as exc:
        return refusals + [_grammar_refusal(detail) for detail in exc.errors()], len(moves), None
    refusals += _lineage_refusals(rotation.moves, lineages)
    return refusals, len(moves), None if refusals else rotation


def _grammar_refusal(detail: ErrorDetails) -> Refusal:
    code = _PYDANTIC_CODES.get(detail["type"], RefusalCode.MALFORMED_MOVE)
    return Refusal(code, ".".join(str(part) for part in detail["loc"]))


def _budget(move_count: int) -> list[Refusal]:
    return [Refusal(RefusalCode.OVER_BUDGET, "moves")] if move_count > MOVE_BUDGET else []


def _lineage_refusals(moves: Sequence[RotationMove], lineages: Mapping[int, frozenset[str]]) -> list[Refusal]:
    return [
        Refusal(RefusalCode.UNKNOWN_LINEAGE, f"moves.{index}.lineage")
        for index, move in enumerate(moves)
        if isinstance(move, AddStanding)
        and normalise_lineage(move.lineage) not in lineages.get(move.floor, frozenset())
    ]


def check_moves(moves: Sequence[RotationMove], lineages: Mapping[int, frozenset[str]]) -> list[Refusal]:
    """The budget and the lineage check on moves already shaped by the grammar. Logs nothing.

    The stored path's recheck (``floors.service``): a stored list over the
    budget is ``over_budget`` here even though the stored shape holds any
    number, and an ``add_standing`` naming nobody killed on its floor is
    ``unknown_lineage``.
    """
    return _budget(len(moves)) + _lineage_refusals(moves, lineages)


def record_lineages(record: RunRecord) -> dict[int, frozenset[str]]:
    """Per floor the record entered, the names of the personas it shows killed there, normalised.

    A killed entry with no name, or a name that normalises to nothing, names
    nobody. Takes a record, never ``None``: a rotation with no previous run has
    no lineage to check against, and its caller refuses before asking.
    """
    lineages: dict[int, frozenset[str]] = {}
    for floor, entry in record["floors"].items():
        names = (killed["name"] for killed in entry["killed"].values() if killed["name"] is not None)
        lineages[int(floor)] = frozenset(name for name in map(normalise_lineage, names) if name)
    return lineages


class StoredMoves(BaseModel):
    """``world_record.moves`` as stored: the rotation the moves are for, and the moves.

    Storage only, never wire contract. No ``maxItems``: the stored shape takes
    any number of moves, and the budget is ``check_moves``' to enforce.
    """

    model_config = ConfigDict(extra="forbid", frozen=True)

    rotation: int
    moves: list[RotationMove]


def dump_moves(rotation: int, moves: Sequence[RotationMove]) -> str:
    """The JSON ``world_record.moves`` holds for ``rotation``'s moves."""
    return StoredMoves(rotation=rotation, moves=list(moves)).model_dump_json()


def load_moves(stored: str) -> StoredMoves:
    """Read ``world_record.moves`` back. Raises pydantic's ``ValidationError`` for a value it cannot read."""
    return StoredMoves.model_validate_json(stored)


@dataclass(frozen=True, slots=True)
class FloorMoves:
    """What the moves mean for one floor: its roster shift, and the lineage of each persona it gains."""

    shift: float = 0.0
    lineages: tuple[str, ...] = ()


NO_MOVES = FloorMoves()
"""A floor no move names: generation builds exactly what it built before the grammar."""


def floor_moves(moves: Sequence[RotationMove], floor: int) -> FloorMoves:
    """``floor``'s view of ``moves``: its ``roster_mix`` shifts summed and clamped, its lineages in move order."""
    shift = sum(move.shift for move in moves if isinstance(move, RosterMix) and move.floor == floor)
    lineages = tuple(
        normalise_lineage(move.lineage) for move in moves if isinstance(move, AddStanding) and move.floor == floor
    )
    return FloorMoves(shift=max(-ROSTER_SHIFT_LIMIT, min(ROSTER_SHIFT_LIMIT, shift)), lineages=lineages)
