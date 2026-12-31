# RFC 0005 — The gap, the clock, and the descent

**Date:** 2026-09-20
**Status:** draft — partially superseded: the relative-gap form of its proposed D-ATTR is superseded by RFC 0012's D-GAP (v0.9.0), per the operator's decision on #808; its proposed D-POOL, and D-POOL only, is replaced by RFC 0021's D-FLOORPOINTS (v0.18.0, #1292); D-TEMPO and the relative red are unbuilt and kept for a later RFC, and every deferral RFC 0021's D-POINTLATER names, D-GATE included, stays deferred; never filed
**Project:** isekai (異世界)
**Milestone:** _(filled by `/sprint-buildout`)_
**Issues:** _(filled by `/sprint-buildout`)_

## Summary

RFC 0004 gave the descent a curve and gave the red a governing attribute, and
both were built as *absolute* quantities: a verb's odds read the actor's own
`str` against a fixed neutral of 50, and a floor's difficulty was authored as
literal HP and strike numbers. This RFC changes the reference point. A verb
reads the **gap** between the acting attribute and the opposing one, and a
floor is authored as a **budget in the same currency the player spends**, so
that "how hard is this" and "how much do I outclass it" are one question with
one answer.

That single change has a second consequence, which is the other half of this
RFC. If the gap is a number, it can govern *tempo* as well as odds. Turn
frequency stops being a fixed alternation and follows the gap: a small gap means
you act more often than your opponent, and a large one means they do not get to
answer at all. Frequency and outcome become the mild and severe ends of one
curve rather than two systems. D-TURN's settled property — that dodge, block and
parry are answers rather than a race — survives this intact, but only because
the player is told the gap before they descend. The descent gate is not a
usability feature bolted on; it is what makes a cruel rule fair.

Attributes also change where they come from. Today D-ATTR says they are derived
from use, while `RunState._apply_upgrade_delta` has been shipping
`player.wis += 4.0 * delta` since the level-up system landed — the contract and
the code already disagree. This RFC settles it in the code's favour and makes it
deliberate: **points buy attributes, use refines skills.** Spending is the
direct, controlled channel; playing is what the oracle and the model read to
decide what you are offered and what your skills become. Idle credit goes to
zero, because under a relative model there is nothing to be relative to in an
empty room.

## Motivation

The absolute model was correct when written and is wrong now for three reasons
the code makes visible.

**The comparison has no other side.** `contract/schema/floor.json` gives a spawn
`actor_kind, archetype, count, hp_max, strike_power, telegraph_tier, room,
persona_id`, and a boss `archetype, hp_max, will_max, telegraph_tier, room`.
No hostile in the game has attributes. `fight.red_chance` therefore compares the
player against `stats.NEUTRAL_ATTRIBUTE_VALUE`, a constant 50, because there is
nothing else to compare against. The relative model is a one-line change to that
reference and a schema change to give it something to read.

**Difficulty is authored twice, in two languages.** D-FODDER states floors zero
to four ship at 30 HP and strike 9, crossing the player's 100 and 12 near floor
ten. Those numbers describe the same thing the attribute scale describes, in a
different unit, with no way to convert between them. A player cannot be told how
outclassed they are because the two sides are not denominated alike, and a
simulation of an ungenerated floor cannot be checked for the same reason.

**The turn clock is a fixed alternation with no room for a build to matter.**
`TurnBasedCombat._prepare_attacks` gives every standing hostile in range one
prepared attack per player decision, unconditionally. Nothing a player builds
changes how often they act. The whole premise of this project is that investment
compounds into something nobody designed; a clock that ignores investment is the
one place that premise cannot reach.

A fourth reason is cheaper to state: `record_defeat` already keys XP on
`"%d:%s" % [floor, actor_id]`, so a floor's total available XP is already
bounded and already computable from its document before a player enters it. The
number the descent gate needs, and the number a lookahead simulation needs,
already exists and is thrown away.

## Design

### Epic I — A simulator that can see a run

`balance/fight.py` models strictly alternating rounds against a single enemy
pool. Variable turn frequency breaks that assumption, and cross-floor state
breaks it again: once anything persists past a fight, a floor cannot be judged
in isolation. The simulator is rebuilt first, not last. Until it can walk a
descent with a variable clock and carry state between floors, no later ticket in
this RFC has a way to show it did not make the game unsurvivable.

This is also what makes the operator's lookahead idea real: a floor generated
above the current world maximum can be simulated against a hypothetical build
before any player sees it, because both sides are denominated in one currency
and the floor's XP ceiling bounds what that build can be.

### Epic II — The gap

The reference point moves from a constant to the opposition, in both D-SPLIT
twins at once (`balance/fight.py` and `game/combat/red_roll.gd`). A neutral
opponent reproduces today's curve exactly, which is what keeps every existing
recorded fixture meaningful and makes the change reviewable.

Attributes gain their second channel here too. Points buy `dex`, `str`, `wis`
and `cha` directly; `con` and `lck` remain earned, which is already latent in
`GOVERNING_VERBS` — it holds only the four, and credit derives the other two
from vitality and from reds survived. Luck you cannot purchase is the right
shape for this game. Credit stops paying for use with no opposition, which
closes idle grinding as a growth path without touching the player's freedom to
use verbs out of combat.

### Epic III — The clock

`TurnBasedCombat` decides which hostiles prepare an attack on a given turn
instead of preparing all of them every turn. That is the whole mechanism: a
player who outpaces a hostile gets decisions during which that hostile prepares
nothing, and a hostile that outpaces the player prepares more than one. It
remains authority-owned and seeded, per D-AUTH and D-RED, so replays and the
loopback net test stay deterministic.

The severe end is deliberate and symmetric. A large enough gap means the
outclassed side does not act. Against the player that is the boss they were
warned about; for the player it is the thing that makes a built body feel built.

**Open, for the operator (2026-09-27).** RFC 0009 put turn frequency on one
clock (D-CLOCK): a body acts every `BASE_INTERVAL_TICKS / speed` ticks, so
D-TEMPO now only has to choose each body's `speed` from the gap. How steep that
curve is has not been stated:

1. **Where "does not act" begins.** At a speed ratio of k, the faster side makes
   k decisions for each of the slower side's. Which gap gives the ratio at which
   the outclassed side has, in play, no answer?
2. **Whether the faster side's decisions per beat are capped.** Cooldowns count
   the body's own turns (D-COOLDOWN), so a faster body also gets its verbs back
   faster: the ratio multiplies strikes as well as decisions. A body built far
   enough past a room clears it before the room moves. That is the severe end
   above, working as described, unless a cap or a diminishing curve is wanted.
3. **Whether a group gets a response.** Hostiles of one archetype and speed band
   act as one clock entry (D-GROUP). Against a much faster body, does a group
   ever act before it is gone, and should it?

The clock floors an interval at one tick (#434), which keeps the arithmetic
finite at any speed but settles none of the three.

### Epic IV — The descent gate

The stairs down state the floor below as a ratio to the player's own pool, and
never as an absolute number — D-VITALS says there is no stat screen, and a
ratio is not one. This is the counterplay to Epic III's severity, and it is why
D-TURN's settled property does not need rewording: an unanswerable fight you
chose is a different thing from one you were dropped into.

## Phasing

| Wave | Track S (contract) | Track A (oracle) | Track B (game) | Track C (docs) |
|------|--------------------|------------------|----------------|----------------|
| 0 | S1 — attributes on spawns, bosses, personas; S2 — floor pool and XP ceiling | | | |
| 1 | | A1 — run-scoped simulator | | |
| 2 | | A2 — budget derivation and spawn attributes | | |
| 3 | | A3 — relative red odds; A4 — points buy attributes, credit needs opposition | B1 — relative red odds (replaces #192) | |
| 4 | | | B2 — variable turn frequency; B3 — apply spawn attributes | |
| 5 | | A5 — floor pool ratio over the link | B4 — the descent gate | |
| 6 | | | | C1 — ARCHITECTURE.md decision changes |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Four of these reword standing entries and are marked as such.

- **D-ATTR — Attributes are relative and bought.** *Rewords the standing D-ATTR.* A verb's odds read the gap between the acting attribute and the opposing actor's same attribute, not the actor's distance from a fixed neutral; an opponent at neutral reproduces D-RED's existing curve exactly. `dex`, `str`, `wis` and `cha` are raised by spending upgrade points and are not derived from verb proficiency. `con` and `lck` remain earned — from vitality credit and from reds survived — and cannot be bought. Luck still shifts the whole curve. Attributes continue to reach the game in the refresh frame's `attributes` object.
- **D-TEMPO — Turn frequency follows the gap.** The turn clock grants decisions in proportion to the gap between the acting attribute and the opposition's, in one combat clock covering physical and social verbs alike. A small gap means the advantaged side acts more often; a large enough gap means the outclassed side does not act at all. Frequency and outcome are the mild and severe ends of one curve, not two mechanisms. The clock is D-CLOCK (RFC 0009), authority-owned and seeded and running in and out of a fight; this decision derives each body's `speed` from the gap in place of the spawn-supplied 1.0 of D-SPEED, rather than building a second clock. *Revised for RFC 0009 (#422).*
- **D-GATE — The descent states the gap.** The stairs down state the floor below's total pool as a ratio to the player's own before the player commits, and as a ratio only. An absolute pool figure is a stat screen and D-VITALS forbids it. This is what makes D-TEMPO's severe end fair rather than arbitrary.
- **D-POOL — A floor is budgeted in the player's currency.** A floor document carries a total pool denominated in the same points a player spends, distributed across its roster by the oracle, and its total available XP — already bounded per actor per floor by `record_defeat` — is stated on the document rather than only implied by it. Both numbers exist at generation time, which is what lets a floor above the current world maximum be simulated before anyone plays it.
- **D-FODDER — Hostile toughness is derived from the floor's pool.** *Rewords the standing D-FODDER.* `hp_max` and `strike_power` remain spawn fields and remain what the game applies, but the oracle derives them from D-POOL's budget rather than from the authored per-floor constants. The shipped curves become the derivation's calibration target, not its source. The player's own starting numbers do not change.
- **D-CREDIT — Credit requires opposition, and proficiency reaches verbs and skills only.** *Rewords the standing D-CREDIT.* A verb use with no target and nothing hostile in range credits nothing; `IDLE_DIFFICULTY_WEIGHT` goes to zero. Proficiency continues to feed verb parameters through D-VERBMOD and to drive skill invention and evolution, and no longer derives `dex`, `str`, `wis` or `cha`. The logistic curve, the difficulty weighting and the nonzero credit on failure are unchanged.
- **D-SIM — The balance simulator walks a run, not a round.** *Rewords the standing D-SIM.* The oracle's seeded Monte Carlo models a descent with a variable turn clock and carries state between floors, and may be run against a generated floor above the current world maximum. Its job is still to catch degenerate numbers and it is still never a grant gate. It predicts magnitudes only: anything the model decides — what a skill became, what it is called — is outside what a simulation can assert.
- **D-SHOW — Hide what is inside you, show what is in front of you.** Exhaustion, calm and the internal state of a body are never given to the player as numbers; the body and the bars are the display. The opposition is announced: the descent gate states the gap, and observe reveals a body's disposition and shape. This mints no mechanic and restates the line D-VITALS and D-CARD already draw.

## Tickets

### S1 — Contract: attributes on spawns, bosses and personas

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** A relative model needs something to be relative to, and no hostile has attributes today. Add an attribute block to the floor document's spawn, boss and persona definitions in `contract/schema/floor.json`, with golden fixtures for a spawn that carries one and a spawn that does not, so an actor with no attributes stays legal and falls back to neutral.
- **Scope:** D-ATTR, D-POOL
- **Acceptance:**
  - A floor document whose spawn carries all six attributes validates, and one whose spawn omits the block still validates.
  - Both sides round-trip the new fixtures in CI and the drift test passes.
  - A spawn attribute outside the 0..100 scale is rejected with a distinct code.

### S2 — Contract: floor pool and XP ceiling on the floor document

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-POOL denominates a floor in the player's currency and states its total available XP. Add both fields to `contract/schema/floor.json` with fixtures, so the descent gate and the simulator read one authored number rather than each deriving its own.
- **Scope:** D-POOL
- **Acceptance:**
  - A floor document carrying a total pool and an XP ceiling validates and round-trips on both sides.
  - A document whose stated XP ceiling disagrees with what its roster can pay under `record_defeat`'s once-per-actor-per-floor rule is rejected.
  - The offline local floor generator produces both fields for its deterministic mirror.

### A1 — Oracle: a simulator that walks a run

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1, S2
- **Context:** `balance/fight.py` models strictly alternating rounds against one enemy pool, which variable turn frequency and cross-floor state both break. Rebuild it to walk a multi-floor descent with a configurable turn order and carried state, keeping the existing per-round verb resolution as its inner loop so the D-SPLIT twins do not diverge.
- **Scope:** D-SIM
- **Acceptance:**
  - A seeded descent over N floors is reproducible run to run and reports per-floor survival.
  - The simulator accepts a turn order where one side acts more often than the other, and a neutral order reproduces today's alternating results.
  - A floor document above the current world maximum can be simulated against a stated build with no live model call (D-LLM).

### A2 — Oracle: derive spawn attributes and toughness from the floor pool

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A1
- **Context:** Distribute D-POOL's budget across a floor's roster, deriving each spawn's attributes and its `hp_max` and `strike_power` from its share, with a boss floor concentrating most of the budget in one body. The shipped D-FODDER curves are the calibration target: a floor generated at the old constants should land near the old numbers.
- **Scope:** D-POOL, D-FODDER
- **Acceptance:**
  - Floors zero to four generate spawns within a stated tolerance of today's 30 HP and strike 9, and the crossover near floor ten is preserved.
  - A boss floor concentrates the budget in the boss entry, and a miniboss floor concentrates less of it.
  - Every generated floor's roster sums to its stated pool within the rounding tolerance.

### A3 — Oracle: red odds read the gap

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A2
- **Context:** `fight.red_chance` currently lifts the floor by `attribute - stats.NEUTRAL_ATTRIBUTE_VALUE`. Change the reference from that constant to the opposing actor's same attribute, so an opponent at neutral reproduces the existing curve exactly and every recorded fixture stays meaningful.
- **Scope:** D-ATTR
- **Acceptance:**
  - Against an opponent at neutral, `red_chance` returns today's value for every deficit and attribute.
  - A larger gap in the actor's favour raises the odds and a larger gap against lowers them, bounded by the existing probability floor.
  - An opponent with no attributes is treated as neutral rather than as zero.

### A4 — Oracle: points buy attributes, credit needs opposition

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A3
- **Context:** `derive_attributes` currently computes `dex`, `str`, `wis` and `cha` as the mean proficiency of their governing verbs. Move those four onto spent upgrade points, leave `con` and `lck` on their existing credit paths, and set `IDLE_DIFFICULTY_WEIGHT` to zero so a verb used with no target and nothing hostile in range credits nothing.
- **Scope:** D-ATTR, D-CREDIT
- **Acceptance:**
  - Spending a point into an attribute raises it, and verb proficiency alone no longer moves `dex`, `str`, `wis` or `cha`.
  - `con` still rises with vitality credit and `lck` still rises per red survived.
  - An idle verb use credits zero proficiency and zero attribute movement; the same use with a hostile in range credits as before.

### B1 — Game: red odds read the gap

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A3
- **Context:** `game/combat/red_roll.gd` is the D-SPLIT twin of `fight.red_chance` and must make the same reference change, reading the opposing actor's attribute in place of the neutral constant. This ticket replaces #192, which implements the absolute model this RFC supersedes.
- **Scope:** D-ATTR
- **Acceptance:**
  - With a fixed draw, an actor whose governing attribute exceeds its opponent's succeeds at a deficit where the reverse pairing fails, for a physical verb and a social one.
  - An opponent at neutral, or with no attributes, reproduces the curve the game ships today.
  - The authority and every peer agree on each outcome in the loopback net test.

### B2 — Game: variable turn frequency

- **Epic:** III
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** B1
- **Context:** `TurnBasedCombat._prepare_attacks` prepares an attack for every standing hostile in range on every turn. Make that decision read the gap per D-TEMPO, so an outpaced hostile prepares nothing on some turns and an outpacing one prepares more than once, drawing from the same seeded source the red uses.
- **Scope:** D-TEMPO
- **Acceptance:**
  - A player whose governing attribute exceeds a hostile's takes more decisions between that hostile's attacks, scaled to the gap.
  - A large enough gap against the player produces a turn in which the player does not act, and a large enough gap in the player's favour produces one in which the hostile does not.
  - A neutral matchup reproduces today's strict alternation exactly, and the loopback net test agrees on turn order across peers.

### B3 — Game: apply and replicate spawn attributes

- **Epic:** III
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** S1, B2
- **Context:** Read the attribute block from the floor document on the authority, apply it to the spawned body, and replicate it, so B1's gap and B2's clock have a real opponent value to read rather than a neutral fallback.
- **Scope:** D-ATTR, D-POOL
- **Acceptance:**
  - A hostile spawned from a document carrying attributes holds them on the authority and on every peer.
  - A hostile from a document with no attribute block is treated as neutral and no code path reads zero.
  - The full-run headless harness completes a descent against attributed spawns.

### A5 — Oracle: state the floor's pool over the link

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** A2
- **Context:** The descent gate needs the next floor's total pool at the moment the player stands on the stairs. D-FLOOR already generates floor N+1 while the player is on floor N, so send its stated pool over the existing link rather than adding a round-trip at the stairs.
- **Scope:** D-GATE, D-POOL
- **Acceptance:**
  - The next floor's pool reaches the game before the player reaches the stairs in a connected run.
  - The offline mechanics playground supplies the same figure from its deterministic mirror.
  - A missing or late figure is a stated fallback at the gate, never a blocked screen, per D-AUTH.

### B4 — Game: the descent gate

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** A5, B3
- **Context:** Before committing to the stairs down, state the floor below as a ratio to the player's own pool and let the player decline. A ratio only — an absolute pool figure would be the stat screen D-VITALS forbids.
- **Scope:** D-GATE, D-SHOW
- **Acceptance:**
  - The gate states a ratio and never an absolute pool value for either side.
  - Declining returns the player to the floor with no state change; accepting descends as the stairs do today.
  - With the figure unavailable, the gate states that it is unknown and still permits the descent.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 6
- **Sprint:** 3
- **Depends on:** B4
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` — the four rewords and the four additions — in one pull request for the operator to review and merge. An agent never merges a pull request touching that file and never commits to it on main.
- **Scope:** D-ATTR, D-TEMPO, D-GATE, D-POOL, D-FODDER, D-CREDIT, D-SIM, D-SHOW
- **Acceptance:**
  - Every reworded entry states what it replaces and every addition names this RFC.
  - The pull request touches `ARCHITECTURE.md` and is left for the operator to merge.
  - No `confirmed by the operator` line is written that the operator did not give.

## References

- `oracle/isekai_oracle/balance/fight.py:229` — `red_chance`, the absolute curve this RFC re-references
- `oracle/isekai_oracle/balance/stats.py:71` — `NEUTRAL_ATTRIBUTE_VALUE`, the constant that becomes the opponent
- `oracle/isekai_oracle/domain/credit.py:153` — `GOVERNING_VERBS`, which already holds only the four buyable attributes
- `oracle/isekai_oracle/domain/credit.py:245` — `derive_attributes`, whose job narrows under D-CREDIT
- `oracle/isekai_oracle/invention/prompt.py:141` — the attribute profile already sent to the model
- `game/combat/red_roll.gd` — the D-SPLIT twin of `red_chance`
- `game/combat/turn_based_combat.gd` — `_prepare_attacks`, the whole surface of D-TEMPO
- `game/run/run_state.gd:825` — `_apply_upgrade_delta`, where a spent point already raises `wis`
- `game/run/run_state.gd` — `record_defeat`, whose `floor:actor_id` key already bounds a floor's XP
- `contract/schema/floor.json` — spawn, boss and persona definitions, none of which carry attributes
- `contract/schema/common.json` — `target_path`, which already enumerates all six attributes as effect targets

## Issues

Issues: _(filled by `/sprint-buildout`)_
