"""What the tree viewer reads: a whole tree, and one node's provenance (RFC 0001 C5).

World-scoped and tenant-exempt for the same reason ``api/floors.py`` and
``api/decay.py`` are -- the viewer presents no user or tenant identity, so the
shared ``X-Isekai-Token`` secret stands in front of these instead.

The skills route hands over every skill and the lineage adjacency in one
response rather than making the viewer walk the tree a node at a time: the
whole document is what a DAG has to lay out before it can draw anything, so
paginating it would only mean the viewer reassembled it before rendering.
"""

from __future__ import annotations

from typing import Annotated

from fastapi import APIRouter, HTTPException, Path, status
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlmodel import col

from isekai_oracle.contract.skill import Provenance, Skill
from isekai_oracle.core.auth import IsekaiTokenQueryDep
from isekai_oracle.core.worlds import require_known_world
from isekai_oracle.db.session import SessionDep
from isekai_oracle.models.model_call import ModelCall
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services.skill_service import dormant_skill_ids, lineage_tree, skills_for

router = APIRouter(prefix="/worlds/{world}", tags=["skills"])

ActorPath = Annotated[str, Path(min_length=1)]
SkillIdPath = Annotated[str, Path(min_length=1)]


class ActorSkills(BaseModel):
    """One actor's whole tree: the nodes, the edges between them, and which have faded.

    ``lineage`` is keyed by immediate parent, matching ``skill_service``'s own
    adjacency shape -- a root is simply a skill that appears in no value list,
    which is what lets the viewer find its roots without a sentinel key.

    ``dormant`` is a list of ids rather than a field on each skill because
    dormancy is a property of the granted row, not of the skill document the
    contract defines; carrying it alongside keeps the contract shape on the
    wire exactly as both processes validate it (D-TEST).
    """

    skills: list[Skill]
    lineage: dict[str, list[str]]
    dormant: list[str]


class SkillProvenance(Provenance):
    """The play that earned a skill, plus the model calls behind it.

    ``calls`` is every ``model_call`` row sharing the skill's ``prompt_hash``
    (C2, #19) -- ``model``, ``prompt``, ``response`` and ``latency_ms``, oldest
    attempt first, so a retried job's several rows read as a sequence rather
    than a set. Empty for a skill granted before #19 landed, since no row
    exists to join against.
    """

    calls: list[dict[str, object]] = Field(default_factory=list)


@router.get("/actors/{actor}/skills", response_model=ActorSkills)
async def read_actor_skills(
    world: str, actor: ActorPath, session: SessionDep, _token: IsekaiTokenQueryDep
) -> ActorSkills:
    """Every skill the actor holds, and the parent-to-children map over them.

    An actor with nothing granted is an empty tree, not a 404: a player who has
    not earned a skill yet still has a tree to look at.
    """
    require_known_world(world)

    skills = await skills_for(session, actor)
    return ActorSkills(
        skills=skills,
        lineage=await lineage_tree(session, actor, skills=skills),
        dormant=await dormant_skill_ids(session, actor),
    )


@router.get("/skills/{skill_id}/provenance", response_model=SkillProvenance)
async def read_skill_provenance(
    world: str, skill_id: SkillIdPath, session: SessionDep, _token: IsekaiTokenQueryDep
) -> SkillProvenance:
    """The motif, the events, the prompt hash, and the model calls behind the skill.

    The motif/events/prompt hash come off the stored skill document rather than
    the job row: the ``Provenance`` block is part of every granted ``Skill``
    already (D-LLM), so the row that proves the skill exists also carries what
    earned it. ``calls`` is a separate lookup against ``model_call`` (C2, #19),
    joined on the same ``prompt_hash`` -- the skill row does not carry a job id.
    """
    require_known_world(world)

    row = await session.get(GrantedSkill, skill_id)
    if row is None:
        detail = "unknown skill"
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=detail)

    provenance = Skill.model_validate(row.skill_json).provenance
    result = await session.execute(
        select(ModelCall).where(col(ModelCall.prompt_hash) == provenance.prompt_hash).order_by(col(ModelCall.attempt))
    )
    calls = [
        {"model": call.model, "prompt": call.prompt, "response": call.response, "latency_ms": call.latency_ms}
        for call in result.scalars().all()
    ]
    return SkillProvenance(**provenance.model_dump(), calls=calls)
