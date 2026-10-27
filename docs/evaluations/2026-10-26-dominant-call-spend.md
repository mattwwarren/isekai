# Spending model slots on balance_dominant calls: four candidates, measured (#862) — 2026-10-26

Most invention calls end `balance_dominant`, and every one of them spends a
model call and one of the two shared model slots. This report measures four
ways to stop spending slots on those calls, with the balance gate held fixed,
and gives for each the share of calls saved and the share of grants lost, with
sample sizes. It recommends one candidate or none. It decides nothing: it adds
no `D-*` id and changes none, and a decision it suggests is proposed to the
operator, not recorded here.

The evidence is
[`2026-10-26-dominant-call-spend/results.json`](2026-10-26-dominant-call-spend/results.json),
generated from the committed E1 sweep rows by
`oracle/isekai_oracle/invention/evaluation_spend.py`. Every figure below is
copied from that file.

## Question and scope

The question (#862): how can the oracle stop spending slots on calls that
nearly always end `balance_dominant`, without weakening the balance gate? The
four candidates, none chosen in advance:

1. Steer the invention prompt with the verdict the gate gave earlier.
2. Retry once with the gate's own delta as feedback, against a retry cost.
3. Draw fewer candidates per offer when the last few were rejected.
4. Skip a motif whose last N attempts were all dominant.

Held fixed: D-BUDGET, D-SIM and D-LLM, the `balance_dominant` verdict, the
budget scale and `ISEKAI_BALANCE_GATE`. Relaxing the verdict, changing the
scale and turning `record` on are out of scope.

The ticket's playtest figures are quoted as observed and are not reproducible
from this branch: of the 36 invention jobs that finished in the 12 minutes
after a death in the 2026-10-26 live demo, 28 were rejected (27
`balance_dominant`, 1 `balance_harmful`) and 8 granted, and of the player's
own jobs 7 were rejected and 3 granted. The E1 report's play export, also not
committed, had 240 of 269 verdicts `balance_dominant` under `record`.

## Where the numbers come from

From `oracle/`:

```
uv run python -m isekai_oracle.invention.evaluation_spend \
  --rows baseline=../docs/evaluations/2026-10-25-typed-traded-conditioned-skills/baseline-rows.jsonl \
  --rows typed=../docs/evaluations/2026-10-25-typed-traded-conditioned-skills/typed-rows.jsonl \
  --rows shape=../docs/evaluations/2026-10-25-typed-traded-conditioned-skills/shape-rows.jsonl \
  --rows offer=../docs/evaluations/2026-10-25-typed-traded-conditioned-skills/offer-rows.jsonl \
  --out ../docs/evaluations/2026-10-26-dominant-call-spend/results.json
```

`test_spend_artifacts.py` reruns this command and requires its output to equal
the committed `results.json`, so neither the rows nor the results can move
without the test failing. No row was copied; the E1 evidence directory is the
input.

- Sample: the four committed, scrubbed E1 sweep arms of the
  [E1 report](2026-10-25-typed-traded-conditioned-skills.md), the only
  committed per-call rows that carry balance verdicts: baseline 100 calls,
  typed 50, shape 50, offer 30 (10 menus of 3 candidates), 230 in all. Every
  row is engine-accepted, and every arm's rows are already in `recorded_at`
  order (`arms.<arm>.ordering` is `as_recorded`).
- Not reproducible here: the play export behind the 240/269 figure and the
  live-demo job list behind the 36 jobs. Neither is committed (a play export
  carries play-time model output). The module reads a play export too
  (`created_at` when there is no `recorded_at`, final attempts only, an
  unjudged verdict counted `not_recorded`), so an operator can run it on one.
- Any stratum under 30 rows is a diagnostic reading, as in the E1 report
  (`evaluation_report.DIAGNOSTIC_SAMPLE_N`); `results.json` marks every such
  block `diagnostic: true` and the printed figures end in `(diagnostic)`.
  Every grants-lost denominator on the typed (17), shape (17) and offer (11)
  arms is under 30.

## Conditions

From the E1 report, which ran the sweeps:

- Model `qwen3.8-27b` (Q3_K_XL), LM Studio at `<lm-studio-host>`,
  temperature 0.7, `max_tokens` 768, one attempt per call, no retry.
- Rows recorded 2026-10-26 01:04 to 02:37 UTC, arms in the order baseline,
  typed, shape, offer.
- Flags: typed `ISEKAI_TYPED_EFFECTS=true`, shape `ISEKAI_SHAPE_EFFECTS=true`,
  baseline and offer neither.
- One actor, difficulty tier 1 on every row, no lineage, the 10 shipped motifs
  (10 calls per motif on baseline, 5 on typed and shape; the offer arm draws 9
  of them into its menus). Every row's `balance_tiers` carries two tiers.

## Why dominant, even with the budget

The ticket asks why a skill is still dominant when the budget already scales
an overrun. From `results.json["profile"]`, over each arm's dominant rows:

- The budget never bit. `engine_scaled_by` is 1.0 on 92 of the 93 dominant
  rows: baseline 40/41 [0.874, 0.996]; typed 20/20 [0.839, 1.000]
  (diagnostic); shape 20/20 [0.839, 1.000] (diagnostic); offer 12/12 [0.758,
  1.000] (diagnostic).
- Dominant skills sit far under the cap. The median of
  `engine_power_total / engine_budget` is 0.150 on baseline, 0.158 typed,
  0.151 shape and 0.140 offer: about a seventh of the budget.
- The win-rate gap is large, not marginal. The median `balance_delta` (skill
  minus baseline win rate, from the tier that judged the skill more severely) is 0.603 on baseline (quartiles
  0.573 and 0.626), 0.601 typed, 0.596 shape and 0.615 offer, against an
  accepted band of -0.02 to 0.15.
- Saturation is not the general case. The skill's win rate at the harsher tier
  (the tier with the lower baseline win rate) is 0.9 or more on 17/41 [0.278,
  0.566] baseline dominant rows; typed 9/20, shape 10/20, offer 4/12, all
  diagnostic. The plan had read the dominant rows as saturated; the generated
  profile says fewer than half are.
- Baseline dominance is close to motif-determined:
  `crowd_intimidate`, `dodge_then_strike`, `observe_then_intimidate` and
  `parry_then_strike` are each dominant on 10 of 10 calls and granted on none;
  the 41st dominant call is one of 10 on `observe_then_persuade`. A fifth
  motif, `dodge_burst`, is never granted either: its 10 calls are all
  `balance_harmful`.

So the budget prices power, and these skills are dominant at a seventh of it:
the budget is not the lever that would stop them. Changing the scale is out
of scope; this is reported only to answer the ticket's question.

## Calls saved and grants lost, per candidate

Definitions, for every candidate:

- A grant is a row with `engine_accepted` and `balance_accepted` true, the set
  the `enforce` gate grants. It is a balanced-layer result, never a player
  pick and never implemented or reachable; a call is not a grant.
- Calls saved is the candidate's own share of spend avoided: for skipping a
  motif, skipped calls over the arm's calls; for fewer candidates, candidates
  dropped over candidates drawn; for a retry, minus the retries added over the
  arm's calls.
- Grants lost is grants the policy would not have made over the arm's grants
  (for fewer candidates, deliverable candidates lost over the arm's
  deliverable candidates).
- Each figure is printed as numerator/denominator with its Wilson 95%
  interval where the numerator is a count. Section "Recommendation" prints
  every one.

### 4. Skip a motif after N straight dominant verdicts

The rule, pinned in the module and its tests: state is per `motif_id`. A run
counts the dominant verdicts among the calls actually made on the motif.
Once the run reaches N, each later call is skip-eligible and is skipped. Only
a grant resets the run; a harmful, engine-rejected, unparsed, unrecorded or
no-reply call holds it; a skipped call changes neither. The probe variant
(`n3_probe5`) makes every fifth skip-eligible call as a probe, and a probe
that grants resets the run. A skipped call's recorded verdict is what is
counted as saved, so a skipped grant is a grant lost. State starts empty in
each arm.

- Baseline: N=2 saves 32/100 calls, N=3 28/100, N=5 20/100, and N=3 with a
  probe every fifth eligible call 24/100. Grants lost is 0/38 [0.000, 0.092]
  for all four. Every skipped call was a dominant one (`saved_other` is 0 on
  every arm), so calls per grant falls from 2.63 to 1.79 at N=2.
- Typed and shape: 12/50 at N=2, 8/50 at N=3 and with the probe, 0/50 at N=5
  (5 calls per motif can never reach a sixth); 0/17 grants lost, diagnostic.
- Offer: 4/30, 1/30, 0/30, 1/30; 0/11 grants lost, diagnostic. The offer arm
  spreads its calls across 9 motifs, so runs are short.
- The pooled stream (all 230 rows in `recorded_at` order, state carried across
  arms) saves 84/230 at N=2 with 0/83 grants lost. It is not independent of
  the arms and the bar ignores it.

This is near best case. The zero grants lost comes from a sweep where four
motifs are dominant on every call, one actor and one tier. In play the prompt
varies by player, tier and held skills, mined motifs dominate (18 distinct
motifs, 15 of them mined, in the E1 play export), and a motif that is dominant
for one player need not be for another. A skip rule in play would also need a
key that is not `motif_id` alone. The replay treats each recorded call as an
independent draw, so it cannot show what skipping does to later draws.

### 3. Fewer candidates per offer

Measurable on the offer arm only, 10 menus of 3 candidates; the other arms
have no menu and are `n/a (not evaluable)`. With all 3 candidates, 8 of 10
menus have at least one deliverable (enforce-granted) candidate, matching the
E1 report's "2 of 10 exhausted under enforce".

- `static_k2` (the exact mean over the three 2-candidate subsets of each menu)
  saves 10/30 candidates and loses 3.67 of 11 deliverable candidates; menus
  with a deliverable candidate fall from 8/10 to 6.33/10.
- `static_k1` saves 20/30 and loses 7.33/11; menus with a deliverable fall to
  3.67/10.
- `first_k2` and `first_k1` keep the first candidates in recorded order: 6/11
  and 8/11 lost. Sweep batch order is not the production rank order (the menu
  takes the best-ranked motif of each verb first), so the subset mean is the
  primary reading.
- `adaptive_l3_k1` draws one candidate once the last three drawn candidates
  were all non-deliverable: 10/30 saved, 4/11 lost, menus with a deliverable
  candidate 5/10.

Every grants-lost figure here is diagnostic (11 deliverable candidates), and
the mean numerators carry no Wilson interval. A caution the sweep cannot
measure: in the E1 play export 10 of 16 offers were already exhausted under
enforce, so a smaller menu in play has less to lose from and more to lose.
That play figure is quoted, not re-measured.

### 2. Retry once with the gate's delta

The cost is exact: a retry adds one call for every verdict-rejected call
(`balance_dominant` or `balance_harmful`). On baseline that is 62 added calls
over 100, printed as a saving of -62/100; typed -33/50, shape -33/50, offer
-19/30. A retry never removes the first attempt, so grants lost is 0 of the
arm's grants.

A blind retry (the same prompt again, paired with the next unused recorded
call on the same motif) is the lower-bound reference. On baseline it makes 67
jobs from 100 calls (33 retries, 3 rejections left with no later call on the
motif), raising grants per job to 38/67 [0.448, 0.679] from 38/100 per call,
while calls per grant stays 2.63. On an independent stream a blind retry buys
grants per job, never fewer calls per grant. A retry can save slots only
through what the feedback changes, and that is not measurable offline (below).

Ceilings, each an upper bound, not an estimate: ceiling A turns every
verdict-rejected call into a grant (62 more grants on baseline, 100 of 100);
ceiling B turns only those on a motif that granted at least once in the arm
(12 more, 50 of 100), because five baseline motifs never granted.

### 1. Steer the prompt with the earlier verdict

`n/a (not measurable)` on every arm, for both measures; see "Not measurable
offline". The two ceilings above apply to it too (the same calls, no extra
call): at most 62 more grants on baseline under ceiling A, 12 under ceiling B.

## Rubric layers, kept separate

Against the [rubric](README.md): schema-valid is not engine-valid,
engine-valid is not balanced, and balanced is not implemented or reachable.

- Schema-valid 230/230 and engine-valid 230/230 (E1 report): no candidate here
  moves either layer, and no call is lost to them in this sample.
- Balanced: the simulator's verdict at two tiers. A grant in this report is
  this layer and no higher. The E1 report quotes the unmodeled share (a
  verdict that leaned on a condition the simulator cannot measure): 71/100
  engine-valid baseline rows.
- A skipped call's would-be skill is not judged by anything; the replay only
  reads the verdict its recorded twin received.
- implemented-or-reachable is not measured. No skill in this sample was
  granted to a player, and `skills.use_count` is not read.

## Not measurable offline

Steering (candidate 1) and the feedback in a retry (candidate 2) both change
the invention prompt, and so its `prompt_hash`. The recorded client has no
reply for a prompt that was never sent, and no test may call a model (D-LLM),
so their effect on the verdict cannot be measured from recorded rows. What is
given instead: the retry's exact cost, the blind-retry reference, and the two
ceilings, each labelled an upper bound and not an estimate.

What a live arm would need, run by an operator and out of scope here:

- The prompt change itself, behind a default-off flag, following
  [Lore 0002, the prompt register](../lore/0002-the-prompt-register.md): the
  verdict text is instruction, not voice.
- Re-recorded fixtures for the new prompt hash, so recorded mode keeps working.
- A `sweep.py --run` arm with the flag on, N calls per shipped motif (at least
  10, to match the baseline arm), judged and aggregated exactly as E1, and its
  balanced rate per motif compared with the baseline arm's. For the retry, the
  arm would re-ask once on a verdict refusal and record both attempts.

Two standing decisions this would touch, noted here only so a later plan can
propose an entry, with no `D-*` id minted:

- D-SCHEMA says "a validation or balance refusal is never retried"; a feedback
  retry would reverse it (propose entry).
- D-MEMORY says the run's record "is never shown to the invention prompt";
  steering with an earlier verdict would show the prompt something about
  earlier calls, which a plan would need to reconcile with it (propose entry).

## Recommendation

One or none; it decides nothing. The bar comes first, then every raw number,
then the bar applied.

**The bar.** This is the bar this report used (`results.json["bar"]`): a candidate qualifies
only if calls saved is at least 0.10, and the upper Wilson 95% bound on grants
lost is at most 0.10, both read on the baseline arm, and it is not worse on
the typed and shape arms (its grants-lost point estimate there is no higher
than on the baseline arm). A candidate qualifies if any of its variants clears
every clause; the bar picks no variant, and if more than one candidate
qualifies it names none, because it ranks nothing. These thresholds belong to
this report, not to the repo, and the operator may apply another: every
number a different bar needs is printed below. They were fixed before the
results and not tuned.

The sample is the 230 E1 sweep rows (baseline 100, typed 50, shape 50, offer
30). Any figure whose denominator is under 30 is a diagnostic reading and is
marked `(diagnostic)`. Calls saved, then grants lost, per candidate, variant
and arm, as `render_block` prints them:

- `skip_motif` / `n2`:
  - baseline: calls saved 32/100 [0.237, 0.417]; grants lost 0/38 [0.000, 0.092]
  - typed: calls saved 12/50 [0.143, 0.374]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - shape: calls saved 12/50 [0.143, 0.374]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - offer: calls saved 4/30 [0.053, 0.297]; grants lost 0/11 [0.000, 0.259] (diagnostic)
  - pooled (not independent, the bar ignores it): calls saved 84/230 [0.306, 0.429]; grants lost 0/83 [0.000, 0.044]
- `skip_motif` / `n3`:
  - baseline: calls saved 28/100 [0.201, 0.375]; grants lost 0/38 [0.000, 0.092]
  - typed: calls saved 8/50 [0.083, 0.285]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - shape: calls saved 8/50 [0.083, 0.285]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - offer: calls saved 1/30 [0.006, 0.167]; grants lost 0/11 [0.000, 0.259] (diagnostic)
  - pooled (not independent, the bar ignores it): calls saved 80/230 [0.289, 0.411]; grants lost 0/83 [0.000, 0.044]
- `skip_motif` / `n5`:
  - baseline: calls saved 20/100 [0.133, 0.289]; grants lost 0/38 [0.000, 0.092]
  - typed: calls saved 0/50 [0.000, 0.071]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - shape: calls saved 0/50 [0.000, 0.071]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - offer: calls saved 0/30 [0.000, 0.114]; grants lost 0/11 [0.000, 0.259] (diagnostic)
  - pooled (not independent, the bar ignores it): calls saved 72/230 [0.257, 0.376]; grants lost 0/83 [0.000, 0.044]
- `skip_motif` / `n3_probe5`:
  - baseline: calls saved 24/100 [0.167, 0.332]; grants lost 0/38 [0.000, 0.092]
  - typed: calls saved 8/50 [0.083, 0.285]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - shape: calls saved 8/50 [0.083, 0.285]; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - offer: calls saved 1/30 [0.006, 0.167]; grants lost 0/11 [0.000, 0.259] (diagnostic)
  - pooled (not independent, the bar ignores it): calls saved 65/230 [0.228, 0.344]; grants lost 0/83 [0.000, 0.044]
- `fewer_candidates` / `static_k1`:
  - baseline: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - typed: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - shape: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - offer: calls saved 20/30 [0.488, 0.808]; grants lost 7.33/11 (diagnostic)
- `fewer_candidates` / `static_k2`:
  - baseline: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - typed: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - shape: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - offer: calls saved 10/30 [0.192, 0.512]; grants lost 3.67/11 (diagnostic)
- `fewer_candidates` / `first_k1`:
  - baseline: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - typed: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - shape: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - offer: calls saved 20/30 [0.488, 0.808]; grants lost 8/11 [0.434, 0.903] (diagnostic)
- `fewer_candidates` / `first_k2`:
  - baseline: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - typed: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - shape: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - offer: calls saved 10/30 [0.192, 0.512]; grants lost 6/11 [0.280, 0.787] (diagnostic)
- `fewer_candidates` / `adaptive_l3_k1`:
  - baseline: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - typed: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - shape: calls saved n/a (not evaluable); grants lost n/a (not evaluable)
  - offer: calls saved 10/30 [0.192, 0.512]; grants lost 4/11 [0.152, 0.646] (diagnostic)
- `retry` / `blind_retry`:
  - baseline: calls saved -62/100; grants lost 0/38 [0.000, 0.092]
  - typed: calls saved -33/50; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - shape: calls saved -33/50; grants lost 0/17 [0.000, 0.184] (diagnostic)
  - offer: calls saved -19/30; grants lost 0/11 [0.000, 0.259] (diagnostic)
  - pooled (not independent, the bar ignores it): calls saved -147/230; grants lost 0/83 [0.000, 0.044]
- `steer` / `ceilings`:
  - baseline: calls saved n/a (not measurable); grants lost n/a (not measurable)
  - typed: calls saved n/a (not measurable); grants lost n/a (not measurable)
  - shape: calls saved n/a (not measurable); grants lost n/a (not measurable)
  - offer: calls saved n/a (not measurable); grants lost n/a (not measurable)

The bar applied (`results.json["recommendation"]`, computed by `apply_bar`):

- `skip_motif` clears every clause in all four variants. On the baseline arm
  calls saved is 0.32 (`n2`), 0.28 (`n3`), 0.20 (`n5`) and 0.24
  (`n3_probe5`), each at least 0.10; grants lost is 0/38 with an upper bound
  of 0.092, at most 0.10; the typed and shape grants-lost rates are 0, no
  higher than the baseline arm's 0.
- `fewer_candidates` is not evaluable: it has no baseline-arm measurement, so
  no variant can clear the bar, whatever its offer-arm figures.
- `retry` fails the first clause: its baseline calls saved is -0.62.
- `steer` is not evaluable: it is not measurable on any arm.

Outcome under the bar: `skip_motif`. It is the only candidate with a variant
that clears every clause; the bar does not choose among its variants.

Read this with its limits. The skip-motif result is read off a sweep whose
dominance is motif-determined (four motifs dominant on every call), with one
actor and one tier, so it is near best case for this rule. The baseline-arm
clauses rest on 100 calls and 38 grants; every typed, shape and offer
grants-lost figure (17, 17, 11) is diagnostic, so the "not worse" clause is
satisfied by diagnostic readings. In play, where the motif mix, tier and
player vary, the grants a skip rule loses are not measured by anything here.

## What this does not claim

- Nothing here shows a skill is implemented, reachable in play, or useful in
  play; a grant here is a balanced-layer verdict, a simulator-measurable
  result, not gameplay usefulness.
- No model or prompt ranking, and nothing about production invention: the
  sample is four sweep arms of one model at one tier with one actor.
- The replay assumes each recorded call is an independent draw. It does not
  model a policy's own effect on later draws (a skipped motif's next call, a
  smaller menu's ranking, a retry's prompt), and it does not model which
  calls a skip would have freed a slot for.
- Steering and feedback retry are not measured at all; their ceilings are
  upper bounds, not estimates.
- The play figures quoted (the ticket's 36 jobs, the E1 play export's 240 of
  269 and 10 of 16 exhausted offers) are not reproduced from this branch.
- This is evidence for a decision, never the decision. No `D-*` id is added or
  changed.
