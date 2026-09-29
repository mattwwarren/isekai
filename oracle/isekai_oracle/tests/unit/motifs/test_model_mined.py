"""A model-mined motif is a dict in the same grammar, compiled by the same call (D-MOTIF).

If this test ever needs a file, a Path, or a YAML string, the YAML loader has
grown a private path that model-mined motifs cannot use.
"""

from __future__ import annotations

import inspect
from typing import Any

from isekai_oracle.motifs import compile_motif, compiler
from isekai_oracle.tests.helpers.events import make_event

MINED_DOC: dict[str, Any] = {
    "id": "mined_sprint_then_jump",
    "kind": "sequence",
    "window_ticks": 2500,
    "threshold": 4,
    "decay_half_life_s": 150,
    "pattern": {"steps": [{"verb": "sprint"}, {"verb": "jump", "outcome": "success"}], "max_gap_turns": 1},
}


def test_a_dict_from_the_model_compiles_without_touching_the_filesystem() -> None:
    compiled = compile_motif(MINED_DOC)

    assert compiled.motif.id == "mined_sprint_then_jump"


def test_a_mined_motif_evaluates_like_a_shipped_one() -> None:
    compiled = compile_motif(MINED_DOC)
    window = (make_event(t_ticks=0, verb="sprint"), make_event(t_ticks=500, verb="jump", outcome="success"))

    assert compiled.evaluate(window) is not None


def test_the_compiler_module_knows_nothing_about_yaml_or_paths() -> None:
    source = inspect.getsource(compiler)

    assert "yaml" not in source
    assert "Path" not in source
