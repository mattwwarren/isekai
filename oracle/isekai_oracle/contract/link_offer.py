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

from typing import Annotated, Literal

from pydantic import Field, field_validator, model_validator

from isekai_oracle.contract.common import ContractModel, NonEmptyStr
from isekai_oracle.contract.skill import Skill

OfferStatusState = Literal["queued", "thinking", "validating"]
"""The stage an in-flight offer's generation has reached. An answered offer has none."""


MAX_OFFER_CANDIDATES = 3
MAX_OFFER_STATUS_LATENCY_MS = 600_000
"""The ceiling on ``offer_status.latency_ms``: the game's ``MAX_LISTENING_WAIT_S`` (600 s), in milliseconds."""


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
    """What one ``offer_request`` produced, at most three candidates.

    ``exhausted`` is true exactly when there are none. An empty offer is a real
    answer -- the oracle looked and had nothing to invent from, or the deadline
    passed with nothing validated -- and the game's own canned fallback owns
    that case, so it must be distinguishable from a frame that never arrived.
    """

    offer_id: NonEmptyStr
    candidates: Annotated[list[Skill], Field(max_length=MAX_OFFER_CANDIDATES)]
    exhausted: bool

    @model_validator(mode="after")
    def _exhausted_means_empty(self) -> OfferPayload:
        if self.exhausted != (not self.candidates):
            msg = "exhausted is true exactly when candidates is empty"
            raise ValueError(msg)
        return self


class OfferChoicePayload(ContractModel):
    """Exactly one outcome for an offer: the skill taken, or a decline.

    Both set, or neither, leaves no way to say whether the ledger should gain a
    skill -- the same "exactly one" shape ``CallProvenance`` holds over its
    provenance parents, and for the same reason: the ambiguity is unresolvable
    downstream, so it is refused at the boundary.
    """

    offer_id: NonEmptyStr
    skill_id: NonEmptyStr | None = None
    declined: bool = False

    @field_validator("skill_id", mode="before")
    @classmethod
    def _skill_id_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "skill_id must be omitted, not null: name it or set declined"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _exactly_one_outcome(self) -> OfferChoicePayload:
        if (self.skill_id is not None) == self.declined:
            msg = "an offer_choice names either skill_id or declined, never both and never neither"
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
