"""The link service's process-lifetime state has one ``reset`` fixture, and it is shared.

``link_service`` keeps its delivery cache and its due-sets in module state, so
every integration test needs them cleared before and after. That is one autouse
fixture in ``integration/conftest.py``; a module that redefines it (as five once
did) drifts from it -- one copy resets only before, another only after -- and
the next module copies whichever it read last.

An in-test ``reset`` that simulates an oracle restart is not a fixture and is
not in scope here; this only reads fixtures.
"""

from __future__ import annotations

import ast
from collections.abc import Iterator
from pathlib import Path

import pytest

TESTS_ROOT = Path(__file__).resolve().parents[1]

# The only fixtures that may call the service's ``reset``, as (POSIX path under
# the tests root, fixture name). The path, not the file name: the tree has several
# ``conftest.py`` files, and a same-named fixture in another one must not pass as
# this one. A fixture that must reset the service at a position the autouse one
# cannot reach belongs here with a comment on why; anything else should rely on
# ``quiet_refresh_state`` instead of redefining it.
ALLOWED: frozenset[tuple[str, str]] = frozenset({("integration/conftest.py", "quiet_refresh_state")})

FUNCTION_NODES = (ast.FunctionDef, ast.AsyncFunctionDef)


def _is_fixture_decorator(decorator: ast.expr) -> bool:
    """``@pytest.fixture`` or ``@pytest.fixture(...)``, however it was imported."""
    target = decorator.func if isinstance(decorator, ast.Call) else decorator
    if isinstance(target, ast.Attribute):
        return target.attr == "fixture"
    return isinstance(target, ast.Name) and target.id == "fixture"


def _is_link_service_reset(node: ast.AST) -> bool:
    if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute):
        return False
    owner = node.func.value
    return node.func.attr == "reset" and isinstance(owner, ast.Name) and owner.id == "link_service"


def _fixtures(tree: ast.AST) -> Iterator[ast.FunctionDef | ast.AsyncFunctionDef]:
    for node in ast.walk(tree):
        if isinstance(node, FUNCTION_NODES) and any(_is_fixture_decorator(d) for d in node.decorator_list):
            yield node


def _fixtures_that_reset(path: Path) -> set[tuple[str, str]]:
    tree = ast.parse(path.read_text())
    relative = path.relative_to(TESTS_ROOT).as_posix()
    return {
        (relative, fixture.name)
        for fixture in _fixtures(tree)
        if any(_is_link_service_reset(n) for n in ast.walk(fixture))
    }


def test_only_the_shared_fixture_resets_link_state() -> None:
    sources = sorted(TESTS_ROOT.rglob("*.py"))
    assert sources, TESTS_ROOT

    found = {pair for path in sources for pair in _fixtures_that_reset(path)}

    extras = sorted(found - ALLOWED)
    assert not extras, (
        f"fixtures that redefine the link-state reset: {extras}. Rely on the autouse "
        "`quiet_refresh_state` in integration/conftest.py instead; if a fixture truly "
        "must reset at its own position, add it to ALLOWED with a comment on why."
    )
    assert found == ALLOWED, f"allowed fixtures no longer reset link state: {sorted(ALLOWED - found)}"


def test_the_shared_fixture_is_autouse_here(request: pytest.FixtureRequest) -> None:
    assert "quiet_refresh_state" in request.fixturenames
