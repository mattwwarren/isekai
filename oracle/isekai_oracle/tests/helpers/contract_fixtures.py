"""Golden contract fixtures, loaded by name the way the validators see them.

Lifted out of ``tests/unit/contract/test_link_message_calm.py``, which held the
only copy: a second contract suite wanting the same frame by name is what made
it shared rather than private. ``doc_fixture`` loads a fixture of any document
type -- the floor and rotation suites read theirs through it -- and
``link_message_fixture`` is the link-only spelling most suites already use.
Neither of the other fixture loaders in the tree belongs here --
``tests/unit/skills/test_validator.py`` resolves skill and effect documents by a
different signature, and ``test_fixtures.py``'s sweep already holds the path it
is iterating. ``payload_of`` narrows a loaded frame's payload for the same
suites, so none of them keeps a private copy. ``death_to_refresh_scenario``
loads one scenario of the death-to-refresh pair (#587), a flat directory beside
the document types that no matrix judges (``contract/README.md``).
``gap_curve_vectors`` loads the gap curve's golden vectors (RFC 0012 A1), the
same kind of flat directory, ``condition_vectors`` the shared Condition
tree's (RFC 0012 B7), and ``strike_typing_vectors`` the typed strike's (RFC
0012 B4), its effects built by ``make_simple`` and its arenas by
``stats.arena_for``. ``strike_opposition_vectors`` loads the strike opposition
multiplier's (RFC 0013 A2), its arenas built by ``opposed_arena``; a null
``target_con`` is an enemy with no attribute block, never a ``con`` of 0.
``clash_vectors`` loads the clash odds' and draw order's (RFC 0020 S2).

``refusal`` was lifted out of ``tests/unit/contract/test_floor_stat_block.py``
the same way, and generalised from its hard-coded ``Floor``: the shape-effect
and floor ambient suites (RFC 0012 proposal, S4) ask which pydantic error type
an invalid fixture draws, at which ``loc``, for a model of their own.
``condition_refusals`` keeps only the condition codes of ``refusal``'s list,
because a bad leaf under a ``Condition`` union also draws ``missing`` and
``extra_forbidden`` noise from the three branch models (#795).
``world_shaped_frame`` builds the ``world_shaped`` frame from its golden
fixture, so the unit suite and the link route are driven with the same frame
both validators judge; ``grant_report_frame`` does the same for the
``grant_report`` frame (#786). ``grant_motif_fixture`` loads the one frame of the flat
``grant_motif`` directory (#781), a grant whose ``motif.id`` differs from its
``skill.trigger``. ``skills_duplicate_id_fixture`` loads the one frame of the
flat ``skills_duplicate_id`` directory (#784), a refresh whose ``skills`` names
one id twice, and ``grant_retires_self_fixture`` the one frame of the flat
``grant_retires_self`` directory (RFC 0015 S4), a grant whose ``retires`` names
its own skill; the three loaders read through ``flat_frame_fixture``.
``link_message_def`` reads one ``$defs`` entry of the link schema by name.

The death payload and its field sets (``LEGACY_DEATH``, ``DEATH``,
``LEGACY_DEATH_FIELDS``, ``DEATH_REQUIRED_FIELDS``, ``DEATH_OPTIONAL_FIELDS``)
were lifted out of three death suites that each held a private copy, when RFC
0013 S1 (#793) added ``overkill``, ``verb`` and ``damage_type`` to the frame.

``is_stored_only`` classifies a rotation fixture by whether it carries an op
the stored grammar has and the offered one does not (``STORED_ONLY_OPS``, the
``answer`` of RFC 0013 S2, proposal D-ANSWER). Three suites split the rotation
fixtures by it -- the request schema's, the reply validator's and the answer's
own -- so it lives here rather than as a private copy in each.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

import pytest
from pydantic import BaseModel, JsonValue, ValidationError

from isekai_oracle.balance import stats
from isekai_oracle.contract import validate
from isekai_oracle.contract.common import CONDITION_ERROR_TYPES, DamageType
from isekai_oracle.contract.effect import SimpleEffect
from isekai_oracle.contract.link_death import BOUGHT_SLOT_FIELD, KEPT_SKILLS_FIELD
from isekai_oracle.tests.helpers.effects import make_simple, opposed_arena

LEGACY_DEATH_FIELDS = frozenset({"actor", "floor", "killer", "t_ms"})
"""The four keys a death from before RFC 0013 carries; the oracle model still accepts a death with only these."""
DEATH_REQUIRED_FIELDS = LEGACY_DEATH_FIELDS | {"overkill", "verb"}
"""What the schema requires on a death: the original four and RFC 0013 S1's overkill pair."""
DEATH_OPTIONAL_FIELDS = frozenset({KEPT_SKILLS_FIELD, BOUGHT_SLOT_FIELD, "epoch", "damage_type"})
"""The death keys neither the schema nor the model requires."""
LEGACY_DEATH: dict[str, JsonValue] = {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}
"""A death from before RFC 0013: the oracle's model still accepts it, the schema no longer does."""
DEATH: dict[str, JsonValue] = {**LEGACY_DEATH, "overkill": 1.0, "verb": "strike"}
"""``LEGACY_DEATH`` with the overkill pair, the smallest death both validators accept."""

DOWNED_FIXTURE = "23_downed.json"
PANEL_FIXTURE = "25_panel_struggle.json"
DEATH_FIXTURE = "30_death_after_downed.json"
WORLD_SHAPED_FIXTURE = "62_world_shaped.json"

DEATH_TO_REFRESH_DIR = validate.FIXTURE_DIR / "death_to_refresh"
DEATH_TO_REFRESH_SCENARIOS = ("01_buy_refused.json", "02_buy_accepted.json")
"""The pair by name, not by glob: a missing file is a ``FileNotFoundError``, never a shrunken run."""


def doc_fixture(doc_type: str, kind: str, name: str) -> dict[str, JsonValue]:
    """One golden fixture of ``doc_type``, annotations stripped the way ``check_fixture`` strips them.

    ``_reason`` is a fixture annotation, and ``ContractModel`` forbids extra
    keys, so every document is stripped before it reaches a model -- the same
    two lines ``test_fixtures.py`` runs.
    """
    path = next(p for p in validate.iter_fixtures(doc_type, kind) if p.name == name)
    document = validate.strip_underscore_keys(json.loads(path.read_text()))
    assert isinstance(document, dict)
    return document


STORED_ONLY_OPS = frozenset({"answer"})
"""Ops the stored grammar has and a model reply may not carry (RFC 0013 proposal D-ANSWER)."""


def is_stored_only(document: JsonValue) -> bool:
    """True when any move in ``document`` is a stored-only op; a non-object or a non-list ``moves`` is False."""
    moves = document.get("moves") if isinstance(document, dict) else None
    return isinstance(moves, list) and any(isinstance(m, dict) and m.get("op") in STORED_ONLY_OPS for m in moves)


def link_message_fixture(kind: str, name: str) -> dict[str, JsonValue]:
    """One golden ``link_message`` fixture; ``doc_fixture`` for the link."""
    return doc_fixture("link_message", kind, name)


def link_message_def(name: str) -> dict[str, JsonValue]:
    """One definition of ``link_message.json``'s ``$defs`` by name, the schema half of a frame's contract."""
    definition: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"][name]
    return definition


def payload_of(document: JsonValue) -> dict[str, JsonValue]:
    """The payload of one link frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def object_entries(document: JsonValue, key: str) -> list[dict[str, JsonValue]]:
    """The objects in ``document[key]``, a floor's spawns or personas, narrowed from ``JsonValue``."""
    assert isinstance(document, dict)
    entries = document[key]
    assert isinstance(entries, list)
    return [entry for entry in entries if isinstance(entry, dict)]


def refusal(model: type[BaseModel], doc_type: str, name: str) -> list[tuple[str, tuple[int | str, ...]]]:
    """Every pydantic error ``model`` raises on one whole invalid ``doc_type`` fixture, as ``(type, loc)``."""
    with pytest.raises(ValidationError) as caught:
        model.model_validate(doc_fixture(doc_type, "invalid", name))
    return [(error["type"], tuple(error["loc"])) for error in caught.value.errors()]


def condition_refusals(model: type[BaseModel], doc_type: str, name: str) -> list[tuple[str, tuple[int | str, ...]]]:
    """``refusal`` narrowed to the condition codes (``CONDITION_ERROR_TYPES``), the union noise dropped."""
    return [(kind, loc) for kind, loc in refusal(model, doc_type, name) if kind in CONDITION_ERROR_TYPES]


def world_shaped_frame(**payload: JsonValue) -> dict[str, JsonValue]:
    """The golden ``world_shaped`` frame with any payload key overridden; its own ``seq`` is kept.

    Overrides only: a key cannot be removed this way, so a case without
    ``epoch`` loads ``63_world_shaped_without_epoch.json`` instead of passing
    a null the contract refuses.
    """
    frame = link_message_fixture("valid", WORLD_SHAPED_FIXTURE)
    payload_of(frame).update(payload)
    return frame


GRANT_REPORT_FIXTURES: dict[str | None, str] = {
    None: "77_grant_report_applied.json",
    "frame_invalid": "78_grant_report_refused_frame_invalid.json",
    "motif_refused": "79_grant_report_refused_motif_refused.json",
    "apply_failed": "80_grant_report_refused_apply_failed.json",
}
"""The golden ``grant_report`` fixture per refusal ``reason``, ``None`` for applied (#786)."""


def grant_report_frame(
    seq: int, actor: str, skill_id: str, grant_seq: int, reason: str | None = None
) -> dict[str, JsonValue]:
    """A ``grant_report`` frame built from its golden fixture, with the grant it names overridden (#786).

    ``reason`` is ``None`` for an ``applied`` report and names the refusal
    otherwise, since a reason is present exactly when the outcome is
    ``refused``; so the outcome is not a parameter of its own. The fixture is
    chosen by the reason, so an applied frame never carries a ``reason`` key
    and no ``None`` ever reaches the wire as an explicit null, which the
    contract refuses.
    """
    frame = link_message_fixture("valid", GRANT_REPORT_FIXTURES[reason])
    frame["seq"] = seq
    payload_of(frame).update({"actor": actor, "skill_id": skill_id, "grant_seq": grant_seq})
    return frame


@dataclass(frozen=True)
class DeathToRefresh:
    """One death-to-refresh scenario: what the body held, the death, the refresh, and what the oracle kept.

    ``skills`` maps each held id to its proficiency in grant order. ``kept`` is
    the scenario's one stated expectation, in named order: neither side
    recomputes it from ``named`` and ``held``, which would repeat the rule
    under test.
    """

    name: str
    skills: dict[str, float]
    slots: int
    unlocked: bool
    last_seen_floor: int
    death: dict[str, JsonValue]
    refresh: dict[str, JsonValue]
    kept: tuple[str, ...]

    @property
    def actor(self) -> str:
        actor = payload_of(self.death)["actor"]
        assert isinstance(actor, str)
        return actor

    @property
    def named(self) -> tuple[str, ...]:
        """The ids the death frame names, in the order the player named them."""
        named = payload_of(self.death)["kept_skills"]
        assert isinstance(named, list)
        return tuple(str(skill_id) for skill_id in named)

    @property
    def bought_slot(self) -> bool:
        return payload_of(self.death).get("bought_slot") is True

    def why(self, what: str) -> str:
        """An assertion message naming this scenario's file and how to retune it."""
        return f"{self.name}: {what}; retune: update contract/fixtures/death_to_refresh/"


def death_to_refresh_scenario(name: str) -> DeathToRefresh:
    """One scenario of the death-to-refresh pair by file name, annotations stripped."""
    document = validate.strip_underscore_keys(json.loads((DEATH_TO_REFRESH_DIR / name).read_text()))
    assert isinstance(document, dict)
    skills = document["skills"]
    body = document["body"]
    death = document["death"]
    refresh = document["refresh"]
    kept = document["kept"]
    assert isinstance(skills, dict)
    assert isinstance(body, dict)
    assert isinstance(death, dict)
    assert isinstance(refresh, dict)
    assert isinstance(kept, list)
    slots = body["slots"]
    unlocked = body["unlocked"]
    last_seen_floor = body["last_seen_floor"]
    assert isinstance(slots, int)
    assert isinstance(unlocked, bool)
    assert isinstance(last_seen_floor, int)
    proficiencies: dict[str, float] = {}
    for skill_id, proficiency in skills.items():
        assert isinstance(proficiency, int | float)
        proficiencies[skill_id] = float(proficiency)
    return DeathToRefresh(
        name=name,
        skills=proficiencies,
        slots=slots,
        unlocked=unlocked,
        last_seen_floor=last_seen_floor,
        death=death,
        refresh=refresh,
        kept=tuple(str(skill_id) for skill_id in kept),
    )


GRANT_MOTIF_DIR = validate.FIXTURE_DIR / "grant_motif"
GRANT_MOTIF_ID_MISMATCH_FILE = "01_id_mismatch.json"
"""The one frame by name, not by glob: a missing file is a ``FileNotFoundError``."""


def flat_frame_fixture(directory: Path, name: str) -> dict[str, JsonValue]:
    """One whole link frame of a flat fixture directory beside the document types, annotations stripped."""
    document = validate.strip_underscore_keys(json.loads((directory / name).read_text()))
    assert isinstance(document, dict)
    return document


def grant_motif_fixture(name: str) -> dict[str, JsonValue]:
    """One whole ``grant`` frame of the flat ``grant_motif`` directory (#781), annotations stripped.

    Flat, like ``death_to_refresh``: JSON Schema cannot compare ``motif.id`` with
    ``skill.trigger``, so the schema accepts the frame and no matrix can judge it;
    each side's validator refuses it by name.
    """
    return flat_frame_fixture(GRANT_MOTIF_DIR, name)


GRANT_RETIRES_SELF_DIR = validate.FIXTURE_DIR / "grant_retires_self"
GRANT_RETIRES_SELF_FILE = "01_names_the_child.json"
"""The one frame by name, not by glob: a missing file is a ``FileNotFoundError``."""


def grant_retires_self_fixture(name: str) -> dict[str, JsonValue]:
    """One whole ``grant`` frame of the flat ``grant_retires_self`` directory (RFC 0015 S4), annotations stripped.

    Flat for ``grant_motif``'s reason: JSON Schema cannot compare ``retires``
    with ``skill.id``, so the schema accepts a grant that retires the skill it
    carries and no matrix can judge it; each side's validator refuses it by name.
    """
    return flat_frame_fixture(GRANT_RETIRES_SELF_DIR, name)


SKILLS_DUPLICATE_ID_DIR = validate.FIXTURE_DIR / "skills_duplicate_id"
SKILLS_DUPLICATE_ID_FILE = "01_duplicate_id.json"
"""The one frame by name, not by glob: a missing file is a ``FileNotFoundError``."""


def skills_duplicate_id_fixture(name: str) -> dict[str, JsonValue]:
    """One whole ``refresh`` frame of the flat ``skills_duplicate_id`` directory (#784), annotations stripped.

    Flat for ``grant_motif``'s reason: JSON Schema cannot compare items by a key,
    so the schema accepts a ``skills`` list that names one id twice and no
    matrix can judge it; each side's validator refuses it by name.
    """
    return flat_frame_fixture(SKILLS_DUPLICATE_ID_DIR, name)


GAP_CURVE_DIR = validate.FIXTURE_DIR / "gap_curve"
GAP_CURVE_VECTOR_FILE = "01_vectors.json"
"""The one vector file by name, not by glob: a missing file is a ``FileNotFoundError``."""


@dataclass(frozen=True)
class GapVector:
    """One golden point of the gap curve: the two attributes and the expected gap."""

    actor: float
    opposition: float
    gap: float


@dataclass(frozen=True)
class GapCurveVectors:
    """The gap curve's golden vectors and the numbers the file declares about them.

    ``tolerance`` is the bound a twin must meet; ``decimals`` is how far each
    expected value was rounded; ``scale`` is the ``GAP_SCALE`` they were
    generated at, so a retune cannot pass against stale vectors.
    """

    scale: float
    tolerance: float
    decimals: int
    vectors: tuple[GapVector, ...]


def _number(value: JsonValue) -> float:
    assert isinstance(value, int | float)
    assert not isinstance(value, bool)
    return float(value)


def gap_curve_vectors() -> GapCurveVectors:
    """The gap curve's golden vectors, annotations stripped."""
    document = validate.strip_underscore_keys(json.loads((GAP_CURVE_DIR / GAP_CURVE_VECTOR_FILE).read_text()))
    assert isinstance(document, dict)
    decimals = document["decimals"]
    raw_vectors = document["vectors"]
    assert isinstance(decimals, int)
    assert isinstance(raw_vectors, list)
    vectors: list[GapVector] = []
    for raw in raw_vectors:
        assert isinstance(raw, dict)
        vectors.append(
            GapVector(
                actor=_number(raw["actor"]),
                opposition=_number(raw["opposition"]),
                gap=_number(raw["gap"]),
            )
        )
    return GapCurveVectors(
        scale=_number(document["scale"]),
        tolerance=_number(document["tolerance"]),
        decimals=decimals,
        vectors=tuple(vectors),
    )


CONDITION_VECTORS_DIR = validate.FIXTURE_DIR / "condition_vectors"
CONDITION_VECTOR_FILE = "01_vectors.json"
"""The one vector file by name, not by glob: a missing file is a ``FileNotFoundError``."""


@dataclass(frozen=True)
class ConditionVector:
    """One golden case of the shared Condition tree: a condition, the ctx it reads and the verdict.

    ``ctx`` is the flat mapping the oracle evaluator takes, absent meaning the
    key is missing. ``placement`` is ``where``, ``when`` or ``both``; ``motif``
    names the shipped motif whose ``where`` the condition is, when it is one.
    """

    id: str
    placement: str
    condition: dict[str, JsonValue]
    ctx: dict[str, JsonValue]
    expect: bool
    motif: str | None


def condition_vectors() -> tuple[ConditionVector, ...]:
    """The Condition tree's golden vectors, annotations stripped."""
    document = validate.strip_underscore_keys(json.loads((CONDITION_VECTORS_DIR / CONDITION_VECTOR_FILE).read_text()))
    assert isinstance(document, dict)
    raw_cases = document["cases"]
    assert isinstance(raw_cases, list)
    cases: list[ConditionVector] = []
    for raw in raw_cases:
        assert isinstance(raw, dict)
        case_id = raw["id"]
        placement = raw["placement"]
        condition = raw["condition"]
        ctx = raw["ctx"]
        expect = raw["expect"]
        motif = raw.get("motif")
        assert isinstance(case_id, str)
        assert isinstance(placement, str)
        assert isinstance(condition, dict)
        assert isinstance(ctx, dict)
        assert isinstance(expect, bool)
        assert motif is None or isinstance(motif, str)
        cases.append(
            ConditionVector(id=case_id, placement=placement, condition=condition, ctx=ctx, expect=expect, motif=motif)
        )
    return tuple(cases)


STRIKE_TYPING_DIR = validate.FIXTURE_DIR / "strike_typing"
STRIKE_TYPING_VECTOR_FILE = "01_vectors.json"
"""The one vector file by name, not by glob: a missing file is a ``FileNotFoundError``."""


@dataclass(frozen=True)
class StrikeTypeCase:
    """One golden typing case: a skill's simple effects in submission order and the type its strike carries."""

    id: str
    effects: tuple[SimpleEffect, ...]
    expect_type: str | None


@dataclass(frozen=True)
class StrikeMultiplierCase:
    """One golden multiplier case: the arena a typed (or untyped) strike fights in and its HP damage multiplier.

    The arena comes from ``stats.arena_for``, so its ``strike_type`` is the real
    ``strike_damage_type`` of the row's one effect, never assembled by hand.
    """

    id: str
    arena: stats.Arena
    expect_multiplier: float


@dataclass(frozen=True)
class StrikeTypingVectors:
    """The typed-strike vectors (RFC 0012 B4): the disabled types, the typing rows and the multiplier rows."""

    disabled: tuple[str, ...]
    type_cases: tuple[StrikeTypeCase, ...]
    multiplier_cases: tuple[StrikeMultiplierCase, ...]


def _type_case(raw: JsonValue) -> StrikeTypeCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    raw_effects = raw["effects"]
    expect_type = raw["expect_type"]
    assert isinstance(case_id, str)
    assert isinstance(raw_effects, list)
    assert expect_type is None or isinstance(expect_type, str)
    effects: list[SimpleEffect] = []
    for raw_effect in raw_effects:
        assert isinstance(raw_effect, dict)
        # The file omits ``duration``, which only this model needs: ``make_simple``'s defaults supply it.
        effects.append(make_simple(**raw_effect))
    return StrikeTypeCase(id=case_id, effects=tuple(effects), expect_type=expect_type)


def _multiplier_case(raw: JsonValue) -> StrikeMultiplierCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    damage_type = raw.get("damage_type")
    resist = raw["resist"]
    assert isinstance(case_id, str)
    assert damage_type is None or isinstance(damage_type, str)
    assert isinstance(resist, dict)
    effects = [make_simple(damage_type=damage_type)] if damage_type is not None else [make_simple()]
    arena = stats.arena_for(
        effects, tier=0, enemy_resist={DamageType(key): _number(value) for key, value in resist.items()}
    )
    return StrikeMultiplierCase(id=case_id, arena=arena, expect_multiplier=_number(raw["expect_multiplier"]))


def strike_typing_vectors() -> StrikeTypingVectors:
    """The typed-strike vectors, annotations stripped, effects and arenas built as the sim builds them."""
    document = validate.strip_underscore_keys(json.loads((STRIKE_TYPING_DIR / STRIKE_TYPING_VECTOR_FILE).read_text()))
    assert isinstance(document, dict)
    disabled = document["disabled"]
    raw_type_cases = document["type_cases"]
    raw_multiplier_cases = document["multiplier_cases"]
    assert isinstance(disabled, list)
    assert all(isinstance(value, str) for value in disabled)
    assert isinstance(raw_type_cases, list)
    assert isinstance(raw_multiplier_cases, list)
    return StrikeTypingVectors(
        disabled=tuple(str(value) for value in disabled),
        type_cases=tuple(_type_case(raw) for raw in raw_type_cases),
        multiplier_cases=tuple(_multiplier_case(raw) for raw in raw_multiplier_cases),
    )


STRIKE_OPPOSITION_DIR = validate.FIXTURE_DIR / "strike_opposition"
STRIKE_OPPOSITION_VECTOR_FILE = "01_vectors.json"
"""The one vector file by name, not by glob: a missing file is a ``FileNotFoundError``."""


@dataclass(frozen=True)
class OppositionCase:
    """One golden opposition row: an attacker's ``str``, a target's ``con`` and the strike's opposition multiplier.

    ``target_con`` is ``None`` for a target with no attribute block, and then
    ``arena.enemy_attributes`` is ``None`` too. The raw numbers are kept beside
    the arena, so a test can pair a row with its reverse and quote it.
    """

    id: str
    attacker_str: float
    target_con: float | None
    arena: stats.Arena
    expect_multiplier: float


@dataclass(frozen=True)
class CombinedCase:
    """One golden row of the opposition multiplier composed with the typed one (RFC 0013 A2, RFC 0012 A3).

    The arena's one effect is a ``verb.strike.power`` effect of ``damage_type``,
    and its resist table names ``resist`` for that type only.
    """

    id: str
    attacker_str: float
    target_con: float
    damage_type: str
    resist: float
    arena: stats.Arena
    expect_multiplier: float


@dataclass(frozen=True)
class StrikeOppositionVectors:
    """The strike opposition vectors and the numbers the file declares about them.

    ``factor`` is the ``fight.STRIKE_OPPOSITION_FACTOR`` they were derived at;
    ``governing`` and ``opposing`` the opposition table's row they read;
    ``tolerance`` the bound a twin must meet; ``decimals`` how far each
    expected value was rounded.
    """

    factor: float
    governing: str
    opposing: str
    tolerance: float
    decimals: int
    opposition_cases: tuple[OppositionCase, ...]
    combined_cases: tuple[CombinedCase, ...]


def _opposition_case(raw: JsonValue) -> OppositionCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    assert isinstance(case_id, str)
    attacker_str = _number(raw["attacker_str"])
    raw_con = raw["target_con"]
    # A null is no attribute block, passed through before ``_number``: coerced to 0.0 it would be a weak enemy.
    target_con = None if raw_con is None else _number(raw_con)
    return OppositionCase(
        id=case_id,
        attacker_str=attacker_str,
        target_con=target_con,
        arena=opposed_arena(attacker_str, target_con),
        expect_multiplier=_number(raw["expect_multiplier"]),
    )


def _combined_case(raw: JsonValue) -> CombinedCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    damage_type = raw["damage_type"]
    assert isinstance(case_id, str)
    assert isinstance(damage_type, str)
    attacker_str = _number(raw["attacker_str"])
    # Only an opposition row may name no block: ``_number`` asserts on a null here.
    target_con = _number(raw["target_con"])
    resist = _number(raw["resist"])
    arena = opposed_arena(
        attacker_str,
        target_con,
        [make_simple(damage_type=damage_type)],
        enemy_resist={DamageType(damage_type): resist},
    )
    return CombinedCase(
        id=case_id,
        attacker_str=attacker_str,
        target_con=target_con,
        damage_type=damage_type,
        resist=resist,
        arena=arena,
        expect_multiplier=_number(raw["expect_multiplier"]),
    )


def strike_opposition_vectors() -> StrikeOppositionVectors:
    """The strike opposition vectors, annotations stripped, arenas built as the sim builds them."""
    document = validate.strip_underscore_keys(
        json.loads((STRIKE_OPPOSITION_DIR / STRIKE_OPPOSITION_VECTOR_FILE).read_text())
    )
    assert isinstance(document, dict)
    governing = document["governing"]
    opposing = document["opposing"]
    decimals = document["decimals"]
    raw_opposition_cases = document["opposition_cases"]
    raw_combined_cases = document["combined_cases"]
    assert isinstance(governing, str)
    assert isinstance(opposing, str)
    assert isinstance(decimals, int)
    assert isinstance(raw_opposition_cases, list)
    assert isinstance(raw_combined_cases, list)
    return StrikeOppositionVectors(
        factor=_number(document["factor"]),
        governing=governing,
        opposing=opposing,
        tolerance=_number(document["tolerance"]),
        decimals=decimals,
        opposition_cases=tuple(_opposition_case(raw) for raw in raw_opposition_cases),
        combined_cases=tuple(_combined_case(raw) for raw in raw_combined_cases),
    )


CLASH_VECTORS_DIR = validate.FIXTURE_DIR / "clash_vectors"
CLASH_VECTOR_FILE = "01_vectors.json"
"""The one vector file by name, not by glob: a missing file is a ``FileNotFoundError``."""


@dataclass(frozen=True)
class ClashChanceCase:
    """One pair of bodies: the base rates, the attributes the table's pairs read, and the four chances."""

    id: str
    base_rates: dict[str, float]
    target: dict[str, float]
    striker: dict[str, float]
    expect: dict[str, float]


@dataclass(frozen=True)
class ClashPickCase:
    """One sample walked over ``odds`` in the declared order, and the outcome it lands on."""

    id: str
    odds: dict[str, float]
    sample: float
    expect: str


@dataclass(frozen=True)
class ClashVectors:
    """The parity vectors for the clash odds and the draw order (RFC 0020 S2, proposal D-ODDS).

    ``factor`` and ``ceiling`` are tuning each reader asserts its own constant
    against; ``order`` is the walk; ``tolerance`` is the bound a twin must meet
    and ``decimals`` how far each expected chance was rounded.
    """

    factor: float
    ceiling: float
    order: tuple[str, ...]
    tolerance: float
    decimals: int
    chance_cases: tuple[ClashChanceCase, ...]
    pick_cases: tuple[ClashPickCase, ...]


def _numbers(value: JsonValue) -> dict[str, float]:
    assert isinstance(value, dict)
    return {key: _number(item) for key, item in value.items()}


def _clash_chance_case(raw: JsonValue) -> ClashChanceCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    assert isinstance(case_id, str)
    return ClashChanceCase(
        id=case_id,
        base_rates=_numbers(raw["base_rates"]),
        target=_numbers(raw["target"]),
        striker=_numbers(raw["striker"]),
        expect=_numbers(raw["expect"]),
    )


def _clash_pick_case(raw: JsonValue) -> ClashPickCase:
    assert isinstance(raw, dict)
    case_id = raw["id"]
    expect = raw["expect"]
    assert isinstance(case_id, str)
    assert isinstance(expect, str)
    return ClashPickCase(id=case_id, odds=_numbers(raw["odds"]), sample=_number(raw["sample"]), expect=expect)


def clash_vectors() -> ClashVectors:
    """The clash odds' and draw order's golden vectors, annotations stripped."""
    document = validate.strip_underscore_keys(json.loads((CLASH_VECTORS_DIR / CLASH_VECTOR_FILE).read_text()))
    assert isinstance(document, dict)
    decimals = document["decimals"]
    raw_order = document["order"]
    raw_chance_cases = document["chance_cases"]
    raw_pick_cases = document["pick_cases"]
    assert isinstance(decimals, int)
    assert isinstance(raw_order, list)
    assert isinstance(raw_chance_cases, list)
    assert isinstance(raw_pick_cases, list)
    return ClashVectors(
        factor=_number(document["factor"]),
        ceiling=_number(document["ceiling"]),
        order=tuple(str(reaction) for reaction in raw_order),
        tolerance=_number(document["tolerance"]),
        decimals=decimals,
        chance_cases=tuple(_clash_chance_case(raw) for raw in raw_chance_cases),
        pick_cases=tuple(_clash_pick_case(raw) for raw in raw_pick_cases),
    )


def downed_sequence(option: str) -> list[dict[str, JsonValue]]:
    """The three frames one downed state produces: ``downed``, ``panel_resolved``, ``death``.

    The panel frame's ``option`` is replaced rather than a fixture being added
    per option, because the death that follows carries no option and would be
    byte-identical four times over. Every call re-reads the fixtures, so a case
    that mutates a frame cannot leak into the next one.
    """
    downed = link_message_fixture("valid", DOWNED_FIXTURE)
    panel = link_message_fixture("valid", PANEL_FIXTURE)
    death = link_message_fixture("valid", DEATH_FIXTURE)
    payload = panel["payload"]
    assert isinstance(payload, dict)
    payload["option"] = option
    return [downed, panel, death]
