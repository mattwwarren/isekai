"""The actor ids the invention gate admits and refuses (#869), written once for every suite that pins it.

Only a player body (``player:<peer>``) and exactly the boss (``enemy:boss``)
may call the model for a skill, by a tracker crossing, an evolution or a
teaching. Every other id is refused, so the refused table is the closed set of
kinds ``social.invention_withheld_kind`` returns, each with a representative id
and the malformed shapes a fail-closed allowlist must not let through.

Literals rather than ``social``'s own constants, so a typo in
``BOSS_ACTOR_ID`` or a prefix cannot make a test agree with it silently.
"""

from __future__ import annotations

ADMITTED_ACTORS: tuple[str, ...] = ("player:1", "enemy:boss")
"""The two ids that may invent: a player body, and the boss exactly."""

ENEMY_ACTOR = "enemy:room:1:0:0"
OTHER_ENEMY_ACTOR = "enemy:room:2:0:0"
"""Two distinct ordinary enemy ids for once-per-kind integration checks."""

REFUSED_ACTORS: tuple[tuple[str, str], ...] = (
    ("unidentified", "actor:123"),
    ("miniboss", "enemy:miniboss:event:5:0"),
    ("enemy", ENEMY_ACTOR),
    ("enemy", "enemy:boss:2"),
    ("npc", "npc:persona:r1:0:0"),
    ("other", ""),
    ("other", " "),
    ("other", "player:"),
    ("other", "Player:1"),
    ("other", "player"),
    ("other", "guest:1"),
)
"""``(expected_kind, actor)`` for every id the gate refuses.

``actor:123`` is the id ``game/actors/actor.gd`` ``_ready()`` mints for a body
that reached the tree without one; ``enemy:boss:2`` pins that the boss is an
exact match, not a prefix; ``player:`` (no peer), ``Player:1`` (case) and the
bare ``player`` pin that a malformed player id fails closed.
"""

WIRE_REFUSED_ACTORS: tuple[tuple[str, str], ...] = tuple(row for row in REFUSED_ACTORS if row[1])
"""``REFUSED_ACTORS`` without ``""``: ``Event.actor`` is a ``NonEmptyStr``, so no Event, fire or teaching carries it.

The integration suites parametrize over this one; only the pure predicate sees the empty id.
"""

OFFER_ADMITTED_ACTORS: tuple[str, ...] = ("player:1",)
"""The one shape that may ask for a level-up offer (#879): a player body. The boss never levels up."""

OFFER_REFUSED_ACTORS: tuple[tuple[str, str], ...] = (("boss", "enemy:boss"), *WIRE_REFUSED_ACTORS)
"""``(expected_kind, actor)`` for every id ``social.offer_withheld_kind`` refuses on the wire.

The invention gate admits the boss, the offer gate does not, so the boss is a
sixth kind, written here as a literal. Built over ``WIRE_REFUSED_ACTORS``, so
it has no ``""`` row: ``OfferRequestPayload.actor`` is a ``NonEmptyStr``.
"""

WITHHELD_KINDS: tuple[str, ...] = tuple(dict.fromkeys(kind for kind, _ in REFUSED_ACTORS))
"""The five distinct withheld kinds, in table order: unidentified, miniboss, enemy, npc, other.

The offer gate's sixth, ``boss``, is not one of them: it is in ``OFFER_REFUSED_ACTORS`` only.
"""

WITHHELD_ACTOR_BY_KIND: dict[str, str] = {
    kind: next(actor for expected_kind, actor in WIRE_REFUSED_ACTORS if expected_kind == kind and actor.strip())
    for kind in WITHHELD_KINDS
}
"""One representative non-empty id for each withheld kind, derived from ``REFUSED_ACTORS``."""
