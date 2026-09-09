"""Did the bot's play actually earn a skill? (RFC 0001 C6)

The last step of the loop: a headless Godot bot rolls through a few dozen tells,
the oracle mines the pattern and invents something for it, and this asks the
oracle whether that happened. Exit 0 says a skill exists whose trigger is a
motif of the named kind and whose provenance names the events that earned it;
exit 1 says the loop ran and produced nothing, which is a CI failure and not a
crash.

A prefix match on the trigger rather than a literal motif id: the bot plays a
pattern, not a name, and which dodge motif crosses first is a property of the
motif table this command has no business pinning. ``--trigger-kind dodge``
accepts ``dodge_burst`` and ``dodge_then_strike`` alike, and refuses a parry
tree.
"""

from __future__ import annotations

import argparse
import asyncio
import os
from typing import Any

import httpx

DEFAULT_BASE_URL = "http://127.0.0.1:8000"
DEFAULT_WORLD = "world-1"
DEFAULT_TIMEOUT_S = 30.0


class NoMatchingSkillError(Exception):
    """The run granted nothing of the kind asked for. ``main`` prints it and returns 1."""


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Assert the demo loop granted a skill of a given trigger kind.")
    parser.add_argument("--base-url", default=DEFAULT_BASE_URL, help="the running oracle")
    parser.add_argument("--world", default=DEFAULT_WORLD, help="the world the run played in")
    parser.add_argument("--actor", required=True, help="the contract actor id, e.g. player:1")
    parser.add_argument("--trigger-kind", required=True, help="motif id prefix the skill's trigger must carry")
    parser.add_argument(
        "--token",
        default=None,
        help="the shared X-Isekai-Token secret; falls back to $ORACLE_TOKEN, then to empty",
    )
    return parser.parse_args(argv)


async def find_matching_skill(
    client: httpx.AsyncClient, *, world: str, actor: str, trigger_kind: str, token: str
) -> dict[str, Any]:
    """The actor's first skill triggered by a ``trigger_kind`` motif, with provenance.

    The skills route carries its secret as a query parameter rather than the
    ``X-Isekai-Token`` header the floor routes use (``IsekaiTokenQueryDep``), so
    the viewer can open a plain URL -- this command speaks the same dialect.

    One GET is enough: ``Skill.trigger`` is the motif id and
    ``Skill.provenance.event_ids`` sits on the same document, so the separate
    provenance route has nothing to add here.
    """
    response = await client.get(f"/worlds/{world}/actors/{actor}/skills", params={"token": token})
    response.raise_for_status()
    skills: list[dict[str, Any]] = response.json()["skills"]

    for skill in skills:
        if str(skill["trigger"]).startswith(trigger_kind) and skill["provenance"]["event_ids"]:
            return skill

    triggers = ", ".join(str(skill["trigger"]) for skill in skills) or "nothing at all"
    msg = f"{actor} holds no skill triggered by a {trigger_kind} motif with provenance; it holds {triggers}"
    raise NoMatchingSkillError(msg)


async def _lookup(args: argparse.Namespace) -> dict[str, Any]:
    token = args.token if args.token is not None else os.environ.get("ORACLE_TOKEN", "")
    async with httpx.AsyncClient(base_url=args.base_url, timeout=DEFAULT_TIMEOUT_S) as client:
        return await find_matching_skill(
            client, world=args.world, actor=args.actor, trigger_kind=args.trigger_kind, token=token
        )


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        skill = asyncio.run(_lookup(args))
    except NoMatchingSkillError as exc:
        print(f"demo: {exc}")
        return 1
    print(f"demo: {args.actor} earned {skill['name']!r} ({skill['id']}) from {skill['trigger']}")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
