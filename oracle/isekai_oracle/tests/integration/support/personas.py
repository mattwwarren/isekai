"""Persona-allotment fixtures for integration tests (#1045).

``personas_on_every_floor`` is autouse: every integration test sees the
per-floor counts it was written against, so only the tests that exercise the
real allotment opt out through ``real_persona_allotment``. The real function is
captured at import, before any patch can replace it.
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves
from isekai_oracle.tests.helpers.persona_allotment import use_legacy_persona_curve

_REAL_PERSONA_COUNT = curves.persona_count


@pytest.fixture(autouse=True)
def personas_on_every_floor(monkeypatch: pytest.MonkeyPatch) -> None:
    """Hold the retired per-floor persona counts in every integration test (#1045)."""
    use_legacy_persona_curve(monkeypatch)


@pytest.fixture
def real_persona_allotment(monkeypatch: pytest.MonkeyPatch) -> None:
    """Restore the shipped decade allotment for a test that asserts on it (#1045)."""
    monkeypatch.setattr(curves, "persona_count", _REAL_PERSONA_COUNT)
