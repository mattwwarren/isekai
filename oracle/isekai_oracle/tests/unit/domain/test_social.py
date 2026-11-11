"""The social-break predicate and the actor <-> persona-id join (RFC 0001 C4).

Pure functions with no I/O, mirroring ``domain/credit.py``'s convention, so
every case here is a table rather than a fixture.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.domain import social
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention_actors import (
    ADMITTED_ACTORS,
    OFFER_ADMITTED_ACTORS,
    OFFER_REFUSED_ACTORS,
    REFUSED_ACTORS,
    WITHHELD_KINDS,
)

NPC_TARGET = "npc:persona:1:0"


def _npc_event(verb: Verb, outcome: Outcome, **ctx_overrides: object) -> Event:
    return make_event(target=NPC_TARGET, verb=verb, outcome=outcome, ctx=make_ctx(**ctx_overrides))


class TestDetectTaughtBreak:
    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE])
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    def test_a_teaching_break_is_detected_for_every_social_verb(self, verb: Verb, state: SocialBreakState) -> None:
        event = _npc_event(verb, Outcome.SUCCESS, social_break=state)

        assert social.detect_taught_break(event) == state

    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE])
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    def test_a_teaching_break_on_the_bravest_is_detected_for_every_social_verb(
        self, verb: Verb, state: SocialBreakState
    ) -> None:
        """Floor five's bravest teaches the way a persona does (D-BRAVEST, RFC 0008 A3)."""
        event = make_event(
            target=MINIBOSS_TARGET, verb=verb, outcome=Outcome.SUCCESS, ctx=make_ctx(social_break=state)
        )

        assert social.detect_taught_break(event) == state

    @pytest.mark.parametrize("state", [SocialBreakState.FLEE, SocialBreakState.BETRAY, SocialBreakState.EXTRACT])
    def test_a_break_that_teaches_nothing_is_not_a_teaching_break(self, state: SocialBreakState) -> None:
        event = _npc_event(Verb.INTIMIDATE, Outcome.SUCCESS, social_break=state)

        assert social.detect_taught_break(event) is None

    def test_an_event_with_no_social_break_is_not_a_teaching_break(self) -> None:
        event = _npc_event(Verb.PERSUADE, Outcome.SUCCESS)

        assert social.detect_taught_break(event) is None

    @pytest.mark.parametrize("outcome", [Outcome.FAIL, Outcome.PARTIAL])
    def test_only_a_successful_verb_teaches(self, outcome: Outcome) -> None:
        event = _npc_event(Verb.PERSUADE, outcome, social_break=SocialBreakState.YIELD)

        assert social.detect_taught_break(event) is None

    def test_a_non_social_verb_teaches_nothing(self) -> None:
        """A strike cannot break a will, so a ``social_break`` beside one is not a teaching."""
        event = _npc_event(Verb.STRIKE, Outcome.SUCCESS, social_break=SocialBreakState.YIELD)

        assert social.detect_taught_break(event) is None

    def test_a_non_npc_target_teaches_nothing(self) -> None:
        """Only a persona can teach: there is nobody behind an anonymous body to learn from."""
        event = make_event(
            target="player:2",
            verb=Verb.PERSUADE,
            outcome=Outcome.SUCCESS,
            ctx=make_ctx(social_break=SocialBreakState.YIELD),
        )

        assert social.detect_taught_break(event) is None

    def test_a_null_target_teaches_nothing(self) -> None:
        event = make_event(
            target=None,
            verb=Verb.PERSUADE,
            outcome=Outcome.SUCCESS,
            ctx=make_ctx(social_break=SocialBreakState.YIELD, target_kind="none", target_will_pct=None),
        )

        assert social.detect_taught_break(event) is None


class TestPlayerActorPrefix:
    def test_it_mirrors_the_spawners_player_id_space(self) -> None:
        """``game/floors/floor_spawner.gd`` mints ``player:<peer_id>`` for every player body."""
        assert social.PLAYER_ACTOR_PREFIX == "player:"


class TestIsPlayerActor:
    """A positive prefix test: any actor outside the player id space is a non-player (#860)."""

    def test_a_player_body_is_a_player(self) -> None:
        assert social.is_player_actor("player:1") is True

    @pytest.mark.parametrize("actor", ["npc:persona:1:0", "enemy:boss", "enemy:miniboss:ev-1", "persona:1:0", ""])
    def test_every_other_id_space_is_not(self, actor: str) -> None:
        assert social.is_player_actor(actor) is False


class TestPersonaIdFromActor:
    def test_it_strips_the_npc_prefix_from_a_persona_backed_actor(self) -> None:
        assert social.persona_id_from_actor("npc:persona:3:1") == "persona:3:1"

    def test_an_anonymous_npc_names_no_persona(self) -> None:
        """``Arena`` still mints room-derived ids for a spawn the floor gave no persona."""
        assert social.persona_id_from_actor("npc:room1-2:0") is None

    def test_a_non_npc_actor_names_no_persona(self) -> None:
        assert social.persona_id_from_actor("player:1") is None

    def test_a_missing_actor_names_no_persona(self) -> None:
        assert social.persona_id_from_actor(None) is None


class TestActorFromPersonaId:
    def test_it_is_the_exact_reverse_of_persona_id_from_actor(self) -> None:
        assert social.actor_from_persona_id("persona:3:1") == "npc:persona:3:1"
        assert social.persona_id_from_actor(social.actor_from_persona_id("persona:3:1")) == "persona:3:1"


class TestBestedBreakStates:
    def test_bested_means_yield_or_follow_and_nothing_else(self) -> None:
        """One shared constant for both questions that read it; pinned so neither consumer drifts alone."""
        assert frozenset({SocialBreakState.YIELD, SocialBreakState.FOLLOW}) == social.BESTED_BREAK_STATES


class TestMinibossEventIdFromActor:
    def test_it_strips_the_miniboss_prefix(self) -> None:
        assert social.miniboss_event_id_from_actor("enemy:miniboss:event:5:0") == "event:5:0"

    @pytest.mark.parametrize("actor", ["npc:persona:x", "player:1", "enemy:miniboss:", None])
    def test_anybody_else_names_no_event(self, actor: str | None) -> None:
        assert social.miniboss_event_id_from_actor(actor) is None


MINIBOSS_TARGET = "enemy:miniboss:0"


def _besting(verb: Verb, outcome: Outcome = Outcome.SUCCESS, target: str = MINIBOSS_TARGET, **ctx: object) -> Event:
    return make_event(actor="player:1", target=target, verb=verb, outcome=outcome, ctx=make_ctx(floor=5, **ctx))


class TestSocialBestsMiniboss:
    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE])
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    def test_a_yield_or_follow_on_the_bravest_bests_it(self, verb: Verb, state: SocialBreakState) -> None:
        assert social.social_bests_miniboss(_besting(verb, social_break=state)) is True

    @pytest.mark.parametrize("state", [SocialBreakState.FLEE, SocialBreakState.EXTRACT, SocialBreakState.BETRAY])
    def test_a_flee_extract_or_betray_bests_nothing(self, state: SocialBreakState) -> None:
        """The bravest that fled, was emptied, or turned is gone or still fighting, not bested."""
        assert social.social_bests_miniboss(_besting(Verb.PERSUADE, social_break=state)) is False

    def test_no_social_break_bests_nothing(self) -> None:
        assert social.social_bests_miniboss(_besting(Verb.PERSUADE)) is False

    def test_a_non_social_verb_bests_nothing(self) -> None:
        assert social.social_bests_miniboss(_besting(Verb.STRIKE, social_break=SocialBreakState.YIELD)) is False

    @pytest.mark.parametrize("outcome", [Outcome.FAIL, Outcome.PARTIAL])
    def test_only_a_successful_verb_bests(self, outcome: Outcome) -> None:
        event = _besting(Verb.PERSUADE, outcome, social_break=SocialBreakState.YIELD)

        assert social.social_bests_miniboss(event) is False

    @pytest.mark.parametrize("target", ["npc:persona:3:0", "player:1"])
    def test_a_target_outside_the_miniboss_id_space_bests_nothing(self, target: str) -> None:
        event = _besting(Verb.PERSUADE, target=target, social_break=SocialBreakState.YIELD)

        assert social.social_bests_miniboss(event) is False


class TestLearnsByWatching:
    """Only an NPC folds an event it merely watched into its own windows (D-NPC, #773)."""

    def test_an_npc_learns_by_watching(self) -> None:
        assert social.learns_by_watching("npc:persona:1") is True

    @pytest.mark.parametrize("actor", ["player:1", "enemy:hollow-1", "enemy:miniboss:e1"])
    def test_a_player_or_hostile_does_not(self, actor: str) -> None:
        assert social.learns_by_watching(actor) is False


class TestIsHostileOrNpc:
    """The miner's negative test: only ``enemy:`` and ``npc:`` ids are refused (#773)."""

    @pytest.mark.parametrize("actor", ["enemy:hollow-1", "enemy:boss", "enemy:miniboss:e1", "npc:persona:1"])
    def test_a_hostile_or_npc_body_is_one(self, actor: str) -> None:
        assert social.is_hostile_or_npc(actor) is True

    @pytest.mark.parametrize("actor", ["player:1", "player", "actor:7"])
    def test_a_player_or_an_unprefixed_id_is_not(self, actor: str) -> None:
        assert social.is_hostile_or_npc(actor) is False


class TestBossAndUnidentifiedConstants:
    """The two ids ``domain.social`` mirrors from the game for the invention gate (#869)."""

    def test_the_boss_is_exactly_the_game_spawners_id(self) -> None:
        assert social.BOSS_ACTOR_ID == "enemy:boss"

    def test_an_unidentified_body_is_named_by_actor_gds_fallback(self) -> None:
        assert social.UNIDENTIFIED_ACTOR_PREFIX == "actor:"


class TestIsNonBossHostile:
    """An ``enemy:`` id other than exactly ``enemy:boss`` is never owed a grant."""

    @pytest.mark.parametrize(
        "actor", ["enemy:room:3:2:0", "enemy:miniboss:ev-1", "enemy:boss:2", "enemy:", "enemy:miniboss:"]
    )
    def test_a_hostile_other_than_the_boss_is_one(self, actor: str) -> None:
        assert social.is_non_boss_hostile(actor) is True

    @pytest.mark.parametrize("actor", ["player:1", "player:", "enemy:boss", "npc:persona:1:0", "actor:123", ""])
    def test_a_player_the_boss_an_npc_or_an_unknown_body_is_not(self, actor: str) -> None:
        assert social.is_non_boss_hostile(actor) is False

    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    def test_a_body_that_may_invent_is_never_one(self, actor: str) -> None:
        """A change to who may invent (#869) cannot leave a body that invents refused its own grants."""
        assert social.invention_withheld_kind(actor) is None
        assert social.is_non_boss_hostile(actor) is False


class TestInventionWithheldKind:
    """The allowlist that fails closed: only ``player:<peer>`` and exactly ``enemy:boss`` may invent (#869)."""

    @pytest.mark.parametrize("actor", ADMITTED_ACTORS)
    def test_a_player_or_the_boss_may_invent(self, actor: str) -> None:
        assert social.invention_withheld_kind(actor) is None

    @pytest.mark.parametrize(("kind", "actor"), REFUSED_ACTORS)
    def test_every_other_id_is_refused_with_its_kind(self, kind: str, actor: str) -> None:
        assert social.invention_withheld_kind(actor) == kind

    @pytest.mark.parametrize("actor", ["actor:123", "player", "guest:1"])
    def test_the_gate_is_not_the_miners_denylist(self, actor: str) -> None:
        """``is_hostile_or_npc`` lets these through on purpose; the gate refuses them."""
        assert social.is_hostile_or_npc(actor) is False
        assert social.invention_withheld_kind(actor) is not None

    def test_every_kind_is_one_of_the_closed_set(self) -> None:
        closed = {
            social.ACTOR_KIND_MINIBOSS,
            social.ACTOR_KIND_ENEMY,
            social.ACTOR_KIND_NPC,
            social.ACTOR_KIND_UNIDENTIFIED,
            social.ACTOR_KIND_OTHER,
        }

        kinds = {social.invention_withheld_kind(actor) for _, actor in REFUSED_ACTORS}

        assert kinds == closed
        assert set(WITHHELD_KINDS) == closed


class TestOfferWithheldKind:
    """The level-up offer admits ``player:<peer>`` only: the invention allowlist less the boss (#879)."""

    @pytest.mark.parametrize("actor", OFFER_ADMITTED_ACTORS)
    def test_a_player_may_ask_for_an_offer(self, actor: str) -> None:
        assert social.offer_withheld_kind(actor) is None

    def test_the_boss_is_refused_as_its_own_kind(self) -> None:
        assert social.offer_withheld_kind("enemy:boss") == "boss"
        assert social.ACTOR_KIND_BOSS == "boss"

    @pytest.mark.parametrize(("kind", "actor"), [("boss", "enemy:boss"), *REFUSED_ACTORS])
    def test_every_other_id_is_refused_with_its_kind(self, kind: str, actor: str) -> None:
        """Over ``REFUSED_ACTORS``, ``""`` included: only the pure predicate ever sees the empty id."""
        assert social.offer_withheld_kind(actor) == kind

    def test_an_enemy_boss_lookalike_is_an_enemy(self) -> None:
        assert social.offer_withheld_kind("enemy:boss:2") == social.ACTOR_KIND_ENEMY

    def test_the_kinds_are_the_invention_five_plus_boss(self) -> None:
        kinds = {social.offer_withheld_kind(actor) for _, actor in OFFER_REFUSED_ACTORS}

        assert kinds == set(WITHHELD_KINDS) | {social.ACTOR_KIND_BOSS}

    def test_the_player_kind_is_the_sender_label_for_an_admitted_player_never_a_withheld_kind(self) -> None:
        assert social.ACTOR_KIND_PLAYER == "player"
        kinds = {social.offer_withheld_kind(actor) for _, actor in OFFER_REFUSED_ACTORS}
        kinds |= {social.offer_withheld_kind(actor) for actor in OFFER_ADMITTED_ACTORS}

        assert social.ACTOR_KIND_PLAYER not in kinds
