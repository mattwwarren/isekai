"""The game's floor-entered trigger and floor read (RFC 0001 D-FLOOR).

World-scoped rather than organization-scoped: the Godot client presents no
user or tenant identity, so these routes are exempt from tenant isolation the
same way /health and /ping are. See core/tenants.py's PUBLIC_ENDPOINTS. What
stands in front of them instead is a shared secret in the X-Isekai-Token
header (core.auth.require_isekai_token), required by both.
"""

from typing import Annotated

from fastapi import APIRouter, HTTPException, Path, status

from isekai_oracle.contract.floor import Floor
from isekai_oracle.core.auth import IsekaiTokenDep
from isekai_oracle.core.worlds import require_known_world
from isekai_oracle.db.session import SessionDep
from isekai_oracle.floors import turn
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.floors.service import on_floor_entered

router = APIRouter(prefix="/worlds/{world}/floors", tags=["floors"])

# Sanity backstop, not the real cap: curves.chamber_count already bounds the
# room graph regardless of floor, but an unauthenticated caller should not be
# able to push an arbitrary int this deep into generation in the first place.
_FLOOR_MAX = 10_000


@router.post("/{floor}/entered", status_code=status.HTTP_202_ACCEPTED)
async def floor_entered(
    world: str, floor: Annotated[int, Path(ge=0, le=_FLOOR_MAX)], session: SessionDep, _token: IsekaiTokenDep
) -> dict[str, str]:
    """Tell the oracle the player has entered ``floor``, so it builds the next one.

    Accepted rather than created: the call is idempotent, and a repeat entry
    (a reconnect replaying its buffer, say) is a no-op rather than a conflict.
    """
    require_known_world(world)

    await on_floor_entered(session, world, floor)
    return {"status": "accepted"}


@router.get("/{floor}", response_model=Floor)
async def get_floor(
    world: str, floor: Annotated[int, Path(ge=0, le=_FLOOR_MAX)], session: SessionDep, _token: IsekaiTokenDep
) -> Floor:
    """Return ``floor``'s stored document, or 404 if it does not exist yet.

    Two distinct 404s: ``world`` is not the single world this instance serves
    (mirrors the POST route above), or the floor's row does not exist yet --
    nothing has triggered its generation. A document stored before a contract
    change added new fields is filled in-memory for this response and never
    written back; ``python -m isekai_oracle.floors.migrate`` is the explicit,
    audited command for a permanent rewrite. Requires a matching
    ``X-Isekai-Token`` header (``core.auth.require_isekai_token``) unless
    ``settings.oracle_token`` is unset, the same as the POST route above. A row
    the fill cannot repair (not shaped like a floor at all) returns 503.

    Served from the world's current rotation (RFC 0010 D-WHEEL (proposed;
    ARCHITECTURE.md entry pending #538)). This is the one read the player is
    blocked on, so it is the one caller of ``turn.serving_rotation``: during a
    turn it waits at most ``turn.TURN_WAIT_BOUND_S`` -- inside the game's own
    five-second floor-load timeout -- and then serves the previous rotation.
    """
    require_known_world(world)

    rotation = await turn.serving_rotation(session, world)
    document = await read_floor(session, world, floor, rotation=rotation)
    if document is None:
        detail = "floor not generated"
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=detail)
    return document
