"""Builders for the balance sim's round contexts and hold-fraction histories.

RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md: the sim evaluates an
effect's ``when`` over a per-round ``RoundContext``, and the budget prices a
modeled condition by the fraction of baseline rounds in which it holds. These
are the one home for the test-side builders of both, so ``test_modeled``,
``test_check_balance``, ``test_fight``, ``test_budget``,
``test_budget_recorded_fixtures`` and ``test_validator`` share one
``Condition`` adapter and one history shape.

A history is exactly the production shape: a ``collections.Counter`` keyed by
``RoundContext`` with positive integer counts, so ``held / total`` is one
division over pooled integer counts.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Mapping
from typing import Any

import pytest
from pydantic import TypeAdapter

from isekai_oracle.balance import check
from isekai_oracle.balance.modeled import RoundContext
from isekai_oracle.contract.common import Condition, Verb

_CONDITION_ADAPTER: TypeAdapter[Condition] = TypeAdapter(Condition)

NEUTRAL_ROUND_VALUES: Mapping[str, Any] = {
    "hp_pct": 100.0,
    "mana_pct": 100.0,
    "exhaustion": 0.0,
    "target_will_pct": 100.0,
    "last_verbs": (None, None, None),
}
"""A fresh fight's round context: full pools, rested, an unbroken target, nothing played yet."""

History = Mapping[RoundContext, int]


def condition(raw: Mapping[str, Any]) -> Condition:
    """A validated ``Condition`` from its wire form; the one adapter tests under ``balance/`` and ``skills/`` use."""
    return _CONDITION_ADAPTER.validate_python(dict(raw))


def make_round_context(
    *,
    hp_pct: float = 100.0,
    mana_pct: float = 100.0,
    exhaustion: float = 0.0,
    target_will_pct: float | None = 100.0,
    last_verbs: tuple[Verb | None, ...] = (None, None, None),
) -> RoundContext:
    """A ``RoundContext`` with ``NEUTRAL_ROUND_VALUES`` as defaults; named apart from ``fight.round_context``."""
    return RoundContext(
        hp_pct=hp_pct,
        mana_pct=mana_pct,
        exhaustion=exhaustion,
        target_will_pct=target_will_pct,
        last_verbs=last_verbs,
    )


def round_context_from_vector_ctx(ctx: Mapping[str, Any]) -> RoundContext:
    """A ``RoundContext`` from a shared-vector ctx, neutral where the ctx does not carry a modeled key.

    A selected vector never reads a filled key (its leaf fields are a subset of
    its ctx keys), so the fill cannot change its ``expect``. A present ``null``
    ``target_will_pct`` flows through untouched.
    """
    values = {field: ctx.get(field, default) for field, default in NEUTRAL_ROUND_VALUES.items()}
    values["last_verbs"] = tuple(None if verb is None else Verb(verb) for verb in values["last_verbs"])
    return RoundContext(**values)


def synthetic_history(counts: History) -> Counter[RoundContext]:
    """A history in the production shape; refuses a non-positive or non-integer count."""
    for context, count in counts.items():
        if not isinstance(count, int) or isinstance(count, bool) or count <= 0:
            msg = f"a history count must be a positive int, got {count!r} for {context!r}"
            raise ValueError(msg)
    return Counter(dict(counts))


class _PatchedHistory:
    """Stands in for ``check._history``: ``(policy, tier)`` in, a synthetic history out.

    Exposes a no-op ``cache_clear`` so ``check.clear_hold_fraction_caches()``
    keeps working while patched. A policy no history names gets an empty one,
    so supplying a history for a policy outside ``check.HOLD_POLICIES`` moves
    nothing.
    """

    def __init__(self, histories: Mapping[str, History], by_tier: Mapping[int, Mapping[str, History]]) -> None:
        self._histories = histories
        self._by_tier = by_tier
        self.calls: list[tuple[str, int]] = []

    def __call__(self, policy: str, tier: int) -> Counter[RoundContext]:
        self.calls.append((policy, tier))
        tiered = self._by_tier.get(tier, {})
        chosen = tiered.get(policy, self._histories.get(policy, {}))
        return synthetic_history(chosen)

    def cache_clear(self) -> None:
        """Nothing to clear: every call rebuilds its history from the literal it was given."""


def patch_history(
    monkeypatch: pytest.MonkeyPatch,
    histories: Mapping[str, History],
    *,
    by_tier: Mapping[int, Mapping[str, History]] | None = None,
) -> _PatchedHistory:
    """Replace ``check._history`` with synthetic histories and drop any fraction already cached.

    ``by_tier[tier][policy]`` wins when present, else ``histories[policy]``.
    Takes the ``monkeypatch`` it is handed, so a module-scoped consumer passes
    the object from ``pytest.MonkeyPatch.context()``.
    """
    patched = _PatchedHistory(histories, by_tier or {})
    monkeypatch.setattr(check, "_history", patched)
    check._hold_fraction_of.cache_clear()
    return patched
