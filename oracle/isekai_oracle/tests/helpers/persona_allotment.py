"""Test helpers for the decade persona allotment (#1045).

``curves.persona_count`` takes ``(seed, rotation, floor)``. Tests that need a
persona on a known floor force a count through ``fixed_persona_count``; the
integration tier reinstalls the retired per-floor curve through
``use_legacy_persona_curve``. The legacy curve lives only here.
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves

LEGACY_PERSONA_COUNT_MAX = 5


def legacy_persona_count(floor: int) -> int:
    """The retired per-floor curve, kept only for the test tier (#1045)."""
    return min(2 + floor // 4, LEGACY_PERSONA_COUNT_MAX)


def fixed_persona_count(monkeypatch: pytest.MonkeyPatch, count: int) -> None:
    """Force every floor to hold ``count`` personas (0 or 1 under the real shape)."""
    monkeypatch.setattr(curves, "persona_count", lambda _seed, _rotation, _floor: count)


def use_legacy_persona_curve(monkeypatch: pytest.MonkeyPatch) -> None:
    """Install the retired per-floor counts behind the three-argument signature."""
    monkeypatch.setattr(
        curves,
        "persona_count",
        lambda _seed, _rotation, floor: legacy_persona_count(floor),
    )


def persona_bearing_floor(seed: int, rotation: int = 0, decade: int = 0) -> int:
    """The first floor of ``decade`` that the real allotment gives a persona."""
    return min(curves.persona_floors(seed, rotation, decade))


def persona_free_floor(seed: int, rotation: int = 0, decade: int = 0) -> int:
    """The first floor of ``decade`` that the real allotment leaves persona-free."""
    first = decade * curves.DECADE_FLOORS
    held = curves.persona_floors(seed, rotation, decade)
    return next(floor for floor in range(first, first + curves.DECADE_FLOORS) if floor not in held)
