# RFC 0019 — The lost

**Status:** filed — milestone [v0.16.0](https://github.com/mattwwarren/isekai/milestone/17) filed, issues #1091–#1100

## Summary

Today a floor the party leaves refills after `respawn_after_ticks` (D-ASCENT),
every floor carries a handful of personas fixed to its document (D-NPC), and a
death builds a fresh stair that carries nothing physical across the turn
(D-WHEEL). The operator's playtest found too many NPCs, social events that are
not really implemented, and rumors with no one to tell them once NPCs become
rare (#1045, #1051).

This RFC makes a cleared floor **cleansed** for the rest of the run: nothing
refills and a kill stays dead. Cleansed ground is where the world's few
**wanderers** move, stepping between adjacent cleansed floors and never into a
fight. The world starts **uninhabited**. Wanderers exist only after a turn
whose dead run cleared floor 10, the false bottom. That turn brings the run
back as one of **the lost**, a wanderer named from the record, with no skills
and no build, who carries the record's rumors. That rotation's few adventurers
arrive alongside. A deeper run carries more lore forward. Rumors exist only
where someone carries them.

Widening the world (more rooms, a second stair, new regions) is not in this
RFC. It is #1053.

## Motivation

From the operator's 2026-11-13 playtest and the design dialogue that followed:

- "there are way too many NPCs", then "there should be like 0-2 on every 10 floor set. people wandering the dungeons are either other adventurers or lost" (#1045).
- "social events aren't really implemented. if anything, we walk back the floor respawn work and 'cleanse' each floor, which potentially enables npc exploration" (#1048).
- Once most floors hold no persona, `rumor_count(floor)` still generates rumors there (`oracle/isekai_oracle/floors/curves.py:227`), but rumors reach the player only through a persona's `rumors` (`floors/rumors.py:256`), so most become unreachable, the record's "the stair remembers" rumors included (#1051).
- Respawn is the last refill farm. RFC 0015's D-LEVELPACE and D-DEFEATPAY removed the level-up as the economy's refill. Climbing back to a refilled floor (`game/floors/floor_state.gd:255-270`) still pays XP, a kill heal and a pool refund on every pass.

The operator's answers in the dialogue are recorded under Resolved decisions.
Q1: A, cleansed for the run. Q2: A, wanderers travel the cleansed stair. Q3: the
lost are who came before, and the world fills as it turns, both only after a run
clears floor 10 ("allow a deep run to build more lore"). Q4: A, widening is its
own RFC. All four readings confirmed.

## Design

### Epic I — The cleansed stair

A floor is cleansed when its last hostile falls, and it stays cleansed for the
rest of the run. Nothing refills. A kill stays dead on a floor the party
leaves half-cleared, so stepping out and back in farms nothing. The floor
document's `respawn_after_ticks` is retired. The reader tolerates it on stored
documents and ignores it, and generators stop writing it. `FloorState`'s
left-floor timer goes away. A death still turns the world to a fresh
stair (D-WHEEL unchanged on that point), so cleansing never crosses a turn.

### Epic II — Wanderers and the lost

The world starts uninhabited: rotation 0 holds no wanderers. A turn admits
wanderers into the new rotation only when the run that turned it cleared floor
10 (D-BOTTOM's false bottom). Such a turn does two things:

- It admits that rotation's **adventurers**, 0 to 2 per ten-floor set, through the per-decade budget #1045 builds. Rotation `add_standing` kin spend from the same budget.
- It brings the dead run back as one of **the lost**: a persona named from the record (D-MEMORY), with no skills, no effect and no build. It starts near the floor where the run fell and carries the record's rumors. A deeper run carries more of the record forward, so the number of record facts the lost can tell grows with the depth reached, within a clamp (tuning).

A turn whose run died before clearing floor 10 admits no one. Its rotation is
as empty as rotation 0.

A wanderer's floor is run state on the authority (D-AUTH), laid over the
immutable floor documents (D-FLOOR). A floor document still names the
wanderers generated for it, and the authority moves them. Between floors, a
wanderer may step to an adjacent cleansed floor. It never enters a floor that
is not cleansed, so it is never in a fight and never a stray target. A killed
wanderer stays dead for the rotation. There is no backfill for a wanderer,
which matches D-CLEANSE.

Rumors exist only where someone carries them. A floor's generated rumor count
follows the wanderers generated for it, so a floor with none generates none.
The record's rumors go to the lost. A conversation still resolves a persona by
its id, wherever the persona has walked.

## Phasing

| Wave | Track A (oracle) | Track B (game) |
|------|------------------|----------------|
| 0 (seams) | S1 — retire respawn, mark the lost | — |
| 1 | A1 — the unlock · A2 — the lost · A3 — rumors follow carriers | B1 — the cleansed stair |
| 2 | — | B2 — wanderers walk the cleansed stair |
| 3 | E1 — playtest the lost | C1 — ARCHITECTURE.md |

A1 starts after #1045 merges, because it gates #1045's per-decade budget.
B1 and #1043 both touch the floor's hostile roster, so whichever lands second
merges main first.

## Resolved decisions

- **D-CLEANSE — A cleared floor stays cleansed for the run.** A floor is cleansed when its last hostile falls, and nothing on it refills for the rest of the run. Cleansed state is party-wide, as floor state is today; per-player floor state (#581) must carry it per player when it lands. A kill stays dead on any floor, cleansed or not. D-ASCENT's "a left floor refills" is reversed: stairs still go up, and a left floor stays as it was left. The floor document's `respawn_after_ticks` is retired: readers tolerate and ignore it, and writers stop emitting it. D-WHEEL is unchanged: a death turns the world to a fresh stair.
- **D-WANDER — Wanderers walk the cleansed stair.** A wanderer's floor is run state on the authority, laid over immutable floor documents (D-FLOOR unchanged). Between floors, a wanderer may step only to an adjacent cleansed floor and never enters one that is not cleansed. A killed wanderer stays dead for the rotation, with no backfill. D-NPC's backfill no longer applies to wanderers. NPCs still run the player's engine.
- **D-UNLOCK — The world is uninhabited until a run clears floor 10.** Rotation 0 holds no wanderers. A turn admits wanderers into its new rotation only when the run that turned it cleared floor 10 (D-BOTTOM). A turn whose run did not admits no one. An admitting turn gives the rotation 0 to 2 adventurers per ten-floor set, and rotation `add_standing` kin spend from that budget, not on top of it (D-GROW reworded).
- **D-LOST — The run that turned the wheel returns as one of the lost.** An admitting turn mints one lost persona from the dead run's record. It is named from the record, carries no skill, effect or build (D-MEMORY's "never a build" holds), starts near the floor the run fell on, and carries the record's rumors. The count of record facts it can tell grows with the deepest floor the run reached, within a clamp (tuning). D-WHEEL gains one thing that crosses a turn: this persona, made from the record.
- **D-RUMORCARRY — A rumor needs a carrier.** A floor's generated rumor count follows the wanderers generated for it, so a floor with none generates none. The record's rumors (D-MEMORY) are assigned to the lost. A conversation resolves a persona by its id wherever the persona has walked. On a turn that admits no one, the record's rumors reach nobody that rotation. That is accepted: the stair remembers only what a deep run lived to tell.

## Tickets

### S1 — Contract: retire respawn, and mark a persona as an adventurer or the lost

- **Epic:** none
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** The floor document's `respawn_after_ticks` (`game/autoload/contract_loader.gd:67`, validated at `game/autoload/contract_floor_checks.gd:81` and `:103`, emitted at `game/floors/local_floor_generator.gd:373` and in `game/floors/local/floor_*.json`) becomes optional and ignored. A persona entry gains an optional `kind` (`adventurer` or `lost`), and a `lost` persona carries the record facts it can tell. Reader-first, recorded in `contract/README.md`, with golden fixtures for a floor without `respawn_after_ticks` and a floor carrying a lost persona.
- **Scope:** D-CLEANSE, D-LOST
- **Acceptance:**
  - Both sides validate a floor with and without `respawn_after_ticks`, and a persona with each `kind`; an unknown `kind` is refused.
  - The contract round-trip job passes on the new fixtures.
  - `contract/README.md` states the deploy order and what an older build does with each new field.

### A1 — Oracle: the unlock gates the wanderer budget

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Start after #1045 merges; gate its per-decade persona budget (`oracle/isekai_oracle/floors/curves.py:217` `persona_count` as #1045 leaves it, applied in `floors/personas.py:212` `generate_personas`) on the world's unlock, so rotation 0 and any rotation turned by a run that did not clear floor 10 generate no personas. Decide in planning which record fact or `run_ended` field (`deepest_floor`, `services/run_service.py:235`) proves floor 10 was cleared, and make `add_standing` kin (D-GROW) spend from the same budget.
- **Scope:** D-UNLOCK
- **Acceptance:**
  - Rotation 0 generates no persona on any floor.
  - A rotation turned by a run that cleared floor 10 generates 0 to 2 personas per ten-floor set; one turned by a run that did not generates none.
  - `add_standing` kin never push a ten-floor set past 2.

### A2 — Oracle: the lost return

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1, A1
- **Context:** In `floors/turn.py:808` `turn_world`, an admitting turn mints one `lost` persona for the new rotation from the dead run's record (D-MEMORY: a name and facts, no skill or build), placed on the generated floor nearest where the run fell, with a count of record facts it can tell that grows with the run's deepest floor inside a clamp (tuning). Keep it in the turn's own transaction behind a savepoint and a logged failure, the same shape as `_settle_answer` (`floors/turn.py:596`), so a failed mint never fails the close.
- **Scope:** D-LOST, D-UNLOCK
- **Acceptance:**
  - An admitting turn yields exactly one lost persona in the new rotation, named from the record and carrying no skill or effect.
  - A deeper run's lost persona carries at least as many record facts as a shallower one's, up to the clamp, pinned by a test.
  - A failed mint logs one line and the run's close, the turn and the audit row still commit.

### A3 — Oracle: rumors follow their carriers, and wanderers are not backfilled

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** A1, A2
- **Context:** `rumor_count(floor)` (`floors/curves.py:227`) generates rumors on every floor, and `assign_persona_rumors` (`floors/rumors.py:256`) hands them to personas; make a floor's generated rumor count follow the wanderers generated for it (none, then no rumors), assign `mint_record_rumors` (`floors/rumors.py:153`) output to the lost, and stop `apply_backfill` (`floors/writers.py:57`) from replacing a killed wanderer.
- **Scope:** D-RUMORCARRY, D-WANDER
- **Acceptance:**
  - A floor generated with no wanderer carries no rumor.
  - The record's rumors appear only on a lost persona.
  - Killing a wanderer enqueues no backfill.

### B1 — Game: the cleansed stair

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `FloorState` refills a left floor after `respawn_after_ticks` (`enter_floor` calls `_restand_hostile_roster`, `game/floors/floor_state.gd:251` and `:284`, gated at `:255-270`); remove the refill so a kill stays dead on every floor, mark a floor cleansed when its last hostile falls, keep that for the run, and remove the left-floor timer that reads the field. #1043 also edits the floor's hostile roster, so whichever lands second merges main first.
- **Scope:** D-CLEANSE
- **Acceptance:**
  - Leaving and re-entering a floor, after any number of ticks, never brings a killed hostile back.
  - A floor whose last hostile falls reports cleansed for the rest of the run, and a death's fresh stair starts uncleansed.
  - `scripts/gameplay-test.sh` and the full-run bot still pass with no respawn.

### B2 — Game: wanderers walk the cleansed stair

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, B1
- **Context:** Keep each wanderer's current floor as authority run state laid over the floor documents, replicated to peers. At each floor transition, let a wanderer step to an adjacent cleansed floor (seeded, never into a floor that is not cleansed). Spawn it on whichever floor it is on, wherever its document named it. The conversation path (`PlayerActor.nearest_conversation_target`, `game/actors/player_actor.gd:824`) still resolves it by persona id. Place an arriving wanderer through `_first_clear_position` (`game/floors/floor_spawner.gd:500`), so it never lands on a standing body (#1034). Replay wanderer floors and cleansed state to a peer that joins or reconnects, and check the roster replay #499 describes. New behaviour goes in new files.
- **Scope:** D-WANDER
- **Acceptance:**
  - A wanderer is never present on a floor that is not cleansed.
  - A wanderer that stepped floors can still be spoken to, and its conversation reaches the oracle under its own persona id.
  - Two peers agree on every wanderer's floor after a transition.

### E1 — Docs: playtest the lost

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A1, A2, A3, B1, B2
- **Context:** File a dated report under `docs/playtests/` from an operator run that clears floor 10, dies and plays the next rotation, plus fixed-seed bot runs. Report per rotation the wanderers present, whether the lost appeared and what it told, rumors reached, and what climbing back up to a cleansed floor is now worth, with a keep or change recommendation for the lost's record-fact clamp. The report decides nothing.
- **Scope:** D-UNLOCK, D-LOST, D-RUMORCARRY
- **Acceptance:**
  - The report shows rotation 0 empty, and an admitting rotation's lost persona with the record facts it told.
  - The record-fact clamp gets a keep or change recommendation with its evidence.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** E1
- **Context:** The operator's pull request: add D-CLEANSE, D-WANDER, D-UNLOCK, D-LOST and D-RUMORCARRY, and reword D-ASCENT, D-NPC, D-WHEEL, D-GROW (including its refused "a changed respawn timer", now moot) and D-MEMORY as the decisions above state.
- **Scope:** D-CLEANSE, D-WANDER, D-UNLOCK, D-LOST, D-RUMORCARRY
- **Acceptance:**
  - Each decision above appears in ARCHITECTURE.md, and each reworded entry cites this RFC.
  - The operator merges it.

## References

- `game/floors/floor_state.gd:255-270` — the left-floor refill on `respawn_after_ticks`, removed by B1.
- `game/autoload/contract_loader.gd:67` — `FLOOR_RESPAWN_AFTER_TICKS`.
- `game/autoload/contract_floor_checks.gd:81` and `:103` — the field's validation.
- `game/floors/local_floor_generator.gd:69` and `:373` — `RESPAWN_AFTER_TICKS` and where the mirror emits it.
- `oracle/isekai_oracle/floors/curves.py:217` — `persona_count`, the per-floor count #1045 replaces with a per-decade budget.
- `oracle/isekai_oracle/floors/curves.py:227` — `rumor_count`, rumors on every floor.
- `oracle/isekai_oracle/floors/personas.py:212` — `generate_personas`.
- `oracle/isekai_oracle/floors/rumors.py:153` — `mint_record_rumors`, the record's rumors.
- `oracle/isekai_oracle/floors/rumors.py:256` — `assign_persona_rumors`, the only rumor carrier today.
- `oracle/isekai_oracle/floors/writers.py:57` — `apply_backfill`, which replaces a killed persona.
- `oracle/isekai_oracle/floors/turn.py:596` — `_settle_answer`, the savepoint shape A2 copies.
- `oracle/isekai_oracle/floors/turn.py:808` — `turn_world`, where a turn runs.
- `oracle/isekai_oracle/services/run_service.py:235` — `deepest_floor` on `run_ended`.
- `game/actors/player_actor.gd:824` — `nearest_conversation_target`.
- `game/floors/floor_state.gd:251` and `:284` — `enter_floor` calling `_restand_hostile_roster`, the refill B1 removes.
- `game/floors/floor_spawner.gd:500` — `_first_clear_position`, which B2 reuses to place an arriving wanderer.
- `ARCHITECTURE.md:77` (D-NPC), `:104` (D-WHEEL), `:298` (D-MEMORY), `:314` (D-GROW), `:1051` (D-ASCENT), `:1061` (D-BOTTOM) — the entries this RFC rewords or relies on.

## Handoff Brief

**Authored:** 2026-11-14 at 45b589eb
**Exit:** 1 sprint block

### Decisions

- **D-CLEANSE, D-WANDER, D-UNLOCK, D-LOST, D-RUMORCARRY** — as stated under Resolved decisions. Rationale: the operator's answers in the 2026-11-13 dialogue. Reverses at: ticket hardening, if the code contradicts one.
- Q1: cleansed for the run, A. Q2: wanderers travel the cleansed stair, A. Q3: "C + A but only after floors through 10 are cleared? allow a deep run to build more lore". Q4: widening is its own RFC, A (#1053).
- Readings confirmed by the operator:
  - (a) The unlock is per turn.
  - (b) #1045 ships as dispatched, and this RFC gates it.
  - (c) A killed wanderer stays dead for the rotation.
  - (d) `add_standing` kin spend from the 0 to 2 budget.

### Rejected approaches

- **A remnant regrows on a left floor** — two more knobs, and "cleanse" stops meaning clean.
- **Cleansed ground survives the wheel** — reverses D-WHEEL and D-FLOOR. Its widening half is #1053.
- **Wanderers only appear on cleansed ground** — appearance, not exploration.
- **Wanderers roam uncleared floors under their own engine** — needs an off-screen simulation the authority does not have.
- **Arrivals on top of the budget, every rotation** — the population grows without the depth gate the operator chose.

### Evidence

- See References.

### Do not re-adjudicate

- **Cut from scope:** widening the world (#1053); social events' future (they are not really implemented, per the operator); the vitals HUD (#1042).
- **Deferred:** which record fact proves floor 10 was cleared → A1's planning. The lost's record-fact clamp → E1's report.
- **Exit choice:** Exit 1, because five new decisions and five reworded standing entries need RFC provenance for the operator's ARCHITECTURE.md pull request.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC, then dispatch by wave. S1 and B1 can start at once. A1 waits on #1045 as well as S1.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR, this RFC included; E1 needs the operator at the machine; C1 is the operator's ARCHITECTURE.md pull request.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: milestone [v0.16.0 — The lost](https://github.com/mattwwarren/isekai/milestone/17)

- Epics: I #1091, II #1092
- Sprint 1: S1 #1093, A1 #1094, A2 #1095, A3 #1096, B1 #1097
- Sprint 2: B2 #1098
- Sprint 3: E1 #1099, C1 #1100
- Answers #1048 and #1051; #1053 stays open as the widening RFC
