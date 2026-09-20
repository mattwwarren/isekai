# Skill output schema evaluation

Date: 2026-09-19. This directory contains bounded live captures for the
structured skill output schema. The JSONL files retain the complete prompt,
request options, response format, raw response, parsed document, validator
results, balance tiers, token usage and latency for every request.

## Scope and protocol

Each model received six sequential requests with the production skill prompt:

| Case | Prompt hash in final run | Purpose |
| --- | --- | --- |
| `base-dodge-1`, `base-dodge-2` | `b95b703b19cf5d22` | Required `dodge_then_strike` base prompt repeated for diversity |
| `offer-sneak-1`, `offer-sneak-2` | `42cc7cf3de4af137` | Holdout `sneak_observe` level-up style prompt repeated |
| `evolution-jump` | `196a162c589b7669` | Holdout `jump_over_sweep` evolution with a parent skill |
| `teaching-observe-persuade` | `751a71f17e3b763e` | Required `observe_then_persuade` teaching prompt and lamplighter text |

Every request used `{"max_tokens": 512, "reasoning_effort": "none"}`. The
final run uses the condition field enum revision. Its prompts are in
[`cases-final.json`](cases-final.json). The earlier run is preserved in
[`cases.json`](cases.json), with the pre-enum hashes. Model availability was
checked with `GET /v1/models` immediately before inference: Qwen advertised
`qwen3.8-27b@q3_k_xl` at `192.168.4.32:1234`; Gemma advertised
`google/gemma-4-12b-qat` at `192.168.4.24:1234`.

LM Studio's [structured output documentation](https://beta.lmstudio.ai/docs/developer/openai-compat/structured-output)
documents `response_format.json_schema` on `/v1/chat/completions` and the
llama.cpp grammar path for GGUF models. Its
[structured response documentation](https://beta.lmstudio.ai/docs/typescript/llm-prediction/structured-response)
also describes schema-constrained generation and warns that incomplete
generations may violate the schema. Both hosts accepted the schema envelope;
no request needed a retry or reached the 512-token limit.

## Final run results

`response_schema_valid` is validation against the exact schema captured in the
request. `direct_schema_valid` is the engine's `Skill.model_validate` check.
`validator_accepted` includes engine clamps and budget checks. `balance_accepted`
means both required balance tiers passed. `conditions_valid` checks that every
condition field is one of the engine's `EventCtx` fields. The separate
`condition_semantic_valid` check rejects a `last_verbs` equality whose operand
cannot match the context's fixed three-item list.

| Model | Captured schema | Direct schema | Engine validator | Both balance tiers | Known condition fields | Semantically live conditions | Latency median (range) | Completion tokens median (range) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| Qwen `qwen3.8-27b@q3_k_xl` | 6/6 | 6/6 | 5/6 | 2/6 | 6/6 | 0/6 | 17.944 s (11.715–22.397) | 245.5 (124–338) |
| Gemma `google/gemma-4-12b-qat` | 6/6 | 6/6 | 3/6 | 1/6 | 6/6 | 1/6 | 8.005 s (5.905–11.110) | 325.5 (263–369) |

All twelve final responses used zero reasoning tokens. Qwen's balanced rows
were `offer-sneak-1` and teaching; its two base rows and evolution were
dominant in both balance tiers, and `offer-sneak-2` used forbidden `mul` on
`attr.dex`. Gemma's balanced row was `offer-sneak-2`; `base-dodge-1`,
`offer-sneak-1` and teaching exceeded a simple effect clamp with `+15` power,
while base-2 and evolution were dominant. The balance rows also used an inert
`last_verbs` predicate, so none of the final balanced rows is a semantically
live candidate. Every final output parsed as the five-field object and stayed
within name and flavor length limits.

The repeated prompts remained creative. Qwen produced two distinct response
hashes for both repeated groups (`base`: `7fb46b40d3210829`,
`5e3f8e14ef246a47`; `offer`: `5d716d12e694cbb8`, `e9c064367f84c98d`). Gemma
also produced two distinct hashes for both groups (`base`:
`4c6a665604f798f8`, `433c12d188be4f17`; `offer`: `94f06c5a35b7be89`,
`a7fe377f945e2d25`). The outputs did not collapse to one name or one effect
form. Across the initial and final captures, simple, chain, convert and aura
forms all appeared; the final run itself used simple, chain and aura. The
production schema continues to allow all four forms.

## Typed condition follow-up

The next bounded run used the typed `last_verbs` condition schema and its new
prompt hashes: base `e09ca3c730a7130d`, offer `9428b68d7088c639`, evolution
`583718fee6ba041f`, and teaching `943e91d01ceaaafa`. It repeated the same six
motif cases with the same 512-token nonthinking options.

| Model | Captured schema | Direct schema | Engine validator | Both balance tiers | Known fields | Semantically live conditions | Latency median | Completion tokens median |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Qwen `qwen3.8-27b@q3_k_xl` | 6/6 | 6/6 | 6/6 | 3/6 | 6/6 | 6/6 | 16.464 s | 248 |
| Gemma `google/gemma-4-12b-qat` | 6/6 | 6/6 | 6/6 | 4/6 | 6/6 | 6/6 | 7.341 s | 308 |

The latency figures above use the capture's `model_seconds` field, which
excludes local parsing and balance work. The typed schema made the condition operands matchable: Qwen used exact
three-item lists and list-of-lists for `last_verbs`, and Gemma did the same.
Both repeated groups still produced distinct outputs. The balanced typed rows
were Qwen's two offer cases and teaching, and Gemma's second base case, both
offer cases and teaching. These are the strongest live results for the schema
revision; Gemma base case 2 is the best current base candidate, while the
typed Qwen base cases and both evolution cases remained balance-dominant.

## Initial run and condition revision

The initial captures used the same six cases before the condition field enum:

| Model | Prompt hashes | Captured schema | Engine validator | Both balance tiers | Known condition fields |
| --- | --- | ---: | ---: | ---: | ---: |
| Qwen | base `7e608c05b2e73684`, offer `3544faa462ced519`, evolution `2626b810a0f0d4f1`, teaching `c6d27bbb484f4581` | 6/6 | 6/6 | 3/6 | 3/6 |
| Gemma | same four hashes | 5/6 | 5/6 | 4/6 | 5/6 |

Qwen emitted inert fields `verb.last.verb`, `verb.dodge.executed`,
`last_verb`, and `last_target`; Gemma emitted `verb.jump.telegraph_tier`.
The final enum revision removed the unknown-field failures: all twelve final
responses use known `EventCtx` fields such as `last_verbs`,
`ms_since_last_verb` and `telegraph_tier`. It exposed the next semantic issue:
the live context's `last_verbs` is always a three-item list, while the final
Qwen rows and five Gemma rows compare it with a scalar or one-item list. Those
predicates can never be true. The JSONL records this separately as
`condition_semantic_valid` and `condition_semantic_issues`.

The one initial Gemma response that was direct-engine-valid but rejected by the
captured JSON Schema used a convert ratio of `0.05`, below the schema minimum
of `0.1`. This is why the artifacts retain both schema checks. The final
simple-effect schema structurally validates the target and numeric value; the
target-specific clamp remains an engine validator responsibility. The live
clamp failures in the final run show that the post-generation validator is
still required even when structured decoding succeeds.

## Quality review and limitations

The final voices were short, concrete skill flavor with no stage directions or
wrapper prose. Names and effects followed the played motif: Qwen's
`Shadowstep Insight` reacts to sneaking before observing, its
`Lamplighter's Gaze` uses the teacher's observation lesson, and Gemma's
`Echoes of the Unseen` combines sneak-to-observe chaining with an aura. The
base and evolution outputs were also motif-related, but their numerical
strength made them balance failures. The condition enum prevented the
inert/dotted field problem without forcing a particular name, effect count or
effect form.

The balance harness evaluates the real two-tier simulator, but it does not
make an otherwise rejected model output usable. In addition, the Godot side
currently does not apply every compositional/resource/attribute effect form
that the shared contract accepts; this evaluation records contract and oracle
results and does not claim full game-side execution coverage.

Prior Qwen reasoning probes for skill prompts exhausted 1024 and 1536 output
tokens entirely on reasoning and returned no usable answer. No additional
optimization loop was run; the final comparison therefore uses the authorized
512-token nonthinking profile on both models.

## Artifact hashes

| Artifact | SHA-256 |
| --- | --- |
| [`cases-final.json`](cases-final.json) | `2ee4efcf5c9105ae9678270327d90adacdc8cad2ada872d8b3626a273d6a04c4` |
| [`qwen-schema-final.jsonl`](qwen-schema-final.jsonl) | `825752850bdb1f0ee9feed1600a1391ed7b25b580682fefb359670dce8ca1d79` |
| [`gemma-schema-final.jsonl`](gemma-schema-final.jsonl) | `a3f7157ec086e70cf7b8203a68f4f96b9e82adba888d2a7f3e0b90e00d0556ef` |
| [`cases.json`](cases.json) | `59fdaee39f631e8051ab3234b9f2563e4fe47b4d9cf8209f80770d73dca4f2c4` |
| [`qwen-schema-initial.jsonl`](qwen-schema-initial.jsonl) | `029f98b21f5b4fd3e89c60ae9e77c1ccf7adf16eeb2ee223435210e1f28c27e8` |
| [`gemma-schema-initial.jsonl`](gemma-schema-initial.jsonl) | `24e66c4c4ba759eb563dc86d68281d1ef93073222d5011e0eb667013143a71be` |
| [`qwen-schema-typed.jsonl`](qwen-schema-typed.jsonl) | `8c7ee16da3405d6bca22ef504d4b744ecd01a4c7fc8ccc309bf2b86e8af271e3` |
| [`gemma-schema-typed.jsonl`](gemma-schema-typed.jsonl) | `9d363a7450a3683054dcae531247be5804ecb5cefbe22edc0aa3c79248d4e83c` |
