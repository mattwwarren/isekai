"""Pin every prompt input the environment could otherwise move.

A recorded capture is keyed by the hash of its prompt, so a developer with
``ISEKAI_WORLD_FLAVOR`` set in their ``.env`` would otherwise fail every
fixture-backed test for a reason that has nothing to do with the code.
"""

from __future__ import annotations

import pytest

from isekai_oracle.core.config import settings
from isekai_oracle.tests.helpers.invention import WORLD_FLAVOR


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)
