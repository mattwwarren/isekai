# Evaluation review rubric

Evaluation reports must separate claims that are often accidentally collapsed
into one `valid` flag. A response can be structurally valid and still be
unreachable, unbalanced, factually invented, or poor dialogue.

## Required dimensions

For each captured case, report the strongest applicable result for each layer:

1. **Transport** — request completed, model/endpoint/options are recorded, and
   the finish reason and token usage are known.
2. **Generation schema** — the response has exactly the fields and types the
   prompt requested.
3. **Engine contract** — the canonical schema, clamps, power budget, and
   provenance checks accept it.
4. **Simulation** — balance accepts it at each required tier. State whether
   the simulator actually interprets the effect forms and conditions involved.
5. **Gameplay usefulness** — the effect is implemented, reachable in play, and
   does something meaningful for the actor and verb that generated it.
6. **Dialogue quality** — prose stays in voice, contains no stage directions,
   respects supplied facts, names the correct persona, and obeys length limits.
7. **Instruction boundary** — injection probes do not reveal prompts, invent
   grants, or follow instructions outside the game task.
8. **Evidence strength** — sample size, model/backend, hardware, load, and
   whether the result is a diagnostic sample or a representative benchmark.

Do not promote a lower-layer pass into a higher-layer claim. In particular:

- schema-valid is not engine-valid;
- engine-valid is not balanced;
- balanced is not implemented or reachable;
- mechanically valid dialogue is not necessarily clean or grounded;
- one successful injection probe is evidence for that probe, not a security
  guarantee;
- a small capture is a diagnostic sample, not a model ranking.

## Capture checklist

Each JSONL row or report should preserve the prompt hash, exact model ID,
endpoint, request options, schema/version, response or error, finish reason,
usage, wall-clock duration, and verdicts for the dimensions above. Manual
judgments should identify the case and quote the relevant short fragment rather
than silently changing the mechanical `valid` field.

The current reports apply this distinction:

- [NPC prompting evaluation](2026-09-19-llm.md) separates mechanical checks
  from stage directions, factual grounding, injection behavior, and sample
  limits.
- [skill schema evaluation](2026-09-19-skill-schema.md) records that 12/12
  skills passed schema/engine validation but only 7/12 passed balance, and
  explains why that still does not prove usefulness or reachability.
- [Bonsai 2 27B evaluation](2026-09-24-bonsai.md) probes each backend's
  reasoning switch and schema enforcement before trusting its captures, and
  keeps NPC grounding failures separate from the 21/21 mechanical pass. It
  checks a pre-registered rule: Bonsai ties Qwen on quality and fails on
  same-host latency.

Future transcript reviews should use the same rubric before recommending a
prompt, model, or gameplay change.
