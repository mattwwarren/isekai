"""Test helpers for the decade persona allotment (#1045) and its unlock gate (#1094).

``curves.persona_count`` takes ``(seed, rotation, floor, *, admitted)``. Tests
that need a persona on a known floor force a count through
``fixed_persona_count``; the integration tier reinstalls the retired per-floor
curve, and a kin headroom no test reaches, through ``use_legacy_persona_curve``.
The legacy curve lives only here. ``admitting_previous`` is the previous run
that admits a rotation's wanderers (D-UNLOCK): one that reached the floor below
``curves.UNLOCK_FLOOR``. The legacy tier also models static, kind-less NPCs
(RFC 0019 A3): ``personas.adventurer_kind_fields`` returns nothing there, so a
generated persona is not a wanderer and D-NPC still backfills it.
"""

from __future__ import annotations

import pytest

from isekai_oracle.domain import run_record
from isekai_oracle.floors import curves, personas
from isekai_oracle.tests.helpers.run_records import make_previous_run

LEGACY_PERSONA_COUNT_MAX = 5

# Larger than any test's kin count, so the legacy tier never drops a kin move (#1094).
LEGACY_KIN_HEADROOM = 1_000


def legacy_persona_count(floor: int) -> int:
    """The retired per-floor curve, kept only for the test tier (#1045)."""
    return min(2 + floor // 4, LEGACY_PERSONA_COUNT_MAX)


def fixed_persona_count(monkeypatch: pytest.MonkeyPatch, count: int) -> None:
    """Force every floor to hold ``count`` personas (0 or 1 under the real shape), admitted or not."""
    monkeypatch.setattr(curves, "persona_count", lambda _seed, _rotation, _floor, **_gate: count)


def use_legacy_persona_curve(monkeypatch: pytest.MonkeyPatch) -> None:
    """Install the retired per-floor counts, an unreachable kin headroom and kind-less personas (#1094, RFC 0019 A3)."""
    monkeypatch.setattr(
        curves,
        "persona_count",
        lambda _seed, _rotation, floor, **_gate: legacy_persona_count(floor),
    )
    monkeypatch.setattr(
        curves,
        "kin_headroom",
        lambda _seed, _rotation, _decade, **_gate: LEGACY_KIN_HEADROOM,
    )
    monkeypatch.setattr(personas, "adventurer_kind_fields", dict)


def admitting_previous(deepest: int = curves.UNLOCK_FLOOR + 1) -> run_record.PreviousRun:
    """A previous run whose deepest floor is ``deepest``: it admits the next rotation past ``UNLOCK_FLOOR``."""
    return make_previous_run(deepest_floor=deepest)


def persona_bearing_floor(seed: int, rotation: int = 0, decade: int = 0) -> int:
    """The first floor of ``decade`` that the real allotment gives a persona."""
    return min(curves.persona_floors(seed, rotation, decade))


def persona_free_floor(seed: int, rotation: int = 0, decade: int = 0) -> int:
    """The first floor of ``decade`` that the real allotment leaves persona-free."""
    first = decade * curves.DECADE_FLOORS
    held = curves.persona_floors(seed, rotation, decade)
    return next(floor for floor in range(first, first + curves.DECADE_FLOORS) if floor not in held)
