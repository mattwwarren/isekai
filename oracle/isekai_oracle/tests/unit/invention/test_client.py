"""The two model clients: one that reads a capture, one that never runs in a test.

D-LLM forbids a live call from any test, so ``LiveModelClient`` is exercised
only for the request it would build and the response shape it would read --
``httpx.AsyncClient.post`` is replaced, never reached.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

import httpx
import pytest

from isekai_oracle.core.config import Settings
from isekai_oracle.invention.client import (
    BACKFILL_MODEL_OPTIONS,
    MINING_MODEL_OPTIONS,
    NON_THINKING_MODEL_OPTIONS,
    SKILL_MODEL_OPTIONS,
    FixtureMissingError,
    LiveModelClient,
    ModelOutputError,
    RecordedModelClient,
)
from isekai_oracle.invention.messages import chat_prompt
from isekai_oracle.invention.prompt import build_mining_prompt, build_prompt
from isekai_oracle.invention.schema import skill_output_schema
from isekai_oracle.tests.helpers.invention import make_prompt_input
from isekai_oracle.tests.helpers.model_post import ScriptedPost, load_completion_budget_fixture

PROMPT = "invent one skill for a player who dodges into the swing"

DODGE_BURST = "dodge_burst"


def _write_fixture(directory: Path, prompt: str, response: str) -> str:
    digest = hashlib.sha256(prompt.encode()).hexdigest()[:16]
    (directory / f"{digest}.json").write_text(json.dumps({"_provenance": "authored in a test", "response": response}))
    return digest


def _write_by_motif_fixture(directory: Path, motif_id: str, response: str) -> Path:
    """The by-motif fallback capture, under the same directory the client was handed.

    ``by_motif/`` is a child of the fixture directory, not a sibling of it: the
    client's own ``_directory`` *is* ``tests/fixtures/invention``, so a helper
    that wrote to ``directory.parent`` would land one level too high and the
    fallback would never be found.
    """
    subdir = directory / "by_motif"
    subdir.mkdir(parents=True, exist_ok=True)
    path = subdir / f"{motif_id}.json"
    path.write_text(json.dumps({"_provenance": "authored in a test", "response": response}))
    return path


def _real_prompt(motif_id: str = DODGE_BURST) -> str:
    """A prompt built the way the pipeline builds it, so its motif section is the real one."""
    return build_prompt(make_prompt_input(motif_id=motif_id))


class TestRecordedModelClient:
    @pytest.mark.asyncio
    async def test_it_returns_the_capture_keyed_by_the_prompt_hash(self, tmp_path: Path) -> None:
        _write_fixture(tmp_path, PROMPT, '{"name": "Answering Step"}')

        assert await RecordedModelClient(tmp_path).complete(PROMPT) == '{"name": "Answering Step"}'

    @pytest.mark.asyncio
    async def test_a_missing_capture_names_the_hash_it_looked_for(self, tmp_path: Path) -> None:
        expected = hashlib.sha256(PROMPT.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(PROMPT)

    @pytest.mark.asyncio
    async def test_a_different_prompt_reaches_a_different_capture(self, tmp_path: Path) -> None:
        _write_fixture(tmp_path, PROMPT, "first")
        _write_fixture(tmp_path, PROMPT + "!", "second")

        client = RecordedModelClient(tmp_path)

        assert await client.complete(PROMPT) == "first"
        assert await client.complete(PROMPT + "!") == "second"

    @pytest.mark.asyncio
    async def test_it_falls_back_to_the_motif_capture_when_the_hash_has_none(self, tmp_path: Path) -> None:
        """The explicitly enabled demo loop can play nobody recorded and still grant a skill.

        A live run's prompt carries that run's attribute profile and skill list,
        so its hash is one no fixture can have been written for in advance. The
        by-motif capture answers "what does this pattern earn" instead.
        """
        _write_by_motif_fixture(tmp_path, DODGE_BURST, '{"name": "Panic Roll"}')

        client = RecordedModelClient(tmp_path, allow_by_motif_fallback=True)

        assert await client.complete(_real_prompt()) == '{"name": "Panic Roll"}'

    @pytest.mark.asyncio
    async def test_the_exact_hash_still_wins_over_the_motif_fallback(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        _write_fixture(tmp_path, prompt, "the exact capture")
        _write_by_motif_fixture(tmp_path, DODGE_BURST, "the fallback")

        client = RecordedModelClient(tmp_path, allow_by_motif_fallback=True)

        assert await client.complete(prompt) == "the exact capture"

    @pytest.mark.asyncio
    async def test_the_motif_capture_is_ignored_without_demo_opt_in(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        expected = hashlib.sha256(prompt.encode()).hexdigest()[:16]
        _write_by_motif_fixture(tmp_path, DODGE_BURST, "the demo-only fallback")

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(prompt)

    @pytest.mark.asyncio
    async def test_with_neither_capture_it_still_names_the_hash_not_the_motif(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        expected = hashlib.sha256(prompt.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(prompt)

    @pytest.mark.asyncio
    async def test_a_prompt_with_no_motif_section_fails_rather_than_crashing(self, tmp_path: Path) -> None:
        """Defensive: ``build_prompt`` always writes the section, and a parser that
        raised when it did not would turn a missing fixture into a stack trace."""
        expected = hashlib.sha256(PROMPT.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(PROMPT)


class TestLiveModelClient:
    def test_its_config_round_trips_from_settings(self) -> None:
        settings = Settings(
            ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1",
            ORACLE_MODEL_NAME="qwen3.8-27b",
            ORACLE_MODEL_TIMEOUT_S=45.0,
            ORACLE_MODEL_TEMPERATURE=0.3,
        )

        client = LiveModelClient.from_settings(settings)

        assert client.base_url == "http://192.0.2.10:1234/v1"
        assert client.model == "qwen3.8-27b"
        assert client.timeout_s == 45.0
        assert client.temperature == 0.3

    def test_a_caller_can_point_it_at_another_backend_and_keeps_the_settings_timeout(self) -> None:
        settings = Settings(
            ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1",
            ORACLE_MODEL_NAME="qwen3.8-27b",
            ORACLE_MODEL_TIMEOUT_S=45.0,
        )

        client = LiveModelClient.from_settings(settings, base_url="http://192.0.2.20:1234/v1", model="gemma-chat")

        assert client.base_url == "http://192.0.2.20:1234/v1"
        assert client.model == "gemma-chat"
        assert client.timeout_s == 45.0

    def test_an_override_builds_without_the_main_base_url(self) -> None:
        client = LiveModelClient.from_settings(Settings(ORACLE_MODEL_BASE_URL=None), base_url="http://192.0.2.20/v1")

        assert client.base_url == "http://192.0.2.20/v1"

    def test_it_refuses_to_build_without_a_base_url(self) -> None:
        with pytest.raises(ValueError, match="ORACLE_MODEL_BASE_URL"):
            LiveModelClient.from_settings(Settings(ORACLE_MODEL_BASE_URL=None))

    @pytest.mark.asyncio
    async def test_it_posts_a_chat_completion_and_reads_the_message_content(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        captured: dict[str, Any] = {}

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            captured["url"] = url
            captured["json"] = kwargs["json"]
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": '{"name": "Answering Step"}'}}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b")

        assert await client.complete(PROMPT) == '{"name": "Answering Step"}'
        assert captured["url"] == "http://192.0.2.10:1234/v1/chat/completions"
        assert captured["json"]["model"] == "qwen3.8-27b"
        assert captured["json"]["messages"] == [{"role": "user", "content": PROMPT}]

    @pytest.mark.asyncio
    async def test_a_non_2xx_response_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        async def fake_post(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
            return httpx.Response(503, text="model unloaded", request=httpx.Request("POST", url))

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b")

        with pytest.raises(httpx.HTTPStatusError, match="model unloaded"):
            await client.complete(PROMPT)

    @pytest.mark.asyncio
    async def test_request_options_are_sent_without_overriding_protocol_fields(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        captured: dict[str, Any] = {}

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            captured["json"] = kwargs["json"]
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": "line"}}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(
            base_url="http://192.0.2.10:1234/v1",
            model="qwen3.8-27b",
            request_options={
                "max_tokens": 256,
                "reasoning_effort": "none",
                "model": "wrong-model",
            },
        )

        assert await client.complete(PROMPT) == "line"
        assert captured["json"]["model"] == "qwen3.8-27b"
        assert captured["json"]["messages"] == [{"role": "user", "content": PROMPT}]
        assert captured["json"]["max_tokens"] == 256
        assert captured["json"]["reasoning_effort"] == "none"

    @pytest.mark.asyncio
    async def test_system_and_user_roles_reach_the_server(self, monkeypatch: pytest.MonkeyPatch) -> None:
        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            payload = kwargs["json"]
            assert isinstance(payload, dict)
            assert payload["messages"] == [
                {"role": "system", "content": "Write one line."},
                {"role": "user", "content": "Oreni died."},
            ]
            return httpx.Response(
                200, json={"choices": [{"message": {"content": "A line."}}]}, request=httpx.Request("POST", url)
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        assert await client.complete(chat_prompt(system="Write one line.", user="Oreni died.")) == "A line."

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("content", "finish_reason"), [(None, "stop"), ("", "stop"), ("  ", "stop"), ("cut off", "length")]
    )
    async def test_empty_or_truncated_answers_are_rejected(
        self,
        monkeypatch: pytest.MonkeyPatch,
        content: str | None,
        finish_reason: str,
    ) -> None:
        async def fake_post(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": content}, "finish_reason": finish_reason}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        with pytest.raises(ValueError, match=r"token budget|no answer content"):
            await LiveModelClient(base_url="http://example.test/v1", model="test").complete(PROMPT)

    @pytest.mark.asyncio
    async def test_a_truncated_answer_carries_its_partial_reply(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """D-SCHEMA keeps a truncated reply raw as provenance; the client is where it is attached."""
        ScriptedPost({"choices": [{"message": {"content": '{"name": "Half'}, "finish_reason": "length"}]}).install(
            monkeypatch
        )

        with pytest.raises(ModelOutputError, match="token budget") as error:
            await LiveModelClient(base_url="http://example.test/v1", model="test").complete(PROMPT)

        assert error.value.response == '{"name": "Half'

    @pytest.mark.asyncio
    async def test_a_prompt_without_a_skill_schema_sends_no_budget_of_its_own(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Only a skill prompt is seeded with the skill cap; a bare prompt's budget is the caller's."""
        post = ScriptedPost({"choices": [{"message": {"content": "line"}, "finish_reason": "stop"}]}).install(
            monkeypatch
        )

        assert await LiveModelClient(base_url="http://example.test/v1", model="test").complete(PROMPT) == "line"

        assert len(post.payloads) == 1
        assert "max_tokens" not in post.payloads[0]
        assert "response_format" not in post.payloads[0]

    @pytest.mark.asyncio
    @pytest.mark.parametrize("override_budget", [None, 1024])
    async def test_skill_schema_and_budget_reach_the_server(
        self,
        monkeypatch: pytest.MonkeyPatch,
        override_budget: int | None,
    ) -> None:
        schema = skill_output_schema()
        response = json.dumps(
            {
                "name": "A Small Opening",
                "flavor": "One breath sooner.",
                "effects": [
                    {"target": "verb.strike.power", "op": "mul", "value": 1.02, "when": None, "duration": "instant"}
                ],
                "costs": {},
                "decay_class": "normal",
            }
        )

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            payload = kwargs["json"]
            assert isinstance(payload, dict)
            assert payload["response_format"]["json_schema"]["schema"] == schema
            assert payload["max_tokens"] == (override_budget or SKILL_MODEL_OPTIONS["max_tokens"])
            assert payload["reasoning_effort"] == "none"
            assert [m["role"] for m in payload["messages"]] == ["system", "user"]
            return httpx.Response(
                200, json={"choices": [{"message": {"content": response}}]}, request=httpx.Request("POST", url)
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(
            base_url="http://example.test/v1",
            model="test",
            request_options={
                "response_format": {"type": "text"},
                **({"max_tokens": override_budget} if override_budget else {}),
            },
        )
        assert (
            await client.complete(chat_prompt(system="Invent a skill", user="A dodge", response_schema=schema))
            == response
        )

    @pytest.mark.asyncio
    @pytest.mark.parametrize("response", ["{}", "not JSON"])
    async def test_skill_schema_is_verified_even_if_backend_ignores_it(
        self, monkeypatch: pytest.MonkeyPatch, response: str
    ) -> None:
        async def fake_post(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
            return httpx.Response(
                200, json={"choices": [{"message": {"content": response}}]}, request=httpx.Request("POST", url)
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        with pytest.raises(ModelOutputError, match="skill schema") as error:
            await client.complete(build_prompt(make_prompt_input()))
        assert error.value.response == response


TYPED_REPLY = json.dumps(
    {
        "name": "A Warm Opening",
        "flavor": "The swing carries the lamp's heat.",
        "effects": [
            {
                "target": "verb.strike.power",
                "op": "mul",
                "value": 1.02,
                "when": None,
                "duration": "instant",
                "damage_type": "heat",
            }
        ],
        "costs": {},
        "decay_class": "normal",
    }
)


class TestATypedReply:
    """RFC 0012 A3: the client's own schema check is what refuses a typed reply while the setting is off."""

    @pytest.mark.asyncio
    async def test_it_is_refused_against_the_setting_off_schema(self, monkeypatch: pytest.MonkeyPatch) -> None:
        ScriptedPost({"choices": [{"message": {"content": TYPED_REPLY}}]}).install(monkeypatch)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        prompt = chat_prompt(system="Invent a skill", user="A dodge", response_schema=skill_output_schema())

        with pytest.raises(ModelOutputError, match="violates the requested skill schema"):
            await client.complete(prompt)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("typed_effects_on")
    async def test_it_is_returned_against_the_offered_schema(self, monkeypatch: pytest.MonkeyPatch) -> None:
        ScriptedPost({"choices": [{"message": {"content": TYPED_REPLY}}]}).install(monkeypatch)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        prompt = chat_prompt(system="Invent a skill", user="A dodge", response_schema=skill_output_schema())

        assert await client.complete(prompt) == TYPED_REPLY


SHAPE_REPLY = json.dumps(
    {
        "name": "A Scorched Opening",
        "flavor": "The swing leaves the lamp's heat behind it.",
        "effects": [
            {"target": "verb.strike.power", "op": "mul", "value": 1.02, "when": None, "duration": "instant"},
            {
                "form": "shape",
                "verb": "strike",
                "damage_type": "heat",
                "radius": 2,
                "intensity": 12,
                "duration_ticks": 1400,
            },
        ],
        "costs": {},
        "decay_class": "normal",
    }
)


class TestAShapeReply:
    """RFC 0012 A7: the client's own schema check is what refuses a shape reply while the setting is off."""

    @pytest.mark.asyncio
    async def test_it_is_refused_against_the_setting_off_schema(self, monkeypatch: pytest.MonkeyPatch) -> None:
        ScriptedPost({"choices": [{"message": {"content": SHAPE_REPLY}}]}).install(monkeypatch)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        prompt = chat_prompt(system="Invent a skill", user="A dodge", response_schema=skill_output_schema())

        with pytest.raises(ModelOutputError, match="violates the requested skill schema"):
            await client.complete(prompt)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("shape_effects_on")
    async def test_it_is_returned_against_the_offered_schema(self, monkeypatch: pytest.MonkeyPatch) -> None:
        ScriptedPost({"choices": [{"message": {"content": SHAPE_REPLY}}]}).install(monkeypatch)
        client = LiveModelClient(base_url="http://example.test/v1", model="test")
        prompt = chat_prompt(system="Invent a skill", user="A dodge", response_schema=skill_output_schema())

        assert await client.complete(prompt) == SHAPE_REPLY


class TestSkillCompletionBudget:
    """The skill cap, sized by the 2026-10-05 completion-budget evaluation (#495).

    One of nine in-scope live calls truncated at 512; the pre-registered rule
    turned that into 768. ``long_reply`` is the longest reply in that capture
    that finished ``stop``.
    """

    def test_the_skill_cap_is_the_measured_768(self) -> None:
        assert SKILL_MODEL_OPTIONS["max_tokens"] == 768

    @pytest.mark.asyncio
    async def test_the_longest_recorded_reply_fits_under_the_cap(self, monkeypatch: pytest.MonkeyPatch) -> None:
        body = load_completion_budget_fixture("long_reply")
        post = ScriptedPost(body).install(monkeypatch)
        # What offer_service passes, so the production-shaped path is the one pinned.
        client = LiveModelClient(
            base_url="http://example.test/v1", model="test", request_options=dict(SKILL_MODEL_OPTIONS)
        )

        reply = await client.complete(build_prompt(make_prompt_input(motif_id="sneak_observe")))

        assert reply == body["choices"][0]["message"]["content"]
        assert len(post.payloads) == 1
        assert post.payloads[0]["max_tokens"] >= body["usage"]["completion_tokens"]


class TestNonThinkingModelOptions:
    """The inference controls shared by conversation, backfill and level-up offers.

    It lives on the leaf client module rather than in either service, because a
    second copy is a second thing to retune -- and because ``offer_service``
    cannot import ``conversation_service`` without closing an import cycle
    through ``invention.service``.
    """

    def test_it_turns_thinking_off(self) -> None:
        assert NON_THINKING_MODEL_OPTIONS["reasoning_effort"] == "none"

    def test_a_client_built_from_settings_carries_it(self) -> None:
        settings = Settings(ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1")

        client = LiveModelClient.from_settings(settings, request_options=NON_THINKING_MODEL_OPTIONS)

        assert client.request_options["reasoning_effort"] == "none"

    def test_the_client_copies_it_rather_than_holding_the_shared_dict(self) -> None:
        """A per-call mutation must not retune every other caller's inference."""
        settings = Settings(ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1")

        client = LiveModelClient.from_settings(settings, request_options=NON_THINKING_MODEL_OPTIONS)
        client.request_options["max_tokens"] = 1

        assert NON_THINKING_MODEL_OPTIONS["max_tokens"] != 1


class TestMiningModelOptions:
    """A motif document is a few hundred tokens; a reasoning model must not spend the call thinking."""

    def test_it_turns_thinking_off(self) -> None:
        assert MINING_MODEL_OPTIONS["reasoning_effort"] == "none"

    def test_it_caps_the_output_budget(self) -> None:
        """A later edit cannot silently remove the cap or open it up past a motif's size."""
        max_tokens = MINING_MODEL_OPTIONS["max_tokens"]

        assert isinstance(max_tokens, int)
        assert 0 < max_tokens <= 1024

    def test_it_asks_for_no_response_schema(self) -> None:
        assert "response_format" not in MINING_MODEL_OPTIONS

    @pytest.mark.asyncio
    async def test_the_bare_mining_prompt_reaches_the_wire_with_the_profile(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        captured: dict[str, Any] = {}

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            captured["json"] = kwargs["json"]
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": "{}"}}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(
            base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b", request_options=MINING_MODEL_OPTIONS
        )
        prompt = build_mining_prompt("the player dodges then strikes", existing_motif_ids=["rolling_punish"])

        assert await client.complete(prompt) == "{}"
        assert captured["json"]["messages"] == [{"role": "user", "content": prompt}]
        assert captured["json"]["max_tokens"] == MINING_MODEL_OPTIONS["max_tokens"]
        assert captured["json"]["reasoning_effort"] == "none"
        assert "response_format" not in captured["json"]

    def test_the_client_copies_it_rather_than_holding_the_shared_dict(self) -> None:
        client = LiveModelClient(base_url="http://example.test/v1", model="test", request_options=MINING_MODEL_OPTIONS)
        original = MINING_MODEL_OPTIONS["max_tokens"]

        client.request_options["max_tokens"] = 1

        assert MINING_MODEL_OPTIONS["max_tokens"] == original


def test_nested_options_are_not_shared_between_clients() -> None:
    client = LiveModelClient(base_url="http://example.test/v1", model="test", request_options=BACKFILL_MODEL_OPTIONS)
    client.request_options["response_format"]["json_schema"]["name"] = "changed"
    other = LiveModelClient(base_url="http://example.test/v1", model="test", request_options=BACKFILL_MODEL_OPTIONS)
    assert other.request_options["response_format"]["json_schema"]["name"] == "replacement_line"
