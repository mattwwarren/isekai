"""Judge, scrub and record model replies for an evaluation (docs/evaluations/README.md, #659).

The one copy of what the dated evaluation drivers share: the scrubber that
keeps a LAN address and a player's identity out of every artifact, the model
endpoint check, the per-call usage collector, the layered verdicts on one
reply, and the JSONL row IO. ``docs/evaluations/2026-10-05-completion-budget/capture.py``
and the 2026-10-14 sweep driver both import it; neither keeps a private copy.

This module never builds a model client. It drives whichever ``ModelClient``
it is handed -- a stub, a ``RecordedModelClient``, or a live client the dated
driver built -- so no test that imports it can reach a model (D-LLM). Its one
network touch is ``check_models``, a plain GET of the endpoint's model list
that a driver runs before it builds anything.

It emits no audit record and no metric of its own. Re-judging a reply goes
through the validator and the balance check, so a refused reply logs their
own ``skill_rejected`` and ``balance_rejected`` warnings; no handler is
installed here for those.

Each rubric layer is reported separately and a lower pass is never promoted:
``generation_schema_valid`` (the reply as the model sent it, against the
request's schema), ``parse_ok`` (production's parse, which strips a code
fence), the engine's verdict, then balance at each tier ``balance_tiers``
names.
"""

from __future__ import annotations

import contextlib
import dataclasses
import hashlib
import json
import logging
import re
import sys
import time
from collections.abc import Iterator, Mapping, Sequence
from contextvars import ContextVar
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx
import jsonschema
from pydantic import TypeAdapter, ValidationError

from isekai_oracle.balance import check, modeled
from isekai_oracle.balance.stats import PLAYER_STATS
from isekai_oracle.contract.common import DamageType, EffectForm
from isekai_oracle.contract.effect import Effect, SimpleEffect
from isekai_oracle.contract.event import EVENT_DAMAGE_TYPE_FIELD
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN, Provenance, Skill
from isekai_oracle.domain import social
from isekai_oracle.invention.client import FixtureMissingError, ModelClient, ModelOutputError, prompt_key
from isekai_oracle.invention.evaluation_stats import (
    BALANCE_UNMODELED_KEY,
    CONDITION_COUNT_KEY,
    DRAWBACK_EFFECT_COUNT_KEY,
    TYPED_EFFECT_COUNT_KEY,
)
from isekai_oracle.invention.messages import chat_prompt, prompt_response_format
from isekai_oracle.invention.model_calls import classify_client_kind
from isekai_oracle.invention.parse import parse_skill_document, strip_wrapper
from isekai_oracle.invention.schema import skill_output_schema
from isekai_oracle.invention.service import balance_tiers, harsher_verdict
from isekai_oracle.models.model_call import ModelCallClientKind
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.skills.budget import compute_budget, is_drawback
from isekai_oracle.skills.validator import ValidationResult, validate

HOST_PLACEHOLDER = "<lm-studio-host>"
PLAYER_PLACEHOLDER = "<player-id>"
OFFER_PLACEHOLDER = "<offer-id>"
NPC_PLACEHOLDER = "<npc-id>"
PERSONA_PLACEHOLDER = "<persona-id>"
NOT_RECORDED = "not recorded"
USAGE_LOGGER_NAME = "isekai_oracle.invention.client"
"""The logger ``LiveModelClient`` writes its ``model_completion_usage`` record on."""
USAGE_RECORD = "model_completion_usage"
DIFFICULTY_TIER = 1
CONSECUTIVE_TIMEOUT_LIMIT = 2
CHECK_TIMEOUT_S = 10.0
PLAY_EXPORT_SOURCE = "play-export"
"""The source identifier shared by play-call exports and their aggregate report."""


def _production_schema_name() -> str:
    response_format = prompt_response_format(chat_prompt(system="", user="", response_schema={}))
    if response_format is None:
        msg = "the prompt response format did not provide a schema name"
        raise RuntimeError(msg)
    name = response_format["json_schema"].get("name")
    if not isinstance(name, str):
        msg = "the prompt response format schema name is not a string"
        raise TypeError(msg)
    return name


SCHEMA_NAME = _production_schema_name()
"""The current name produced by ``prompt_response_format`` for skill prompts."""
SIMULATED_NOW = "simulated_now"
"""``balance_source`` for a verdict this code computed, not one read off a job row."""

BALANCE_INTERPRETS_COMPOSITIONAL_AND_WHEN = False
"""Measured, not assumed: the balance sim resolves only a ``SimpleEffect`` whose target is a
``PLAYER_STATS`` key, so ``duration`` and the chain, convert, aura and shape forms never move a
simulated fight. Since RFC 0012 A5 (D-NET in ARCHITECTURE.md) it evaluates a
``when`` per round only for the measured set: a condition over the modeled fields that some shipped
bot holds (``balance.check.is_measured``). A ``when`` outside the measured set is applied always and
flags the verdict ``unmodeled``, and so does a shape effect (RFC 0012 A7), which never moves a
simulated fight, and so does an effect carrying a rider (RFC 0014 A1: a simple or shape effect
whose ``damage_type`` has a rider-table row), which the sim never models, flagged ``"rider"``.
Still False, because most of what the name covers is still unseen.
``test_evaluation.TestBalanceInterpretation`` pins each half."""

_OFFER_PREFIX = "offer:"
_ID = r"[\w-]+"
_SEGMENTED_ID = rf"{_ID}(?::{_ID})*"
_IPV4 = re.compile(r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")
_IDENTITY_PATTERNS: tuple[tuple[re.Pattern[str], str], ...] = (
    # An offer id is ``offer:<actor>:<session>:<seq>`` (#1152); it goes first and whole, so no
    # ``offer:<player-id>:...`` remnant carries the player's session or sequence.
    (
        re.compile(rf"\b{re.escape(_OFFER_PREFIX + social.PLAYER_ACTOR_PREFIX)}{_ID}(?::{_ID})+"),
        OFFER_PLACEHOLDER,
    ),
    # A persona-backed NPC actor is ``npc:persona:r1:0:2``: replaced whole, before ``persona:``.
    (re.compile(rf"\b{re.escape(social.NPC_ACTOR_PREFIX)}{_SEGMENTED_ID}"), NPC_PLACEHOLDER),
    (re.compile(rf"\b{re.escape(social.PERSONA_ID_PREFIX)}{_SEGMENTED_ID}"), PERSONA_PLACEHOLDER),
    (re.compile(rf"\b{re.escape(social.PLAYER_ACTOR_PREFIX)}{_ID}"), PLAYER_PLACEHOLDER),
)

JUDGE_KEYS: frozenset[str] = frozenset(
    {
        "generation_schema_valid",
        "parse_error",
        "parse_ok",
        "effect_count",
        CONDITION_COUNT_KEY,
        "max_condition_depth",
        "forms",
        "form_counts",
        TYPED_EFFECT_COUNT_KEY,
        "typed_effect_types",
        DRAWBACK_EFFECT_COUNT_KEY,
        "flavor_at_cap",
        "engine_accepted",
        "engine_scaled_by",
        "engine_power_total",
        "engine_budget",
        "engine_errors",
        "balance_tiers",
        "balance_tier_codes",
        "balance_accepted",
        "balance_code",
        "balance_delta",
        "balance_dominant",
        "balance_harmful",
        "balance_inert_pass",
        BALANCE_UNMODELED_KEY,
        "balance_effects_interpreted",
        # legacy name: counts carried conditions
        "balance_effects_condition_ignored",
        "balance_effects_condition_unmodeled",
        "balance_effects_form_ignored",
        "balance_sees_compositional_and_when",
    }
)
"""Every key ``judge_reply`` can emit; the exporter fills the absent ones with ``None``."""

EFFECT_FORMS = ("simple", "chain", "convert", "aura", EffectForm.SHAPE.value)
_DAMAGE_TYPE_VALUES: tuple[str, ...] = tuple(member.value for member in DamageType)
"""The contract's type values in declaration order; a tuple so an unhashable ``damage_type`` compares, never raises."""
_EFFECT_ADAPTER: TypeAdapter[Effect] = TypeAdapter(Effect)
"""One raw effect dict to its contract model, the way ``contract.validate`` reads an ``effect`` fixture."""


class Scrubber:
    """Replaces a model host, any IPv4-shaped token and every player or persona identity token.

    The host literals are the base URLs given, their netlocs and their
    hostnames, so a ``.lan`` or mDNS name is scrubbed even though no pattern
    could recognise it. The identity patterns are token-bounded -- a word
    boundary before the prefix and an id immediately after the colon -- so a
    bare number, ``player: x`` or ``myplayer:1`` is left alone. They are built
    from ``domain.social``'s prefixes, so a renamed prefix moves the scrubber
    with it.
    """

    def __init__(self, *base_urls: str | None) -> None:
        literals: set[str] = set()
        for base_url in base_urls:
            if not base_url:
                continue
            trimmed = base_url.rstrip("/")
            parts = urlsplit(trimmed)
            literals.update(value for value in (trimmed, parts.netloc, parts.hostname) if value)
        # Longest first, so a base URL is replaced before the host inside it.
        self._literals = sorted(literals, key=len, reverse=True)

    def text(self, value: str) -> str:
        for literal in self._literals:
            value = value.replace(literal, HOST_PLACEHOLDER)
        value = _IPV4.sub(HOST_PLACEHOLDER, value)
        for pattern, placeholder in _IDENTITY_PATTERNS:
            value = pattern.sub(placeholder, value)
        return value

    def deep(self, value: object) -> object:
        if isinstance(value, str):
            return self.text(value)
        if isinstance(value, Mapping):
            return {self.text(str(key)): self.deep(item) for key, item in value.items()}
        if isinstance(value, list | tuple):
            return [self.deep(item) for item in value]
        return value

    def row(self, row: Mapping[str, Any]) -> dict[str, Any]:
        """``deep`` for one row, typed as the row it was."""
        return {self.text(str(key)): self.deep(item) for key, item in row.items()}


async def check_models(base_url: str, model: str, timeout_s: float) -> int:
    """Require ``model`` among the ids ``GET {base_url}/models`` lists; 0 when served, 2 otherwise.

    An exception is reported by its type name only: its message can carry the
    address the scrubber exists to keep out of the transcript.
    """
    try:
        async with httpx.AsyncClient(timeout=timeout_s) as client:
            response = await client.get(f"{base_url.rstrip('/')}/models")
        response.raise_for_status()
        served = [str(item.get("id")) for item in response.json().get("data", [])]
    except (httpx.HTTPError, ValueError) as exc:
        print(f"unreachable: {type(exc).__name__}", file=sys.stderr)
        return 2
    if model not in served:
        print(f"model {model} is not served; served: {served}", file=sys.stderr)
        return 2
    print(f"ok: {model} served ({len(served)} model(s) listed)")
    return 0


_CALL_USAGE: ContextVar[dict[str, Any] | None] = ContextVar("evaluation_call_usage", default=None)


class Usage(logging.Handler):
    """Collects ``model_completion_usage`` per call, never into one shared slot (R6).

    ``collect()`` binds a fresh dict to a context variable for one call;
    ``emit`` runs synchronously in the logging call's own context, so it
    writes into the dict of the call that logged. Two calls in flight at once
    under ``asyncio.gather`` each run in their own task's context copy, so
    neither can overwrite or reset the other's record. A record logged outside
    any ``collect()`` is dropped rather than attached to the next call.
    """

    def __init__(self) -> None:
        super().__init__()
        self._logger: logging.Logger | None = None
        self._level_before = logging.NOTSET

    @staticmethod
    @contextlib.contextmanager
    def collect() -> Iterator[dict[str, Any]]:
        observed: dict[str, Any] = {}
        token = _CALL_USAGE.set(observed)
        try:
            yield observed
        finally:
            _CALL_USAGE.reset(token)

    def emit(self, record: logging.LogRecord) -> None:
        if record.msg != USAGE_RECORD:
            return
        observed = _CALL_USAGE.get()
        if observed is None:
            return
        observed["usage"] = getattr(record, "usage", None)
        observed["finish_reason"] = getattr(record, "finish_reason", None)

    def attach(self, logger: logging.Logger) -> None:
        self._logger = logger
        self._level_before = logger.level
        logger.setLevel(logging.INFO)
        logger.addHandler(self)

    def detach(self) -> None:
        """Remove the handler and restore the logger's level, undoing ``attach``."""
        if self._logger is None:
            return
        self._logger.removeHandler(self)
        self._logger.setLevel(self._level_before)
        self._logger = None


def attach_usage() -> Usage:
    """A ``Usage`` collector on the client logger at INFO; ``detach()`` undoes both."""
    usage = Usage()
    usage.attach(logging.getLogger(USAGE_LOGGER_NAME))
    return usage


def condition_depth(condition: object) -> int:
    if not isinstance(condition, Mapping):
        return 0
    for key in ("all", "any"):
        children = condition.get(key)
        if isinstance(children, list):
            return 1 + max((condition_depth(child) for child in children), default=0)
    if "not" in condition:
        return 1 + condition_depth(condition["not"])
    return 1


def shape_counts(document: object) -> dict[str, object]:
    """Achieved effect count, per-form counts, conditional-effect count and deepest condition, off the reply.

    ``typed_effect_count`` and ``typed_effect_types`` (RFC 0012 A3) count the
    non-shape effects whose ``damage_type`` is one of the contract's types; an
    explicit null, a non-string or an unknown value such as ``"magic"`` does
    not count (the validator refuses such a skill upstream). A shape effect is
    never counted, since its type is required rather than a choice (RFC 0012
    A7): it is reported through its own facet, ``shape:<verb>:<damage_type>``
    (``evaluation_report``). Zero typed effects is ``0`` and ``{}``; both are
    ``None`` when ``effects`` is not a list.

    ``drawback_effect_count`` (RFC 0012 E1) counts the effects
    ``skills.budget.is_drawback`` calls a drawback, each effect validated
    against the contract first. It is ``None`` (not recorded, never a false
    zero) when ``effects`` is not a list or any effect fails validation or the
    good-direction lookup.
    """
    effects = document.get("effects") if isinstance(document, Mapping) else None
    if not isinstance(effects, list):
        return dict.fromkeys(
            (
                "effect_count",
                CONDITION_COUNT_KEY,
                "max_condition_depth",
                "forms",
                "form_counts",
                TYPED_EFFECT_COUNT_KEY,
                "typed_effect_types",
                DRAWBACK_EFFECT_COUNT_KEY,
            )
        )
    mappings = [effect for effect in effects if isinstance(effect, Mapping)]
    conditional = [effect.get("when") for effect in mappings if effect.get("when") is not None]
    forms = [str(effect.get("form", "simple")) for effect in mappings]
    types = [
        kind
        for effect in mappings
        if effect.get("form") != EffectForm.SHAPE.value
        and (kind := effect.get(EVENT_DAMAGE_TYPE_FIELD)) in _DAMAGE_TYPE_VALUES
    ]
    return {
        "effect_count": len(effects),
        CONDITION_COUNT_KEY: len(conditional),
        "max_condition_depth": max((condition_depth(when) for when in conditional), default=0),
        "forms": sorted(set(forms)),
        "form_counts": {form: forms.count(form) for form in EFFECT_FORMS if form in forms},
        TYPED_EFFECT_COUNT_KEY: len(types),
        "typed_effect_types": {value: types.count(value) for value in _DAMAGE_TYPE_VALUES if value in types},
        DRAWBACK_EFFECT_COUNT_KEY: _drawback_count(effects),
    }


def _drawback_count(effects: Sequence[object]) -> int | None:
    """How many effects are drawbacks, or ``None`` when one cannot be validated or classified."""
    total = 0
    for raw in effects:
        try:
            if is_drawback(_EFFECT_ADAPTER.validate_python(raw)):
                total += 1
        except (ValidationError, KeyError):
            return None
    return total


def balance_interpretation(effects: Sequence[Effect]) -> dict[str, int]:
    """How many effects the balance simulator reads, and how many it ignores, by reason.

    Interpreted is a ``SimpleEffect`` on a ``PLAYER_STATS`` key. A chain,
    convert, aura or shape effect is never read (counted). A simple effect on
    a stat the simulator lacks is neither.

    ``balance_effects_condition_ignored`` counts interpreted effects carrying
    a ``when``; it keeps its pre-A5 computation under its legacy name so a
    rate compares across the A5 boundary. ``balance_effects_condition_unmodeled``
    (D-NET in ARCHITECTURE.md) counts the
    interpreted effects whose ``when`` reads a field the sim does not model:
    static and tier-free, so a modeled condition no bot ever holds is not in
    it. That dynamic class shows in ``balance_unmodeled`` and in each
    ``balance_tiers`` row's ``unmodeled_fields``, which can also carry the
    sentinel ``"shape"`` for a skill with a shape effect (RFC 0012 A7) and
    ``"rider"`` for a skill with an effect that carries a rider (RFC 0014 A1)
    beside the ``when`` field names, so a typed skill now counts in
    ``balance_unmodeled``. ``balance_effects_condition_unmodeled`` reads only
    the ``when`` of simple effects (``modeled.unmodeled_when_fields``), so
    neither a shape nor a rider moves it.
    """
    interpreted = [effect for effect in effects if isinstance(effect, SimpleEffect) and effect.target in PLAYER_STATS]
    return {
        "balance_effects_interpreted": len(interpreted),
        "balance_effects_condition_ignored": sum(1 for effect in interpreted if effect.when is not None),
        "balance_effects_condition_unmodeled": sum(
            1 for effect in interpreted if modeled.unmodeled_when_fields([effect])
        ),
        "balance_effects_form_ignored": sum(1 for effect in effects if not isinstance(effect, SimpleEffect)),
    }


@dataclasses.dataclass(frozen=True)
class JudgeContext:
    """The facts a verdict needs beside the reply. ``prompt_hash`` has no default: provenance requires one."""

    motif_id: str
    prompt_hash: str
    name: str
    lineage: tuple[str, ...] = ()
    difficulty_tier: int = DIFFICULTY_TIER
    budget_depth: int | None = None
    """The depth the budget is computed at when it is not ``len(lineage)``: a fusion's (``budget.fusion_basis``)."""


@dataclasses.dataclass(frozen=True)
class CaseSpec:
    """One call: what is asked, of which motif, and the request facts recorded on its row.

    ``options``, ``model``, ``timeout_s`` and ``temperature`` are what the
    request was configured with; ``temperature`` stays ``None`` for a client
    that has none. ``meta`` is extra row keys a driver wants carried.
    """

    name: str
    motif_id: str
    prompt: str
    lineage: tuple[str, ...] = ()
    difficulty_tier: int = DIFFICULTY_TIER
    budget_depth: int | None = None
    options: Mapping[str, object] = dataclasses.field(default_factory=dict)
    model: str = ""
    timeout_s: float = 0.0
    temperature: float | None = None
    meta: Mapping[str, object] = dataclasses.field(default_factory=dict)

    def judge_context(self) -> JudgeContext:
        return JudgeContext(
            motif_id=self.motif_id,
            prompt_hash=prompt_key(self.prompt),
            name=self.name,
            lineage=self.lineage,
            difficulty_tier=self.difficulty_tier,
            budget_depth=self.budget_depth,
        )


def judge_reply(raw: str, context: JudgeContext) -> dict[str, object]:
    """Each rubric layer separately; a lower layer's pass is never promoted.

    The generation layer judges the reply exactly as sent against today's
    ``skill_output_schema()`` -- the schema ``build_prompt`` embeds, for a live
    row and a re-judged one alike (R29). A reply wrapped in prose or a code
    fence is not generation-schema-valid (``LiveModelClient`` would have
    refused it), but the parse layer reads it the way production does,
    through ``parse_skill_document``, which strips the wrapper; an unreadable
    reply gets ``parse_ok=False`` and a ``parse_error`` and stops there.

    ``engine_accepted`` is the validator's verdict, composed from the public
    functions rather than through ``service._judge``, which drops per-tier
    verdicts and error codes and depends on ``settings.balance_gate``.
    """
    provenance = Provenance(
        motif_id=context.motif_id, event_ids=[f"eval:{context.name}"], prompt_hash=context.prompt_hash
    )
    record: dict[str, object] = {"generation_schema_valid": _generation_schema_valid(raw)}
    try:
        document = parse_skill_document(raw, provenance=provenance, lineage=context.lineage)
    except ValueError as exc:
        record["parse_ok"] = False
        record["parse_error"] = str(exc)
        return record
    record["parse_ok"] = True
    record.update(shape_counts(json.loads(strip_wrapper(raw))))
    flavor = document.get("flavor")
    if isinstance(flavor, str):
        record["flavor_at_cap"] = len(flavor) >= SKILL_FLAVOR_MAX_LEN
    validation = validate(document, difficulty_tier=context.difficulty_tier, lineage_depth=_budget_depth(context))
    record.update(_engine_layer(validation, context))
    if validation.accepted is None:
        record["balance_tiers"] = None
        record["balance_accepted"] = None
        return record
    record.update(_balance_layer(validation.accepted, context))
    return record


def _budget_depth(context: JudgeContext) -> int:
    """The depth the validator and the reported budget share: the override, else the lineage's length."""
    return len(context.lineage) if context.budget_depth is None else context.budget_depth


def _generation_schema_valid(raw: str) -> bool:
    try:
        draft = json.loads(raw)
    except json.JSONDecodeError:
        return False
    return bool(jsonschema.Draft202012Validator(skill_output_schema()).is_valid(draft))


def _engine_layer(validation: ValidationResult, context: JudgeContext) -> dict[str, object]:
    """The validator's verdict, with the post-scaling budget the power total is bounded by (R27)."""
    grouped: dict[str, list[str]] = {}
    for error in validation.errors:
        grouped.setdefault(error.code, []).append(f"{error.path}: {error.message}")
    return {
        "engine_accepted": validation.accepted is not None,
        "engine_scaled_by": validation.scaled_by,
        "engine_power_total": validation.power_total,
        "engine_budget": compute_budget(context.difficulty_tier, _budget_depth(context)),
        "engine_errors": grouped,
        "balance_sees_compositional_and_when": BALANCE_INTERPRETS_COMPOSITIONAL_AND_WHEN,
    }


def _balance_layer(skill: Skill, context: JudgeContext) -> dict[str, object]:
    """Balance at every tier ``balance_tiers`` names, plus the verdict production keeps.

    ``balance_accepted`` is ``all(verdict.accepted)``: exactly the set the
    ``enforce`` gate refuses on (``service._judge``'s ``refused``).
    ``balance_code``/``balance_delta`` are ``service.harsher_verdict``'s, the
    one verdict production persists on the job row, whose docstring reads:

        Record-keeping only: under ``enforce`` a grant already requires both
        verdicts to be accepted, so this never decides an outcome; ``record``
        persists this verdict and grants anyway. A refusal outranks an
        acceptance; between two acceptances the thinner margin to a band edge
        wins, and an exact tie goes to the second (deeper-tier) verdict.

    So ``balance_dominant``/``balance_harmful`` are true only for that
    verdict's code (R31), and ``balance_tier_codes`` keeps both tiers' codes,
    earned tier first, so a refusal the harsher verdict hides stays visible.
    """
    crossing = MotifCrossing(
        actor=f"eval:{context.name}",
        motif_id=context.motif_id,
        score=12.5,
        difficulty_tier=context.difficulty_tier,
        event_ids=(f"eval:{context.name}",),
    )
    verdicts = [
        check.check_balance(skill, dataclasses.replace(crossing, difficulty_tier=tier))
        for tier in balance_tiers(crossing)
    ]
    harsher = harsher_verdict(verdicts[0], verdicts[1])
    accepted = all(verdict.accepted for verdict in verdicts)
    return {
        "balance_tiers": [dataclasses.asdict(verdict) for verdict in verdicts],
        "balance_tier_codes": [verdict.code for verdict in verdicts],
        "balance_accepted": accepted,
        "balance_code": harsher.code,
        "balance_delta": harsher.delta,
        "balance_dominant": harsher.code == check.DOMINANT,
        "balance_harmful": harsher.code == check.HARMFUL,
        "balance_inert_pass": accepted and all(verdict.delta == 0.0 for verdict in verdicts),
        # The same derivation ``service._judge`` gives the gate event: the union over both tiers.
        BALANCE_UNMODELED_KEY: check.merge_unmodeled(verdicts)[0],
        **balance_interpretation(skill.effects),
    }


def is_truncated(row: Mapping[str, Any]) -> bool:
    """``finish_reason == length``, or the reply reached the request's cap (pre-registered in #495)."""
    completion = row.get("completion_tokens")
    cap = row.get("max_tokens")
    at_cap = isinstance(completion, int) and isinstance(cap, int) and completion >= cap
    return row.get("finish_reason") == "length" or at_cap


async def run_case(client: ModelClient, case: CaseSpec, *, usage: Usage, scrub: Scrubber) -> dict[str, Any]:
    """One call through ``client`` and every verdict on what came back.

    ``transport_completed`` is true only when a ``model_completion_usage``
    record was observed in this call's scope, which only ``LiveModelClient``
    emits: the live endpoint completed and reported a finish reason and usage.
    ``reply_received`` is true when ``client.complete`` returned a string, for
    any client kind, so a stub or recorded reply is received with no transport
    observed. A finish reason or usage that was not observed is ``None`` and
    named in ``unrecorded``, never ``{}`` or 0. ``usage`` must be attached to
    the client logger for a live record to be seen.
    """
    response_format = prompt_response_format(case.prompt)
    if response_format is None:
        msg = f"{case.name}: a skill prompt carries its response schema"
        raise ValueError(msg)
    kind = classify_client_kind(client)
    row = _case_row(case, schema_name=str(response_format["json_schema"]["name"]), kind=kind)
    start = time.monotonic()
    with usage.collect() as observed:
        raw, failure = await _complete(client, case.prompt, scrub)
    seconds = time.monotonic() - start
    row.update(failure)
    row.update(_transport_fields(observed, seconds))
    row["reply_received"] = raw is not None
    if raw is not None:
        row["response"] = raw
        row["response_hash"] = hashlib.sha256(raw.encode()).hexdigest()[:16]
        row.update(judge_reply(raw, case.judge_context()))
    row["truncated"] = is_truncated(row)
    return row


def _case_row(case: CaseSpec, *, schema_name: str, kind: ModelCallClientKind) -> dict[str, Any]:
    return {
        "case": case.name,
        **case.meta,
        "motif_id": case.motif_id,
        "lineage": list(case.lineage),
        "difficulty_tier": case.difficulty_tier,
        "prompt_hash": prompt_key(case.prompt),
        "prompt_chars": len(case.prompt),
        "model": case.model,
        "base_url": HOST_PLACEHOLDER if kind is ModelCallClientKind.LIVE else None,
        "client_kind": kind.value,
        "request_options": dict(case.options),
        "timeout_s": case.timeout_s,
        "temperature": case.temperature,
        "schema_name": schema_name,
        "recorded_at": datetime.now(UTC).isoformat(),
    }


async def _complete(client: ModelClient, prompt: str, scrub: Scrubber) -> tuple[str | None, dict[str, Any]]:
    """The reply, or ``None`` and what went wrong, its message scrubbed now rather than at write time."""
    try:
        return await client.complete(prompt), {}
    except ModelOutputError as exc:
        failure: dict[str, Any] = {
            "error_type": type(exc).__name__,
            "error": scrub.text(str(exc)),
            "partial_response": exc.response,
            "generation_schema_valid": False,
        }
        if isinstance(exc.response, str):
            failure["response_hash"] = hashlib.sha256(exc.response.encode()).hexdigest()[:16]
        return None, failure
    except (httpx.HTTPError, OSError, FixtureMissingError) as exc:
        # A FixtureMissingError means the recorded directory has no capture for this hash.
        return None, {
            "error_type": type(exc).__name__,
            "error": scrub.text(str(exc) or repr(exc)),
            "timed_out": isinstance(exc, httpx.TimeoutException),
        }


def _transport_fields(observed: Mapping[str, Any], seconds: float) -> dict[str, Any]:
    usage = observed.get("usage")
    recorded_usage: dict[str, Any] | None = dict(usage) if isinstance(usage, Mapping) and usage else None
    finish_reason = observed.get("finish_reason")
    completion = None if recorded_usage is None else recorded_usage.get("completion_tokens")
    return {
        "seconds": round(seconds, 3),
        "finish_reason": finish_reason,
        "usage": recorded_usage,
        "prompt_tokens": None if recorded_usage is None else recorded_usage.get("prompt_tokens"),
        "completion_tokens": completion,
        "tokens_per_second": round(completion / seconds, 3) if isinstance(completion, int) and seconds > 0 else None,
        "transport_completed": bool(observed),
        "unrecorded": [
            name for name, value in (("finish_reason", finish_reason), ("usage", recorded_usage)) if value is None
        ],
    }


def read_rows(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _dump(row: Mapping[str, Any], scrub: Scrubber) -> str:
    return json.dumps(scrub.row(row), ensure_ascii=False, default=str)


def append_row(path: Path, row: Mapping[str, Any], scrub: Scrubber, *, progress_path: Path | None = None) -> None:
    """Append one scrubbed row and flush, so a killed run keeps every row it finished."""
    with path.open("a", encoding="utf-8") as handle:
        handle.write(_dump(row, scrub) + "\n")
        handle.flush()
    if progress_path is not None:
        progress(progress_path, progress_summary(row), scrub)


def write_rows(path: Path, rows: Sequence[Mapping[str, Any]], scrub: Scrubber) -> None:
    """Replace ``path`` with ``rows``, each scrubbed."""
    path.write_text("".join(_dump(row, scrub) + "\n" for row in rows), encoding="utf-8")


def progress(path: Path, line: str, scrub: Scrubber) -> None:
    clean = scrub.text(line)
    with path.open("a", encoding="utf-8") as handle:
        handle.write(clean + "\n")
        handle.flush()
    print(clean, flush=True)


def progress_summary(row: Mapping[str, Any]) -> str:
    """The progress line ``capture.py``'s ``append()`` has always written for one row."""
    return (
        f"{datetime.now(UTC).isoformat()} {row['phase']} {row['case']} finish={row.get('finish_reason')} "
        f"prompt={row.get('prompt_tokens')} completion={row.get('completion_tokens')} "
        f"cap={row.get('max_tokens')} seconds={row.get('seconds')} effects={row.get('effect_count')} "
        f"truncated={row.get('truncated')} error={row.get('error_type')}"
    )


def trailing_timeouts(rows: Sequence[Mapping[str, Any]]) -> int:
    count = 0
    for row in reversed(rows):
        if not row.get("timed_out"):
            break
        count += 1
    return count


def rejudge_rows(rows: Sequence[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Each stored reply judged again under the current code; never raises.

    The schema is today's ``skill_output_schema()`` (R29): a stored prompt is
    never parsed for one, and contributes only ``prompt_chars``. The tier
    defaults to 1 and the lineage is the row's own (or, for an exported row,
    its ``lineage_depth``). A row with no prompt hash, no motif or no reply
    text is passed through with ``rejudge_skipped`` naming why.
    """
    return [_rejudge(row) for row in rows]


def _rejudge(row: Mapping[str, Any]) -> dict[str, Any]:
    rejudged = dict(row)
    prompt_hash, motif_id, reply = row.get("prompt_hash"), row.get("motif_id"), row.get("response")
    if not isinstance(prompt_hash, str) or not prompt_hash:
        rejudged["rejudge_skipped"] = "no prompt hash"
        return rejudged
    if not isinstance(reply, str):
        rejudged["rejudge_skipped"] = "no reply text"
        return rejudged
    if not isinstance(motif_id, str) or not motif_id:
        rejudged["rejudge_skipped"] = "no motif id"
        return rejudged
    tier = row.get("difficulty_tier")
    context = JudgeContext(
        motif_id=motif_id,
        prompt_hash=prompt_hash,
        name=str(row.get("case") or prompt_hash),
        lineage=_stored_lineage(row),
        difficulty_tier=tier if isinstance(tier, int) else DIFFICULTY_TIER,
    )
    for key in JUDGE_KEYS:
        rejudged.pop(key, None)
    rejudged.update(judge_reply(reply, context))
    rejudged["balance_source"] = SIMULATED_NOW
    return rejudged


def _stored_lineage(row: Mapping[str, Any]) -> tuple[str, ...]:
    """The row's lineage, or placeholders of its ``lineage_depth``: only the depth reaches the budget."""
    lineage = row.get("lineage")
    if isinstance(lineage, list):
        return tuple(str(ancestor) for ancestor in lineage)
    depth = row.get("lineage_depth")
    return tuple(f"lineage:{index}" for index in range(depth)) if isinstance(depth, int) else ()
