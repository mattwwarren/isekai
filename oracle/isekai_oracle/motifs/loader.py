"""Read motifs from D-MOTIF's two sources and hand them to the compiler unchanged.

YAML is a source of dicts and nothing more: this module never interprets a
field, so a shipped motif and a model-mined one are the same document by the
time either reaches ``compile_motif``. That is the whole point of having the
two sources meet here -- the difference between them is where the dict came
from, and nothing downstream of ``compile_motif`` can tell.
"""

from __future__ import annotations

import importlib.resources
import logging
from collections.abc import Collection
from importlib.resources.abc import Traversable
from typing import Any

import yaml
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.motifs.compiler import AnyMotif, CompiledMotif, MotifCompileError, compile_motif

LOGGER = logging.getLogger(__name__)

MOTIFS_PACKAGE = "isekai_oracle.motifs"


class UnknownMotifError(LookupError):
    """``resolve_motif`` found the id in neither source, or only as a stored row that no longer compiles.

    A ``LookupError`` still, so every caller that caught the plain one keeps
    working; typed so the invention job can tell a refused motif from any other
    failure and end its job ``failed`` rather than through the crash handler
    (#726). ``motif_id`` is the id asked for. The message names it and nothing
    else, never the stale document's contents.
    """

    def __init__(self, motif_id: str) -> None:
        self.motif_id = motif_id
        super().__init__(f"{motif_id!r} is neither a shipped nor an active mined motif")


def load_yaml_motif(resource: Traversable) -> dict[str, Any]:
    doc = yaml.safe_load(resource.read_text())
    if not isinstance(doc, dict):
        msg = f"{resource.name}: expected a mapping, got {type(doc).__name__}"
        raise MotifCompileError(msg)
    return doc


def load_shipped_motifs(directory: Traversable | None = None) -> list[CompiledMotif]:
    """Compile every ``*.yaml`` shipped as package data, in filename order."""
    root = importlib.resources.files(MOTIFS_PACKAGE) if directory is None else directory
    resources = sorted((r for r in root.iterdir() if r.name.endswith(".yaml")), key=lambda r: r.name)
    compiled: list[CompiledMotif] = []
    for resource in resources:
        doc = load_yaml_motif(resource)
        stem = resource.name.removesuffix(".yaml")
        if doc.get("id") != stem:
            msg = f"{resource.name}: id {doc.get('id')!r} does not match the filename"
            raise MotifCompileError(msg)
        compiled.append(compile_motif(doc))
    return compiled


def shipped_motif(motif_id: str) -> AnyMotif:
    """Look up one shipped motif by id, the way ``invention.service`` and its tests both need to."""
    for compiled in load_shipped_motifs():
        if compiled.motif.id == motif_id:
            return compiled.motif
    msg = f"{motif_id!r} is not a shipped motif"
    raise LookupError(msg)


async def load_mined_motifs(session: AsyncSession) -> list[CompiledMotif]:
    """Compile every *active* model-mined motif, in id order (C3).

    A row that no longer compiles is logged and skipped rather than raised on.
    These documents were validated by ``compile_motif`` before they were ever
    stored, so a failure here means the grammar has moved underneath them --
    and refusing to start the oracle because one historical motif went stale
    would take the whole service down over a row nothing is waiting for. The
    shipped loader raises instead, and rightly: that is a packaging error.

    Reads never write: a skipped row stays ``active`` here. Only a job that owns
    its session and is blocked on that one id retires it (``motifs/retire.py``).
    """
    result = await session.execute(
        select(MinedMotif).where(col(MinedMotif.status) == MinedMotifStatus.ACTIVE).order_by(col(MinedMotif.motif_id))
    )
    compiled: list[CompiledMotif] = []
    for row in result.scalars().all():
        try:
            compiled.append(compile_motif(row.document))
        except MotifCompileError as exc:
            _warn_uncompilable(row.motif_id, exc)
    return compiled


def _warn_uncompilable(motif_id: str, exc: MotifCompileError) -> None:
    """The one ``mined_motif_uncompilable`` emission, shared by every path that compiles a stored row."""
    LOGGER.warning(
        "mined_motif_uncompilable",
        extra={**get_logging_context(), "motif_id": motif_id, "reason": str(exc)},
    )


async def resolve_mined_motifs(session: AsyncSession, motif_ids: Collection[str]) -> dict[str, AnyMotif]:
    """The compiled document of each *active* mined motif named, keyed by its row's id, in one select (#781).

    The link's lookup when it sends grants: the documents of the ``mined:``
    triggers one send names, so a game that has never seen those motifs can
    evaluate them. The batch, mined-only sibling of ``resolve_motif``, which is
    not used there because its shipped half re-reads and recompiles every
    shipped YAML for each call and its mined half is one query per id.

    An id with no active row is left out, and so is a row that no longer
    compiles, logged ``mined_motif_uncompilable`` exactly as
    ``load_mined_motifs`` logs it. A caller checks the compiled ``id`` against
    the id it asked for; this keys by the row. No ids, no query.
    """
    ids = sorted(set(motif_ids))
    if not ids:
        return {}
    result = await session.execute(
        select(MinedMotif).where(
            col(MinedMotif.motif_id).in_(ids),
            col(MinedMotif.status) == MinedMotifStatus.ACTIVE,
        )
    )
    resolved: dict[str, AnyMotif] = {}
    for row in result.scalars().all():
        try:
            resolved[row.motif_id] = compile_motif(row.document).motif
        except MotifCompileError as exc:
            _warn_uncompilable(row.motif_id, exc)
    return resolved


async def resolve_motif(session: AsyncSession, motif_id: str) -> AnyMotif:
    """One motif by id, from either of D-MOTIF's two sources: shipped first, then mined.

    Shipped first because a shipped id can never be taken by a mined one (the
    miner is handed every shipped id as already-named, and dedupe refuses a
    collision), so the order is a cheap-path choice rather than a precedence
    rule. Raises ``UnknownMotifError`` (a ``LookupError``, matching
    ``shipped_motif``) if neither source has it -- a crossing naming a motif
    nothing can produce is a bug, not a condition to paper over.

    A stored row that no longer compiles (the grammar narrowed under it, as
    RFC 0012 S3's typed conditions did) is logged ``mined_motif_uncompilable``
    exactly as ``load_mined_motifs`` logs it, and then takes the no-row path:
    the caller sees the same ``UnknownMotifError`` as for an id with no row,
    never a compile error raised across a shared path. The row is left
    ``active``; retiring it is the calling job's decision (``motifs/retire.py``).
    """
    try:
        return shipped_motif(motif_id)
    except LookupError:
        pass

    result = await session.execute(
        select(MinedMotif).where(
            col(MinedMotif.motif_id) == motif_id,
            col(MinedMotif.status) == MinedMotifStatus.ACTIVE,
        )
    )
    row = result.scalars().first()
    if row is None:
        raise UnknownMotifError(motif_id)
    try:
        return compile_motif(row.document).motif
    except MotifCompileError as exc:
        _warn_uncompilable(row.motif_id, exc)
        raise UnknownMotifError(motif_id) from exc
