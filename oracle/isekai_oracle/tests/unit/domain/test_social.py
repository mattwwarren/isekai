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

NPC_TARGET = "npc:persona:1:0"


def _npc_event(verb: Verb, outcome: Outcome, **ctx_overrides: object) -> Event:
    return make_event(target=NPC_TARGET, verb=verb, outcome=outcome, ctx=make_ctx(**ctx_overrides))


class TestDetectTaughtBreak:
    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE])
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    def test_a_teaching_break_is_detected_for_every_social_verb(
        self, verb: Verb, state: SocialBreakState
    ) -> None:
        event = _npc_event(verb, Outcome.SUCCESS, social_break=state)

        assert social.detect_taught_break(event) == state

    @pytest.mark.parametrize(
        "state", [SocialBreakState.FLEE, SocialBreakState.BETRAY, SocialBreakState.EXTRACT]
    )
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
            ctx=make_ctx(
                social_break=SocialBreakState.YIELD, target_kind="none", target_will_pct=None
            ),
        )

        assert social.detect_taught_break(event) is None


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
