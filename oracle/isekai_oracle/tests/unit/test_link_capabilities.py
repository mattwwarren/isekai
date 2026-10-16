"""One socket's view of what its game can read, and the gate on what is sent to it (RFC 0012 proposal, #739).

``GameCapabilities`` holds the capabilities the game declared on its latest
``hello``. A grant or an offer candidate whose skill carries a ``shape`` is
withheld unless the game declared ``shape_effect``; each withheld one is logged
once per ``(surface, skill_id)`` for the socket's lifetime, and never closes it.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator

import pytest

from isekai_oracle.api import link_capabilities
from isekai_oracle.api.link_capabilities import ORACLE_ADVERTISES, GameCapabilities, skill_needs
from isekai_oracle.contract.link_message import CAPABILITY_SHAPE_EFFECT, CAPABILITY_WORLD_SHAPED
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.tests.helpers.effects import make_aura, make_shape, make_simple, make_skill
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text

WORLD = "world-1"
ACTOR = "player:1"
WITHHELD = "link_capability_withheld"
WITHHELD_FIELDS = {"world", "surface", "actor", "skill_id", "needs"}


def _shape_skill(skill_id: str = "skill:shape") -> Skill:
    return make_skill([make_shape()], id=skill_id)


def _plain_skill(skill_id: str = "skill:plain") -> Skill:
    return make_skill([make_simple()], id=skill_id)


@pytest.fixture
def records() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(link_capabilities.__name__), logging.INFO) as captured:
        yield captured


def test_the_oracle_advertises_that_it_reads_world_shaped() -> None:
    assert ORACLE_ADVERTISES == (CAPABILITY_WORLD_SHAPED,)


def test_skill_needs_names_shape_effect_for_a_skill_carrying_a_shape() -> None:
    assert skill_needs(_shape_skill()) == CAPABILITY_SHAPE_EFFECT
    assert skill_needs(make_skill([make_simple(), make_shape()])) == CAPABILITY_SHAPE_EFFECT
    assert skill_needs(_plain_skill()) is None
    assert skill_needs(make_skill([make_aura()])) is None


def test_the_reply_is_absent_until_the_game_sends_the_field() -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.reply() is None
    capabilities.declare(None)
    assert capabilities.reply() is None


def test_the_reply_lists_what_the_oracle_reads_once_the_game_sends_the_field() -> None:
    capabilities = GameCapabilities(WORLD)

    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]
    # A game listing only what the oracle reads still sent the field, so it can read the reply.
    capabilities.declare([CAPABILITY_WORLD_SHAPED])
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]


def test_a_shape_skill_is_permitted_only_once_the_game_declares_shape_effect() -> None:
    capabilities = GameCapabilities(WORLD)

    assert not capabilities.permits(_shape_skill())
    assert capabilities.permits(_plain_skill())
    capabilities.declare([CAPABILITY_WORLD_SHAPED])
    assert not capabilities.permits(_shape_skill())
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.permits(_shape_skill())
    assert capabilities.permits(_plain_skill())


def test_a_later_hello_without_the_field_clears_what_was_declared() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])

    capabilities.declare(None)

    assert not capabilities.permits(_shape_skill())
    assert capabilities.reply() is None


def test_filter_grants_withholds_the_shape_grant_and_keeps_order(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    first, shape, last = _plain_skill("skill:first"), _shape_skill(), _plain_skill("skill:last")

    kept = capabilities.filter_grants([(ACTOR, first), (ACTOR, shape), ("player:2", last)])

    assert kept == [(ACTOR, first), ("player:2", last)]
    withheld = logged_named(records, WITHHELD)
    assert len(withheld) == 1
    assert withheld[0].levelno == logging.INFO
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert set(get_logging_context()) <= set(withheld[0].__dict__)
    assert logged_text(withheld[0], "world") == WORLD
    assert logged_text(withheld[0], "surface") == "grant"
    assert logged_text(withheld[0], "actor") == ACTOR
    assert logged_text(withheld[0], "skill_id") == shape.id
    assert logged_text(withheld[0], "needs") == CAPABILITY_SHAPE_EFFECT


def test_filter_grants_passes_everything_once_declared(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    grants = [(ACTOR, _plain_skill()), (ACTOR, _shape_skill())]

    assert capabilities.filter_grants(grants) == grants
    assert logged_named(records, WITHHELD) == []


def test_filter_candidates_drops_the_shape_candidate_and_keeps_the_rest(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    first, shape, last = _plain_skill("skill:a"), _shape_skill(), _plain_skill("skill:b")

    candidates, exhausted = capabilities.filter_candidates(ACTOR, [first, shape, last])

    assert candidates == [first, last]
    assert exhausted is False
    withheld = logged_named(records, WITHHELD)
    assert len(withheld) == 1
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert logged_text(withheld[0], "surface") == "offer"
    assert logged_text(withheld[0], "actor") == ACTOR
    assert logged_text(withheld[0], "skill_id") == shape.id


def test_an_offer_whose_every_candidate_is_withheld_is_exhausted() -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.filter_candidates(ACTOR, [_shape_skill()]) == ([], True)


def test_an_empty_offer_stays_exhausted() -> None:
    assert GameCapabilities(WORLD).filter_candidates(ACTOR, []) == ([], True)


def test_filter_candidates_passes_everything_once_declared() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    offered = [_plain_skill(), _shape_skill()]

    assert capabilities.filter_candidates(ACTOR, offered) == (offered, False)


def test_a_withheld_skill_logs_once_per_surface_for_the_socket(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    shape = _shape_skill()

    for _ in range(3):
        capabilities.filter_grants([(ACTOR, shape)])
        capabilities.filter_candidates(ACTOR, [shape])
    # A later hello replaces what was declared, not what was already logged.
    capabilities.declare(None)
    capabilities.filter_grants([(ACTOR, shape)])
    capabilities.filter_grants([(ACTOR, _shape_skill("skill:other"))])

    surfaces = [(logged_text(record, "surface"), logged_text(record, "skill_id")) for record in records]
    assert surfaces == [("grant", shape.id), ("offer", shape.id), ("grant", "skill:other")]


def test_two_sockets_keep_their_own_state() -> None:
    declared, silent = GameCapabilities(WORLD), GameCapabilities(WORLD)

    declared.declare([CAPABILITY_SHAPE_EFFECT])

    assert declared.permits(_shape_skill())
    assert not silent.permits(_shape_skill())
