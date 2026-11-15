"""What each side of the link can read, advertised on its ``hello`` (RFC 0012 proposal).

``hello`` may carry ``capabilities``, what its sender can read (RFC 0012
proposal): the game lists ``shape_effect``, ``mined_motif`` and
``skill_proficiency``, and the oracle ``world_shaped``. The game writes ``world_shaped`` only to an oracle that listed
it, and the oracle sends a ``grant`` or ``offer`` whose skill carries a
``shape`` only to a game that listed ``shape_effect``
(``api/link_capabilities.py``). A ``grant`` may carry ``motif``, the document of
a mined trigger, to a game that listed ``mined_motif``. A ``refresh`` may
carry ``skills``, the proficiency of the skills its ``actor`` holds (#784), to
a game that listed ``skill_proficiency``. An ``offer`` may carry ``evolve`` and
``fuse``, an ``offer_choice`` may name ``evolve_id`` or ``fuse_ids`` and a
``grant`` may carry ``retires`` for a game that listed ``offer_entries``
(RFC 0015 S4). An ``offer`` candidate may carry ``upgrade`` for a game that
listed ``offer_upgrade`` (RFC 0017 S1); the oracle emits one from RFC 0017 A4,
only to a game that listed both ``offer_upgrade`` and ``offer_entries``, and the
game lists it from the build that renders one. A ``refresh`` may carry
``skill_xp``, the skill XP its ``actor``'s body has earned toward its next offer
(RFC 0017 A2), to a game that listed ``skill_xp``; the game lists it from B1
(#1066), and nothing in A2 makes it.
"""

from __future__ import annotations

from typing import Literal, get_args

from pydantic_core import PydanticCustomError

Capability = Literal[
    "shape_effect",
    "world_shaped",
    "mined_motif",
    "skill_proficiency",
    "grant_report",
    "offer_entries",
    "offer_upgrade",
    "skill_xp",
]
"""One thing a side of the link can read, advertised on its ``hello`` (RFC 0012 proposal).

``shape_effect``: a ``grant`` or ``offer`` whose skill carries a ``shape``; the
game lists it. ``world_shaped``: the ``world_shaped`` frame; the oracle lists
it. ``mined_motif``: a ``grant`` carrying ``motif``, the document of a mined
trigger; the game lists it. ``skill_proficiency``: a ``refresh`` carrying
``skills``; the game lists it. ``grant_report``: the game will send a
``grant_report`` for every ``grant`` it is sent (#786); the game lists it, and
it names what a side sends rather than what it reads. ``offer_entries``: an
``offer`` carrying ``evolve`` or ``fuse``, an ``offer_choice`` carrying
``evolve_id`` or ``fuse_ids`` and a ``grant`` carrying ``retires`` (RFC 0015 S4);
the game lists it. Its ``evolve``, ``fuse``, ``evolve_id`` and ``fuse_ids`` are
deprecated by RFC 0017 D-OFFERGEN and still accepted; ``retires`` is not.
``offer_upgrade``: an ``offer`` whose candidates carry ``upgrade`` (RFC 0017 S1);
the game lists it from the build that renders one. A member of its own, not a
widening of ``offer_entries``, because a build that listed ``offer_entries``
before RFC 0017 refuses the whole offer frame that carries ``upgrade``.
``skill_xp``: a ``refresh`` carrying ``skill_xp``, the skill XP its ``actor``'s
body has earned toward its next offer (RFC 0017 A2, proposal D-SKILLXP, not yet
in ARCHITECTURE.md); the game lists it from the build that reads one (B1,
#1066). A member of its own because a build that predates it refuses the whole
``refresh`` frame that carries the key. Closed, so a new member is itself a
reader-first change.
"""
CAPABILITIES: tuple[Capability, ...] = get_args(Capability)
CAPABILITY_SHAPE_EFFECT: Capability = "shape_effect"
CAPABILITY_WORLD_SHAPED: Capability = "world_shaped"
CAPABILITY_MINED_MOTIF: Capability = "mined_motif"
CAPABILITY_SKILL_PROFICIENCY: Capability = "skill_proficiency"
CAPABILITY_GRANT_REPORT: Capability = "grant_report"
CAPABILITY_OFFER_ENTRIES: Capability = "offer_entries"
CAPABILITY_OFFER_UPGRADE: Capability = "offer_upgrade"
CAPABILITY_SKILL_XP: Capability = "skill_xp"

CAPABILITIES_NULL = "capabilities_null"
"""The pydantic error type an explicit ``capabilities: null`` raises."""
CAPABILITIES_NOT_A_LIST = "capabilities_not_a_list"
"""The pydantic error type a ``capabilities`` that is not an array raises."""
CAPABILITIES_EMPTY = "capabilities_empty"
"""The pydantic error type an empty ``capabilities`` raises: absent is the only way to advertise nothing."""
CAPABILITY_UNKNOWN = "capability_unknown"
"""The pydantic error type a member outside the closed enum raises, a non-string member included."""
CAPABILITY_DUPLICATE = "capability_duplicate"
"""The pydantic error type a repeated member raises."""
CAPABILITY_ERROR_TYPES: frozenset[str] = frozenset(
    {CAPABILITIES_NULL, CAPABILITIES_NOT_A_LIST, CAPABILITIES_EMPTY, CAPABILITY_UNKNOWN, CAPABILITY_DUPLICATE}
)
"""The pydantic error types a ``hello.capabilities`` raises, one per case.

Each message is a fixed sentence and never repeats the peer's value, since the
link logs the first error's message when it closes on a frame.
"""


def check_capabilities(value: object) -> object:
    """``hello.capabilities`` before it is typed: one distinct error type per way it can be wrong.

    Checked in order -- null, not a list, empty, a member outside the enum (a
    non-string included), a repeat -- so each refusal names one case. The
    list comes back unchanged, so the order the sender listed survives.
    """
    if value is None:
        raise PydanticCustomError(
            CAPABILITIES_NULL, "capabilities must be omitted, not null: absent advertises nothing"
        )
    if not isinstance(value, list):
        raise PydanticCustomError(CAPABILITIES_NOT_A_LIST, "capabilities must be a list of capability names")
    if not value:
        raise PydanticCustomError(
            CAPABILITIES_EMPTY, "capabilities must name at least one capability: omit it to advertise nothing"
        )
    if any(not isinstance(member, str) or member not in CAPABILITIES for member in value):
        raise PydanticCustomError(
            CAPABILITY_UNKNOWN,
            "capabilities may name only shape_effect, world_shaped, mined_motif, skill_proficiency, grant_report, "
            "offer_entries, offer_upgrade and skill_xp",
        )
    if len(set(value)) != len(value):
        raise PydanticCustomError(CAPABILITY_DUPLICATE, "capabilities must not repeat a capability")
    return value
