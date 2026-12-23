"""The model-owned portion of Skill, derived from the engine's contract.

Generation excludes pipeline-owned facts and operations the validator forbids.
The ordinary validator still checks cross-field clamps and the power budget;
constrained decoding is not a substitute for those checks (D-GEN, D-BUDGET).
The rotation grammar's reply (RFC 0010 A5) is derived the same way, and its
validator is just as authoritative.
"""

from __future__ import annotations

import copy
import json
from typing import Any, cast

from isekai_oracle.contract import common
from isekai_oracle.contract.common import (
    HP_PCT_MODEL_DESCRIPTION,
    PERCENT_THRESHOLD_FIELDS,
    PERCENT_THRESHOLD_MIN,
    TARGET_PATHS,
    WHEN_CONDITION_FIELDS,
    WORLD_CONDITION_FIELDS,
    DamageType,
    EffectOp,
)
from isekai_oracle.contract.event import EVENT_DAMAGE_TYPE_FIELD, EventCtx
from isekai_oracle.contract.rotation import Rotation
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.skills import clamps

MODEL_OWNED_FIELDS = ("name", "flavor", "effects", "costs", "decay_class")
UNEXPOSED_CONDITION_FIELDS = WORLD_CONDITION_FIELDS
"""Contract ``when`` fields the model is not shown yet (D-SCHEMA, RFC 0012 S3).

The contract's ``when`` admits the three world fields, and they are held back
here so the derived schema and every recorded prompt hash stay byte-identical.
D-NET (ARCHITECTURE.md): A5 (#694) prices a world
field at full (the balance sim models none) and flags the verdict
``unmodeled``, so #725 may now expose them; it deletes this constant. ``_condition_schema`` reads
``context["properties"][field]`` from ``EventCtx``, so exposing a world field
needs a type source the model schema does not have today.
"""
CONDITION_FIELDS = tuple(sorted(f for f in WHEN_CONDITION_FIELDS if f not in UNEXPOSED_CONDITION_FIELDS))
"""The ``when`` fields the model is shown: the contract's event fields, known before a verb resolves.

``red`` and ``social_break`` arrive afterward and are never legal under a
``when``; the world fields are held back by ``UNEXPOSED_CONDITION_FIELDS``.
"""
UNEXPOSED_WHERE_FIELDS: frozenset[str] = frozenset({"infused_type", "streak", "met_by", "pressure", "opening"})
"""Contract ``where`` fields the mining model is not shown yet (D-SCHEMA, RFC 0015 S3, R7; RFC 0020 S2).

S3 makes ``infused_type`` and ``streak`` legal in a motif ``where``, so a
mined motif reading them compiles. They are held back from the mining
excerpt so its prompt hash stays byte-identical, and because a mined motif
reading them could be granted to a game that predates S3, whose validator
refuses the unknown field: the ``mined_motif`` capability gates a grant's
document, not its field vocabulary. RFC 0020 S2's ``met_by``, ``pressure`` and
``opening`` (proposal D-CLASHFIELDS) are held back for the same two reasons.
Exposing any of them is a later ticket.
"""
UNEXPOSED_SIMPLE_EFFECT_FIELDS = (EVENT_DAMAGE_TYPE_FIELD,)
"""Contract fields of a simple effect the model is not shown while nothing is offered (D-SCHEMA).

RFC 0012 S1 adds ``damage_type`` to the contract. A3 (#693) gates its exposure
rather than deleting this hold-back: while ``offered_damage_types()`` is empty
(``ISEKAI_TYPED_EFFECTS`` off, or every type disabled) the field and its
``DamageType`` definition are popped, so the derived schema and every recorded
prompt hash stay byte-identical.
"""
UNEXPOSED_EFFECT_FORMS = ("ShapeEffect",)
"""Contract effect forms the model is not shown while ``shape_offered()`` is False (D-SCHEMA, RFC 0012 A7).

S4 added the ``shape`` form to the contract; A7 priced and clamped it and
offers it only behind ``ISEKAI_SHAPE_EFFECTS``. With the setting off (or every
damage type disabled) this is the hold-back: the form's definition and its
``effects`` branch are popped, so the derived schema and every recorded prompt
hash stay byte-identical. Offered, the shape keeps ``DamageType`` alive even
while ``offered_damage_types()`` is empty, so its ``$ref`` never dangles.
"""


def enabled_damage_types() -> tuple[DamageType, ...]:
    """The contract's types not in ``common.DISABLED_DAMAGE_TYPES``, in declaration order, read at call time.

    Independent of every setting: what a shape may carry once offered, and
    what ``offered_damage_types()`` offers once typed effects are on.
    """
    return tuple(member for member in DamageType if member not in common.DISABLED_DAMAGE_TYPES)


def offered_damage_types() -> tuple[DamageType, ...]:
    """Types the model is shown on a simple effect (RFC 0012 A3), read at call time.

    Empty while ``ISEKAI_TYPED_EFFECTS`` is off; otherwise ``enabled_damage_types()``.
    Empty means the held-back shape: an empty enum would be unsatisfiable.
    """
    if not settings.typed_effects:
        return ()
    return enabled_damage_types()


def shape_offered() -> bool:
    """True when the model is shown the shape form (RFC 0012 A7), read at call time.

    ``ISEKAI_SHAPE_EFFECTS`` on and some type enabled: a shape's ``damage_type``
    is required, so with every type disabled its enum would be unsatisfiable
    and the form is held back instead.
    """
    return settings.shape_effects and bool(enabled_damage_types())


def skill_output_schema() -> dict[str, Any]:
    """Return a fresh schema; callers cannot mutate later requests' constraints."""
    offered = offered_damage_types()
    shape = shape_offered()
    schema = Skill.model_json_schema(by_alias=True)
    schema["properties"] = {key: schema["properties"][key] for key in MODEL_OWNED_FIELDS}
    schema["required"] = list(MODEL_OWNED_FIELDS)
    definitions = schema["$defs"]
    definitions.pop("Provenance")
    # One ``DamageType`` serves both the simple variants' and the shape's ``$ref``.
    shown_types = offered or (enabled_damage_types() if shape else ())
    if shown_types:
        definitions["DamageType"]["enum"] = [member.value for member in shown_types]
    else:
        definitions.pop("DamageType")
    effect_branches = schema["properties"]["effects"]["items"]["anyOf"]
    if shape:
        _shape_ranges(definitions["ShapeEffect"])
    else:
        for form in UNEXPOSED_EFFECT_FORMS:
            definitions.pop(form)
            effect_branches.remove({"$ref": f"#/$defs/{form}"})
    definitions["SimpleEffect"] = _simple_effect_schema(definitions["SimpleEffect"], offered)
    definitions["EffectOp"]["enum"] = [EffectOp.ADD.value, EffectOp.MUL.value]
    context = EventCtx.model_json_schema()
    # ``EventCtx.infused_type`` (RFC 0015 S3) puts the full five-value
    # ``DamageType`` in the context's defs. Merging it would overwrite the
    # narrowed enum above, or re-add the one popped while nothing is offered,
    # and move every prompt hash (R6). No ``when`` field the model is shown
    # references it, so it is left out of the merge. ``MetBy`` (RFC 0020 S2)
    # is left out for the same reason: it would add a definition nothing
    # references.
    definitions.update(
        {name: value for name, value in context["$defs"].items() if name not in {"DamageType", "MetBy"}}
    )
    definitions["LeafCondition"] = _condition_schema(context)
    definitions["Costs"]["properties"]["mana"] = {"type": "number", "minimum": 0}
    _range(definitions["ChainEffect"]["properties"]["window_turns"], clamps.CHAIN_WINDOW_TURNS_CLAMP)
    _range(definitions["DurationTurns"]["properties"]["turns"], clamps.DURATION_TURNS_CLAMP)
    _range(definitions["ConvertEffect"]["properties"]["ratio"], clamps.CONVERT_RATIO_CLAMP)
    _range(definitions["AuraEffect"]["properties"]["radius"], clamps.AURA_RADIUS_CLAMP)
    _range(definitions["AuraEffect"]["properties"]["disposition_delta"], clamps.AURA_DISPOSITION_DELTA_CLAMP)
    stripped = cast("dict[str, Any]", _without_annotations(schema))
    _describe_percent_thresholds(stripped["$defs"]["LeafCondition"])
    return stripped


def rotation_output_schema(max_moves: int) -> dict[str, Any]:
    """The request-side schema for the rotation grammar's reply (RFC 0010 A5), fresh on every call.

    Derived from the contract's ``Rotation`` (D-SCHEMA): the discriminated
    ``oneOf`` becomes a plain ``anyOf`` (each op is a ``const``, so exactly
    one branch can match) and ``maxItems`` carries the budget, which the
    contract leaves out. It narrows what a model may return and replaces no
    check: ``floors.rotation_moves.validate_reply`` stays authoritative.

    The lean (D-LEAN in ARCHITECTURE.md) is always
    listed, shaped run or not: "no shaping, no lean" is the validator's. Its
    types are narrowed to ``enabled_damage_types()`` (independent of
    ``ISEKAI_TYPED_EFFECTS``, so never an empty enum), and "at least one of
    ``ambient`` and ``resilience``" is left to the validator too.
    """
    schema = cast("dict[str, Any]", _without_annotations(Rotation.model_json_schema()))
    moves = schema["properties"]["moves"]
    schema["properties"]["moves"] = {
        "type": moves["type"],
        "items": {"anyOf": moves["items"]["oneOf"]},
        "maxItems": max_moves,
    }
    definitions = schema["$defs"]
    definitions["DamageType"]["enum"] = [member.value for member in enabled_damage_types()]
    _lean_halves_never_null(definitions["Lean"]["properties"])
    return schema


def _lean_halves_never_null(properties: dict[str, Any]) -> None:
    """Pydantic emits a ``{"type": "null"}`` branch for ``X | None = None``; the contract refuses null.

    Each optional half keeps only its non-null branch: ``ambient`` a bare
    ``$ref``, ``resilience`` the clamped integer. Both stay out of ``required``.
    """
    for half in ("ambient", "resilience"):
        [branch] = [option for option in properties[half]["anyOf"] if option != {"type": "null"}]
        properties[half] = branch


def _simple_effect_schema(base: dict[str, Any], offered: tuple[DamageType, ...]) -> dict[str, Any]:
    """One variant per clamp group and op; ``offered`` is the caller's ``offered_damage_types()``.

    Offered, ``damage_type`` is a bare ``$ref`` with no null branch (the
    contract refuses null: omitted is the only untyped form) and stays out of
    ``required``. Nothing offered, the field is popped (``UNEXPOSED_SIMPLE_EFFECT_FIELDS``).
    """
    groups: dict[clamps.Clamp, list[str]] = {}
    for target in sorted(TARGET_PATHS):
        groups.setdefault(clamps.CLAMPS[target], []).append(target)
    variants = []
    for bounds, targets in groups.items():
        for op, limits in (("add", bounds.add), ("mul", bounds.mul)):
            if limits is None:
                continue
            variant = copy.deepcopy(base)
            if offered:
                variant["properties"][EVENT_DAMAGE_TYPE_FIELD] = {"$ref": "#/$defs/DamageType"}
            else:
                for field in UNEXPOSED_SIMPLE_EFFECT_FIELDS:
                    variant["properties"].pop(field)
            variant["properties"].update(
                target={"type": "string", "enum": targets},
                op={"type": "string", "const": op},
                value={"type": "number", "minimum": limits[0], "maximum": limits[1]},
            )
            variants.append(variant)
    return {"anyOf": variants}


def _condition_schema(context: dict[str, Any]) -> dict[str, Any]:
    """Bind each field to its value type and the operations the matcher supports.

    In particular, `in` asks whether the *whole* actual value is in a list;
    it does not search inside last_verbs. Preserve full-list equality and
    membership rather than making up a history lookup the game cannot execute.
    """
    groups: dict[str, list[str]] = {}
    for field in CONDITION_FIELDS:
        value = dict(context["properties"][field])
        if value.get("type") in {"number", "integer"}:
            value = {"type": "number"}
        if field in PERCENT_THRESHOLD_FIELDS:
            # D-PCT narrowed for the model (D-SCHEMA): 1..100, so the field forms a group of its own.
            value = {"type": "number"}
            _range(value, (PERCENT_THRESHOLD_MIN, common.PCT_MAX))
        value = cast("dict[str, Any]", _without_annotations(value))
        groups.setdefault(json.dumps(value, sort_keys=True), []).append(field)
    variants = []
    for encoded, fields in groups.items():
        value = json.loads(encoded)
        numeric = value.get("type") == "number"
        operators = ["eq", "ne", "lt", "le", "gt", "ge"] if numeric else ["eq", "ne"]
        comparisons = [(operators, value), (["in"], {"type": "array", "items": value})]
        if any(branch.get("type") == "number" for branch in value.get("anyOf", [])):
            comparisons.append((["lt", "le", "gt", "ge"], {"type": "number"}))
        for ops, operand in comparisons:
            variants.append(
                {
                    "type": "object",
                    "properties": {
                        "field": {"type": "string", "enum": fields},
                        "op": {"type": "string", "enum": ops},
                        "value": operand,
                    },
                    "required": ["field", "op", "value"],
                    "additionalProperties": False,
                }
            )
    return {"anyOf": variants}


def _describe_percent_thresholds(leaf_schema: dict[str, Any]) -> None:
    """Re-add the one description the model sees on each ``hp_pct`` value, after the annotations are stripped.

    D-PCT (RFC 0013 S3): the model wrote ``hp_pct ge 0.5`` as if the field were
    a fraction. ``_without_annotations`` drops every ``description``, so this
    runs on the stripped schema; it touches only the branches whose field enum
    is a percent-threshold field (the ``in`` branch carries it on the array).
    """
    for branch in leaf_schema["anyOf"]:
        properties = branch["properties"]
        if set(properties["field"]["enum"]) <= PERCENT_THRESHOLD_FIELDS:
            properties["value"]["description"] = HP_PCT_MODEL_DESCRIPTION


def _shape_ranges(definition: dict[str, Any]) -> None:
    """The shape's three A7 clamps on its definition, as integer ``minimum``/``maximum`` (RFC 0012 A7)."""
    properties = definition["properties"]
    _range(properties["radius"], clamps.SHAPE_RADIUS_CLAMP)
    _range(properties["intensity"], clamps.SHAPE_INTENSITY_CLAMP)
    _range(properties["duration_ticks"], clamps.SHAPE_DURATION_TICKS_CLAMP)


def _range(schema: dict[str, Any], bounds: tuple[float, float]) -> None:
    schema.pop("exclusiveMinimum", None)
    schema.update(minimum=bounds[0], maximum=bounds[1])


def _without_annotations(value: object) -> object:
    if isinstance(value, dict):
        return {
            key: _without_annotations(item)
            for key, item in value.items()
            if key not in {"title", "description", "default"}
        }
    if isinstance(value, list):
        return [_without_annotations(item) for item in value]
    return value
