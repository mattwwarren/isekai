"""Read the shipped motifs off disk and hand them to the compiler unchanged.

YAML is a source of dicts and nothing more (D-MOTIF): this module never
interprets a field, so a shipped motif and a model-mined one are the same
document by the time either reaches ``compile_motif``.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import yaml

from isekai_oracle.motifs.compiler import CompiledMotif, MotifCompileError, compile_motif

ORACLE_MOTIFS_DIR = Path(__file__).resolve().parents[2] / "motifs"


def load_yaml_motif(path: Path) -> dict[str, Any]:
    doc = yaml.safe_load(path.read_text())
    if not isinstance(doc, dict):
        msg = f"{path.name}: expected a mapping, got {type(doc).__name__}"
        raise MotifCompileError(msg)
    return doc


def load_shipped_motifs(directory: Path | None = None) -> list[CompiledMotif]:
    """Compile every ``*.yaml`` in the shipped motif directory, in filename order."""
    root = ORACLE_MOTIFS_DIR if directory is None else directory
    compiled: list[CompiledMotif] = []
    for path in sorted(root.glob("*.yaml")):
        doc = load_yaml_motif(path)
        if doc.get("id") != path.stem:
            msg = f"{path.name}: id {doc.get('id')!r} does not match the filename"
            raise MotifCompileError(msg)
        compiled.append(compile_motif(doc))
    return compiled
