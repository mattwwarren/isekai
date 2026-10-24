# RFC 0006 — The bleed, the calm, and the dead

**Date:** 2026-09-20
**Status:** shipped — accepted 2026-09-21; [v0.3.0](https://github.com/mattwwarren/isekai/milestone/3) closed, issues #247–#263; C1 #263 merged
**Project:** isekai (異世界)
**Milestone:** [v0.3.0 — The bleed, the calm, and the dead](https://github.com/mattwwarren/isekai/milestone/3)
**Issues:** #247–#263

## Summary

This RFC is the second half of the design RFC 0005 opens, and it can be built
independently of it. Where 0005 changes what a verb's odds read, this one
changes what a body is. **HP stops being a life bar and becomes the deepest
currency a body has.** Mana is the shallow pool that runs out first, exhaustion
is the friction that accumulates when you spend past it, and HP is what you
spend when there is nothing else — which the game already does, in one place:
a red attempt that fails past the bodily-harm checkpoint calls
`_actor.take_damage(maxf(0.0, -mana.current), _actor.actor_id)`, charging health
for the mana you could not pay, with the killer recorded as self. This RFC makes
that one line the rule rather than the exception.

**Emptying HP downs a body rather than killing it.** A downed body is given a
panel — struggle, aggress, escape, call out — and every option spends from what
is keeping it alive, so being downed is a bleed-out in which acting costs the
thing you are trying to preserve. Death still exists and still does everything
D-DEATH says it does; it simply happens one step later, when a downed body can
no longer pay. This costs the contract almost nothing and buys the moment the
whole premise wants: at one HP, with credit already scaling on how nearly dead
you are, one more swing.

**Meditation stops being a full reset.** It clears exhaustion only as deep as a
body's calm reaches, and calm is a fourth vital under D-VITALS's existing shape,
credited by the `meditate` event that already fires with `actor`, `floor` and
`t_ms`. Residue is the first thing in this game that survives a floor because of
how you *played* rather than because you died — which is what gives a run an arc
instead of a sequence, and what makes going back upstairs cost something. It
needs no timer: depth is capped from inside, so sitting still longer buys
nothing and idling is never the optimal move.

## Motivation

**Nothing survives a floor except dying.** D-HEAL refills HP on every kill, 1.0
through floor four. D-MEDITATE restores HP and mana and clears exhaustion on the
hub and on any floor whose clear flag is set. D-EXHAUST says exhaustion clears
on meditation or death. D-ASCENT re-stands a left floor's roster. The only thing
that persists is `RunState.scars`, which lowers `hp_max` by 8 apiece and fires
only from D-DEATH's fork. So a run is a sequence of independently-scoped
encounters, and the only way to pay for anything is to die.

**The spiral is built and almost nothing feeds it.** D-EXHAUST's checkpoints —
woozy, steeper odds, dark energy, bodily harm — are implemented in both D-SPLIT
twins, tuned, and tested. Their only input is a failed red roll. The mechanism
for "more tired, more likely to make mistakes, more likely to go down" already
exists and is reachable through exactly one door.

**The game already rewards dancing with death and then ends the dance.**
`difficulty_weight` credits on `DIFFICULTY_HP_COEF * (1.0 - hp_pct / 100)`, so
fighting at 1 HP already pays more than fighting at full, and D-ATTR already
credits `lck` per red roll survived. The incentive to be nearly dead is shipped.
What is missing is any state between nearly dead and gone.

**Embers have a definition and no moment.** D-CHORUS states that embers are "one
of them paying a death for you", and `RunState` already stocks them —
`embers += 1 + floor / 5 + miniboss_bonus` on every floor clear. D-DEATH spends
them in the offline fork. In a connected run there is no point at which the dead
can buy anything, which is the one place the game's own diegesis asks for them.

## Design

### Epic I — The bleed

HP reaching zero enters a downed state instead of a death. The downed body gets
a panel of four: **struggle** (break out, at a cost), **aggress** (one action
from the floor, at a cost), **escape** (disengage, at a cost), and **call out**
(ask someone else to pay). Each spends, so a downed body that keeps acting is
spending itself down, and death is what happens when it can no longer pay.

Death keeps every consequence D-DEATH gives it — the floor-scaled decay debt,
the distribute-or-reset fork, the scar. Its trigger moves one step later, and
nothing downstream of it changes.

One property is load-bearing rather than decorative: **at least one option is
always available.** D-DEATH already learned this once and wrote it down — a
positive decay debt with no available skill is terminal, because the authority
must never open an unanswerable decision screen. A downed panel whose four
buttons are all unaffordable is that same screen in new clothes, so the panel
carries a guaranteed fallthrough.

Note what this deliberately does *not* do: it does not model a knockout as a
D-SOCIAL break state. Break remains what emptying will produces, chosen by the
verb that emptied it. Downed is its own state with its own panel, which leaves
D-SOCIAL untouched.

### Epic II — The calm

Calm is a fourth vital beside vitality and resolve, with the same shape D-VITALS
already defines: a credit source, an oracle-owned base curve, and a figure that
travels in the refresh frame's `vitals` object. Its credit source is the
`meditate` event, which `Meditation.try_meditate` already emits. What it governs
is how deep a meditation reaches — how much exhaustion clears.

What is left is residue. A body that fought a floor recklessly starts the next
one already partway up the checkpoint ladder, so the tired/sloppy spiral becomes
the shape of a run rather than the shape of a fight. Exhaustion's input broadens
at the same time: damage taken raises it, not only a failed red.

There is no timer anywhere in this. The cap is internal, so sitting still longer
buys nothing, and a body that has spent time with itself across a run is one
that can go deeper — which is the only sense in which meditation is "managed".

### Epic III — Reading a body

Residue that spans floors and is invisible is not depth, it is a game the player
concludes is lying to them. Exhaustion currently has no UI at all. Under
RFC 0005's proposed D-SHOW the resolution is not a number: the body is the
display. A tiring body reads as tiring — in its stance, its recovery, its tell —
and the player learns the ladder by watching rather than by being told.

### Epic IV — More than one body

Call-out is the one panel option a body cannot answer for itself, and answering
it requires knowing whose turn it is when more than one player is in a fight —
which D-TURN explicitly leaves unsettled, because "the clock tracks one player's
battle today". Settling it is a prerequisite for the rescue, and the rescue is
the reason to settle it.

The dead are the solo answer. An ember spent at a call-out is D-CHORUS's own
sentence made into a mechanic, and the balance for it already accrues.

## Phasing

| Wave | Track S (contract) | Track A (oracle) | Track B (game) | Track C (docs) |
|------|--------------------|------------------|----------------|----------------|
| 0 | S1 — calm in the vitals object; S2 — the downed state and its events | | | |
| 1 | | A1 — the calm vital and its credit | B1 — HP zero downs instead of killing | |
| 2 | | A2 — exhaustion credits damage taken; A3 — meditation depth over refresh | B2 — the downed panel | |
| 3 | | | B3 — embers answer a call-out; B4 — meditation clears to depth | |
| 4 | | A4 — residue in the run simulator | B5 — the exhaustion tell | |
| 5 | | | B6 — turn order with more than one player | |
| 6 | | | | C1 — ARCHITECTURE.md decision changes |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Rewords of standing entries are marked as such.

- **D-BLEED — HP is the deepest currency, not a life bar.** A body spends mana first, accumulates exhaustion when it spends past mana, and spends HP when there is nothing else. This generalises the rule the red already applies at the bodily-harm checkpoint, where an unpayable mana deficit is charged to health with the killer recorded as self. HP stays easy to refill — D-HEAL and D-MEDITATE are unchanged — because what makes it costly is that spending it is the last thing a body can do, not that it is hard to get back.
- **D-DOWNED — Emptying HP downs a body; it does not kill it.** A downed body is offered struggle, aggress, escape and call out. Each option spends, so acting while downed shortens the time left to act. At least one option is always affordable, or the panel falls through to a stated default: per the rule D-DEATH already states, the authority never opens a decision screen with no available answer. Downed is its own state and is not a D-SOCIAL break; break remains what emptying will produces.
- **D-DEATH — Death is what a downed body can no longer pay.** *Rewords the standing D-DEATH.* HP reaching zero enters the downed state rather than ending the run. Death, and with it the floor-scaled decay debt, the distribute-or-reset fork, and the scar, happen when a downed body cannot pay for any remaining option. Every consequence of death is unchanged; only its trigger moves.
- **D-CALM — Calm is a fourth vital and sets how deep a meditation reaches.** Calm takes D-VITALS's existing shape: credited from the `meditate` event the game already emits, mapped by an oracle-owned base curve, and delivered in the refresh frame's `vitals` object. It governs how much exhaustion a meditation clears and nothing else. There is no duration, no channel and no timer: a body cannot meditate longer, only deeper, and only by having meditated before.
- **D-MEDITATE — Meditation clears to the depth calm allows.** *Rewords the standing D-MEDITATE.* Meditation still restores HP and mana in full on neutral ground, out of combat. It no longer fully clears exhaustion; it clears to the depth D-CALM sets, and what remains is residue the body carries to the next floor.
- **D-EXHAUST — Exhaustion answers damage, not only the red.** *Rewords the standing D-EXHAUST.* Damage taken raises exhaustion alongside failed red rolls; the scale, the onset checkpoints and their effects are unchanged. Exhaustion clears fully on death and partially on meditation, per D-MEDITATE. Catastrophe remains reserved for a later RFC and still rolls as bodily harm.
- **D-VITALS — Vitals are four.** *Rewords the standing D-VITALS.* Calm joins vitality, resolve and dexterity as a credited vital, travelling in the same `vitals` object and decaying at the same half rate under D-DEATH. There is still no stat screen.
- **D-EMBER — An ember is what the dead spend to answer a call-out.** D-CHORUS already defines an ember as one of the dead paying a death for you, and the run already accrues them per floor clear and per miniboss. This gives them the moment they were defined for: a call-out with nobody living to answer it may be answered by the dead, at the cost of one ember. This mints no new resource and changes no accrual.
- **D-ORDER — The clock tracks every player in a fight.** *Closes one of D-TURN's three stated open items.* Turn order with more than one player is resolved on the authority, in one queue, by the same rule that governs one — so a second player is another body with decisions, not a second clock. This is a prerequisite for a living body answering a call-out.

### Settled on review

One question in D-DOWNED was stated as an assumption rather than settled, and
was the thing to check first on review. A body that has been downed by
reaching zero HP has, by definition, no HP left to spend on the panel. The
operator resolved this on 2026-09-21: downed panel actions spend from
`hp_max` — a temporary reduction of the ceiling, not of the current pool — so
a downed body trades the size of its recovery for the chance to act, and
death arrives when the ceiling can no longer cover any option. The two
alternatives not taken: downed opens above zero at a threshold, leaving a
reserve; or downed actions spend a different resource entirely.

## Tickets

### S1 — Contract: calm in the vitals object

- **Epic:** II
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-CALM adds a fourth vital alongside vitality, resolve and dexterity. Add it to the refresh frame's `vitals` object in the link message schema with fixtures, so a refresh carrying calm and a refresh omitting it are both legal and the omitted case means no residue clearing bonus.
- **Scope:** D-CALM, D-VITALS
- **Acceptance:**
  - A refresh frame carrying calm validates and round-trips on both sides in CI.
  - A refresh frame with no calm figure validates and is treated as the base depth, not as zero depth.
  - The drift test between the schema and both implementations passes.

### S2 — Contract: the downed state and its events

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-DOWNED introduces a state the oracle must see, because credit, provenance and the Chorus all read events. Add the downed state and its panel outcomes to the contract with fixtures, so entering downed, each option taken, and the death that ends it are all recorded events rather than game-local state.
- **Scope:** D-DOWNED, D-DEATH
- **Acceptance:**
  - Entering downed, each panel option resolved, and the death that follows each produce contract-valid events that round-trip on both sides.
  - An event naming a panel option outside the defined set is rejected.
  - The existing death event remains valid and unchanged in shape.

### A1 — Oracle: the calm vital and its credit

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Credit calm from the `meditate` event the game already emits with `actor`, `floor` and `t_ms`, using the same logistic shape vitality and resolve use, and map it through an oracle-owned base curve to a meditation depth that travels in the refresh frame's `vitals` object.
- **Scope:** D-CALM, D-VITALS
- **Acceptance:**
  - A body that has meditated repeatedly holds a higher calm than one that has not, on the same logistic shape as the other vitals.
  - Calm decays at half the skill rate under D-DEATH, as the other vitals do.
  - The depth figure reaches the refresh frame and an actor with no meditation history receives the base depth.

### A2 — Oracle: exhaustion credits damage taken

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A1
- **Context:** D-EXHAUST's only input today is a failed red roll. Broaden it so damage taken raises exhaustion as well, in the oracle's twin of the exhaustion model, leaving the scale, the checkpoints and every checkpoint effect unchanged so the D-SPLIT twins stay literal.
- **Scope:** D-EXHAUST
- **Acceptance:**
  - Damage taken raises exhaustion in the balance model, and a run of red failures alone reproduces today's exhaustion curve exactly.
  - The onset checkpoints and their effects are numerically unchanged.
  - The oracle and game constants remain mirrored and the parity test passes.

### A3 — Oracle: meditation depth over refresh

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A1
- **Context:** Deliver D-CALM's depth figure on the refresh frame so the game can clear exhaustion partially rather than fully, and record the residue left behind as provenance the Chorus can read.
- **Scope:** D-CALM, D-MEDITATE
- **Acceptance:**
  - The refresh frame carries a depth figure derived from calm and nothing else.
  - A `meditate` event records how much exhaustion was cleared and how much remained.
  - An actor with no calm reading receives the base depth rather than a full clear.

### A4 — Oracle: residue in the run simulator

- **Epic:** II
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** A2, A3
- **Context:** Residue spans floors, so a descent cannot be judged floor by floor once it exists. Carry exhaustion between floors in the run-scoped simulator, so a descent that is survivable fight by fight but not cumulatively is caught. This assumes RFC 0005's run-scoped simulator has landed; if it has not, this ticket blocks on it rather than rebuilding it.
- **Scope:** D-EXHAUST, D-MEDITATE
- **Acceptance:**
  - A simulated descent carries exhaustion across floors, reduced at each meditation by the calm depth.
  - A descent that is survivable per floor and unsurvivable cumulatively is reported as such.
  - A simulated body with maximum calm reproduces the full-clear behaviour the game ships today.

### B1 — Game: HP zero downs instead of killing

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Move the run-ending trigger one step later on the authority: HP reaching zero enters the downed state and replicates it, and death fires from the downed state instead. Every consequence of death — the decay debt, the distribute-or-reset fork, the scar, the game-over replication — is untouched.
- **Scope:** D-DOWNED, D-DEATH, D-BLEED
- **Acceptance:**
  - An actor reaching zero HP enters downed on the authority and on every peer, and does not die.
  - Death from the downed state produces the same decay debt, scar and game-over path as death does today.
  - The full-run headless harness and the death and decay suite pass with the trigger moved.

### B2 — Game: the downed panel

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** B1
- **Context:** Offer struggle, aggress, escape and call out to a downed body through the same turn resolver every other input surface feeds, per D-INPUT, with each option spending per D-DOWNED and at least one always affordable or a stated fallthrough taken.
- **Scope:** D-DOWNED, D-BLEED
- **Acceptance:**
  - Each of the four options resolves on the authority, spends, and emits its contract event.
  - A downed body that can afford no option falls through to the stated default and never sees an unanswerable screen.
  - Keyboard, desktop panel and touch all reach the same resolver with no surface-local rules, per D-INPUT.

### B3 — Game: embers answer a call-out

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** B2
- **Context:** A call-out with nobody living to answer it may be answered by the dead at the cost of one ember, per D-EMBER. Embers already accrue on floor clear and per miniboss; this spends them on the authority and records which of the dead paid, as provenance.
- **Scope:** D-EMBER, D-DOWNED
- **Acceptance:**
  - A call-out with an ember available restores the downed body and decrements the ember count on the authority and every peer.
  - A call-out with no ember and nobody living to answer resolves as a refusal, not as a hang.
  - The spend is recorded as an event carrying which figure paid.

### B4 — Game: meditation clears to depth

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A3
- **Context:** `Meditation.try_meditate` currently calls `exhaustion_component.reset()`. Clear to the refresh frame's depth figure instead, leaving residue, and keep the HP and mana refill exactly as it is. The comment in that file arguing for the full clear should be replaced with the reason for the change, not deleted.
- **Scope:** D-MEDITATE, D-CALM
- **Acceptance:**
  - Meditation reduces exhaustion by the depth figure and leaves the remainder, while HP and mana still refill in full.
  - An actor at maximum calm clears fully, reproducing today's behaviour.
  - Residue survives a floor transition and the meditate event records what remained.

### B5 — Game: the exhaustion tell

- **Epic:** III
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** B4
- **Context:** Exhaustion has no display of any kind, and residue makes it a run-spanning hidden punishment. Give it a body-level tell rather than a number, per D-SHOW and D-VITALS: a tiring body reads as tiring, and the checkpoint the body is approaching is legible from watching it.
- **Scope:** D-VITALS, D-EXHAUST
- **Acceptance:**
  - A body's appearance changes measurably as it crosses each onset checkpoint, and reverts as exhaustion falls.
  - No exhaustion figure is displayed as a number anywhere.
  - The tell replicates, so a peer sees another body's state without reading its internals.

### B6 — Game: turn order with more than one player

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B3
- **Context:** `TurnBasedCombat` tracks one player's battle. Resolve turn order for every player in a fight on the authority in one queue, by the same rule that governs one player, so a living body can take a turn to answer another's call-out. This settles one of D-TURN's three stated open items.
- **Scope:** D-ORDER, D-DOWNED
- **Acceptance:**
  - Two players in one fight take turns in an order the authority owns and every peer agrees on.
  - A living player can spend a turn answering a downed player's call-out, restoring them.
  - A single-player fight is unchanged, and the loopback net test agrees on order throughout.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 6
- **Sprint:** 3
- **Depends on:** B6
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` — the four rewords and the five additions — in one pull request for the operator to review and merge. An agent never merges a pull request touching that file and never commits to it on main.
- **Scope:** D-BLEED, D-DOWNED, D-DEATH, D-CALM, D-MEDITATE, D-EXHAUST, D-VITALS, D-EMBER, D-ORDER
- **Acceptance:**
  - Every reworded entry states what it replaces and every addition names this RFC.
  - D-TURN's open-items sentence is amended to reflect that turn order with more than one player is now settled.
  - The pull request touches `ARCHITECTURE.md` and is left for the operator to merge.

## References

- `game/actors/verb_controller.gd:266` — the bodily-harm branch that already charges HP for unpayable mana
- `game/combat/red_roll.gd` — the checkpoint ladder D-EXHAUST broadens the input to
- `game/resources/exhaustion_params.gd` — the tuned checkpoint constants, mirrored in the oracle
- `game/scenes/meditation.gd` — `try_meditate`, its `exhaustion_component.reset()`, and the comment arguing against residue
- `game/run/run_state.gd` — `scars`, `embers`, and the floor-clear accrual of both
- `oracle/isekai_oracle/domain/credit.py` — `difficulty_weight`, which already credits more at low HP
- `oracle/isekai_oracle/domain/vitals.py` — the vital shape D-CALM copies
- `oracle/isekai_oracle/balance/fight.py` — the exhaustion twin that must stay literal

## Issues

Issues: Epics #247 (I), #248 (II), #249 (III), #250 (IV). Tickets S1 #251, S2
#252, A1 #253, A2 #254, A3 #255, A4 #256, B1 #257, B2 #258, B3 #259, B4 #260,
B5 #261, B6 #262, C1 #263. Pulled in: #242, #211, #209. Milestone:
https://github.com/mattwwarren/isekai/milestone/3
