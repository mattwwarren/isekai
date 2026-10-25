"""Unit tests for `api/link_replay.py` helpers not exercised through the socket."""

from __future__ import annotations

from isekai_oracle.api.link_replay import replay_key


class TestReplayKey:
    """`replay_key` guards `death` and `panel_resolved` against replay.

    A colon-joined key was ambiguous: an actor id carrying its own colon
    (`player:...`, `persona:...`) can shift the field boundary a naive
    `f"{a}:{b}:{c}"` join relies on, so two genuinely different frames can
    join into the same string (codex review #319 round 2)."""

    def test_a_colon_bearing_field_cannot_shift_the_boundary_into_its_neighbour(self) -> None:
        """`"a:b" + ":" + "1" + ":" + "c" + ":" + "1" + ":" + "1"` and
        `"a" + ":" + "b:1:c" + ":" + "1" + ":" + "1"` are the same string --
        `"a:b:1:c:1:1"` -- under a colon join, even though the second tuple's
        `actor` is a real player id (`"a"`) and its `floor`-position value
        (`"b:1:c"`) is not what the first tuple's `floor` (`1`) was. json
        list encoding keeps each element distinct instead."""
        first = replay_key("death", "W", "a:b", 1, "c", 1, 1)
        second = replay_key("death", "W", "a", "b:1:c", 1, 1)

        assert first != second

    def test_the_same_fields_produce_the_same_key(self) -> None:
        assert replay_key("death", "W", "player:1", 3, "npc:2", 9000, 1) == replay_key(
            "death", "W", "player:1", 3, "npc:2", 9000, 1
        )

    def test_death_and_panel_resolved_keys_never_collide_on_the_same_fields(self) -> None:
        assert replay_key("death", "W", "player:1", 3, "npc:2", 9000, 1) != replay_key(
            "panel_resolved", "W", "player:1", 3, "npc:2", 9000, 1
        )
