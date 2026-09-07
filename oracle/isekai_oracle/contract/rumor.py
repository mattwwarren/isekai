"""The Rumor document, promoted out of the Floor it used to live inside (C4, D-SCOPE).

Its own module for the same reason ``effect.py`` is: a body carries a rumor
around after extracting one, so it is a document in its own right rather than a
shape only a floor can hold. ``floor.py`` imports it back in, so there is one
class rather than two that could drift.
"""

from __future__ import annotations

from typing import Annotated

from pydantic import Field

from isekai_oracle.contract.common import ContractModel, NonEmptyStr, RumorAbout

RUMOR_TEXT_MAX_LEN = 280


class Rumor(ContractModel):
    id: NonEmptyStr
    about: RumorAbout
    subject: NonEmptyStr
    text: Annotated[str, Field(min_length=1, max_length=RUMOR_TEXT_MAX_LEN)]
