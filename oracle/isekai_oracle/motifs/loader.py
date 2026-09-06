"""Read the shipped motifs off package data and hand them to the compiler unchanged.

YAML is a source of dicts and nothing more (D-MOTIF): this module never
interprets a field, so a shipped motif and a model-mined one are the same
document by the time either reaches ``compile_motif``.
"""

from __future__ import annotations

import importlib.resources
from importlib.resources.abc import Traversable
from typing import Any

import yaml

from isekai_oracle.motifs.compiler import AnyMotif, CompiledMotif, MotifCompileError, compile_motif

MOTIFS_PACKAGE = "isekai_oracle.motifs"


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
