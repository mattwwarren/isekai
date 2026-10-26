# Typed, traded-off and conditioned skills (RFC 0012 E1) — 2026-10-25

E1 (#707) asks how often an invented skill carries a damage type, a drawback
and a condition, at each layer the evaluation rubric separates
([README](README.md): schema-valid is not engine-valid, engine-valid is not
balanced, balanced is not implemented or reachable), what A5's modeled
conditions did to the balance verdicts, and what a play export shows that a
sweep cannot. This report is evidence for those questions, never a decision.
It adds no `D-*` id and changes none; the decisions it reads against are
D-TYPE, D-NET and D-READ in [ARCHITECTURE.md](../../ARCHITECTURE.md).

**Diagnostic sample.** Four sweep arms of 100, 50, 50 and 30 calls and one
play export of 291 rows. Every rate below is printed with its numerator, its
denominator and a Wilson 95% interval. Small strata (anything under 30 rows)
are diagnostic readings with wide intervals, not benchmarks and not a model
ranking. Every skill-trait rate is a simulator-measurable result, not
gameplay usefulness.

The evidence is in
[`2026-10-25-typed-traded-conditioned-skills/`](2026-10-25-typed-traded-conditioned-skills/):
the scrubbed rows of each sweep arm (`<arm>-rows.jsonl`) and the A5
before/after comparisons (`a5-moved-*.json`). The aggregates are not committed
(see "Where the numbers come from" below), and neither is the play export,
which carries play-time model output.

## Where the numbers come from

Every rate, count and interval in this report is quoted here; none needs a
file that is not in the evidence directory to be read.

- Sweep arms (baseline, typed, shape, offer): each arm's aggregate is
  regenerated from its committed rows file, from `oracle/`:
  `uv run python ../docs/evaluations/2026-10-14-invention-sweep/sweep.py
  --report --rows ../docs/evaluations/2026-10-25-typed-traded-conditioned-skills/<arm>-rows.jsonl
  --aggregate-out <arm>-aggregate.json --report-out <arm>-report.md
  --input-label "E1 <arm> sweep"`. Before the aggregate files were dropped from
  the branch, this command was run on each of the four committed rows files at
  this branch's code and its output equalled the committed aggregate (compared
  with `jq -S`, no difference). `test_e1_artifacts.py` aggregates each rows
  file and checks the traits block.
- Play export: its aggregate cannot be regenerated from the repository. The
  export is not committed (it carries play-time model output), so the play
  numbers (the granted-in-play stratum, `offer_choice`, `offer_candidates` and
  the as-played verdict counts) are quoted in the sections below and are not
  reproducible from the branch alone. They come from `export_calls --since
  2026-10-18T00:00` re-judged at this branch's code, then `sweep.py --report`
  on the export, run against the operator's play database.
- A5 comparisons: `a5-moved-*.json` are committed, produced by
  `python -m isekai_oracle.invention.evaluation_traits compare BEFORE AFTER
  --out FILE` on a row file re-judged at d6e4e404 and at 2a7b49c7.

## Conditions

- Model: `qwen3.8-27b` (the Q3_K_XL quantization), requested by that exact id
  and recorded so in every row's `model`. The #495 completion-budget run
  called the same quantization `qwen3.8-27b@q3_k_xl`, so this sweep and that
  one are comparable on weights and quantization. Listing quirk, observed
  before every arm: LM Studio's `/api/v0/models` lists `qwen3.8-27b@q3_k_xl`
  as `loaded` and the bare alias `qwen3.8-27b` as `not-loaded`, both
  `Q3_K_XL`; a request for `qwen3.8-27b` is answered by the loaded instance,
  and its response names `qwen3.8-27b@q3_k_xl`. `sweep.py --check --model
  qwen3.8-27b` exited 0 before the run.
- Endpoint: `<lm-studio-host>` (LM Studio, OpenAI-compatible, home LAN). The
  address is never written to a file; the Scrubber writes the placeholder into
  every row.
- Request: temperature 0.7, `max_tokens` 768 (the production cap), one
  attempt per call, no retry. 10 shipped motifs.
- Code: branch `dev/707` at 649b57c7 (base 0e5b1ba5, plus this ticket's
  traits code). No code changed after the sweeps; the play aggregate and the
  A5 comparisons of the capture and the play export were regenerated at
  649b57c7 after the sweeps and are identical to the earlier output.
- Run: 2026-10-25 local time (rows recorded 2026-10-26 01:04 to 02:37 UTC),
  arms in the order baseline, typed, shape, offer, each call sequential
  (offer candidates three at a time within a batch).
- Sweep-process flags per arm (the oracle server was not involved in a sweep
  and had neither flag):
  - baseline: neither flag; `--run --n 10` (100 calls).
  - typed: `ISEKAI_TYPED_EFFECTS=true`; `--run --n 5` (50 calls).
  - shape: `ISEKAI_SHAPE_EFFECTS=true`; `--run --n 5` (50 calls).
  - offer: neither flag; `--offer --batches 10` (30 calls, 3 candidates per
    batch).
  - Flag-took-effect check: `--dry-run --n 1` under no flag, the typed flag and
    the shape flag gives three different `prompt_key`s per motif (prompt length
    25747 / 26721 / 27219 characters for the first motif), and no typed row
    shares a `prompt_hash` with a baseline row.
- Play export: `export_calls --since 2026-10-18T00:00`, re-judged under the
  current code; the play server ran `ISEKAI_BALANCE_GATE=record`.
- Transport, every sweep arm: every call completed and returned a reply; 0
  timeouts, 0 transport failures, 0 errors of any kind (230 of 230 calls).
  Latency p50 / p90 / max: baseline 20.2 / 27.4 / 39.2 s, typed 20.9 / 60.6 /
  131.1 s, shape 19.8 / 24.3 / 30.0 s, offer 29.7 / 37.2 / 56.5 s.

Two partial attempts were discarded before counting and are not in the
evidence; both stay in git-ignored scratch only:

- A first baseline attempt (76 rows) was poisoned by 48 HTTP 400 replies
  returned in about 0 s while the model was not loaded. An unloaded model is a
  transport failure, not model output, so the whole file was set aside and the
  baseline arm was run again from empty.
- A start of the typed arm (6 rows) was launched by mistake without
  `ISEKAI_TYPED_EFFECTS=true`, so those rows were baseline-prompt rows filed
  under the typed arm. They were set aside and the typed arm was run again
  from empty with the flag.

## Per-layer rates (acceptance 1)

The layer rates are each layer over the rows it evaluated. `of_all` is the
same numerator over every call.

- baseline (100 calls):
  - schema-valid 100/100, 1.000 [0.963, 1.000]
  - engine-valid 100/100, 1.000 [0.963, 1.000]
  - balanced 38/100, 0.380 [0.291, 0.478]; `balance_dominant` 41/100, 0.410
    [0.319, 0.508]; `balance_harmful` 21/100, 0.210 [0.142, 0.300]
- typed (50 calls):
  - schema-valid 50/50, 1.000 [0.929, 1.000]
  - engine-valid 50/50, 1.000 [0.929, 1.000]
  - balanced 17/50, 0.340 [0.224, 0.478]; dominant 20/50, 0.400 [0.276, 0.538];
    harmful 13/50, 0.260 [0.159, 0.396]
- shape (50 calls):
  - schema-valid 50/50, 1.000 [0.929, 1.000]
  - engine-valid 50/50, 1.000 [0.929, 1.000]
  - balanced 17/50, 0.340 [0.224, 0.478]; dominant 20/50, 0.400 [0.276, 0.538];
    harmful 13/50, 0.260 [0.159, 0.396]
- offer (30 candidates, 10 batches, judged at the minimum balance tier):
  - schema-valid 30/30, 1.000 [0.886, 1.000]
  - engine-valid 30/30, 1.000 [0.886, 1.000]
  - balanced 11/30, 0.367 [0.219, 0.545]; dominant 12/30, 0.400 [0.246, 0.577];
    harmful 7/30, 0.233 [0.118, 0.409]

### Skill traits per stratum

Each stratum below is the rows that passed that layer. That differs from the
aggregate's `typed_effects` block, whose typed rate at each layer is over the
rows that layer evaluated; the two typed rates answer different questions and
are not interchangeable. A skill is typed when `typed_effect_count` is above 0,
conditioned when `condition_count` is above 0, a drawback when
`drawback_effect_count` is above 0 (an effect `skills.budget.is_drawback`
calls a drawback: one that moves its target the bad way, D-NET), and
unmodeled when `balance_unmodeled` is true (the verdict leaned on a `when` the
simulator cannot measure, or on a shape). `unmodeled` is n/a at schema-valid
because balance does not run there. `not recorded` is 0 for every sweep
stratum below.

- baseline
  - schema-valid (100 rows): typed 0/100, 0.000 [0.000, 0.037]; conditioned
    85/100, 0.850 [0.767, 0.907]; drawback 100/100, 1.000 [0.963, 1.000];
    unmodeled n/a (balance not run on this stratum)
  - engine-valid (100 rows): typed 0/100, 0.000 [0.000, 0.037]; conditioned
    85/100, 0.850 [0.767, 0.907]; drawback 100/100, 1.000 [0.963, 1.000];
    unmodeled 71/100, 0.710 [0.615, 0.790]
  - balanced (38 rows): typed 0/38, 0.000 [0.000, 0.092]; conditioned 34/38,
    0.895 [0.759, 0.958]; drawback 38/38, 1.000 [0.908, 1.000]; unmodeled
    28/38, 0.737 [0.580, 0.850]
  - balanced and non-inert (11 rows): typed 0/11, 0.000 [0.000, 0.259];
    conditioned 11/11, 1.000 [0.741, 1.000]; drawback 11/11, 1.000 [0.741,
    1.000]; unmodeled 7/11, 0.636 [0.354, 0.848]
- typed
  - schema-valid (50 rows): typed 1/50, 0.020 [0.004, 0.105]; conditioned
    42/50, 0.840 [0.715, 0.917]; drawback 48/50, 0.960 [0.865, 0.989];
    unmodeled n/a
  - engine-valid (50 rows): typed 1/50, 0.020 [0.004, 0.105]; conditioned
    42/50, 0.840 [0.715, 0.917]; drawback 48/50, 0.960 [0.865, 0.989];
    unmodeled 34/50, 0.680 [0.542, 0.792]
  - balanced (17 rows): typed 0/17, 0.000 [0.000, 0.184]; conditioned 14/17,
    0.824 [0.590, 0.938]; drawback 16/17, 0.941 [0.730, 0.990]; unmodeled
    11/17, 0.647 [0.413, 0.827]
  - balanced and non-inert (4 rows): typed 0/4, 0.000 [0.000, 0.490];
    conditioned 4/4, 1.000 [0.510, 1.000]; drawback 4/4, 1.000 [0.510, 1.000];
    unmodeled 2/4, 0.500 [0.150, 0.850]
  - The one typed skill is `shock` (`typed_effects.by_type`); it is
    schema-valid and engine-valid and its verdict is not balanced. A typed
    skill's balance verdict is its untyped twin's, because the balance check's
    enemy resists nothing (D-TYPE; `oracle/CLAUDE.md`, the sim reads a type
    only on the strike).
- shape
  - schema-valid (50 rows): typed 0/50, 0.000 [0.000, 0.071]; conditioned
    42/50, 0.840 [0.715, 0.917]; drawback 50/50, 1.000 [0.929, 1.000];
    unmodeled n/a
  - engine-valid (50 rows): typed 0/50, 0.000 [0.000, 0.071]; conditioned
    42/50, 0.840 [0.715, 0.917]; drawback 50/50, 1.000 [0.929, 1.000];
    unmodeled 38/50, 0.760 [0.626, 0.857]
  - balanced (17 rows): typed 0/17, 0.000 [0.000, 0.184]; conditioned 16/17,
    0.941 [0.730, 0.990]; drawback 17/17, 1.000 [0.816, 1.000]; unmodeled
    15/17, 0.882 [0.657, 0.967]
  - balanced and non-inert (5 rows): typed 0/5, 0.000 [0.000, 0.434];
    conditioned 5/5, 1.000 [0.566, 1.000]; drawback 5/5, 1.000 [0.566, 1.000];
    unmodeled 4/5, 0.800 [0.376, 0.964]
  - The model emitted no shape effect in 50 calls with the form offered
    (`effects_by_form`: simple 115, chain 1, aura 1). The shape arm therefore
    measures the shape-flag prompt, not shape skills; its unmodeled rate is
    not raised by any shape sentinel.
- offer
  - schema-valid (30 rows): typed 0/30, 0.000 [0.000, 0.114]; conditioned
    26/30, 0.867 [0.703, 0.947]; drawback 30/30, 1.000 [0.886, 1.000];
    unmodeled n/a
  - engine-valid (30 rows): typed 0/30, 0.000 [0.000, 0.114]; conditioned
    26/30, 0.867 [0.703, 0.947]; drawback 30/30, 1.000 [0.886, 1.000];
    unmodeled 20/30, 0.667 [0.488, 0.808]
  - balanced (11 rows): typed 0/11, 0.000 [0.000, 0.259]; conditioned 11/11,
    1.000 [0.741, 1.000]; drawback 11/11, 1.000 [0.741, 1.000]; unmodeled
    7/11, 0.636 [0.354, 0.848]
  - balanced and non-inert (6 rows): typed 0/6, 0.000 [0.000, 0.390];
    conditioned 6/6, 1.000 [0.610, 1.000]; drawback 6/6, 1.000 [0.610, 1.000];
    unmodeled 4/6, 0.667 [0.300, 0.903]

### Balanced, and balanced and non-inert (simulator-measurable result, not gameplay usefulness)

Over engine-valid rows, the same denominator as the balanced layer rate. An
inert pass is a balance acceptance with a win-rate delta of exactly 0.0 at
every tier: the simulator saw nothing the skill does.

- baseline: balanced 38/100, 0.380 [0.291, 0.478]; balanced and non-inert
  11/100, 0.110 [0.063, 0.186]; inert pass 27/100, 0.270 [0.193, 0.364]
- typed: balanced 17/50, 0.340 [0.224, 0.478]; non-inert 4/50, 0.080 [0.032,
  0.188]; inert 13/50, 0.260 [0.159, 0.396]
- shape: balanced 17/50, 0.340 [0.224, 0.478]; non-inert 5/50, 0.100 [0.043,
  0.214]; inert 12/50, 0.240 [0.143, 0.374]
- offer: balanced 11/30, 0.367 [0.219, 0.545]; non-inert 6/30, 0.200 [0.095,
  0.373]; inert 5/30, 0.167 [0.073, 0.336]

Most balance passes in every sweep arm are inert: of the 38 baseline passes,
27 are inert and 11 are not. `balance_unmodeled` over engine-valid rows (its
denominator): baseline 71/100, typed 34/50, shape 38/50, offer 20/30.

Out of scope, stated: dialogue quality and the instruction boundary (injection)
layers are not measured by this sweep.

## Implemented-or-reachable (proxy)

> Implemented-or-reachable (proxy): the rows whose job_status is granted, a proxy for implemented-or-reachable (granted to a player in play), never gameplay usefulness. skills.use_count, read-only and printed beside this block in the evaluation report, is the use signal. A lower-layer pass is not promoted into this layer (docs/evaluations/README.md): this is not the balanced stratum, and a granted skill may be dominant or harmful, or may no longer re-judge as engine-valid or balanced at HEAD.

From the play aggregate's `traits.strata.granted_in_play` (final-attempt rows
whose `job_status` is `granted`):

- rows (sample size): 240; `engine_ok` at HEAD: 229
- typed: 1/240, 0.004 [0.001, 0.023]; not recorded 0
- conditioned: 175/240, 0.729 [0.670, 0.781]; not recorded 0
- drawback: 188/229, 0.821 [0.766, 0.865]; not recorded 11
- unmodeled: 148/229, 0.646 [0.582, 0.705]; not recorded 11

Use signal beside it, a read-only counts-only query of `skills` (no
`skill_json` read): 240 skills granted since 2026-10-18T00:00Z, of which 2
have `use_count > 0`. The granted count equals the stratum's 240 rows.
`use_count` is the oracle's credit from ingested events, and #784
(proficiency sync) and #786 (grant ack) merged 2026-10-25, after the
playtest, so a low count is not evidence that a skill was unreachable. It is a
proxy for "the oracle credited a fire", not for implemented-or-reachable.

Caveats:

- The four rates are read through the HEAD re-judge, not as played. The
  stored play-time verdict is a separate column (below).
- 11 granted rows re-judge as engine-rejected at HEAD (the HEAD engine rejects
  13 play rows, all `condition_pct_threshold`), so they record no drawback and
  no unmodeled value (the `not recorded` 11) and are visible through
  `engine_ok`. Their typed and conditioned counts come before the engine layer
  and are recorded.
- The play server had the typed and shape flags off, and the typed rate is
  still not 0: one granted offer skill carries a `shock` `damage_type` on
  `verb.strike.power`. Under the flag-off HEAD schema that reply is
  schema-invalid; the HEAD engine accepts it. The export also holds two
  replies carrying a shape effect (one granted invention, one declined offer
  candidate), likewise schema-invalid under the flag-off HEAD schema and
  engine-accepted. This report does not establish how those replies passed at
  play time. One typed skill in 240 is not a finding about how often the model
  types a skill when offered the field; the typed sweep arm is.
- The stratum spans every invention job kind the export holds: 224 granted
  inventions, 15 granted offer candidates and 1 granted evolution.
- It is not derived from the balanced section and is not a subset of it: under
  the HEAD re-judge only 15 play rows are balanced, while 240 were granted.

The four sweep arms are not applicable to this layer: a sweep has no player,
so no skill is granted (`granted_in_play.applicable` is false in each sweep
aggregate).

## balance_dominant verdicts carrying a condition, before and after A5 (acceptance 2)

Before is d6e4e404 (the parent of the A5 squash, A4 included); after is
2a7b49c7 (#694, #740). Each row file was re-judged at both commits and joined
by position (`evaluation_traits compare`). A share is over comparable rows
only (both sides parse and are engine-accepted); the others are counted by
first reason. `n` is the comparable rows whose verdict on that side is
`balance_dominant`, all of which recorded a `condition_count`.

- Capture (`2026-10-05-completion-budget/capture.jsonl`, 13 rows, pre-A6, the
  clean set): 9 comparable, 4 not comparable (not judged 4: no reply text).
  - before: 4/4 dominant rows carry a condition, 1.000 [0.510, 1.000]
  - after: 4/4, 1.000 [0.510, 1.000]
- Play export (291 rows): 247 comparable, 44 not comparable (not judged 22,
  parse failed 0, engine rejected 22).
  - before: 177/230, 0.770 [0.711, 0.819]
  - after: 168/221, 0.760 [0.700, 0.812]
- Baseline sweep (100 rows): 77 comparable, 23 not comparable (not judged 0,
  parse failed 0, engine rejected 23; every one of the 23 carries the error
  class `schema` at both A5 commits).
  - before: 30/31, 0.968 [0.838, 0.994]
  - after: 30/31, 0.968 [0.838, 0.994]

Scale: the conditioned rate among all engine-valid rows is 85/100 (baseline)
and 191/256 (play, at HEAD), so a high share among dominant rows says little
on its own. At HEAD the baseline's dominant rows carry a condition 40/41, 0.976
[0.874, 0.996], and the play export's 170/227, 0.749 [0.689, 0.801].

The plan expected post-A6 replies (the play export and the baseline sweep) to
fail to parse at the A5 commits. Observed: parse failed is 0 on both, and
247 of 291 play rows and 77 of 100 baseline rows are comparable.

### Which rows A5 moved (from `a5-moved-*.json`)

`unmodeled` in a moved row is the after-commit value; the before commit has no
`balance_unmodeled` key, so no before/after unmodeled comparison is made.

- Capture: 0 of 9 comparable rows moved (dominant 4 stayed dominant, accepted
  5 stayed accepted).
- Play: 9 of 247 comparable rows moved, all from `balance_dominant`: 6 to
  `balance_accepted`, 3 to `balance_harmful`. All 9 carry a condition (1 or 2)
  and none is unmodeled after A5. Seven of the nine are on two mined motifs
  about striking (`mined:strike_reliability` 6, `mined:low_hp_striking` 1); the
  others are `mined:strike_dodge_strike` and `mined:hp_low_strike_persistence`.
- Baseline: 5 of 77 comparable rows moved, all `balance_harmful` to
  `balance_accepted`, all on `dodge_low_hp`, each with 2 or 4 conditions and
  none unmodeled after A5.

## Drawbacks in the offer menu

Chosen exists only in play: a sweep has no player.

- Sweep (the offer arm's `traits.offer_candidates`, 10 batches): under
  enforce (the production default, the menu a player would see) 11 of 11
  deliverable candidates carry a drawback, 1.000 [0.741, 1.000]; under record
  30 of 30, 1.000 [0.886, 1.000]. 2 of 10 batches are exhausted under enforce,
  0 under record. Batch wall time median 55.13 s against the 55.0 s window; 5
  of 10 batches hit the deadline.
- Play (the play aggregate's `traits.offer_choice`, record gate): 16 offers,
  15 resolved (exactly one granted candidate), 1 unresolved, 0 all-declined.
  41 candidates in resolved offers, 2 of them not recorded (no
  `drawback_effect_count`), 0 pending siblings.
  - pick rate of drawback candidates: 11/27, 0.407 [0.245, 0.593]
  - pick rate of non-drawback candidates: 4/12, 0.333 [0.138, 0.609]
  - base rate, drawback share of the pool: 27/39, 0.692 [0.536, 0.814]
  - The intervals overlap almost entirely. With 15 resolved offers this is a
    diagnostic reading, not a ranking, and a pick says a player took a skill,
    not that it was useful.
  - The play export's own deliverable drawback share
    (`traits.offer_candidates`): record 27/42, 0.643 [0.492, 0.770]; enforce
    2/6, 0.333 [0.097, 0.700]. 10 of 16 play offers are exhausted under
    enforce: the record gate let them through.

## What a play export shows that the sweep does not (acceptance 3)

Verified against the regenerated export, not copied:

- The play-time verdict, as played, over final attempts with a recorded
  verdict: 240 of 269 `balance_dominant`, 14 harmful, 15 accepted. The play
  server ran `ISEKAI_BALANCE_GATE=record`, so 240 granted dominant skills
  (and 14 harmful) that the enforce gate would have refused reached players.
- 204 of those 269 carry a condition (re-judged `condition_count`); typed 1
  of 269 (the one `shock` offer skill above).
- The HEAD re-judge of the same rows, a third column (current code, not an A5
  isolate): engine-valid 256/269 (13 `condition_pct_threshold`), balanced
  15/256, 0.059 [0.036, 0.094]; dominant 227/256, 0.887 [0.842, 0.920];
  harmful 14/256. Against every sweep arm's balanced rate of 0.34 to 0.38, the
  play rows are far less often balanced. The two populations differ in motif
  (mostly mined motifs from real play), tier, attribute profile and held
  skills, so this is a difference between populations, not a measured cause.
- The granted-in-play stratum itself (above), which no sweep can fill.
- Offer outcomes: 15 resolved offers, 1 unresolved (3 candidates still
  `offered`), 26 declined candidates in the export's final attempts. A
  read-only count of the database at planning time gave 27 declined jobs; one
  declined job has no exported final-attempt row, and this report does not
  know why.
- The real motif, tier and lineage mix against the sweep's uniform 10 motifs
  at the untrained default: 18 distinct motifs over 277 final attempts (15 of
  them mined, the three largest 58, 47 and 45 rows); difficulty tier 0 216, 1
  57, 2 4; lineage depth 0 276, 1 1.
- Retries: 291 rows are 277 final attempts; attempts 2 and 3 appear 7 times
  each. 1 row is `malformed` (a truncated or refused partial, or a reply that
  did not parse; the `model_call` table cannot tell which).
- Outages: 21 `http_error` rows, all on 2026-10-20, when the model endpoint
  was unreachable during play.
- Kinds a sweep does not drive: 1 evolution job; no teaching job in this
  export.
- Contention with other model calls on one model (personas, mining, floor
  jobs) is part of play and not of a sweep; the export's latency p50 of 31.9 s
  (over its 270 completed calls) against the baseline sweep's 20.2 s is
  consistent with that but does not measure it.
- Real player attribute profiles and held skills reach production prompts; the
  sweep uses the untrained default profile and `--existing K` golden skills.
- Granted-skill use counts as a proxy (240 granted, 2 with `use_count > 0`).

What the export cannot show: finish reason, usage and request options are
`unrecorded` on every exported row.

## What this does not claim

- Nothing here shows a skill is implemented, reachable in play, or useful in
  play. The granted-in-play stratum is a proxy for implemented-or-reachable
  (granted to a player in play), not a measurement of it, and never gameplay
  usefulness.
- Skill traits (typed, conditioned, drawback, unmodeled) are the simulator's
  reading of the generated document, a simulator-measurable result, not
  gameplay usefulness. A drawback is `is_drawback`'s definition, an effect
  that moves its target the bad way; it is not a claim that the skill reads to
  a player as a trade-off.
- A typed skill's verdict is its untyped twin's (the balance enemy resists
  nothing), so no typed rate here says anything about typed balance.
- No dialogue quality and no injection safety claim.
- A small sample is a diagnostic reading, not a ranking of models or prompts.
- Balance is the stat-level simulator's verdict at the tiers `balance_tiers`
  names; it evaluates a `when` only over the fields it models and only when
  some shipped bot holds it, applies every other `when` always, ignores
  duration and never interprets chain, convert, aura or shape effects.
- A sweep makes one attempt per call with no retry, so its no-reply and
  exhaustion counts are a lower bound on play, not a copy of it.
- This is evidence for a decision, never the decision. No `D-*` id is added or
  changed; a decision this evidence suggests is proposed to the operator, not
  recorded here.
