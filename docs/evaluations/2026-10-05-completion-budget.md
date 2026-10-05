# Completion-budget re-measure on widened skill prompts — 2026-10-05

## Result

**Outcome H1: raise the skill cap from 512 to 768 tokens.** One of nine in-scope
calls was truncated at 512 (T = 1, case B-2, the five-kept-skills evolution
prompt). Re-run once at 1024, the same prompt finished `stop` at 390 tokens.
R, the larger of the in-scope maximum (M = 512, the truncated row itself) and
the re-run maximum (390), is 512. The smallest of {768, 1024} that is at least
1.5 x R is **768**. The latency guard holds: 768 tokens at the slowest observed
rate (10.645 tokens/s) is 72.1 s, under 300 s. The retry route (H2) is
therefore not taken, and no retry is added.

The numbers above are measurement results under a rule fixed before any call
was made, not an operator decision. This PR ships the cap change in
`oracle/isekai_oracle/invention/client.py` and rewords D-SCHEMA's "512 tokens
for a skill" to 768; the operator's merge is the confirmation of that contract
edit.

| In-scope calls (A, B, C) | Value |
|---|---:|
| Completed (transport) | 9/9 |
| Truncated at 512 (T) | 1 (B-2) |
| Largest completion (M) | 512 (the truncated row) |
| Largest completion that finished `stop` | 497 (C-3) |
| Truncated cases re-run at 1024 that finished `stop` | 1/1 (390 tokens) |
| R | 512 |
| New cap | 768 |
| Slowest tokens/s, any call | 10.645 (B-1) |
| New cap at that rate | 72.1 s |
| Cell-C validity gate (at least 4 effects in 2 of 3) | passed, 3/3 |

The ceiling probe, cell D (eight effects, out of scope by pre-registration),
truncated at 512 on 3/3 calls. It does not drive the decision, but it shows the
new cap is not a ceiling for every reply the grammar admits: see
[What cell D shows](#what-cell-d-shows).

## The question, and what the premise turned out to be

#495 asked whether the 512-token skill cap still holds once RFC 0011 widens the
schema, and, if not, whether to raise it or add a larger-budget retry.

RFC 0011 ([0011](../rfcs/0011-what-the-dead-let-you-carry.md)) changes the death
payload: `kept_skill` becomes `kept_skills`, at most five. It does not touch the
invention schema, the Effect grammar or the prompt builder. One invention reply
is still exactly one skill. What can lengthen a reply is the grammar itself:
`Skill.effects` has no maximum, condition nesting is unbounded, and the only
brake is the prompt's "Prefer a focused combination." So "widened" was defined
concretely, in two ways, before any call: input widening (RFC 0011's five kept
skills and a large evolution parent reaching the prompt, cell B), and output
widening (an appended instruction asking for more effects and nested
conditions, cells C and D). `build_prompt` was not edited, so no recorded
fixture was re-keyed.

## Decision rule (pre-registered, quoted from the approved plan)

> **Sample.** 12 calls: 4 cells of 3. [...] A diagnostic, not a benchmark. If no
> truncation is seen in 9 in-scope calls, the rule-of-three 95% upper bound on
> the truncation rate is about 28%.
>
> **In-scope cells are A, B and C (n=9).** D shows where the cap bites and
> estimates tokens per effect; it does not trigger a code change by itself.
>
> **Validity gate.** Widening counts only if achieved effects are at least 4 in
> at least 2 of 3 cell-C calls. [...] if T = 0, the outcome is INCONCLUSIVE [...];
> if T >= 1, a truncation in cell A or B stands on its own evidence [...].
>
> **Quantities.** T = number of in-scope calls that are truncated. A call is
> truncated when `finish_reason == length` OR `completion_tokens >=` the
> request's `max_tokens`. M = maximum in-scope `completion_tokens`.
>
> - **H0, cap holds.** T = 0 and M <= 384 (75% of 512). [...]
> - **H1, raise the cap.** T = 0 and 384 < M < 512, or T >= 1 and every
>   truncated case, re-run once at max_tokens 1024 [...], finishes `stop`. R =
>   larger of M and the maximum re-run completion tokens [...]. New
>   `SKILL_MODEL_OPTIONS["max_tokens"]` = smallest of {768, 1024} that is >= 1.5
>   x R; valid only if R <= 682. Latency guard: new cap / slowest observed
>   tokens per second must be <= 300 s; if it fails, go to H2. [...]
> - **H2, larger-budget retry.** R > 682 [...] or the latency guard fails. [...]
> - **H3, degenerate.** Any 1024 re-run still ends `length`, or the reply is a
>   repetition loop. [...]
> - **INCONCLUSIVE.** The validity gate failed and T = 0. [...]
> - **Insufficient.** Fewer than 9 in-scope calls completed (timeouts).
>   **Overrides every H-outcome** [...].

The rule was applied mechanically by `capture.py --decide` over
`capture.jsonl`; its output, verbatim:

```json
{
  "in_scope_completed": 9,
  "T": 1,
  "truncated_cases": ["B-2"],
  "M": 512,
  "cell_c_widened_calls": 3,
  "validity_gate": true,
  "slowest_tokens_per_second": 10.645,
  "stop_at_cap_rows": [],
  "R": 512,
  "h1_cap": 768,
  "h1_cap_latency_s": 72.1,
  "outcome": "H1"
}
```

H3's second clause (a repetition loop) is not mechanical; the truncated B-2
reply was read by hand. It is not a loop: it reproduces the parent's five
effects with grown values, in order, and was cut off inside `flavor`, after
the last effect had closed. Every truncated cell-D reply was likewise
well-formed JSON in progress, not repetition.

## Cells

All four cells use `qwen3.8-27b@q3_k_xl`, temperature 0.7, and
`SKILL_MODEL_OPTIONS` as the request options (`max_tokens: 512`,
`reasoning_effort: "none"`), with the prompt's own strict `json_schema`
response format (`skill_draft`). Attribute profile and world flavor are the
test helpers' pinned defaults (`make_prompt_input`, `WORLD_FLAVOR`).

- **A, control.** `build_prompt(make_prompt_input(motif_id="dodge_then_strike"))`,
  unchanged. Prompt hash `eb15d87e24de8510`, 2,227 prompt tokens.
- **B, five kept.** An evolution prompt through the unchanged builder, motif
  `dodge_then_strike`. `existing_skills` holds five skills (the parent plus
  four others, each with a name and a one-sentence flavor; the prompt shows
  only those two fields of an existing skill), and `parent` is a
  skill with five effects: three conditional simple effects (a leaf `hp_pct`
  test, an `all` of two leaves, and an `any` of a `last_verbs` equality and a
  `not`), a chain and a conditional aura. Its lineage is one ancestor, so the
  child's lineage depth is 2. Prompt hash `c8d53b7d1e062bd4`, 3,128 prompt
  tokens. The exact skills are `_five_kept()` in `capture.py`.
- **C, widened-4.** `build_prompt(make_prompt_input(motif_id="sneak_observe"))`
  with this section appended to the user message (system message and response
  schema unchanged). Prompt hash `9289d7c4ce929a42`, 2,272 prompt tokens:

  ```text
  ## Evaluation widening (harness only)
  Return exactly 4 effects. At least 2 of them must have a non-null when condition, and at least one of those conditions must use all or any.
  ```

- **D, widened-8 (ceiling probe, not in scope).** The same base with this
  section instead. Prompt hash `27a07f4c162b68dd`, 2,290 prompt tokens:

  ```text
  ## Evaluation widening (harness only)
  Return exactly 8 effects. At least 5 of them must have a non-null when condition. Across those conditions, use at least one not, and at least one any nested inside an all. Include at least one chain, convert or aura effect.
  ```

Calls ran sequentially, round-robin by repeat (A-1, B-1, C-1, D-1, A-2, ...), so
each cell saw the same stretch of server load.

## Deferred premise: the server signals a cap hit

Before `--run`, `capture.py --probe` sent the cell-A prompt with `max_tokens`
overridden to 48. LM Studio returned `finish_reason: "length"` with
`usage.completion_tokens: 48` (prompt 2,227, reasoning 0), and
`LiveModelClient` raised `ModelOutputError` carrying the 119-character partial
reply. The premise held, so T and M could be read off `finish_reason` and
`usage`. No row in the capture finished `stop` at its cap (`stop_at_cap_rows`
is empty), so the "or `completion_tokens >=` the cap" clause never fired on its
own.

## Per-call results

`seconds` is the wall clock of the whole request, prompt processing included,
so tokens/s is a conservative completion rate. "Engine" is the ordinary
validator (schema, clamps, power budget); "Balance" is both required tiers.

| Case | Phase | finish | prompt tok | completion tok | cap | seconds | tok/s | effects | conditional | depth | Gen. schema | Engine | Balance |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---|---|
| A-1 | capture | stop | 2227 | 249 | 512 | 18.680 | 13.330 | 2 | 1 | 2 | yes | yes | no |
| A-2 | capture | stop | 2227 | 290 | 512 | 23.016 | 12.600 | 3 | 1 | 1 | yes | yes | no |
| A-3 | capture | stop | 2227 | 274 | 512 | 23.594 | 11.613 | 2 | 1 | 2 | yes | yes | no |
| B-1 | capture | stop | 3128 | 277 | 512 | 26.020 | 10.645 | 3 | 1 | 1 | yes | yes | yes |
| B-2 | capture | **length** | 3128 | 512 | 512 | 37.714 | 13.576 | — | — | — | no | — | — |
| B-3 | capture | stop | 3128 | 485 | 512 | 40.644 | 11.933 | 6 | 3 | 1 | yes | yes (scaled 0.61) | yes |
| C-1 | capture | stop | 2272 | 418 | 512 | 31.302 | 13.354 | 4 | 2 | 2 | yes | yes | yes |
| C-2 | capture | stop | 2272 | 496 | 512 | 37.542 | 13.212 | 4 | 3 | 2 | yes | yes | yes |
| C-3 | capture | stop | 2272 | 497 | 512 | 38.018 | 13.073 | 4 | 3 | 2 | yes | yes | yes |
| D-1 | capture | **length** | 2290 | 512 | 512 | 36.313 | 14.099 | — | — | — | no | — | — |
| D-2 | capture | **length** | 2290 | 512 | 512 | 36.049 | 14.203 | — | — | — | no | — | — |
| D-3 | capture | **length** | 2290 | 512 | 512 | 35.884 | 14.268 | — | — | — | no | — | — |
| B-2 | rerun-1024 | stop | 3128 | 390 | 1024 | 33.110 | 11.779 | 4 | 3 | 1 | yes | yes | no |

"Conditional" counts effects with a non-null `when`; "depth" is the deepest
condition tree (a leaf is 1, each `all`/`any`/`not` adds 1). The B-2 re-run is a
fresh sample of the same prompt at temperature 0.7, not a continuation of the
truncated reply.

Every reply, truncated or not, is two-space-indented JSON: the server's
constrained decoding spends part of every budget on layout whitespace. That
share was not measured here.

## What cell D shows

Cell D asked for eight effects with five conditional. All three replies hit 512
mid-effect: D-1 had closed seven effects, D-2 and D-3 four, because their
conditions were deeper (`all` holding an `any` holding a `last_verbs`
membership list). Cell C's 4-effect replies took 418-497 tokens. Together they
put one effect at roughly 70-120 tokens in this indented form, depending on its
condition, so an 8-effect reply of D's shape would need roughly 600-1,000
tokens. This is an estimate from partial replies, not a measured length. **The new 768 cap
is sized to the in-scope prompts, not to every reply the grammar admits.** A D
reply would still truncate at 768 some of the time, would be kept raw as
provenance, and would end its call with no retry, exactly as a 512 truncation
does today. If the prompt ever asks for many conditional effects, this needs
measuring again.

## Rubric

Each layer below is reported on its own; no lower-layer pass is promoted
([evaluation rubric](README.md)).

1. **Transport.** 13/13 requests completed (12 captures plus one re-run), none
   timed out, with model, options, finish reason and usage recorded per row.
   Four ended `length` (B-2 and D-1..3); nine ended `stop`. Zero reasoning
   tokens throughout. Request time 18.7-40.6 s; the slowest was B-3, 40.6 s for
   485 tokens.
2. **Generation schema.** All nine `stop` replies validate against the schema
   they were sent with. The four truncated replies are not JSON and count as
   failures at this layer.
3. **Engine contract.** All nine `stop` replies pass the ordinary validator
   (schema, clamps, power budget). B-3's six effects overspent the budget and
   were scaled to 0.61 rather than refused (D-BUDGET). Schema-valid is not
   engine-valid; here both held for every complete reply.
4. **Simulation.** Balance accepted 5 of the 9 engine-valid replies at both
   tiers (B-1, B-3, C-1..3); it rejected all three cell-A replies as dominant
   at both tiers, and the B-2 re-run as dominant at the first tier. All five
   acceptances had a win-rate delta of exactly 0.0: the simulation saw no
   change at all, because those replies' effects address targets or forms it
   does not read. The balance simulation applies only simple effects whose
   target it reads, and applies a conditional effect as though its `when` were
   always true; chain, convert and aura are inert to it
   (`balance/stats.py` `apply_effects`). Most of what cells B and C added —
   more conditions, compositional forms — is invisible to this layer, so a
   balance pass here says little about the widened content. Engine-valid is not
   balanced.
5. **Gameplay usefulness.** Not assessed. Re-verified against the game code
   before restating: `game/net/effect_interpreter.gd` folds only
   `verb.<verb>.*` simple effects and evaluates their `when`; `resource.*` and
   `attr.*` targets and the chain, convert and aura forms remain unapplied.
   Balanced is not implemented or reachable.
6. **Dialogue quality.** Not applicable: no dialogue was generated.
7. **Instruction boundary.** Not applicable: no injection probes. The widening
   text is a harness instruction the model was meant to follow, and it did
   (cell C 3/3 at exactly four effects).
8. **Evidence strength.** A diagnostic, not a benchmark. Twelve captures (nine
   in scope) plus one re-run and one probe, on one model and quantisation
   (`qwen3.8-27b@q3_k_xl`) on one LM Studio host (`<lm-studio-host>`), which is
   on DHCP and listed 14 models; whether a second model was loaded during the
   run, and so shared the GPU, was not controlled. One
   truncation in nine in-scope calls is a rate estimate of 11%, with a 95%
   Clopper-Pearson interval of 0.3% to 48%: the sample shows the tail exists on
   input-widened prompts, not how often it occurs in play. Cell C's replies
   (418-497 tokens) sat within 15 tokens of the old cap, so the 768 cap's
   headroom is set by R = 512, which is a lower bound on B-2's natural length.

## Both options, and why H1

Raising the cap (H1) is one constant and one contract number. A larger-budget
retry (H2) would change D-SCHEMA's "no retry" clause, add a second POST inside
`LiveModelClient.complete`, and double a runaway reply's worst-case latency. The
rule picks the smallest change the evidence supports: R = 512 sits under 682, so
768 gives the required 1.5x headroom, and the latency guard passes with a wide
margin (72.1 s against 300 s). The retry is declined with that evidence, not
deferred.

What changes in behaviour: a skill call may now spend up to 768 completion
tokens. At the slowest rate observed here that is about 72 s; production's
per-call timeout stays at 300 s. A reply that still truncates at 768 is handled
exactly as before: kept raw as provenance, the call ends, and the job fails
with no retry.

Not covered by this measurement: `MINING_MODEL_OPTIONS` keeps its own 512 cap,
whose docstring says it is "``SKILL_MODEL_OPTIONS``'s"; after this change that
sentence describes a figure that has drifted. The root `README.md` still says
"a 512-token completion budget". Both are left for the separate cleanup ticket
the operator asked for.

## D-SCHEMA rewording shipped with this report

D-SCHEMA's "(512 tokens for a skill)" now reads "(768 tokens for a skill)", and
the entry ends:

> Reworded by [the 2026-10-05 completion-budget evaluation](docs/evaluations/2026-10-05-completion-budget.md)
> (#495): the skill completion cap is 768 tokens (1.5 x 512), not 512, because
> a five-kept-skills evolution prompt truncated at 512 in 1 of 9 in-scope calls
> and its 1024-token re-run finished at 390 tokens.

The "no retry" sentence is unchanged and still true: a truncated reply is not
asked again at the same budget.

## Captures and reproduction

[The capture directory](2026-10-05-completion-budget/) holds `capture.py` (the
harness) and `capture.jsonl` (12 capture rows and 1 re-run row: prompt hash,
model, options, finish reason, usage, timing, the reply or partial reply, and
every rubric verdict). `base_url` is written as `<lm-studio-host>` in every row,
and every string was scrubbed of IPv4-shaped tokens. The prompts are not stored
in the rows; `--dry-run` rebuilds them from the current code and prints their
hashes, which must match the hashes above. The harness's `progress.log` is a
local run log and is not committed.

From the repository root, with the address supplied at run time only:

```bash
export ORACLE_MODEL_BASE_URL=http://<lm-studio-host>:1234/v1
C=docs/evaluations/2026-10-05-completion-budget/capture.py
PYTHONPATH=oracle oracle/.venv/bin/python $C --check
PYTHONPATH=oracle oracle/.venv/bin/python $C --probe
PYTHONPATH=oracle oracle/.venv/bin/python $C --run --max-calls 4    # repeat until 0 remaining
PYTHONPATH=oracle oracle/.venv/bin/python $C --rerun-truncated
PYTHONPATH=oracle oracle/.venv/bin/python $C --decide
```

`--run` and `--rerun-truncated` append to `capture.jsonl` and skip cases
already captured, so a fresh measurement starts from an empty directory or a new
capture file. No test, CI job or gate runs this script (D-LLM); the oracle tests
pin the new cap on a recorded reply from this capture.

Final offline verification after the cap change: **5,087 oracle tests passed**,
**96.80% coverage**; Ruff, format checking and strict mypy passed, as did Ruff
and strict mypy run directly on `capture.py`. `scripts/ci-local.sh` passed all
four jobs (oracle, viewer, scripts, game; 1,399 gdUnit4 cases).
