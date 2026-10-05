"""A scripted stand-in for the one POST ``LiveModelClient`` makes (D-LLM).

D-LLM forbids a live call from any test, so ``httpx.AsyncClient.post`` is
replaced, never reached. ``ScriptedPost`` answers each POST with the next body
in its script and keeps every request payload, so a test can assert on how
many POSTs one ``complete()`` made and what each one asked for. Running past
the end of the script is a failure, not a repeat of the last answer: a call
that POSTs more often than the test expected must not pass quietly.
"""

from __future__ import annotations

from typing import Any

import httpx
import pytest


class ScriptedPost:
    """Answers each ``httpx.AsyncClient.post`` with the next scripted response body."""

    def __init__(self, *bodies: dict[str, Any]) -> None:
        self._bodies = list(bodies)
        self.payloads: list[dict[str, Any]] = []

    def install(self, monkeypatch: pytest.MonkeyPatch) -> ScriptedPost:
        monkeypatch.setattr(httpx.AsyncClient, "post", self)
        return self

    async def __call__(self, url: str, **kwargs: object) -> httpx.Response:
        payload = kwargs["json"]
        assert isinstance(payload, dict), f"POST body is {type(payload).__name__}, not a JSON object"
        self.payloads.append(payload)
        position = len(self.payloads)
        assert position <= len(self._bodies), f"POST {position} has no scripted response ({len(self._bodies)} given)"
        return httpx.Response(200, json=self._bodies[position - 1], request=httpx.Request("POST", url))
