"""API router composition for the service."""

from fastapi import APIRouter

from isekai_oracle.api import (
    conversation,
    decay,
    documents,
    floors,
    health,
    link,
    memberships,
    organizations,
    ping,
    skills,
    stream,
    users,
)

router = APIRouter()
router.include_router(health.router)
router.include_router(ping.router)
router.include_router(floors.router)
router.include_router(decay.router)
router.include_router(link.router)
router.include_router(skills.router)
router.include_router(stream.router)
router.include_router(organizations.router)
router.include_router(users.router)
router.include_router(memberships.router)
router.include_router(documents.router)
router.include_router(conversation.router)
