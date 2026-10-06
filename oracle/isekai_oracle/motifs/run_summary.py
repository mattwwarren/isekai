"""A run's record as one bounded prompt section (RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538)).

The section the account of the stair is written from (A3 appends it after
"The world"): what happened on this stair, never what anybody carries. It
reads nothing but the stored record and the run's deepest floor, so it cannot
print a skill document, an effect or a proficiency -- the record holds none --
and no row order reaches it: the record is order-independent by construction
(``domain/run_record.py``) and routing picks its run by a total order.

Determinism matters for ``motifs/summary.py``'s reason: the text lands in a
prompt whose capture is keyed by its hash (D-LLM). Every list here is sorted by
a total order, and the result is cut by ``summary.bounded``, the same final
invariant the mining summary keeps.

"Cleared on the way down" is derived, not reported: every entered floor
shallower than the deepest entered one, because the stairs down refuse until
a floor is cleared. It means cleared *at descent time* -- D-ASCENT refills a
floor once it is left -- and it can undercount (``run_record.aggregate``).
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping

from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import RunRecord
from isekai_oracle.motifs.summary import bounded

HEADING = "What has happened on this stair"

RECORD_LIMIT_CHARS = 1500
"""The default bound on the whole section, for ``summary.SUMMARY_LIMIT_CHARS``'s reason.

Smaller than the mining summary's: this section shares its prompt with the
world's own text and the account it is asked to continue.
"""

SLICE_LIMIT_CHARS = 600
"""The default bound on one floor's slice (``floor=n``)."""

UNNAMED_PERSONA = "an unnamed persona"
UNNAMED_BRAVEST = "an unnamed bravest"
NO_FLOORS = "none"
CLEARED = "cleared on the way down"
DEEPEST = "the deepest yet"
NOT_ENTERED = "not entered"


def render_record(
    record: Mapping[str, object],
    *,
    deepest_floor: int = 0,
    floor: int | None = None,
    limit_chars: int | None = None,
) -> str:
    """The record as text: the whole run, or with ``floor`` set, that one floor's slice.

    ``deepest_floor`` is the run row's own column, which a ``run_ended`` sets
    from the game's figure; the deeper of it and the record's deepest entered
    floor is reported. A slice leaves out the run-level parts (the Rites and
    the strike and social split) and says whether its floor was cleared on the
    way down. ``limit_chars`` defaults to ``RECORD_LIMIT_CHARS`` for the whole
    run and ``SLICE_LIMIT_CHARS`` for a slice.
    """
    loaded = run_record.load(record)
    if floor is None:
        limit = RECORD_LIMIT_CHARS if limit_chars is None else limit_chars
        return bounded(_whole(loaded, deepest_floor), limit)
    limit = SLICE_LIMIT_CHARS if limit_chars is None else limit_chars
    return bounded(_slice(loaded, floor), limit)


def _whole(record: RunRecord, deepest_floor: int) -> str:
    totals = run_record.aggregate(record)
    deepest = max(deepest_floor, totals.deepest or 0)
    opening = [HEADING]
    if totals.entered or deepest > 0:
        opening += [
            f"deepest floor: {deepest}",
            f"floors entered: {_floors(totals.entered)}",
            f"{CLEARED}: {_floors(totals.cleared)}",
        ]
    blocks = ["\n".join(opening)]
    if totals.verbs:
        blocks += [
            _counts("verbs", totals.verbs),
            "\n".join(["split", f"strike: {totals.strike}", f"social: {totals.social}"]),
        ]
    if totals.breaks:
        blocks.append(_counts("breaks", totals.breaks))
    killed = [
        f"floor {number}: {_killed(entry)}"
        for number, _persona_id, entry in sorted(
            (int(key), persona_id, entry)
            for key, floor_entry in record["floors"].items()
            for persona_id, entry in floor_entry["killed"].items()
        )
    ]
    rites = [f"{name} ({motif})" for name, motif, _skill_id in _rites(record)]
    bravest = [f"floor {entry['floor']}: {_bravest(entry)}" for _event_id, entry in _bravest_by_floor(record)]
    blocks += [
        _section(heading, lines) for heading, lines in (("killed", killed), ("rites", rites), ("bravest", bravest))
    ]
    return "\n\n".join(block for block in blocks if block)


def _slice(record: RunRecord, floor: int) -> str:
    totals = run_record.aggregate(record)
    entry = record["floors"].get(str(floor))
    if entry is None:
        return f"{HEADING}\nfloor {floor} ({NOT_ENTERED})"
    state = CLEARED if floor in totals.cleared else DEEPEST
    killed = [_killed(entry["killed"][persona_id]) for persona_id in sorted(entry["killed"])]
    bravest = [_bravest(bested) for _event_id, bested in _bravest_by_floor(record) if bested["floor"] == floor]
    blocks = [
        f"{HEADING}\nfloor {floor} ({state})",
        _counts("verbs", entry["verbs"]) if entry["verbs"] else "",
        _counts("breaks", entry["breaks"]) if entry["breaks"] else "",
        _section("killed", killed),
        _section("bravest", bravest),
    ]
    return "\n\n".join(block for block in blocks if block)


def _killed(entry: run_record.KilledEntry) -> str:
    return f"{entry['name'] or UNNAMED_PERSONA} (by {', '.join(entry['killers'])})"


def _bravest(entry: run_record.BravestEntry) -> str:
    return f"{entry['name'] or UNNAMED_BRAVEST} ({', '.join(entry['paths'])})"


def _rites(record: RunRecord) -> list[tuple[str, str, str]]:
    """Every Rite as ``(name, motif, skill_id)``: sorted by what is shown, with the id as the last tie-break."""
    return sorted((rite["name"], rite["motif"], skill_id) for skill_id, rite in record["rites"].items())


def _bravest_by_floor(record: RunRecord) -> list[tuple[str, run_record.BravestEntry]]:
    return sorted(record["bravest"].items(), key=lambda item: (item[1]["floor"], item[0]))


def _counts(heading: str, counts: Mapping[str, int]) -> str:
    """One heading and its counts, ordered by name, after ``summary._counts``."""
    return "\n".join([heading, *(f"{name}: {counts[name]}" for name in sorted(counts))])


def _section(heading: str, lines: list[str]) -> str:
    return "\n".join([heading, *lines]) if lines else ""


def _floors(floors: Iterable[int]) -> str:
    return ", ".join(str(floor) for floor in floors) or NO_FLOORS
