"""Where persona text comes from.

One implementation, ``RecordedPersonaSource``, writes the text a floor is
generated and stored with. The live line is not a second source: it is a job
(RFC 0010 S3). ``floors.service.generate_floor`` enqueues one
``generation_job`` per persona, and ``services.generation_job_service`` asks
the model through the job row and the ``model_call`` provenance trail, then
rewrites that persona's text with ``floors.service.apply_persona_text``. A
model call made here would have neither behind it.

No test may reach a live model at all (D-LLM), so the recorded source is not a
stand-in for production -- it is the only source that exists yet. Its fixture
is a real capture from the LAN model (#40), not authored text.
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
    """Persona text drawn from a recorded model capture, shuffled by seed.

    The fixture is what ``python -m isekai_oracle.invention.record`` wrote: the
    model's raw ``response`` beside its provenance. The reply is parsed here,
    not tidied on disk, so the file stays the observation it is (#40). The
    capture on hand answered with the JSON object the prompt asked for and no
    reasoning tags or code fence around it, so nothing is stripped; a capture
    that shows either is the moment to add that, pinned to the ugly file.
    """

    DEFAULT_PATH = _FIXTURE_DIR / "persona_capture_2026-09-15.json"
    TEXT_MAX_LEN = 400

    def __init__(self, path: Path | None = None) -> None:
        document = json.loads((path or self.DEFAULT_PATH).read_text())
        reply = json.loads(document["response"])
        texts = reply["personas"]
        if not isinstance(texts, list) or not all(isinstance(text, str) and text for text in texts):
            msg = f"{path or self.DEFAULT_PATH}: the captured reply's 'personas' is not a list of non-empty strings"
            raise ValueError(msg)
        self._texts: tuple[str, ...] = tuple(texts)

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
