"""The balance layer: judge a generated skill against its clamps and its power budget.

Sits after the contract layer -- the document is already schema-shaped by the
time anything here has an opinion about whether it is *fair*.
"""

from isekai_oracle.skills.budget import (
    BudgetResolution,
    compute_budget,
    is_drawback,
    normalize_effect,
    power_total,
    resolve_budget,
)
from isekai_oracle.skills.clamps import CLAMPS, Clamp, allowed_range, violation
from isekai_oracle.skills.validator import ValidationError, ValidationResult, validate

__all__ = [
    "CLAMPS",
    "BudgetResolution",
    "Clamp",
    "ValidationError",
    "ValidationResult",
    "allowed_range",
    "compute_budget",
    "is_drawback",
    "normalize_effect",
    "power_total",
    "resolve_budget",
    "validate",
    "violation",
]
