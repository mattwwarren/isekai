"""The one check every world-scoped route shares: is this the world we serve.

v0.1.0 runs exactly one world per oracle instance (``settings.world_id``), so
any other ``world`` path segment names a world this instance has never heard
of. ``api/floors.py`` and ``api/conversation.py`` both sit in front of the Godot
client, which carries no tenant identity (see ``core/auth.py``), and both
need this same 404 before anything world-scoped runs.
"""

from __future__ import annotations

from fastapi import HTTPException, status

from isekai_oracle.core.config import settings


def require_known_world(world: str) -> None:
    """Reject a ``world`` path segment that is not the one this instance serves."""
    if world != settings.world_id:
        detail = "unknown world"
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=detail)
