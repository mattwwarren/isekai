"""The game's offline mirror of the record says what the oracle says.

RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538), B3. The
offline sandbox keeps its own record (``game/run/local_record.gd``) and mints
its own record rumors (``game/floors/record_rumors.gd``), because D-SPLIT keeps
the two runtimes independent. Independent is not free to differ: the strings
are the operator's wording and the bounds are ``run_record``'s caps. This test
reads both GDScript files from the checkout and holds every shared constant,
by name and value, to the Python one, so a rewording or a retuned cap on one
side alone fails here.

The Rite pick is deliberately not compared: the game picks from the sorted
names on a string hash, not Python's ``random.Random``, so parity is identical
strings and ids rather than an identical pick.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from isekai_oracle.contract import floor as floor_contract
from isekai_oracle.contract import skill as skill_contract
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.domain import run_record
from isekai_oracle.floors import curves, rumors

GAME_ROOT = CONTRACT_ROOT.parent / "game"
RECORD_RUMORS_GD = GAME_ROOT / "floors" / "record_rumors.gd"
LOCAL_RECORD_GD = GAME_ROOT / "run" / "local_record.gd"

_STRING_CONST = re.compile(r'^const (\w+) := "(.*)"$', re.MULTILINE)
_INT_CONST = re.compile(r"^const (\w+) := ([\d_]+)$", re.MULTILINE)

RUMOR_STRINGS = (
    "RECORD_TEMPLATE_DEPTH",
    "RECORD_TEMPLATE_RITE",
    "RECORD_TEMPLATE_DEATH_BLAMED",
    "RECORD_TEMPLATE_DEATH_UNSAID",
    "RECORD_TEMPLATE_DEATH_UNBLAMED",
    "RECORD_TEMPLATE_BRAVEST_BESTED",
    "RECORD_RITE_KIND",
    "PLAYER_SUBJECT",
)

RECORD_BOUNDS: dict[str, int] = {
    "VERSION": run_record.RECORD_VERSION,
    "MAX_RITES": run_record.MAX_RITES,
    "MAX_KILLED_PER_FLOOR": run_record.MAX_KILLED_PER_FLOOR,
    "MAX_KILLED_TOTAL": run_record.MAX_KILLED_TOTAL,
    "MAX_KILLERS": run_record.MAX_KILLERS,
    "MAX_RECORD_CHARS": run_record.MAX_RECORD_CHARS,
    "ID_MAX_LEN": run_record.ID_MAX_LEN,
    "NAME_MAX_LEN": floor_contract.PERSONA_NAME_MAX_LEN,
}
"""Each GDScript bound and the Python value it mirrors. ``VERSION`` is ``RECORD_VERSION`` there."""


def _read(path: Path) -> str:
    # Fails rather than skips: the oracle job checks out the whole repo, so a
    # missing file is a moved or renamed mirror, which is exactly the drift.
    assert path.is_file(), f"{path} is missing: the offline mirror moved or was renamed"
    return path.read_text(encoding="utf-8")


def _strings(path: Path) -> dict[str, str]:
    return dict(_STRING_CONST.findall(_read(path)))


def _ints(path: Path) -> dict[str, int]:
    return {name: int(value) for name, value in _INT_CONST.findall(_read(path))}


@pytest.mark.parametrize("name", RUMOR_STRINGS)
def test_the_record_rumor_strings_match(name: str) -> None:
    game = _strings(RECORD_RUMORS_GD)
    assert name in game, f"record_rumors.gd has no `const {name} := \"...\"`"
    assert game[name] == getattr(rumors, name)


def test_the_rumor_caps_match() -> None:
    game = _ints(RECORD_RUMORS_GD)
    assert game.get("RUMOR_COUNT_MAX") == curves.RUMOR_COUNT_MAX
    assert game.get("PERSONA_RUMOR_CAP") == rumors.MAX_RUMORS_PER_PERSONA


@pytest.mark.parametrize(("name", "expected"), sorted(RECORD_BOUNDS.items()))
def test_the_record_bounds_match(name: str, expected: int) -> None:
    game = _ints(LOCAL_RECORD_GD)
    assert name in game, f"local_record.gd has no `const {name} := <int>`"
    assert game[name] == expected


def test_the_name_bound_covers_skill_names_too() -> None:
    assert _ints(LOCAL_RECORD_GD).get("NAME_MAX_LEN") == skill_contract.SKILL_NAME_MAX_LEN


def test_the_killer_labels_match() -> None:
    game = _strings(LOCAL_RECORD_GD)
    assert game.get("KILLER_PLAYER") == run_record.KILLER_PLAYER
    assert game.get("KILLER_ENEMY") == run_record.KILLER_ENEMY
    assert game.get("KILLER_NPC") == run_record.KILLER_NPC
