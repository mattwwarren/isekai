"""The one entry point every motif passes through, shipped or model-mined (D-MOTIF).

A motif is a document in the contract grammar; compiling it is validating it and
binding it to the evaluator for its kind. Nothing here knows where the document
came from, so a dict the model returned and a dict parsed out of YAML take the
identical path.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from functools import partial
from typing import Any

from pydantic import TypeAdapter, ValidationError

from isekai_oracle.contract.common import CONDITION_ERROR_TYPES
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import ContextMotif, FrequencyMotif, Motif, SequenceMotif, SocialMotif
from isekai_oracle.motifs.evaluators import (
    Hit,
    evaluate_context,
    evaluate_frequency,
    evaluate_sequence,
    evaluate_social,
)

MotifEvaluator = Callable[[Sequence[Event]], Hit | None]
AnyMotif = SequenceMotif | ContextMotif | FrequencyMotif | SocialMotif

_ADAPTER: TypeAdapter[AnyMotif] = TypeAdapter(Motif)


class MotifCompileError(ValueError):
    """A motif document was refused; the message names the field that refused it.

    ``code`` is the first typed-condition error type the refusal carries (RFC
    0012 S3: ``condition_unknown_field``, ``condition_value_type``,
    ``condition_world_field_in_where``; RFC 0013 S3's D-PCT:
    ``condition_pct_threshold``), or None for any other refusal. It is
    read off the pydantic error type rather than matched out of the message.
    Only tests read it for now: ``mined_motif_uncompilable`` and the mining
    outcome's ``reason`` keep ``str(exc)``.
    """

    def __init__(self, message: str, *, code: str | None = None) -> None:
        super().__init__(message)
        self.code = code


@dataclass(frozen=True, slots=True)
class CompiledMotif:
    """A validated motif bound to the evaluator for its kind."""

    motif: AnyMotif
    evaluate: MotifEvaluator


def compile_motif(doc: Mapping[str, Any]) -> CompiledMotif:
    try:
        motif = _ADAPTER.validate_python(dict(doc))
    except ValidationError as exc:
        raise MotifCompileError(_describe(exc), code=_condition_code(exc)) from exc
    return CompiledMotif(motif=motif, evaluate=_evaluator_for(motif))


def _describe(exc: ValidationError) -> str:
    return "; ".join(f"{'.'.join(str(part) for part in error['loc'])}: {error['msg']}" for error in exc.errors())


def _condition_code(exc: ValidationError) -> str | None:
    return next((error["type"] for error in exc.errors() if error["type"] in CONDITION_ERROR_TYPES), None)


def _evaluator_for(motif: AnyMotif) -> MotifEvaluator:
    if isinstance(motif, SequenceMotif):
        return partial(evaluate_sequence, motif)
    if isinstance(motif, ContextMotif):
        return partial(evaluate_context, motif)
    if isinstance(motif, FrequencyMotif):
        return partial(evaluate_frequency, motif)
    return partial(evaluate_social, motif)
