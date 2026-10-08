# Slot price: what a slot costs in play, synthetic - 2026-10-07

## Result

**Synthetic, balance-model-level; not evidence about play.** Every number
below comes from `results.jsonl` (868 rows) through `simulate.py --decide` and
`--summary`, under the rule and method fixed further down before the first run.

**Discount verdict at the primary k = 3: `discount_needed_now` is true, and
slot 2 is the only slot that trips the rule.** The best farmed configuration
(N = 5, equal shares, on floor 1 or floor 2) affords slot 2 in a median of
**1 refill cycle**: 10 raw fires on floor 1 and 10.5 on floor 2, against 21
and 24 fires per cycle. That is at the 1-cycle threshold. Slot 3 needs at best
**7 cycles** (threshold 1) and slot 4 at best **19 cycles** (threshold 2), so
neither trips it.

**The verdict flips with k (FIRES_PER_KILL). The price call is conditional on k
and is not settled by this report.** At k = 1 (7 and 8 fires per cycle) slot
2's best median is 2 cycles and `discount_needed_now` is false. At k = 3 and
k = 6 it is 1 cycle and true. Slots 3 and 4 stay well above their thresholds
at every k (at k = 6: 4 and 10 cycles).

Read the verdict with these four caveats (each is set out under
[Limits of this model](#limits-of-this-model)):

1. It rests on `FIRES_PER_KILL`, which is invented, not observed.
2. The kept set is worst-case, but the verdict takes the best case (minimum
   cycles over configurations): a mixed aggregation.
3. The farm starts fresh with no bravest-unlock gate, which biases cycles
   upward, against "discount needed".
4. Travel and refill-trigger time (D-ASCENT) are not modelled.

### Fires per slot on the descent, k = 3

Median over the 8 seeds, with the range in brackets. Raw fires equal the
afford index. On every seed floor 5 is first reached at fire 97 and ends at
fire 138 (floors 1-5 hold 7, 8, 8, 9 and 14 kills). "Purchasable" is
`max(bound, afford index)` for each unlock-proxy bound.

| Slot (price) | N, share | Raw fires (afford index) | Weighted fires | Purchasable, floor 5 first reached | Purchasable, end of floor 5 |
|---|---|---:|---:|---:|---:|
| 2 (20) | 3, equal | 79.5 (61-92) | 121.51 (92.12-134.49) | 97 | 138 |
| 2 (20) | 3, skewed | 119 (94-137) | 192.73 (140.64-230.45) | 119 (97-137) | 138 |
| 2 (20) | 5, equal | 11 (5-27) | 16.38 (7.99-40.48) | 97 | 138 |
| 2 (20) | 5, skewed | 26 (19-63) | 39.38 (27.61-93.62) | 97 | 138 |
| 3 (40) | 3, both | `structurally_unaffordable` | | | |
| 3 (40) | 5, equal | 111.5 (104-115) | 174.35 (161.91-186.12) | 111.5 (104-115) | 138 |
| 3 (40) | 5, skewed | 278 (228-314) | 592.20 (464.02-695.21) | 278 (228-314) | 278 (228-314) |
| 4 (80) | 3, both | `structurally_unaffordable` | | | |
| 4 (80) | 5, equal | 259.5 (236-278) | 541.19 (485.89-592.84) | 259.5 (236-278) | 259.5 (236-278) |
| 4 (80) | 5, skewed | `unreached` on 8/8 seeds by the end of floor 9 (342 fires) | | | |

At k = 3, N = 5 affords slot 3 on floor 5 on all 8 seeds (equal shares), and
slot 4 on floor 8 (equal shares). The N = 5 skewed body, whose one discardable
skill gets 1/31 of the fires, never affords slot 4 on the descent.

### Fires per slot on a farmed floor, k = 3

Each farm fire weighs exactly 1.15, so weighted fires are raw fires x 1.15 and
the raw fires a slot needs are the same at every k; only fires per cycle
change. Cycles are `ceil(raw fires / fires per cycle)`, 21 fires per cycle on
floor 1 (7 kills) and 24 on floor 2 (8 kills), each cycle 300 s.

| Slot (price) | N, share | Floor 1 raw fires | Floor 1 cycles | Floor 2 raw fires | Floor 2 cycles | Weighted (floor 1 / floor 2) |
|---|---|---:|---:|---:|---:|---:|
| 2 (20) | 3, equal | 87.5 (78-107) | 5 (4-6) | 84 (78-97) | 4 (4-5) | 100.62 / 96.60 |
| 2 (20) | 3, skewed | 160.5 (137-176) | 8 (7-9) | 181 (111-237) | 8 (5-10) | 184.57 / 208.15 |
| 2 (20) | 5, equal | 10 (8-15) | **1 (1-1)** | 10.5 (8-14) | **1 (1-1)** | 11.50 / 12.07 |
| 2 (20) | 5, skewed | 42 (13-102) | 2.5 (1-5) | 37 (12-70) | 2 (1-3) | 48.30 / 42.55 |
| 3 (40) | 3, both | `structurally_unaffordable` | | | | |
| 3 (40) | 5, equal | 151.5 (142-171) | 8 (7-9) | 150 (140-160) | 7 (6-7) | 174.22 / 172.50 |
| 3 (40) | 5, skewed | 560 (405-676) | 27 (20-33) | 531.5 (413-643) | 23 (18-27) | 644 / 611.23 |
| 4 (80) | 3, both | `structurally_unaffordable` | | | | |
| 4 (80) | 5, equal | 425.5 (408-476) | 21 (20-23) | 440.5 (413-491) | 19 (18-21) | 489.32 / 506.57 |
| 4 (80) | 5, skewed | 2415 (2072-2765) | 115.5 (99-132) | 2385 (1871-2727) | 100 (78-114) | 2777.25 / 2742.75 |

No farm row reached the `MAX_TOTAL_FIRES` horizon: the slowest farm scan
(N = 5 skewed, slot 4) afforded at 2,765 fires at most. The 42 `unreached` rows
are all descent rows (`descent_exhausted` after floor 9): 26 at k = 1 and 8
each at k = 3 and k = 6.

### Sensitivity to k: best median cycles per slot

| Slot (threshold) | k = 1 (7 / 8 per cycle) | k = 3 (21 / 24) | k = 6 (42 / 48) | Every turn (428 per cycle, not a verdict input) |
|---|---:|---:|---:|---:|
| 2 (1 cycle) | 2 | **1** | **1** | 1 |
| 3 (1 cycle) | 19 | 7 | 4 | 1 |
| 4 (2 cycles) | 55.5 | 19 | 10 | 1 |
| `discount_needed_now` | false | **true** | **true** | - |

The last column is the upper bound on the rate: a skill firing on every one
of the 428 turns in a 300 s cycle (300,000 ticks / 700 per turn) would afford
every slot in one cycle.

### Slot 5

Slot 5 (price 160) is `structurally_unaffordable` in all four (N, share) rows,
outside the acceptance: at held = 4, N = 5 leaves a discard pool of 0 and N = 3
has no frame at all.

### Recommended constants

**Recommendation only: keep `SLOT_PRICE_BASE = 20.0` and
`SLOT_PRICE_GROWTH = 2.0` (prices 20 / 40 / 80).** No constant changes in this
change. A later ticket, or a pull request touching `ARCHITECTURE.md`, owns any
change to `SLOT_*`.

- **Slots 3 and 4 already cost play.** On the descent an N = 5 body affords
  slot 3 on floor 5 and slot 4 on floor 8 (equal shares), or not by floor 9
  (skewed). On a farm they take at best 7 and 19 cycles at k = 3, and 4 and 10
  at k = 6, against thresholds of 1 and 2.
- **Slot 4 has little room to rise.** At N = 5, slot 4 is paid from one skill,
  and on the logistic curve a single skill's proficiency approaches 100 but
  does not reach it. With growth 2.0, any base of 25 or more prices slot 4 at
  100 or more, which a one-skill pool cannot pay.
- **Slot 2's cost is the curve's intercept, not play.** At k = 3 an N = 5 body
  (equal shares) affords slot 2 after a median of 10 to 11 raw fires, on the
  descent and on both farms. The discarded
  sum at that fire is 20.12-24.38 on the descent and 20.16-20.85 on the farm:
  three spare skills fired about once each (3 x 6.61 = 19.83 at weight 1.15).
  On the descent that is long before floor 5, so on every seed slot 2 is
  purchasable the moment the unlock proxy opens (fire 97).

**Observation for the operator, not a verdict input.** The pre-registered rule
is tripped only by slot 2, and refilled-floor credit is not what makes slot 2
cheap. By the closed form (not simulated), a once-fired skill sits at 6.61 at
full farm credit and 6.45 at half credit
(`skill_proficiency_from_use_count(1.15)` and `(0.575)`), so halving farm
credit moves the discarded sum of three once-fired skills from 19.83 to only
19.36. If slot 2 should cost play, the lever is the jump a fresh skill takes on
its first fire, or slot 2's own price, not a refilled-floor discount. RFC 0011
decision 5 reverses at this report; whether it does is the operator's call.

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
  (`oracle/isekai_oracle/domain/skill_progress.py:138-149`; RFC 0011's
  `skill_progress.py:110` cite is stale), which is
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

## simulate.py --decide

The rule above, applied by `simulate.py --decide` to the committed
`results.jsonl`. Its output, verbatim:

```json
{
  "aggregation": "median over 8 seeds (mean of middle two; unreached = +inf), best over farm configurations",
  "by_k": {
    "k=1": {
      "discount_needed_now": false,
      "fires_per_cycle": {
        "farm_f1": 7,
        "farm_f2": 8
      },
      "slots": {
        "slot_2": {
          "best_cell": "farm_f1/N5/equal",
          "best_median_cycles": 2.0,
          "discount": false,
          "threshold_cycles": 1
        },
        "slot_3": {
          "best_cell": "farm_f2/N5/equal",
          "best_median_cycles": 19.0,
          "discount": false,
          "threshold_cycles": 1
        },
        "slot_4": {
          "best_cell": "farm_f2/N5/equal",
          "best_median_cycles": 55.5,
          "discount": false,
          "threshold_cycles": 2
        }
      }
    },
    "k=3": {
      "discount_needed_now": true,
      "fires_per_cycle": {
        "farm_f1": 21,
        "farm_f2": 24
      },
      "slots": {
        "slot_2": {
          "best_cell": "farm_f1/N5/equal",
          "best_median_cycles": 1.0,
          "discount": true,
          "threshold_cycles": 1
        },
        "slot_3": {
          "best_cell": "farm_f2/N5/equal",
          "best_median_cycles": 7.0,
          "discount": false,
          "threshold_cycles": 1
        },
        "slot_4": {
          "best_cell": "farm_f2/N5/equal",
          "best_median_cycles": 19.0,
          "discount": false,
          "threshold_cycles": 2
        }
      }
    },
    "k=6": {
      "discount_needed_now": true,
      "fires_per_cycle": {
        "farm_f1": 42,
        "farm_f2": 48
      },
      "slots": {
        "slot_2": {
          "best_cell": "farm_f1/N5/equal",
          "best_median_cycles": 1.0,
          "discount": true,
          "threshold_cycles": 1
        },
        "slot_3": {
          "best_cell": "farm_f1/N5/equal",
          "best_median_cycles": 4.0,
          "discount": false,
          "threshold_cycles": 1
        },
        "slot_4": {
          "best_cell": "farm_f2/N5/equal",
          "best_median_cycles": 10.0,
          "discount": false,
          "threshold_cycles": 2
        }
      }
    }
  },
  "cells_at_primary_k": {
    "slot_2": {
      "farm_f1/N3/equal": {
        "median_cycles": 5.0,
        "median_cycles_fractional": 4.1667,
        "median_raw_fires": 87.5,
        "status": "affordable"
      },
      "farm_f1/N3/skewed": {
        "median_cycles": 8.0,
        "median_cycles_fractional": 7.6428,
        "median_raw_fires": 160.5,
        "status": "affordable"
      },
      "farm_f1/N5/equal": {
        "median_cycles": 1.0,
        "median_cycles_fractional": 0.4762,
        "median_raw_fires": 10.0,
        "status": "affordable"
      },
      "farm_f1/N5/skewed": {
        "median_cycles": 2.5,
        "median_cycles_fractional": 2.0,
        "median_raw_fires": 42.0,
        "status": "affordable"
      },
      "farm_f2/N3/equal": {
        "median_cycles": 4.0,
        "median_cycles_fractional": 3.5,
        "median_raw_fires": 84.0,
        "status": "affordable"
      },
      "farm_f2/N3/skewed": {
        "median_cycles": 8.0,
        "median_cycles_fractional": 7.5417,
        "median_raw_fires": 181.0,
        "status": "affordable"
      },
      "farm_f2/N5/equal": {
        "median_cycles": 1.0,
        "median_cycles_fractional": 0.4375,
        "median_raw_fires": 10.5,
        "status": "affordable"
      },
      "farm_f2/N5/skewed": {
        "median_cycles": 2.0,
        "median_cycles_fractional": 1.5416,
        "median_raw_fires": 37.0,
        "status": "affordable"
      }
    },
    "slot_3": {
      "farm_f1/N3/equal": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f1/N3/skewed": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f1/N5/equal": {
        "median_cycles": 8.0,
        "median_cycles_fractional": 7.2143,
        "median_raw_fires": 151.5,
        "status": "affordable"
      },
      "farm_f1/N5/skewed": {
        "median_cycles": 27.0,
        "median_cycles_fractional": 26.6667,
        "median_raw_fires": 560.0,
        "status": "affordable"
      },
      "farm_f2/N3/equal": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f2/N3/skewed": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f2/N5/equal": {
        "median_cycles": 7.0,
        "median_cycles_fractional": 6.25,
        "median_raw_fires": 150.0,
        "status": "affordable"
      },
      "farm_f2/N5/skewed": {
        "median_cycles": 23.0,
        "median_cycles_fractional": 22.1458,
        "median_raw_fires": 531.5,
        "status": "affordable"
      }
    },
    "slot_4": {
      "farm_f1/N3/equal": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f1/N3/skewed": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f1/N5/equal": {
        "median_cycles": 21.0,
        "median_cycles_fractional": 20.2619,
        "median_raw_fires": 425.5,
        "status": "affordable"
      },
      "farm_f1/N5/skewed": {
        "median_cycles": 115.5,
        "median_cycles_fractional": 115.0,
        "median_raw_fires": 2415.0,
        "status": "affordable"
      },
      "farm_f2/N3/equal": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f2/N3/skewed": {
        "median_cycles": null,
        "median_cycles_fractional": null,
        "median_raw_fires": null,
        "status": "structurally_unaffordable"
      },
      "farm_f2/N5/equal": {
        "median_cycles": 19.0,
        "median_cycles_fractional": 18.3542,
        "median_raw_fires": 440.5,
        "status": "affordable"
      },
      "farm_f2/N5/skewed": {
        "median_cycles": 100.0,
        "median_cycles_fractional": 99.375,
        "median_raw_fires": 2385.0,
        "status": "affordable"
      }
    }
  },
  "cycle_seconds": 300.0,
  "discount_needed_now": true,
  "per_slot_discount": {
    "slot_2": true,
    "slot_3": false,
    "slot_4": false
  },
  "primary_k": 3,
  "rule": "discount needed now iff a farmed floor affords slot 4 in <= 2 refill cycles, or slot 2 or 3 in <= 1",
  "upper_bound_every_turn": {
    "best_median_cycles": {
      "slot_2": 1.0,
      "slot_3": 1.0,
      "slot_4": 1.0
    },
    "fires_per_cycle": 428,
    "turns_per_cycle": 428.5714
  },
  "verdict_flips_with_k": true
}
```

## Rubric

Each layer of the [evaluation rubric](README.md) is reported on its own; no
lower-layer pass is promoted.

1. **Transport.** Not applicable: no model and no service was called. No
   hostname, address or endpoint appears in the harness, the rows or this
   report.
2. **Generation schema.** Not applicable: nothing was generated. Every event is
   built by `make_event` / `make_ctx` and validated by the contract's `Event`
   model, so the stream is schema-valid input.
3. **Engine contract.** Every credit, proficiency, price and keep decision is
   the oracle's own unchanged domain code (`fire_credit`,
   `skill_proficiency_from_use_count`, `slot_price`, `decide_keep`), and
   `--verify` passes on all 868 rows. That makes each verdict the decision the
   oracle would take on that state. It does not show the state arises in play.
4. **Simulation.** The stream is synthetic and balance-model-level: an invented
   `FIRES_PER_KILL`, stated context distributions, a fixed share of fires per
   skill, no travel and no bravest. The balance simulator (`balance/`) is not
   involved. Engine-valid is not balanced: this report does not claim that
   20 / 40 / 80 is balanced, only how many fires it costs on this model.
5. **Gameplay usefulness.** Not assessed. No game ran, the bravest unlock is a
   proxy, and D-KEEP is still RFC 0011's proposal, its `ARCHITECTURE.md` entry
   pending #550. **Balanced, implemented and reachable are not claimed.**
6. **Dialogue quality.** Not applicable.
7. **Instruction boundary.** Not applicable.
8. **Evidence strength.** A diagnostic sample, not a benchmark. Eight world
   seeds give the same rosters (7, 8, 8, 9, 14, 16, 16, 18 and 18 kills on
   floors 1-9; telegraph tier 0 on floors 1-4, 1 on floor 5, 2 on floors 6-8
   and 3 on floor 9), so the seeds vary only the descent's context draws and
   every stream's motif assignment. The spread in the tables is that variation
   and nothing else. One price schedule, two skill counts and two share shapes
   were measured.

## Reproduction

From the repository root, after `uv sync` in `oracle/`:

```bash
S=docs/evaluations/2026-10-07-slot-price/simulate.py
PYTHONPATH=oracle oracle/.venv/bin/python $S --verify    # invariants; exits non-zero on failure
PYTHONPATH=oracle oracle/.venv/bin/python $S --run       # rewrites results.jsonl
PYTHONPATH=oracle oracle/.venv/bin/python $S --decide    # the JSON above
PYTHONPATH=oracle oracle/.venv/bin/python $S --summary   # the tables above, at every k
```

`--out PATH` writes or reads another results file. The whole `--verify` takes
a few seconds. No test, CI job or gate runs this script, and it reaches no
model (D-LLM).

Checks run by hand for this report:

- `--verify`: all ten checks passed on 868 rows.
- Determinism: two `--run`s to scratch paths outside the tree were
  byte-identical to each other and to the committed `results.jsonl`; two
  `--decide`s printed byte-identical output.
- From `oracle/`: `uv run ruff check --config pyproject.toml` and
  `uv run ruff format --check --config pyproject.toml` on `simulate.py` passed,
  and `uv run mypy --strict` on it found no issues. The harness carries no
  `noqa`, no `type: ignore` and no `random.Random(...)` call: every stream is a
  `keyed_random` stream.
- `scripts/ci-local.sh`, run from this branch on top of `main`, printed
  `PASS: oracle`, `PASS: viewer`, `PASS: scripts` and `PASS: game` (6,117
  oracle tests passed at 97.20% coverage; 1,628 gdUnit4 cases, 0 failures).
  The Actions `CI` workflow on the pull request is the merge gate.
