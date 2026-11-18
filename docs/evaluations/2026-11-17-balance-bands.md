# Balance bands after the hits-taken channel was removed — 2026-11-17

#1171 removed the hits-taken exhaustion channel from the balance sim
(D-EXHAUST as reworded by #1177). The same change flipped recorded invention
captures from `balance_accepted` to `balance_dominant`, so six tests that
assert a grant had to be flipped to assert a refusal (#1181 was opened to
restore them). This entry reports what the sim change did to the committed
sweep population, what the slow band ceiling now is and why, and what it does
not show. It decides no `D-*` id and changes none. It makes no model call
(D-LLM): every row is a stored reply re-judged by the simulator (D-SIM,
D-BUDGET). The slow ceiling is the operator's decision.

## Question and scope

- Which band edge decides whether the recorded captures are granted again, and
  what does moving it do to the share of engine-valid rows that pass balance?
- The target is that #1171 no longer stops the recorded invention captures from
  being granted. Matching the pre-#1171 pass share was not the target.
- Changed: the slow dominant ceiling, 0.20 to 0.25. Not changed: the fast
  ceiling (0.10), the normal ceiling (0.15), the harmful floor (-0.02, shared by
  every class), `classify`, `ENEMY_BASE_POWER` and every other sim constant, and
  every recorded fixture.

## Evidence strength

- Diagnostic replay, not a benchmark. 234 engine-valid rows from five committed
  row files: the four E1 arms in
  [`2026-10-25-typed-traded-conditioned-skills/`](2026-10-25-typed-traded-conditioned-skills/)
  (baseline 100, typed 50, shape 50, offer 30 rows) and
  [`2026-10-14-invention-sweep/sample-rows.jsonl`](2026-10-14-invention-sweep/sample-rows.jsonl)
  (13 rows, 4 engine-valid). One model (`qwen3.8-27b`), shipped motifs, gate
  tiers 1 and 2, the seeded sim at n = 1000 trials.
- A pass is `balance_accepted` (both tiers accepted) over the engine-valid rows.
  That is the balanced layer of the [rubric](README.md) and nothing above it.

## Where the numbers come from

From `oracle/` of each checkout, once per row file `R` of the five, writing to
a scratch directory outside the repo:

```
uv run python ../docs/evaluations/2026-10-14-invention-sweep/sweep.py --report \
  --rows R --rejudge --rows-out OUT/<arm>-rows.jsonl \
  --aggregate-out OUT/<arm>-aggregate.json --report-out OUT/<arm>-report.md
uv run python -m isekai_oracle.invention.evaluation_traits compare BEFORE AFTER --out X
```

- Before #1171: a detached checkout of `534f543e` (the commit before #1171's
  merge `6ed78c1d`), which is the real pre-change code, not a patched copy.
- At HEAD with the old bands: the branch tip before the `BANDS` edit
  (`c09d8a75`, `check.py` unchanged from main at `cf09e097`).
- At HEAD with the new bands: the branch tip after the `BANDS` edit
  (`4447e989`).
- Pass counts, per-class counts and lifts are read off the `-rows.jsonl` files
  the harness wrote (`engine_accepted`, `balance_accepted`, `balance_dominant`,
  `balance_harmful`, `balance_tiers[].delta`, and the reply's `decay_class`).
  The `compare` output joins rows by position.
- The six captures: the recorded fusion fixture `d66692d0a55b9867` is judged by
  running `test_fusion_prompt.py`'s fusion test body with `check.check_balance`
  wrapped to print each verdict, at `534f543e`, at HEAD with the slow ceiling
  set back to 0.20 in-process, and at HEAD with 0.25. `eed7c30ebd3e3b25` is
  judged at n = 1000 by `check.check_balance` on its recorded effect list
  (slow, motif `dodge_then_strike`, tiers 1 and 2) at HEAD with 0.25; its
  recorded effect list is the fusion fixture's (a chain, a conditioned strike
  mul 1.15 and a dodge add 2.0). Its rerun at the golden's 300 trials is in
  the last section.
- Pre-#1171 reproduction check: the `534f543e` checkout reproduces 116 of 234,
  the pre-#1171 share that the ticket and the plan quote, and the fusion
  fixture is accepted at both tiers there (0.157 and 0.188, below). The
  harness's counts equal the counts of an earlier in-process replay that
  patched `fight._apply_attack` back to the pre-#1171 body.

## Result: the pass share

Engine-valid rows: 234. A pass is `balance_accepted` at both tiers.

- Before #1171 (`534f543e`): 116 of 234 = 49.6%. Dominant 49, harmful 69.
- After #1171, old bands (HEAD, slow 0.20): 132 of 234 = 56.4%. Dominant 49,
  harmful 53.
- After #1171, new bands (HEAD, slow 0.25): 132 of 234 = 56.4%. Dominant 49,
  harmful 53. This equals the plan's expectation of about 132 of 234; there is
  no difference to report.
- By arm, before, old bands, new bands: baseline 53, 60, 60 of 100; typed 25,
  28, 28 of 50; shape 23, 27, 27 of 50; offer 13, 15, 15 of 30; sample 2, 2, 2
  of 4.
- By decay class, passes of engine-valid rows, before / old / new: fast 9 / 9 /
  9 of 25; normal 92 / 105 / 105 of 180; slow 15 / 18 / 18 of 29.
- Dominant by class, before / old / new: fast 0 / 0 / 0; normal 45 / 45 / 45;
  slow 4 / 4 / 4. Harmful: fast 16 / 16 / 16; normal 43 / 30 / 30; slow 10 / 7
  / 7.

The ticket's premise was that the sim change lowered the pass share. On this
population it raised it. The dominant count did not move (49 before and
after). What moved is harmful rows: the sim change shrank negative lifts
(drawback skills), so 16 rows went from `balance_harmful` to
`balance_accepted` (`compare`, before against old bands: 7 baseline, 3 typed,
4 shape and 2 offer rows moved, each harmful to accepted; the 13-row sample
file has 4 comparable rows and none moved). Matching the pre-#1171 share
cannot be met by loosening a ceiling. `compare` of old bands against new bands
reports 0 rows moved in every arm: on this population the slow ceiling does
not change a single verdict.

## The lift distribution is bimodal

The harsher-tier lift (the larger of the two tiers' deltas) of every
engine-valid row at the old bands is at most 0.083 or at least 0.206; no row
lies strictly between.

- Slow class: the rows past the plateau are at 0.323, 0.451, 0.522 and 0.580.
  The slow pass count is flat at 18 for any ceiling from 0.083 to 0.32, so 0.25
  sits in an empty gap of the measured distribution.
- Normal class: four rows at 0.206, 0.207, 0.219 and 0.219. Raising the normal
  ceiling to about 0.22 would add 4 passes. That was not done; the ticket left
  NORMAL at 0.15.
- Before #1171 the corresponding slow rows read 0.332, 0.460, 0.543 and 0.616,
  and the normal rows 0.214, 0.231, 0.237 and 0.237.

## Each band and why

- FAST `(-0.02, 0.10)`: unchanged. No fast row is dominant, before or after.
- NORMAL `(-0.02, 0.15)`: unchanged.
- SLOW `(-0.02, 0.25)`: the ceiling moved from 0.20. The operator chose 0.25.
  It clears the recorded captures' tier-2 lift of 0.215 with margin, and no
  committed row lies between 0.083 and 0.32 for the slow class, so the choice
  does not change which rows pass.
- The harmful floor stays -0.02 for every class. This entry gives no rationale
  for moving it because it was not moved.

## The six captures, before and after

Two captures back the six restored tests: the fusion fixture `d66692d0a55b9867`
(one unit test) and `eed7c30ebd3e3b25` (five integration tests). Both are the
slow class and carry the same effect list. Lift is the sim's win-rate delta at
n = 1000, the grant gate's trial count.

Fusion fixture `d66692d0a55b9867`:

- Before #1171 (`534f543e`, slow 0.20): tier 1 +0.157, tier 2 +0.188, both
  `balance_accepted`.
- After #1171, old bands (slow 0.20): tier 1 +0.180 `balance_accepted`, tier 2
  +0.215 `balance_dominant`. The gate refuses on the harsher tier
  (`balance_dominant/0.2150`).
- After #1171, new bands (slow 0.25): tier 1 +0.180, tier 2 +0.215, both
  `balance_accepted`. The fusion test grants.

`eed7c30ebd3e3b25` at HEAD, n = 1000: tier 1 +0.180, tier 2 +0.215, both
`balance_accepted` under 0.25 (the same lifts as the fusion fixture; the
`534f543e` and old-band runs of it were not printed separately, and the
restored integration tests assert its grant). Its rerun at the golden's 300
trials reads tier 1 0.220 and tier 2 0.257 (below), which is the same capture
at a smaller trial count.

## Option B, considered and declined by the operator

Option B moved the harmful floor from -0.02 to about -0.0025 so the pass share
would land near the pre-#1171 116 of 234. The operator considered it and
declined it. It would refuse skills with any measurable drawback, at an edge of
2.5 trials in 1000 (the sim's resolution), so it would steer a proxy target:
nobody reported a problem with near-neutral skills. It is recorded here as the
measurement that backs the decision, not as a change.

Pass count over the 234 rows with the ceilings held at fast 0.10, normal 0.15,
slow 0.25, as the harmful floor varies:

- floor -0.000: 103 (fast 4, normal 85, slow 14)
- floor -0.001: 113
- floor -0.002: 117
- floor -0.0025: 117 of 234 = 50.0% (fast 8, normal 94, slow 15)
- floor -0.003: 118
- floor -0.005: 120
- floor -0.007: 129
- floor -0.009: 131
- floor -0.011: 132
- floor -0.02 (shipped): 132 (fast 9, normal 105, slow 18)

## `NAMED_MOVES` at the golden's trial count

`test_recorded_verdicts.py` reruns every recorded fixture at `GOLDEN_N` = 300,
not 1000, so its deltas differ from the gate's (eed7 tier 2 reads 0.257 there
and 0.215 in the fusion run). Each pin is re-pinned at its own n from the slow
rerun:

- Returned to their frozen `balance_accepted` and left the set: skill/02
  tier 2 (0.213), eed7 tier 1 (0.220), B-3 capture tier 1 (0.217).
- Still `balance_dominant` and named: eed7 tier 2 (0.257), B-3 capture tier 2
  (0.260). The `effect/*` normal-band rows and the sweep A and B-2 rows stay
  named; their band is unchanged.

## What this does not claim

- Live-play pass rate. The 2026-11-01 report's 9 of 81 live jobs are not
  recoverable and are not re-judged here.
- Anything about other models, other motifs than the shipped ones, or other
  tiers than the gate's 1 and 2.
- That a skill that passes is implemented, reachable or useful: this is the
  balanced layer only. Schema-valid is not engine-valid, engine-valid is not
  balanced, and balanced is not implemented or reachable.
- That 0.25 is the right slow ceiling in any stronger sense. It is the
  operator's call, placed in an empty gap of 234 rows of which 29 are slow
  class and 4 of those slow rows are dominant.
