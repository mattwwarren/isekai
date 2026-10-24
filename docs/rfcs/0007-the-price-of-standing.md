# RFC 0007 — The price of standing

**Date:** 2026-09-23
**Status:** shipped — accepted 2026-09-24; [v0.4.0](https://github.com/mattwwarren/isekai/milestone/4) closed, issues #312–#325; C1 #325 merged
**Project:** isekai (異世界)
**Milestone:** [v0.4.0 — The price of standing](https://github.com/mattwwarren/isekai/milestone/4)
**Issues:** #312–#325

## Summary

RFC 0006 made HP the deepest currency and moved death one step later: emptying
HP downs a body, and death is what a downed body can no longer pay. It left the
price of getting up as one number, spent from one place. This RFC widens what a
downed body can pay with, and changes what death is. **Downing is the new
death.** A downed body can buy its way back with whatever it is willing to give
up: its ceiling, proficiency from one of its skills, or a scar. Its own ceiling
is always on offer and is the riskiest thing to spend, because a smaller
ceiling stands up closer to the next downing. Death is permanent only when
there is nothing left to give.

**Death stops being a debt.** The floor-scaled decay debt, and the
distribute-or-reset screen that settled it, are retired. A downed body that
still has something to sacrifice may choose to **let go**: it dies holding one
skill, and carries that skill into its next run. A body that sacrificed
everything carries nothing, and rebirth from its origin (D-LOAN) is the only
way forward. The panel is where a body decides what its death costs. No
separate screen after the fact.

Two pressures keep this from becoming a loop that never ends. **The ratchet**
makes each downing in a run harder to struggle out of than the last, so
dancing with death is a well that dries. And **a broken body is driven by what
broke it**: D-SOCIAL's break states apply to player bodies as they already do
to everything else, so a player whose will is emptied follows, flees, yields,
extracts or betrays for the break's duration, with the authority at the wheel.
Whether today's enemies are strong enough to break a default player's will is
balance, not contract.

## Motivation

The operator's design intent, recorded in the 2026-09-21 brainstorm that
produced RFC 0006 and restated on 2026-09-23: death should be permanent only
when a body has nothing left to sacrifice, sacrificing your own life is a
legitimate play but the riskiest one, and getting downed again should get
harder each time. RFC 0006 shipped the panel but not that economy:

- **The ceiling is the only currency.** Every option's cost comes off `hp_max`
  (`downed_resolver.gd:31-37`). Skills and scars pay only *after* death,
  through the decay debt or the offline rebirth fork (`run_rebirth.gd:20-91`).
  So the riskiest play is the only play.
- **The "temporary" ceiling cost is permanent.** D-DOWNED says panel spends are
  "a temporary reduction of the ceiling." Nothing restores it: the only writers
  of `hp_max` are the panel's spend (`turn_based_combat.gd:443`), the scar
  (`run_state.gd:631`) and the vitals bonus. Every spend is already a scar in
  all but name, which is the "not permanent like it is now" the brainstorm
  objected to.
- **Death is two screens.** Death opens a decay debt the player distributes
  across skills (`decay_screen.gd`), or offline, a rebirth fork of ember, skill
  or scar (`run_rebirth.gd`). Both ask the same question the panel already asks
  (what are you willing to give up?), after the moment that made it matter.
- **Getting downed is free to repeat.** Nothing counts downings. The only
  counter nearby, `Actor._downed_panel_attempts` (`actor.gd:191`), counts panel
  attempts and exists only to seed the RNG. Struggle's odds on the tenth downing
  equal its odds on the first.
- **A broken player body does nothing.** A hostile's intimidate already lands
  on players and sets `will_break_state` (`verb_controller.gd:762-785`), but
  `player_actor.gd` never reads it. Only `EnemySquare` acts out a break
  (`enemy_square.gd:73`, `:172-181`). The break is set and inert.

## Design

### Epic I — The sacrifice

A downed body pays for a panel option with any one sacrifice it holds, chosen
at the moment it acts:

- **Its ceiling.** The option's cost comes off `hp_max`, as today. Always on
  offer while the ceiling can cover it. Spent ceiling now recovers at the next
  meditation, which is what D-DOWNED always said. It is the riskiest payment
  anyway: the body stands up with less between it and the next downing, and
  the ratchet makes that next downing harder to leave.
- **A skill's proficiency.** One skill gives up proficiency to pay. Connected,
  the oracle owns proficiency and applies the sacrifice from the
  `panel_resolved` event; offline, the skill ledger applies it locally, as the
  rebirth fork's `SkillLedger.sacrifice_skill` already does. A skill pays what
  it has left, up to the price, so any skill with proficiency above zero can
  pay.
- **A scar.** One scar pays for one option. It is the scar the run already
  knows (`RunState.scars`, a permanent-for-the-run cut to `hp_max`), taken
  now instead of after death. It never recovers inside the run.

Embers are not a general sacrifice. D-EMBER stays as written: an ember is what
the dead spend to answer a call-out.

How much each source pays for each option is tuning. The contract carries
which source paid and how much.

### Epic II — Downing is the new death

Death has two doors, both on the panel:

- **Let go.** A fifth answer on the downed panel. The body dies now, while it
  still holds something, and names one skill to keep. That skill starts the
  body's next run at the proficiency it held.
- **Nothing left.** When no source can pay for any option (ceiling too small,
  no skill with proficiency left, no room for another scar), the body dies with
  nothing to keep. That is the existing guaranteed fallthrough, and the only
  way forward is rebirth from the origin (D-LOAN).

Everything else the body held is lost at death. The decay debt, its endpoints'
debt half, the distribute-or-reset screen and the offline rebirth fork are
retired, because the panel has already asked their question. The authority
still never opens a decision screen with no available answer: a body with
nothing left gets the fallthrough, not a panel.

### Epic III — The ratchet

Each downing in a run makes struggle less likely to land. The run counts
downings per body, and struggle's success chance falls with each one, down to a
floor. The count survives meditation and clears when a new run starts. It is
not a new resource and nothing spends it; it is the price of having been here
before.

When the ratchet engages (from the first downing, or only after the first
boss) and how steeply it falls are tuning parameters, not contract. The final
build may hold it back until after the first boss.

### Epic IV — A broken body

D-SOCIAL applies to every body. When a player's will is emptied, the verb that
emptied it chooses the break state, exactly as it does for an enemy, and for
the break's duration the authority drives the body through it: yield stands,
flee and extract run, follow walks with the breaker, betray turns on the
nearest ally. The player's input is ignored until the break ends.

This is the hijack. It mints no new state. It gives an existing one meaning on
the one body type where it is inert today. The strength needed to break a
default player's will is balance: none of the enemies on today's floors should
manage it.

## Phasing

| Wave | Track S (contract) | Track A (oracle) | Track B (game) | Track C (docs) |
|------|--------------------|------------------|----------------|----------------|
| 0 | S1 — sacrifice, let go, and the downing count on the wire; S2 — death keeps one skill | | B1 — spent ceiling recovers at meditation; B5 — a broken player body acts out its break | |
| 1 | | A1 — a panel skill sacrifice | B4 — the ratchet | |
| 2 | | A2 — death keeps one skill and retires the debt | B2 — pay a panel option with a sacrifice | |
| 3 | | | B3 — let go, nothing left, and rebirth | |
| 4 | | | | C1 — ARCHITECTURE.md decision changes |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Rewords of standing entries are marked as such.

- **D-SACRIFICE — A downed body pays with what it can give up.** A downed panel option is paid with one sacrifice the body chooses when it acts: its ceiling (`hp_max`, recovering at meditation), proficiency from one of its skills, or a scar (a permanent-for-the-run cut to the ceiling). The ceiling is always offered while it can cover the option and is the riskiest payment. What each source pays for each option is tuning; the event records which source paid and how much. Embers are not a general sacrifice; D-EMBER is unchanged.
- **D-DOWNED — Emptying HP downs a body; it does not kill it.** *Rewords the standing D-DOWNED.* A downed body is offered struggle, aggress, escape, call out, and let go. Each of the first four is paid per D-SACRIFICE, so acting while downed spends what the body holds. Ceiling spent on the panel is a temporary reduction that the next meditation restores; scars and proficiency are not restored. At least one answer is always available, or the panel falls through to death with nothing kept, per D-DEATH. Downed is its own state and is not a D-SOCIAL break.
- **D-DEATH — Death is what a downed body chooses, or can no longer pay.** *Rewords the standing D-DEATH.* A downed body dies when it lets go, or when no sacrifice can pay for any option. A body that lets go names one skill it keeps into its next run, at the proficiency it held; a body that dies with nothing left keeps nothing and is reborn from its origin (D-LOAN). Everything else the body held is lost. There is no decay debt, no distribution screen and no offline rebirth fork; the panel is where the price of death is chosen. The authority never opens a decision screen with no available answer.
- **D-RATCHET — Each downing makes the next harder to leave.** A run counts how many times each body has been downed. Struggle's success chance falls with each downing, to a floor. The count survives meditation and clears when a new run starts. When the ratchet engages and how steeply it falls are tuning parameters, not contract.
- **D-SOCIAL — Social verbs are combat verbs, on every body.** *Rewords the standing D-SOCIAL.* Adds: a player body's will breaks exactly as any body's does, and for the break's duration the authority drives it through the break state the verb chose, ignoring the player's input until the break ends. How strong a breaker must be to empty a default player's will is balance.
- **D-MEDITATE — Meditation clears to the depth calm allows.** *Rewords the standing D-MEDITATE.* Adds: meditation also restores ceiling spent on the downed panel. It does not restore scars.

### Settle on review

These are readings of the operator's 2026-09-23 answers, stated so a wrong one
is caught here rather than in a ticket:

1. **Nothing but the kept skill survives a death.** Every other skill, and all
   run state, is lost. The reading follows from "if you truly lost everything,
   rebirth is the only path."
2. **Spent ceiling recovers at meditation**, not on standing up and not on
   floor clear. D-MEDITATE already restores HP and mana in full; the ceiling
   joins them.
3. **A skill pays what it has left**, so the last payment can drain a skill to
   zero and any skill above zero can pay.
4. **Scars are a sacrifice.** They are taken on the panel, one per option,
   bounded by the existing scar floor on the ceiling.
5. **Embers stay call-out only.**
6. **Whether the downing spiral feeds the hijack** (for example, each downing
   also costs will) is left open. As written, the ratchet and the broken body
   are independent pressures.

## Tickets

### S1 — Contract: sacrifice, let go, and the downing count on the wire

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-SACRIFICE and D-RATCHET need the oracle to see what paid for a panel option and how many times a body has been downed. Add `let_go` to the `downed_option` enum, a `paid_with` field (`hp_max`, `skill`, or `scar`) plus `skill_id` when a skill paid to `panel_resolved`, and a run-scoped downing ordinal to `downed`, with fixtures, keeping `cost` as the amount paid in the payer's own units.
- **Scope:** D-SACRIFICE, D-DOWNED, D-RATCHET
- **Acceptance:**
  - A `panel_resolved` paid with each of `hp_max`, `skill` and `scar` validates and round-trips on both sides in CI, and one naming `skill` without a `skill_id` is rejected.
  - A `panel_resolved` with option `let_go` validates.
  - A `downed` frame carries the body's downing ordinal for the run and round-trips on both sides.
  - The drift test between the schema and both implementations passes.

### S2 — Contract: death keeps one skill

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-DEATH retires the decay debt and lets a dying body keep one skill. Add an optional `kept_skill` to the player death event, and mark the decay debt and decay distribution messages retired for players, with fixtures for a death that keeps a skill and one that keeps nothing.
- **Scope:** D-DEATH
- **Acceptance:**
  - A death event with a `kept_skill` and one without both validate and round-trip on both sides in CI.
  - The schema no longer requires a decay distribution to follow a player death.
  - NPC death events used by persona backfill (C4) are unchanged in shape.

### A1 — Oracle: a panel skill sacrifice

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** When a `panel_resolved` event says a skill paid, the oracle owns that proficiency and must apply the sacrifice: lower the named skill's proficiency by the amount paid, no further than zero, reconcile its use count with the inverse curve as decay does today, and deliver the new proficiency on the next refresh.
- **Scope:** D-SACRIFICE
- **Acceptance:**
  - A `panel_resolved` paid with a skill lowers that skill's persisted proficiency by the amount paid, never below zero.
  - A sacrifice naming a skill the actor does not hold is rejected and changes nothing.
  - The next refresh frame carries the lowered proficiency.
  - A `panel_resolved` paid with the ceiling or a scar changes no proficiency.

### A2 — Oracle: death keeps one skill and retires the debt

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Under D-DEATH a player death has no decay debt. On a player death, keep the named `kept_skill` at its proficiency and drop every other skill the actor holds; with no `kept_skill`, drop them all. Retire the player half of the decay debt and distribution endpoints, leaving the NPC death path that persona backfill reads untouched.
- **Scope:** D-DEATH
- **Acceptance:**
  - A player death with a `kept_skill` leaves exactly that skill, at its prior proficiency, and no other.
  - A player death with no `kept_skill` leaves the actor with no skills.
  - A player death returns no decay debt, and no distribution is required or accepted for it.
  - An NPC death still schedules persona backfill as before.

### B1 — Game: spent ceiling recovers at meditation

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-DOWNED already says panel spends are a temporary reduction of the ceiling, but nothing restores `hp_max` after a spend (`turn_based_combat.gd:443`); the only other writers are the scar and the vitals bonus. Track ceiling spent on the panel separately from scars and restore it when the body meditates, leaving scars in place.
- **Scope:** D-DOWNED, D-MEDITATE
- **Acceptance:**
  - A body that spent ceiling on the panel and then meditates has its ceiling restored by exactly the amount spent.
  - A scar's cut to the ceiling survives meditation.
  - A body that spent ceiling and has not meditated keeps the reduced ceiling across floors.

### B2 — Game: pay a panel option with a sacrifice

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** S1, A1, B1
- **Context:** Let a downed body choose what pays for a panel option: its ceiling, a skill's proficiency, or a scar. Extend the resolver's affordability across all three sources, let the panel and touch controls pick a source (ceiling as the default), apply a skill sacrifice locally offline through the skill ledger, and report `paid_with` in `panel_resolved`.
- **Scope:** D-SACRIFICE, D-DOWNED
- **Acceptance:**
  - A downed body with no ceiling left to cover an option but a skill with proficiency above zero can still take that option by sacrificing the skill.
  - Taking a scar on the panel increments the run's scars and cuts the ceiling by the existing scar amount.
  - Each payment emits a `panel_resolved` naming the source and the amount paid.
  - An option no source can pay is disabled on the panel and refused on the authority.

### B3 — Game: let go, nothing left, and rebirth

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** S2, A2, B2
- **Context:** Add let go as the panel's fifth answer: the body names one skill to keep and dies, and the kept skill starts its next run. When no source can pay for any option, the body dies with nothing kept and is reborn from its origin (D-LOAN). Retire the decay screen and the offline rebirth fork, which the panel now replaces.
- **Scope:** D-DEATH, D-DOWNED
- **Acceptance:**
  - Letting go with a skill named ends the run and the next run starts holding that skill at the proficiency it had.
  - A body with nothing left to sacrifice dies without being offered a panel, and its next run starts from its origin with no kept skill.
  - No decay screen or rebirth fork opens after a player death, online or offline.
  - The death event reports the kept skill, or none.

### B4 — Game: the ratchet

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Count each body's downings in the run state and lower struggle's success chance with each one, down to a floor, through tuning parameters for when the ratchet engages, its step and its floor. The count survives meditation, clears on a new run, and rides the `downed` frame.
- **Scope:** D-RATCHET
- **Acceptance:**
  - A body's second downing in a run struggles out at a lower chance than its first, and no lower than the floor.
  - Meditation does not clear the count; starting a new run does.
  - With the engage parameter set past the current downing, struggle's chance is unchanged.
  - The `downed` frame carries the count.

### B5 — Game: a broken player body acts out its break

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** A player body can already enter a D-SOCIAL break state (`verb_controller.gd:762-785`) but `player_actor.gd` never reads it. Make the authority drive a broken player body through its break state for the break's duration, as `EnemySquare._tick_break_state` does for hostiles, and ignore the player's input until it ends.
- **Scope:** D-SOCIAL
- **Acceptance:**
  - A player body whose will is broken by intimidate flees its breaker for the break's duration and ignores movement and verb input.
  - A player broken into follow walks with its breaker, and one broken into betray attacks the nearest ally.
  - When the break ends, the player's input is honoured again.
  - A remote client sees the same broken behaviour the authority drives.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** B3
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` — the four rewords and the two additions — in one pull request for the operator to review and merge. An agent never merges a pull request touching that file and never commits to it on main.
- **Scope:** D-SACRIFICE, D-DOWNED, D-DEATH, D-RATCHET, D-SOCIAL, D-MEDITATE
- **Acceptance:**
  - Every reworded entry states what it replaces and every addition names this RFC.
  - The pull request touches `ARCHITECTURE.md` and is left for the operator to merge.

## References

- `game/combat/downed_resolver.gd:31-45` — the ceiling-only affordability this RFC widens
- `game/combat/turn_based_combat.gd:426-448` — `request_downed_action`, and `:443`, the spend nothing restores
- `game/combat/turn_based_combat.gd:522-548` — `_apply_downed_outcome`, including the B3 ember spend
- `game/scenes/game_over_flow.gd:37-65` — `handle_downed` and the no-answer fallthrough
- `game/resources/downed_panel_params.gd` — every panel cost and chance, all at defaults
- `game/run/run_rebirth.gd:20-91` — the offline rebirth fork this RFC folds into the panel
- `game/run/run_state.gd:87,626-634` — `scars` and their cut to the ceiling
- `game/net/skill_ledger.gd:82` — `sacrifice_skill`, the offline proficiency sacrifice
- `game/net/decay_client.gd`, `game/ui/decay_screen.gd` — the connected debt flow this RFC retires
- `oracle/isekai_oracle/services/skill_service.py:330-377` — `apply_decay`, whose proficiency reconciliation a panel sacrifice reuses
- `game/actors/verb_controller.gd:762-785` — a landed intimidate breaking a player's will today
- `game/actors/enemy_square.gd:73,172-181` — the only body that acts out a break
- `game/actors/actor.gd:191` — `_downed_panel_attempts`, an RNG key, not a downing count
- Brainstorm transcript: session `b2f57434`, 2026-09-21 00:10 (ratchet proposed), 00:13 (HP as the consumed thing), 00:57 (panel settled)

## Issues

Issues: Epics #312 (I), #313 (II), #314 (III), #315 (IV). Tickets S1 #316, S2
#317, A1 #318, A2 #319, B1 #320, B2 #321, B3 #322, B4 #323, B5 #324, C1 #325.
Pulled in: #285, #278; attached to close on A2: #277. Milestone:
https://github.com/mattwwarren/isekai/milestone/4
