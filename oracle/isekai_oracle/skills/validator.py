"""Judge one generated skill: schema, forbidden ops, power budget, clamps (D-BUDGET, D-GEN).

``difficulty_tier`` comes from the ``MotifCrossing`` that fired the skill and
``lineage_depth`` from the skill's own lineage, so both are the caller's to
supply -- neither is a property of the motif document itself.
"""

from __future__ import annotations

import logging
import math
from collections.abc import Mapping, Sequence
from dataclasses import asdict, dataclass
from typing import Any

import pydantic
from pydantic import JsonValue
from pydantic_core import ErrorDetails

from isekai_oracle.contract import common
from isekai_oracle.contract.common import CONDITION_ERROR_TYPES, EffectOp
from isekai_oracle.contract.effect import SHAPE_ERROR_TYPES, Effect, ShapeEffect, SimpleEffect
from isekai_oracle.contract.event import EVENT_DAMAGE_TYPE_FIELD
from isekai_oracle.contract.skill import SKILL_FLAVOR_MAX_LEN, SKILL_NAME_MAX_LEN, Skill
from isekai_oracle.skills import budget, clamps

LOGGER = logging.getLogger(__name__)

_PROSE_LIMITS = (("name", SKILL_NAME_MAX_LEN), ("flavor", SKILL_FLAVOR_MAX_LEN))

DAMAGE_TYPE_OUTSIDE_ENUM = "damage_type_outside_enum"
"""A simple effect's ``damage_type`` is not one of the closed five (RFC 0012 S1, D-TYPE).

Only a simple effect earns it: a chain, convert or aura document carrying the
key draws the same pydantic ``enum`` error on the union's simple member, and
keeps the generic ``schema`` code. Unreachable from a live reply: the derived
schema refuses a value outside the offered types first, and offers none while
``ISEKAI_TYPED_EFFECTS`` is off (RFC 0012 A3).
"""
DAMAGE_TYPE_DISABLED = "damage_type_disabled"
"""A simple effect or a shape carries a contract type in ``common.DISABLED_DAMAGE_TYPES`` (RFC 0012 A3, A7).

Contract-valid, never offered to the model, and refused here while it stays
disabled. Independent of ``ISEKAI_TYPED_EFFECTS`` and ``ISEKAI_SHAPE_EFFECTS``
(Q-A): heat, chill and shock are accepted and dark and light refused whichever
way either setting is. The message names a simple effect's target, or a
shape's verb (``shape on <verb>``), never model-authored text.
"""

_UNION_MEMBER_SEGMENTS = frozenset(
    {
        "SimpleEffect",
        "ChainEffect",
        "ConvertEffect",
        "AuraEffect",
        "ShapeEffect",
        "AllCondition",
        "AnyCondition",
        "NotCondition",
        "LeafCondition",
    }
)
"""The ``loc`` segments pydantic adds for a member of the effect and condition unions."""
_CODED_ERROR_TYPES = CONDITION_ERROR_TYPES | SHAPE_ERROR_TYPES
"""The pydantic error types reported under their own code rather than ``schema``.

A typed condition's (RFC 0012 S3) and a shape's bounds (RFC 0012 proposal, S4).
A floor's ``ambient_intensity_outside_scale`` and ``resilience_outside_scale``
are not here: a Skill cannot carry a floor.
"""
_VALIDATOR_SEGMENT_PREFIX = "function-after["
"""The ``loc`` segment a ``model_validator(mode="after")`` error carries (``LeafCondition``'s)."""


@dataclass(frozen=True)
class ValidationError:
    """One refusal, addressed to the field that caused it."""

    code: str
    path: str
    message: str


@dataclass(frozen=True)
class _AcceptedValidationResult:
    """A granted skill with a finite power total."""

    accepted: Skill
    scaled_by: float
    errors: list[ValidationError]
    power_total: float


@dataclass(frozen=True)
class _RejectedValidationResult:
    """A refused skill with a finite power total for the public result API."""

    accepted: None
    scaled_by: float
    errors: list[ValidationError]
    # A non-finite rejected total is represented as zero so it cannot reach an
    # evaluation record as Infinity while every result keeps the same type.
    power_total: float


ValidationResult = _AcceptedValidationResult | _RejectedValidationResult
"""The verdict: the granted skill, or why it was refused."""


def validate(skill_doc: Mapping[str, JsonValue], *, difficulty_tier: int, lineage_depth: int) -> ValidationResult:
    document = _truncate_prose(skill_doc)

    try:
        skill = Skill.model_validate(document)
    except pydantic.ValidationError as exc:
        errors = _coded_errors(exc.errors()) or [_schema_error(detail, document) for detail in exc.errors()]
        return _rejected(skill_doc, errors, scaled_by=1.0, power=0.0)

    refused = _pre_budget_errors(skill.effects)
    if refused:
        return _rejected(skill_doc, refused, scaled_by=1.0, power=0.0)

    raw_out_of_range = _clamp_errors(skill.effects)
    if raw_out_of_range:
        return _rejected(skill_doc, raw_out_of_range, scaled_by=1.0, power=0.0)

    allowance = budget.compute_budget(difficulty_tier, lineage_depth)
    resolution = budget.resolve_budget(skill.effects, allowance, tier=difficulty_tier)

    if resolution.unreachable:
        unreachable = ValidationError(
            code="budget_unreachable",
            path="effects",
            message=(f"even at neutral these effects spend {resolution.power_total:.3f} of a {allowance:.3f} budget"),
        )
        return _rejected(skill_doc, [unreachable], scaled_by=resolution.scaled_by, power=resolution.power_total)

    # Defensive: scaling toward neutral should never produce a clamp violation
    # once the raw submission is already clamp-clean, but this is the algorithm's
    # own belt-and-suspenders check, not a redundant one to remove.
    out_of_range = _clamp_errors(resolution.effects)
    if out_of_range:
        return _rejected(skill_doc, out_of_range, scaled_by=resolution.scaled_by, power=resolution.power_total)

    return _AcceptedValidationResult(
        accepted=skill.model_copy(update={"effects": resolution.effects}),
        scaled_by=resolution.scaled_by,
        errors=[],
        power_total=resolution.power_total,
    )


def _truncate_prose(skill_doc: Mapping[str, JsonValue]) -> dict[str, Any]:
    """Trim an overlong name or flavor before Pydantic sees it -- length is truncated, never refused.

    A value that reaches its limit is logged at INFO as ``skill_prose_at_cap`` (#767) and still
    accepted. A live reply arrives at exactly the limit, because the strict schema stops the string
    there, so the record marks a possible cut, not proof of one: an honest value of that length
    logs too.
    """
    document: dict[str, Any] = dict(skill_doc)
    for field, limit in _PROSE_LIMITS:
        value = document.get(field)
        if isinstance(value, str):
            if len(value) >= limit:
                LOGGER.info(
                    "skill_prose_at_cap",
                    extra={"field": field, "length": len(value), "limit": limit, "skill_id": skill_doc.get("id")},
                )
            document[field] = value[:limit]
    return document


def _coded_errors(details: Sequence[ErrorDetails]) -> list[ValidationError]:
    """A typed condition's and a shape's refusals alone, each once, coded by its own type.

    A condition's codes are RFC 0012 S3's; a shape's three bounds are the RFC
    0012 proposal's S4 (``SHAPE_ERROR_TYPES``). The effects union is plain, so
    one bad ``when`` is reported once per effect-form member that has a
    ``when`` (and the condition union once per tree node); dropping the member
    and validator segments from the path collapses those copies to one per
    (path, code). A shape's bound is raised only by the shape member, and only
    once ``form`` said shape, so it is reported once at ``effects.<i>.<key>``.
    Any coded error hides every other ``schema`` error on the same skill: the
    reply is refused and never retried either way (D-SCHEMA), and the survivors
    name the real cause. Empty when no coded error is present, so the generic
    mapping below, S1's relabel included, is unchanged.
    """
    seen: set[tuple[str, str]] = set()
    errors: list[ValidationError] = []
    for detail in details:
        if detail["type"] not in _CODED_ERROR_TYPES:
            continue
        key = (_normalised_path(detail["loc"]), detail["type"])
        if key in seen:
            continue
        seen.add(key)
        errors.append(ValidationError(code=detail["type"], path=key[0], message=detail["msg"]))
    return errors


def _normalised_path(loc: Sequence[int | str]) -> str:
    return ".".join(
        str(part)
        for part in loc
        if part not in _UNION_MEMBER_SEGMENTS and not str(part).startswith(_VALIDATOR_SEGMENT_PREFIX)
    )


def _schema_error(detail: ErrorDetails, document: Mapping[str, Any]) -> ValidationError:
    return ValidationError(
        code=DAMAGE_TYPE_OUTSIDE_ENUM if _is_simple_effect_type_outside_enum(detail, document) else "schema",
        path=".".join(str(part) for part in detail["loc"]),
        message=detail["msg"],
    )


def _is_simple_effect_type_outside_enum(detail: ErrorDetails, document: Mapping[str, Any]) -> bool:
    """An ``enum`` error on ``effects.<i>...damage_type`` whose effect has no ``form`` key, so is simple.

    The effects union is plain, so a chain, convert or aura document carrying
    ``damage_type`` also draws this error on the simple member; the ``form``
    key on the document itself is what tells the two apart. Every index and
    type is guarded, so a malformed ``effects`` answers False, never raises.
    """
    if detail["type"] != "enum":
        return False
    match detail["loc"]:
        case ("effects", int() as index, *_, "damage_type"):
            effects = document.get("effects")
            if isinstance(effects, list) and 0 <= index < len(effects):
                effect = effects[index]
                return isinstance(effect, Mapping) and "form" not in effect
    return False


def _forbidden_op_errors(effects: Sequence[Effect]) -> list[ValidationError]:
    return [
        ValidationError(
            code="forbidden_op",
            path=f"effects.{index}.op",
            message=f"op 'set' is not granted in v0 ({effect.target})",
        )
        for index, effect in enumerate(effects)
        if isinstance(effect, SimpleEffect) and effect.op is EffectOp.SET
    ]


def _pre_budget_errors(effects: Sequence[Effect]) -> list[ValidationError]:
    """A forbidden op first; only a skill with none is checked for a disabled type (RFC 0012 A3, A7)."""
    return _forbidden_op_errors(effects) or _disabled_type_errors(effects)


def _disabled_type_errors(effects: Sequence[Effect]) -> list[ValidationError]:
    return [
        ValidationError(
            code=DAMAGE_TYPE_DISABLED,
            path=f"effects.{index}.{EVENT_DAMAGE_TYPE_FIELD}",
            message=f"{EVENT_DAMAGE_TYPE_FIELD} {effect.damage_type.value!r} is not granted yet ({_carrier(effect)})",
        )
        for index, effect in enumerate(effects)
        if isinstance(effect, SimpleEffect | ShapeEffect)
        and effect.damage_type is not None
        and effect.damage_type in common.DISABLED_DAMAGE_TYPES
    ]


def _carrier(effect: SimpleEffect | ShapeEffect) -> str:
    """What a disabled-type message names: a simple effect's target, or the closed-enum verb a shape rides."""
    if isinstance(effect, SimpleEffect):
        return effect.target
    return f"shape on {effect.verb.value}"


def _clamp_errors(effects: Sequence[Effect]) -> list[ValidationError]:
    return [
        ValidationError(code="clamp", path=f"effects.{index}", message=message)
        for index, effect in enumerate(effects)
        if (message := clamps.violation(effect)) is not None
    ]


def _rejected(
    skill_doc: Mapping[str, JsonValue],
    errors: list[ValidationError],
    *,
    scaled_by: float,
    power: float,
) -> ValidationResult:
    """The single rejection log site, so one refused skill is one warning."""
    LOGGER.warning(
        "skill_rejected",
        extra={"errors": [asdict(error) for error in errors], "skill_doc": dict(skill_doc)},
    )
    return _RejectedValidationResult(
        accepted=None,
        scaled_by=scaled_by,
        errors=errors,
        power_total=power if math.isfinite(power) else 0.0,
    )
