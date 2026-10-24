# RFC 0012 — The world that answers

**Date:** 2026-10-14
**Status:** shipped — [v0.9.0](https://github.com/mattwwarren/isekai/milestone/10), issues #674–#708 (+#472 pulled in); C1 #708 merged (#788); open remainder: E1 #707 and epic #676 (milestone still open)
**Project:** isekai (異世界)
**Milestone:** [v0.9.0 — The world that answers](https://github.com/mattwwarren/isekai/milestone/10)
**Issues:** #674–#678 (epics), #679–#708 (tickets); #472 pulled in

## Summary

Six attributes are derived, sent in the refresh frame, validated, and then
dropped. Nothing in the game reads them. A skill's effects can be tradeoffs and
downgrades as the grammar stands, but the game applies only `verb.<verb>.*`
effects, so a drawback is a promise only the balance simulator keeps. Sneak is
said to scale what enemies perceive (D-VERBS) and does not. There is no damage
type, no resistance, no terrain, and no way for anything a skill does to be
seen by the floor it was done on.

This RFC makes stats drive three things with **three shared pieces, not a chain
per stat**. One **gap curve** is a bounded function of an actor's attribute and
the opposition's; perception, interaction and world shaping all call it, and
nothing cascades stat to stat. One closed **type vocabulary** serves four
uses: a damage tag, a body's resistance, a terrain tag, and a readable
condition field. One authority-owned **overlay** is the floor's runtime state:
cells with a type, an intensity and an expiry on the run clock. A shaping
effect writes it, bounded by the gap between the caster's governing attribute
and the cell's resilience. A typed effect rides one of the Thirteen and
inherits that verb's governing attribute, so there is no new mapping table and
no fourteenth verb.

The world answers at three reaches. At **visit** reach, which ships first, an
effect lasts until the player leaves the floor. At **run** reach it lasts
until the run ends. Across **rotations** it only *leans*: the record names
what the last run did to each floor, and the rotation grammar may set a later
floor's ambient type and resilience. Torch the world and the next run can
come up wet, and a later rotation can be more resilient than the last. No
terrain is ever stored or carried.

The rest is what makes this honest. Conditions stop being any-JSON and become
a closed set of typed fields, with world reads allowed only where the oracle
never has to replay them. The gate stops treating a drawback as extra power
and stops pricing a condition it cannot evaluate as cheap. The level-up wait
stays a block and stops being a silent one.

## Motivation

**The stats are inert.** The refresh frame carries an `attributes` object
(`contract/schema/link_message.json:196,233`), validated in the game and then
unread: `game/net/oracle_link.gd` has no reference to it. The one attribute the
game does use is a separate `@export var wis` (`game/actors/player_actor.gd:28`)
that only the Silver Tongue level-up raises, so there are two `wis` values that
never meet. `RedRoll.chance(deficit)` takes no attribute
(`game/combat/red_roll.gd:31`). The only readers of the frame's attributes are
the balance sim and the invention prompt (`oracle/isekai_oracle/invention/prompt.py:141`).
RFC 0005 is the draft that would change that for the red; this RFC does not
touch the red.

**Perception is a contract line with no code behind it.** D-VERBS says sneak
scales the perception radius of enemies and NPCs. Hostile aggro reads a fixed
`aggro_range = 320` (`game/resources/enemy_params.gd:11`), through
`_nearest_opponent_in_aggro_range()` (`game/actors/enemy_square.gd:339,354`,
defined at `:385`). `Actor.perception_multiplier()`
exists (`game/actors/actor.gd:528`) and its only reader is observe's reach
(`game/actors/verb_controller.gd:961`). A sneaking body is noticed exactly as
a standing one is.

**A skill cannot say "worse".** The grammar already allows it: `add` ranges run
negative and `mul` goes below one (`oracle/isekai_oracle/skills/clamps.py:33-47`),
the prompt asks for "varied mechanics and tradeoffs" (`prompt.py:146`), and
`decay_class` says how fast a skill fades unused (`prompt.py:766`). Two things
stop it. The game folds only `verb.<verb>.*` targets; `resource.*`, `attr.*`
and the chain, convert and aura forms are schema-valid and unapplied
(`game/net/effect_interpreter.gd:23-25`). And the budget prices magnitude
only: `abs(log(value))` and `abs(value / span)` (`budget.py:137,142`), so a
drawback is charged as extra power and then scaled toward neutral with
everything else. A downgrade makes a skill more over budget, not less, and the
budget removes the cost it was paid with.

**The gate cannot see how a skill reads the world.** `condition` is one
definition reused by a Motif's `where` and an Effect's `when`
(`contract/schema/common.json:93`, `motif.json:63`, `effect.json:20,56`). Its
`field` is a free string and its `value` is `{}` (`common.json:130-131`), and
the prompt steers the model into nested verb-triple lists. The budget gives
any conditioned effect a flat 0.6 (`budget.py:26,69,75,131`); the balance sim
reads no `when` at all. Across 31 live calls re-judged with the sweep harness
(#659), 17 of 19 `balance_dominant` verdicts carried a `when` that the sim
valued as a permanent buff.

**Nothing on a floor can change.** A floor is rooms, walls and door gaps fixed
at build time (`game/floors/floor_builder.gd:60-75`). D-GROW is the one place
the world grows, and only between rotations, only at generation, and only as
`roster_mix` and `add_standing`. Its refused list ("a new floor event, extra
rooms, a changed respawn timer") is the closest wording to what this RFC adds,
and it names no terrain, no type and no element.

**The level-up is a silent block.** From the level-up until the pick is spent
the body is hard-stopped and hostiles freeze. Live offers have taken
15 to 40 seconds and a few 270 to 376 (#511). The game already prefetches at a
fixed 75% XP (`game/run/run_level_up.gd:31,585`), so what is left is a silent
screen and a lead distance that ignores how long a generation takes.

## Design

### Epic I — Stats become real

A stat has no meaning until something reads it. This epic adds the one reader
every later epic calls: the **gap curve**, a bounded function of
`(actor attribute, opposing attribute)`. It is monotone, equals one half when
the two are equal, and satisfies `gap(a, b) + gap(b, a) = 1`; its scale is
tuning and not contract. It exists twice, in the game and in the oracle's
balance code, with golden vectors both sides round-trip (D-SPLIT: the sim
carries deliberate copies of the game's numbers).

The game starts consuming the refresh frame's `attributes`. It becomes the one
store every gap consumer reads, and the separate `@export var wis` reads
through it so the two never diverge. Which channel writes an attribute (use
today, spending under RFC 0005's proposed D-ATTR) is not this RFC's business:
the curve reads the value.

Hostiles gain attributes on the floor document, because a gap needs another
side. This is the same shape as RFC 0005's S1 and B3, written here so this RFC
does not wait on a draft. If RFC 0005 merges its tickets first, S2 reduces to
adding `resist` and B3 reduces to applying it.

Perception is the first consumer and the smallest: a sneaking or crouching
body scales what a hostile notices by the multiplier the contract already
names. Attribute-scaled notice (the curve over the observer's `wis` and the
target's concealment) follows once B2 has landed, and is a ticket for
hardening to cut, not a decision here.

### Epic II — One type vocabulary

One closed `damage_type` enum, six entries or fewer, with the final list named
at S1's hardening. It is flavor-agnostic by design: D-TRUTH forbids a magic
category, so nothing here is called magic, and a type is only a tag the
Thirteen's effects can carry.

It has four uses and one source of truth: an effect or a strike may carry a
type; a body or archetype carries a signed resistance per type (negative is a
weakness); a terrain cell's type is a member of the same set; and a condition
may read the type of the last event. A strike or effect with no type is
untyped and behaves byte-identically to today.

The model-facing schema is derived from the contract (D-SCHEMA), so exposing
`damage_type` to the model moves the prompt hash. S1 adds the vocabulary and
the optional field without exposing it, so S1 re-keys nothing; A3 is the one
ticket that exposes it and re-records.

### Epic III — Skills trade off and read the world

A skill may cost. The budget nets signed effects by a per-target
good-direction table, because which sign is a buff depends on the target (cost
down, cooldown down and power up are buffs). A drawback pays for power within
the same skill and is never scaled away; an overrun is resolved by scaling the
buff side, so D-BUDGET's "scale, do not reject" is unchanged.

"Not always a power-up" has a second half this RFC does not build. A timed
negative effect (a downgrade for a while) is expressible once `duration` is in
ticks and the game applies `attr.*` and `resource.*`. A downgrade that *worsens
with use or with time* needs a stateful form that the grammar does not have.
That is reserved and listed under Open at hardening.

A condition reads a closed enum of typed fields, each with its own value type;
the any-JSON slot goes away and the response schema derives from the enum.
Event-context fields are legal in a Motif's `where` and an Effect's `when`.
World fields (the type of the last event, the terrain tag at the body's cell,
opponents in reach) are legal in `when` only: the oracle replays events
through the motif engine with no world state (D-PREDICT, D-MOTIF), so a motif
that read the world would match differently on the two sides. No condition may
read an attribute, which is the stat cascade one hop removed.

The gate follows. The simulator evaluates the conditions it models over the
simulated fight's own history. A condition it cannot evaluate (every world
field, until a spatial slice exists) is priced at full power and flagged
`unmodeled` in the recorded verdict, never discounted: otherwise a
world-conditioned effect is the cheapest power in the game and a scorch loop
is free. Effect `duration` and chain `window_ms` move from milliseconds to
ticks and turns (D-WALL), converting once the way D-COOLDOWN did.

### Epic IV — The world answers

The overlay is the floor's first runtime state: a map from cell to
`(type, intensity, expires_at_tick)`. It is owned by the authority (D-AUTH),
replicated through the same discipline as every networked body and snapshotted
to a late joiner (D-JOIN), and measured on the run clock (D-CLOCK, D-WALL). A
run stays a pure function of its seed, so the overlay joins the replay
harness. A stored floor document is never edited (D-FLOOR); the overlay sits
on top of it.

A `shape` effect is one new form in the Effect grammar, added by this RFC and
validated like the others: a type from the vocabulary, a radius, an intensity
and a duration in ticks, each clamped, with a budget weight. The model still
cannot say anything outside the grammar (D-GEN). A cast pays mana and rolls the
red like any verb (D-MANA, D-RED); there is no magic resource. How far it
reaches is bounded by the gap between the caster's governing attribute and the
cell's resilience, a value the floor document carries.

A cell may hurt or help: each beat, a body on a typed cell takes a typed effect
through the same damage path a strike does, so resistance applies. The floor
document gains an optional `ambient` (a type and an intensity) and a
`resilience`, which the game instantiates as the baseline overlay when the
floor is built. These two fields are what a rotation can lean.

Reach is staged. **Visit** ships first: the overlay is cleared when the player
leaves the floor. **Run** follows: it survives leave and return within a run
and clears when the run ends. D-ASCENT's refill restores the roster and not the
terrain at run reach; that is a lean, reversible at hardening. **Across
rotations** nothing about terrain persists. The oracle folds what each run
shaped into the record (D-MEMORY) as bounded counts per floor and type, and a
new rotation-grammar op, `lean`, may set a later floor's `ambient` and
`resilience` inside clamps, behind `ISEKAI_ROTATION_MOVES`, applied only to
floors generated after it lands.

The source is the body. The Chorus names the figure afterwards, as it does for
every skill, and never acts. One lore paragraph, the size of D-WAR's, says the
Descent remembers what was done on a floor and answers it. It mints no
mechanic and gates nothing (D-LORE); `world_flavor` is not changed, so no
fixture re-keys.

### Epic V — The wait is alive

The block stays, and this epic does not touch the pick window: how long a
body may sit on a *presented* menu is #672's, which may rewrite D-ORDER's pick
paragraph on its own pull request. This epic is the wait for the candidates
and changes only what the screen says during it. The oracle reports an
offer's state over the link (queued, thinking, validating) and its observed
generation latency, the game shows that state in the plain register and
updates it, and the prefetch lead is derived from observed latency in place of
a fixed 75% XP. The menu is still the tracker's top three with no padding
(`offer_service.py:400-408` documents the binary switch), because a top-up is a
skill for a figure the dead never noticed and costs another model round
against two shared slots.

## Phasing

| Wave | Track S (contract) | Track A (oracle) | Track B (game) | Track C (docs / eval) |
|------|--------------------|------------------|----------------|-----------------------|
| 0 (seams) | S1 — type vocabulary; S5 — offer status message | A1 — gap curve and vectors; A4 — budget nets signed effects | B1 — sneak scales aggro | |
| 1 | S2 — spawn attributes and resistance; S3 — typed conditions | A10 — send offer status and latency | B2 — consume attributes, expose the gap | |
| 2 | S4 — shape effect, ambient, resilience, shaped event | A2 — derive spawn attributes and resistance | B7 — typed condition evaluator; B12 — alive wait | |
| 3 | | A3 — types in sim, prompt, schema; A5 — sim evaluates conditions; A6 — duration and window in ticks; A7 — shape clamps and budget | B3 — apply spawn attributes; B8 — overlay, visit reach | |
| 4 | | A8 — the record names what a run shaped | B4 — typed strikes and resistance; B6 — apply `attr.*` and `resource.*`; B9 — shape writes the overlay | |
| 5 | | A9 — the `lean` op | B5 — observe reveals weakness; B10 — hazards and terrain reads; B11 — overlay at run reach | L1 — the Descent answers |
| 6 | | | | E1 — evaluation |
| 7 | | | | C1 — decisions into ARCHITECTURE.md |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull
request. D-LEAN rewords the standing D-GROW (its refused list), and D-READ
rewords nothing but changes the grammar D-GEN names; both are marked.

- **D-GAP — One gap curve serves perception, interaction and shaping.** A single bounded function of an actor's attribute and the opposition's: monotone, one half at equality, `gap(a, b) + gap(b, a) = 1`, its scale tuning and not contract. It exists once in the game and once in the oracle's balance code with shared golden vectors. A typed effect inherits the governing attribute of the verb it rides, so there is no new mapping table. This RFC does not change D-RED's odds; RFC 0005's relative red may call the same function.
- **D-TYPE — One closed type vocabulary, four uses.** A `damage_type` enum of six entries or fewer is a strike's or effect's tag, a body's signed resistance, a terrain cell's type and a readable condition field. An untyped strike or effect behaves exactly as before. The model-facing schema is derived (D-SCHEMA) and the prompt hash moves only in the ticket that exposes the field. Nothing here is called magic and no fourteenth verb exists (D-VERBS, D-TRUTH).
- **D-SOURCE — The body is the source, and the Descent answers.** A world-changing effect is a typed effect on one of the Thirteen, paid in mana and rolled in the red like any verb (D-MANA, D-RED). The Chorus names the figure and never acts (D-CHORUS unchanged). One lore paragraph says the Descent remembers what was done on a floor; it mints no mechanic and gates nothing (D-LORE).
- **D-READ — A condition reads a closed enum of typed fields.** *Changes the grammar D-GEN names.* Each field has its own value type; the any-JSON slot is removed and the response schema derives from the enum (D-SCHEMA). Event-context fields are legal in a Motif's `where` and an Effect's `when`. World fields are legal in `when` only, because the oracle replays events without world state (D-PREDICT). No condition reads an attribute. An unknown field is a validation failure and never silently false.
- **D-NET — The gate nets signed effects and prices the unmodeled in full.** Budget power is netted by a per-target good-direction table; a drawback pays for power within its own skill and is never scaled toward neutral, and an overrun scales the buff side (D-BUDGET unchanged in spirit: scale, do not reject). The simulator evaluates the conditions it models and prices every condition it cannot evaluate at full power, flagged `unmodeled` in the recorded verdict. The flat conditional discount of 0.6 is replaced.
- **D-OVERLAY — The floor has one authority-owned, replicated overlay, in tiers.** Cells carry `(type, intensity, expires_at_tick)` on the run clock; only a `shape` effect and the floor's `ambient` write it. It is replicated and snapshotted to late joiners (D-JOIN), is part of the replay harness (D-WALL), and never edits a stored floor (D-FLOOR). Visit reach ships first, run reach second; D-ASCENT's refill restores the roster and not the terrain at run reach. The `shape` effect is one new form in the Effect grammar, clamped and budgeted like the others.
- **D-LEAN — Across rotations the world leans and nothing is carried.** *Rewords the standing D-GROW.* The record (D-MEMORY) names, per floor and type, what the previous run shaped, as bounded counts. The rotation grammar gains one op, `lean`, that sets a later floor's `ambient` and `resilience` inside clamps; it shares the per-rotation move budget, sits behind `ISEKAI_ROTATION_MOVES`, applies only to floors generated after it lands, and a refused reply refuses the whole reply as D-GROW already has it. No terrain, overlay or cell is ever stored in the record or on a floor.
- **D-SAME — A drop is not a death.** A reconnect is the same body in principle, by D-KEEP's own wording that a body ends at a death that keeps nothing. The identity mechanism stays with #499 and #503. This RFC keys all new state on the existing actor id, adds no peer-keyed durability, and holds the overlay as floor state, not body state. Until #499 lands a reconnect still loses stats and skills, as it does today.
- **D-ALIVE — The level-up wait stays a block and stops being silent.** The owed-pick gate is unchanged, and the pick window on a presented menu is outside this decision (#672 owns it and any D-ORDER rewording). The oracle reports an offer's state and its observed latency over the link; the game shows the state in the plain register and derives the prefetch lead from the latency. The menu is the tracker's top three with no top-up (`_select_candidates` stays a binary switch). The wait keeps its D-AUTH bound and its canned fallback.
- **D-NOTICE — A hostile notices through the target's perception multiplier.** *Restates D-VERBS.* A hostile's aggro radius toward a body is scaled by that body's `perception_multiplier()`, which already folds sneak and crouch, so sneak does what D-VERBS says it does. It mints no mechanic and reads no attribute; attribute-scaled notice through the gap curve is a later ticket and not this decision.
- **D-TICKS — Effect time is ticks and turns.** *Restates D-WALL and D-COOLDOWN for effects.* An effect's `duration` and a chain's window are counted in clock ticks or the acting body's own turns, never milliseconds. Stored millisecond values convert once at 700 ms to the turn, rounded up with a minimum of one, the rule D-COOLDOWN used.

**Open at hardening, not decided here:**

- The final type list, six or fewer. S1 names it with the evidence the sweep harness gives.
- A form that worsens with use or with time. It needs state the grammar lacks and is reserved for a later RFC.
- What an all-drawback skill does. The default is that it is legal and priced at zero; A4 may refuse it.
- The run-reach refill rule (roster refills, terrain stays) is a lean, reversible at B11's plan review.
- Hostile attributes: S2 and B3 defer to RFC 0005's S1 and B3 if those merge first.

## Tickets

### S1 — Contract: the damage type vocabulary

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Add a closed `damage_type` enum of six entries or fewer to `contract/schema/common.json`, an optional `damage_type` on a simple effect in `effect.json` and an optional `damage_type` on the strike-resolution Event payload, with golden fixtures with and without it. The model-facing schema is derived (D-SCHEMA), so this ticket must leave the derived schema and the prompt hash unchanged; A3 is the ticket that exposes the field and re-records. If the derivation exposes every contract field automatically, stop and move the field to A3 rather than re-keying here. Both sides round-trip the fixtures with no compatibility shim. Never alongside S3, S4 or A6, which also edit `effect.json` and `common.json`. Also bound by the standing D-SCHEMA.
- **Scope:** D-TYPE
- **Acceptance:**
  - An effect and a strike event each validate with and without `damage_type`, and a type outside the enum is rejected with a distinct code.
  - Both sides round-trip the new fixtures in CI and the drift test passes.
  - The derived model-facing schema and every recorded fixture's prompt hash are byte-identical to before.

### S5 — Contract: the offer status message

- **Epic:** V
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The game nudges the oracle every two seconds while a menu listens (`OracleLink.request_ready_offers`, `run_level_up.gd:146-150`) and hears nothing until an `offer` lands; `link_message.json` has `offer_request`, `offer` and `offer_choice` and no progress. Add an oracle-to-game `offer_status` message with the `offer_id`, a state (queued, thinking, validating) and an optional observed generation latency, with fixtures with and without the latency, so A10 can send it and B12 can show it and size the prefetch lead. Check open tickets that edit `link_message.json` before starting.
- **Scope:** D-ALIVE
- **Acceptance:**
  - An `offer_status` with each state, with and without latency, validates and round-trips on both sides; an unknown state and an empty `offer_id` are each rejected.
  - A game that receives no `offer_status` behaves exactly as it does today.
  - The drift test passes and `game/contract/` is re-synced.

### A1 — Oracle: the gap curve and its golden vectors

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Add the gap curve as a pure function in the oracle's balance code: bounded, monotone, one half at equality, and `gap(a, b) + gap(b, a) = 1`, with its scale a named tuning constant. Write golden input and output vectors under `contract/fixtures/` so the game's twin (B2) asserts the same numbers, since D-SPLIT keeps the runtimes independent. This ticket changes no red odds and no existing sim output.
- **Scope:** D-GAP
- **Acceptance:**
  - The function returns one half at equal attributes, is strictly monotone in the actor's attribute, and satisfies the sum-to-one property across the vector set.
  - The golden vectors round-trip in the oracle's tests and are readable by the game's.
  - No existing balance verdict, fixture or recorded sweep changes.

### A4 — Oracle: the budget nets signed effects

- **Epic:** III
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** `normalize_effect` prices magnitude with `abs(...)` (`budget.py:137,142`), so a drawback adds power and `scale_toward_neutral` then shrinks it with everything else. Add a per-target good-direction table (cost down, cooldown down, power up are buffs) and net the priced total by it, floored at zero. An overrun scales the buff side only and never weakens a drawback, which keeps D-BUDGET's "scale, do not reject". What an all-drawback skill does is a hardening call; the default is that it is legal and priced at zero. Also bound by the standing D-BUDGET.
- **Scope:** D-NET
- **Acceptance:**
  - A skill with a power buff and a cost increase prices below the same buff alone, and never below zero.
  - An over-budget skill with a drawback scales its buffs and leaves the drawback value untouched.
  - A skill with no drawback prices and scales byte-identically to before, over the recorded fixture set.

### B1 — Game: sneak and crouch scale what a hostile notices

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-VERBS says sneak scales the perception radius of enemies, but `_nearest_opponent_in_aggro_range()` (called at `enemy_square.gd:339,354`, defined at `:385`, passing `enemy_params.aggro_range` to `_nearest_opponent_at` at `:412`) ignores `Actor.perception_multiplier()` (`actor.gd:528`). Scale the aggro radius a hostile uses toward a target by that target's `perception_multiplier()`, which already folds sneak and crouch. No contract change and no attribute read; this restores D-VERBS as written. Authority-side, so a peer cannot choose its own notice. Also bound by the standing D-VERBS, D-AUTH.
- **Scope:** D-NOTICE
- **Acceptance:**
  - A hostile with a target between the scaled and the unscaled aggro radius stays idle against a sneaking body and aggros a standing one.
  - Crouch uses its own multiplier and the two do not stack beyond what `perception_multiplier()` already folds.
  - A run with no sneaking body produces an event sequence identical to before, under the replay harness.

### S2 — Contract: attributes and resistance on spawns, bosses and personas

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** A gap needs another side and no hostile has attributes today (`contract/schema/floor.json`, spawn carries `hp_max` and `strike_power` only). Add an optional attribute block of the six attributes and an optional `resist` map from `damage_type` to a signed number, negative meaning weak, in the closed range S1 names, to spawn, boss and persona definitions, with fixtures with and without. This is the shape of RFC 0005's S1; if that has merged, this ticket reduces to adding `resist`.
- **Scope:** D-GAP, D-TYPE
- **Acceptance:**
  - A spawn with attributes and resistance validates and round-trips, and one with neither still validates.
  - An attribute outside the scale and a resistance outside the range are each rejected with a distinct code.
  - The drift test passes, and a stored floor document without the block is still served byte-identically.

### S3 — Contract: typed conditions

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `condition` is one definition shared by Motif `where` and Effect `when` (`common.json:93`, `motif.json:63`, `effect.json:20,56`), with a free-string `field` and a `{}` value (`common.json:130-131`). Grep every consumer first, including shipped motif YAML and the validator. Replace it with a closed field enum and a value type per field, all derived into the response schema, with world fields (last event's type, terrain tag at the body's cell, opponents in reach) legal under `when` only. Migrate every shipped motif and fixture in this ticket with no shim. Never alongside S1 or S4. Also bound by the standing D-MOTIF.
- **Scope:** D-READ, D-TYPE
- **Acceptance:**
  - A condition on each field with a matching value type validates and round-trips; a wrong value type and an unknown field are each rejected with a distinct code.
  - A world field under a Motif `where` is rejected and under an Effect `when` is accepted.
  - Every shipped motif and fixture is migrated, the drift test passes, and `game/contract/` is re-synced.

### A6 — Oracle: effect duration and chain window in ticks and turns

- **Epic:** III
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S4
- **Context:** Effect `duration` and chain `window_ms` are still milliseconds after D-WINDOW and D-WALL (`effect.json:22,33`, `clamps.py:58`). Move both to ticks and turns in the contract and the clamps, converting stored values once at 700 ms to the turn, rounded up with a minimum of one, the same rule D-COOLDOWN used. Migrate stored skills and every fixture in this ticket. Never alongside S1, S3 or S4, which also edit `effect.json`; S4's `shape` duration is written in ticks already. Also bound by the standing D-WALL, D-COOLDOWN.
- **Scope:** D-TICKS
- **Acceptance:**
  - No effect or chain field carries a millisecond unit in the contract, the clamps or the budget.
  - A stored skill's converted durations match the 700 ms rule, and a skill left with no valid effect is quarantined as D-WINDOW does.
  - The budget's duration discount reads the same fixtures to the same totals as before for instant and timed effects.

### A10 — Oracle: report offer progress and latency

- **Epic:** V
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S5
- **Context:** The oracle knows whether an offer is queued, thinking or validating and how long recent generations took, and says none of it. Send S5's `offer_status` for each in-flight offer when the game's nudge arrives, from the offer service, and keep a bounded rolling latency of finished generations. Latency is wall time and is presentation only: no gameplay decision reads it, and the code says so where it reads the clock (D-WALL). The model-slot priority (#656, #663) is unchanged. Also bound by the standing D-WALL.
- **Scope:** D-ALIVE
- **Acceptance:**
  - A nudge during each phase is answered with the matching state for that `offer_id`, and a nudge after the answer sends none.
  - The reported latency is bounded and is absent until one generation has finished.
  - No model call, slot order or offer deadline changes.

### B2 — Game: consume the attributes frame and expose the gap

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** A1
- **Context:** The refresh frame's `attributes` is validated in `contract_link_checks.gd` and dropped; `game/net/oracle_link.gd` never reads it. Store it on the actor as the single attribute store, make `player_actor.gd`'s `@export var wis` read through it so there is one `wis`, and add the gap curve with A1's vectors. Which channel writes an attribute is unchanged (use today). Authority-side; peers receive the value the authority holds. Also bound by the standing D-AUTH, D-ATTR.
- **Scope:** D-GAP
- **Acceptance:**
  - After a refresh frame an actor's attributes equal the frame's values, and a frame without them leaves the prior values.
  - There is one `wis`: the level-up path and the frame write the same store.
  - The game's gap function returns A1's golden vectors exactly.

### S4 — Contract: the shape effect, the floor's ambient and resilience, and the shaped event

- **Epic:** IV
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S1, S3
- **Context:** Add `shape` to the Effect grammar: a `damage_type`, a radius, an intensity and a duration in ticks, each with a clamp. Add optional `ambient` (type and intensity) and `resilience` to the floor document, and a `world_shaped` Event payload (floor, type, cell count, tick) so the one-event-stream rule holds (D-TURN). Grep every consumer of event kinds first; credit and motif detection must ignore the new kind unless a shipped motif names it. Fixtures with and without each field; no shim. Never alongside S3. Also bound by the standing D-GEN.
- **Scope:** D-OVERLAY, D-TYPE
- **Acceptance:**
  - A shape effect, a floor with `ambient` and `resilience`, and a `world_shaped` event each validate and round-trip, and each is also valid when absent.
  - A shape effect with a radius or intensity outside its clamp is rejected with a distinct code.
  - The drift test passes, `game/contract/` is re-synced, and credit is unchanged over the existing replay fixtures.

### A2 — Oracle: derive spawn attributes and resistance

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Floor generation fills the spawn attribute block and `resist` from the floor and archetype, using `keyed_random(seed, floor, kind, entity_id)` per entity and never the shared per-floor stream, so inserting a field shifts nothing (`oracle/CLAUDE.md`, Floors). A stored floor is never edited; fill-on-read leaves an absent block absent. Resistance is archetype data, not model output. Calibrate attributes so a neutral player against a floor-zero hostile sits near equality. Also bound by the standing D-FLOOR, D-FODDER.
- **Scope:** D-GAP, D-TYPE
- **Acceptance:**
  - Generating the same floor twice yields identical attributes and resistance, and inserting the block shifts no existing per-entity draw.
  - A previously stored floor reads back with the block still absent.
  - Floors zero to four carry resistance only where the archetype names it, and the distribution is reported in the PR.

### B7 — Game: evaluate typed conditions

- **Epic:** III
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S3
- **Context:** The game's `when` evaluator reads event context by free string. Evaluate S3's closed field enum with typed values, and author the condition-evaluation golden vectors under `contract/fixtures/` that the oracle's evaluator (A5) reads, so the two cannot drift. World fields evaluate against what the authority holds and return false, never an error, when the thing they read does not yet exist (no overlay until B8). An unknown field is refused at validation and never reaches evaluation. Also bound by the standing D-AUTH, D-SPLIT.
- **Scope:** D-READ
- **Acceptance:**
  - Each field's evaluator returns the shared golden vectors' results exactly.
  - A world field with no overlay present evaluates false and the skill still resolves.
  - A shipped motif's `where` is evaluated identically to before.

### B12 — Game: the alive wait and the derived prefetch lead

- **Epic:** V
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A10
- **Context:** While a pick is owed and the oracle has not answered, the block shows nothing that changes. Show A10's `offer_status` state in the plain register (D-CARD: UI explains without stating) and update it on every status message. Derive the prefetch lead from the reported latency in place of the fixed `PREFETCH_PERCENT` of 75 (`run_level_up.gd:31`), keeping 75 as the fallback when no latency has been reported. The owed-pick gate, the wait-for-candidates bound and the canned fallback are unchanged; the pick window on a presented menu is #672's and this ticket does not edit `_poll_pick_window`, `_settle_unpicked` or `_auto_spend_pick`. Also bound by the standing D-AUTH, D-CARD.
- **Scope:** D-ALIVE
- **Acceptance:**
  - Within one nudge of owing a pick the screen shows a state, and the state changes as the oracle's does.
  - With a reported latency of L the prefetch fires earlier than 75% by an amount that grows with L, and with none it fires at 75%.
  - A run with the oracle unreachable behaves exactly as before: canned upgrades at the existing bound.

### A3 — Oracle: types in the sim, the prompt, the schema and the budget

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S1, S2
- **Context:** Apply a target's resistance in the sim's damage step, expose the optional `damage_type` on effects to the model through the derived schema, steer the prompt to use it sparingly, and re-record the fixtures the prompt hash moves. Re-recording needs the live model on the operator's machine and is the one step that cannot run in CI (D-LLM). Report generated output against the evaluation rubric, which keeps schema-valid, engine-valid, balanced and implemented-or-reachable separate. Also bound by the standing D-SCHEMA, D-SIM, D-LLM.
- **Scope:** D-TYPE
- **Acceptance:**
  - The derived response schema lists exactly the vocabulary, and every recorded fixture is re-keyed and passes.
  - A typed strike against a resistant target resolves lower in the sim than the same strike untyped, and an untyped strike is unchanged.
  - A sweep report under `docs/evaluations/` gives the typed-effect rate per rubric layer from the N-sample harness (#659).

### A5 — Oracle: the sim evaluates the conditions it models

- **Epic:** III
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S3, A4, B7
- **Context:** `balance/` reads no `when`, so a skill with `strike.power +2 when last_verbs in [[strike,strike,strike]]` is valued as a permanent +2. Evaluate conditions over the simulated fight's own history for every field the sim models, against the evaluator vectors B7 authored. A condition naming any unmodeled field is priced at full power and the recorded verdict is flagged `unmodeled`. Replace `CONDITIONAL_DISCOUNT = 0.6` (`budget.py:26`) with the measured hold fraction where the field is modeled and 1.0 where it is not; the choice of where the hold fraction is computed is a hardening call. Also bound by the standing D-SIM.
- **Scope:** D-NET, D-READ
- **Acceptance:**
  - A `last_verbs` condition that holds in k of n simulated turns is priced by that fraction, and a world-field condition is priced at full and flagged.
  - Re-running the recorded fixture set reports how many `balance_dominant` verdicts change, in the PR.
  - In `record` mode the flag is logged with the verdict and nothing refuses that did not before.

### A7 — Oracle: the shape effect's clamps, budget weight and sim stance

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S4, A4
- **Context:** Give the `shape` form clamps on radius, intensity and duration, and a budget weight priced by intensity, radius and duration, with timed effects discounted as `TIMED_DISCOUNT` already does. The sim has no spatial model (D-SIM), so a shape effect is flagged `unmodeled` and priced at full by D-NET; this ticket states that stance in the sim's docstring rather than building a spatial slice. The invention prompt may offer the form only once B9 has landed. Also bound by the standing D-BUDGET, D-SIM.
- **Scope:** D-OVERLAY, D-NET
- **Acceptance:**
  - A shape effect inside its clamps validates, one outside is rejected, and an over-budget one scales toward neutral like any other.
  - The sim flags a shape effect `unmodeled` and prices it at full.
  - The prompt does not offer the form until a flag B9 sets is on, and no fixture re-keys while it is off.

### B3 — Game: apply spawn attributes and resistance to hostiles

- **Epic:** I
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S2, B2, A2
- **Context:** Hostiles are built from `hp_max` and `strike_power` and nothing else. Apply the spawn's attribute block and `resist` to the hostile's actor on the authority, including the deterministic offline floor mirror from floor three onward so the playground stays playable without an oracle (D-FLOOR). A spawn without the block keeps today's neutral values. This is RFC 0005's B3; if it has merged this ticket reduces to applying `resist`. Also bound by the standing D-FLOOR, D-JOIN.
- **Scope:** D-GAP, D-TYPE
- **Acceptance:**
  - A spawn with attributes produces a hostile whose gap against a player equals A1's vectors, on the authority and on a late joiner.
  - A spawn without the block produces a hostile identical to before.
  - The offline mirror produces the same fields deterministically from the seed.

### B6 — Game: apply `attr.*` and `resource.*` effects with turn durations

- **Epic:** III
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** A6, B2
- **Context:** `effect_interpreter.gd` folds only `verb.<verb>.*` targets; `resource.*` and `attr.*` are schema-valid and unapplied (`:23-25`). Apply them as timed modifiers on the actor, counted in the actor's own turns (D-COOLDOWN, D-WALL), so a tradeoff or a timed downgrade is real. Chain, convert and aura stay unapplied and the header comment says so. Attribute adds stay inside the clamp (-5 to 10) and are never multiplied. Authority-side and replicated with the actor. Also bound by the standing D-WALL, D-AUTH.
- **Scope:** D-NET, D-TICKS
- **Acceptance:**
  - A skill with `attr.str -3` for three turns lowers the body's `str` and restores it exactly on the third own turn; `resource.mana.max` behaves the same.
  - Two timed modifiers on one attribute compose in `skills_for` order and expire independently.
  - A reconnecting body holds no new peer-keyed state beyond its actor's modifiers (D-SAME), and the replay harness is unchanged for runs with no such skill.

### B8 — Game: the overlay at visit reach

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S4
- **Context:** Add the authority-owned per-floor overlay: cells of `(type, intensity, expires_at_tick)` on the run clock, written only on the authority behind an explicit guard (D-AUTH), created and replicated through the same discipline as a networked body and snapshotted to a late joiner (D-JOIN). It is seeded from the floor's `ambient` at build and cleared when the player leaves the floor. A stored floor document is never edited (D-FLOOR). No effect writes it yet; B9 does. Also bound by the standing D-AUTH, D-JOIN, D-FLOOR, D-WALL.
- **Scope:** D-OVERLAY
- **Acceptance:**
  - A floor with `ambient` builds with the baseline overlay on every peer, and a joiner after the build sees the same cells.
  - A cell expires on its tick on the run clock and never on wall time; the replay harness is identical for floors with no overlay.
  - Leaving the floor clears it, and a peer cannot write a cell.

### A8 — Oracle: the record names what a run shaped

- **Epic:** IV
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** S4
- **Context:** Fold `world_shaped` events into the run's record (D-MEMORY) as bounded counts per floor and type, at ingest, replay-safe so a replayed event changes nothing. The record is cut at its character limit and rendered as one sorted deterministic section; no raw event is archived and the invention prompt never sees it. Nothing about terrain is stored beyond the counts. Also bound by the standing D-MEMORY, D-RUN.
- **Scope:** D-LEAN
- **Acceptance:**
  - Two `world_shaped` events for one floor and type fold to one count of two, and a replayed frame changes nothing.
  - The record stays within `MAX_RECORD_CHARS` with the new section present, and renders identically for identical inputs.
  - The invention prompt's text and hash are unchanged.

### B4 — Game: typed strikes and resistance

- **Epic:** II
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** S1, B3
- **Context:** `Attack` carries no type and damage is strike power times the block multiplier, gated by i-frames, height and parry (`verb_controller.gd`, the strike path). Add an optional `damage_type` to `game/combat/attack.gd` and apply the target's resistance in that same path, so block, parry and i-frames still compose. The event records the type and the resistance applied so the oracle's sim and credit see the same facts. An untyped attack is unchanged. Also bound by the standing D-AUTH, D-TURN.
- **Scope:** D-TYPE
- **Acceptance:**
  - A typed strike against resist 0.5 deals half the untyped damage, against a weakness of -0.5 deals one and a half times, under the existing rounding rule.
  - An untyped strike produces an event sequence identical to before under the replay harness.
  - The strike event carries `damage_type` and the resistance applied.

### B9 — Game: a shape effect writes the overlay, bounded by the gap

- **Epic:** IV
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** B8, B7, A7
- **Context:** Apply a `shape` effect on the authority: it pays mana and rolls the red like any verb, then writes cells inside its radius with the effect's type, with intensity bounded by `gap(caster's governing attribute, floor resilience)`. The governing attribute is the one of the verb the effect rides. It emits a `world_shaped` event. An effect that would exceed the cell budget per floor is capped, not refused (D-BUDGET's spirit). Sets the flag A7's prompt gate reads. Also bound by the standing D-MANA, D-RED.
- **Scope:** D-OVERLAY, D-GAP, D-SOURCE
- **Acceptance:**
  - A shape cast at a given attribute against a floor of low resilience writes a larger or more intense region than the same cast against high resilience.
  - A cast in the red can fail and write nothing, and the event records the roll.
  - Every written cell is on the run clock, replicated, and one `world_shaped` event is emitted per cast.

### B5 — Game: observe reveals a body's weakness

- **Epic:** II
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B4
- **Context:** Observe is cheap and reveals will, disposition and attention (D-SOCIAL). Extend it to reveal the one type a body is most weak to, in the plain register as a word and never a number (D-VITALS: no stat screen). A body with no weakness reveals nothing extra. Authority decides what is revealed, and the revealed fact is the same one B4 applies. Also bound by the standing D-SOCIAL, D-VITALS.
- **Scope:** D-TYPE
- **Acceptance:**
  - Observing a body with a weakness shows its type as a word on every peer, and no number appears.
  - Observing a body with none shows exactly what it showed before.
  - The word shown is the type B4 would deal extra damage with.

### B10 — Game: typed hazards and terrain reads

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B9, B7, B4
- **Context:** Each beat, a body standing on a cell whose type is hazardous takes a typed effect through B4's damage path, so resistance applies and a hazard can be a weakness. Add the terrain tag at the body's cell and the type of the last event to B7's evaluator as the world fields S3 named. A cell's intensity scales the effect through the gap curve, not through a per-type table. A hazard never reads an attribute directly.
- **Scope:** D-OVERLAY, D-READ, D-TYPE, D-GAP
- **Acceptance:**
  - A body on a hazardous cell takes the typed effect once per beat and a resistant one takes less.
  - `when terrain = <type>` is true on such a cell and false off it, on the authority and on a peer.
  - A cell with expired ticks no longer applies and no longer reads true.

### B11 — Game: the overlay at run reach

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B8, B9
- **Context:** Keep a floor's overlay across leave and return within a run and clear it when the run ends. D-ASCENT's refill restores the roster and not the terrain; this is a lean the plan review may reverse. A late joiner or a reconnecting body receives the snapshot of the floor it enters. Cells keep expiring on the run clock while the floor is left, since the clock is the run's. Also bound by the standing D-ASCENT, D-JOIN.
- **Scope:** D-OVERLAY, D-SAME
- **Acceptance:**
  - Leaving a floor with live cells and returning shows the surviving cells, and expired ones are gone.
  - A refill restores the roster and leaves the terrain.
  - A new run starts with only the floor's `ambient`, and a run that ends clears every cell.

### A9 — Oracle: the `lean` rotation op

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** A8, S4
- **Context:** Add `lean` to the rotation grammar (`contract/schema/rotation.json`): a floor's `ambient` type and intensity and its `resilience`, each inside a clamp. It shares the per-rotation move budget, sits behind `ISEKAI_ROTATION_MOVES`, and the whole reply is refused if any move is, as D-GROW has it. It applies only to floors generated after it lands and never edits a stored floor. The prompt reads the record's shaped counts and is asked for a lean, not told the opposite of fire. Recorded fixtures only (D-LLM). Never alongside another edit to `rotation.json`. Also bound by the standing D-GROW, D-MEMORY, D-LLM.
- **Scope:** D-LEAN
- **Acceptance:**
  - A valid `lean` reply stores and applies to a floor generated afterward, and not to a floor already stored.
  - An `ambient` outside the vocabulary, an intensity or resilience outside its clamp, and a reply over the move budget are each refused whole with a distinct code.
  - With a record that names no shaping, no lean is requested; with the setting off, stored leans still apply.

### L1 — Docs: the Descent answers

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** none
- **Context:** Add one paragraph to `docs/lore/0003-the-account-from-above.md`, the size of D-WAR's, saying the Descent remembers what was done on a floor and answers it, consistent with lore 0001's "a floor refills itself out of its own memory". Read lore 0002 first. It mints no mechanic, no cosmology and no magnitude in flavor (lore 0001 writing rule 4), and `world_flavor` is not changed, so no fixture re-keys. Also bound by the standing D-LORE, D-CHORUS.
- **Scope:** D-SOURCE
- **Acceptance:**
  - The paragraph names no number, no new party and no power, and the Chorus does not act in it.
  - `world_flavor` and every recorded prompt hash are byte-identical to before.
  - It gates nothing: no validator or prompt cites it as a constraint.

### E1 — Oracle: an evaluation of typed, traded-off and conditioned skills

- **Epic:** III
- **Wave:** 6
- **Sprint:** 4
- **Depends on:** A3, A5, A7
- **Context:** After A3, A5 and A7, run the N-sample sweep harness (`docs/evaluations/README.md`, "re-running a sweep") and report, against the rubric, how often a generated skill is typed, carries a drawback, carries a condition, and is flagged `unmodeled`, at schema-valid, engine-valid, balanced and implemented-or-reachable separately. Report whether a drawback skill is chosen less often from the offer menu. Evidence for a decision, never the decision.
- **Scope:** D-TYPE, D-NET, D-READ
- **Acceptance:**
  - A dated report under `docs/evaluations/` states each rate per rubric layer with its sample size.
  - It reports the share of `balance_dominant` verdicts that carry a condition before and after A5.
  - It lists what a play export shows that the sweep does not.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 7
- **Sprint:** 4
- **Depends on:** B9, B10, B11, A9, B12, E1
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` in one pull request: add D-GAP, D-TYPE, D-SOURCE, D-READ, D-NET, D-OVERLAY, D-LEAN, D-NOTICE, D-TICKS and D-ALIVE, reword D-GROW's refused list for D-LEAN, note D-SAME under D-KEEP, and cite each as `See [RFC 0012]`. The operator merges this pull request; an agent never merges it, never commits to the file on main, and never writes a `confirmed by the operator` line. Start only after RFC 0005's and RFC 0010's C1 have merged, since all three edit the same file.
- **Scope:** D-GAP, D-TYPE, D-SOURCE, D-READ, D-NET, D-OVERLAY, D-LEAN, D-SAME, D-ALIVE
- **Acceptance:**
  - Each decision appears once with a See line, and D-GROW's reworded paragraph keeps its validated-moves and refusal rules.
  - No `confirmed by the operator` line is present unless the operator gave one in the conversation or on the pull request.
  - The pull request body names every standing entry it rewords and the one it only notes.

## References

- `game/resources/enemy_params.gd:11` — `aggro_range = 320`, the fixed radius B1 scales
- `game/actors/enemy_square.gd:339,354,385,412` — the two aggro reads, `_nearest_opponent_in_aggro_range()`, and `_nearest_opponent_at(reach)`
- `game/actors/actor.gd:528` — `perception_multiplier()`, folding sneak and crouch, read only by observe
- `game/actors/verb_controller.gd:961` — the only reader of the perception multiplier today
- `game/resources/movement_params.gd:10` — `sneak_perception_multiplier`, the value D-VERBS names
- `game/actors/player_actor.gd:28` — the separate `@export var wis` that B2 folds into the one store
- `game/combat/red_roll.gd:31` — `chance(deficit)`, takes no attribute and is not changed here
- `game/net/effect_interpreter.gd:23-25` — only `verb.<verb>.*` folded; `resource.*`, `attr.*` and the other forms unapplied
- `game/run/run_level_up.gd:31,585` — `PREFETCH_PERCENT` and `_maybe_prefetch_offer`
- `contract/schema/link_message.json:196,233` — the `attributes` object on the refresh frame
- `contract/schema/common.json:93,130-131` — the shared `condition`, its free-string `field` and `{}` value
- `contract/schema/effect.json:20,22,33,56` — `when`, `duration` and `window_ms`
- `contract/schema/motif.json:63` — Motif `where`, the other consumer of `condition`
- `oracle/isekai_oracle/skills/clamps.py:33-47,58` — signed `add` ranges and the millisecond chain window
- `oracle/isekai_oracle/skills/budget.py:26,65-75,131,137,142` — the flat 0.6, magnitude-only power, and the conditional discount
- `oracle/isekai_oracle/invention/prompt.py:146,766` — "tradeoffs" and `decay_class`
- `oracle/isekai_oracle/services/offer_service.py:78,211,400-408` — `request_offer`'s `prefetch`, its race guard, and the binary-switch candidate selection
- `ARCHITECTURE.md` D-GROW, D-KEEP, D-VERBS, D-BUDGET — the entries this RFC extends, rewords or notes
- `docs/lore/0001-the-one-truth.md:168,334-335` — the Chorus "cannot act", and a floor that "refills itself out of its own memory"
- `docs/rfcs/0005-the-gap-the-clock-and-the-descent.md` — the draft whose S1 and B3 this RFC mirrors and defers to
- #499, #503 — identity; #511 — prefetch; #659 — the sweep harness; #660, #663, #664, #665 — the level-up display and its windows

## Handoff Brief

**Authored:** 2026-10-14 at 64c5e69f
**Exit:** 1 sprint block

### Decisions

- **D-1 — The overlay reaches visit first, run second, and rotations only lean.** Rationale: with no world render layer, terrain permanence means little today; the operator wants the run ideally, and "the only influence across rotations" is a lean. Reverses at: B11's plan review for the refill rule, never for the lean.
- **D-2 — The body is the source and the Descent answers.** Rationale: no new party, no D-CHORUS or D-TRUTH reword, and the Rote as source would spend lore 0001's "entirely our own". Reverses at: never for this RFC.
- **D-3 — Conditions read a closed enum of typed fields, staged.** Rationale: reactive skills need world reads, the oracle cannot validate what it cannot enumerate, and attribute reads reopen the stat cascade. Reverses at: S3's plan review if a shipped motif cannot migrate.
- **D-4 — A reconnect is the same body in principle, mechanism deferred.** Rationale: D-KEEP's own wording; #499 and #503 own identity and are not for dispatch. Reverses at: when #499 lands.
- **D-5 — The gate evaluates what it models and prices the rest at full.** Rationale: record mode wants honest numbers, and a discounted unmodeled condition makes world-conditioned effects free. Reverses at: A5's report if the hold fraction is not computable pre-sim.
- **D-6 — The level-up wait stays a block, becomes alive, and takes no top-up.** Rationale: the operator minds a silent wait and not a long one; a top-up pads with figure-less skills and lengthens the wait. Reverses at: B12's playtest if the screen is not enough.
- **D-7 — One gap curve, one type vocabulary, one overlay.** Rationale: the operator's direction, "design systems, not implementations"; per-stat chains cascade into a balance chase. Reverses at: never for this RFC.

### Rejected approaches

- **The Rote as the source of world change** — makes a player's own invention the villain's act and spends the fourth line.
- **Terrain persisting across rotations** — a stored floor is immutable and the oracle's record folds events, not terrain; a lean through D-GROW already carries the intent.
- **A top-up to three choices** — figure-less candidates against D-CHORUS, another model round against two shared slots, and a reversal of a documented binary switch.
- **A non-blocking pick** — rewrites D-ORDER's owed-pick gate and #610's unattended spend for a fix an alive wait already makes.
- **A flat sim discount for conditions** — false precision both ways; it leaves the 17-of-19 pattern.
- **Stopping the prompt from asking for conditions** — removes reactive skills and the grammar still accepts them.
- **Open reads with an any-JSON value** — unvalidatable, and a way back to attribute reads.
- **An identity epic in this RFC** — #499 and #503 need their own design first, and a held credential sits near D-SCOPE's no save slots.
- **A bespoke effect chain per attribute** (dex to speed to hits to more enemies) — the cascade the operator named.
- **A fourteenth "magic" verb** — D-VERBS and D-TRUTH.

### Evidence

- See `## References` and *Motivation*.

### Do not re-adjudicate

- **Cut from scope:** a spatial slice in the sim, chain, convert and aura application, a form that worsens with use, attribute-scaled notice beyond B1, the identity mechanism, any change to the red's odds.
- **Deferred:** the final type list → S1's hardening. Hostile attributes → RFC 0005's S1 and B3 if they merge first. The run-reach refill rule → B11's plan review. What an all-drawback skill does → A4's hardening.
- **Exit choice:** Exit 1, a sprint block like RFC 0010 and 0011, because the work needs a milestone and five epics. Stop at the RFC and the ticket list; the orchestrator queues.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC after the operator approves it; dispatch order follows the waves, with S1, S3, S4 and A6 strictly in that order because all four edit `common.json` or `effect.json`.
- **Gates:** sprint-buildout's Approve/Abort; S1's type list; A3's re-record on the operator's machine; C1 only after RFC 0005's and RFC 0010's C1; the operator merges every `ARCHITECTURE.md` pull request. Epic IV (S4 through L1) is ticket-hardened before dispatch.
- **Terminal state:** thirty tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: Epics #674 (I), #675 (II), #676 (III), #677 (IV), #678 (V). Tickets S1 #679, S5 #680, A1 #681, A4 #682, B1 #683, S2 #684, S3 #685, A6 #686, A10 #687, B2 #688, S4 #689, A2 #690, B7 #691, B12 #692, A3 #693, A5 #694, A7 #695, B3 #696, B6 #697, B8 #698, A8 #699, B4 #700, B9 #701, B5 #702, B10 #703, B11 #704, A9 #705, L1 #706, E1 #707, C1 #708. Pulled in: #472 (decided by A6, option a).
