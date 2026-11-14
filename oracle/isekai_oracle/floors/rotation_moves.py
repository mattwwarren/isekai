"""Judge the rotation grammar's moves, store them, and say what they mean for one floor (RFC 0010 A5).

The grammar is the contract's (``contract.rotation``): a reply is
``{"moves": [...]}`` of ``roster_mix``, ``add_standing`` and ``lean``. This
module adds what the contract leaves out on purpose -- the budget of
``MOVE_BUDGET`` moves per rotation, that an ``add_standing`` names somebody the
previous run's record shows killed on the move's own floor, and that a
``lean`` names a floor the record shows shaped, carries an ambient type the
vocabulary offers, and is the only lean on its floor -- and refuses a reply
whole, as ``skills.validator`` refuses a skill: one bad move and none of them
land. RFC 0010 D-GROW; the lean is D-LEAN (ARCHITECTURE.md).

Pure: no I/O, and it imports no service. Its one import outside ``floors/``,
the domain and the contract is ``invention.parse.strip_wrapper``, a leaf, so a
fenced or prose-wrapped reply is read the way every other model reply is.

Two readers share one recheck. ``validate_reply`` judges a model reply when
the rotation job gets it; ``check_moves`` judges moves already stored, when a
floor of the rotation is generated (``floors.service``), so a stored value
that never passed this module's checks -- one written by hand, or over the
budget -- is refused there too, and fails closed.

The stored list can also carry an ``answer`` (RFC 0013 proposal D-ANSWER, not
yet in ARCHITECTURE.md), which ``floors.answer`` derives at a wipe and
``floors.turn`` stores; this module only judges and reads it back
(``stored_answer``, ``offered_moves_settled``), and never derives one.
``floor_moves`` carries it into every floor's view (``FloorMoves.answer``),
where generation applies it under the producer gate (RFC 0013 A5).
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

from isekai_oracle.contract import common
from isekai_oracle.contract.floor import Ambient
from isekai_oracle.contract.rotation import (
    LEAN_INTENSITY_MAX,
    LEAN_INTENSITY_MIN,
    LEAN_RESILIENCE_MAX,
    LEAN_RESILIENCE_MIN,
    ROSTER_SHIFT_LIMIT,
    AddStanding,
    Answer,
    Lean,
    RosterMix,
    Rotation,
    RotationMove,
)
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.run_record import RunRecord, shaped_counts
from isekai_oracle.floors import curves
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
    AMBIENT_OUTSIDE_VOCABULARY = "ambient_outside_vocabulary"
    INTENSITY_OUTSIDE_CLAMP = "intensity_outside_clamp"
    RESILIENCE_OUTSIDE_CLAMP = "resilience_outside_clamp"
    LEAN_FLOOR_NOT_SHAPED = "lean_floor_not_shaped"
    DUPLICATE_LEAN = "duplicate_lean"


REFUSAL_MESSAGES: dict[RefusalCode, str] = {
    RefusalCode.UNREADABLE: "The reply is not one JSON object.",
    RefusalCode.OVER_BUDGET: f"The reply carries more than {MOVE_BUDGET} moves.",
    RefusalCode.OP_OUTSIDE_ENUM: "A move names an op the grammar does not have.",
    RefusalCode.EXTRA_PROPERTY: "The reply or a move carries a key the grammar does not have.",
    RefusalCode.PARAMETER_OUTSIDE_CLAMP: "A move carries a value outside its clamp.",
    RefusalCode.MALFORMED_MOVE: "The reply or a move is missing a field or carries one of the wrong type.",
    RefusalCode.UNKNOWN_LINEAGE: "An add_standing names nobody the record shows killed on its floor.",
    RefusalCode.AMBIENT_OUTSIDE_VOCABULARY: "A lean names an ambient type the vocabulary does not offer.",
    RefusalCode.INTENSITY_OUTSIDE_CLAMP: (
        f"A lean carries an ambient intensity outside {LEAN_INTENSITY_MIN} to {LEAN_INTENSITY_MAX}."
    ),
    RefusalCode.RESILIENCE_OUTSIDE_CLAMP: (
        f"A lean carries a resilience outside {LEAN_RESILIENCE_MIN} to {LEAN_RESILIENCE_MAX}."
    ),
    RefusalCode.LEAN_FLOOR_NOT_SHAPED: "A lean names a floor the record does not show shaped.",
    RefusalCode.DUPLICATE_LEAN: "Two leans name the same floor.",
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

_LEAN_TAG = "lean"
_TAG_INDEX = 2
"""Where a move's tag sits in pydantic's ``loc``: ``("moves", index, tag, *field path)``."""

_LEAN_FIELD_CODES: dict[tuple[tuple[str, ...], str], RefusalCode] = {
    (("ambient", "damage_type"), "enum"): RefusalCode.AMBIENT_OUTSIDE_VOCABULARY,
    (("ambient", "intensity"), "less_than_equal"): RefusalCode.INTENSITY_OUTSIDE_CLAMP,
    (("ambient", "intensity"), "greater_than_equal"): RefusalCode.INTENSITY_OUTSIDE_CLAMP,
    (("resilience",), "less_than_equal"): RefusalCode.RESILIENCE_OUTSIDE_CLAMP,
    (("resilience",), "greater_than_equal"): RefusalCode.RESILIENCE_OUTSIDE_CLAMP,
}
"""A lean's own codes, keyed by the field's path under the ``lean`` tag and pydantic's error ``type``.

Consulted before ``_PYDANTIC_CODES``, which cannot tell a lean's clamp from a
``shift``'s. A wrong-typed, missing, null or extra lean field is not here, so
it stays ``malformed_move`` or ``extra_property``.
"""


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


def validate_reply(
    raw: str, *, lineages: Mapping[int, frozenset[str]], shaped_floors: frozenset[int] = frozenset()
) -> MovesVerdict:
    """Judge one model reply whole, against the grammar, the budget and the record.

    ``lineages`` is ``record_lineages`` of the previous run's record and
    ``shaped_floors`` its ``record_shaped_floors``; the default, nothing shaped,
    refuses every lean (fail closed). In order: text that holds no JSON object
    is ``unreadable`` and nothing else is said; ``moves`` absent, null or not a
    list is one ``malformed_move``; a list over the budget is ``over_budget``,
    listed first and not stopping the rest; then every grammar error pydantic
    finds, in its order; and only when the grammar holds, the record's checks
    (``_record_refusals``). The first refusal is the primary one. A refused
    reply logs ``rotation_rejected`` once, with counts only.
    """
    refusals, move_count, rotation = _judge(raw, lineages, shaped_floors)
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


def _judge(
    raw: str, lineages: Mapping[int, frozenset[str]], shaped_floors: frozenset[int]
) -> tuple[list[Refusal], int, Rotation | None]:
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
    refusals += _record_refusals(rotation.moves, lineages, shaped_floors)
    return refusals, len(moves), None if refusals else rotation


def _grammar_refusal(detail: ErrorDetails) -> Refusal:
    loc = detail["loc"]
    code = None
    if loc[_TAG_INDEX : _TAG_INDEX + 1] == (_LEAN_TAG,):
        code = _LEAN_FIELD_CODES.get((tuple(str(part) for part in loc[_TAG_INDEX + 1 :]), detail["type"]))
    if code is None:
        code = _PYDANTIC_CODES.get(detail["type"], RefusalCode.MALFORMED_MOVE)
    return Refusal(code, ".".join(str(part) for part in loc))


def _budget(move_count: int) -> list[Refusal]:
    return [Refusal(RefusalCode.OVER_BUDGET, "moves")] if move_count > MOVE_BUDGET else []


def _record_refusals(
    moves: Sequence[RotationMove], lineages: Mapping[int, frozenset[str]], shaped_floors: frozenset[int]
) -> list[Refusal]:
    """What the grammar cannot see and the record can: every lineage, then every lean. Shared by both readers."""
    return _lineage_refusals(moves, lineages) + _lean_refusals(moves, shaped_floors)


def _lineage_refusals(moves: Sequence[RotationMove], lineages: Mapping[int, frozenset[str]]) -> list[Refusal]:
    return [
        Refusal(RefusalCode.UNKNOWN_LINEAGE, f"moves.{index}.lineage")
        for index, move in enumerate(moves)
        if isinstance(move, AddStanding)
        and normalise_lineage(move.lineage) not in lineages.get(move.floor, frozenset())
    ]


def _lean_refusals(moves: Sequence[RotationMove], shaped_floors: frozenset[int]) -> list[Refusal]:
    """Every lean's type the vocabulary does not offer, then every unshaped floor, then every second lean on a floor.

    The vocabulary is the contract's types less ``common.DISABLED_DAMAGE_TYPES``,
    read here at call time and independent of ``ISEKAI_TYPED_EFFECTS``.
    """
    leans = [(index, move) for index, move in enumerate(moves) if isinstance(move, Lean)]
    disabled = [
        Refusal(RefusalCode.AMBIENT_OUTSIDE_VOCABULARY, f"moves.{index}.ambient.damage_type")
        for index, lean in leans
        if lean.ambient is not None and lean.ambient.damage_type in common.DISABLED_DAMAGE_TYPES
    ]
    unshaped = [
        Refusal(RefusalCode.LEAN_FLOOR_NOT_SHAPED, f"moves.{index}.floor")
        for index, lean in leans
        if lean.floor not in shaped_floors
    ]
    seen: set[int] = set()
    duplicates: list[Refusal] = []
    for index, lean in leans:
        if lean.floor in seen:
            duplicates.append(Refusal(RefusalCode.DUPLICATE_LEAN, f"moves.{index}.floor"))
        seen.add(lean.floor)
    return disabled + unshaped + duplicates


def check_moves(
    moves: Sequence[RotationMove],
    lineages: Mapping[int, frozenset[str]],
    shaped_floors: frozenset[int] = frozenset(),
) -> list[Refusal]:
    """The budget and the record's checks on moves already shaped by the grammar. Logs nothing.

    The stored path's recheck (``floors.service``): a stored list over the
    budget is ``over_budget`` here even though the stored shape holds any
    number, an ``add_standing`` naming nobody killed on its floor is
    ``unknown_lineage``, and a lean is refused as ``validate_reply`` refuses
    one. ``shaped_floors`` defaults to nothing shaped, which refuses every lean.

    An ``answer`` (RFC 0013 proposal D-ANSWER, not yet in ARCHITECTURE.md) is
    derived, not offered, and sits outside the budget, so only the offered
    moves are counted; no record check reads one. A4 (``floors.answer``)
    derives it; this module only judges. A refusal here voids the offered
    moves, never the answer: ``floors.service`` reads the answer before this
    check and keeps it on every refusal path (RFC 0013 A5).
    """
    offered = sum(1 for move in moves if not isinstance(move, Answer))
    return _budget(offered) + _record_refusals(moves, lineages, shaped_floors)


def stored_answer(moves: Sequence[RotationMove]) -> Answer | None:
    """The first ``answer`` among stored ``moves`` (RFC 0013 A4), or ``None``. One answer slot: a wipe stores one."""
    return next((move for move in moves if isinstance(move, Answer)), None)


def offered_moves_settled(stored: Sequence[RotationMove] | None) -> bool:
    """Whether the model's moves for a rotation have landed: the rotation job's redrive guard (RFC 0013 A4).

    Nothing stored has not. ``()`` has: the model said the stair grew nothing.
    A list holding only an ``answer`` has not, because the wipe stores the
    answer before the job runs, and treating it as landed would skip every
    model call after a wipe with kills. Any offered move, beside an answer or
    not, has.
    """
    if stored is None:
        return False
    return not stored or any(not isinstance(move, Answer) for move in stored)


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


def record_shaped_floors(record: RunRecord) -> frozenset[int]:
    """Every floor the record shows shaped, whatever its types: where a lean may land (RFC 0012 proposal D-LEAN).

    Read through ``run_record.shaped_counts``, the one reader of ``shaped``.
    Empty when nothing was shaped, which refuses every lean.
    """
    return frozenset(shaped_counts(record))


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
    """What the moves mean for one floor: its roster shift, each new persona's lineage, its lean and the answer.

    ``ambient`` and ``resilience`` are what a lean sets (D-LEAN in
    ARCHITECTURE.md), ``None`` where none does, so a floor
    no lean names still equals ``NO_MOVES``. ``answer`` is the world's answer
    (RFC 0013 A5), the same on every floor of the rotation because it names
    none, and ``None`` with no answer stored; generation applies it only under
    the producer gate (``roster.generate_roster``).

    ``kin_dropped`` counts this floor's ``add_standing`` moves that found no
    headroom left in the decade (RFC 0019 A1): stored, not applied, and never
    rerouted to another floor. It is 0 wherever nothing was dropped, so such a
    floor still equals ``NO_MOVES``.
    """

    shift: float = 0.0
    lineages: tuple[str, ...] = ()
    ambient: Ambient | None = None
    resilience: int | None = None
    answer: Answer | None = None
    kin_dropped: int = 0


NO_MOVES = FloorMoves()
"""A floor no move names: generation builds exactly what it built before the grammar."""


def floor_moves(moves: Sequence[RotationMove], floor: int, *, kin_headroom: int) -> FloorMoves:
    """``floor``'s view of ``moves``: shifts summed and clamped, kept lineages in move order, its lean and the answer.

    One lean per floor: ``check_moves`` refuses a second before this is read.
    The answer names no floor, so every floor's view carries the first one
    stored (``stored_answer``).

    Kin spend from the decade's budget (RFC 0019 A1): of the decade's
    ``add_standing`` moves, in stored order, only the first ``kin_headroom``
    apply (``curves.kin_headroom``). This floor's lineages are the kept ones
    that name it, and its others are counted in ``kin_dropped``. The kept set
    depends only on the stored list and the headroom, never on which floor of
    the decade is built first.
    """
    shift = sum(move.shift for move in moves if isinstance(move, RosterMix) and move.floor == floor)
    decade = curves.decade_of(floor)
    kin = [move for move in moves if isinstance(move, AddStanding) and curves.decade_of(move.floor) == decade]
    budget = max(0, kin_headroom)
    lineages = tuple(normalise_lineage(move.lineage) for move in kin[:budget] if move.floor == floor)
    dropped = sum(1 for move in kin[budget:] if move.floor == floor)
    lean = next((move for move in moves if isinstance(move, Lean) and move.floor == floor), None)
    return FloorMoves(
        shift=max(-ROSTER_SHIFT_LIMIT, min(ROSTER_SHIFT_LIMIT, shift)),
        lineages=lineages,
        ambient=_lean_ambient(lean),
        resilience=None if lean is None else lean.resilience,
        answer=stored_answer(moves),
        kin_dropped=dropped,
    )


def _lean_ambient(lean: Lean | None) -> Ambient | None:
    if lean is None or lean.ambient is None:
        return None
    return Ambient(damage_type=lean.ambient.damage_type, intensity=lean.ambient.intensity)
