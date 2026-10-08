# Slot price: what a slot costs in play, synthetic - 2026-10-07

## Result

Pending: this section is written from `simulate.py --run` and `--decide`
output after the rule and method below were fixed.

## Pre-registered rule

The operator decided the discount rule before any number existed. Resolution 6
of the pre-flight resolutions on #549, quoted verbatim:

> 6. **Pre-registered discount rule (operator-decided).** A refilled-floor discount is needed now iff a body can afford slot 4 (price 80) from a farmed floor in 2 or fewer refill cycles. Slots 2 and 3 use the same rule at 1 cycle. A refill cycle is `respawn_after_s` = 300 s (`contract/backlash.py`, marked pending tuning) of the generated roster's kills. The harness reports farmed fires per cycle and cycles per slot. Weighted fires per slot alone cannot make the farm look cheaper than the descent (full HP zeroes the HP term), so the rate is the test. Quote this rule in the report before any number.

This rule is what RFC 0011 decision 5 ("No farm control yet ... Reverses at:
E1's report") waits on. `simulate.py --decide` applies it mechanically to
`results.jsonl`, with these readings fixed before the first `--run`:

- **Cycles per seed.** Cycles to afford a slot on a farm are
  `ceil(raw fires needed / fires per cycle)`: the number of whole refills the
  body has to clear. The fractional value is carried beside it and is not used
  by the verdict.
- **Median over seeds.** Each configuration (farmed floor, N, share, k, slot)
  is summarised by its median over the 8 seeds. With 8 values the median is
  the mean of the two middle values. An `unreached` seed counts as +infinity
  when sorting, and a mean involving +infinity is +infinity, so a configuration
  whose 4th or 5th sorted seed is `unreached` is itself `unreached` (printed as
  `null` with `"status": "unreached"`, since JSON has no infinity).
- **Best case decides.** For each of slots 2, 3 and 4, the minimum median
  cycles over the affordable configurations (both farmed floors, N = 3 and
  N = 5, equal and skewed shares) is compared with that slot's threshold:
  1 cycle for slots 2 and 3, 2 cycles for slot 4. A slot's verdict is
  "discount needed" iff that minimum is at or below its threshold.
  `structurally_unaffordable` and `unreached` cells are never counted as
  affordable.
- **`discount_needed_now`** is the OR of the three per-slot verdicts.
- **Which k binds.** The headline verdict is taken at the primary
  `FIRES_PER_KILL` k = 3. `verdict_flips_with_k` is true iff any per-slot
  verdict, or `discount_needed_now`, at k = 1 or k = 6 differs from its k = 3
  value. If it is true, this report says the price call is conditional on k and
  is not settled here.

Two cites in the rule have moved since it was written; neither changes it.
`respawn_after_s` is now `respawn_after_ticks` (RFC 0009), shipped as
`curves.RESPAWN_AFTER_TICKS_DEFAULT = 300_000` ticks
(`oracle/isekai_oracle/floors/curves.py:83`), which is 300 s at
`TICKS_PER_LEGACY_SECOND = 1000` (`curves.py:87`) and refills a left floor under
D-ASCENT. `contract/backlash.py` keeps the old name only in a docstring. The
300 s cycle is therefore unchanged.

## Method and seeds

Everything in this section was fixed before the first `--run`. The model is
**synthetic, balance-model-level; not evidence about play.** No game, no oracle
service, no database and no model is involved: the harness calls the oracle's
pure domain functions on an in-memory stream it builds itself.

### State, credit and the keep decision

- **Fresh grant state.** Each of the body's N skills starts at
  `use_count = 0.0` and `proficiency = 0.0`, the `GrantedSkill` column defaults
  (`oracle/isekai_oracle/models/skill.py:49-50`). The table class is not
  instantiated.
- **Credit.** Every fire is credited with `fire_credit(event, dormant=False)`
  (`oracle/isekai_oracle/domain/skill_progress.py:138-149`), which is
  `FIRE_CREDIT` (1.0) times `difficulty_weight(event)`
  (`oracle/isekai_oracle/domain/credit.py:180-196`). The fired skill's
  `use_count` grows by that credit and its proficiency becomes
  `skill_proficiency_from_use_count(use_count)`, the same update `credit_fires`
  makes (`oracle/isekai_oracle/services/skill_service.py`). Dormancy is unused:
  a fresh descent has no decayed skill. The curve has a nonzero intercept
  (about 6.3 at `use_count` 0), so a skill's first fire moves it from the
  stored 0.0 to about 6.6 (at a weight of 1.0 to 1.15), or more on a harder
  fire.
- **Weighted and raw fires.** Weighted fires are the sum of `fire_credit` over
  the whole stream up to the fire that affords the slot; raw fires are the
  count of those fires. Both are reported.
- **Keep and afford.** After every fire the body names its top `held + 1`
  skills by proficiency (ties broken by skill id) and the harness calls
  `decide_keep(named, True, held, True, proficiencies)`
  (`oracle/isekai_oracle/domain/skill_keep.py:72`). Naming the highest-
  proficiency skills is the worst case for affordability: they are excluded
  from the discarded sum. "Afford" is `KeepDecision.bought`; `price`,
  `discarded` and `refusal` are read from the returned decision. The harness
  never restates the `>=` rule and never assigns a `SLOT_*` constant.
- **Slots and prices.** Slots 2, 3 and 4 are bought at held = 1, 2 and 3, at
  `slot_price(1..3)` = 20, 40 and 80 (`SLOT_PRICE_BASE` 20.0,
  `SLOT_PRICE_GROWTH` 2.0, `SLOT_MAX` 5, imported read-only). This is the keep
  rule as RFC 0011 (proposed) D-KEEP states it; its `ARCHITECTURE.md` entry is
  pending #550.
- **Discard pools.** The skills a purchase can be paid from are the
  `N - held - 1` held skills that are not named:
  - N = 5: 3 at slot 2, 2 at slot 3, 1 at slot 4, 0 at slot 5.
  - N = 3: 1 at slot 2, 0 at slot 3, no frame at slot 4 or slot 5.

  A pool of 0 means `decide_keep` refuses as `slot_unaffordable` with
  `discarded == 0.0`. A negative pool means no `held + 1` frame exists, so
  `decide_keep` is not called (it would return `slot_mismatch`). Either way the
  cell is reported as `structurally_unaffordable`, never as a number.
- **Slot 5.** Slot 5 (`slot_price(4)` = 160) is outside the acceptance and is
  always `structurally_unaffordable` at N <= 5: held = 4 leaves nothing to
  discard. One row per (N, share) records this, labelled
  `outside_acceptance: true`. A single skill's proficiency also cannot exceed
  `PCT_SCALE` = 100, so slot 5 would need at least two discarded skills
  whatever N is.

### The skill-count model

N = 3 and N = 5 skills held at death, each with two share variants:

- `equal`: every skill gets 1/N of the fires.
- `skewed`: weights proportional to 2^-i, normalised. N = 3 gives 4/7, 2/7,
  1/7; N = 5 gives 16/31, 8/31, 4/31, 2/31, 1/31.

Each skill has its own `motif_id`, and each fire is assigned to exactly one
motif by the motif stream below, so `credit_fires`' "every skill sharing the
fired `motif_id`" is satisfied trivially.

### The fire stream

- **Roster to fires.** For each floor the harness builds
  `generate_layout(floor, seed)` and
  `spawns, _boss = generate_roster(floor, seed, layout)`
  (`oracle/isekai_oracle/floors/roster.py:38`, which returns
  `tuple[list[Spawn], Boss | None]`). For each chamber `Spawn` in roster order,
  each of its `count` hostiles yields `FIRES_PER_KILL` fires. The checkpoint
  room is left empty by the roster and contributes no kills. Each fire is
  `make_event(id=..., ctx=make_ctx(hp_pct=..., enemies_in_range=...,
  telegraph_tier=spawn.telegraph_tier, floor=floor))` from
  `oracle/isekai_oracle/tests/helpers/events.py`. The helper's default event
  has a target, so the idle short-circuit in `difficulty_weight` is never
  taken. Event ids are passed explicitly and never written to a row.
- **`FIRES_PER_KILL`** (k) is 3, with sensitivity k in {1, 3, 6}. It is an
  invented tuning parameter: nothing measures it yet.
- **Ordinary descent.** Floors 1 to 5, continued to floor 9 only while some
  slot is still unbought; floor 10 is a boss floor and the stream stops before
  it. `hp_pct ~ Uniform(30, 100)`, rounded to one decimal;
  `enemies_in_range ~ Uniform{1 .. spawn.count + 1}`; `telegraph_tier` from the
  generated `Spawn`. Floor 0 is excluded (the pre-flight resolution names
  floors 1-5).
- **Farmed floor.** Floor 1 and floor 2, farmed separately. `hp_pct = 100.0`,
  `enemies_in_range = 1`, `telegraph_tier` from the roster (0 on both). Each
  fire therefore weighs 1 + 0.15 x 1 = 1.15. The farm replays its floor's
  roster every cycle until every slot is bought or the horizon is reached.
- **Refill cycle.** A cycle is one clearing of the farmed floor's roster:
  kills per cycle are `sum(spawn.count)` over its chamber spawns, read from the
  generated roster and not hard-coded (`--verify` asserts 7 on floor 1 and 8
  on floor 2 for every seed). Fires per cycle are kills x k. A cycle is
  credited as 300 s, `RESPAWN_AFTER_TICKS_DEFAULT / TICKS_PER_LEGACY_SECOND`.
  As an upper bound on the rate, a body acting every turn of a cycle would act
  `300_000 / BASE_INTERVAL_TICKS` (700) = about 428 times in it.

### Seeds and random streams

World seeds: **101, 102, 103, 104, 105, 106, 107, 108**. Each seed feeds
`generate_layout` and `generate_roster`, and two families of streams from
`isekai_oracle.floors.keyed_rng.keyed_random(seed, floor, kind, entity_id)`
(`oracle/isekai_oracle/floors/keyed_rng.py:22`), one stream per
(seed, floor, kind, entity id), consumed in fire order:

- `kind = "ctx"`, `entity_id` = the scenario (`descent`): draws `hp_pct` and
  then `enemies_in_range` for each descent fire. It does not depend on N or
  share, so every skill-count configuration sees the same contexts.
- `kind = "motif"`, `entity_id = "<scenario>:<N>:<share>"`: assigns each fire to
  one motif with the share weights above.

No other randomness is used.

### Horizon and statuses

- **Horizon.** `MAX_TOTAL_FIRES = 10_000` raw fires per stream. A scan stops at
  the first afford of every pending slot, at the end of the descent (after
  floor 9), or at the horizon, whichever comes first, so every scan terminates
  by construction. The verdict looks at no more than 2 cycles, so the horizon
  cannot change it.
- **`affordable`.** `afford_index` is the 1-based index of the first fire at
  which `decide_keep` buys; `raw_fires` and `fires_scanned` equal it;
  `weighted_fires` is the sum of `fire_credit` over those fires.
- **`unreached`.** The slot was still unbought when the scan stopped.
  `afford_index`, `raw_fires` and `weighted_fires` are null. A farm row stopped
  by the horizon has `fires_scanned == MAX_TOTAL_FIRES` and
  `unreached_reason: "horizon"`. A descent row cannot reach the horizon (floors
  1 to 9 hold far fewer fires), so the harness does not invent fires past floor
  9: such a row has `fires_scanned` equal to the descent's total fires and
  `unreached_reason: "descent_exhausted"`.
- **`structurally_unaffordable`.** No scan runs: `afford_index`, `raw_fires`,
  `weighted_fires` and `fires_scanned` are null.

### The unlock proxy

RFC 0011 (proposed) D-KEEP lets a body buy a slot only "once the body has
bested floor five's bravest (D-BRAVEST)"; RFC 0011's proposed D-BRAVEST wording
adds that besting floor five's bravest "also unlocks buying slots for that
body". The standing `ARCHITECTURE.md` D-BRAVEST entry still lists slot-buying
as open, so both quotes are RFC 0011's. The bravest is not in the generated
roster, so the unlock cannot be simulated: the harness calls `decide_keep`
with `unlocked=True` and credit accrues from floor 1. Each descent row carries
two proxy bounds, computed from the full floors 1-5 stream of that (seed, k)
whatever fire the afford scan stopped at:

- `fire_floor5_first_reached`: the index of the first fire on floor 5. An
  early bound: the bravest cannot be bested before floor 5 is reached.
- `fire_floor5_end`: the index of the last fire on floor 5 ("end of floor 5").
- `purchasable_early = max(fire_floor5_first_reached, afford_index)` and
  `purchasable_end = max(fire_floor5_end, afford_index)`, null when the slot is
  `unreached`.

The farm rows carry no unlock columns.

### Limits of this model

- **FIRES_PER_KILL is invented.** How many skill fires one kill produces has
  not been observed, so k = 3 is a tuning choice and k = 1 and k = 6 are its
  sensitivity. Any verdict here rests on it. When the verdict flips across
  {1, 3, 6}, the call is conditional on k and is not a settled price call.
- **Aggregation is mixed.** The kept set is the worst case (the top
  `held + 1` skills by proficiency are excluded from the discard sum), but the
  verdict takes the best case, the minimum cycles over configurations. The two
  biases pull in opposite directions and are not netted out.
- **The farm starts fresh.** A farm here starts from fresh grant state with no
  bravest-unlock gate. A real body could not buy before besting floor 5's
  bravest, and would arrive at a farm with proficiency already earned on the
  way down, so the cycles reported here are biased upward, against
  "discount needed".
- **Travel and refill timing are not modelled.** Nothing is charged for
  walking between rooms or floors, or for triggering the refill (D-ASCENT: a
  floor refills only after it is left). A cycle is the nominal 300 s of kills.
