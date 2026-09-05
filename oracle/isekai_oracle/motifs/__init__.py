"""The motif engine: compile motif documents, match them against events, track thresholds."""

from isekai_oracle.motifs.compiler import CompiledMotif, MotifCompileError, MotifEvaluator, compile_motif
from isekai_oracle.motifs.conditions import evaluate_condition
from isekai_oracle.motifs.engine import MotifEngine, replay
from isekai_oracle.motifs.evaluators import Hit
from isekai_oracle.motifs.loader import ORACLE_MOTIFS_DIR, load_shipped_motifs, load_yaml_motif
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker, difficulty_tier

__all__ = [
    "ORACLE_MOTIFS_DIR",
    "CompiledMotif",
    "Hit",
    "MotifCompileError",
    "MotifCrossing",
    "MotifEngine",
    "MotifEvaluator",
    "MotifTracker",
    "compile_motif",
    "difficulty_tier",
    "evaluate_condition",
    "load_shipped_motifs",
    "load_yaml_motif",
    "replay",
]
