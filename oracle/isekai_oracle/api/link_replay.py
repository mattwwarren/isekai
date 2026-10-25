"""Replay keys for the link's frames: the ``ingested_event`` claims a frame with no event id is idempotent on.

A leaf module so ``api/link.py``'s dispatchers and ``api/link_connection.py``'s
``LinkConnection.claim_meditation`` build their keys the same way without
importing each other.
"""

from __future__ import annotations

import json


def replay_key(kind: str, world: str, *parts: object) -> str:
    """Build a replay key that can't alias across fields.

    A colon-joined key is ambiguous: actor ids themselves carry colons
    (``player:...``, ``persona:...``), so two different frames can join into
    the same string. ``json.dumps`` of the field list has no such collision --
    each field stays a distinct array element (codex review #319 round 2).
    """
    return json.dumps([kind, world, *parts])


def epoch_parts(epoch: str | None) -> tuple[str, ...]:
    """The frame's own game-process epoch as trailing replay-key parts, or none at all (#335).

    Absent adds nothing, so a frame from a game before #335 keeps the exact key
    it always had. Read off the frame's payload and nothing else: never off the
    connection or a hello, because the game's ``LinkBuffer`` replays an unacked
    frame ahead of the reconnect's own hello, and a key that depended on which
    of the two landed first would not match its own resend.
    """
    return () if epoch is None else (epoch,)
