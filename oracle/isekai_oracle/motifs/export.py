"""Write the shipped motifs out as the one JSON mirror the game reads.

D-PREDICT lets the authority approximate motif detection for a real-time
decision, but only off the same data the oracle reads. The YAML in this package
stays the source of truth (D-MOTIF); this module is the only thing that turns it
into ``contract/motifs/shipped.json``, and
``tests/unit/motifs/test_export.py`` fails the moment the checked-in mirror
stops matching what this would produce today.

Regenerate after changing any shipped motif, from ``oracle/``::

    uv run python -m isekai_oracle.motifs.export > ../contract/motifs/shipped.json

The mirror is a one-time transform, not a runtime dependency. The running link
imports only ``motif_document`` (#781), to dump a model-mined motif's stored
document onto the ``grant`` that names it the same way the shipped file is
written.
"""

from __future__ import annotations

import json
from typing import Any

from isekai_oracle.contract.motif import (
    ContextMotif,
    FrequencyMotif,
    SequenceMotif,
    SocialMotif,
)
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.motifs.loader import load_shipped_motifs

SHIPPED_MOTIFS_PATH = CONTRACT_ROOT / "motifs" / "shipped.json"

AnyMotifDoc = SequenceMotif | ContextMotif | FrequencyMotif | SocialMotif


def motif_document(motif: AnyMotifDoc) -> dict[str, Any]:
    """One motif as the wire document both sides validate against.

    ``by_alias`` is load-bearing: ``NotCondition`` stores its branch as ``not_``
    to stay off the Python keyword, and a dump without the alias would emit a
    ``not_`` key that neither the JSON Schema nor the game's matcher knows.
    """
    return motif.model_dump(mode="json", by_alias=True)


def build_shipped_motifs_json() -> dict[str, dict[str, Any]]:
    """Every shipped motif, keyed by its own id."""
    return {compiled.motif.id: motif_document(compiled.motif) for compiled in load_shipped_motifs()}


def render() -> str:
    return json.dumps(build_shipped_motifs_json(), indent=2, sort_keys=True) + "\n"


def main() -> None:
    print(render(), end="")


if __name__ == "__main__":
    main()
