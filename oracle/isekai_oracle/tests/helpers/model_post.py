"""A scripted stand-in for the one POST ``LiveModelClient`` makes (D-LLM).

D-LLM forbids a live call from any test, so ``httpx.AsyncClient.post`` is
replaced, never reached. ``ScriptedPost`` answers each POST with the next body
in its script and keeps every request payload, so a test can assert on how
many POSTs one ``complete()`` made and what each one asked for. Running past
the end of the script is a failure, not a repeat of the last answer: a call
that POSTs more often than the test expected must not pass quietly.

``load_completion_budget_fixture`` reads the bodies those tests script: each
one is cut from a real capture (``docs/evaluations/2026-10-05-completion-budget``),
never written by hand, because the server's reply is a system this repo does
not own.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import httpx
import pytest

COMPLETION_BUDGET_FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "completion_budget"


def load_completion_budget_fixture(name: str) -> dict[str, Any]:
    """A chat-completion body cut from the 2026-10-05 completion-budget capture.

    ``_provenance`` names the capture row it came from and is dropped here, so
    what a test hands ``ScriptedPost`` is only the body the server sent.
    """
    document: dict[str, Any] = json.loads((COMPLETION_BUDGET_FIXTURES / f"{name}.json").read_text())
    document.pop("_provenance")
    return document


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
