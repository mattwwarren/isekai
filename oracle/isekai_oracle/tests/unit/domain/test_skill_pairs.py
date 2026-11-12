"""Which held-skill pairs one event contributes to the fuse count (RFC 0015 A5, D-FUSE).

``pairs_for_event`` is pure, so the three signals (same-resolution fires, the
infused-type rule, and a chain link read from the persisted window) and the
exclusions are exercised here without a database.
"""

from __future__ import annotations

import dataclasses
from collections.abc import Sequence
from datetime import UTC, datetime, timedelta

from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.event import Event, EventCtx
from isekai_oracle.domain.skill_pairs import (
    HeldSkill,
    canonical_pair,
    count_pairs,
    held_from_document,
    pairs_for_event,
    structurally_fusable,
)
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.tests.helpers.effects import make_chain, make_simple, make_skill_doc
from isekai_oracle.tests.helpers.events import make_ctx, make_turn_event

ACTOR = "player:peer-1"
EPOCH = datetime(2026, 1, 1, tzinfo=UTC)


def _held(
    skill_id: str,
    motif_id: str,
    *,
    minutes: int = 0,
    lineage: tuple[str, ...] = (),
    damage_types: frozenset[str] = frozenset(),
) -> HeldSkill:
    """A held skill granted ``minutes`` after the epoch."""
    return HeldSkill(
        id=skill_id,
        motif_id=motif_id,
        granted_at=EPOCH + timedelta(minutes=minutes),
        lineage=lineage,
        damage_types=damage_types,
    )


def _fired(turn: int, *skill_ids: str, verb: Verb = Verb.DODGE, ctx: EventCtx | None = None) -> Event:
    return make_turn_event(turn, actor=ACTOR, skills_fired=list(skill_ids), verb=verb, ctx=ctx or make_ctx())


def _world(*skills: HeldSkill) -> dict[str, HeldSkill]:
    return {skill.id: skill for skill in skills}


A = _held("skill:a", "motif:a", minutes=0)
B = _held("skill:b", "motif:b", minutes=1)
C = _held("skill:c", "motif:c", minutes=2)


class TestSameResolution:
    def test_same_resolution_pair_counts_once_per_event(self) -> None:
        event = _fired(1, "skill:a", "skill:b")

        pairs = pairs_for_event(event, _world(A, B))

        assert pairs == {("skill:a", "skill:b")}

    def test_three_fired_skills_make_three_pairs(self) -> None:
        event = _fired(1, "skill:a", "skill:b", "skill:c")

        pairs = pairs_for_event(event, _world(A, B, C))

        assert pairs == {("skill:a", "skill:b"), ("skill:a", "skill:c"), ("skill:b", "skill:c")}

    def test_unordered_pair_stored_elder_first_by_granted_at_then_id(self) -> None:
        later_first = _held("skill:z", "motif:z", minutes=0)
        tied = _held("skill:y", "motif:y", minutes=0)

        assert canonical_pair(A, B) == ("skill:a", "skill:b")
        assert canonical_pair(B, A) == ("skill:a", "skill:b")
        assert canonical_pair(later_first, tied) == ("skill:y", "skill:z")
        assert canonical_pair(tied, later_first) == ("skill:y", "skill:z")

    def test_ids_not_held_or_held_by_another_actor_are_ignored(self) -> None:
        event = _fired(1, "skill:a", "skill:ghost", "skill:b")

        pairs = pairs_for_event(event, _world(A, B))

        assert pairs == {("skill:a", "skill:b")}

    def test_five_replayed_cofire_events_reach_the_count_and_four_do_not(self) -> None:
        held = _world(A, B)
        events = [_fired(turn, "skill:a", "skill:b") for turn in range(FUSE_PAIR_COUNT)]

        reached = count_pairs(events, held)
        short = count_pairs(events[:-1], held)

        assert reached[("skill:a", "skill:b")] == FUSE_PAIR_COUNT
        assert short[("skill:a", "skill:b")] == FUSE_PAIR_COUNT - 1


class TestInfusedType:
    def test_infused_type_pair_counts_even_when_other_skill_did_not_fire(self) -> None:
        heat = _held("skill:heat", "motif:heat", minutes=1, damage_types=frozenset({"heat"}))
        event = _fired(1, "skill:a", ctx=make_ctx(infused_type=DamageType.HEAT))

        pairs = pairs_for_event(event, _world(A, heat))

        assert pairs == {("skill:a", "skill:heat")}

    def test_infused_and_cofire_signals_count_the_pair_once_per_event(self) -> None:
        heat = _held("skill:heat", "motif:heat", minutes=1, damage_types=frozenset({"heat"}))
        event = _fired(1, "skill:a", "skill:heat", ctx=make_ctx(infused_type=DamageType.HEAT))

        counts = count_pairs([event], _world(A, heat))

        assert counts == {("skill:a", "skill:heat"): 1}

    def test_infused_rule_needs_a_simple_effect_damage_type_equal_to_ctx_infused_type(self) -> None:
        chill = _held("skill:chill", "motif:chill", minutes=1, damage_types=frozenset({"chill"}))
        untyped = _held("skill:plain", "motif:plain", minutes=2)
        event = _fired(1, "skill:a", ctx=make_ctx(infused_type=DamageType.HEAT))

        assert pairs_for_event(event, _world(A, chill, untyped)) == set()

    def test_held_from_document_reads_simple_effect_damage_types_and_chains(self) -> None:
        document = make_skill_doc(
            [
                make_simple(damage_type="heat"),
                make_simple(),
                make_chain(**{"from": "dodge", "to": "strike", "window_turns": 2}),
            ],
            id="skill:doc",
            lineage=["skill:root"],
        )

        held = held_from_document("skill:doc", "motif:doc", EPOCH, document)

        assert held.damage_types == frozenset({"heat"})
        assert held.chains == (("dodge", "strike", 2),)
        assert held.lineage == ("skill:root",)


def _chain_skill(window_turns: int = 2) -> HeldSkill:
    base = _held("skill:chain", "motif:chain", minutes=0)
    return dataclasses.replace(base, chains=((Verb.DODGE, Verb.STRIKE, window_turns),))


def _from_event(turn: int, *skill_ids: str, verb: Verb = Verb.DODGE) -> Event:
    return _fired(turn, *skill_ids, verb=verb)


def _to_event(turn: int, *skill_ids: str, verb: Verb = Verb.STRIKE) -> Event:
    return _fired(turn, *skill_ids, verb=verb)


class TestChainLink:
    def test_chain_link_counts_when_to_fires_within_window_turns(self) -> None:
        chain = _chain_skill(window_turns=2)
        follower = _held("skill:follow", "motif:follow", minutes=1)
        window: Sequence[Event] = [_from_event(1, "skill:chain")]

        within = pairs_for_event(_to_event(3, "skill:follow"), _world(chain, follower), window)
        next_turn = pairs_for_event(_to_event(2, "skill:follow"), _world(chain, follower), window)

        assert within == {("skill:chain", "skill:follow")}
        assert next_turn == {("skill:chain", "skill:follow")}

    def test_chain_link_ignores_non_chain_skill_firing_on_the_from_verb(self) -> None:
        chain = _chain_skill()
        follower = _held("skill:follow", "motif:follow", minutes=1)
        bystander = _held("skill:by", "motif:by", minutes=2)
        window = [_from_event(1, "skill:by")]

        pairs = pairs_for_event(_to_event(2, "skill:follow"), _world(chain, follower, bystander), window)

        assert pairs == set()

    def test_chain_link_out_of_window_wrong_verb_or_missing_actor_turn_does_not_count(self) -> None:
        chain = _chain_skill(window_turns=2)
        follower = _held("skill:follow", "motif:follow", minutes=1)
        world = _world(chain, follower)
        from_event = _from_event(1, "skill:chain")

        out_of_window = pairs_for_event(_to_event(4, "skill:follow"), world, [from_event])
        same_turn = pairs_for_event(_to_event(1, "skill:follow"), world, [from_event])
        wrong_to_verb = pairs_for_event(_to_event(2, "skill:follow", verb=Verb.BLOCK), world, [from_event])
        wrong_from_verb = pairs_for_event(
            _to_event(2, "skill:follow"), world, [_from_event(1, "skill:chain", verb=Verb.BLOCK)]
        )
        unstamped_from = from_event.model_copy(update={"actor_turn": None})
        unstamped_to = _to_event(2, "skill:follow").model_copy(update={"actor_turn": None})
        missing_from_turn = pairs_for_event(_to_event(2, "skill:follow"), world, [unstamped_from])
        missing_to_turn = pairs_for_event(unstamped_to, world, [from_event])

        assert out_of_window == same_turn == wrong_to_verb == wrong_from_verb == set()
        assert missing_from_turn == missing_to_turn == set()

    def test_chain_link_is_deterministic_under_reordered_input(self) -> None:
        chain = _chain_skill(window_turns=3)
        follower = _held("skill:follow", "motif:follow", minutes=1)
        other = _held("skill:other", "motif:other", minutes=2)
        world = _world(chain, follower, other)
        window = [_from_event(1, "skill:chain"), _from_event(2, "skill:chain"), _to_event(3, "skill:follow")]
        events = [_to_event(3, "skill:follow", "skill:other"), _to_event(4, "skill:follow")]

        forward = count_pairs(events, world, window)
        reverse = count_pairs(list(reversed(events)), world, list(reversed(window)))

        assert forward == reverse
        assert forward[("skill:chain", "skill:follow")] == 2

    def test_another_actors_window_events_never_link(self) -> None:
        chain = _chain_skill()
        follower = _held("skill:follow", "motif:follow", minutes=1)
        foreign = make_turn_event(1, actor="player:other", skills_fired=["skill:chain"], verb=Verb.DODGE)

        pairs = pairs_for_event(_to_event(2, "skill:follow"), _world(chain, follower), [foreign])

        assert pairs == set()


class TestExclusions:
    def test_excluded_pairs_are_not_counted_lineage_related_or_shared_motif(self) -> None:
        parent = _held("skill:parent", "motif:p", minutes=0)
        child = _held("skill:child", "motif:c", minutes=1, lineage=("skill:parent",))
        same_motif = _held("skill:twin", "motif:p", minutes=2)
        event = _fired(1, "skill:parent", "skill:child", "skill:twin")

        pairs = pairs_for_event(event, _world(parent, child, same_motif))

        assert pairs == {("skill:child", "skill:twin")}
        assert structurally_fusable(parent, child) is False
        assert structurally_fusable(child, parent) is False
        assert structurally_fusable(parent, same_motif) is False
        assert structurally_fusable(child, same_motif) is True
