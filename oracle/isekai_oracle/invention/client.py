"""Where a completion comes from: a recorded capture, or the live endpoint (D-LLM).

``RecordedModelClient`` is the only one a test may reach. It is keyed by the
hash of the prompt rather than by a name a test picks, so a capture goes stale
the moment the prompt builder changes -- a missing fixture naming its hash is
the intended failure, not an inconvenience to route around.

Behind that exact key sits one deliberate loosening, and only one: a capture
filed under the motif the prompt is about (RFC 0001 C6). It is opt-in because
ordinary recorded clients must fail closed when a prompt has no exact capture;
only the demo loop plays a game whose prompt carries that run's own attribute
profile and skill list and hashes to something nobody could have recorded in
advance. In that explicitly enabled mode the loop grants the skill that pattern
earns, and an exact capture still wins wherever one exists.
"""

from __future__ import annotations

import copy
import hashlib
import json
import logging
import re
from collections.abc import Mapping
from pathlib import Path
from typing import Any, Protocol

import httpx
import jsonschema

from isekai_oracle.core.config import Settings
from isekai_oracle.core.http_client import http_client
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.invention.messages import prompt_messages, prompt_response_format
from isekai_oracle.invention.prompt import MOTIF_SECTION_HEADING
from isekai_oracle.invention.schema import rotation_output_schema

FIXTURE_DIR = Path(__file__).resolve().parents[1] / "tests" / "fixtures" / "invention"
HASH_LENGTH = 16
BY_MOTIF_DIRNAME = "by_motif"

LOGGER = logging.getLogger(__name__)

NON_THINKING_MODEL_OPTIONS: dict[str, object] = {
    "max_tokens": 256,
    "reasoning_effort": "none",
}
"""Bound short generation and disable reasoning through LM Studio's API.

Verified on Qwen and Gemma: chat_template_kwargs.enable_thinking was ignored
by the deployed server. Keep sampling defaults model-neutral; callers choose
only the work's output budget and whether it needs reasoning.
"""

SKILL_MODEL_OPTIONS: dict[str, object] = {"max_tokens": 768, "reasoning_effort": "none"}
"""768 per docs/evaluations/2026-10-05-completion-budget.md: 1.5x the 512 a widened prompt truncated at (#495)."""

MINING_MODEL_OPTIONS: dict[str, object] = {**NON_THINKING_MODEL_OPTIONS, "max_tokens": 512}
"""Mining's non-thinking profile: a motif document is a few hundred tokens at most.

A reasoning model otherwise burns its budget thinking and the call times out.
The cap is ``SKILL_MODEL_OPTIONS``'s, because a motif's ``steps`` list is
unbounded and the shared 256 could truncate a multi-step motif. The mining
prompt is a bare string, so no ``response_format`` is sent.
"""

BACKFILL_MODEL_OPTIONS: dict[str, object] = {
    **NON_THINKING_MODEL_OPTIONS,
    "response_format": {
        "type": "json_schema",
        "json_schema": {
            "name": "replacement_line",
            "strict": True,
            "schema": {
                "type": "object",
                "properties": {"text": {"type": "string"}},
                "required": ["text"],
                "additionalProperties": False,
            },
        },
    },
}

TAUNT_MODEL_OPTIONS: dict[str, object] = {
    **NON_THINKING_MODEL_OPTIONS,
    "response_format": {
        "type": "json_schema",
        "json_schema": {
            "name": "taunt_line",
            "strict": True,
            "schema": {
                "type": "object",
                "properties": {"text": {"type": "string"}},
                "required": ["text"],
                "additionalProperties": False,
            },
        },
    },
}
"""``BACKFILL_MODEL_OPTIONS``'s shape under its own schema name, so a live capture says which line it wrote."""

PERSONA_MODEL_OPTIONS: dict[str, object] = {
    **NON_THINKING_MODEL_OPTIONS,
    "response_format": {
        "type": "json_schema",
        "json_schema": {
            "name": "persona_line",
            "strict": True,
            "schema": {
                "type": "object",
                "properties": {"text": {"type": "string"}},
                "required": ["text"],
                "additionalProperties": False,
            },
        },
    },
}
"""A generated persona's live line (RFC 0010 S3): ``TAUNT_MODEL_OPTIONS``'s shape under its own schema name."""


def rotation_model_options(max_moves: int) -> dict[str, object]:
    """The rotation grammar's request options (RFC 0010 A5): the non-thinking profile and the derived schema.

    A function rather than a constant like its siblings: the budget is
    ``floors.rotation_moves.MOVE_BUDGET``, and this package imports nothing
    from ``floors/`` (importing it would load ``floors.service`` with this
    module). The schema is request-side only, outside the prompt hash as the
    other kinds' are, and narrows what the model may return; the validator
    still judges every reply. It always lists the lean (D-LEAN in
    ARCHITECTURE.md), its types narrowed to the enabled
    ones and its optional halves stripped of the null branch pydantic adds;
    whether a lean may land, and whether it says anything, is the validator's.
    """
    return {
        **NON_THINKING_MODEL_OPTIONS,
        "response_format": {
            "type": "json_schema",
            "json_schema": {"name": "rotation_moves", "strict": True, "schema": rotation_output_schema(max_moves)},
        },
    }


_SECTION_START = f"## {MOTIF_SECTION_HEADING}\n"
_SECTION_END = "\n## "
_MOTIF_ID = re.compile(r'"id":\s*"([^"]+)"')


class ModelOutputError(ValueError):
    """A completed request with no usable answer; do not retry at the same budget."""

    def __init__(self, message: str, response: str | None = None) -> None:
        super().__init__(message)
        self.response = response


class FixtureMissingError(LookupError):
    """No recorded capture answers this prompt; the message names the hash looked for."""


def prompt_key(prompt: str) -> str:
    return hashlib.sha256(prompt.encode()).hexdigest()[:HASH_LENGTH]


def motif_id_in(prompt: str) -> str | None:
    """The motif id a built prompt is about, or ``None`` if it carries no motif section.

    Sliced out of the prompt rather than passed alongside it, so the
    ``ModelClient`` protocol stays one string in and one string out and neither
    the live client nor the recording wrapper grows an argument it has no use
    for. The slice is safe because ``build_prompt`` writes the motif document as
    the whole of that one section: ``_MotifBase.id`` carries no alias, and no
    sibling model in the section has an ``id`` field for the pattern to catch
    first.

    Returns ``None`` rather than raising on a prompt with no such section --
    ``build_prompt`` always writes one, and a parser that raised would turn a
    plainly missing fixture into a stack trace.
    """
    prompt = "\n\n".join(message["content"] for message in prompt_messages(prompt))
    start = prompt.find(_SECTION_START)
    if start == -1:
        return None
    body = prompt[start + len(_SECTION_START) :]
    end = body.find(_SECTION_END)
    if end != -1:
        body = body[:end]
    match = _MOTIF_ID.search(body)
    return None if match is None else match.group(1)


class ModelClient(Protocol):
    async def complete(self, prompt: str) -> str:
        """The model's raw reply, wrapper prose and all."""
        ...


class RecordedModelClient:
    """A completion read off disk, keyed by the prompt that would have produced it."""

    def __init__(self, directory: Path | None = None, *, allow_by_motif_fallback: bool = False) -> None:
        self._directory = directory or FIXTURE_DIR
        self.allow_by_motif_fallback = allow_by_motif_fallback

    async def complete(self, prompt: str) -> str:
        key = prompt_key(prompt)
        path = self._directory / f"{key}.json"
        if path.is_file():
            return _read_response(path)

        if self.allow_by_motif_fallback:
            motif_id = motif_id_in(prompt)
            fallback = self._by_motif(motif_id)
            if fallback is not None:
                LOGGER.info(
                    "recorded_fallback_by_motif",
                    extra={
                        **get_logging_context(),
                        "motif_id": motif_id,
                        "prompt_hash": key,
                        "fixture_path": str(fallback),
                    },
                )
                return _read_response(fallback)

        msg = f"no recorded invention capture for prompt hash {key} in {self._directory}"
        raise FixtureMissingError(msg)

    def _by_motif(self, motif_id: str | None) -> Path | None:
        """The capture filed under this motif, if one was written.

        ``self._directory`` already *is* the fixture directory, so the by-motif
        captures live in a child of it -- reaching for ``.parent`` here would
        look one level too high and never find them.
        """
        if not motif_id:
            return None
        path = self._directory / BY_MOTIF_DIRNAME / f"{motif_id}.json"
        return path if path.is_file() else None


def _read_response(path: Path) -> str:
    document: dict[str, Any] = json.loads(path.read_text())
    return str(document["response"])


class LiveModelClient:
    """The OpenAI-compatible chat-completions endpoint LM Studio serves.

    Called over ``httpx`` directly rather than through the ``openai`` package:
    one POST against one endpoint does not earn a dependency.
    """

    def __init__(
        self,
        *,
        base_url: str,
        model: str,
        timeout_s: float = 60.0,
        temperature: float = 0.7,
        request_options: Mapping[str, Any] | None = None,
    ) -> None:
        self.base_url = base_url
        self.model = model
        self.timeout_s = timeout_s
        self.temperature = temperature
        self.request_options = copy.deepcopy(dict(request_options or {}))

    @classmethod
    def from_settings(
        cls,
        settings: Settings,
        *,
        request_options: Mapping[str, Any] | None = None,
        base_url: str | None = None,
        model: str | None = None,
    ) -> LiveModelClient:
        """Build the client from settings; ``base_url`` and ``model`` point one caller at another backend.

        NPC conversation is the only caller that passes them (``ORACLE_CHAT_MODEL_*``). The timeout and
        temperature stay the settings' own.
        """
        resolved_url = base_url or settings.oracle_model_base_url
        if not resolved_url:
            msg = "ORACLE_MODEL_BASE_URL is required to build a LiveModelClient"
            raise ValueError(msg)
        return cls(
            base_url=resolved_url,
            model=model or settings.oracle_model_name,
            timeout_s=settings.oracle_model_timeout_s,
            temperature=settings.oracle_model_temperature,
            request_options=request_options,
        )

    async def complete(self, prompt: str) -> str:
        response_format = prompt_response_format(prompt)
        # A skill prompt owns its output schema. This also covers direct calls
        # from the recording CLI and an injected LiveModelClient.
        payload: dict[str, Any] = dict(SKILL_MODEL_OPTIONS) if response_format is not None else {}
        payload.update(self.request_options)
        if response_format is not None:
            payload["response_format"] = response_format
        # Request options are for backend-specific inference knobs. Keep the
        # protocol fields owned by this client so an option bundle cannot change
        # the selected model or replace the prompt it was given.
        payload.update(
            {
                "model": self.model,
                "temperature": self.temperature,
                "messages": prompt_messages(prompt),
            }
        )
        async with http_client(timeout=self.timeout_s) as client:
            response = await client.post(
                f"{self.base_url.rstrip('/')}/chat/completions",
                json=payload,
            )
        _raise_for_status_with_detail(response)
        body: dict[str, Any] = response.json()
        choice = body["choices"][0]
        LOGGER.info(
            "model_completion_usage",
            extra={
                **get_logging_context(),
                "model": self.model,
                "usage": body.get("usage", {}),
                "finish_reason": choice.get("finish_reason"),
            },
        )
        content = choice["message"].get("content")
        if choice.get("finish_reason") == "length":
            msg = "model response exhausted its output token budget"
            raise ModelOutputError(msg, content if isinstance(content, str) else None)
        if not isinstance(content, str) or not content.strip():
            msg = "model returned no answer content"
            raise ModelOutputError(msg)
        if response_format is not None:
            # Backends may enforce grammar while ignoring numeric/type bounds.
            # Keep their answer for provenance, but never grant an inert or
            # malformed draft just because constrained decoding returned it.
            try:
                draft = json.loads(content)
                jsonschema.Draft202012Validator(response_format["json_schema"]["schema"]).validate(draft)
            except (json.JSONDecodeError, jsonschema.ValidationError) as exc:
                msg = "model response violates the requested skill schema"
                raise ModelOutputError(msg, content) from exc
        return content


def _raise_for_status_with_detail(response: httpx.Response) -> None:
    """Preserve a provider's useful 4xx/5xx explanation in the raised error.

    The default ``httpx`` message keeps only the status and URL. That turns a
    model-id mismatch into three opaque retries in the Oracle UI, even though
    LM Studio normally explains the rejected field in its JSON response.
    Keep the detail bounded because this message is persisted on failed
    conversation turns and returned to the game client.
    """
    try:
        response.raise_for_status()
    except httpx.HTTPStatusError as exc:
        detail = _response_error_detail(response)
        if not detail:
            raise
        message = f"{exc}: {detail}"
        raise httpx.HTTPStatusError(message, request=exc.request, response=exc.response) from exc


def _response_error_detail(response: httpx.Response, *, max_length: int = 500) -> str:
    """Extract a short provider error without assuming one response schema."""
    try:
        body = response.json()
    except ValueError:
        detail = response.text.strip()
    else:
        detail = ""
        if isinstance(body, dict):
            error = body.get("error")
            if isinstance(error, dict):
                detail = str(error.get("message", "")).strip()
            elif isinstance(error, str):
                detail = error.strip()
            if not detail:
                detail = str(body.get("detail", body.get("message", ""))).strip()
        if not detail:
            detail = response.text.strip()
    return detail[:max_length]
