# RFC 0004 — The curve and the war

**Date:** 2026-09-14
**Status:** draft for operator review
**Project:** isekai (異世界)
**Milestone:** _(filled by `/sprint-buildout`)_
**Issues:** _(filled by `/sprint-buildout`)_

## Summary

The first playtests with a live loop (#156) found that floor one is a coin
flip. Every actor in the game has 100 HP and 100 will, strike power is 15 for
everyone, and a spawn's `telegraph_tier` changes only how long its wind-up is,
never how much it can take. So a husk takes seven hits and gives seven back,
and the floor generators put a boss on every floor from the first. There is no
curve; there is one number, and whoever lands the seventh hit wins.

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

The frame that holds it is one paragraph of lore, extending RFC 0003's
document rather than opening a new one. The world exists only for the descent.
Every new character is one more player entering a war between good and evil
that nobody wins; they can only make a difference in it. Death is infinite and
impermanent, which RFC 0003 already says at the door. The dungeon notices what
you do and names it because that is the only way anyone has ever mattered here.

## Motivation

Three facts from the code, none of them a design.

**Ordinary hostiles have no toughness.** `arena.gd`'s `_dispatch_spawns` calls
`spawn_enemy(at, telegraph_tier, id, archetype)` and never sets `hp_max` or a
strike power; `Actor` defaults both HP and will to 100 and `verb_params.gd`
gives every strike power 15. Minibosses (`arena.gd:373`, `80 + 20 * floor`) and
bosses (`curves.boss_hp_max`, `120 + 40 * floor`) already scale with depth. The
roster, which is nine tenths of what a player fights, is the one thing that does
not. The contract's spawn entry carries `room`, `actor_kind`, `archetype`,
`telegraph_tier`, `count`, and `persona_id`; there is no field a toughness could
travel in.

**Every floor has a boss.** `roster.generate_roster` names a boss for every
floor and `local_floor_generator.gd` does the same ("boss every floor" is in its
own docstring); `layout.py` reserves a boss room on every graph. Miniboss
events roll from floor one. The first floor of the game therefore contains the
hardest fight the player will see until floor two, before they have pressed
most of the thirteen keys.

**Usage credit stops at the oracle.** D-CREDIT promises that verb proficiency
"feeds verb parameters through base curves before any generated skill exists."
The oracle credits it (`credit_service.ingest`, `get_verb_proficiencies`) and
persists it; the game never reads it. `effect_interpreter.gd` scales a granted
skill's effects by that skill's proficiency, and that is the only place the word
appears in the runtime. Nothing a player does with a verb changes the verb, and
nothing they survive changes how much they can survive. The refresh frame that
already carries the ledger is the channel this was always meant to use.

## Design

### Epic I — The curve

Fodder first, then cadence. A spawn entry gains `hp_max` and `strike_power`, set
by oracle curves and mirrored by the local generator: floors one to four ship
husks at 30 HP and strike 8 at telegraph tier zero; both numbers rise with depth
on curves that reach today's 100 and 15 around floor ten and pass them after.
The player keeps 100 HP and strike 15 at the start, so the opening fights are
three hits to kill and twelve to be killed. Bosses exist only on boss floors
(ten, twenty, thirty), minibosses roll only on miniboss floors (five, fifteen,
twenty-five), and every other floor's stairs open on an ordinary clear. Floors
one to four also get more rooms than depth alone would give them, so the motif
tracker has material before the first miniboss. `heal_on_kill` becomes a field
on the floor document: 1.0 through floor four, 0.5 from five, 0.25 on boss
floors; the game reads it instead of the constant #150 introduced.

### Epic II — Growth from use

Two new credits beside the thirteen verbs, computed by the oracle from events it
already receives. Vitality is credited when an actor takes damage and is still
standing at the end of the event window, difficulty-weighted by how much of
their HP the blow took. Resolve is credited when an actor deals or takes will
damage, weighted the same way. Both run through D-CREDIT's logistic curve and
map to `hp_max` and `will_max` bonuses through base curves the oracle owns. The
refresh frame gains a `vitals` object carrying the two bonuses, and, closing the
gap D-CREDIT left open, a `verbs` object carrying each verb's parameter
modifiers. The game applies both on refresh, on the authority, and replicates
the result. D-DEATH's decay applies to vitals at half the rate it applies to
skills: a body forgets slower than a trick does. Nothing in this epic adds a
screen; the bars are the display.

### Epic III — The frame

One paragraph joins RFC 0003's lore document under a `## The war` heading, and
the invention prompt's `world_flavor` gains one sentence from it, so a skill
named for a floor-ten player sounds like it was earned in a war rather than
found in a shop. The opening card is unchanged. The hub before the first
descent stays empty of hostiles; the first body a player meets is a husk in
floor one's second room.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Track C (docs) |
|------|------------------|----------------|----------------|
| 0 (contract) | S1 — spawn toughness and floor heal fields | | |
| 1 | A1 — fodder curves and boss cadence | B1 — apply toughness, cadence, heal from the document | C1 — the war paragraph |
| 2 | A2 — vitality and resolve credit, refresh vitals | B2 — apply vitals on refresh | |
| 3 | A3 — verb modifiers over refresh | B3 — apply verb modifiers | |

## Resolved decisions

- **D-FODDER — Ordinary hostiles are weaker than the player until depth catches up.** A spawn entry carries `hp_max` and `strike_power`. Floors one to four: 30 HP, strike 8, telegraph tier zero. Curves reach the player's starting 100 and 15 near floor ten and exceed them after. The player's own starting numbers do not change.
- **D-CADENCE — Bosses every ten floors, minibosses on the fives.** Boss rooms and boss entries exist only on floors divisible by ten. Miniboss events roll only on floors that are five modulo ten. Every other floor's stairs open on an ordinary clear. The first four floors get two extra rooms each.
- **D-HEAL — Heal on kill is a floor field.** `heal_on_kill` on the floor document: 1.0 through floor four, 0.5 from floor five, 0.25 on boss floors. `RunState.KILL_HEAL_FRACTION` becomes the offline default only.
- **D-VITALS — HP and will grow from use, through the credit engine.** Vitality credits damage taken and survived; resolve credits will damage dealt and taken. Both are logistic and difficulty-weighted per D-CREDIT, map to `hp_max` and `will_max` bonuses through oracle-owned base curves, travel in the refresh frame's `vitals` object, and decay at half the skill rate under D-DEATH.
- **D-VERBMOD — Verb proficiency reaches the verb.** The refresh frame's `verbs` object carries per-verb parameter modifiers the oracle derives from proficiency. The game applies them on the authority to `VerbParams`. This is the channel D-CREDIT described and never built.
- **D-HUB — No hostiles before the first descent.** The hub is safe. Reversible at ticket hardening if the opening needs a tutorial fight, but the First Loan already fills that slot.
- **D-WAR — The lore frame is one paragraph in RFC 0003's document.** No new cosmology. The war nobody wins, the player as one more entrant, the dungeon naming what you do as the only way to matter. `world_flavor` gains one sentence.

## Tickets

### S1 — Contract: spawn toughness and floor heal fields

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The spawn entry in `contract/schema/floor.json` carries no toughness and the floor document carries no heal setting, so nothing downstream can vary either. Add `hp_max` and `strike_power` to the spawn entry and `heal_on_kill` to the floor document, all required, with golden fixtures updated on both sides and the refresh frame's `vitals` and `verbs` objects defined now so waves 2 and 3 do not reopen the schema.
- **Scope:** D-FODDER, D-HEAL, D-VITALS, D-VERBMOD
- **Acceptance:**
  - `floor.json` spawn entries require integer `hp_max` and `strike_power`; the floor document requires a number `heal_on_kill` in [0, 1].
  - `link_message.json`'s refresh payload defines optional `vitals` (`hp_max_bonus`, `will_max_bonus`) and `verbs` (per-verb modifier object) with fixtures for present and absent.
  - Every existing floor and refresh fixture is updated and both fixture matrices agree in CI.

### A1 — Oracle: fodder curves and boss cadence

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `curves.py` and `roster.py` set tier and pack size by floor and name a boss on every floor; `layout.py` reserves a boss room on every graph. Add `hostile_hp_max(floor)` and `hostile_strike_power(floor)` curves that start at 30 and 8 and cross 100 and 15 near floor ten, emit them on every spawn, make the boss and the boss room conditional on D-CADENCE, roll miniboss events only on miniboss floors, give floors one to four two extra chambers, and emit `heal_on_kill` per D-HEAL.
- **Scope:** D-FODDER, D-CADENCE, D-HEAL
- **Acceptance:**
  - Generated floors one to four carry spawns at 30 HP and strike 8, tier zero, with two more chambers than the base curve; floor ten's spawns are at or above 100 and 15.
  - Floors not divisible by ten have no boss entry and no boss room; floors divisible by ten do; minibosses appear only on floors that are five modulo ten.
  - `heal_on_kill` is 1.0 on floors one to four, 0.5 on five to nine, 0.25 on boss floors; property tests over a seed corpus assert all of the above.

### B1 — Game: apply toughness, cadence, and heal from the document

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `_dispatch_spawns` never sets a hostile's HP or strike power, `stairs.gd` gates descent on the boss, and `RunState.KILL_HEAL_FRACTION` is a constant. Apply the spawn entry's `hp_max` and `strike_power` at spawn, open the stairs on an ordinary clear when the document has no boss, read `heal_on_kill` from `floor_state.floor_doc` with the constant as the offline default, and mirror D-CADENCE and D-FODDER in `local_floor_generator.gd` so offline floors match live ones.
- **Scope:** D-FODDER, D-CADENCE, D-HEAL
- **Acceptance:**
  - A spawned hostile's `hp_max` and its strike power come from its spawn entry; a fixture floor with 30 and 8 produces a body that dies in three player strikes and needs twelve to kill a fresh player.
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

### A2 — Oracle: vitality and resolve credit, refresh vitals

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, A1
- **Context:** `credit_service.ingest` credits verb proficiency per event on D-CREDIT's logistic curve. Add two credits beside the verbs, vitality on damage taken and survived and resolve on will damage dealt or taken, difficulty-weighted by the fraction of the pool the blow moved, persisted per actor, decayed at half the skill rate under D-DEATH, mapped through base curves to `hp_max_bonus` and `will_max_bonus`, and sent in the refresh frame's `vitals` object.
- **Scope:** D-VITALS
- **Acceptance:**
  - Ingesting a window where an actor takes and survives damage raises that actor's vitality; a window with will exchange raises resolve; failures still credit a fraction.
  - The refresh frame for an actor with credit carries `vitals` with the mapped bonuses; an actor with none carries no `vitals` object.
  - Decay after a death reduces vitals by half the amount it reduces a skill of equal proficiency; recorded fixtures only.

### B2 — Game: apply vitals on refresh

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A2, B1
- **Context:** `OracleLink` handles the refresh frame and `SkillLedger` applies the ledger. On the authority, apply `vitals` to the player's `hp_max` and `will_max` as bonuses over the base 100, clamp current values to the new maximums, replicate, and redraw the bars; nothing else displays the numbers.
- **Scope:** D-VITALS
- **Acceptance:**
  - A refresh carrying `vitals` raises the player's maximums by the bonuses on every peer; a refresh without it leaves them at base.
  - Current HP and will never exceed the new maximums after a refresh that lowers them; the loopback net test covers a lowered refresh after a decay.
  - The full-run bot's end-of-run report includes the final maximums.

### A3 — Oracle: verb modifiers over refresh

- **Epic:** II
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A2
- **Context:** `get_verb_proficiencies` exists and nothing consumes it. Derive per-verb parameter modifiers (range, cost, window, cooldown, power) from proficiency through base curves per D-CREDIT and send them in the refresh frame's `verbs` object.
- **Scope:** D-VERBMOD
- **Acceptance:**
  - An actor with dodge proficiency receives a `verbs.dodge` modifier widening the window and lowering the cost by the curve's amounts; an actor with none receives no `verbs` object.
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
  - A refresh carrying a dodge modifier changes the dodge window and cost the controller uses on every peer; the base `VerbParams` resource is unchanged.
  - Skill effects and verb modifiers compose in a fixed order documented in the interpreter, and a test pins it.
  - The turn-based and real-time paths both read the modified spec.

## References

- `game/scenes/arena.gd:317` — `_dispatch_spawns`, where hostiles are stood up with no toughness.
- `game/scenes/arena.gd:373` — the miniboss HP curve, the only ordinary body that scales today.
- `oracle/isekai_oracle/floors/curves.py:44` — tier, pack size, and boss curves by floor.
- `oracle/isekai_oracle/floors/roster.py:36` — the roster and the per-floor boss.
- `game/floors/local_floor_generator.gd:10` — the offline generator's "boss every floor".
- `game/run/run_state.gd` — `KILL_HEAL_FRACTION` and `_heal_victor` from #150.
- `oracle/isekai_oracle/services/credit_service.py:214` — `ingest`, the credit engine D-VITALS extends.
- `game/net/effect_interpreter.gd:82` — the one place proficiency reaches the runtime today.
- `docs/lore/0001-the-one-truth.md` — RFC 0003's lore document, which D-WAR extends.

## Issues

Issues: _(filled by `/sprint-buildout`)_
