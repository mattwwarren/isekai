# RFC 0014 — What an element does

**Date:** 2026-11-04
**Status:** draft — design approved by the operator in chat 2026-11-04 (one batched approval: riders on typed blows and hazards, `chill` / `shock` / `heat`, the rest deferred); filed — [v0.11.0](https://github.com/mattwwarren/isekai/milestone/12), issues #939–#952; RFC merged in #938
**Project:** isekai (異世界)
**Milestone:** [v0.11.0 — What an element does](https://github.com/mattwwarren/isekai/milestone/12)
**Issues:** #939–#941 (epics), #942–#952 (tickets)

## Summary

RFC 0012 shipped the damage type as a tag. A typed blow or a typed hazard cell
is multiplied by the target's resistance and nothing else: no type freezes,
burns or stuns anything. The operator's direction (#711) is that elements are the
most world-building part of the mechanics, and that a type is not only a number on
a strike.

This RFC gives each live type one small, bounded consequence beyond damage, a
*rider*, and makes the type reachable in production. A typed blow or a hazard tick
that lands on a body attaches the type's rider to that body: `chill` lowers its
`dex` for a few turns, `heat` lowers its `con`, `shock` pushes its next action
back. The rider table is contract data both runtimes read, like the opposition
table (D-OPPOSE); its magnitudes are tuning with golden vectors; its strength is
the figure the blow's own damage already used, so resistance and weakness scale a
rider exactly as they scale damage and no new number decides anything. Nothing is
code per element and nothing is called magic (D-TYPE, D-TRUTH).

Today nothing in production carries a type to a body. Hostiles deal untyped blows,
a skill's `damage_type` and the `shape` effect are held back from the model, and a
floor's `ambient` is generated only by a rotation `lean` behind a flag. So a second
epic gives a hostile spawn an optional blow type, which is what puts an element in
front of a player at all. No setting is flipped by this RFC.

## Motivation

The operator, in #711 (recorded 2026-10): "Elements are the most world-building
part of the mechanics, and they are up for discussion"; ice could freeze or
coat a hallway, shock might paralyse or save a life, fire is "infinitely useful".
RFC 0013 deliberately left this for a later RFC and named it ("Fights that demand
variety" (#711) as this sprint's center, rejected).

What the tree does today, verified against `origin/main` at `71aa1368`:

- The vocabulary is `heat`, `chill`, `shock` live and `dark`, `light` reserved
  (`contract/schema/common.json`, `$defs/damage_type`).
- A typed strike is multiplied by `1 - resist[type]` (`game/combat/attack.gd:95`),
  and a hazard cell deals `HAZARD_BASE_DAMAGE` scaled by cell intensity and
  resistance once per beat (`game/combat/hazard_tick.gd:54`, `:85`). Both go
  through one door, `StrikeSwing.deal` (`game/combat/strike_swing.gd:98`).
- The machinery for a timed effect on a body that is not the caster exists in
  part: `Actor.stat_modifiers` holds timed `attr.*` deltas read through
  `ActorAttributes.effective`, and they expire on the body's own turns
  (`game/actors/stat_modifiers.gd:140`, `game/combat/timeline_clock.gd:59`). Its
  one writer today is a fired skill's own effect on its own body (#775).
- Every body, player included, has a schedule: `Actor.next_at`
  (`game/actors/actor.gd:80`), read by the timeline clock for hostiles and by
  `turn_based_combat.gd` for the player (`:391`, `:780`).
- No hostile deals a typed blow. A strike's type comes from one place only, a
  typed skill effect folded by the interpreter (`game/actors/verb_controller.gd:336`,
  `game/net/effect_interpreter.gd:229`), and a hostile holds no skills; the
  spawn block carries `attributes` and `resist` only (`contract/README.md`,
  "Attributes and resistance on hostiles"). A body's `resist` is written only from
  that spawn block (`game/actors/actor_attributes.gd:170`), so a player's reads
  zero.
- The model sees `damage_type` on an effect only on a non-production server
  (#769); the `shape` effect only while `ISEKAI_SHAPE_EFFECTS` is on; a floor's
  `ambient` is written only by a rotation `lean` behind `ISEKAI_ROTATION_MOVES`
  (`contract/README.md`, "The shape effect, the floor's ambient and resilience").

Collisions this design routes around:

- "Ice coats a hallway so the player skates past enemies" is sliding, which
  D-SCOPE excludes from this milestone. It is deferred, not designed.
- An element that *reaches other bodies* in general (an aura, an ally buff) is the
  open problem of #775. A rider is the narrowest form of reach, onto the one body
  a blow or a cell touched, so it neither needs nor forecloses that RFC.
- D-PREDICT: the game may approximate an oracle-owned algorithm and never own
  it. The rider table is therefore contract data, not a per-element branch.

## Design

### Epic I — The rider

A typed blow or a typed hazard tick that lands on a body attaches the type's rider
to it, through the one door damage already uses. A rider is one of two kinds, both
built from existing machinery. An `attr` rider is a timed negative delta on one of
the body's attributes, an entry in `Actor.stat_modifiers` that expires on the
body's own turns; the live attribute reads (`ActorAttributes.effective`) already
move the gap curve, so a chilled body dodges and parries worse and a heated body's
`con` guards worse with no new reader. A `delay` rider pushes the body's `next_at`
back by a number of ticks, so a shocked body loses part of a beat, for a hostile
and for a player alike. The first table: `chill` is an `attr` rider on `dex`,
`heat` is an `attr` rider on `con`, `shock` is a `delay`; `dark` and `light` have
no rider, as they have no engine effect today.

The table's rows are contract, and its magnitudes (base delta, turns, base delay
ticks) are tuning with golden vectors both runtimes read, the pattern the gap
curve and the strike-typing vectors set. A rider's strength is the blow's own
damage multiplier, resistance included, so a resistant body takes a weaker rider,
a weak one a stronger one, and full resistance takes none. A second rider of the
same type on a body refreshes it instead of stacking; different types coexist. The
oracle prices a typed effect's rider so the budget does not hand it out free.

### Epic II — Something that carries one

A rider reaches nobody unless a typed blow exists. A spawn gains an optional
`blow_type`, a `damage_type` its blows carry, absent for today's untyped blow. The
oracle derives it beside the resistance it already derives (A2 #690, the
archetype-to-resistance idea in `local_floor_generator.gd`), so a censer-bearer
burns and a stitched-choir shocks, and the game's hostile blow carries it through
`StrikeSwing.deal`. This is the one change that makes an element a thing a player
meets in a fight rather than a field in a document. It adds one optional key to a
spawn, reader-first, and flips no setting.

### Epic III — Seeing it and measuring it

A body with a live rider shows it, and a body's weakness read (B5 #702) is
unchanged. The tuning constants are evidence-driven: a bot and operator playtest
reports what each rider does to a floor-0 fight and to the fights after, and a
docs ticket carries the decisions into `ARCHITECTURE.md`, which the operator
merges.

## Phasing

| Wave | Track A (oracle) | Track B (game) |
|------|------------------|----------------|
| 0 (seams, blocking) | S1 — the rider table and its vectors; S2 — the spawn blow type | |
| 1 | A1 — price a typed effect's rider; A2 — derive the spawn blow type | B1 — the rider on a strike |
| 2 | | B2 — the rider on a hazard; B3 — the delay rider; B5 — a hostile's typed blow |
| 3 | | B4 — show a rider |
| 4 | E1 — playtest the riders | |
| 5 | C1 — carry the decisions into ARCHITECTURE.md | |

## Resolved decisions

These are proposals until an `ARCHITECTURE.md` pull request merges (C1). Each is
reversible at ticket-hardening if the code contradicts it.

- **D-RIDER — A typed blow or hazard attaches one rider to the body it lands on.** A rider is an `attr` rider (a timed negative delta on one attribute, a `Actor.stat_modifiers` entry) or a `delay` rider (the body's `next_at` pushed back); a blow or a tick that lands attaches the table's rider for its engine type through `StrikeSwing.deal`'s one door, the authority only (D-AUTH). An untyped blow, a miss and a reserved type attach nothing. Touches D-TYPE only in what a type does beyond damage.
- **D-RIDERTABLE — The table is contract and its magnitudes are tuning.** The table (`heat` is an `attr` rider on `con`, `chill` on `dex`, `shock` a `delay`; `dark` and `light` none) lives in the contract and fills only these three rows; the base delta, the turns and the base delay in ticks are tuning with golden vectors both runtimes read, like the opposition table (D-OPPOSE). Retuning a magnitude is not a contract change; adding a row or changing a row's kind or attribute is.
- **D-RIDERSCALE — One number decides a rider's strength.** The strength is the blow's own final damage multiplier (resistance, weakness and, for a strike, the opposition gap), or for a hazard the intensity figure its damage already used, so a resistant body takes a weaker rider and full resistance takes none. No attribute is read for a rider that the damage did not already read.
- **D-RIDERSTACK — A rider refreshes, never stacks.** A body holds at most one live rider per type; a second of the same type resets its remaining turns and keeps the larger strength; different types coexist. No rider has a cap on how many types a body can hold, because the vocabulary is three.
- **D-RIDERPRICE — The gate prices a rider in full and flags it.** A skill effect that carries a `damage_type` is charged a rider surcharge in the budget and its verdict is flagged `unmodeled` with the name `rider`, because the simulator never models a rider (D-NET: price the unmodeled in full). The simulator does not change.
- **D-RIDERREPLAY — A rider is the authority's and stamps no Event.** It is keyed on the body (D-SAME), written only on the authority (D-AUTH), counted in the body's own turns (D-TICKS) and in ticks for a delay (D-CLOCK), and reads no wall clock or seeded stream (D-WALL); no Event or condition field is added, so a replay without riders is byte-identical.
- **D-BLOWTYPE — A spawn's blow may carry a type.** A spawn, never a persona or a boss in this RFC, may carry an optional `blow_type`, one of `damage_type`'s five, absent meaning untyped; the oracle derives it beside the spawn's resistance, and a reserved `dark` or `light` is valid but inert, as everywhere. Reader-first: ship the oracle on every instance before a game build that sends or reads the field.
- **D-NOFLAGS — This RFC flips no setting.** `ISEKAI_SHAPE_EFFECTS`, the model's `damage_type` exposure and `ISEKAI_ROTATION_MOVES` keep their defaults. E1 reports what turning each on would add; turning one on is a later decision.
- **D-DEFERRED — What an element does beyond a rider is a later RFC.** Terrain interaction between types (water with shock needs a new type), force and knockback beyond what a strike already does, and sliding (excluded by D-SCOPE, so a change to it is the operator's `ARCHITECTURE.md` pull request) are each deferred. `aura` as a general reach primitive stays #775.

## Tickets

### S1 — Contract: the rider table and its golden vectors

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Add the rider table to `contract/schema/common.json` the way the opposition table is a `const` there, and ship golden vectors under `contract/fixtures/` (the pattern of `gap_curve` and `strike_typing`) for the rider's strength, turns and delay at fixed inputs; both runtimes read the one table and prove parity against the vectors. Standing entries it must respect: D-TYPE, D-SPLIT, D-OPPOSE.
- **Scope:** D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK
- **Acceptance:**
  - `common.json` carries the table with exactly the rows `heat`, `chill` and `shock`, each naming its kind and, for an `attr` rider, its attribute, and no row for `dark` or `light`.
  - A fixture holds the magnitudes' golden vectors (strength to delta, turns and delay) including full resistance (no rider), a weakness, and a refresh.
  - The contract round-trip job passes and `contract/README.md` states the table, that the magnitudes are tuning, and what a reader that does not know the table does.

### S2 — Contract: the spawn's blow type

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** A `spawn` in a floor document may carry an optional `blow_type` (`common.json#/$defs/damage_type`), absent meaning untyped, beside its `attributes` and `resist` (`contract/README.md`, "Attributes and resistance on hostiles"); the game's validator and the oracle's model both accept it and a persona and a boss do not carry it. Reader-first: it ships before any producer sets it. Standing entries it must respect: D-TYPE, D-SPLIT.
- **Scope:** D-BLOWTYPE
- **Acceptance:**
  - A spawn with `blow_type` of each of the five values validates on both sides, and an unknown value, a `null` and the key on a persona or boss are refused with distinct codes.
  - A floor without the key is byte-identical in every existing fixture.
  - The README names the deploy order.

### A1 — Oracle: price a typed effect's rider

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** A skill effect that carries a `damage_type` gains a rider the simulator never models, so `oracle/isekai_oracle/skills/budget.py` charges a rider surcharge and the verdict is flagged `unmodeled` with the name `rider` (D-NET), read from the contract's table so the two cannot disagree. The model's `damage_type` exposure stays off (D-NOFLAGS), so no prompt hash moves. Standing entries it must respect: D-BUDGET, D-NET.
- **Scope:** D-RIDERPRICE, D-NOFLAGS
- **Acceptance:**
  - A typed effect's budget total is higher than the same effect untyped, by an amount a test pins, and an untyped effect's total is unchanged.
  - The verdict is flagged `unmodeled` with the name `rider` only for a typed effect, and no recorded invention fixture is re-keyed.
  - `ruff check .`, `ruff format --check .`, `mypy --strict` and `pytest` pass from `oracle/`.

### A2 — Oracle: derive the spawn's blow type

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** The oracle derives each spawn's `resist` (RFC 0012 A2 #690); it derives `blow_type` beside it deterministically from the archetype, with no model call, following the local generator's table in `game/floors/local_floor_generator.gd` (censer-bearer heat, stitched-choir shock) so the two producers agree, and leaves most archetypes untyped. Standing entries it must respect: D-BLOWTYPE, D-PREDICT, D-SPLIT.
- **Scope:** D-BLOWTYPE
- **Acceptance:**
  - Generated floors carry `blow_type` on a bounded share of spawns and never on a persona or boss, pinned by a test over the shipped archetype table.
  - Generation is deterministic for the same seed and the existing floor fixtures are unchanged when the key is absent.
  - The oracle's and the local generator's tables name the same archetypes, pinned by a parity test.

### B1 — Game: the rider on a strike

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** A landed typed strike attaches the table's rider to its target from the one door `StrikeSwing.deal` (`game/combat/strike_swing.gd:98`), as a new static class so `strike_swing.gd` and the files at the gdlint cap stay under it; an `attr` rider is an entry in `Actor.stat_modifiers` that expires on the body's own turns (`game/actors/stat_modifiers.gd:140`). Strength is the blow's final damage multiplier (D-RIDERSCALE) and a repeat refreshes (D-RIDERSTACK). Standing entries it must respect: D-AUTH, D-SAME, D-TICKS, D-WALL.
- **Scope:** D-RIDER, D-RIDERSCALE, D-RIDERSTACK, D-RIDERREPLAY
- **Acceptance:**
  - A landed `chill` strike lowers the target's live `dex` and a `heat` strike its live `con` by the vector's value for the blow's multiplier, and the delta is gone after the vector's turns.
  - An untyped strike, a miss, a reserved type and a fully resistant body attach nothing, and a second same-type blow refreshes instead of stacking.
  - A replay without riders is byte-identical and the shared golden vectors from S1 pass on the game side; a client's copy never writes a rider.

### B2 — Game: the rider on a hazard

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** `HazardTick._tick` (`game/combat/hazard_tick.gd:85`) deals typed damage through the same door once per beat, so a body standing on a typed cell takes the type's rider with the strength its intensity figure already set (D-RIDERSCALE). A standing cell refreshes the rider each beat rather than stacking it. Standing entries it must respect: D-OVERLAY, D-RIDERREPLAY, D-WALL.
- **Scope:** D-RIDER, D-RIDERSCALE, D-RIDERSTACK
- **Acceptance:**
  - A body on a `chill` cell holds one `dex` rider whose remaining turns reset each beat and which lapses its vector's turns after the body leaves the cell.
  - A persona floored at `PERSONA_FLOOR_HP` still takes the rider, and a hazard that deals no damage (resistance 1.0) attaches none.
  - Co-op multiplies hazard beats as it does hazard damage, and a test shows the refresh does not stack across peers.

### B3 — Game: the delay rider

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** A `shock` rider pushes the body's `next_at` back by the table's ticks scaled by the blow's multiplier (D-RIDERSCALE); `TimelineClock.advance` (`game/combat/timeline_clock.gd:59`) already schedules every hostile from `next_at` and `turn_based_combat.gd` reads the player's (`:391`, `:780`), so the plan must first confirm a delayed player simply lets the clock reach more hostile actions before its next decision, and say so if it does not. Standing entries it must respect: D-TURN, D-CLOCK, D-ORDER, D-WALL.
- **Scope:** D-RIDER, D-RIDERSCALE, D-RIDERREPLAY
- **Acceptance:**
  - A shocked hostile's next action lands later by the delay and a shocked player's next decision tick moves by the same, each pinned by a test on the clock.
  - The delay is applied once per landed blow and never moves a body earlier or below the current tick, and a co-op test shows a delayed player does not reorder the other players' queue.
  - A fully resistant body is not delayed.

### B5 — Game: a hostile's typed blow

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S2, B1
- **Context:** A strike's type is chosen in one place, `game/actors/verb_controller.gd:336`, and only a typed skill effect sets it; a hostile whose spawn carries `blow_type` lands blows that carry that engine type through `StrikeSwing.deal`, so resistance and the rider apply to the player the way they apply to a hostile; a player has no `resist` table today, so the player's resistance reads zero and the plan must state that. Standing entries it must respect: D-BLOWTYPE, D-AUTH, D-TYPE.
- **Scope:** D-BLOWTYPE, D-RIDER
- **Acceptance:**
  - A typed-spawn hostile's landed blow stamps its `damage_type` on the Event and attaches the rider to the player, and an untyped spawn's blow is unchanged to the byte.
  - The death frame's killing blow names the type, and the existing floor fixtures still pass.
  - The offline local generator sets `blow_type` from its own table (A2's parity test), and a body without the key behaves exactly as today.

### B4 — Game: show a rider

- **Epic:** III
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** B1, B3
- **Context:** A body with a live rider shows it, as the exhaustion tremor shows exhaustion: a tint per type on the body for the rider's life, and the live deltas on the player's own status; nothing new is sent on the wire because `Actor.stat_modifiers` already replicates. This is presentation and reads no clock (D-WALL). Standing entries it must respect: D-AUTH, D-WALL.
- **Scope:** D-RIDER, D-RIDERREPLAY
- **Acceptance:**
  - A chilled, heated and shocked body each show a distinct mark that clears when its rider ends, on the authority's and a client's copy alike.
  - The mark is driven by the replicated modifier list and a test shows it never writes one.
  - The gdlint caps hold in every touched file.

### E1 — Docs: playtest the riders

- **Epic:** none
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** B2, B3, B4, B5, A2
- **Context:** The magnitudes (base delta, turns, base delay) and A1's surcharge are tuning that play decides; a bot run on fixed seeds and an operator playtest report what each rider does to a floor-0 fight and to the fights after it, and what turning on `ISEKAI_SHAPE_EFFECTS` and the model's `damage_type` exposure would add (D-NOFLAGS).
- **Scope:** D-RIDERTABLE, D-RIDERPRICE, D-NOFLAGS, D-BLOWTYPE
- **Acceptance:**
  - A dated report under `docs/playtests/` covers each of the three riders against a typed-spawn hostile and a hazard cell, with per-seed numbers: turns won or lost, damage taken, and whether a fresh fighter still beats floor 0.
  - It recommends keep or change for each magnitude and for the surcharge, and says whether the typed-spawn share is too high or too low; it decides nothing.
  - It names what each unflipped setting would add.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** E1
- **Context:** Restate D-RIDER, D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK, D-RIDERPRICE, D-RIDERREPLAY and D-BLOWTYPE in `ARCHITECTURE.md` in one pull request, reword D-TYPE by one clause (a type also carries a rider) and cite each as `See [RFC 0014]`; the operator merges this one, and no `confirmed by the operator` line is written unless the operator gave one.
- **Scope:** D-RIDER, D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK, D-RIDERPRICE, D-RIDERREPLAY, D-BLOWTYPE, D-NOFLAGS, D-DEFERRED
- **Acceptance:**
  - Each decision appears once with a See line, and the PR body names every standing entry it rewords.
  - Tuning constants E1 changed are stated as tuning, not contract.
  - D-DEFERRED is recorded as deferred, with sliding named as needing a D-SCOPE change.

## References

- `game/combat/strike_swing.gd:98` — `deal`, the one door typed damage goes through; the rider attaches here (B1, B2, B5).
- `game/combat/hazard_tick.gd:54` — `damage_for`, the hazard's strength figure; `:85` `_tick` (B2).
- `game/combat/attack.gd:65` — `engine_type`; `:75` `resist_for`; `:95` `multiplier_for` (B1, D-RIDERSCALE).
- `game/actors/stat_modifiers.gd:101` — `apply`; `:140` `expire_due`, where a modifier ends on the body's own turns (B1).
- `game/actors/actor.gd:80` — `next_at`, the schedule a delay rider moves (B3); `:102` `stat_modifiers`; `:109` `resist`.
- `game/combat/timeline_clock.gd:25` — `interval`; `:59` `advance` (B3).
- `game/combat/turn_based_combat.gd:391`, `:780` — the player's schedule (B3).
- `game/actors/verb_controller.gd:336` — where a strike's type is chosen today, from a typed skill effect only (B5).
- `game/floors/local_floor_generator.gd:85` — the archetype-to-resistance table A2 mirrors for `blow_type`.
- `contract/schema/common.json` — `$defs/damage_type`, `$defs/opposition` (the precedent for S1's table).
- `contract/fixtures/strike_typing/01_vectors.json`, `contract/fixtures/gap_curve/01_vectors.json` — the golden-vector precedent (S1).
- `contract/README.md` — "Attributes and resistance on hostiles" and "The shape effect, the floor's ambient and resilience" (S2, D-NOFLAGS).
- `oracle/isekai_oracle/skills/budget.py:337` — `_shape_power`, the nearest pricing precedent for an unmodeled form (A1).
- #711, #775, #744, #769 — the design tickets and the non-production switch this RFC builds on.

## Handoff Brief

**Authored:** 2026-11-04 at 71aa1368
**Exit:** 1 sprint block

### Decisions

- **D-1 — A rider is the first thing an element does beyond damage.** Rationale: the operator approved it in chat 2026-11-04 over a status system, force, or terrain interaction, because it reuses existing machinery on a single body and needs no new interpreter. Reverses at: B1's plan review, if the timed-modifier machinery cannot carry a rider on a body that did not fire a skill.
- **D-2 — The table is contract, the magnitudes tuning.** Rationale: D-PREDICT forbids the game owning a rule the oracle prices, and the opposition table is the precedent. Reverses at: S1's plan review.
- **D-3 — One number decides strength.** Rationale: a rider scaled by the blow's own multiplier adds no new read and keeps resistance meaningful. Reverses at: E1, if a rider proves too weak to matter at that scale.
- **D-4 — Epic II exists because nothing in production carries a type.** Rationale: hostiles deal untyped blows and every other route is behind a flag; without a typed spawn a rider never fires. Reverses at: the operator, at sprint-buildout's approval gate, if they would rather ship Epic I and flip a flag later.
- **D-5 — No setting is flipped.** Rationale: the operator keeps the production exposure decision; E1 gives the evidence. Reverses at: never for this RFC.

### Rejected approaches

- **A status system (freeze, paralyse, burn as named states)** — a new interpreter per status and a new piece of replicated state for each; a rider reuses the modifier list.
- **A rider per skill, chosen by the model** — the model does not see `damage_type` in production, and the operator's preference for dynamic derivation is a later step; the fixed table is the interim.
- **Terrain interaction (water with shock, ice with heat)** — needs a new vocabulary entry, which is the breaking direction for a closed enum.
- **Sliding and skating on ice** — D-SCOPE excludes sliding from this milestone.
- **`aura` as a general reach primitive** — the larger problem of #775; a rider needs only the one body a blow touched.
- **Folding the rider into the Event or a condition field** — a replay would change and D-READ would have to widen; a rider stamps nothing.

### Evidence

- See `## References` and *Motivation*; each reference was read on `origin/main` at `71aa1368`.

### Do not re-adjudicate

- **Cut from scope:** terrain interaction between types, force and knockback beyond today's, sliding, `aura` and the other dormant forms, riders on a boss or a persona's blow, a player resistance table, and any setting flip.
- **Deferred:** the magnitudes and the surcharge → E1. Per-skill, model-derived element influence → a later RFC after #711's wider questions. Sliding → an operator `D-SCOPE` pull request.
- **Exit choice:** Exit 1, a sprint block, because the work spans the contract, both runtimes and a docs entry across three epics.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC after the operator approves it; then dispatch by wave. S1 and S2 each edit contract schemas and run in that order; B-lane files near the gdlint cap (`arena.gd`, `turn_based_combat.gd`, `player_actor.gd`) must not grow.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR, including this RFC; E1 needs the operator at the machine; C1 is the operator's `ARCHITECTURE.md` pull request.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: Epics #939 (I), #940 (II), #941 (III). Tickets S1 #942, S2 #943, A1 #944, A2 #945, B1 #946, B2 #947, B3 #948, B5 #949, B4 #950, E1 #951, C1 #952. Pulled in: none.
