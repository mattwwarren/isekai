"""Serialize role boundaries into the prompt that is hashed, logged and replayed.

Legacy prompts remain one user message. New prompts carry their system message
in the same string, so changing instructions also invalidates recorded captures.
Only the prompt builder creates this envelope; player text stays inside its user
content, even if it contains JSON or a forged role delimiter.
"""

from __future__ import annotations

import json
from typing import Any

PREFIX = "isekai-chat-v1\n"


def chat_prompt(*, system: str, user: str, response_schema: dict[str, Any] | None = None) -> str:
    document: dict[str, Any] = {"system": system, "user": user}
    if response_schema is not None:
        document["response_schema"] = response_schema
    return PREFIX + json.dumps(document, ensure_ascii=False, sort_keys=True) + "\n"


def _document(prompt: str) -> dict[str, Any]:
    document = json.loads(prompt[len(PREFIX) :])
    if (
        not isinstance(document, dict)
        or not {"system", "user"} <= document.keys()
        or set(document) - {"system", "user", "response_schema"}
    ):
        msg = "invalid isekai chat prompt"
        raise ValueError(msg)
    if not all(isinstance(document[role], str) for role in ("system", "user")):
        msg = "chat prompt contents must be strings"
        raise ValueError(msg)
    if "response_schema" in document and not isinstance(document["response_schema"], dict):
        msg = "chat prompt response schema must be an object"
        raise ValueError(msg)
    return document


def prompt_messages(prompt: str) -> list[dict[str, str]]:
    if not prompt.startswith(PREFIX):
        return [{"role": "user", "content": prompt}]
    document = _document(prompt)
    return [{"role": role, "content": document[role]} for role in ("system", "user")]


def prompt_response_format(prompt: str) -> dict[str, Any] | None:
    """Keep the decoding schema in the prompt hash and recorded provenance."""
    if not prompt.startswith(PREFIX):
        return None
    schema = _document(prompt).get("response_schema")
    if schema is None:
        return None
    return {"type": "json_schema", "json_schema": {"name": "skill_draft", "strict": True, "schema": schema}}
