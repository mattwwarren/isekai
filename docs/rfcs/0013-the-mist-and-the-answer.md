# RFC 0013 — The mist and the answer

**Date:** 2026-10-24
**Status:** filed — [v0.10.0](https://github.com/mattwwarren/isekai/milestone/11), issues #789–#805; RFC merged in #806; C1 #805 open; #757, #782, #783, #784, #786 pulled in
**Project:** isekai (異世界)
**Milestone:** [v0.10.0 — The mist and the answer](https://github.com/mattwwarren/isekai/milestone/11)
**Issues:** #789–#792 (epics), #793–#805 (tickets); #757, #782, #783, #784, #786 pulled in

## Summary

The point of the game is to become overpowered and force the world to change.
Today half of that loop exists. A player who spams strike grows strong: the
oracle mines the strikes, invents strike-power skills, and grants them. Nothing
answers. A plain strike ignores every attribute on both sides, so a hostile's
attributes cannot push back; an overkilled body dies like any other, so the
player never sees the overpower land; and the world adapts only through the
rotation grammar's two model-proposed moves, which nothing in the record ties
to how the run was won.

This RFC closes the loop in four moves. A plain strike reads the gap curve, so
the striker's `str` against the target's `con` scales the blow and spawn
attributes ship on by default (Epic I). The authority measures overkill at the
death edge, a body hit far past its remaining HP dissolves to mist, and the
same number is folded into the run's record (Epic II). When a run ends in a
wipe, a deterministic rotation op, `answer`, reads the dead run's
overkill-weighted kills and tilts the next rotation's rosters toward what
counters the verb that won (Epic III). And the skills a player is granted stop
flooding in unseen: a crossing grant is skipped for a motif the body already
holds, proficiency reaches the game, and the skill list becomes readable
(Epic IV, mostly pulled-in tickets).

The balance gate stays record-only. Becoming overpowered is the intent, and the
world's answer is the balance.

## Motivation

The operator's Oct 19-20 session is the evidence (`oracle` database, 291 live
model calls exported with `isekai_oracle.invention.export_calls`):

- The run reached floor 6 using strike, dodge and observe only: 289 strikes and
  146 dodges. Strike proficiency sat near 100.
- Mined motifs were strike motifs: 7 motifs carried about 85% of invention
  calls, and the condition `last_verbs = strike,strike,strike` appeared 117
  times.
- 269 of 270 invented skills touch `verb.strike.power`, through `add` and `mul`
  only; the median `mul` is 1.45.
- 240 of 269 judged skills were `balance_dominant`, and 281 jobs were granted
  anyway, because the gate runs in record mode (#607). The operator's intent is
  that this power is the fantasy, not a defect: "the point of the game is to
  become overpowered and force the world to change and adapt."
- 54 player grants in about 40 minutes; 33 of the 34 skills held were never
  used; 22 of the 34 came from automatic crossing grants (#783).
- The player's growing power produced no feedback ("enemies become mist in one
  hit" is the operator's wording for what should happen) and no response.

What the code says:

- A plain strike's damage is multiplied only by typed resistance
  (`game/combat/attack.gd:80`); an untyped strike is exactly 1.0. The gap curve
  exists in both processes (`game/combat/gap_curve.gd:30`,
  `oracle/isekai_oracle/balance/gap.py:32`) and is read only by shape casts and
  hazards. D-ATTR still says "until that ships, every verb uses D-RED's single
  curve."
- Hostile attribute blocks exist (RFC 0012 A2, `stat_block.py`) behind
  `ISEKAI_SPAWN_ATTRIBUTES`, default off (`core/config.py:146`).
- Roster archetypes are drawn uniformly (`floors/roster.py:57`); depth curves
  read only the floor number (`floors/curves.py`).
- The run record already counts verb uses per floor and names killed personas
  with their killers (`domain/run_record.py:13`), but carries no hostile kills
  and no measure of how hard a body was killed.
- Adaptation exists only at a wipe (D-WHEEL) through D-GROW's model-proposed
  `roster_mix`, `add_standing` and `lean`, which default off and need a live
  model.

So a player who never dies never makes the world adapt, and a world that did
adapt has no dial that pushes back on strength.

## Design

### Epic I — The dial

A plain strike reads the gap curve. The striker's `str` and the target's `con`
go through D-GAP's one function, and the blow's HP damage is multiplied by
`2 * gap(str, con)`: exactly 1.0 at equality, bounded in (0, 2), monotone, the
same range typed resistance already uses. A typed strike multiplies both
factors. Which attribute opposes which is one data table in the contract, the
opposition table, keyed by a verb's governing attribute; this RFC fills only
the row strike needs (`str` → `con`) and leaves the rest empty, so no other
verb changes. Spawn attribute blocks ship on by default, because a dial with
no opposition set is a no-op. The balance sim's strike reads the same formula
so recorded verdicts stay honest (D-PREDICT), though the gate stays
record-only.

Because D-ATTR derives `str` from use, strike spam raises the player's `str`,
and the gap curve turns that into more damage: the dial rewards the spam
before the world answers it.

### Epic II — Overkill and mist

The authority computes one number at the death edge: overkill, the killing
blow's damage divided by the HP the body had before it (at least 1.0). The
death report on the link carries it with the killing verb and the blow's damage
type, for every hostile death, not only persona-backed ones. The game
dissolves a body whose overkill reaches a threshold (tuning, starting at 3.0)
into mist: a screen effect, never a card (D-CARD). The oracle folds the same
number into the run's record as overkill-weighted kills per floor, keyed by
killing verb and by damage type. The record still carries nothing of the build
(D-MEMORY): it counts what killed the dead.

### Epic III — The answer

When a run closes on a wipe (D-WHEEL), the oracle derives one `answer` move
from the dead run's record, with no model call: the killing verb with the most
overkill-weighted kills, its share of all weighted kills, and the damage type
that dominated typed kills, if any. The move is stored against the new rotation
like any validated move and applied by the generator to every floor of it
generated afterward. It does three bounded things: it tilts the roster's
archetype draw toward archetypes whose bias raises the opposing attribute
(still one draw per chamber), it raises every hostile's and boss's opposing
attribute by the answer's strength within the contract's scale, and, for a
dominant damage type, it raises resistance to that type. Strength is a small
integer set by the dominant verb's share; a later rotation re-derives it, and
an answer that is not reinforced decays by one step per rotation, so the
world forgets a style the player abandoned. Personas are untouched. `answer`
is never offered to the model, sits outside D-GROW's model-move budget and
outside `ISEKAI_ROTATION_MOVES`, and works offline. The offline mirror is
unchanged.

### Epic IV — Skills you can see

The skills a player gets should be fewer, distinct, and visible. A crossing
grant is skipped when the body already holds a skill on that motif (#783's
recommended option). A skill's proficiency reaches the game (#784), a grant
the game refused or the oracle stripped is no longer acknowledged as delivered
(#786), and the game shows a readable skill list with a skill-fired signal
(#782). One grammar fix rides here: an `hp_pct` condition threshold is a
percent, never a fraction, so `ge 0.5` stops being an always-true condition.

The four numbered tickets above are existing issues pulled into this
milestone, not new tickets; `#757` (splitting the game files at the
1000-line lint cap) is pulled in as wave 0 for the same reason.

## Phasing

| Wave | Contract / oracle | Game | Pulled in |
|------|-------------------|------|-----------|
| 0 (seams) | S1 · S2 · S3 | — | #757 |
| 1 | A1 · A2 | B1 · B2 | #784 |
| 2 | A3 | B3 | #786 |
| 3 | A4 | — | #783 |
| 4 | A5 | — | #782 |
| 5 | E1 (operator, live) | | |
| 6 | C1 (operator merges) | | |

## Resolved decisions

These are proposals until an `ARCHITECTURE.md` pull request merges (C1).
Each is reversible at ticket-hardening if the code contradicts it.

- **D-OPPOSE — A plain strike reads the gap curve through one opposition table.** A strike's HP damage is multiplied by `2 * gap(attacker str, target con)` on top of any typed multiplier; the opposition table, keyed by governing attribute, lives in the contract and fills only `str` → `con` in this RFC. Rewords D-ATTR's "until that ships". The factor 2 and the table's other rows are tuning, not contract.
- **D-SPAWNATTR — Spawn attributes ship on.** `ISEKAI_SPAWN_ATTRIBUTES` defaults on, so every hostile, boss and persona carries its RFC 0012 attribute block; the setting stays as an off switch for tests.
- **D-OVERKILL — One overkill number, measured at the death edge.** Overkill is the killing blow's damage over the HP the body had before it, never below 1.0, computed once by the authority (D-AUTH) and carried on the death report with the killing verb and damage type for every hostile death. A body at or past the mist threshold (tuning, starting at 3.0) dissolves on screen; nothing is shown on a card.
- **D-KILLS — The record counts what killed the dead.** The record folds, per floor, overkill-weighted kills keyed by killing verb and by damage type; each kill weighs its overkill clamped to a tuning cap (starting at 5.0). Rewords D-MEMORY by one counted fact; it still carries no skill, effect or proficiency.
- **D-ANSWER — The world answers a wipe, deterministically.** At a wipe the oracle derives one `answer` move from the dead run's record (dominant killing verb, its share, dominant damage type) with no model call, stores it as a rotation move, and applies it to floors generated afterward: an archetype-weight tilt, an opposing-attribute raise on hostiles and bosses, and a typed-resistance raise, all clamped. It decays one strength step per rotation unless re-derived. It is never offered to the model, sits outside D-GROW's move budget and `ISEKAI_ROTATION_MOVES`, and leaves personas and the offline mirror unchanged. Extends D-GROW and D-WHEEL.
- **D-RECORDGATE — The gate records, the world balances.** The balance gate stays in record mode: a dominant skill is still granted and its verdict recorded. Holding power back is the answer's job, not the gate's.
- **D-GRANT — A crossing grant skips a held motif.** A crossing grant is not made when the body already holds a skill on that motif. Touches D-MOTIF only in what a crossing grants.
- **D-PCT — `hp_pct` thresholds are percents.** An `hp_pct` condition leaf's value must be at least 1 or exactly 0; a fractional threshold is a validation failure, never silently true.

## Tickets

### S1 — Contract: the death report carries overkill, killing verb and damage type

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The `death` link message (`contract/schema/link_message.json:166`) carries actor, floor, killer and time; D-OVERKILL needs `overkill`, the killing `verb` and an optional `damage_type`, and the report must cover every hostile death, not only persona-backed ones and the bravest. Standing entries it must respect: D-AUTH.
- **Scope:** D-OVERKILL
- **Acceptance:**
  - `death` gains `overkill` (number, minimum 1.0), `verb` (the verb enum) and optional, never-null `damage_type`; `overkill` and `verb` are required on new messages and a message written before them still validates on the oracle side.
  - The schema description states that every hostile death is reported, and golden fixtures cover an untyped and a typed kill.
  - Both sides round-trip the new fixtures in the contract job.

### S2 — Contract: the opposition table and the `answer` rotation op

- **Epic:** III
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-OPPOSE needs one shared table of which attribute opposes a governing attribute, and D-ANSWER needs an `answer` op in `contract/schema/rotation.json` that is stored and applied like the other ops but never offered to the model. Standing entries it must respect: D-GROW.
- **Scope:** D-OPPOSE, D-ANSWER
- **Acceptance:**
  - `common.json` defines the opposition table with exactly one row, `str` → `con`, and both sides load it from the contract rather than restating it.
  - `rotation.json` adds `answer` with `verb`, `attribute`, an integer `strength` clamped 1 to 3, and optional `damage_type`, and its description says the op is derived, never offered to the model, and outside the move budget.
  - The model-facing rotation prompt schema is unchanged and its prompt hash does not move.
  - Golden fixtures cover an answer with and without a damage type.

### S3 — Contract: an `hp_pct` threshold is a percent

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** In play the model wrote `hp_pct ge 0.5` in 22 effects; the field is 0 to 100, so those conditions are always true (play export, 2026-10-19). Standing entries it must respect: D-SCHEMA and RFC 0012's proposed D-READ.
- **Scope:** D-PCT
- **Acceptance:**
  - A condition leaf on `hp_pct` with a value strictly between 0 and 1 fails validation on both sides with a named error, and 0 and values from 1 to 100 pass.
  - Recorded fixtures that carry a fractional `hp_pct` threshold are re-recorded or edited and say so in the PR, and no test hits a model.
  - The model-facing schema description of `hp_pct` says it is a percent from 0 to 100.

### A1 — Oracle: spawn attributes ship on

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** `ISEKAI_SPAWN_ATTRIBUTES` (`oracle/isekai_oracle/core/config.py:146`) defaults off, so the floors a player meets carry no attribute blocks and D-OPPOSE would have nothing to oppose.
- **Scope:** D-SPAWNATTR
- **Acceptance:**
  - The setting defaults on, and a floor generated with no environment override carries attribute blocks on hostiles, the boss and personas.
  - Tests that relied on the default-off shape set the setting explicitly, and the floor fixtures that change are re-generated and named in the PR.
  - The offline mirror's floors are unchanged.

### A2 — Oracle: the sim's strike reads the gap curve

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** The balance fight sim must apply D-OPPOSE's multiplier the way the game will, or every recorded verdict describes a game that no longer exists (D-PREDICT, D-SIM). Standing entries it must respect: D-SIM and D-PREDICT.
- **Scope:** D-OPPOSE, D-RECORDGATE
- **Acceptance:**
  - The sim multiplies a strike's damage by `2 * gap(str, con)` using `balance/gap.py` and the contract's opposition table, with shared golden vectors that the game's B1 also pins.
  - A sim body with no attribute block uses equal attributes, so the multiplier is exactly 1.0 and existing verdict tests pass unchanged.
  - The gate's mode is not changed (D-RECORDGATE).

### B1 — Game: a plain strike reads the gap curve

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** A strike's HP damage is multiplied only by typed resistance (`game/combat/attack.gd:80`); D-OPPOSE adds `2 * gap(str, con)` through `game/combat/gap_curve.gd:30`, and the file-size cap means this lands after #757 splits `turn_based_combat.gd`. Standing entries it must respect: D-ATTR, D-AUTH and RFC 0012's proposed D-GAP.
- **Scope:** D-OPPOSE
- **Acceptance:**
  - Every strike's HP damage on the authority is multiplied by `2 * gap(attacker str, target con)` and then by the typed multiplier, read from the contract's opposition table.
  - A body without attributes behaves exactly as today, pinned by a test.
  - The shared golden vectors from A2 pass on the game side, and the gdlint line cap holds in every touched file.

### B2 — Game: measure overkill at the death edge and report it

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `Actor.take_damage` (`game/actors/actor.gd:565`) knows the blow and the HP before it at the death edge; D-OVERKILL computes overkill there once and the death report carries it, with the killing verb and damage type, for every hostile death. Standing entries it must respect: D-AUTH.
- **Scope:** D-OVERKILL
- **Acceptance:**
  - The authority computes overkill as blow damage over pre-blow HP, at least 1.0, exactly once per death, and a remote client never computes it.
  - The `death` message is sent for every hostile death with `overkill`, `verb` and, for a typed blow, `damage_type`.
  - A test covers an exact kill (1.0), a large overkill, and a typed kill.

### A3 — Oracle: the record folds overkill-weighted kills

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S1
- **Context:** The run record (`oracle/isekai_oracle/domain/run_record.py:13`) folds verb uses and persona kills; D-KILLS adds, per floor, overkill-weighted kills by killing verb and by damage type, replay-safe like `VerbUsed`. Standing entries it must respect: D-MEMORY.
- **Scope:** D-KILLS
- **Acceptance:**
  - Each newly claimed `death` report adds `min(overkill, cap)` to its floor's weighted kills under its verb and, if typed, its damage type; a replayed report adds nothing.
  - The new key is optional, so every stored record and `empty_record()` still load unchanged, and the record still carries no skill, effect or proficiency.
  - The record's prompt rendering for D-MEMORY readers is unchanged unless the PR names and justifies the change.

### B3 — Game: an overkilled body dissolves to mist

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** B2
- **Context:** The operator's wording is "enemies become mist in one hit"; a body whose overkill reaches the mist threshold dissolves on screen instead of dropping, so the player sees the overpower land. Standing entries it must respect: D-CARD.
- **Scope:** D-OVERKILL
- **Acceptance:**
  - A hostile whose death carries overkill at or above the threshold (a single named tuning constant, starting at 3.0) plays a mist dissolve on every peer, and below it dies as today.
  - The dissolve is presentation only: it does not delay the death, the drop, the record report or the clock.
  - A headless test pins the threshold branch, and a playtest capture of one mist death is attached to the PR.

### A4 — Oracle: derive the answer at a wipe

- **Epic:** III
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S2, A3
- **Context:** At a run close with reason `death` (D-WHEEL), the oracle derives one `answer` move from the dead run's weighted kills with no model call and stores it against the new rotation, decaying any previous answer the record does not reinforce. Standing entries it must respect: D-WHEEL and D-GROW.
- **Scope:** D-ANSWER, D-KILLS
- **Acceptance:**
  - A wipe with weighted kills stores exactly one `answer` naming the dominant verb, its opposing attribute from the table, a strength of 1 to 3 from the verb's share of weighted kills (thresholds named as tuning), and the dominant damage type when typed kills dominate.
  - A `returned` close, a replayed close, and a record with no kills store no answer; an unreinforced previous answer is carried forward one step weaker and dropped at zero.
  - No model call is made, it runs with `ISEKAI_ROTATION_MOVES` off, and it does not count against D-GROW's move budget.

### A5 — Oracle: the generator applies the answer

- **Epic:** III
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** A4, A1
- **Context:** The roster draws archetypes uniformly (`oracle/isekai_oracle/floors/roster.py:57`) and attributes from `stat_block.py`; the stored answer tilts the draw toward archetypes whose bias raises the opposing attribute, raises that attribute on hostiles and bosses, and raises resistance to a dominant type, all clamped. Standing entries it must respect: D-FLOOR.
- **Scope:** D-ANSWER, D-OPPOSE
- **Acceptance:**
  - A floor generated under an answer draws archetypes from a weighted choice that still makes exactly one draw per chamber, and a floor with no answer is byte-identical to today's.
  - Every hostile and the boss gain the answer's strength (scaled by a named tuning step) on the opposing attribute, clamped to the contract's scale; personas are unchanged.
  - A typed answer raises resistance to that type within the resistance range; table tests pin all three effects at strengths 1 and 3.

### E1 — Docs: playtest the mist and the answer

- **Epic:** none
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B3, A5
- **Context:** Evidence for the tuning constants (the factor 2, the mist threshold, the kill cap, the answer's strength steps) comes from play; this needs the operator at the machine with the model endpoint up.
- **Scope:** D-OPPOSE, D-OVERKILL, D-ANSWER
- **Acceptance:**
  - A dated report under `docs/playtests/` covers at least one run that wipes after strike-dominant play and the run after it, with the stored answer and the next rotation's floor attributes quoted.
  - It reports how often mist fired per floor and whether the next rotation felt harder against the same build.
  - It lists each tuning constant with a keep or change recommendation; it decides nothing.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 6
- **Sprint:** 3
- **Depends on:** E1
- **Context:** Restate D-OPPOSE, D-SPAWNATTR, D-OVERKILL, D-KILLS, D-ANSWER, D-RECORDGATE, D-GRANT and D-PCT in `ARCHITECTURE.md` in one pull request, reword D-ATTR and D-MEMORY, note D-ANSWER under D-GROW and D-WHEEL, and cite each as `See [RFC 0013]`; start only after RFC 0012's C1 (#708) has merged, and the operator merges this one.
- **Scope:** D-OPPOSE, D-SPAWNATTR, D-OVERKILL, D-KILLS, D-ANSWER, D-RECORDGATE, D-GRANT, D-PCT
- **Acceptance:**
  - Each decision appears once with a See line, and the PR body names every standing entry it rewords.
  - No `confirmed by the operator` line is present unless the operator gave one.
  - Tuning constants E1 changed are stated as tuning, not contract.

## References

- `game/combat/attack.gd:80` — a strike's damage multiplier; untyped is exactly 1.0 today (B1).
- `game/combat/gap_curve.gd:30` — the game's gap function (B1).
- `oracle/isekai_oracle/balance/gap.py:32` — the oracle's gap function (A2).
- `game/actors/actor.gd:565` — `take_damage`, the death edge where overkill is measured (B2).
- `contract/schema/link_message.json:166` — the `death` link message (S1).
- `contract/schema/rotation.json:18` — the rotation op list (S2).
- `contract/schema/event.json:51` — `hp_pct` as 0 to 100 (S3).
- `oracle/isekai_oracle/core/config.py:146` — `ISEKAI_SPAWN_ATTRIBUTES` (A1).
- `oracle/isekai_oracle/domain/run_record.py:13` — the record's shape v1 (A3).
- `oracle/isekai_oracle/floors/roster.py:57` — the uniform archetype draw (A5).
- `oracle/isekai_oracle/floors/stat_block.py:63` — archetype attribute bias (A5).
- `oracle/isekai_oracle/floors/stat_block.py:77` — archetype resistance table (A5).
- `oracle/isekai_oracle/floors/rotation_moves.py:161` — rotation reply validation (A4).
- `ARCHITECTURE.md:1019` — D-ATTR, reworded by D-OPPOSE.
- `ARCHITECTURE.md:257` — D-MEMORY, reworded by D-KILLS.
- `ARCHITECTURE.md:273` — D-GROW, extended by D-ANSWER.
- `ARCHITECTURE.md:99` — D-WHEEL, the wipe the answer rides.

## Handoff Brief

**Authored:** 2026-10-24 at fbac9e0f
**Exit:** 1 sprint block

### Decisions

- **D-1 — Becoming overpowered is the intent, and the world is the balance.** Rationale: the operator, 2026-10-24: "the point of the game is to become overpowered and force the world to change and adapt." The gate stays record-only (D-RECORDGATE). Reverses at: E1, if play shows the climb trivializes floors before any wipe.
- **D-2 — The dial before the answer.** Rationale: a plain strike reads no attribute, so an adapting world had nothing to adapt with; D-OPPOSE is the first new mechanic. Reverses at: B1's plan review for the formula, never for the principle.
- **D-3 — Adapt at the wipe now, per floor later.** Rationale: the operator chose the staged path; D-GROW already stores moves and applies them to floors generated afterward, so a rotation op is the smallest build and needs no model. Reverses at: never for this RFC.
- **D-4 — The answer reads overkill-weighted kills.** Rationale: the operator's choice over kill counts and all verb-use counts; the world answers dominance, not volume, and the record still carries no build. Reverses at: A3's plan review if the death report cannot carry the verb.
- **D-5 — One overkill number feeds the mist and the record.** Rationale: one measurement at the death edge, owned by the authority, avoids two definitions drifting. Reverses at: never for this RFC.
- **D-6 — Fewer, distinct, visible skills.** Rationale: 33 of 34 held skills were never used and 22 came from crossing grants; the operator chose skip-held-motif plus the skill list. Reverses at: #783's plan review.

### Rejected approaches

- **Per-floor lagged adaptation now** — the version the operator likes, deferred: the roster would become a function of the run so far, touching replay and the offline mirror, at about twice the oracle work.
- **Per-backfill adaptation** — only respawning bodies adapt, and it is farmable: kill, wait for the answer, leave.
- **A binding gate, priced against the body's current kit** — the operator chose record-only; the world balances.
- **A recalibrated absolute dominance band** — caps every skill at the same ceiling and works against stacking toward overpowered.
- **Crossings become offers** — menus in the fight flow, and 26 of 44 offers were already declined in play.
- **A held-skill cap with replace** — a second slot economy beside D-KEEP's.
- **The answer reads all verb-use counts** — answers volume rather than dominance.
- **"Effects that reach" (#775, #744, #768) as this sprint's center** — the model would barely use them under strike-only motifs; left for a later RFC.
- **"Fights that demand variety" (#711) as this sprint's center** — game-heavy behind the file cap, and it rewords D-TYPE, still a proposal.

### Evidence

- See `## References` and *Motivation*. Play numbers come from the 2026-10-19/20 export; the export itself is not committed (it carries play-time model output).

### Do not re-adjudicate

- **Cut from scope:** #768's sim condition modelling (the gate does not bind), #775, #774, #758, #711, #744, the opposition table's rows beyond `str` → `con`, any change to the offline mirror, any change to the red's odds.
- **Deferred:** per-floor adaptation → a later RFC. Seeding future runs from exported local play data → a later RFC (the operator's idea, 2026-10-24; `export_calls` and the D-MEMORY record are its foundation). The tuning constants → E1.
- **Exit choice:** Exit 1, a sprint block like RFC 0010 to 0012, because the work needs a milestone and four epics. Stop at the RFC and the ticket list; the orchestrator queues.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC after the operator approves it, pulling #757, #784, #786, #783 and #782 into the milestone; then dispatch by wave. S1, S2 and S3 each edit contract schemas and run strictly in that order; B1 starts only after #757 merges.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR; E1 needs the operator at the machine with the model endpoint up; C1 only after #708 merges, and the operator merges it.
- **Terminal state:** thirteen new tickets and five pulled-in tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: Epics #789 (I), #790 (II), #791 (III), #792 (IV). Tickets S1 #793, S2 #794, S3 #795, A1 #796, A2 #797, B1 #798, B2 #799, A3 #800, B3 #801, A4 #802, A5 #803, E1 #804, C1 #805. Pulled in: #757 (wave 0, file cap), #784, #786, #783, #782 (Epic IV).
