"""The level-up frames: ``offer_request``, ``offer``, ``offer_choice`` and ``offer_status``.

``offer_request``, ``offer`` and ``offer_choice`` are the level-up trio: the game
asks, the oracle answers with what it invented, and the game names what the
player took. The oracle's answer rides a later frame rather than the request's
own reply, because inventing a skill is a model call and nothing on this link
waits on one (D-SPLIT).

``offer_status`` rides the same level-up wait in the oracle-to-game direction only
(RFC 0012 S5): while the game waits on an offer it reports the stage that offer has
reached and, once a generation has finished, the oracle's rolling observed latency.
It is presentation only; nothing on this link waits on it, and a game that never
receives one behaves as it did before.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Annotated, Literal, get_args

from pydantic import AfterValidator, Field, field_validator, model_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.common import ContractModel, NonEmptyStr
from isekai_oracle.contract.skill import Skill

OfferStatusState = Literal["queued", "thinking", "validating"]
"""The stage an in-flight offer's generation has reached. An answered offer has none."""


MAX_OFFER_CANDIDATES = 3
"""The most candidates one offer carries; ``evolve`` and ``fuse`` reuse it as their own cap (RFC 0015 S4)."""
FUSE_PAIR_REPEATS_SKILL = "fuse_pair_repeats_skill"
"""The pydantic error type a fuse pair raises when it names one skill twice (RFC 0015 S4)."""
OFFER_ENTRY_DUPLICATE = "offer_entry_duplicate"
"""The pydantic error type an offer raises when ``evolve`` repeats an id or ``fuse`` repeats a pair (RFC 0015 S4)."""
MAX_OFFER_STATUS_LATENCY_MS = 600_000
"""The ceiling on ``offer_status.latency_ms``: the game's ``MAX_LISTENING_WAIT_S`` (600 s), in milliseconds."""


def offer_exhausted(candidates: Sequence[object], evolve: Sequence[object] = (), fuse: Sequence[object] = ()) -> bool:
    """The one definition of ``exhausted``: no candidate, no ``evolve`` entry and no ``fuse`` entry (RFC 0015 S4).

    Every site that sets or checks the flag calls this, so the next kind of
    entry changes one place. ``candidates`` alone is the rule an offer with no
    entries has always had.
    """
    return not (candidates or evolve or fuse)


def _pair_names_two_skills(pair: list[str]) -> list[str]:
    """A pair is two distinct skills; ``uniqueItems`` says the same in the schema."""
    if pair[0] == pair[1]:
        raise PydanticCustomError(FUSE_PAIR_REPEATS_SKILL, "a fuse pair must name two different skills")
    return pair


FusePair = Annotated[list[NonEmptyStr], Field(min_length=2, max_length=2), AfterValidator(_pair_names_two_skills)]
"""Two distinct skill ids, elder first: the two parents of a fusion (RFC 0015 S4, proposal D-FUSE)."""

UpgradeKind = Literal["evolve", "fuse"]
"""What an upgrade candidate is (RFC 0017 S1, proposal D-OFFERGEN, not yet in ARCHITECTURE.md)."""
UPGRADE_KINDS: tuple[UpgradeKind, ...] = get_args(UpgradeKind)


class EvolveUpgrade(ContractModel):
    """An evolution of one held skill; ``parents`` is that one parent, the last id of the candidate's lineage."""

    kind: Literal["evolve"]
    parents: Annotated[list[NonEmptyStr], Field(min_length=1, max_length=1)]


class FuseUpgrade(ContractModel):
    """A fusion of two held skills; ``parents`` is the pair, elder first, the last two ids of its lineage."""

    kind: Literal["fuse"]
    parents: FusePair


Upgrade = Annotated[EvolveUpgrade | FuseUpgrade, Field(discriminator="kind")]
"""What picking an offer candidate does to the ledger (RFC 0017 S1): the parents the pick retires.

Nothing is removed when the offer is sent, only when the candidate is picked,
and then through the ``retires`` of the ``grant`` that answers the pick.
Whether ``parents`` match the candidate's lineage, or are held, is not this
model's to say: qualification is the oracle's, recomputed at pick time.
"""


class OfferCandidate(Skill):
    """One candidate of an ``offer``: a Skill with one optional addition, ``upgrade`` (RFC 0017 S1).

    Without ``upgrade`` the candidate is a new skill, exactly as before. With it
    the candidate is an evolution or a fusion of held skills (proposal
    D-OFFERGEN, not yet in ARCHITECTURE.md), picked by ``skill_id`` like any
    other. It is a subclass rather than a field on ``Skill`` because a grant's
    skill, a stored skill and the model's own reply are all ``Skill`` and none
    may carry it. Optional and never null; an absent one dumps no key.
    """

    upgrade: Upgrade | None = None

    @field_validator("upgrade", mode="before")
    @classmethod
    def _upgrade_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "upgrade must be omitted, not null: absent means the candidate is a new skill"
            raise ValueError(msg)
        return value


class OfferRequestPayload(ContractModel):
    """The actor reached ``level`` and wants candidates to pick from.

    ``offer_id`` is the game's own id for this level-up rather than one the
    oracle mints: the game has to be able to name the request again in an
    ``offer_choice`` sent over a connection that may not be the one that asked.
    ``prefetch`` says the ask went out ahead of the menu opening, so a slow
    answer costs the player no waiting.
    """

    actor: NonEmptyStr
    level: Annotated[int, Field(ge=1)]
    offer_id: NonEmptyStr
    prefetch: bool


class OfferPayload(ContractModel):
    """What one ``offer_request`` produced: at most three candidates and, optionally, entries.

    ``evolve`` and ``fuse`` (RFC 0015 S4, proposals D-EVOLVEPICK and D-FUSE, not
    yet in ARCHITECTURE.md) are the held skills the menu may evolve and the held
    pairs, elder first, it may fuse. Each is optional and never null, absent
    when empty (an empty list is refused), at most ``MAX_OFFER_CANDIDATES``
    entries, with no repeated id and no repeated pair. Only a game that listed
    ``offer_entries`` is sent them. Both are deprecated by RFC 0017 D-OFFERGEN
    (proposal, not yet in ARCHITECTURE.md) and still accepted: a candidate may
    carry ``upgrade`` instead (``OfferCandidate``), sent only to a game that
    listed ``offer_upgrade``, and it shares the cap of three.

    ``exhausted`` is true exactly when there are no candidates, no ``evolve``
    and no ``fuse`` (``offer_exhausted``); an upgrade candidate is a candidate. An empty offer is a real answer --
    the oracle looked and had nothing to invent from, or the deadline passed
    with nothing validated -- and the game's own canned fallback owns that
    case, so it must be distinguishable from a frame that never arrived.
    """

    offer_id: NonEmptyStr
    candidates: Annotated[list[OfferCandidate], Field(max_length=MAX_OFFER_CANDIDATES)]
    evolve: Annotated[list[NonEmptyStr], Field(min_length=1, max_length=MAX_OFFER_CANDIDATES)] | None = None
    fuse: Annotated[list[FusePair], Field(min_length=1, max_length=MAX_OFFER_CANDIDATES)] | None = None
    exhausted: bool

    @field_validator("evolve", "fuse", mode="before")
    @classmethod
    def _entries_are_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "evolve and fuse must be omitted, not null: absent means the offer lists none"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _entries_name_each_once(self) -> OfferPayload:
        evolve = self.evolve or []
        fuse = self.fuse or []
        if len(set(evolve)) != len(evolve) or len({tuple(pair) for pair in fuse}) != len(fuse):
            raise PydanticCustomError(OFFER_ENTRY_DUPLICATE, "evolve and fuse must not repeat an entry")
        return self

    @model_validator(mode="after")
    def _exhausted_means_empty(self) -> OfferPayload:
        if self.exhausted != offer_exhausted(self.candidates, self.evolve or (), self.fuse or ()):
            msg = "exhausted is true exactly when candidates, evolve and fuse are all empty or absent"
            raise ValueError(msg)
        return self


class OfferChoicePayload(ContractModel):
    """Exactly one outcome for an offer: a candidate, an evolve entry, a fuse entry, or a decline.

    ``skill_id`` names the candidate taken, an upgrade candidate included (RFC
    0017 S1: the grant that answers it carries its parents in ``retires``),
    ``evolve_id`` one listed ``evolve`` skill and ``fuse_ids`` one listed
    ``fuse`` pair, elder first (RFC 0015 S4); the last two only for a game that
    listed ``offer_entries``, and deprecated by D-OFFERGEN, still accepted. Two outcomes,
    or none, leave no way to say whether the ledger should change -- the same
    "exactly one" shape ``CallProvenance`` holds over its provenance parents,
    and for the same reason: the ambiguity is unresolvable downstream, so it is
    refused at the boundary. Whether a named entry is one the oracle would list
    is not this model's to say; the oracle recomputes the qualifying sets at
    pick time.
    """

    offer_id: NonEmptyStr
    skill_id: NonEmptyStr | None = None
    evolve_id: NonEmptyStr | None = None
    fuse_ids: FusePair | None = None
    declined: bool = False

    @field_validator("skill_id", mode="before")
    @classmethod
    def _skill_id_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "skill_id must be omitted, not null: name it or set declined"
            raise ValueError(msg)
        return value

    @field_validator("evolve_id", "fuse_ids", mode="before")
    @classmethod
    def _entry_pick_is_absent_not_null(cls, value: object) -> object:
        """The same refusal for the two entry picks (RFC 0015 S4)."""
        if value is None:
            msg = "evolve_id and fuse_ids must be omitted, not null: name one outcome or set declined"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _exactly_one_outcome(self) -> OfferChoicePayload:
        outcomes = [self.skill_id is not None, self.evolve_id is not None, self.fuse_ids is not None, self.declined]
        if sum(outcomes) != 1:
            msg = "an offer_choice names exactly one of skill_id, evolve_id, fuse_ids or declined"
            raise ValueError(msg)
        return self


class OfferStatusPayload(ContractModel):
    """Where one offer stands while the game waits for it (RFC 0012 S5).

    ``offer_id`` names the offer the game asked for with ``offer_request``, and
    ``state`` is ``queued``, ``thinking`` or ``validating``; there is no terminal
    state, because the answer is the ``offer`` frame itself. ``latency_ms`` is the
    oracle's bounded, rolling observed latency of finished generations, in whole
    milliseconds: a world-level figure, not this offer's own elapsed time, so it may
    ride any state. It is at most ``MAX_OFFER_STATUS_LATENCY_MS``, the game's own cap
    on how long a menu listens in milliseconds, and a figure beyond it carries no
    meaning to the game. It is absent until a generation has finished, and never null.
    It is presentation only: no gameplay decision reads it (D-WALL). Oracle-to-game only.
    """

    offer_id: NonEmptyStr
    state: OfferStatusState
    latency_ms: Annotated[int, Field(strict=True, ge=0, le=MAX_OFFER_STATUS_LATENCY_MS)] | None = None

    @field_validator("latency_ms", mode="before")
    @classmethod
    def _latency_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "latency_ms must be omitted, not null: absent means no generation has finished yet"
            raise ValueError(msg)
        return value
