"""Persona-allotment fixtures for integration tests (#1045).

``personas_on_every_floor`` is autouse: every integration test sees the
per-floor counts it was written against, and a kin headroom no test reaches, so only the tests that exercise the
real allotment opt out through ``real_persona_allotment``. The real function is
captured at import, before any patch can replace it.
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves, personas
from isekai_oracle.tests.helpers.persona_allotment import use_legacy_persona_curve

_REAL_PERSONA_COUNT = curves.persona_count
_REAL_KIN_HEADROOM = curves.kin_headroom
_REAL_KIND_FIELDS = personas.adventurer_kind_fields


@pytest.fixture(autouse=True)
def personas_on_every_floor(monkeypatch: pytest.MonkeyPatch) -> None:
    """Hold the retired per-floor persona counts in every integration test (#1045)."""
    use_legacy_persona_curve(monkeypatch)


@pytest.fixture
def real_persona_allotment(monkeypatch: pytest.MonkeyPatch) -> None:
    """Restore the shipped decade allotment, its unlock, kin headroom and adventurer kind, for a test that asserts on them.

    #1045 and #1094.
    """
    monkeypatch.setattr(curves, "persona_count", _REAL_PERSONA_COUNT)
    monkeypatch.setattr(curves, "kin_headroom", _REAL_KIN_HEADROOM)
    monkeypatch.setattr(personas, "adventurer_kind_fields", _REAL_KIND_FIELDS)
