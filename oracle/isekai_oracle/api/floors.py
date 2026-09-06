"""The game's floor-entered trigger (RFC 0001 D-FLOOR).

World-scoped rather than organization-scoped: the Godot client presents no
user or tenant identity, so this route is exempt from tenant isolation the
same way /health and /ping are. See core/tenants.py's PUBLIC_ENDPOINTS.
"""

from typing import Annotated

from fastapi import APIRouter, HTTPException, Path, status

from isekai_oracle.core.config import settings
from isekai_oracle.db.session import SessionDep
from isekai_oracle.floors.service import on_floor_entered

router = APIRouter(prefix="/worlds/{world}/floors", tags=["floors"])

# Sanity backstop, not the real cap: curves.chamber_count already bounds the
# room graph regardless of floor, but an unauthenticated caller should not be
# able to push an arbitrary int this deep into generation in the first place.
_FLOOR_MAX = 10_000


@router.post("/{floor}/entered", status_code=status.HTTP_202_ACCEPTED)
async def floor_entered(
    world: str, floor: Annotated[int, Path(ge=0, le=_FLOOR_MAX)], session: SessionDep
) -> dict[str, str]:
    """Tell the oracle the player has entered ``floor``, so it builds the next one.

    Accepted rather than created: the call is idempotent, and a repeat entry
    (a reconnect replaying its buffer, say) is a no-op rather than a conflict.
    """
    if world != settings.world_id:
        detail = "unknown world"
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=detail)

    await on_floor_entered(session, world, floor)
    return {"status": "accepted"}
