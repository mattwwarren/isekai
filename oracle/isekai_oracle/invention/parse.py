"""Read a skill document out of whatever the model wrapped it in.

Instruction-following is not a guarantee, so the parser assumes prose and a
code fence and works anyway. What it does not assume is that the model got the
provenance right: five fields are overwritten from the crossing that fired,
unconditionally, because a wrong id or a wrong event list is a lie the
validator has no way to catch.
"""

from __future__ import annotations

import json
import re
from collections.abc import Sequence
from typing import Any
from uuid import uuid4

from pydantic import JsonValue

from isekai_oracle.contract.skill import Provenance

_FENCE = re.compile(r"```(?:json)?\s*(?P<body>.*?)\s*```", re.DOTALL | re.IGNORECASE)


def strip_wrapper(text: str) -> str:
    """The JSON object inside ``text``, with any fence or surrounding prose removed."""
    fenced = _FENCE.search(text)
    candidate = fenced.group("body") if fenced else text

    start = candidate.find("{")
    end = candidate.rfind("}")
    if start == -1 or end <= start:
        msg = f"no JSON object found in the model's reply: {text[:120]!r}"
        raise ValueError(msg)
    return candidate[start : end + 1]


def parse_text_reply(raw: str) -> str:
    """The one ``text`` field a spoken-line prompt asks for, out of whatever prose wrapped it.

    Shared by the replacement persona and the taunt, which ask for the same
    one-key object. Reuses ``strip_wrapper`` rather than re-deriving the fence
    handling: a model that wraps a skill in prose wraps a line the same way.
    """
    parsed: dict[str, Any] = json.loads(strip_wrapper(raw))
    text = parsed.get("text")
    if not isinstance(text, str) or not text.strip():
        msg = "the reply carried no text"
        raise ValueError(msg)
    return text


def parse_line_reply(raw: str) -> str:
    """``parse_text_reply``'s one ``text`` field, as one line: a floor's name (RFC 0010 A3), an account paragraph (A4).

    Every run of whitespace, a newline included, collapses to one space: a name
    is said in passing, and an account is one paragraph. Nothing is cut: text
    over its bound is rejected by the caller's contract check (``PersonaName``,
    ``Account``), never truncated here.
    """
    return " ".join(parse_text_reply(raw).split())


def parse_skill_document(
    raw: str,
    *,
    provenance: Provenance,
    lineage: Sequence[str] = (),
) -> dict[str, JsonValue]:
    """The model's document with the pipeline's own five fields written over the top.

    ``provenance`` arrives as the contract model rather than as four loose
    strings: it is the same document the skill will be validated against, so
    building it here by hand would be a second definition of a shape that
    already exists -- and four same-typed positional facts is exactly the
    signature a caller silently transposes.

    ``lineage`` is the caller's, not the model's: an evolution passes its
    parent's ancestry plus the parent, and a first-generation grant passes
    nothing. Either way it is overwritten, because a model that invents a
    lineage is inventing a history the oracle already knows.

    An unset ``taught_by`` is dropped rather than written as an explicit null,
    which is what keeps every capture recorded before C4 valid against the
    provenance shape. That drop is ``ContractModel``'s, not this call's: it
    used to be a local ``exclude_none=True`` here, which left every other
    serializing call site emitting the null this one avoided (#104).
    """
    # strip_wrapper returns a brace-delimited slice, so json.loads yields a
    # mapping or raises -- there is no third case to guard against here.
    parsed: dict[str, Any] = json.loads(strip_wrapper(raw))
    document: dict[str, JsonValue] = dict(parsed)
    document["id"] = f"skill:{uuid4()}"
    document["trigger"] = provenance.motif_id
    document["lineage"] = list(lineage)
    document["provenance"] = provenance.model_dump(mode="json")
    document["proficiency"] = 0.0
    return document
