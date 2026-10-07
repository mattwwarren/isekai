"""The body's pure half: who has one, how it is named in a log, and its constants (RFC 0011 (proposed) A1)."""

from __future__ import annotations

import re
from typing import NoReturn, cast

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.domain import social
from isekai_oracle.services import body_service
from isekai_oracle.services.body_service import BodyState

ACTOR = "player:7f3c9a"


class _UntouchableSession:
    """Fails on any attribute read, so a call that touches the session at all fails loudly."""

    def __getattr__(self, name: str) -> NoReturn:
        message = f"the session was touched: {name}"
        raise AssertionError(message)


@pytest.mark.parametrize("actor", [f"{social.PLAYER_ACTOR_PREFIX}1", ACTOR])
def test_a_player_has_a_body(actor: str) -> None:
    assert body_service.has_body(actor) is True


@pytest.mark.parametrize("actor", ["npc:persona:x:0", "enemy:husk", "enemy:miniboss:event:5:0", "player"])
def test_nobody_else_has_one(actor: str) -> None:
    assert body_service.has_body(actor) is False


def test_actor_ref_is_a_deterministic_twelve_hex_pseudonym() -> None:
    ref = body_service.actor_ref(ACTOR)

    assert ref == body_service.actor_ref(ACTOR)
    assert re.fullmatch(r"[0-9a-f]{12}", ref)
    assert ref != body_service.actor_ref("player:someone-else")


def test_actor_ref_never_carries_the_raw_id() -> None:
    ref = body_service.actor_ref(ACTOR)

    assert "7f3c9a" not in ref
    assert social.PLAYER_ACTOR_PREFIX not in ref


def test_the_constants_name_body_zero_with_one_slot_and_a_real_retry_bound() -> None:
    assert body_service.DEFAULT_SLOTS == 1
    assert body_service.FIRST_ORDINAL == 0
    assert isinstance(body_service.END_BODY_MAX_ATTEMPTS, int)
    assert body_service.END_BODY_MAX_ATTEMPTS >= 3


async def test_peeking_a_non_players_body_never_touches_the_session() -> None:
    session = cast("AsyncSession", _UntouchableSession())

    assert await body_service.peek_body(session, "npc:persona:x:0") == BodyState(0, 1, False)


async def test_reading_a_non_players_body_never_touches_the_session() -> None:
    session = cast("AsyncSession", _UntouchableSession())

    assert await body_service.current_body(session, "enemy:miniboss:event:5:0") == BodyState(0, 1, False)


async def test_marking_a_non_players_body_never_touches_the_session() -> None:
    session = cast("AsyncSession", _UntouchableSession())

    assert await body_service.mark_bested_bravest(session, "npc:persona:x:0", 0) is False
