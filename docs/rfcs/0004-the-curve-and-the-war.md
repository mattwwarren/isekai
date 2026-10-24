# RFC 0004 — The curve, the red, and the war

**Date:** 2026-09-14
**Status:** shipped — approved 2026-09-15 (#172); [v0.2.0](https://github.com/mattwwarren/isekai/milestone/2) closed, issues #173–#194; open remainder: the backlash pool A6 #193 and B7 #194 (open, in "Debt & bugs"); B6 #192 closed not planned
**Project:** isekai (異世界)
**Milestone:** [v0.2.0 — The curve, the red, and the war](https://github.com/mattwwarren/isekai/milestone/2)
**Issues:** Epics #173 (I), #174 (II), #175 (III), #176 (IV). Tickets S1 #177, S2 #178, S4 #179, A1 #180, B1 #181, C1 #182, A4 #183, B4 #184, A2 #185, B2 #186, B5 #187, A3 #188, B3 #189, S3 #190, A5 #191, B6 #192, A6 #193, B7 #194.

## Summary

The first playtests with a live loop (#156) found that floor one is a coin
flip. Every actor in the game has 100 HP and 100 will, strike power is 12 for
everyone, and a spawn's `telegraph_tier` changes only how long its wind-up is,
never how much it can take. So a husk takes nine hits and gives nine back,
and the floor generators put a boss on every floor from the first. There is no
curve; there is one number, and whoever lands the ninth hit wins.

This RFC gives the descent a shape, and it does it in the game's own terms.
Early floors are wide, flat, and full of cannon fodder: bodies that die in three
hits and need twelve to kill you, so the verbs can be learned on something that
cannot punish a mistake. Bosses arrive on a cadence, every tenth floor, with
minibosses on the fives between them, so a player meets the first real fight
after the oracle has had a hundred events to read. A player's own HP and will
grow the way everything else in this game grows: from use. Taking blows and
surviving them credits vitality; dealing and taking will damage credits resolve;
both feed maximum HP and will through the same logistic credit and the same
refresh frame that carry verb proficiency, so there is still no stat screen,
only a body that has been through things. Heal on kill (#150) stays at full
through the fodder floors and thins as bosses appear, and the number moves onto
the floor document so the oracle can tune it per floor.

Stamina goes. A bar that refills while you stand still is a real-time rule in a
game that launches turn-based, and it is a bar, not a trait. In its place every
actor carries mana: a pool that verbs spend in combat, that grows with dexterity
so a fast body does more before it runs dry, and that nothing refills except
meditation on neutral ground, which is the hub and any floor you have cleared.
Running dry does not stop you. Any verb can be attempted in the red, and each
attempt is a roll whose odds fall the deeper the deficit goes; the verb's
governing attribute decides how steeply, and luck bends the curve. A brute can
put a club through a wall on an empty pool; a player with no charisma screaming
for mercy on one is mostly just screaming. Every failed roll deepens
exhaustion, and exhaustion has no clean steps: the further a player fights into
it, the likelier each worse thing becomes, from wooziness to more risk, to dark
energy that surges or backfires and takes the controls away for a while, to
bodily harm, and at the bottom a catastrophe this RFC names and leaves to its
own. By the last wave, what a backfire does to a particular player is something
the oracle invented from how that player plays. Because cleared floors are where meditation
happens, the stairs now go up as well as down, and a floor left behind fills
again on a timer.

The frame that holds it is one paragraph of lore, extending RFC 0003's
document rather than opening a new one. The world exists only for the descent.
Every new character is one more player entering a war between good and evil
that nobody wins; they can only make a difference in it. Death is infinite and
impermanent, which RFC 0003 already says at the door. The dungeon notices what
you do and names it because that is the only way anyone has ever mattered here.

## Motivation

Five facts from the code, none of them a design.

**Ordinary hostiles have no toughness.** `arena.gd`'s `_dispatch_spawns` calls
`spawn_enemy(at, telegraph_tier, id, archetype)` and never sets `hp_max` or a
strike power; `Actor` defaults both HP and will to 100 and `verb_params.gd`
gives every strike power 12 (the 15 beside it is the cost). Minibosses
(`arena.gd:373`, `80 + 20 * floor`) and bosses (`curves.boss_hp_max`,
`120 + 40 * floor`) already scale with depth. The roster, which is nine tenths
of what a player fights, is the one thing that does not. The contract's spawn
entry carries `room`, `actor_kind`, `archetype`, `telegraph_tier`, `count`, and
`persona_id`; there is no field a toughness could travel in.

**Every floor has a boss.** `roster.generate_roster` names a boss for every
floor and `local_floor_generator.gd` does the same ("boss every floor" is in its
own docstring); `layout.py` reserves a boss room on every graph. Miniboss
events roll from floor one. The first floor of the game therefore contains the
hardest fight the player will see until floor two, before they have pressed
most of the thirteen keys. The stairs stand at the boss room's centre and are,
in `stairs.gd`'s own words, "the way down, and the only one."

**Usage credit stops at the oracle.** D-CREDIT promises that verb proficiency
"feeds verb parameters through base curves before any generated skill exists."
The oracle credits it (`credit_service.ingest`, `get_verb_proficiencies`),
derives the four attributes from it (`credit.attribute_means` over
`GOVERNING_VERBS`), and persists it; the game never reads any of it. The
attributes reach only the invention prompt and the effect clamps.
`effect_interpreter.gd` scales a granted skill's effects by that skill's
proficiency, and that is the only place the word appears in the runtime.
Nothing a player does with a verb changes the verb, and nothing they survive
changes how much they can survive.

**Stamina is a real-time idle timer.** `StaminaComponent` refills 18 per second
once 0.6 seconds pass without spending (`stamina_params.gd`), and every verb's
first `VerbSpec` column is a stamina cost. The game launches turn-based by
default (`game_bootstrap.gd:100`). The contract carries it in three places:
`stamina_pct` is a required event context field, `resource.stamina.max` and
`resource.stamina.regen` are effect targets, and a skill's `costs.stamina` is a
cost; the oracle's balance simulator spends and regenerates it per round.

**Nothing in combat is chance, and nothing goes back up.** The only random call
under `game/actors`, `game/combat`, and `game/scenes` is hit-feedback shake; the
oracle's balance check is already a seeded Monte Carlo (D-SIM). Descent is the
only floor transition a trigger makes, though `Arena.warp_to` can already load
any visited checkpoint "on this floor or another", and a checkpoint rest
(#143) heals and restands the roster without un-clearing the floor.

## Design

### Epic I — The curve

Fodder first, then cadence. A spawn entry gains `hp_max` and `strike_power`, set
by oracle curves and mirrored by the local generator: floors zero to four ship
husks at 30 HP and strike 9 at telegraph tier zero; both numbers rise with depth
on curves that reach today's 100 and 12 around floor ten and pass them after.
The player keeps 100 HP and strike 12 at the start, so the opening fights are
three hits to kill and twelve to be killed. Bosses exist only on boss floors
(ten, twenty, thirty), minibosses roll only on miniboss floors (five, fifteen,
twenty-five), and every other floor's stairs open on an ordinary clear. Floors
zero to four also get more rooms than depth alone would give them, so the motif
tracker has material before the first miniboss. `heal_on_kill` becomes a field
on the floor document: 1.0 through floor four, 0.5 from five, 0.25 on boss
floors; the game reads it instead of the constant #150 introduced.

### Epic II — Growth from use

Two new credits beside the thirteen verbs, computed by the oracle from events it
already receives. Vitality is credited when an actor takes damage and is still
standing at the end of the event window, difficulty-weighted by how much of
their HP the blow took. Resolve is credited when an actor deals or takes will
damage, weighted the same way. Both run through D-CREDIT's logistic curve and
map to `hp_max` and `will_max` bonuses through base curves the oracle owns;
dexterity maps to a `mana_max` bonus the same way. The refresh frame gains a
`vitals` object carrying the three bonuses, and, closing the gap D-CREDIT left
open, a `verbs` object carrying each verb's parameter modifiers. The game
applies both on refresh, on the authority, and replicates the result. D-DEATH's
decay applies to vitals at half the rate it applies to skills: a body forgets
slower than a trick does. Nothing in this epic adds a screen; the bars are the
display.

### Epic III — The frame

One paragraph joins RFC 0003's lore document under a `## The war` heading, and
the invention prompt's `world_flavor` gains one sentence from it, so a skill
named for a floor-ten player sounds like it was earned in a war rather than
found in a shop. The opening card is unchanged. The hub before the first
descent stays empty of hostiles; the first body a player meets is a husk in
floor zero's second room.

### Epic IV — Mana and the red

Mana replaces stamina everywhere: the component, the bar, every verb's cost
column, the contract fields, and the balance simulator. It is spent only while
an actor is in combat (`TurnBasedCombat.is_combat_for` in turn-based play, a
hostile inside targeted reach in real-time), so sprinting and sneaking through a
cleared room cost nothing. It never refills on its own.

Meditation is the refill, and it replaces the checkpoint rest from #143. A
player out of combat on neutral ground (the hub, or any floor whose clear flag
is set) can meditate; it restores mana and HP and clears exhaustion. Checkpoints
keep their other jobs, the death return and the warp menu, and a second touch
no longer rests. Neutral ground has to be reachable, so each floor past the
first gains stairs up in its entry room, landing the player at the previous
floor's stairs down through the same load path `warp_to` uses. Leaving a floor
starts its `respawn_after_s` timer from the floor document; when it fires, the
roster stands again from the document and the floor is no longer clear. This
reverses #143's rule that a restood roster is not an un-cleared floor, on
purpose: a floor you walked away from is not yours any more.

A verb whose mana cost exceeds what an actor has in combat still resolves as an
attempt in the red. The authority rolls it against a draw seeded from the run
seed and the event sequence, so the bot harness and every test stay
reproducible. Success odds start at 1.0 at zero deficit and fall with deficit
depth (deficit over `mana_max`); the deficit is capped at one full pool below
zero. On success the verb resolves and its cost joins the deficit. On failure
the verb does nothing and the actor's exhaustion rises.

Exhaustion is a number from 0 to 100, cleared only by meditation or death, and
its effects are not steps. Each has an onset checkpoint (woozy near 20, steeper
odds near 40, dark energy near 60, bodily harm near 80, catastrophe at 100), and
every red attempt rolls each effect whose checkpoint the actor is near or past,
with odds that rise the further past it they are: a player at 55 can feel a
surge, and a player at 65 can get away without one. Woozy lengthens the actor's
own wind-ups. Steeper odds bends the red curve down. Dark energy is a surge on a
red success, usually a power bonus and sometimes a backfire; a backfire is a
backlash, a loss of control for a few turns, in which the turn action panel's
verbs are shuffled, a chosen verb resolves as another, or aim drifts (real-time
play gets the same for the equivalent seconds). Bodily harm deals the deficit to
HP on a red failure. Catastrophe is reserved; until its RFC it rolls as bodily
harm. Enemies live under the same rules, and a backfiring hostile is an opening.

In wave four the drop-off stops being one curve for everything. The refresh
frame carries the actor's attributes, two new ones join the four
(`con`, derived from vitality credit, and `lck`, credited when an actor survives
a red roll), and each verb's odds fall at a slope set by its governing attribute
from `GOVERNING_VERBS`, bent by luck. Attributes stay absolute: a player who
grinds every channel is strong in every channel, and a build is whatever a
player chose not to grind.

The last wave hands backlashes to the model. Until then a backfire draws from a
canned backlash set shaped by the contract. After it, the oracle invents a small
pool of backlashes per player from their recent play, the way level-up offers are
invented on demand (#141): off the frame hot path, validated against a backlash
grammar that allows only panel shuffles, verb substitution, aim drift, and a
bounded duration, and delivered in the refresh frame. The game draws from the
invented pool with the same seeded roll, so the model decides what losing
control feels like for a player and never when it happens.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Track C (docs) |
|------|------------------|----------------|----------------|
| 0 (contract) | S1 — spawn toughness and floor heal fields; S2 — mana, the red, meditation, ascent; S4 — the backlash grammar | | |
| 1 | A1 — fodder curves and boss cadence; A4 — mana and the red in the oracle | B1 — apply toughness, cadence, heal from the document; B4 — mana and the red in the game | C1 — the war paragraph |
| 2 | A2 — vitality, resolve, mana credit; refresh vitals | B2 — apply vitals on refresh; B5 — meditation, stairs up, floor respawn | |
| 3 | S3 (contract) — attributes and backlashes over refresh; A3 — verb modifiers over refresh | B3 — apply verb modifiers | |
| 4 | A5 — attributes over refresh, con and luck credit | B6 — attribute-governed red odds | |
| 5 | A6 — invented backlashes | B7 — draw backlashes from the invented pool | |

## Resolved decisions

- **D-FODDER — Ordinary hostiles are weaker than the player until depth catches up.** A spawn entry carries `hp_max` and `strike_power`. Floors zero to four: 30 HP, strike 9, telegraph tier zero. Curves reach the player's starting 100 and 12 near floor ten and exceed them after. The player's own starting numbers do not change.
- **D-CADENCE — Bosses every ten floors, minibosses on the fives.** Boss rooms and boss entries exist only on floors divisible by ten, never floor zero. Miniboss events roll only on floors that are five modulo ten. Every other floor's stairs open on an ordinary clear. The floor document's required `stairs_room` names where the stairs down stand: the boss room on boss floors, the chamber farthest from the entry elsewhere. Floors zero to four get two extra rooms each. Floor numbers in this RFC are the stored and displayed floor index, and floor zero is the first combat floor (clarified at B1 and A1 hardening on #181 and #180, 2026-09-15; confirmed by the operator).
- **D-HEAL — Heal on kill is a floor field.** `heal_on_kill` on the floor document: 1.0 through floor four, 0.5 from floor five, 0.25 on boss floors. `RunState.KILL_HEAL_FRACTION` becomes the offline default only.
- **D-VITALS — HP, will, and mana grow from use, through the credit engine.** Vitality credits damage taken and survived; resolve credits will damage dealt and taken; dexterity is already derived. They map to `hp_max`, `will_max`, and `mana_max` bonuses through oracle-owned base curves, travel in the refresh frame's `vitals` object, and decay at half the skill rate under D-DEATH.
- **D-VERBMOD — Verb proficiency reaches the verb.** The refresh frame's `verbs` object carries per-verb parameter modifiers the oracle derives from proficiency. The game applies them on the authority to `VerbParams`; a cost modifier lowers a verb's mana cost. This is the channel D-CREDIT described and never built.
- **D-HUB — No hostiles before the first descent.** The hub is safe. Reversible at ticket hardening if the opening needs a tutorial fight, but the First Loan already fills that slot.
- **D-WAR — The lore frame is one paragraph in RFC 0003's document.** No new cosmology. The war nobody wins, the player as one more entrant, the dungeon naming what you do as the only way to matter. `world_flavor` gains one sentence.
- **D-MANA — Mana replaces stamina.** Stamina is removed from the game, the contract, and the oracle. Every actor, hostile or not, has a mana pool with `mana_max` 100 at the start; verbs cost mana only in combat; nothing regenerates it. RFC 0001's D-SOCIAL "cost stamina" now reads "cost mana". Contract: `stamina_pct` becomes `mana_pct`, `resource.stamina.max` becomes `resource.mana.max`, `resource.stamina.regen` is removed, `costs.stamina` becomes `costs.mana`.
- **D-MEDITATE — Meditation is the only refill, on neutral ground.** Neutral ground is the hub and any floor whose clear flag is set. Meditation, out of combat, restores mana and HP and clears exhaustion. It replaces the #143 checkpoint rest; checkpoints keep the death return and warp. The `rest` link message becomes `meditate`.
- **D-ASCENT — Stairs go up, and left floors refill.** Every floor past the first has stairs up in its entry room, landing at the previous floor's stairs down. Leaving a floor starts the floor document's `respawn_after_s` timer (default 300, tune at hardening); when it fires the roster stands again and the floor is not clear.
- **D-RED — Any verb can be attempted past empty.** In combat, a verb costing more than the actor's mana is an attempt in the red, rolled on the authority from a draw seeded by the run seed and event sequence. Odds are 1.0 at zero deficit and fall with deficit over `mana_max` (linear to 0.2 at a full pool, tune at hardening); the deficit is capped at one full pool. Success resolves the verb and adds its cost to the deficit; failure resolves nothing and raises exhaustion. The event records the roll.
- **D-EXHAUST — Exhaustion is continuous and its effects roll in.** Exhaustion is 0 to 100, raised by red failures, cleared by meditation or death. Effects have onset checkpoints, not steps: woozy near 20, steeper odds near 40, dark energy near 60, bodily harm near 80, catastrophe at 100 (tune at hardening). Each red attempt rolls every effect near or past its checkpoint, with odds rising by distance past it. Dark energy surges on a red success and sometimes backfires into a backlash. Catastrophe is reserved for a later RFC and rolls as bodily harm until then.
- **D-BACKLASH — Losing control is a backlash, and the model invents them.** This extends RFC 0001's D-GEN: the model may invent into the backlash grammar as well as the Effect grammar, and anything outside either is a validation failure. A backlash lasts a bounded number of turns (or the equivalent seconds in real-time) and does only what the backlash grammar allows: shuffle the turn action panel, substitute one chosen verb for another, drift aim. The contract fixtures carry a canned set the game uses until the last wave and offline after it. In the last wave the oracle invents a per-player pool from recent play off the hot path, validates it against the grammar, and sends it over refresh; the game chooses from it with the seeded draw. No test hits a model (D-LLM).
- **D-ATTR — The red is governed by attributes.** Attributes are absolute and derived from use. `con` (from vitality credit) and `lck` (credited per red roll survived) join `dex`, `str`, `wis`, `cha`. A verb's red odds fall at a slope set by its governing attribute from `GOVERNING_VERBS`, and luck shifts the whole curve. Attributes reach the game in the refresh frame's `attributes` object. Until that wave ships, every verb uses D-RED's single curve.

## Tickets

### S1 — Contract: spawn toughness and floor heal fields

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The spawn entry in `contract/schema/floor.json` carries no toughness and the floor document carries no heal setting, so nothing downstream can vary either. Add `hp_max` and `strike_power` to the spawn entry, and `heal_on_kill` and a top-level `stairs_room` (shaped like the existing top-level `checkpoint`) to the floor document, all required, with golden fixtures updated on both sides and the refresh frame's `vitals` and `verbs` objects defined now so waves 2 and 3 do not reopen the schema. Both floor generators (`roster.py`/`layout.py` and `local_floor_generator.gd`) emit the new fields with today's behaviour in the same change (spawn `hp_max` 100 and `strike_power` 12, `heal_on_kill` 1.0, `stairs_room` the boss room) so main stays green; the curves belong to A1 and B1.
- **Scope:** D-FODDER, D-CADENCE, D-HEAL, D-VITALS, D-VERBMOD
- **Acceptance:**
  - `floor.json` spawn entries require integer `hp_max` and `strike_power`; the floor document requires a number `heal_on_kill` in [0, 1] and a `stairs_room` naming one of its rooms; floors from both generators validate.
  - `link_message.json`'s refresh payload defines optional `vitals` (`hp_max_bonus`, `will_max_bonus`, `mana_max_bonus`) and `verbs` (per-verb modifier object) with fixtures for present and absent.
  - Every existing floor and refresh fixture is updated and both fixture matrices agree in CI.

### S2 — Contract: mana, the red, meditation, and ascent

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** Stamina lives in `event.json` (`stamina_pct`, required), `common.json` (`resource.stamina.max`, `resource.stamina.regen`), and `skill.json` (`costs.stamina`); the `rest` link message describes #143's checkpoint rest. Rename stamina to mana per D-MANA, add the red roll and continuous exhaustion to event context, rename `rest` to `meditate`, and add `respawn_after_s` to the floor document. Land the minimal mechanical rename and defaults on both sides in the same change (the game reports its current pool as `mana_pct`, skills cost `costs.mana`, the game sends its existing checkpoint rest as `meditate` and the oracle accepts it, both floor generators emit `respawn_after_s` at 300) so main stays green; behaviour changes belong to A4, B4, and B5. Update `ARCHITECTURE.md`'s D-SOCIAL restatement and note the amendment in RFC 0001.
- **Scope:** D-MANA, D-MEDITATE, D-ASCENT, D-RED, D-EXHAUST
- **Acceptance:**
  - No schema, fixture, or contract model contains `stamina`; `mana_pct` accepts [-100, 100]; `resource.mana.max` is an effect target and there is no mana regen target; `costs.mana` replaces `costs.stamina`.
  - Event context carries number `exhaustion` in [0, 100] and an optional `red` object (`deficit_pct`, `chance`, `success`, optional string `backlash_id`) with fixtures for a success, a failure, and a backfire.
  - `meditate` replaces `rest`, the floor document requires number `respawn_after_s` >= 0, floors from both generators carry it, and both fixture matrices agree in CI.

### S4 — Contract: the backlash grammar and its canned set

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** No schema describes losing control, and RFC 0001's D-GEN lets the model invent only into the Effect grammar. Add `backlash.json` per D-BACKLASH (panel shuffle, verb substitution, aim drift, bounded duration), a canned set in fixtures that B4 draws from until A6 ships, and the contract models on both sides. Nothing emits a backlash yet, so main stays green without behaviour changes. Update `ARCHITECTURE.md`'s D-GEN restatement and note the amendment in RFC 0001.
- **Scope:** D-BACKLASH
- **Acceptance:**
  - `backlash.json` defines the grammar with a canned set in valid fixtures and invalid fixtures for an unknown operation and an over-long duration.
  - The game's `ContractLoader` and the oracle's contract models both load and validate every canned backlash and reject both invalid fixtures.
  - Both fixture matrices agree in CI, and `ARCHITECTURE.md` restates D-GEN with the backlash grammar.

### A1 — Oracle: fodder curves and boss cadence

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `curves.py` and `roster.py` set tier and pack size by floor and name a boss on every floor; `layout.py` reserves a boss room on every graph. Add `hostile_hp_max(floor)` and `hostile_strike_power(floor)` curves that start at 30 and 9 and cross 100 and 12 near floor ten, emit them on every spawn, make the boss and the boss room conditional on D-CADENCE, roll miniboss events only on miniboss floors, give floors zero to four two extra chambers, emit `heal_on_kill` per D-HEAL, and emit `stairs_room` per D-CADENCE.
- **Scope:** D-FODDER, D-CADENCE, D-HEAL
- **Acceptance:**
  - Generated floors zero to four carry spawns at 30 HP and strike 9, tier zero, with two more chambers than the base curve; floor ten's spawns are at or above 100 and 12.
  - Floors not divisible by ten have no boss entry and no boss room, and their `stairs_room` is the chamber farthest from the entry; floors divisible by ten have both, with `stairs_room` the boss room; minibosses appear only on floors that are five modulo ten.
  - `heal_on_kill` is 1.0 on floors zero to four, 0.5 on five to nine, 0.25 on boss floors; property tests over a seed corpus assert all of the above.

### B1 — Game: apply toughness, cadence, and heal from the document

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `_dispatch_spawns` never sets a hostile's HP or strike power, `stairs.gd` stands at the boss room's centre and gates descent on the boss, and `RunState.KILL_HEAL_FRACTION` is a constant. Apply the spawn entry's `hp_max` and `strike_power` at spawn, place the stairs down in the document's `stairs_room` and open them on an ordinary clear when the document has no boss, read `heal_on_kill` from `floor_state.floor_doc` with the constant as the offline default, and mirror D-CADENCE and D-FODDER in `local_floor_generator.gd` so offline floors match live ones.
- **Scope:** D-FODDER, D-CADENCE, D-HEAL
- **Acceptance:**
  - A spawned hostile's `hp_max` and its strike power come from its spawn entry; a fixture floor with 30 and 9 produces a body that dies in three player strikes and needs twelve to kill a fresh player.
  - Stairs open on floor clear when the document has no boss and remain gated when it does; the full-run bot descends through a bossless floor.
  - `_heal_victor` uses the floor's `heal_on_kill`; the local generator's floors satisfy A1's cadence and toughness assertions through the shared fixture matrix.

### C1 — Lore: the war paragraph and the flavor sentence

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** RFC 0003's lore document carries the cosmology and `core/config.py`'s `world_flavor` conditions every invention prompt. Add a `## The war` section of one paragraph per D-WAR and one sentence to `world_flavor`, and confirm the opening card text is untouched.
- **Scope:** D-WAR, D-HUB
- **Acceptance:**
  - `docs/lore/0001-the-one-truth.md` gains `## The war` with the paragraph; the intro card constants are unchanged and their test still passes.
  - `world_flavor` gains one sentence; the recorded invention fixtures that embed the prompt are regenerated and every invention test passes.
  - No hostile spawn exists in the hub before the first descent; a test pins it.

### A4 — Oracle: mana and the red

- **Epic:** IV
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2, A1
- **Context:** `balance/stats.py` seeds `resource.stamina.max` 100 and `resource.stamina.regen` 18, `balance/fight.py`'s `RoundState` spends and regenerates stamina per round, and the contract models, clamps, and invention prompt name stamina. Replace it with mana per D-MANA with no regeneration, model attempts in the red and exhaustion per D-RED and D-EXHAUST inside the seeded simulator using the existing injectable draw, and regenerate the recorded prompt fixtures.
- **Scope:** D-MANA, D-RED, D-EXHAUST, D-BACKLASH
- **Acceptance:**
  - No oracle module or test names stamina; `resource.mana.max` is clamped like the other resource targets and a skill costing `costs.mana` validates.
  - The simulator lets a policy act past empty, rolls D-RED's odds against the injected draw, raises exhaustion on failure, rolls each onset per D-EXHAUST including a dark-energy backfire that costs the policy its next turns, and a test pins each branch with a constant draw.
  - Balance check results are identical across two runs with the same seed, and the recorded invention fixtures are regenerated with every invention test passing.

### B4 — Game: mana and the red

- **Epic:** IV
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2, S4, B1
- **Context:** `StaminaComponent` regenerates after an idle delay, `VerbController` gates verbs on it and exempts block, actor visuals draw a stamina bar, and the event context reports `stamina_pct`. Replace it with a `ManaComponent` per D-MANA that spends only in combat and never regenerates, let `VerbController` resolve an unaffordable verb in combat as an attempt in the red rolled on the authority from a draw seeded by the run seed and event sequence, track continuous exhaustion and roll its effects per D-EXHAUST, apply a dark-energy backfire as a backlash drawn from the contract's canned set per D-BACKLASH, and apply the same rules to hostiles.
- **Scope:** D-MANA, D-RED, D-EXHAUST, D-BACKLASH
- **Acceptance:**
  - No game script, scene, or resource names stamina; verbs cost mana in combat and nothing out of it; mana never rises without a call from meditation or a test.
  - An unaffordable verb in combat rolls, emits an event carrying `red` and `exhaustion`, resolves or fails per the roll, and the same seed reproduces the same outcomes in a replayed fixture fight on the authority and every peer.
  - Each effect has a test with a fixed draw (woozy wind-up, steeper odds, dark-energy bonus, a backfire that shuffles the turn action panel for its duration and restores it after, bodily-harm HP damage), and onset odds rise with distance past each checkpoint; a hostile driven past empty rolls under the same code path; the full-run bot completes a run.

### A2 — Oracle: vitality, resolve, and mana credit, refresh vitals

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, A1
- **Context:** `credit_service.ingest` credits verb proficiency per event on D-CREDIT's logistic curve. Add two credits beside the verbs, vitality on damage taken and survived and resolve on will damage dealt or taken, difficulty-weighted by the fraction of the pool the blow moved, persisted per actor, decayed at half the skill rate under D-DEATH, mapped through base curves to `hp_max_bonus` and `will_max_bonus`, map the derived `dex` attribute to `mana_max_bonus`, and send all three in the refresh frame's `vitals` object.
- **Scope:** D-VITALS
- **Acceptance:**
  - Ingesting a window where an actor takes and survives damage raises that actor's vitality; a window with will exchange raises resolve; failures still credit a fraction.
  - The refresh frame for an actor with credit carries `vitals` with the three mapped bonuses; an actor with none carries no `vitals` object.
  - Decay after a death reduces vitals by half the amount it reduces a skill of equal proficiency; recorded fixtures only.

### B2 — Game: apply vitals on refresh

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A2, B4
- **Context:** `OracleLink` handles the refresh frame and `SkillLedger` applies the ledger. On the authority, apply `vitals` to the player's `hp_max`, `will_max`, and `mana_max` as bonuses over the base 100, clamp current values to the new maximums, replicate, and redraw the bars; nothing else displays the numbers.
- **Scope:** D-VITALS
- **Acceptance:**
  - A refresh carrying `vitals` raises the player's three maximums by the bonuses on every peer; a refresh without it leaves them at base.
  - Current HP, will, and mana never exceed the new maximums after a refresh that lowers them; the loopback net test covers a lowered refresh after a decay.
  - The full-run bot's end-of-run report includes the final maximums.

### B5 — Game: meditation, stairs up, and floor respawn

- **Epic:** IV
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S2, B4
- **Context:** A second checkpoint touch rests (#143), `stairs.gd` only descends, `Arena.warp_to` already loads an earlier floor through `floor_loader.load_floor`, and a restood roster never un-clears a floor. Replace the rest with meditation per D-MEDITATE, add stairs up in every entry room past floor zero landing at the previous floor's stairs down per D-ASCENT, start a floor's `respawn_after_s` timer when the last player leaves it and restand its roster and drop its clear flag when it fires, and send `meditate` in place of `rest`.
- **Scope:** D-MEDITATE, D-ASCENT
- **Acceptance:**
  - Meditation out of combat in the hub or on a cleared floor restores mana and HP and clears exhaustion; it is refused in combat and on an uncleared floor; a checkpoint touch no longer heals.
  - Taking the stairs up from floor two builds floor one and places the player at its stairs down on every peer; the full-run bot ascends once and descends again.
  - A floor left for longer than `respawn_after_s` has its roster standing and its clear flag unset on return, and a floor re-entered before the timer fires is unchanged; tests drive the timer without wall-clock waits.

### A3 — Oracle: verb modifiers over refresh

- **Epic:** II
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A2
- **Context:** `get_verb_proficiencies` exists and nothing consumes it; `credit.py` already holds per-verb modifier curves. Derive per-verb parameter modifiers (range, cost, window, cooldown, power) from proficiency through those base curves per D-CREDIT and send them in the refresh frame's `verbs` object.
- **Scope:** D-VERBMOD
- **Acceptance:**
  - An actor with dodge proficiency receives a `verbs.dodge` modifier widening the window and lowering the mana cost by the curve's amounts; an actor with none receives no `verbs` object.
  - Modifiers are bounded by the same clamps the effect validator enforces for verb targets, so a curve can never exceed what a skill could.
  - Recorded fixtures cover zero, mid, and capped proficiency.

### B3 — Game: apply verb modifiers

- **Epic:** II
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A3, B2
- **Context:** `VerbParams` holds each verb's spec and `VerbController` reads it. Apply the refresh frame's `verbs` modifiers on the authority as a layer over the base spec, the same way skill effects layer today, replicate, and keep the base spec untouched for the offline sandbox.
- **Scope:** D-VERBMOD
- **Acceptance:**
  - A refresh carrying a dodge modifier changes the dodge window and mana cost the controller uses on every peer; the base `VerbParams` resource is unchanged.
  - Skill effects and verb modifiers compose in a fixed order documented in the interpreter, and a test pins it.
  - The turn-based and real-time paths both read the modified spec.

### S3 — Contract: attributes and backlashes over refresh

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** S2, S4
- **Context:** The contract's attribute enum is `dex`, `str`, `wis`, `cha`, and the refresh frame carries neither attributes nor backlashes. Add `con` and `lck` to the attribute enum and define the refresh frame's optional `attributes` object and `backlashes` array (items validated by S4's backlash grammar), with fixtures on both sides, ahead of A5 and A6. Nothing emits either field yet, so main stays green without code changes beyond the models.
- **Scope:** D-ATTR, D-BACKLASH
- **Acceptance:**
  - The attribute enum includes `con` and `lck`, and an effect targeting `attr.con` or `attr.lck` validates and is clamped like the other attributes.
  - The refresh frame defines optional `attributes` (all six) and `backlashes` (backlash-grammar items) with fixtures for present and absent, and an invalid fixture for a backlash outside the grammar.
  - Both fixture matrices agree in CI.

### A5 — Oracle: attributes over refresh, con and luck credit

- **Epic:** IV
- **Wave:** 4
- **Sprint:** 4
- **Depends on:** A2, A4, S3
- **Context:** `credit.attribute_means` derives `dex`, `str`, `wis`, `cha` from `GOVERNING_VERBS` and only the invention prompt reads them. Derive `con` from vitality credit and credit `lck` on every red roll an actor survives per D-ATTR, persist and decay both like the other credits, and send all six attributes in the refresh frame's `attributes` object.
- **Scope:** D-ATTR
- **Acceptance:**
  - Ingesting events carrying a successful `red` roll raises `lck`; vitality credit raises `con`; neither is credited by anything else.
  - The refresh frame for an actor with credit carries `attributes` with all six values; an actor with none carries no `attributes` object; the invention prompt lists `con` and `lck`.
  - The balance simulator reads the governing attribute and luck when rolling the red, and a test shows a high-`str` strike surviving deeper deficits than a low-`cha` persuade under the same draw; recorded fixtures only.

### B6 — Game: attribute-governed red odds

- **Epic:** IV
- **Wave:** 4
- **Sprint:** 4
- **Depends on:** A5, B4, B3
- **Context:** After B4 every verb in the red rolls on one curve. Read the refresh frame's `attributes` on the authority, replicate them, and make each verb's red odds fall at the slope its governing attribute sets, shifted by `lck`, per D-ATTR, with the single curve as the offline default.
- **Scope:** D-ATTR
- **Acceptance:**
  - With a fixed draw, a player with high `str` succeeds at a deficit where a player with low `str` fails a strike, and the same holds for `cha` and persuade.
  - Raising `lck` raises every verb's odds at every deficit; an actor with no `attributes` uses D-RED's single curve.
  - The authority and every peer agree on each outcome in the loopback net test.

### A6 — Oracle: invented backlashes

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 5
- **Depends on:** S3, A5
- **Context:** Level-up offers already invent candidate skills on demand off the frame hot path (`invention/service.py`, `link_service.mark_offer_ready`, #141). Invent a small pool of backlashes per player from recent play and attributes the same way, validate each against `backlash.json`'s grammar and bounds, persist the pool, and send it in the refresh frame's `backlashes` array per D-BACKLASH.
- **Scope:** D-BACKLASH
- **Acceptance:**
  - A recorded invention over a fixture event window yields a pool whose every backlash validates against the grammar; an out-of-grammar or over-long backlash is rejected and never sent.
  - The refresh frame for a player with an invented pool carries `backlashes`; a player with none carries no array.
  - The invention prompt includes the player's recent play and attributes; recorded fixtures only, and no test hits a model.

### B7 — Game: draw backlashes from the invented pool

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 5
- **Depends on:** A6, B6
- **Context:** After B4 a dark-energy backfire draws from the contract's canned backlash set. Read the refresh frame's `backlashes` on the authority, replicate them, and draw a backfire's backlash from the invented pool with the same seeded draw, keeping the canned set as the default when no pool has arrived and offline.
- **Scope:** D-BACKLASH
- **Acceptance:**
  - With a fixed draw and an invented pool in the refresh, a backfire applies that pool's backlash on the authority and every peer.
  - A refresh without `backlashes`, or an offline run, draws from the canned set.
  - Each grammar operation applied from an invented backlash (panel shuffle, verb substitution, aim drift) has a test that it ends after its duration and restores control.

## References

- `game/scenes/arena.gd:317` — `_dispatch_spawns`, where hostiles are stood up with no toughness.
- `game/scenes/arena.gd:373` — the miniboss HP curve, the only ordinary body that scales today.
- `game/scenes/arena.gd:505` — `warp_to`, which already loads an earlier floor.
- `game/floors/stairs.gd` — "the way down, and the only one."
- `game/floors/checkpoint.gd` and `game/scenes/checkpoint_rest.gd` — the #143 rest D-MEDITATE replaces.
- `game/actors/stamina_component.gd` and `game/resources/stamina_params.gd` — idle-delay regeneration.
- `game/resources/verb_params.gd:11` — `VerbSpec.make(cost, window_ms, range, cooldown_ms, power)`; strike power 12.
- `game/net/game_bootstrap.gd:100` — turn-based is the default launch mode.
- `oracle/isekai_oracle/floors/curves.py:44` — tier, pack size, and boss curves by floor.
- `oracle/isekai_oracle/floors/roster.py:36` — the roster and the per-floor boss.
- `oracle/isekai_oracle/balance/fight.py` — the seeded round simulator that spends stamina today.
- `oracle/isekai_oracle/domain/credit.py:113` — `GOVERNING_VERBS`, the attribute-to-verb map D-ATTR reuses.
- `oracle/isekai_oracle/invention/service.py` — on-demand offer invention (#141), the pattern D-BACKLASH reuses.
- `game/combat/turn_based_combat.gd:13` — `TURN_ACTIONS`, the panel a backlash shuffles.
- `game/floors/local_floor_generator.gd:10` — the offline generator's "boss every floor".
- `game/run/run_state.gd` — `KILL_HEAL_FRACTION` and `_heal_victor` from #150.
- `oracle/isekai_oracle/services/credit_service.py:214` — `ingest`, the credit engine D-VITALS extends.
- `game/net/effect_interpreter.gd:82` — the one place proficiency reaches the runtime today.
- `docs/lore/0001-the-one-truth.md` — RFC 0003's lore document, which D-WAR extends.

## Issues

Issues: Epics #173 (I), #174 (II), #175 (III), #176 (IV). Tickets S1 #177, S2 #178, S4 #179, A1 #180, B1 #181, C1 #182, A4 #183, B4 #184, A2 #185, B2 #186, B5 #187, A3 #188, B3 #189, S3 #190, A5 #191, B6 #192, A6 #193, B7 #194. Milestone: https://github.com/mattwwarren/isekai/milestone/2
