"""Tests for pytest-docker's xdist coordination state."""

from pathlib import Path
from unittest.mock import MagicMock

import pytest

from isekai_oracle.tests.conftest import coordination_root


@pytest.mark.parametrize(
    ("worker_id", "base_tmp", "expected"),
    [
        (
            "master",
            Path("/tmp/pytest-of-user/pytest-42"),
            Path("/tmp/pytest-of-user/pytest-42"),
        ),
        (
            "gw0",
            Path("/tmp/pytest-of-user/pytest-42/gw0"),
            Path("/tmp/pytest-of-user/pytest-42"),
        ),
    ],
)
def test_coordination_root_is_scoped_for_the_invocation(worker_id: str, base_tmp: Path, expected: Path) -> None:
    tmp_path_factory = MagicMock()
    tmp_path_factory.getbasetemp.return_value = base_tmp

    assert coordination_root(tmp_path_factory, worker_id) == expected
