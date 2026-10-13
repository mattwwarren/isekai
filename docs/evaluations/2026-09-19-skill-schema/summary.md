# Skill output schema evaluation

Date: 2026-09-19. This directory contains bounded live captures for the
structured skill output schema. The JSONL files retain the complete prompt,
request options, response format, raw response, parsed document, validator
results, balance tiers, token usage and latency for every request.

## Scope and protocol

Each model received six sequential requests with the production skill prompt:

| Case | Prompt hash in typed run | Purpose |
| --- | --- | --- |
| `base-dodge-1`, `base-dodge-2` | `e09ca3c730a7130d` | Required `dodge_then_strike` base prompt repeated for diversity |
| `offer-sneak-1`, `offer-sneak-2` | `9428b68d7088c639` | Holdout `sneak_observe` level-up style prompt repeated |
| `evolution-jump` | `583718fee6ba041f` | Holdout `jump_over_sweep` evolution with a parent skill |
| `teaching-observe-persuade` | `943e91d01ceaaafa` | Required `observe_then_persuade` teaching prompt and lamplighter text |

Every request used `{"max_tokens": 512, "reasoning_effort": "none"}`. The
prompt hashes above are the typed run's; its prompts are in
[`cases-typed.json`](cases-typed.json). The initial and condition field enum runs
used earlier prompt revisions; their inputs (`cases.json`, `cases-final.json`) and
captures (`*-schema-initial.jsonl`, `*-schema-final.jsonl`) were removed in #496
and remain in git history at commit `a5b2fa0`. Model availability was
checked with `GET /v1/models` immediately before inference: Qwen advertised
`qwen3.8-27b@q3_k_xl` at `<lm-studio-host>:1234`; Gemma advertised
`google/gemma-4-12b-qat` at `<lm-studio-host>:1234`.

LM Studio's [structured output documentation](https://beta.lmstudio.ai/docs/developer/openai-compat/structured-output)
documents `response_format.json_schema` on `/v1/chat/completions` and the
llama.cpp grammar path for GGUF models. Its
[structured response documentation](https://beta.lmstudio.ai/docs/typescript/llm-prediction/structured-response)
also describes schema-constrained generation and warns that incomplete
generations may violate the schema. Both hosts accepted the schema envelope;
no request needed a retry or reached the 512-token limit.

## Condition field enum run results

These figures come from the removed `*-schema-final.jsonl` captures (the field-enum
revision, intermediate between the initial and typed runs), retained at `a5b2fa0`.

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

The initial captures used the same six cases before the condition field enum. The
figures below come from the removed `*-schema-initial.jsonl` captures, retained at
`a5b2fa0`:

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

| Artifact | SHA-256 as captured | SHA-256 as committed (address scrubbed, #515) |
| --- | --- | --- |
| [`cases-typed.json`](cases-typed.json) | `0bdf2e7f8c2cd8f7b2e0eac06309aab5f58dd040876e305cde8207f154c64fdd` | `0bdf2e7f8c2cd8f7b2e0eac06309aab5f58dd040876e305cde8207f154c64fdd` |
| [`qwen-schema-typed.jsonl`](qwen-schema-typed.jsonl) | `91e4714909a376bdbeb8ec5d23645935cf998e42e260f9732ee7fc0a09fc14fa` | `5d1974c368c9d7e2b1461a58fab215d84249db80ba0acb31f5af455e823ee886` |
| [`gemma-schema-typed.jsonl`](gemma-schema-typed.jsonl) | `6608b1c1f45681f77f6683ac560b9a6372b0d284771b23868aecb89e5569e04f` | `d18ea454c5d3e61f2c343b22b81e0fb79ae6262a8e808bc42fc8e5b02d2ec016` |

Scrub note (#515): in the two `.jsonl` captures the LM Studio host in every `base_url` is replaced by `<lm-studio-host>`; nothing else changed, and `cases-typed.json` holds no host, so its hash is unchanged. The two files carry different hosts: every row of `qwen-schema-typed.jsonl` (model `qwen3.8-27b@q3_k_xl`) was served by the Qwen host and every row of `gemma-schema-typed.jsonl` (model `google/gemma-4-12b-qat`) by the Gemma host. Replacing `<lm-studio-host>` in each file with the address its host had at capture reproduces the as-captured hash in the first column.

The removed `cases.json`, `cases-final.json` and the initial and final `.jsonl`
captures are recoverable at `a5b2fa0`.
