"""The two halves of a death: what it costs, and how the player pays it (RFC 0001 D-DEATH).

World-scoped rather than organization-scoped, exactly like ``api/floors.py``:
the Godot client presents no user or tenant identity, so these routes are
exempt from tenant isolation and stand behind the shared ``X-Isekai-Token``
secret instead (``core.auth.require_isekai_token``, and the two exemption
patterns in ``core.auth``).

Death does not pick which skills fade. ``POST .../deaths`` states the debt and
lists what the actor holds; ``POST .../decay`` carries the player's answer back.
"""

from __future__ import annotations

from typing import Annotated

from fastapi import APIRouter, HTTPException, Path, status
from pydantic import BaseModel, Field

from isekai_oracle.contract.decay import DecayDebt, DecayDistribution
from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.config import settings
from isekai_oracle.db.session import SessionDep
from isekai_oracle.services.skill_service import apply_decay, record_death

router = APIRouter(prefix="/worlds/{world}/actors/{actor}", tags=["decay"])

ActorPath = Annotated[str, Path(min_length=1)]


class DeathReport(BaseModel):
    """Where the actor died. Unbounded above, unlike ``floors.py``'s path param.

    That ceiling guards floor *generation*; this floor only feeds
    ``skill_progress.decay_debt``, whose result is capped regardless.
    """

    floor: Annotated[int, Field(ge=0)]


def _require_known_world(world: str) -> None:
    if world != settings.world_id:
        detail = "unknown world"
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=detail)


@router.post("/deaths", response_model=DecayDebt)
async def report_death(
    world: str, actor: ActorPath, report: DeathReport, session: SessionDep, _token: IsekaiTokenDep
) -> DecayDebt:
    """Record the death and return the debt it opened, accumulated and capped."""
    _require_known_world(world)

    return await record_death(session, actor, report.floor)


@router.post("/decay", status_code=status.HTTP_204_NO_CONTENT)
async def settle_decay(
    world: str,
    actor: ActorPath,
    distribution: DecayDistribution,
    session: SessionDep,
    _token: IsekaiTokenDep,
) -> None:
    """Spend the actor's pending debt, or reset every skill instead.

    A body naming a different actor than the path is refused rather than having
    one of the two silently win, which would decay a stranger's tree. A
    distribution that does not sum to the debt is the service's own refusal
    (``skill_service.apply_decay``), surfaced as 422 rather than the generic 400
    ``main.py``'s ValueError handler would otherwise return: the request was
    well-formed and specifically unprocessable.
    """
    _require_known_world(world)
    if distribution.actor != actor:
        detail = f"path names {actor!r} but the distribution names {distribution.actor!r}"
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=detail)

    try:
        await apply_decay(session, distribution)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
