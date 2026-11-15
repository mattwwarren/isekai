"""The verb marks document: the strokes every client draws for a verb (RFC 0018 S1, D-MARKS).

``contract/marks/shipped.json`` holds one mark for each of the thirteen verbs,
the two modifier marks and a fallback. A mark is a list of strokes in a unit
box, x right and y down, painted in order; it is never an image. The oracle
draws nothing: this model exists so the oracle's half of the contract matrix
judges ``fixtures/marks/`` beside the game's.

Every number is typed strictly, because ``validate.check_document`` validates
in lax mode and a lax ``float`` would take the string ``"0.5"`` or ``True``
that the schema and the game both refuse. That a circle's whole extent stays
inside the unit box is a cross-field rule the schema cannot state, so it is
held by a test over the shipped document, not here (``contract/README.md``,
"Verb marks"): a rule only this model enforced would make it disagree with the
schema.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, model_validator

from isekai_oracle.contract.common import ContractModel, Verb

COORD_MIN = 0
COORD_MAX = 1
RADIUS_MAX = 0.5
ANGLE_MIN = -360
ANGLE_MAX = 360

Coord = Annotated[float, Field(strict=True, ge=COORD_MIN, le=COORD_MAX)]
Point = tuple[Coord, Coord]
Radius = Annotated[float, Field(strict=True, gt=0, le=RADIUS_MAX)]
Angle = Annotated[float, Field(strict=True, ge=ANGLE_MIN, le=ANGLE_MAX)]


class LineStroke(ContractModel):
    """A polyline through at least two points."""

    kind: Literal["line"]
    points: Annotated[list[Point], Field(min_length=2)]


class ArcStroke(ContractModel):
    """An arc swept linearly from ``from`` to ``to``, in degrees from +x with y down."""

    kind: Literal["arc"]
    center: Point
    radius: Radius
    from_: Angle = Field(alias="from")
    to: Angle


class DotStroke(ContractModel):
    """A filled dot."""

    kind: Literal["dot"]
    center: Point
    radius: Radius


Stroke = Annotated[LineStroke | ArcStroke | DotStroke, Field(discriminator="kind")]
Mark = Annotated[list[Stroke], Field(min_length=1)]


class Modifiers(ContractModel):
    """The two marks that qualify a verb mark: how many times, and under what condition."""

    count: Mark
    condition: Mark


class Marks(ContractModel):
    """The whole document: a mark for each verb, the modifiers and a fallback."""

    verbs: dict[Verb, Mark]
    modifiers: Modifiers
    fallback: Mark

    @model_validator(mode="after")
    def _every_verb_has_a_mark(self) -> Marks:
        """``dict[Verb, ...]`` refuses a fourteenth key but not a missing one."""
        missing = sorted(verb.value for verb in set(Verb) - set(self.verbs))
        if missing:
            msg = f"no mark for {', '.join(missing)}"
            raise ValueError(msg)
        return self
