"""The shared evaluation core: scrubbing, the endpoint check, judging, rows and usage (#659).

No test here reaches a model (D-LLM). The clients are ``StubClient``,
``UsageLoggingClient``, ``RecordedModelClient`` over a tmp dir, and the real
``LiveModelClient`` behind ``ScriptedPost``, which replaces
``httpx.AsyncClient.post`` so nothing is sent.
"""

from __future__ import annotations

import ast
import asyncio
import dataclasses
import json
import logging
import re
from collections.abc import Callable, Iterator
from datetime import datetime
from pathlib import Path
from typing import Any

import httpx
import pytest

from isekai_oracle import invention
from isekai_oracle.balance import check, stats
from isekai_oracle.balance.check import BalanceVerdict
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN
from isekai_oracle.core.config import settings
from isekai_oracle.domain import social
from isekai_oracle.invention import evaluation, service
from isekai_oracle.invention.client import (
    BY_MOTIF_DIRNAME,
    FIXTURE_DIR,
    SKILL_MODEL_OPTIONS,
    LiveModelClient,
    ModelOutputError,
    RecordedModelClient,
    prompt_key,
)
from isekai_oracle.invention.evaluation import CaseSpec, JudgeContext, Scrubber
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.model_calls import classify_client_kind
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.motifs.tracker import MAX_DIFFICULTY_TIER, MotifCrossing
from isekai_oracle.skills.budget import compute_budget
from isekai_oracle.tests.helpers.effects import (
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    make_skill_doc,
)
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    WORLD_FLAVOR,
    StubClient,
    UsageLoggingClient,
    attached_usage,
    make_crossing,
    make_prompt_input,
    model_reply,
    valid_response,
    verdict,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.model_post import ScriptedPost, load_completion_budget_fixture

INVENTION_DIR = Path(invention.__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parents[5]
SWEEP_SCRIPT = REPO_ROOT / "docs" / "evaluations" / "2026-10-14-invention-sweep" / "sweep.py"
BANNED = re.compile(r"^(LiveModelClient|_?default_\w*client)$")
BOUNDARY_FILES = [
    "evaluation.py",
    "evaluation_report.py",
    "evaluation_spend.py",
    "evaluation_stats.py",
    "evaluation_sweep.py",
    "evaluation_traits.py",
    "export_calls.py",
]

ADDRESS = "192.0.2.10"
BASE_URL = f"http://{ADDRESS}:1234/v1"
PROMPT_HASH = "0123456789abcdef"
WAIT_S = 30.0
"""A bound on a hang, not a performance assertion, on a runner loaded by xdist."""
CONTEXT = JudgeContext(motif_id=DODGE_THEN_STRIKE, prompt_hash=PROMPT_HASH, name="t-1")
PROMPT = build_prompt(make_prompt_input(world_flavor=WORLD_FLAVOR))
CASE = CaseSpec(
    name="t-1",
    motif_id=DODGE_THEN_STRIKE,
    prompt=PROMPT,
    options=dict(SKILL_MODEL_OPTIONS),
    model="test",
    timeout_s=60.0,
    temperature=0.7,
)


@pytest.fixture
def usage() -> Iterator[evaluation.Usage]:
    with attached_usage() as attached:
        yield attached


def _referenced_names(path: Path) -> list[str]:
    """Every identifier, definition name and string constant in ``path``."""
    names: list[str] = []
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
        if isinstance(node, ast.alias):
            names.extend(name for name in (node.name, node.asname) if name)
        elif isinstance(node, ast.Name):
            names.append(node.id)
        elif isinstance(node, ast.Attribute):
            names.append(node.attr)
        elif isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef | ast.ClassDef):
            names.append(node.name)
        elif isinstance(node, ast.Constant) and isinstance(node.value, str):
            names.append(node.value)
    return names


def _imported_modules(path: Path) -> set[str]:
    modules: set[str] = set()
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
        if isinstance(node, ast.Import):
            modules.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module is not None:
            modules.add(node.module)
    return modules


def _boundary_paths() -> list[Path]:
    return [*sorted(INVENTION_DIR.glob("evaluation*.py")), INVENTION_DIR / "export_calls.py"]


class TestImportBoundary:
    """The package modules judge, score and export; only the dated driver may build a live client."""

    def test_the_glob_is_not_vacuous(self) -> None:
        assert sorted(path.name for path in _boundary_paths()) == sorted(BOUNDARY_FILES)

    @pytest.mark.parametrize("name", BOUNDARY_FILES)
    def test_no_live_client_name_is_used(self, name: str) -> None:
        banned = [found for found in _referenced_names(INVENTION_DIR / name) if BANNED.fullmatch(found)]
        assert banned == []

    @pytest.mark.parametrize("name", BOUNDARY_FILES)
    def test_random_is_never_imported(self, name: str) -> None:
        modules = _imported_modules(INVENTION_DIR / name)
        assert "random" not in modules

    @pytest.mark.parametrize(
        "name", ["LiveModelClient", "default_model_client", "_default_live_client", "default_client"]
    )
    def test_the_pattern_matches_every_live_client_spelling(self, name: str) -> None:
        assert BANNED.fullmatch(name)

    @pytest.mark.parametrize(
        "name", ["RecordedModelClient", "StubClient", "ModelClient", "AsyncClient", "http_client", "default_clients"]
    )
    def test_the_pattern_spares_other_clients(self, name: str) -> None:
        assert BANNED.fullmatch(name) is None

    def test_the_dated_driver_is_the_one_that_names_the_live_client(self) -> None:
        assert "LiveModelClient" in _referenced_names(SWEEP_SCRIPT)

    def test_the_endpoint_check_uses_plain_httpx(self) -> None:
        assert "httpx" in _imported_modules(INVENTION_DIR / "evaluation.py")


class TestScrubber:
    def test_the_base_url_its_netloc_and_its_host_are_replaced(self) -> None:
        scrub = Scrubber("http://lamp-host.lan:1234/v1/")

        cleaned = scrub.text("at http://lamp-host.lan:1234/v1 via lamp-host.lan:1234 on lamp-host.lan")

        assert "lamp-host" not in cleaned
        assert cleaned.count(evaluation.HOST_PLACEHOLDER) == 3

    def test_any_ipv4_token_is_replaced_in_nested_keys_values_and_lists(self) -> None:
        scrubbed = Scrubber().deep({f"{ADDRESS}": [f"to {ADDRESS}", {"inner": f"{ADDRESS}:1234"}], "n": 3})

        assert ADDRESS not in json.dumps(scrubbed)
        assert scrubbed == {
            evaluation.HOST_PLACEHOLDER: [
                f"to {evaluation.HOST_PLACEHOLDER}",
                {"inner": f"{evaluation.HOST_PLACEHOLDER}:1234"},
            ],
            "n": 3,
        }

    def test_several_base_urls_are_accepted(self) -> None:
        scrub = Scrubber("http://first.lan:1/v1", "http://second.local:2/v1")

        assert (
            scrub.text("first.lan and second.local")
            == f"{evaluation.HOST_PLACEHOLDER} and {evaluation.HOST_PLACEHOLDER}"
        )

    @pytest.mark.parametrize("scrub", [Scrubber(None), Scrubber()])
    def test_no_base_url_leaves_ordinary_text_alone(self, scrub: Scrubber) -> None:
        assert scrub.text("lamp-host.lan answered in 4242 ms") == "lamp-host.lan answered in 4242 ms"

    @pytest.mark.parametrize(
        ("raw", "expected"),
        [
            ("offer:player:4242:7", evaluation.OFFER_PLACEHOLDER),
            # #1152: an id carries the link session's nonce before its sequence.
            ("offer:player:4242:123-456-789:7", evaluation.OFFER_PLACEHOLDER),
            ("offer:player:4242:123:456:789:7", evaluation.OFFER_PLACEHOLDER),
            ("offer:offer:player:4242:7", f"offer:{evaluation.OFFER_PLACEHOLDER}"),
            ("npc:persona:r1:0:2", evaluation.NPC_PLACEHOLDER),
            ("persona:r1:0:2", evaluation.PERSONA_PLACEHOLDER),
            ("persona:3:1", evaluation.PERSONA_PLACEHOLDER),
            ("persona:persona:3:1", evaluation.PERSONA_PLACEHOLDER),
            ("player:4242", evaluation.PLAYER_PLACEHOLDER),
        ],
    )
    def test_identity_tokens_are_replaced(self, raw: str, expected: str) -> None:
        assert Scrubber().text(f"seen {raw}, then") == f"seen {expected}, then"

    def test_identity_tokens_are_replaced_in_nested_structures(self) -> None:
        document = {
            "player:4242": ["npc:persona:r1:0:2", {"persona:3:1": "offer:player:4242:7"}],
            "engine_errors": {"schema": ["effects.0: player:4242 taught by persona:r1:0:2"]},
        }

        text = json.dumps(Scrubber().deep(document))

        for token in ("player:4242", "npc:persona", "persona:3:1", "persona:r1", "offer:player"):
            assert token not in text
        for placeholder in (
            evaluation.PLAYER_PLACEHOLDER,
            evaluation.NPC_PLACEHOLDER,
            evaluation.PERSONA_PLACEHOLDER,
            evaluation.OFFER_PLACEHOLDER,
        ):
            assert placeholder in text

    @pytest.mark.parametrize("text", ["4242", "player: x", "persona: x", "myplayer:1", "mynpc:3", "impersona:r1"])
    def test_identity_patterns_are_token_bounded(self, text: str) -> None:
        assert Scrubber().text(text) == text

    def test_the_identity_prefixes_are_the_domain_prefixes(self) -> None:
        """Built from ``domain.social``, so a renamed prefix cannot leave the scrubber behind."""
        scrub = Scrubber()

        assert scrub.text(f"{social.PLAYER_ACTOR_PREFIX}9") == evaluation.PLAYER_PLACEHOLDER
        assert scrub.text(f"{social.NPC_ACTOR_PREFIX}9") == evaluation.NPC_PLACEHOLDER
        assert scrub.text(f"{social.PERSONA_ID_PREFIX}9") == evaluation.PERSONA_PLACEHOLDER

    def test_scrubbing_is_idempotent(self) -> None:
        scrub = Scrubber(BASE_URL)
        once = scrub.text(f"{BASE_URL} offer:offer:player:4242:7 npc:persona:r1:0:2 player:9")

        assert scrub.text(once) == once


def _fake_get(response: httpx.Response | Exception, urls: list[str]) -> Callable[..., Any]:
    async def get(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
        urls.append(url)
        if isinstance(response, Exception):
            raise response
        return response

    return get


def _models_response(*ids: str, status: int = 200) -> httpx.Response:
    request = httpx.Request("GET", "http://example.test/v1/models")
    return httpx.Response(status, json={"data": [{"id": model_id} for model_id in ids]}, request=request)


class TestCheckModels:
    @pytest.mark.asyncio
    async def test_a_served_model_passes(
        self, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
    ) -> None:
        urls: list[str] = []
        monkeypatch.setattr(httpx.AsyncClient, "get", _fake_get(_models_response("m@q", "other"), urls))

        status = await evaluation.check_models("http://example.test/v1/", "m@q", 1.0)

        assert status == 0
        assert capsys.readouterr().out.strip() == "ok: m@q served (2 model(s) listed)"
        assert urls == ["http://example.test/v1/models"]

    @pytest.mark.asyncio
    async def test_a_model_not_served_fails_and_names_both(
        self, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
    ) -> None:
        monkeypatch.setattr(httpx.AsyncClient, "get", _fake_get(_models_response("other"), []))

        status = await evaluation.check_models("http://example.test/v1", "m@q", 1.0)

        assert status == 2
        err = capsys.readouterr().err
        assert "m@q" in err
        assert "other" in err

    @pytest.mark.asyncio
    async def test_an_unreachable_endpoint_names_only_the_error_type(
        self, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
    ) -> None:
        error = httpx.ConnectError(f"connection refused {BASE_URL}/models")
        monkeypatch.setattr(httpx.AsyncClient, "get", _fake_get(error, []))

        status = await evaluation.check_models(BASE_URL, "m", 1.0)

        captured = capsys.readouterr()
        assert status == 2
        assert captured.err.strip() == "unreachable: ConnectError"
        assert ADDRESS not in captured.out + captured.err

    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        "response",
        [
            _models_response("m", status=500),
            httpx.Response(200, content=b"not json", request=httpx.Request("GET", "http://example.test/v1/models")),
        ],
    )
    async def test_an_error_status_or_a_non_json_body_fails(
        self, monkeypatch: pytest.MonkeyPatch, response: httpx.Response
    ) -> None:
        monkeypatch.setattr(httpx.AsyncClient, "get", _fake_get(response, []))

        assert await evaluation.check_models("http://example.test/v1", "m", 1.0) == 2


class TestShapeCounts:
    def test_effects_are_counted_per_form(self) -> None:
        document = make_skill_doc([make_simple(), make_simple(), make_chain(), make_convert(), make_aura()])

        shape = evaluation.shape_counts(document)

        assert shape["form_counts"] == {"simple": 2, "chain": 1, "convert": 1, "aura": 1}
        assert shape["forms"] == ["aura", "chain", "convert", "simple"]
        assert shape["effect_count"] == 5

    def test_a_document_without_effects_reports_none(self) -> None:
        shape = evaluation.shape_counts({"name": "x"})

        assert set(shape.values()) == {None}

    def test_typed_effects_are_counted_by_type(self) -> None:
        """RFC 0012 A3: the typed-effect judge keys, off a parsed reply."""
        typed = [make_simple(damage_type="heat"), make_simple(damage_type="heat"), make_simple(damage_type="shock")]
        document = make_skill_doc([*typed, make_simple(), make_chain()])

        shape = evaluation.shape_counts(document)

        assert shape["typed_effect_count"] == 3
        assert shape["typed_effect_types"] == {"heat": 2, "shock": 1}

    def test_a_shape_is_counted_as_its_own_form(self) -> None:
        shape = evaluation.shape_counts(make_skill_doc([make_simple(), make_shape(), make_aura()]))

        assert shape["form_counts"] == {"simple": 1, "aura": 1, "shape": 1}
        assert shape["forms"] == ["aura", "shape", "simple"]
        assert "shape" in evaluation.EFFECT_FORMS

    def test_a_shape_is_not_a_typed_effect(self) -> None:
        """RFC 0012 A7: a shape's type is mandatory, so it never counts toward A3's optional typed measure."""
        typed_and_shape = evaluation.shape_counts(make_skill_doc([make_simple(damage_type="chill"), make_shape()]))
        untyped_and_shape = evaluation.shape_counts(make_skill_doc([make_simple(), make_shape()]))
        shape_only = evaluation.shape_counts(make_skill_doc([make_shape(damage_type="shock")]))

        assert typed_and_shape["typed_effect_count"] == 1
        assert typed_and_shape["typed_effect_types"] == {"chill": 1}
        assert typed_and_shape["form_counts"] == {"simple": 1, "shape": 1}
        assert untyped_and_shape["typed_effect_count"] == 0
        assert untyped_and_shape["typed_effect_types"] == {}
        assert shape_only["typed_effect_count"] == 0
        assert shape_only["typed_effect_types"] == {}

    def test_an_untyped_reply_counts_zero_and_an_empty_mapping(self) -> None:
        shape = evaluation.shape_counts(make_skill_doc([make_simple(), make_aura()]))

        assert shape["typed_effect_count"] == 0
        assert shape["typed_effect_types"] == {}

    @pytest.mark.parametrize("value", [None, 3, "magic", ["heat"]], ids=["null", "number", "unknown", "list"])
    def test_a_null_non_string_or_unknown_type_does_not_count(self, value: object) -> None:
        document = make_skill_doc([make_simple(), make_simple(damage_type="chill")])
        document["effects"][0]["damage_type"] = value

        shape = evaluation.shape_counts(document)

        assert shape["typed_effect_count"] == 1
        assert shape["typed_effect_types"] == {"chill": 1}

    def test_a_document_without_effects_has_no_typed_counts(self) -> None:
        shape = evaluation.shape_counts({"effects": "not a list"})

        assert shape["typed_effect_count"] is None
        assert shape["typed_effect_types"] is None
        assert shape["drawback_effect_count"] is None

    def test_a_mixed_buff_and_drawback_counts_the_drawback(self) -> None:
        """RFC 0012 E1: ``drawback_effect_count`` is ``budget.is_drawback`` over the validated effects."""
        drawback = make_simple(target="verb.strike.cost", op="add", value=2)
        shape = evaluation.shape_counts(make_skill_doc([make_simple(), drawback]))

        assert shape["drawback_effect_count"] == 1

    def test_an_all_buff_reply_counts_zero_drawbacks(self) -> None:
        shape = evaluation.shape_counts(make_skill_doc([make_simple(), make_simple(value=1.5)]))

        assert shape["drawback_effect_count"] == 0

    def test_a_pure_drawback_reply_counts_each_drawback(self) -> None:
        drawbacks = [
            make_simple(target="verb.strike.cost", op="add", value=2),
            make_simple(target="verb.strike.power", op="mul", value=0.8),
        ]

        assert evaluation.shape_counts(make_skill_doc(drawbacks))["drawback_effect_count"] == 2

    def test_compositional_forms_are_never_a_drawback(self) -> None:
        document = make_skill_doc([make_chain(), make_convert(), make_aura(), make_shape()])

        assert evaluation.shape_counts(document)["drawback_effect_count"] == 0

    @pytest.mark.parametrize(
        "effect",
        [
            {"op": "set", "value": 0.5},
            {"op": "mul", "value": 0.0},
            {"op": "mul", "value": -1.0},
        ],
        ids=["set", "zero-mul", "negative-mul"],
    )
    def test_a_set_op_and_a_non_positive_multiplier_are_not_drawbacks(self, effect: dict[str, object]) -> None:
        assert evaluation.shape_counts(make_skill_doc([make_simple(**effect)]))["drawback_effect_count"] == 0

    @pytest.mark.parametrize(
        "override",
        [
            {"target": "verb.strike.nonsense"},
            {"when": {"field": "nonsense_field", "op": "eq", "value": 1}},
        ],
        ids=["unknown-target", "unknown-when-field"],
    )
    def test_an_unvalidatable_effect_is_not_recorded(self, override: dict[str, object]) -> None:
        """One effect the contract refuses leaves the whole count ``None`` (not recorded), never a false zero."""
        document = make_skill_doc([make_simple(), make_simple(target="verb.strike.cost", op="add", value=2)])
        document["effects"][1] |= override

        assert evaluation.shape_counts(document)["drawback_effect_count"] is None

    @pytest.mark.parametrize(
        ("condition", "depth"),
        [
            ({"field": "hp_pct", "op": "lt", "value": 40}, 1),
            ({"not": {"field": "hp_pct", "op": "lt", "value": 40}}, 2),
            ({"all": [{"field": "a", "op": "eq", "value": 1}, {"any": [{"not": {"field": "b"}}]}]}, 4),
            ("not a condition", 0),
        ],
    )
    def test_condition_depth(self, condition: object, depth: int) -> None:
        assert evaluation.condition_depth(condition) == depth


def _tiered(verdicts: dict[int, BalanceVerdict], calls: list[int]) -> Callable[..., BalanceVerdict]:
    """A ``check_balance`` stand-in answering per tier and recording which tiers it was asked."""

    def fake(_skill: object, crossing: MotifCrossing, **_kwargs: object) -> BalanceVerdict:
        calls.append(crossing.difficulty_tier)
        return verdicts[crossing.difficulty_tier]

    return fake


class TestJudgeReply:
    def test_a_reply_that_is_not_json_stops_at_the_parse_layer(self) -> None:
        judged = evaluation.judge_reply("I would rather not.", CONTEXT)

        assert judged["generation_schema_valid"] is False
        assert judged["parse_ok"] is False
        assert "parse_error" in judged
        assert "engine_accepted" not in judged

    def test_a_valid_reply_reaches_every_layer(self) -> None:
        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        assert judged["generation_schema_valid"] is True
        assert judged["parse_ok"] is True
        assert judged["engine_accepted"] is True
        tiers = judged["balance_tiers"]
        assert isinstance(tiers, list)
        assert len(tiers) == 2
        assert judged["balance_accepted"] in {True, False}

    def test_a_fenced_reply_parses_as_production_parses_it_but_is_not_generation_schema_valid(self) -> None:
        """Production strips a code fence (``parse_skill_document``); the live client would have refused it."""
        judged = evaluation.judge_reply(f"Here you go:\n```json\n{model_reply()}\n```", CONTEXT)

        assert judged["generation_schema_valid"] is False
        assert judged["parse_ok"] is True
        assert "parse_error" not in judged
        assert judged["engine_accepted"] is True

    @pytest.mark.parametrize(("tier", "expected"), [(1, [1, 2]), (MAX_DIFFICULTY_TIER, [3, 3])])
    def test_tiers_follow_balance_tiers(self, monkeypatch: pytest.MonkeyPatch, tier: int, expected: list[int]) -> None:
        calls: list[int] = []
        accepted = verdict(check.ACCEPTED, 0.05)
        monkeypatch.setattr(check, "check_balance", _tiered({1: accepted, 2: accepted, 3: accepted}, calls))

        judged = evaluation.judge_reply(model_reply(), dataclasses.replace(CONTEXT, difficulty_tier=tier))

        assert calls == expected
        assert judged["balance_tier_codes"] == [check.ACCEPTED, check.ACCEPTED]

    def test_an_engine_rejection_never_reaches_balance(self) -> None:
        judged = evaluation.judge_reply(model_reply([make_chain() for _ in range(5)]), CONTEXT)

        assert judged["generation_schema_valid"] is True
        assert judged["engine_accepted"] is False
        assert judged["balance_accepted"] is None
        errors = judged["engine_errors"]
        assert isinstance(errors, dict)
        assert "budget_unreachable" in errors

    def test_dominant_at_both_tiers(self, monkeypatch: pytest.MonkeyPatch) -> None:
        dominant = verdict(check.DOMINANT, 0.4)
        monkeypatch.setattr(check, "check_balance", _tiered({1: dominant, 2: dominant}, []))

        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        assert judged["balance_accepted"] is False
        assert judged["balance_dominant"] is True
        assert judged["balance_harmful"] is False
        assert judged["balance_code"] == check.DOMINANT
        assert judged["balance_tier_codes"] == [check.DOMINANT, check.DOMINANT]

    def test_a_deeper_tier_refusal_is_the_harsher_verdict(self, monkeypatch: pytest.MonkeyPatch) -> None:
        tiers = {1: verdict(check.ACCEPTED, 0.05), 2: verdict(check.HARMFUL, -0.1)}
        monkeypatch.setattr(check, "check_balance", _tiered(tiers, []))

        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        assert judged["balance_code"] == check.HARMFUL
        assert judged["balance_harmful"] is True
        assert judged["balance_dominant"] is False
        assert judged["balance_tier_codes"] == [check.ACCEPTED, check.HARMFUL]

    def test_two_refusals_report_the_one_harsher_verdict_picks(self, monkeypatch: pytest.MonkeyPatch) -> None:
        first, second = verdict(check.DOMINANT, 0.4), verdict(check.HARMFUL, -0.1)
        monkeypatch.setattr(check, "check_balance", _tiered({1: first, 2: second}, []))

        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        harsher = service.harsher_verdict(first, second).code
        assert judged["balance_code"] == harsher
        assert judged["balance_dominant"] is (harsher == check.DOMINANT)
        assert judged["balance_harmful"] is (harsher == check.HARMFUL)
        codes = judged["balance_tier_codes"]
        assert isinstance(codes, list)
        assert set(codes) == {check.DOMINANT, check.HARMFUL}

    def test_the_unmodeled_flag_is_the_union_over_both_stubbed_tiers(self, monkeypatch: pytest.MonkeyPatch) -> None:
        tiers = {
            1: verdict(check.ACCEPTED, 0.05, unmodeled_fields=("terrain",)),
            2: verdict(check.ACCEPTED, 0.05),
        }
        monkeypatch.setattr(check, "check_balance", _tiered(tiers, []))

        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        assert judged["balance_unmodeled"] is True
        rows = judged["balance_tiers"]
        assert isinstance(rows, list)
        assert [row["unmodeled_fields"] for row in rows] == [("terrain",), ()]
        assert [row["unmodeled"] for row in rows] == [True, False]

    @pytest.mark.usefixtures("shape_effects_on")
    def test_a_shape_reply_is_flagged_unmodeled_on_every_tier_row(self) -> None:
        """RFC 0012 A7, through the real ``check_balance``: the sentinel reaches each ``balance_tiers`` row."""
        judged = evaluation.judge_reply(model_reply([make_simple(), make_shape()]), CONTEXT)

        assert judged["generation_schema_valid"] is True
        assert judged["balance_unmodeled"] is True
        rows = judged["balance_tiers"]
        assert isinstance(rows, list)
        # The default shape is heat, so it carries a rider too (RFC 0014 A1).
        assert [row["unmodeled_fields"] for row in rows] == [("rider", "shape"), ("rider", "shape")]
        assert [row["unmodeled"] for row in rows] == [True, True]
        assert judged["typed_effect_count"] == 0
        assert judged["typed_effect_types"] == {}

    @pytest.mark.usefixtures("typed_effects_on")
    def test_a_typed_reply_is_flagged_rider_on_every_tier_row(self) -> None:
        """RFC 0014 A1, through the real ``check_balance``: a typed effect's rider reaches each row."""
        judged = evaluation.judge_reply(model_reply([make_simple(damage_type="heat")]), CONTEXT)

        assert judged["generation_schema_valid"] is True
        assert judged["balance_unmodeled"] is True
        rows = judged["balance_tiers"]
        assert isinstance(rows, list)
        assert [row["unmodeled_fields"] for row in rows] == [("rider",), ("rider",)]
        assert [row["unmodeled"] for row in rows] == [True, True]
        assert judged["typed_effect_count"] == 1

    @pytest.mark.usefixtures("shape_effects_on")
    def test_a_shape_beside_an_unmodeled_when_names_both_on_every_row(self) -> None:
        reply = model_reply([make_simple(when={"field": "terrain", "op": "eq", "value": "heat"}), make_shape()])

        judged = evaluation.judge_reply(reply, CONTEXT)

        rows = judged["balance_tiers"]
        assert isinstance(rows, list)
        assert [row["unmodeled_fields"] for row in rows] == [
            ("rider", "shape", "terrain"),
            ("rider", "shape", "terrain"),
        ]

    def test_an_accepted_zero_delta_is_an_inert_pass(self, monkeypatch: pytest.MonkeyPatch) -> None:
        inert = verdict(check.ACCEPTED, 0.0)
        monkeypatch.setattr(check, "check_balance", _tiered({1: inert, 2: inert}, []))

        judged = evaluation.judge_reply(model_reply(), CONTEXT)

        assert judged["balance_accepted"] is True
        assert judged["balance_inert_pass"] is True

    @pytest.mark.parametrize("lineage", [(), ("skill:a", "skill:b")])
    def test_the_engine_budget_is_the_rows_own_bound(self, lineage: tuple[str, ...]) -> None:
        judged = evaluation.judge_reply(model_reply(), dataclasses.replace(CONTEXT, lineage=lineage))

        assert judged["engine_budget"] == compute_budget(1, len(lineage))

    @pytest.mark.parametrize(
        ("length", "at_cap"),
        [(SKILL_FLAVOR_MAX_LEN - 1, False), (SKILL_FLAVOR_MAX_LEN, True), (SKILL_FLAVOR_MAX_LEN + 20, True)],
        ids=["under", "at", "over"],
    )
    def test_flavor_at_cap_is_the_parsed_flavors_length_against_the_cap(self, length: int, at_cap: bool) -> None:
        judged = evaluation.judge_reply(model_reply(flavor="F" * length), CONTEXT)

        assert judged["flavor_at_cap"] is at_cap

    def test_flavor_at_cap_is_not_recorded_for_an_unparseable_reply(self) -> None:
        judged = evaluation.judge_reply("I would rather not.", CONTEXT)

        assert "flavor_at_cap" not in judged

    def test_drawback_effect_count_is_not_recorded_for_an_unparseable_reply(self) -> None:
        judged = evaluation.judge_reply("not json", CONTEXT)

        assert "drawback_effect_count" not in judged

    def test_drawback_effect_count_is_recorded_for_an_engine_rejected_reply(self) -> None:
        """``shape_counts`` runs before the engine layer, so a rejected reply still records its drawbacks."""
        drawback = make_simple(target="verb.strike.cost", op="add", value=2)
        judged = evaluation.judge_reply(model_reply([drawback, *(make_chain() for _ in range(5))]), CONTEXT)

        assert judged["engine_accepted"] is False
        assert judged["drawback_effect_count"] == 1

    @pytest.mark.parametrize("flavor", [None, 280, ["F" * 280]], ids=["absent", "number", "list"])
    def test_flavor_at_cap_is_not_recorded_without_a_string_flavor(self, flavor: object) -> None:
        reply = json.loads(model_reply())
        if flavor is None:
            del reply["flavor"]
        else:
            reply["flavor"] = flavor

        judged = evaluation.judge_reply(json.dumps(reply), CONTEXT)

        assert judged["parse_ok"] is True
        assert "flavor_at_cap" not in judged

    def test_judge_keys_is_exactly_what_judge_reply_emits(self) -> None:
        outputs = [
            evaluation.judge_reply("not json", CONTEXT),
            evaluation.judge_reply(valid_response(), CONTEXT),
            evaluation.judge_reply(model_reply([make_chain() for _ in range(5)]), CONTEXT),
            evaluation.judge_reply(model_reply(), CONTEXT),
        ]

        assert outputs[1]["generation_schema_valid"] is False
        for output in outputs:
            assert set(output) <= evaluation.JUDGE_KEYS
        assert set().union(*outputs) == evaluation.JUDGE_KEYS
        assert {
            "typed_effect_count",
            "typed_effect_types",
            "flavor_at_cap",
            "drawback_effect_count",
        } <= evaluation.JUDGE_KEYS
        # Emitted exactly where balance ran: never on a parse failure or an engine rejection.
        flags = {"balance_unmodeled", "balance_effects_condition_unmodeled"}
        assert [flags <= set(output) for output in outputs] == [False, True, False, True]
        assert [flags.isdisjoint(output) for output in outputs] == [True, False, True, False]

    @pytest.mark.parametrize(
        ("when", "unmodeled", "ignored", "unmodeled_count"),
        [
            (None, False, 0, 0),
            ({"field": "terrain", "op": "eq", "value": "heat"}, True, 1, 1),
            ({"field": "last_verbs", "op": "in", "value": [["observe", "persuade", "strike"]]}, True, 1, 0),
        ],
        ids=["none", "world-field", "never-held"],
    )
    def test_balance_unmodeled_is_the_verdicts_and_the_static_count_is_the_fields(
        self, when: dict[str, Any] | None, unmodeled: bool, ignored: int, unmodeled_count: int
    ) -> None:
        """The dynamic view (a condition no bot holds) and the static view (a field the sim lacks) differ by design."""
        reply = model_reply([make_simple(target="verb.strike.power", op="mul", value=1.1, when=when)])

        judged = evaluation.judge_reply(reply, CONTEXT)

        assert judged["engine_accepted"] is True
        assert judged["balance_unmodeled"] is unmodeled
        assert judged["balance_effects_condition_ignored"] == ignored
        assert judged["balance_effects_condition_unmodeled"] == unmodeled_count

    def test_prompt_hash_has_no_default(self) -> None:
        missing: dict[str, Any] = {"motif_id": DODGE_THEN_STRIKE, "name": "t-1"}

        with pytest.raises(TypeError):
            JudgeContext(**missing)

    def test_an_empty_prompt_hash_is_refused_by_provenance(self) -> None:
        with pytest.raises(ValueError, match="prompt_hash"):
            evaluation.judge_reply(model_reply(), dataclasses.replace(CONTEXT, prompt_hash=""))


REPLY_FIXTURES = sorted([*FIXTURE_DIR.glob("*.json"), *(FIXTURE_DIR / BY_MOTIF_DIRNAME).glob("*.json")])
FENCED_FIXTURES = ("2169c2b6ea556233.json", "ae35ea88daf0b0ad.json")
STORED_PROMPT_FIXTURES = [path for path in REPLY_FIXTURES if "prompt" in json.loads(path.read_text())]


@pytest.mark.parametrize("path", STORED_PROMPT_FIXTURES, ids=lambda path: path.name)
def test_a_fixture_that_stores_its_prompt_is_filed_under_that_prompts_key(path: Path) -> None:
    """A re-key edits the file name and the stored prompt by hand; this holds the two together."""
    assert STORED_PROMPT_FIXTURES
    assert prompt_key(json.loads(path.read_text())["prompt"]) == path.stem


def _fixture_motif(path: Path) -> str:
    return path.stem if path.parent.name == BY_MOTIF_DIRNAME else DODGE_THEN_STRIKE


@pytest.mark.parametrize("path", REPLY_FIXTURES, ids=lambda path: path.name)
def test_judge_matches_production_judge(path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """The harness re-composes parse, validate and balance; production's ``_judge`` is the reference."""
    monkeypatch.setattr(settings, "balance_gate", "record")
    raw = str(json.loads(path.read_text())["response"])
    motif_id = _fixture_motif(path)

    outcome = service._judge(raw, make_crossing(motif_id=motif_id), PROMPT_HASH, service._Ancestry())
    judged = evaluation.judge_reply(raw, JudgeContext(motif_id=motif_id, prompt_hash=PROMPT_HASH, name=path.stem))

    if judged["parse_ok"] is False:
        assert outcome.skill is None
        return
    assert judged["engine_accepted"] == (outcome.skill is not None)
    if judged["engine_accepted"]:
        assert judged["balance_code"] == outcome.balance_code
        assert judged["balance_delta"] == outcome.balance_delta
        # Both sides read ``check.merge_unmodeled`` over the same two tiers' verdicts.
        assert judged["balance_unmodeled"] == outcome.unmodeled
        tiers = judged["balance_tiers"]
        assert isinstance(tiers, list)
        assert {name for row in tiers for name in row["unmodeled_fields"]} == set(outcome.unmodeled_fields)
    else:
        assert outcome.balance_code is None
        assert outcome.balance_delta is None


@pytest.mark.parametrize(
    ("name", "flag"),
    [("4bf6d9c3d903fc28.json", ("last_verbs",)), ("eed7c30ebd3e3b25.json", ())],
    ids=["observe-persuade-strike", "dodge-strike-strike"],
)
def test_a_recorded_last_verbs_reply_is_flagged_only_when_no_bot_holds_it(
    name: str, flag: tuple[str, ...], monkeypatch: pytest.MonkeyPatch
) -> None:
    """``observe, persuade, strike`` is held by neither shipped bot; ``dodge, strike, strike`` is (R-A)."""
    monkeypatch.setattr(settings, "balance_gate", "record")
    raw = str(json.loads((FIXTURE_DIR / name).read_text())["response"])

    outcome = service._judge(raw, make_crossing(motif_id=DODGE_THEN_STRIKE), PROMPT_HASH, service._Ancestry())

    assert outcome.skill is not None
    assert outcome.unmodeled is bool(flag)
    assert outcome.unmodeled_fields == flag


def test_the_fenced_fixtures_are_in_the_parity_set_and_parse() -> None:
    names = {path.name for path in REPLY_FIXTURES}
    assert set(FENCED_FIXTURES) <= names
    for name in FENCED_FIXTURES:
        raw = str(json.loads((FIXTURE_DIR / name).read_text())["response"])
        assert "```" in raw
        assert evaluation.judge_reply(raw, CONTEXT)["parse_ok"] is True


class TestBalanceInterpretation:
    """What the simulator reads, measured rather than asserted by a literal."""

    def test_the_static_block_applies_a_when_and_per_round_gating_is_conditional_arenas(self) -> None:
        """D-NET (ARCHITECTURE.md): a modeled ``when`` is gated per round."""
        conditional = make_simple(when={"field": "hp_pct", "op": "lt", "value": 40})

        assert stats.apply_effects([conditional]) == stats.apply_effects([make_simple()])
        assert stats.conditional_arenas([conditional], 0) is not None

    def test_compositional_forms_leave_the_stat_block_alone(self) -> None:
        assert stats.apply_effects([make_chain(), make_convert(), make_aura()]) == dict(stats.PLAYER_STATS)

    def test_a_body_max_effect_is_interpreted_now_the_sim_reads_it(self) -> None:
        """RFC 0015 A1: ``resource.body.max`` joined ``PLAYER_STATS``; behavior change, intended."""
        counts = evaluation.balance_interpretation([make_simple(target="resource.body.max", op="add", value=40.0)])

        assert counts == {
            "balance_effects_interpreted": 1,
            "balance_effects_condition_ignored": 0,
            "balance_effects_condition_unmodeled": 0,
            "balance_effects_form_ignored": 0,
        }

    def test_a_gated_body_max_effect_builds_a_conditional_arena(self) -> None:
        """The second ``PLAYER_STATS`` consumer, ``stats.conditional_arenas``'s gate, picks the stat up too."""
        effect = make_simple(target="resource.body.max", op="add", value=40.0)
        gated = make_simple(
            target="resource.body.max", op="add", value=40.0, when={"field": "hp_pct", "op": "lt", "value": 40}
        )

        assert stats.conditional_arenas([gated], 0) is not None
        assert stats.apply_effects([effect])[stats.BODY_MAX] == 190.0

    def test_the_constant_states_what_was_measured(self) -> None:
        """Still False: chain, convert, aura and duration are never seen, and ``when`` only for the measured set."""
        assert evaluation.BALANCE_INTERPRETS_COMPOSITIONAL_AND_WHEN is False

    def test_each_effect_is_counted_by_what_balance_does_with_it(self) -> None:
        counts = evaluation.balance_interpretation(
            [
                make_simple(when={"field": "hp_pct", "op": "lt", "value": 40}),
                make_simple(when={"field": "terrain", "op": "eq", "value": "heat"}),
                make_simple(target="verb.deceive.power"),
                make_chain(),
                make_aura(when={"field": "terrain", "op": "eq", "value": "heat"}),
            ]
        )

        assert counts == {
            "balance_effects_interpreted": 2,
            "balance_effects_condition_ignored": 2,
            "balance_effects_condition_unmodeled": 1,
            "balance_effects_form_ignored": 2,
        }

    def test_a_typed_effect_is_interpreted_and_never_condition_unmodeled(self) -> None:
        """RFC 0014 A1: the rider flags the verdict, but the condition count stays ``when``-only."""
        counts = evaluation.balance_interpretation([make_simple(damage_type="heat"), make_simple(damage_type="shock")])

        assert counts == {
            "balance_effects_interpreted": 2,
            "balance_effects_condition_ignored": 0,
            "balance_effects_condition_unmodeled": 0,
            "balance_effects_form_ignored": 0,
        }

    def test_a_shape_is_form_ignored_and_never_interpreted(self) -> None:
        counts = evaluation.balance_interpretation([make_simple(), make_shape()])

        assert counts == {
            "balance_effects_interpreted": 1,
            "balance_effects_condition_ignored": 0,
            "balance_effects_condition_unmodeled": 0,
            "balance_effects_form_ignored": 1,
        }

    @pytest.mark.parametrize(
        ("when", "ignored", "unmodeled"),
        [
            ({"field": "hp_pct", "op": "lt", "value": 40}, 1, 0),
            ({"field": "telegraph_tier", "op": "ge", "value": 2}, 1, 1),
            ({"field": "last_verbs", "op": "in", "value": [["observe", "persuade", "strike"]]}, 1, 0),
        ],
        ids=["modeled", "unmodeled", "never-held"],
    )
    def test_the_unmodeled_count_is_static_and_the_legacy_count_carries_every_condition(
        self, when: dict[str, Any], ignored: int, unmodeled: int
    ) -> None:
        """``balance_effects_condition_ignored`` keeps its pre-A5 meaning; a never-held condition is not counted."""
        counts = evaluation.balance_interpretation([make_simple(when=when)])

        assert counts["balance_effects_condition_ignored"] == ignored
        assert counts["balance_effects_condition_unmodeled"] == unmodeled

    def test_an_auras_unmodeled_when_is_in_neither_count(self) -> None:
        counts = evaluation.balance_interpretation([make_aura(when={"field": "terrain", "op": "eq", "value": "heat"})])

        assert counts["balance_effects_condition_ignored"] == 0
        assert counts["balance_effects_condition_unmodeled"] == 0

    def test_a_simple_effect_on_a_stat_the_simulator_lacks_is_not_interpreted(self) -> None:
        assert "verb.deceive.power" not in stats.PLAYER_STATS
        counts = evaluation.balance_interpretation([make_simple(target="verb.deceive.power")])

        assert counts["balance_effects_interpreted"] == 0


def test_schema_name_is_the_production_name() -> None:
    response_format = prompt_response_format(PROMPT)

    assert response_format is not None
    assert response_format["json_schema"]["name"] == evaluation.SCHEMA_NAME


def _row(**keys: object) -> dict[str, object]:
    base: dict[str, object] = {
        "phase": "capture",
        "case": "A-1",
        "finish_reason": "stop",
        "prompt_tokens": 1,
        "completion_tokens": 2,
        "max_tokens": 512,
        "seconds": 1.0,
        "effect_count": 3,
        "truncated": False,
        "error_type": None,
    }
    return base | keys


class TestRows:
    def test_append_row_scrubs_flushes_and_round_trips(self, tmp_path: Path) -> None:
        rows_path, progress_path = tmp_path / "rows.jsonl", tmp_path / "progress.log"

        evaluation.append_row(
            rows_path, _row(error=f"refused at {BASE_URL}"), Scrubber(BASE_URL), progress_path=progress_path
        )

        (row,) = evaluation.read_rows(rows_path)
        assert row["error"] == f"refused at {evaluation.HOST_PLACEHOLDER}"
        assert ADDRESS not in rows_path.read_text() + progress_path.read_text()
        assert progress_path.read_text().count("\n") == 1

    def test_reading_a_missing_file_gives_no_rows(self, tmp_path: Path) -> None:
        assert evaluation.read_rows(tmp_path / "absent.jsonl") == []

    def test_write_rows_replaces_the_file(self, tmp_path: Path) -> None:
        path = tmp_path / "rows.jsonl"
        evaluation.write_rows(path, [_row(), _row(case="A-2")], Scrubber())
        evaluation.write_rows(path, [_row(case="A-3")], Scrubber())

        assert [row["case"] for row in evaluation.read_rows(path)] == ["A-3"]

    def test_progress_summary_is_the_capture_line_format(self) -> None:
        line = evaluation.progress_summary(_row())

        stamp, rest = line.split(" ", 1)
        datetime.fromisoformat(stamp)
        assert rest == (
            "capture A-1 finish=stop prompt=1 completion=2 cap=512 seconds=1.0 effects=3 truncated=False error=None"
        )

    def test_trailing_timeouts_counts_only_the_tail(self) -> None:
        rows = [{"timed_out": True}, {"timed_out": False}, {"timed_out": True}, {"timed_out": True}]

        assert evaluation.trailing_timeouts(rows) == 2

    @pytest.mark.parametrize(
        ("row", "reason"),
        [
            ({"prompt_hash": "", "response": "{}", "motif_id": DODGE_THEN_STRIKE}, "no prompt hash"),
            ({"response": "{}", "motif_id": DODGE_THEN_STRIKE}, "no prompt hash"),
            ({"prompt_hash": PROMPT_HASH, "motif_id": DODGE_THEN_STRIKE}, "no reply text"),
            ({"prompt_hash": PROMPT_HASH, "response": "{}"}, "no motif id"),
        ],
    )
    def test_rejudge_skips_what_it_cannot_judge(self, row: dict[str, object], reason: str) -> None:
        (rejudged,) = evaluation.rejudge_rows([row])

        assert rejudged["rejudge_skipped"] == reason
        assert "parse_ok" not in rejudged

    def test_rejudge_uses_the_current_schema_not_a_stored_prompt(self, monkeypatch: pytest.MonkeyPatch) -> None:
        row = {
            "prompt_hash": PROMPT_HASH,
            "prompt_chars": 24229,
            "response": model_reply(),
            "motif_id": DODGE_THEN_STRIKE,
        }

        (current,) = evaluation.rejudge_rows([row])
        monkeypatch.setattr(evaluation, "skill_output_schema", lambda: {"type": "object", "maxProperties": 1})
        (stricter,) = evaluation.rejudge_rows([row])

        assert current["generation_schema_valid"] is True
        assert current["balance_source"] == "simulated_now"
        assert stricter["generation_schema_valid"] is False

    def test_rejudge_replaces_stale_verdicts(self) -> None:
        row = {
            "prompt_hash": PROMPT_HASH,
            "response": model_reply(),
            "motif_id": DODGE_THEN_STRIKE,
            "lineage": ["skill:a", "skill:b"],
            "engine_budget": 99.0,
        }

        (rejudged,) = evaluation.rejudge_rows([row])

        assert rejudged["engine_budget"] == compute_budget(1, 2)

    def test_rejudge_reads_a_lineage_depth_when_no_lineage_is_stored(self) -> None:
        row = {
            "prompt_hash": PROMPT_HASH,
            "response": model_reply(),
            "motif_id": DODGE_THEN_STRIKE,
            "lineage_depth": 2,
        }

        (rejudged,) = evaluation.rejudge_rows([row])

        assert rejudged["engine_budget"] == compute_budget(1, 2)


class TestRunCase:
    @pytest.mark.asyncio
    async def test_the_request_facts_come_from_the_spec(self, usage: evaluation.Usage) -> None:
        row = await evaluation.run_case(StubClient(model_reply()), CASE, usage=usage, scrub=Scrubber())
        no_temperature = await evaluation.run_case(
            StubClient(model_reply()), dataclasses.replace(CASE, temperature=None), usage=usage, scrub=Scrubber()
        )

        assert row["temperature"] == CASE.temperature
        assert no_temperature["temperature"] is None
        assert row["request_options"] == dict(SKILL_MODEL_OPTIONS)
        assert row["model"] == "test"
        assert row["timeout_s"] == 60.0
        assert row["schema_name"] == evaluation.SCHEMA_NAME

    def test_case_spec_defaults_are_not_shared(self) -> None:
        first = CaseSpec(name="a", motif_id=DODGE_THEN_STRIKE, prompt=PROMPT)
        second = CaseSpec(name="b", motif_id=DODGE_THEN_STRIKE, prompt=PROMPT)

        assert first.meta is not second.meta
        assert first.options is not second.options
        assert isinstance(first.meta, dict)
        first.meta["written"] = True
        assert second.meta == {}

    @pytest.mark.asyncio
    async def test_a_stub_reply_is_received_but_no_transport_was_observed(self, usage: evaluation.Usage) -> None:
        client = StubClient(model_reply())

        row = await evaluation.run_case(client, CASE, usage=usage, scrub=Scrubber())

        assert row["reply_received"] is True
        assert row["transport_completed"] is False
        assert row["finish_reason"] is None
        assert row["usage"] is None
        assert row["unrecorded"] == ["finish_reason", "usage"]
        assert row["client_kind"] == classify_client_kind(client).value
        assert row["parse_ok"] is True

    @pytest.mark.asyncio
    async def test_the_real_client_record_is_attributed(
        self, usage: evaluation.Usage, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        body = load_completion_budget_fixture("long_reply")
        ScriptedPost(body).install(monkeypatch)
        client = LiveModelClient(
            base_url="http://example.test/v1", model="test", request_options=dict(SKILL_MODEL_OPTIONS)
        )
        prompt = build_prompt(make_prompt_input(motif_id="sneak_observe", world_flavor=WORLD_FLAVOR))

        row = await evaluation.run_case(
            client, dataclasses.replace(CASE, motif_id="sneak_observe", prompt=prompt), usage=usage, scrub=Scrubber()
        )

        assert row["finish_reason"] == body["choices"][0]["finish_reason"]
        assert row["usage"] == body["usage"]
        assert row["prompt_tokens"] == body["usage"]["prompt_tokens"]
        assert row["completion_tokens"] == body["usage"]["completion_tokens"]
        assert row["transport_completed"] is True
        assert row["reply_received"] is True
        assert row["unrecorded"] == []
        assert row["client_kind"] == "live"
        assert row["base_url"] == evaluation.HOST_PLACEHOLDER

    @pytest.mark.asyncio
    async def test_a_model_output_error_keeps_the_partial(self, usage: evaluation.Usage) -> None:
        row = await evaluation.run_case(
            StubClient(ModelOutputError("exhausted", "partial")), CASE, usage=usage, scrub=Scrubber()
        )

        assert row["partial_response"] == "partial"
        assert row["error_type"] == "ModelOutputError"
        assert row["reply_received"] is False
        assert "parse_ok" not in row
        assert "engine_accepted" not in row

    @pytest.mark.asyncio
    async def test_a_timeout_is_marked(self, usage: evaluation.Usage) -> None:
        row = await evaluation.run_case(StubClient(httpx.ConnectTimeout("slow")), CASE, usage=usage, scrub=Scrubber())

        assert row["timed_out"] is True
        assert row["transport_completed"] is False
        assert row["reply_received"] is False

    @pytest.mark.asyncio
    async def test_an_error_string_is_scrubbed_eagerly(self, usage: evaluation.Usage) -> None:
        error = httpx.ConnectError(f"refused {BASE_URL}/chat/completions")

        row = await evaluation.run_case(StubClient(error), CASE, usage=usage, scrub=Scrubber(BASE_URL))

        assert ADDRESS not in str(row["error"])

    @pytest.mark.asyncio
    async def test_a_missing_recorded_fixture_is_a_failed_call(self, usage: evaluation.Usage, tmp_path: Path) -> None:
        row = await evaluation.run_case(RecordedModelClient(tmp_path), CASE, usage=usage, scrub=Scrubber())

        assert row["error_type"] == "FixtureMissingError"
        assert row["reply_received"] is False
        assert row["transport_completed"] is False
        assert row["timed_out"] is False
        assert row["client_kind"] == "recorded"

    @pytest.mark.asyncio
    async def test_a_recorded_reply_is_judged_without_transport(self, usage: evaluation.Usage, tmp_path: Path) -> None:
        write_recorded_response(tmp_path, PROMPT, model_reply())

        row = await evaluation.run_case(RecordedModelClient(tmp_path), CASE, usage=usage, scrub=Scrubber())

        assert row["reply_received"] is True
        assert row["transport_completed"] is False
        assert row["parse_ok"] is True
        assert row["base_url"] is None

    @pytest.mark.asyncio
    async def test_a_prompt_without_a_schema_is_refused(self, usage: evaluation.Usage) -> None:
        with pytest.raises(ValueError, match="response schema"):
            await evaluation.run_case(
                StubClient("{}"), dataclasses.replace(CASE, prompt="bare prompt"), usage=usage, scrub=Scrubber()
            )


def test_attach_usage_is_reversible() -> None:
    logger = logging.getLogger(evaluation.USAGE_LOGGER_NAME)
    level_before = logger.level

    usage = evaluation.attach_usage()
    attached = usage in logger.handlers
    level_attached = logger.level
    usage.detach()

    assert attached
    assert level_attached == logging.INFO
    assert usage not in logger.handlers
    assert logger.level == level_before
    with usage.collect() as observed:
        logger.info("model_completion_usage", extra={"usage": {"completion_tokens": 1}, "finish_reason": "stop"})
    assert observed == {}


class TestUsageAttribution:
    """Two calls in flight at once each keep their own usage record (R6)."""

    @pytest.mark.asyncio
    async def test_concurrent_calls_keep_their_own_records(self, usage: evaluation.Usage) -> None:
        hold = asyncio.Event()
        first = UsageLoggingClient(
            model_reply(), finish_reason="length", usage={"prompt_tokens": 10, "completion_tokens": 768}, hold=hold
        )
        second = UsageLoggingClient(
            model_reply(), finish_reason="stop", usage={"prompt_tokens": 20, "completion_tokens": 40}
        )
        silent = StubClient(model_reply())

        first_task = asyncio.create_task(evaluation.run_case(first, CASE, usage=usage, scrub=Scrubber()))
        await asyncio.wait_for(first.logged.wait(), WAIT_S)
        second_row, silent_row = await asyncio.gather(
            evaluation.run_case(second, CASE, usage=usage, scrub=Scrubber()),
            evaluation.run_case(silent, CASE, usage=usage, scrub=Scrubber()),
        )
        hold.set()
        first_row = await asyncio.wait_for(first_task, WAIT_S)

        assert (first_row["finish_reason"], first_row["prompt_tokens"], first_row["completion_tokens"]) == (
            "length",
            10,
            768,
        )
        assert (second_row["finish_reason"], second_row["prompt_tokens"], second_row["completion_tokens"]) == (
            "stop",
            20,
            40,
        )
        assert first_row["usage"] == {"prompt_tokens": 10, "completion_tokens": 768}
        assert second_row["usage"] == {"prompt_tokens": 20, "completion_tokens": 40}
        assert first_row["truncated"] is True
        assert second_row["truncated"] is False
        assert first_row["transport_completed"] is True
        assert second_row["transport_completed"] is True
        assert first_row["tokens_per_second"] != second_row["tokens_per_second"]
        assert silent_row["transport_completed"] is False
        assert silent_row["finish_reason"] is None

    @pytest.mark.asyncio
    async def test_a_record_outside_any_call_is_dropped(self, usage: evaluation.Usage) -> None:
        logging.getLogger(evaluation.USAGE_LOGGER_NAME).info(
            "model_completion_usage", extra={"usage": {"completion_tokens": 9}, "finish_reason": "stop"}
        )

        row = await evaluation.run_case(StubClient(model_reply()), CASE, usage=usage, scrub=Scrubber())

        assert row["transport_completed"] is False
        assert row["finish_reason"] is None
