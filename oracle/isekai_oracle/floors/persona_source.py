"""Where persona text comes from.

A7 ships exactly one implementation, ``RecordedPersonaSource``. The live
counterpart belongs to A5 (the job table that lets a restart re-drive an
unfinished call, D-TEMPLATE) and C2 (provenance logging and the record
command, D-LLM); building a narrow live client here would land a model call
with no job row and no provenance trail behind it.

No test may reach a live model at all (D-LLM), so the recorded source is not a
stand-in for production -- it is the only source that exists yet.
"""

from __future__ import annotations

import json
import random
import zlib
from dataclasses import dataclass
from itertools import cycle, islice
from pathlib import Path
from typing import Protocol

_FIXTURE_DIR = Path(__file__).resolve().parents[1] / "tests" / "fixtures" / "floor_gen"


@dataclass(frozen=True)
class PersonaFlavor:
    """What the floor knows about a persona before its text exists.

    A live source will condition its prompt on all of this; the recorded
    source folds ``floor``/``room_kind`` into its selection seed so a
    different flavor deterministically picks a different entry, but has no
    prompt to condition on ``archetype``/``rumor_hints``.
    """

    floor: int
    room_kind: str
    archetype: str
    rumor_hints: tuple[str, ...]


class PersonaSource(Protocol):
    def personas(self, seed: int, count: int, flavor: PersonaFlavor) -> list[str]:
        """Return exactly ``count`` persona texts, deterministic in ``seed``."""
        ...


class RecordedPersonaSource:
    """Persona text drawn from a recorded fixture, shuffled by seed."""

    DEFAULT_PATH = _FIXTURE_DIR / "persona_placeholder.json"
    TEXT_MAX_LEN = 400

    def __init__(self, path: Path | None = None) -> None:
        document = json.loads((path or self.DEFAULT_PATH).read_text())
        self._texts: tuple[str, ...] = tuple(document["personas"])

    def personas(self, seed: int, count: int, flavor: PersonaFlavor) -> list[str]:
        pool = list(self._texts)
        # crc32 on a formatted string, not hash() on a tuple/str: hash() of a
        # str is salted per-process (PYTHONHASHSEED), which would make the
        # same (seed, flavor) select different personas across runs.
        flavor_material = f"{flavor.floor}:{flavor.room_kind}".encode()
        random.Random(seed ^ zlib.crc32(flavor_material)).shuffle(pool)
        # Cycled rather than truncated: a caller asking for more personas than
        # the fixture holds should get repeats, not a short list that silently
        # violates the count it asked for.
        return list(islice(cycle(pool), count))
