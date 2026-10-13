# Skill schema and prompting evaluation — 2026-09-19

## Result

The final generation schema and prompt produced **12/12 schema-valid, engine-valid
skills**, with **zero reasoning tokens**. The balance gate accepted **7/12**.
Names, flavor, effect choices and combinations remain model-generated. Repeating
a prompt is expected to produce a different skill, and did so in every repeated
pair in this sample.

For the dodge/strike case, Qwen's reported input fell from **5,290 to 2,344 tokens**
(56% fewer). The old offer prompt produced an illegal `form: "simple"` effect;
the final prompt produces the engine's actual effect objects. Captures of the
old requests are in [the earlier evaluation](2026-09-19-llm.md).

| Final batch | Qwen | Gemma |
|---|---:|---:|
| Requests | 6 | 6 |
| Generation schema accepted | 6/6 | 6/6 |
| Engine schema, clamps and power budget accepted | 6/6 | 6/6 |
| Balance accepted at both required tiers | 3/6 | 4/6 |
| Median model request time | 16.464 s | 7.341 s |
| Median completion tokens | 248 | 308 |
| Reasoning tokens, total | 0 | 0 |

Models were `qwen3.8-27b@q3_k_xl` at `<lm-studio-host>:1234` and
`google/gemma-4-12b-qat` at `<lm-studio-host>:1234`. `<lm-studio-host>` stands
for two different LM Studio hosts, one serving Qwen and one serving Gemma; the
final batch ran them concurrently. Each request used temperature 0.7,
`reasoning_effort: "none"`, and a 512-token completion cap. Requests were sequential
on each host; the final batch ran the two hosts concurrently. No weights were
trained and no model/server defaults were changed.

Gemma is the better latency choice on these two machines. Six requests per model
do not establish a general quality ranking, and neither model reliably chooses
balanced strength. Keep the balance gate. Project model defaults remain unchanged;
the Android playtest uses a separate Gemma-backed Oracle process.

## What changed

- Skill invention, evolution, teaching and level-up offers share system/user
  messages and a JSON response schema derived from the engine contract.
- The model supplies exactly `name`, `flavor`, `effects`, `costs`, and
  `decay_class`. IDs, triggers, lineage, provenance and proficiency belong to the
  pipeline.
- Flat simple effects and all three compositional forms remain available.
  Target/operator/value combinations use the engine's clamp table. Conditions
  retain recursive `all`, `any`, and `not`, with typed leaf operands.
- Condition fields come from the context available before resolution. In
  particular, `last_verbs` is a three-element list. Equality compares that whole
  list; membership requires a list of such lists. A single verb string cannot
  masquerade as history.
- Concrete effect examples replace the old descriptive `simple`/`shape` wrappers.
  The prompt encourages distinct skills, explains that the motif already supplies
  the trigger, and requests modest strength changes.
- The client verifies the returned JSON against the requested schema. A backend
  ignoring a constraint cannot silently pass an invalid draft. Invalid or
  truncated answers retain their raw response for provenance and do not trigger
  repeated calls with the same request.
- The schema participates in the prompt hash. Accepted, unedited Gemma base and
  teaching captures now drive offline integration fixtures; the deliberate
  out-of-clamp regression fixture remains explicitly authored.

## Iterations and variety

Luna ran two six-case batches per model: base dodge/strike twice, a held-out
sneak/observe motif twice, an evolution, and a teaching. The root agent completed
the typed-condition revision and final six-case batches after Luna hit a usage
limit. This was prompt/schema iteration, not weight fine-tuning.

1. **Initial schema:** both models stopped generating wrapper objects. Qwen
   passed engine validation on 6/6 and balance on 3/6; Gemma passed engine
   validation on 5/6 and balance on 4/6. Invented condition fields and one numeric
   clamp violation remained.
2. **Condition field enum:** invented field names disappeared, but both models
   compared `last_verbs` with strings or one-element arrays. These conditions were
   inert despite passing the older permissive engine schema. Engine validation
   accepted Qwen 5/6 and Gemma 3/6; balance accepted 2/6 and 1/6, respectively.
   Those balance counts do **not** imply the conditions worked.
3. **Typed conditions and target/operator ranges:** the final batch above passed
   the stronger generation schema and the existing engine validator on 12/12.
   Balance still rejected both Qwen base samples, both evolutions, and one Gemma
   base sample as dominant.

Final repeated base names included Qwen's *Gap-Step Answer* and *Offbeat Footwork*,
and Gemma's *Momentum's Edge* and *Flowing Counter-Step*. Both repeated offer pairs
also differed in name and effects. No reference-name, exact-effect, or text-equality
score was used. Temperature and output vocabulary were not narrowed to make
repeats identical.

## Limits of the mechanics checks

Valid structure does not prove a useful or reachable effect. The existing Godot
interpreter applies simple `verb.*` effects; `resource.*`, `attr.*`, chain, convert
and aura currently remain unapplied. The stat-level balance simulation ignores
compositional forms and does not replay `when` conditions. Some legal verb
parameters are also irrelevant to particular verbs. Consequently, a passing
balance result alone cannot certify gameplay usefulness.

Typed conditions remove the observed type errors, but do not prove that a
condition can occur in actual play. For example, one final Qwen response used
`["dodge", "strike", null]`, a questionable history ordering. Relevance, reachability,
and the unapplied effect forms remain separate engine/evaluation work; these
changes do not claim to solve them or remove the forms from the contract.

## Captures and reproduction

All request prompts, schemas, options, responses, hashes, usage and verdicts are in
[the capture directory](2026-09-19-skill-schema/):

- `*-schema-typed.jsonl`: the actual final revision summarized above, the source
  of the 12/12 engine and 7/12 balance figures.
- `cases-typed.json`: the exact corresponding inputs.

The first two revisions' captures and inputs (`cases.json`, `cases-final.json`,
`*-schema-initial.jsonl`, and `*-schema-final.jsonl`, which held the intermediate
field-enum revision) were removed in #496 as superseded. They remain in git
history at commit `a5b2fa0`. The iteration counts for revisions 1 and 2 under
"Iterations and variety" summarize those removed captures, so only the typed-final
figures are reproducible from this tree.

In the first two (removed) batches, `direct_schema_valid` means the broad
Pydantic engine shape, not the generation schema. The additional `generation_schema_valid` field
records the requested schema result. Historical `conditions_valid` checks only
field names; it does not validate operands or prove reachability. Do not use it as
a gameplay success score. Final `model_seconds` excludes the offline validation
and balance work; historical `seconds` includes that work.

The manual harness is deliberately outside pytest. From the repository root:

```bash
PYTHONPATH=oracle oracle/.venv/bin/python docs/evaluations/2026-09-19-skill-schema/prepare.py
PYTHONPATH=oracle oracle/.venv/bin/python docs/evaluations/2026-09-19-skill-schema/evaluate.py \
  new-gemma-run http://<lm-studio-host>:1234/v1 google/gemma-4-12b-qat cases-current.json
```

Replace `<lm-studio-host>` with the current address of the host serving the model
being run (the Gemma host in this example); LM Studio hosts are on DHCP and move,
so confirm the address before a live run.

`prepare.py` writes `cases-current.json` from the current implementation, and
`evaluate.py` takes the cases file as a required fourth argument
(`cases-typed.json` replays the exact final-revision inputs). The runner writes a
new capture label and refuses to overwrite an existing capture. Each run
makes six live requests. Automated tests use recorded responses only.

Final offline verification: **4,323 tests passed**, **96.79% coverage**; Ruff,
format checking and strict mypy passed. Alembic has one head, `d91c4a70e8b2`.
