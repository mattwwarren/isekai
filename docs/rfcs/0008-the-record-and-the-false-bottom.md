# RFC 0008 — The record and the false bottom

**Date:** 2026-09-24
**Status:** shipped — [v0.5.0](https://github.com/mattwwarren/isekai/milestone/5) closed, issues #384–#397; C1 #397 merged
**Project:** isekai (異世界)
**Milestone:** [v0.5.0 — The record and the false bottom](https://github.com/mattwwarren/isekai/milestone/5)
**Issues:** #384–#397

## Summary

[Lore 0003](../lore/0003-the-account-from-above.md) gave the world a surface:
the villages whose bravest went down first, the record that says nobody makes
it past floor five, and the belief that the stair has a bottom. This RFC gives
the engine the three moments that make that account playable and then prove it
wrong, one floor at a time.

**The bravest are on floor five.** The miniboss on the fives is no longer an
anonymous tyrant with an ember bonus. It is a named body, the village's bravest,
held by the Rote with one figure still its own. Besting it — by strike or by
word — yields that figure as a rite stamped with their name, through the paths
the game already has: a social break teaches, and a kill is the Chorus naming
what it saw. The surface's record moves.

**The boss taunts.** When floor five's bravest fall, the boss on floor ten
speaks, once, on a card: who they are, that the bravest were theirs, and that
they are the end of this. The floor they stand on has not been generated yet,
so their identity is a pure function of the run seed, computable at any depth,
and the document that eventually carries them agrees.

**The bottom is false.** When the tenth-floor boss dies, the stairs do not
simply open. The player is told the floors below are open and is asked the one
question the game has never asked: go back up and let it all refill, or go on.
Going back ends the run alive, with everything the body holds. Going on is the
descent without end: the oracle's (D-FLOOR) when one is configured, which is
the full experience and the one this design favours, and the offline mirror's
otherwise, which follows the same cadence and is not cut off. A later version
may reserve the full descent for online play and reset the body on a return;
this RFC does neither, so testing is never arbitrarily stopped at ten.

A seam ticket also rewords one clause of `world_flavor`, per the operator's
answer recorded in Lore 0003: the city did not forget the stair; it forgot
that there was ever a time before it.

## Motivation

The engine already promises what this RFC delivers, and does not deliver it.

- The miniboss event's copy reads *"Defeat it and the descent will remember
  you."* What defeating it does is add an ember bonus to the floor clear
  (RFC 0006, `embers += 1 + floor / 5 + miniboss_bonus`). Nothing is
  remembered; nothing carries a name. The miniboss itself has no name, no
  archetype, and no figure — it is a fodder body with a bigger bar
  (`arena.gd`, `_spawn_miniboss`).
- The floor-five rumor template says *"Something on floor {n} answers to
  {boss_archetype}"*, and on floor five, which has no boss, it says the floor
  answers to no one. The engine already wants a floor's people to talk about
  what stands below. It has nothing to tell them.
- The boss on floor ten opens the stairs to eleven exactly as floor three opens
  them to four. D-CADENCE gives the tenth floor a boss and gives beating it no
  meaning. There is no moment in the game where the descent is anything but
  one more floor.
- The only way a run ends today is a death (D-DEATH; `game_over_flow.gd` is the
  sole caller of `RunState.end_run`). A body that has beaten the first boss has
  no way to stop while it is winning, and nothing above knows it happened.
- D-FLOOR calls the offline mirror "deliberately bounded", and the local
  generator follows the cadence without limit. This RFC relies on the
  generator as built and leaves D-FLOOR's wording alone: the operator's
  direction is that offline play is not cut off, and the online descent is
  favoured by being the fuller one, not by being the only one.

The lore rule in 0001 is that no lore is invented the engine cannot enforce and
no mechanic is left unspoken. The account from above leaves the engine with
three unspoken mechanics. This RFC speaks them.

## Design

### What the engine does today, and what has to move

Read against the tree at `21d1a0a` on 2026-09-24, before filing. Each item is
a mechanic this RFC leans on, what the code does now, and the change a ticket
below carries. The first three are the ones that would have failed silently.

1. **Teaching is persona-only.** `domain/social.py`'s `detect_taught_break`
   returns nothing unless the broken target's id is `npc:persona:*`, and
   `teaching_service` reads the teacher off the floor document's `personas`.
   A miniboss is `enemy:miniboss:<event id>` and has no persona. The game side
   is already fine: `EnemySquare` enters every break state, and `yield` stops
   it in place. The gap is entirely the oracle's. A3 gives the teaching
   service a second lookup: an `enemy:miniboss:` target resolves to the floor
   document's miniboss object as teacher. The `enemy:` prefix stays, because
   the `npc:`/`enemy:` split is what `FloorState` uses to decide who refills,
   and the bravest refill.
2. **A taught skill takes the teacher's own crossed motif.** `enqueue_taught`
   picks the teacher's highest crossed motif, then the player's, and skips
   when neither has one. The bravest have no crossings. D-MOTIF allows a
   shipped motif document as a source, so A3 lets `enqueue_taught` take a
   document-supplied motif id, and the crossing's tier comes off the breaking
   event's `telegraph_tier` as today.
3. **The oracle cannot see a hostile die.** An Event's ctx carries the actor's
   `hp_pct` and the target's `will_pct`, never the target's HP or death. The
   `death` frame's only sender in the game is the player's game-over flow, and
   the oracle's `apply_player_death` treats every actor outside the `npc:`
   space as a player, so a `death` frame for `enemy:miniboss:` would today
   prune a nonexistent ledger and teach nothing. S1 and A3: the game sends
   `death` for the bravest, the link routes `enemy:` deaths to the reward path,
   and `apply_player_death` checks the player id space explicitly. S1 also
   confirms whether persona deaths are sent by the game at all; no sender was
   found on this tree.
4. **There is no run on the oracle.** Nothing oracle-side carries a run id or
   seed; the oracle knows a world, actors, and each event's `ctx.floor`.
   "Stored on the run" has nowhere to live. The taunt is keyed by actor, which
   is per body as settled, and is re-armed when that body's run ends: a
   `death` frame or the new `returned` frame. D-TAUNT and A4 say so.
5. **A body's identity outlives its run.** `RunState` lives for one process
   and starts fresh on launch; the player's actor id is minted from the
   multiplayer peer id, so a solo host is the same actor every launch. The
   oracle's skill ledger is per actor and is pruned only by
   `apply_player_death`. So the oracle already keeps everything unless the
   body dies: D-RETURN's "keeps what it holds" is, oracle-side, doing nothing.
   Game-side, `start_run` resets level, XP, embers, upgrade points, and
   upgrade levels, and that is what a return resets too: a return is a death
   without the ledger prune. Whether run-owned progress should also survive is
   a settle item below.
6. **Going back is a walk.** `FloorTransitions.ascend` moves one floor at a
   time by the stairs up; there is no warp to the hub. Every floor left for
   its `respawn_after_s` has refilled (D-ASCENT), so a return from ten is ten
   refilled floors climbed. This RFC keeps it a walk and says so on the
   screen; a warp is a settle item.
7. **Run-level screens are per body.** `RunState`'s origin and run-event
   choices are requested per actor id, and `end_run` ends the run for every
   body on a listen server. The false-bottom screen is asked per body; the
   run ends when every body has returned or died; a body that goes on keeps
   the run alive for the others.
8. **The miniboss is an event, not a spawn.** `Arena._spawn_miniboss` spawns
   from the floor event with formula HP and will, and `floor_event` is
   `additionalProperties: false`. S1 extends the event (or adds a `miniboss`
   object keyed by the event id) rather than the roster.
9. **The taunt is a new model-call kind.** `ModelCallKind` has invention,
   teaching, evolution, offer, backfill, mining, and conversation. A4 adds
   `taunt`, on the backfill job's shape.
10. **Ten shipped motifs.** `contract/motifs/shipped.json` carries ten, and the
    First Loan's six rites use six of them. The bravest's figure may coincide
    with the player's loan; that is the same figure with a different name on
    it, and A1 does not exclude it.

What already works and needs no ticket: hostiles enter and leave break states
on the game side; the full-run bot answers screens through the same choose
call the level-up screen uses, so B3's bot acceptance is reachable; the boss
spawn already carries the document's archetype; and the local generator
already produces floor eleven.

### Epic I — The bravest

The miniboss on every floor that is five modulo ten is the village's bravest:
a named body from the shared name pool, an archetype of *the bravest*, and one
figure — a motif id drawn from the shipped motif catalogue, seeded, the way the
First Loan's rites are keyed to shipped motif triggers. That figure is what got
them this far; the Rote has the rest of them.

Besting them yields the figure, by whichever of the two existing paths applies.
A social break of their will (D-SOCIAL) is the standing teaching under
pressure: the oracle's taught path runs with the bravest as teacher, and the
rite carries `provenance.taught_by` naming their persona. A kill is the Chorus
naming what it saw them do, one last time: the same invention runs over the
same motif with a Chorus teacher, and `taught_by` carries the loan's
`chorus:<name>` convention. Both paths produce an invented skill at proficiency
zero on a shipped motif trigger, so it fires only when the player makes the
bravest's figure and grows only by being made. D-LOAN's line holds: nothing but
the origin grants an authored skill. This grants an invented one, from a named
figure, with a name on it.

The ember bonus stays. The reward is the rite, and the surface's record changing
is the rest of it: a floor-five rumor names the bravest by name, and once they
fall, the rumor pool on every later floor of the run may say who bested them.

### Epic II — The taunt

The boss on a boss floor is a pure function of the run seed and the floor
number — name from the pool, archetype from the boss archetype set — and is
computable on floor five without generating floor ten. The floor-ten document,
when it is generated on floor nine (D-FLOOR), carries the same name and
archetype, so the promise made at five is kept at ten.

When floor five's bravest fall — floor five only; the bravest on fifteen and
twenty-five are named and yield as D-BRAVEST says, and nobody speaks for them
— the boss speaks. One line, first person, in the persona register: who they
are, that the bravest were theirs, and that they are the end of this. The model
writes it against the world and the bravest's death, through the backfill
prompt's shape; a recorded fixture serves it offline. The line is delivered on
a card, not a screen (D-CARD): the world is speaking, and the card is where the
world speaks. The card is skippable from its first frame, like the opening.

The line is stored on the run so it is shown once and survives a reconnect.
It is never a rumor: a rumor is something a standing knows and can be talked
out of, and a taunt is something said to your face.

### Epic III — The false bottom

The tenth floor's boss presents as the last thing in the Descent, and the
surface believes it. When they die, the floor clears, the stairs stand, and
before they can be used the run asks its one question, on a screen in the plain
register (D-CARD: the game explains, the world does not):

- **Go back.** The player walks up. Reaching the hub ends the run alive
  (`RunState.end_run` gains a second caller). The body keeps everything it
  holds. Every floor below refills as a left floor does (D-ASCENT), and the
  surface's record moves to ten. The next run starts from the hub with the same
  body, and the bravest stand on five again, because the monsters always come
  back.
- **Go on.** The stairs work. Floor eleven and every floor after it follow
  the cadence D-CADENCE already sets: a boss on twenty, on thirty, without
  end. Under `--oracle` they are the oracle's, which is the full experience.
  Offline they are the local mirror's, as every floor already is, and nothing
  stops at ten. The screen does not moralise about which one the player has.

The question is asked once per run and only on the first boss floor. Deeper
bosses open their stairs as they do today; the surface has no record past ten
and nothing there to update.

The body survives a return whole. The operator's direction is that a later
version will likely make a return a full reset, with the online run as the
full experience; that is a future RFC's, and the ledger a return keeps is also
the seam for reusing a past run's skills, tuned by a second model pass, which
the operator has named as a future update. Neither is built here.

### Epic IV — The city and the record

`world_flavor`'s clause *a city that has forgotten it* reads, literally, that
the city forgot the stair. The operator's answer (Lore 0003, 2026-09-24) is the
opposite: the city forgot that there was ever a time before the stair. The
clause changes to say so, the recorded fixtures re-record against the new
prompt hash (D-LLM), and the dated check in Lore 0002 is re-run. This is a
seam because every invention, backfill, and conversation fixture keys on the
text, and the taunt fixture in Epic II should be captured once, against
the final text.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Seams / docs |
|------|------------------|----------------|--------------|
| 0 (seams, blocking) | | | S1 — contract: the bravest, the boss's name, the taunt · S2 — `world_flavor` re-record |
| 1 | A1 — the bravest on the document · A2 — the boss is a function of the seed | B1 — a named miniboss with a will and a figure | |
| 2 | A3 — the reward path · A4 — the taunt line | B2 — the taunt card | |
| 3 | | B3 — the false bottom and the return | |
| 4 | | | C1 — docs: carry these decisions into ARCHITECTURE.md |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Rewords of standing entries are marked as such.

- **D-BRAVEST — The miniboss on the fives is a named body with one figure, and besting it yields the figure.** The floor document's miniboss carries a name from the shared pool, the archetype `the-bravest`, a `will_max`, and a `motif_id` from the shipped catalogue, seeded. Breaking its will teaches through the existing taught path with the miniboss as teacher; killing it runs the same invention with a Chorus teacher and the loan's `chorus:<name>` provenance convention. Either way the rite is invented, not authored, granted at proficiency zero on that motif's trigger. The bravest die as any hostile does; hostiles have no downed state. The ember bonus is unchanged.
- **D-TAUNT — A boss floor's boss is a pure function of the seed, and the first boss taunts when floor five's bravest fall.** Name and archetype derive from `(seed, floor)` with the keyed RNG and are identical whether computed on floor five or written into floor ten's document. The taunt fires once per body per run, on floor five only, when that floor's bravest are bested: one model-written line in the persona register, served offline from a recorded fixture, stored against the actor (the oracle has no run; the taunt re-arms when the body's run ends by `death` or `returned`), shown once on a card (D-CARD), and skippable from its first frame. No deeper miniboss triggers one.
- **D-BOTTOM — The first boss floor is the false bottom.** When the boss on floor ten dies, the run asks once whether to go back or go on, offline and online alike. Going on is the descent without end on D-CADENCE's cadence: the oracle's under `--oracle`, the local mirror's otherwise, and nothing cuts the mirror off at ten. No deeper boss asks again. A later version may reserve the full descent for online play; this one does not.
- **D-RETURN — A body that walks back up out of the Descent ends its run alive and keeps what it holds.** Reaching the hub after choosing to go back calls `end_run`; everything the oracle owns for the body (skills, proficiency, vitals, verb modifiers) survives untouched, since only `apply_player_death` prunes it, and everything the run owns (level, XP, embers, upgrade points and levels) resets with the next `start_run`, exactly as after a death. A return is a death without the ledger prune. The walk up is a walk: every floor left has refilled (D-ASCENT). The surface's record is the deepest floor a body has returned from, per body (D-SCOPE), and the rumor pool reads it. A later version will likely make a return a full reset with the online run as the full experience, and may reuse a past run's skills after a second model pass; the kept ledger is the seam for both and this RFC builds neither.
- **D-CARD — The world speaks on the card; the game speaks on the screen.** Unchanged. The taunt is the world speaking, so it is a card; the false-bottom question is the game asking, so it is a screen.
- **D-LORE — Lore is imitable, never obeyable.** Unchanged. S2 rewords `world_flavor` to match Lore 0003; the lore still gates nothing.
- **D-WAR — The war is one paragraph of lore.** Unchanged. S2 rewords one clause of that paragraph and mints no new cosmology.
- **D-FLOOR — Oracle generates one floor ahead.** Unchanged. The offline mirror keeps following the cadence past ten, as it does today.
- **D-CADENCE — Bosses every ten floors, minibosses on the fives.** Unchanged. D-BRAVEST says what a miniboss is; D-CADENCE still says where.
- **D-LOAN — The origin is the one authored skill, authored to be replaced.** Unchanged. The bravest's rite is invented from a named motif, and this RFC does not add an authored skill.

### Settled on review — 2026-09-24

Readings of the operator's messages, with the operator's answers:

1. **"The whole system will reset" means the floors, not the body.** Settled:
   the body keeps everything on a return. A later version will likely make it
   a full reset, with online play as the full experience; not this one.
2. **A kill yields the figure, not only a break.** Settled. The bravest die
   when killed, as any hostile does; the kill reward is the Chorus naming what
   it saw, not a second chance. A downed state for hostiles is future tuning
   and out of scope.
3. **The taunt happens on five, the moment the bravest fall.** Settled.
4. **The question is asked once, on the first boss floor only.** Settled, and
   sharpened: only floor five's bravest trigger the taunt. The bravest on
   fifteen and twenty-five are named and yield, and nobody speaks for them.
5. **The surface's record is per body.** Settled. A future update will reuse a
   past run's skills, tuned by a second model pass; D-RETURN's kept ledger is
   the seam and nothing here builds on it.
6. **Offline play is not cut off at ten.** The operator's earlier "online only"
   for going on is superseded: the local mirror continues on the cadence, the
   oracle's descent is favoured by being the fuller one, and testing is never
   arbitrarily stopped.

Open after the code audit, for the operator before buildout:

7. **A return is a walk, not a warp.** Ten refilled floors climbed, with the
   screen saying so. The lore holds either way; the walk needs no new
   mechanic and makes "go back" a real choice. If the operator wants a warp,
   B3 places the body in the hub and the walk is gone.
8. **A return resets run-owned progress** (level, XP, embers, points), as a
   death does, and keeps everything oracle-owned. If run-owned progress should
   survive too, B3 has to persist `RunState` across `start_run`, which today
   nothing does, death included.
9. **On a listen server the question is per body**, and the run ends when
   every body has returned or died. One body going on keeps the run alive for
   the rest.

## Tickets

### S1 — Contract: the bravest, the boss's name, and the taunt

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-BRAVEST needs the floor document to carry a named miniboss with a will and a figure, D-TAUNT needs the boss entry to carry a name and the run to carry a taunt line, and D-RETURN needs a way for the game to tell the oracle a body returned. Add `name`, `will_max`, and `motif_id` to a miniboss floor event (`floor_event` is closed, so the schema grows or a `miniboss` object keyed by the event id sits beside `boss`), `name` to `boss`, a `taunt` object (`actor`, `floor`, `boss_name`, `text`), and a `returned` link message (`actor`, `deepest_floor`, `epoch`), with fixtures for each. The `death` frame's description stops saying only persona-backed deaths are worth reporting: a bravest's death is. Confirm on this tree whether the game sends `death` for persona-backed NPCs at all; the only sender found is the player's game-over flow.
- **Scope:** D-BRAVEST, D-TAUNT, D-RETURN
- **Acceptance:**
  - A floor-five document with a named, willed, motif-bearing miniboss validates and round-trips on both sides in CI; one on floor three with a miniboss is rejected, as today.
  - A boss entry carries `name` and round-trips; a `taunt` object and a `returned` link message validate with fixtures for present and absent.
  - A `death` frame whose actor is `enemy:miniboss:*` validates, and the finding on persona-backed NPC deaths is recorded on the ticket.
  - The drift test between the schema and both implementations passes.

### S2 — Oracle: the city forgot the time before the stair

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** `world_flavor`'s clause "a city that has forgotten it" is replaced with a clause that says the city no longer remembers a time before the stair, per the operator's answer in Lore 0003. Every recorded capture keys on the prompt text (D-LLM), so this is a re-record of the invention, backfill, mining-adjacent, and conversation fixtures against the LAN model, and a re-run of Lore 0002's dated check.
- **Scope:** D-LORE, D-WAR
- **Acceptance:**
  - `world_flavor` no longer contains "forgotten it" and says the city does not remember a time before the stair, in one clause, with the rest of the paragraph unchanged.
  - Every recorded fixture whose prompt carries `world_flavor` is re-recorded and `pytest` passes in recorded mode with no by-motif fallback.
  - Lore 0001's "The ground this stands on" quotes the new paragraph; Lore 0002's "Checked against the prompts" section gains a new dated entry; Lore 0003's first disagreement is marked settled.

### A1 — Oracle: the bravest on the document

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** The floor generator's miniboss event on the fives gains a name from the shared pool that no persona on the floor is using, the archetype `the-bravest`, a `will_max` off the depth curves, and a `motif_id` drawn by keyed RNG from the shipped motif catalogue. The miniboss event's title and text change to name them. The floor-five rumor pool gains a rumor naming the bravest.
- **Scope:** D-BRAVEST
- **Acceptance:**
  - A generated floor five carries a miniboss with a name, `the-bravest`, a positive `will_max`, and a `motif_id` present in `contract/motifs/`; the same seed yields the same three across runs.
  - The miniboss's name is not shared with any persona on that floor.
  - At least one rumor on floor five names the bravest by name.

### A2 — Oracle: the boss is a function of the seed

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** A boss floor's `name` and `archetype` derive from `(seed, floor)` through the keyed RNG so they can be computed before the floor is generated. The floor generator writes them into the boss entry; a pure function exposes them to the taunt path. The floor-five rumor template that names a boss archetype now names the boss below by name.
- **Scope:** D-TAUNT
- **Acceptance:**
  - A pure function of `(seed, floor)` returns the boss name and archetype for a boss floor and raises for a non-boss floor.
  - A generated floor ten's boss entry carries exactly the name and archetype that function returns for `(seed, 10)`.
  - The floor-five rumor about what is below names the floor-ten boss by name.

### A3 — Oracle: the reward path

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1
- **Context:** Teaching today is persona-only (`detect_taught_break` requires an `npc:persona:` target and `teaching_service` reads the teacher off `personas`) and `enqueue_taught` takes the teacher's own crossed motif. Extend both: an `enemy:miniboss:` target resolves to the floor document's miniboss as teacher, and `enqueue_taught` accepts a document-supplied shipped motif id (D-MOTIF's shipped source), with the crossing's tier off the event's `telegraph_tier`. On `yield`, that path runs with the miniboss as teacher. On the bravest's death — an ordinary hostile death, no downed state, reported by the game as a `death` frame — the link routes `enemy:` deaths to the same invention with a Chorus teacher, `taught_by` set to `chorus:<name>` per `contract/origins/shipped.json`, and `apply_player_death` checks the player id space explicitly instead of treating every non-`npc:` actor as a player. The model-call record says which path produced the rite, and the oracle keeps the actor's record depth. Applies on every floor that is five modulo ten.
- **Scope:** D-BRAVEST
- **Acceptance:**
  - A `yield` break on a floor-five miniboss enqueues a taught invention whose provenance names the miniboss and whose motif is the document's; a `death` frame for it enqueues one whose `taught_by` is `chorus:<name>`; both produce a validated skill at proficiency zero on that motif's trigger.
  - A `death` frame for an `enemy:miniboss:*` actor never reaches `apply_player_death` and never schedules a backfill; a player's `death` frame still does what RFC 0007 A2 says.
  - A second best of the same bravest in the same run enqueues nothing.
  - Recorded fixtures cover both paths and no test reaches a model.

### A4 — Oracle: the taunt line

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A2, S2
- **Context:** On floor five's bravest falling, and only floor five's, the oracle writes the boss's taunt with a new prompt shaped like the backfill prompt: the world, who died and where, and who is speaking (the floor-ten boss's name and archetype, from A2). One or two sentences, first person, persona register, supplied names only. The line is stored against the actor as a `taunt` object (the oracle has no run) and pushed to the game; a `death` or `returned` frame for that actor re-arms it. `ModelCallKind` gains `taunt`, on the backfill job's shape. The prompt is checked against Lore 0002 before the fixture is recorded.
- **Scope:** D-TAUNT
- **Acceptance:**
  - Floor five's bravest falling enqueues exactly one taunt job per actor per run, whose prompt carries `world_flavor` as "The world", names the bravest as the one who died, and names the floor-ten boss as the speaker; the bravest falling on fifteen enqueues none, and a second floor-five fall before the actor's run ends enqueues none.
  - The stored taunt round-trips through the contract, is returned on `hello` for the actors it names, and is re-armed by a `death` or `returned` frame.
  - The model-call record for the taunt carries kind `taunt`.
  - A recorded fixture serves the line offline; Lore 0002's reserved words and persona rules are honoured by the prompt text.

### B1 — Game: a named miniboss with a will and a figure

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `Arena._spawn_miniboss` spawns from the document's name, `will_max`, and archetype instead of formula defaults, keeps the `enemy:miniboss:` id, and the body is breakable by social verbs like any body (D-SOCIAL). The offline generator mints the same fields deterministically. The miniboss's name is shown where a persona's would be.
- **Scope:** D-BRAVEST
- **Acceptance:**
  - A floor-five miniboss spawns with the document's name and `will_max`, and a social break on it emits the same break event a persona's would, with the miniboss's actor id.
  - The offline generator's floor five carries a named miniboss that validates against the contract.
  - gdUnit4 covers spawn-from-document and the break; `TestSupport.assert_input_flag_clear` passes after each test.

### B2 — Game: the taunt card

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1, A4
- **Context:** When the run receives a `taunt`, the game shows it once as a card in the opening's staging (black ground, iris, serif, flicker), skippable from the first frame, then returns input to the player. A reconnecting peer who has not seen it sees it; one who has does not. Offline, the card shows the recorded line.
- **Scope:** D-TAUNT, D-CARD
- **Acceptance:**
  - A scripted run that fells the floor-five miniboss shows one card carrying the boss's name; the floor-fifteen miniboss falling in the same run shows none.
  - Any input on the card's first frame dismisses it and the input-handled flag is clear afterward.
  - A playtest capture of the card is filed under `docs/playtests/`.

### B3 — Game: the false bottom and the return

- **Epic:** III
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** B2
- **Context:** On the first boss floor's clear, the authority opens a screen in the plain register with two answers: go back, or go on. Go on releases the stairs down, offline and online alike; the local mirror already generates floor eleven. Go back marks the body as returning and says on the screen that the way up is ten refilled floors; `FloorTransitions.ascend` is unchanged, and a returning body reaching the hub sends `returned` with its deepest floor. The run ends (`RunState.end_run`) when every body has returned or died, and the next `start_run` resets run-owned progress as it does after a death while the oracle-owned ledger is untouched. The screen is requested per actor like the origin choice, is authority-owned, and, like the downed panel, never opens with no available answer. The full-run bot and scripted play answer it so offline test runs never stall.
- **Scope:** D-BOTTOM, D-RETURN
- **Acceptance:**
  - Killing the floor-ten boss opens the screen exactly once per body per run; deeper boss floors open their stairs with no screen.
  - Choosing go back and reaching the hub sends `returned`, ends the run once every body has returned or died, and every skill the body held is still in `SkillLedger` after the next `start_run` while level, XP, embers and points are reset.
  - On a listen server, one body going on keeps the run active while another returns.
  - Choosing go on releases the stairs and floor eleven loads both offline and under `--oracle`.
  - The full-run bot's offline run passes the screen and reaches floor eleven.
  - A joining peer sees the same screen state the authority holds.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 4
- **Depends on:** A3, A4, B3
- **Context:** Add D-BRAVEST, D-TAUNT, D-BOTTOM, and D-RETURN to ARCHITECTURE.md as one-paragraph principles under the concerns they belong to, and note D-FLOOR, D-CADENCE, and D-LOAN as unchanged. Update Lore 0003's "The fifth floor" to say the record is now a thing the engine keeps. The operator approves and merges this pull request; no agent merges a change to ARCHITECTURE.md.
- **Scope:** D-BRAVEST, D-TAUNT, D-BOTTOM, D-RETURN
- **Acceptance:**
  - Each new `D-*` appears in ARCHITECTURE.md with a link to this RFC's resolved decisions.
  - D-FLOOR, D-CADENCE, and D-LOAN are cited as unchanged and their text is not edited.
  - No `confirmed by the operator` line is written by an agent.

## References

- `oracle/isekai_oracle/floors/events.py:27` — the miniboss event copy that promises the descent will remember you.
- `oracle/isekai_oracle/floors/rumors.py:26` — the floor rumor templates, one of which already names a boss archetype below.
- `oracle/isekai_oracle/floors/personas.py:71` — `unused_persona_name`, the keyed pick from the shared name pool the bravest and the boss reuse.
- `oracle/isekai_oracle/floors/keyed_rng.py` — the keyed RNG that makes a boss's identity a pure function of `(seed, floor)`.
- `oracle/isekai_oracle/domain/social.py:29` — `detect_taught_break` and `persona_id_from_actor`, which today admit only `npc:persona:` teachers.
- `oracle/isekai_oracle/services/teaching_service.py:27` — `maybe_enqueue_teaching`, which reads the teacher off the floor document's personas.
- `oracle/isekai_oracle/invention/service.py:231` — `enqueue_taught`, which takes the teacher's own crossed motif and skips without one.
- `oracle/isekai_oracle/services/skill_service.py:288` — `apply_player_death`, which treats every non-`npc:` actor as a player.
- `oracle/isekai_oracle/models/model_call.py:74` — `ModelCallKind`, which the taunt joins.
- `game/scenes/game_over_flow.gd:294` — the only `death` frame sender found on this tree.
- `game/actors/enemy_square.gd:177` — hostiles already tick every break state, `yield` included.
- `game/net/game_bootstrap.gd:304` — the player body is minted from the multiplayer peer id, so a solo host is one actor across launches.
- `oracle/isekai_oracle/invention/prompt.py:192` — `NPC_VOICE` and `build_backfill_prompt`, the shape the taunt prompt follows.
- `oracle/isekai_oracle/core/config.py:49` — `world_flavor`, the clause S2 rewords.
- `contract/origins/shipped.json` — the `chorus:<name>` provenance convention the kill path reuses.
- `contract/schema/floor.json` — the `boss` and `floor_event` definitions S1 extends.
- `game/scenes/arena.gd:415` — `_spawn_miniboss`, today a formula body with no name.
- `game/floors/floor_transitions.gd:70` — `ascend`, which already knows the hub is floor zero's entry room.
- `game/run/run_state.gd:157` — `end_run`, today called only from the game-over flow.
- `game/floors/local_floor_generator.gd:24` — the offline cadence, which already runs past ten and is left running.
- `game/tools/bot/full_run_bot.gd` — the offline full run that must answer the false-bottom screen.
- `docs/lore/0003-the-account-from-above.md` — the surface's account this RFC makes playable.

## Issues

Issues: Epics #384 (I), #385 (II), #386 (III), #387 (IV). Tickets S1 #388, S2
#389, A1 #390, A2 #391, A3 #392, A4 #393, B1 #394, B2 #395, B3 #396, C1 #397.
Pulled in: #346, #345, #339, #224, #269. Milestone:
https://github.com/mattwwarren/isekai/milestone/5
