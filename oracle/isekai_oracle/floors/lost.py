"""The lost return: the run that turned the wheel, come back as one of the lost (RFC 0019 A2).

D-LOST and D-UNLOCK as proposed, not yet in ARCHITECTURE.md. A ``death`` turn
whose run cleared ``curves.UNLOCK_FLOOR`` (``personas.admits``, the one
admission decision) mints one descriptor here, ``StoredLost``, which the turn
stores in ``world_record.lost`` (``floors.turn._settle_lost``) and floor
generation reads back when it builds her floor (``floors.turn.stored_lost``,
``personas.MintContext.lost``). Everything here is pure: no database, no
model, no shared stream.

- **Her floor** is ``PreviousRun.deepest``, the deepest floor any of the run's
  bodies reached. The record carries no death floor, so that is the one depth
  it proves.
- **Her facts** are ``curves.lost_fact_count(deepest)`` of the record rumors on
  her floor; generation hands her that many ids (``rumors.record_fact_ids``).
- **Her name** is a catalog name (``rumors.NAMES``) no one in the record
  carries, drawn on a stream keyed by the rotation, the depth and the run, plus
  an epithet drawn on a second keyed stream.

**An epithet claims only what the record states** (operator resolution R3).
It is rendered into a stored floor document, which is never edited (D-FLOOR),
so a claim the record cannot prove would be permanent. The record proves how
deep a body reached, that the floors above it were cleared at descent time
(``run_record.aggregate``: the stairs refuse until a floor is clear, however it
cleared), and which named bravest the run bested, never who struck. So no
template says a boss died, where she died, or that she bested anyone; the game
is beatable without a strike (D-SOCIAL).

No skill, effect, proficiency, skill id, motif or build reaches her. A Rite's
display name can reach her only through the existing D-MEMORY Rite rumor among
her facts; her own name never uses one.
"""

from __future__ import annotations

from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field

from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN, PersonaName
from isekai_oracle.domain.run_record import PreviousRun, RunRecord
from isekai_oracle.floors import curves, personas, rumors
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.rotation_moves import normalise_lineage

LOST_NAME_KIND = "lost-name"
"""The ``keyed_random`` kind her bare name is drawn with, keyed on the run."""
LOST_EPITHET_KIND = "lost-epithet"
"""The ``keyed_random`` kind her epithet is drawn with, keyed on the run."""
EPITHET_SEPARATOR = ", "
"""Between her bare name and her epithet. No catalog name contains it."""

EPITHETS_REACHED = (
    "who reached floor {n}",
    "who got as far as floor {n}",
    "who went as deep as floor {n}",
)
"""Always offered: a body of her run reached floor ``n`` (``PreviousRun.deepest``)."""

EPITHETS_BOSS = ("who got past the boss of floor {boss}", "who cleared floor {boss}")
"""Offered past the unlock: the last boss floor above her depth was cleared, by a strike or a social break."""

EPITHETS_BESTED = ("in whose run {bravest} was bested", "whose run had {bravest} bested")
"""Offered when the record names a bested bravest: bested in her run, never said to be by her."""


class StoredLost(BaseModel):
    """``world_record.lost`` as stored: which rotation and floor she is for, her full name and her fact count.

    Storage only, never wire contract: the persona she becomes is the
    contract's ``Persona`` with ``kind: "lost"``.
    """

    model_config = ConfigDict(extra="forbid", frozen=True)

    rotation: int
    floor: Annotated[int, Field(ge=0)]
    name: PersonaName
    facts: Annotated[int, Field(ge=0, le=curves.LOST_FACTS_MAX)]


def dump_lost(lost: StoredLost) -> str:
    """The JSON ``world_record.lost`` holds."""
    return lost.model_dump_json()


def load_lost(stored: str) -> StoredLost:
    """Read ``world_record.lost`` back. Raises pydantic's ``ValidationError`` for a value it cannot read."""
    return StoredLost.model_validate_json(stored)


def record_names(record: RunRecord) -> frozenset[str]:
    """Every name the record carries: victims, persona killers and bravest, each also by its part before an epithet.

    So she never impersonates someone the record shows dead or blamed, nor a
    previous lost by her bare name. Record labels (``rumors.KILLER_LABELS``) and
    unnamed bodies are skipped. A Rite's name is not a person's and is left out.
    """
    found: set[str] = set()
    for entry in record["floors"].values():
        for killed in entry["killed"].values():
            found.add(killed["name"] or "")
            found.update(killer for killer in killed["killers"] if killer not in rumors.KILLER_LABELS)
    found.update(best["name"] or "" for best in record["bravest"].values())
    names = {normalise_lineage(name) for name in found} - {""}
    return frozenset(names | {name.split(EPITHET_SEPARATOR, 1)[0] for name in names})


def name_options(bare: str, deepest: int, bravest: str | None) -> tuple[str, ...]:
    """Every full name she may carry, in a fixed order, keeping only those within ``PERSONA_NAME_MAX_LEN``.

    The reached tier always, the boss tier past the unlock, naming the last
    boss floor strictly above ``deepest``, and the bested tier when ``bravest``
    is given. Pure and draws nothing, so which options survive is pinned
    directly.
    """
    tails = [template.format(n=deepest) for template in EPITHETS_REACHED]
    if curves.clears_unlock(deepest):
        boss = (deepest - 1) // curves.BOSS_FLOOR_INTERVAL * curves.BOSS_FLOOR_INTERVAL
        tails += [template.format(boss=boss) for template in EPITHETS_BOSS]
    if bravest is not None:
        tails += [template.format(bravest=bravest) for template in EPITHETS_BESTED]
    rendered = (f"{bare}{EPITHET_SEPARATOR}{tail}" for tail in tails)
    return tuple(name for name in rendered if len(name) <= PERSONA_NAME_MAX_LEN)


def _bare_name(previous: PreviousRun, rotation: int) -> str:
    """A catalog name the record does not carry, keyed on the run; the first keyed pick if it carries them all."""
    taken = record_names(previous.record)
    pool = list(rumors.NAMES)
    keyed_random(rotation, previous.deepest, LOST_NAME_KIND, previous.run_id).shuffle(pool)
    return next((name for name in pool if name not in taken), pool[0])


def _bested_bravest(record: RunRecord) -> str | None:
    """The record's named bested bravest on the greatest floor, the smallest name breaking a tie, or ``None``."""
    bested = [
        (-best["floor"], normalise_lineage(best["name"]))
        for best in record["bravest"].values()
        if best["name"] is not None and rumors.BESTED_PATHS.intersection(best["paths"])
    ]
    return min(bested)[1] if bested else None


def _full_name(previous: PreviousRun, rotation: int, bare: str) -> str:
    """``bare`` with an epithet drawn on its own keyed stream, or ``bare`` alone when no option fits."""
    options = name_options(bare, previous.deepest, _bested_bravest(previous.record))
    if not options:
        return bare
    return keyed_random(rotation, previous.deepest, LOST_EPITHET_KIND, previous.run_id).choice(options)


def mint(previous: PreviousRun | None, rotation: int) -> StoredLost | None:
    """The lost descriptor ``previous`` mints for ``rotation``, or ``None`` when it does not admit the rotation."""
    if previous is None or not personas.admits(previous):
        return None
    deepest = previous.deepest
    return StoredLost(
        rotation=rotation,
        floor=deepest,
        name=_full_name(previous, rotation, _bare_name(previous, rotation)),
        facts=curves.lost_fact_count(deepest),
    )
