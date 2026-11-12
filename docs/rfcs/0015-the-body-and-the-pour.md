# RFC 0015 — The body and the pour

**Status:** filed — [v0.12.0](https://github.com/mattwwarren/isekai/milestone/13), issues #967–#990; design approved by the operator in chat 2026-11-11 (ideate Survey session: two pools, infusion on the verb, momentum, slower levels with picked evolution and fusion, the aggress stand-up); #775, #234, #487 pulled in
**Project:** isekai (異世界)
**Milestone:** [v0.12.0 — The body and the pour](https://github.com/mattwwarren/isekai/milestone/13)
**Issues:** #967–#970 (epics), #971–#990 (tickets); #775, #234, #487 pulled in

## Summary

A body today has one pool, mana, and it pays for everything: a strike, a yell,
and every skill that fires on top of them. Mana comes back during a fight in only
one way, which is the full refill on a level-up. Levels arrive about every seven
kills, so that refill is the real economy, and it is the reason levels feel too
fast. A held skill fires only when its motif matches, so the player never pours
anything into a verb. Three of the five Effect forms have been schema-valid and
budgeted for months and still do nothing in play.

This RFC splits the pool in two. **Body** pays for the Thirteen, social verbs
included. **Mana** pays for what is poured into a verb: a type chosen on the
verb, a restoration, a shape. A defeat refills both pools by shares the floor
sets, and a level-up refills neither. A verb body cannot pay may be paid wholly
in mana at a markup that falls as a body's mana outgrows its body pool. That is
the physical fighter's desperate play at the limit, and it is how a mage acts at
all. Infusion becomes a choice on the action panel (`strike + heat`), the dormant
forms (`chain`, `convert`, `aura`, `hp` and `will` regen) start to work, and
repeating a verb earns momentum.

Pace becomes one system with that economy. The XP step grows steeper. A level-up
menu offers, beside new skills, to evolve a held skill the player picks once it
has been used enough, or to fuse two held skills that have been seen working
together into one skill that replaces both. Fusion turns sprawl back into
growth. The downed panel's aggress option gains a seeded chance to stand the
body up when it kills its downer, and it stops being offered, and paid for, when
no living downer remains.

## Motivation

The operator's 2026-11-11 playtest is the evidence. It was a live oracle on
`qwen3.8-27b`, with `ISEKAI_BALANCE_GATE=record` and `ISEKAI_TYPED_EFFECTS=true`.

- "The mana pool is too small for the rate at which skills arrive." The pool is
  100 (`mana_params.gd:8`). Intimidate costs 20 (`verb_params.gd:56`), so five
  intimidates empty it, and a skill that fires adds its own `costs.mana` on top
  (`effect_interpreter.gd:147`, `:172`; charged at `verb_controller.gd:740`).
- Mana comes back during a fight only on a level-up. Both level-up paths call
  `run_state._restore(player)`, which refills HP and mana (`run_level_up.gd:283`,
  `:727`). Out of combat it regenerates at 18 per second of run clock
  (`mana_component.gd:67`), and meditation fills it (`meditation.gd:56`).
- "Levels come too fast, and chosen skills should evolve more often." A kill pays
  `50 + 10 x floor + 10 x tier` (`run_state.gd:227`). A level costs
  `100 + 50 x (N-1)` (`run_level_up.gd:248`). That is about seven kills a level
  near level 17. Evolution needs proficiency 75 (`skill_progress.py:61`), about
  84 fires of one skill, and a body holding ten or more skills spreads its fires
  and never gets there. Late in a run the level-up pool runs dry
  (`candidates=0`) and the menu falls back to a recorded upgrade.
- "A much larger and longer set of actions." D-VERBS keeps the Thirteen. The
  breadth is already in the grammar and unapplied: `effect_interpreter.gd:27-28`
  says the "chain/convert/aura forms stay schema-valid and unapplied", and so do
  the `resource.hp.regen` and `resource.will.regen` targets.
- "Repeated battle tactics should be rewarded." Repetition already pays over the
  long term, because motifs turn it into skills. Within a fight it pays nothing,
  and repeating one's own figure costs more, because the skill it fires adds its
  cost.
- The operator's design direction, in their words: "I want magic to be
  applicable independently of physical moves but also in support of them … magic
  attacks are sometimes desperate plays by physical attackers at their limits …
  if you play the healing game well, you can be weirdly self-tanky." And: "be
  careful about blocking our mage-types."
- The aggress kill. A landed aggress that kills the downer leaves the victor
  downed (`test_death_and_refresh.gd:216`, #486 operator note 3). The aggress
  branch of `_apply_downed_outcome` silently does nothing when the downer is gone
  (`game_over_flow.gd:191-196`), after the sacrifice was already paid. The downed
  panel shows no result for any action (`downed_panel.gd`, no outcome text).

RFC 0013's stance stands: becoming overpowered is the intent, and the world's
answer (`answer`, D-GROW) is the balance. Everything here assumes the gate stays
in `record` mode for play.

## Design

### Epic I — Two pools

Stamina returns, as the **body** pool. RFC 0004 removed stamina because "a bar
that refills while you stand still is a real-time rule in a turn-based game"
(RFC 0004, Motivation). It objected to idle regen, not to a second pool, and
neither pool here regenerates in combat. Every one of the Thirteen charges its
cost to body, so social verbs move off mana (D-SOCIAL's "cost mana" becomes
"cost body, like any verb"). Mana keeps its name and gains one meaning: what is
poured into a verb. Its uses are infusion (Epic II), a fired skill's
`costs.mana`, restoration and shape. Nothing is called magic (D-TYPE, D-TRUTH).

A red roll is rolled against the pool it was short in (D-RED, per pool). One
exhaustion still answers both, so D-BLEED's ladder is unchanged. Each pool grows
from spending it. Dexterity's existing bonus, which feeds `mana_max` today
(`vitals.py:163`), moves to `body_max`. A new credit, mana spent and survived,
feeds `mana_max`. So the pool a body uses is the pool that grows, and a mage
becomes a mage by playing as one.

A credited defeat, a kill or a social neutralisation through the one ledger
(`run_state.gd:273-291`), refunds each pool by a share that the floor document
carries beside `heal_on_kill` (D-HEAL's shape). A level-up refills nothing,
meditation still fills both, and the out-of-combat regen stays as it is.

### Epic II — Infusion and the living grammar

The action panel (`battle_action_menu.gd:189`) offers each infusable verb plain
and, for each engine type the body's held skills carry, infused: `strike + heat`.
An infused verb costs its body cost plus a mana cost. It carries the type through
`StrikeSwing.deal`'s one door, so resistance and the RFC 0014 rider apply, and
the Event names the type so motifs and invention can see how a body infuses. In
this RFC the infusable verbs are strike and the four social verbs. A landed
infused social verb attaches the type's rider to its target. Movement infusion,
such as wind extending reach, is deferred.

**The desperate play.** A verb whose body cost cannot be paid may be paid wholly
in mana, as an infused verb if it is infused and as the plain verb if it is not.
The markup falls as the body's `mana_max` outgrows its `body_max`. A fighter at
the limit pays dearly for it; a body that has grown its mana pays little, so a
mage is never locked out of acting. A verb neither pool can pay rolls red
against body, as today.

The dormant forms start to work, each paid by its skill's `costs.mana` when it
fires.
- `chain`: "one verb opens a window in which another is cheaper". Inside
  `window_turns` the `to` verb's body cost falls by a tuned share. It is the
  combo mirror of Epic III's momentum.
- `convert`: damage the bearer deals to a target's `from` pool also deals `ratio`
  of it to that target's `to` pool, so a strike wears will down.
- `aura`: each of the bearer's own turns, bodies within `radius` that meet `when`
  shift disposition by `disposition_delta`.
- `resource.hp.regen` and `resource.will.regen`: a timed effect restores its
  value at each of the bearer's own turns. This is the self-tanking build.

### Epic III — Rhythm and pace

**Momentum.** The same verb chosen on consecutive decisions of the body's own
earns a body-cost discount that steps up each repeat to a cap. A different verb,
a miss, or HP damage taken resets it. A board step or a pass neither counts nor
resets. The Event records the streak, so a motif can read it. Spamming one verb
is rewarded in the fight and answered across rotations by RFC 0013's `answer`.

**Slower levels.** The XP step steepens (tuning). The level-up refill is gone
(Epic I).

**Picked evolution.** A level-up menu holds the tracker's new-skill candidates
as today, plus an **evolve** entry whenever a held skill has passed a usage gate
(a proficiency floor, tuning). Choosing it opens a second pick, which held skill
to evolve, and that skill goes through the ordinary evolution request. The
passive route at proficiency 75 stays. D-ALIVE's "no top-up" is reworded for
these two entries. The model wait keeps its bound and its canned fallback.

**Fusion.** The oracle counts, at ingest, how often each pair of a body's held
skills was seen working together. Together means they fired in the same
resolution, one fired on a verb infused with the other's type, or they were
chained by an open `chain`. A pair past a count (tuning) offers a **fuse** entry
on the level-up menu. Choosing it makes one evolution request with both parents.
The result's `lineage` names both parents, oldest first. It fires on the elder
parent's trigger, it is budgeted against the larger of the two parents' motif
budgets (D-BUDGET), and it replaces both. That concentrates fires and fixes the
sprawl that makes evolution rare. D-SCHEMA's evolution request takes one or two
parents.

### Epic IV — The downed stand

An aggress that kills the body's downer rolls a seeded chance to stand the body
up at a tuned share of its ceiling. On a failed roll the body stays downed, as
today, and the #486 test flips to cover both branches. Aggress is offered, and
its sacrifice taken, only while a living downer that can be targeted remains.
The panel shows each action's result in the plain register: landed or not, and
what it cost.

## Phasing

| Wave | Contract | Oracle | Game |
|------|----------|--------|------|
| 0 (seams, blocking) | S1 — the body pool; S2 — the defeat shares; S3 — infusion and streak on the Event; S4 — evolve, fuse, two parents | | D2 — aggress needs a living downer; D3 — the panel shows a result |
| 1 | | A1 — the sim's two pools; A2 — pools grow from spending; A3 — the floor's defeat shares; A4 — the evolve entry; A5 — fusion | B1 — the body pool; D1 — the aggress stand-up |
| 2 | | | B2 — defeat pays, level-up does not; B3 — infusion and the mana fallback; B4 — momentum; B5 — the living forms; B6 — evolve and fuse on the menu |
| 3 | | E1 — playtest the economy | |
| 4 | C1 — carry the decisions into ARCHITECTURE.md | | |

## Resolved decisions

These are proposals until an `ARCHITECTURE.md` pull request merges (C1). Each is
reversible at ticket-hardening if the code contradicts it. Every number named
below is a starting value and tuning, not contract.

- **D-POOLS — A body has two pools: body pays the verb, mana pays what is poured into it.** Every actor has a body pool and a mana pool. Each of the Thirteen costs body in combat; mana pays only for infusion (D-INFUSE), a fired skill's `costs.mana`, restoration and shape (D-SOURCE). Neither pool regenerates in combat; out of combat both recover at the existing rate and meditation fills both (D-MEDITATE). A red roll is rolled against the pool the verb was short in (D-RED), and one exhaustion answers both (D-BLEED unchanged). This supersedes D-MANA's single pool; RFC 0004's removal of stamina stands as a rule against idle regen, not against a second pool. Starting values: body 150, mana 100.
- **D-BODYCOST — Social verbs cost body, like any verb.** Persuade, intimidate, deceive, soothe and observe charge body; D-SOCIAL's "cost mana" is reworded and nothing else in it changes. Distinguishing social from physical play is left to per-verb costs, D-VERBMOD and momentum.
- **D-DEFEATPAY — A defeat refunds both pools by the floor's shares; a level-up refunds nothing.** A floor document carries optional `pool_on_defeat` shares for body and mana beside `heal_on_kill`, paid to the victor from the same once-per-defeat ledger, so a kill and a social neutralisation both pay; absent means no refund. A level-up restores HP as today and neither pool. Starting shares: body 0.25, mana 0.15 of each pool's max. Reader-first: the oracle ships before a game build that reads the field.
- **D-GROWPOOL — Each pool grows from spending it.** The dexterity bonus that feeds `mana_max` today moves to `body_max`; a new oracle-owned credit, mana spent in combat and survived, feeds `mana_max` on the same bounded curve shape, both delivered in the refresh frame's `vitals` object (D-VITALS reworded: vitals still decay at half the skill rate).
- **D-INFUSE — Infusion is a choice on the verb.** The panel offers strike and each social verb plain and, for each engine type a held skill of the body carries, infused; an infused verb costs its body cost plus a mana cost (starting at half the body cost), carries the type through `StrikeSwing.deal` so resistance and the rider (RFC 0014) apply, and stamps `infused_type` on the Event, legal in a motif's `where` (D-READ). A landed infused social verb attaches its type's rider to the target. Movement infusion is deferred.
- **D-FALLBACK — A verb body cannot pay may be paid wholly in mana, cheaper the more a body leans to mana.** The fallback costs the verb's full price in mana times a markup that falls with the ratio `mana_max / body_max`: starting at 2.0 at a ratio of 1 or below, falling linearly to 1.25 at a ratio of 2 or above. A verb neither pool can pay rolls red against body. The Event records that the fallback paid.
- **D-LIVEFORMS — The dormant forms apply.** `chain` lowers the `to` verb's body cost by a tuned share (starting 0.3) inside `window_turns` of the `from` verb; `convert` deals `ratio` of the damage the bearer deals to a target's `from` pool to that target's `to` pool; `aura` shifts, at each of the bearer's own turns, the disposition of bodies within `radius` that meet `when` by `disposition_delta`; `resource.hp.regen` and `resource.will.regen` restore their value at each of the bearer's own turns for the effect's duration. Each is paid by its skill's `costs.mana`. The game applies them; the oracle's pricing of them is unchanged unless A1 finds it wrong (D-NET).
- **D-MOMENTUM — Repeating a verb earns a body-cost discount.** The same verb on consecutive decisions of the body's own discounts its body cost by a step per repeat (starting 0.1) up to a cap (starting 0.4); a different verb, a miss, or HP damage taken resets it, and a board step or a pass neither counts nor resets. The Event stamps `streak`, legal in a motif's `where` (D-READ). Mana costs are never discounted by momentum.
- **D-LEVELPACE — Levels slow and stop refilling.** The XP step per level rises (starting 100, from 50); the kill payout is unchanged. Together with D-DEFEATPAY this removes the level-up as the economy's refill.
- **D-EVOLVEPICK — A level-up can evolve a held skill the player picks.** The level-up menu holds the tracker's new-skill candidates plus one `evolve` entry whenever a held skill is at or above a usage gate (starting proficiency 25); choosing it opens a pick of which qualifying skill, which then runs the ordinary evolution request. The passive route at `EVOLUTION_THRESHOLD` stays. D-ALIVE's "no top-up" is reworded to admit the `evolve` and `fuse` entries only; the wait keeps its bound and fallback.
- **D-FUSE — Two skills seen working together can fuse into one.** The oracle counts, at ingest, each pair of a body's held skills seen together: fired in the same resolution, one fired on a verb infused with the other's type, or linked by an open `chain`. A pair at or past a count (starting 5) offers a `fuse` entry on the level-up menu. Choosing it runs one evolution request with both parents; the result's `lineage` names both, oldest first, it fires on the elder parent's trigger, it is budgeted against the larger parent motif budget (D-BUDGET), and it replaces both parents in the ledger. D-SCHEMA's evolution request takes one or two parents.
- **D-STAND — An aggress kill may stand the body up.** When a downed body's aggress kills its downer, a seeded roll (starting chance 0.35) stands it at a share of its ceiling (starting 0.25); otherwise it stays downed. Aggress is offered, and its sacrifice taken, only while a living, targetable downer remains (D-DOWNED reworded: "at least one answer is always available" is unchanged). The downed panel shows each action's result.
- **D-SETTINGS — This RFC flips no setting.** Infusion is reachable only through held typed skills, which in production need the model's `damage_type` exposure (`ISEKAI_TYPED_EFFECTS`); its default stays where RFC 0014's D-NOFLAGS left it, and E1 reports what turning it on adds.
- **D-LATER — Deferred.** New verbs (to be invented from live play data, D-VERBS untouched), NPCs helping a player in a fight, movement infusion, momentum on mana, skills as panel actions, and the corner status strip (exhaustion, riders, streak, break state) are each a later decision.

## Tickets

### S1 — Contract: the body pool

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Add the body pool to the contract beside mana: a `body_pct` event context field shaped like `mana_pct` (`contract/schema/event.json:52`), a `resource.body.max` Effect target (the enum's count statement at `contract/schema/common.json:481` moves from 63 to 64 and the oracle clamp table at `oracle/isekai_oracle/skills/clamps.py:45` covers it), a `red` context that names the pool it was rolled against, and a `body_max_bonus` beside `mana_max_bonus` in the vitals wire model (`oracle/isekai_oracle/contract/link_growth.py:79`). Reader-first: readers accept every new field before any producer sets it. Standing entries it must respect: D-SPLIT, D-SCHEMA, D-RED.
- **Scope:** D-POOLS, D-GROWPOOL
- **Acceptance:**
  - Both sides validate an event carrying `body_pct` and a `red` context naming `body` or `mana`, and refuse an unknown pool name.
  - `resource.body.max` is a legal target with a clamp, the enum statement says 64, and the clamp-coverage test passes.
  - The contract round-trip job passes, the derived response schema re-keys the prompt hash, and `contract/README.md` states the deploy order.

### S2 — Contract: the floor's defeat shares

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** A floor document may carry optional `pool_on_defeat` with `body` and `mana` shares in [0, 1] beside `heal_on_kill` (`contract/schema/floor.json:54`, `oracle/isekai_oracle/contract/floor.py:346`), absent meaning no refund. Reader-first: the field ships on both readers before the oracle generates it. Standing entries it must respect: D-HEAL, D-FLOOR, D-SPLIT.
- **Scope:** D-DEFEATPAY
- **Acceptance:**
  - A floor with `pool_on_defeat` validates on both sides, and a share outside [0, 1], an unknown key or a `null` is refused with a distinct code.
  - Every existing floor fixture without the key is unchanged and still validates.
  - The README names the field, its default and the deploy order.

### S3 — Contract: infusion, fallback and streak on the Event

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** Add three optional event context fields: `infused_type` (`common.json#/$defs/damage_type`), `fallback` (a boolean, present only when D-FALLBACK paid the verb) and `streak` (a non-negative integer); `infused_type` and `streak` join D-READ's closed condition enum as fields legal in a motif's `where` only, because they are known once the verb resolves. Standing entries it must respect: D-READ, D-TYPE, D-WALL, D-PREDICT.
- **Scope:** D-INFUSE, D-FALLBACK, D-MOMENTUM
- **Acceptance:**
  - An event carrying each field validates on both sides, and a motif whose `where` reads `infused_type` or `streak` compiles while an Effect `when` reading either is refused.
  - An event without the fields is byte-identical to today, and a replay of stored events is unchanged.
  - Shipped motifs exported to `contract/motifs/shipped.json` still drift-test clean.

### S4 — Contract: the evolve and fuse entries and a two-parent evolution

- **Epic:** III
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The level-up offer result (`oracle/isekai_oracle/contract/link_offer.py:51`) may carry an `evolve` entry listing the qualifying held skill ids and a `fuse` entry listing qualifying pairs, beside its candidates, and the pick message names which entry and which skill or pair was chosen; `skill.json`'s `lineage` description is reworded to admit two parents of one generation, oldest first. Reader-first, and D-ALIVE's no-top-up rule is reworded only for these entries. Standing entries it must respect: D-ALIVE, D-SCHEMA, D-ORDER.
- **Scope:** D-EVOLVEPICK, D-FUSE
- **Acceptance:**
  - An offer with candidates plus `evolve` and `fuse` entries validates on both sides, an offer with none of them is unchanged, and `exhausted` stays true exactly when nothing is offered.
  - A pick naming an `evolve` skill or a `fuse` pair that the offer did not list is refused.
  - A skill with two `lineage` ids validates, and the README states the entries and the deploy order.

### A1 — Oracle: the balance sim's two pools

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `balance/fight.py`'s `RoundState` (`:166`) carries one `mana` and `resolve_round` (`:328`) charges every verb to it; split it so a verb charges body, a fired skill's `costs.mana` and an infusion charge mana, a red roll reads the short pool (`red_chance`, `:288`), and seed `resource.body.max` beside `resource.mana.max` (`balance/stats.py:52`, `:83`). Re-record any fixture the S1 prompt-hash change re-keys. Standing entries it must respect: D-SIM, D-BUDGET, D-NET, D-LLM.
- **Scope:** D-POOLS, D-BODYCOST, D-LIVEFORMS
- **Acceptance:**
  - A seeded round charges a strike and an intimidate to body and a skill's `costs.mana` to mana, pinned by a test, and a red roll on each pool reads that pool's deficit.
  - A skill's verdict over the shipped stats is within the existing band for every recorded fixture or the change is named in the PR.
  - `ruff check .`, `ruff format --check .`, `mypy --strict` and `pytest` pass from `oracle/`, and no test hits a model.

### A2 — Oracle: each pool grows from spending it

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `mana_max_bonus(dex)` (`oracle/isekai_oracle/domain/vitals.py:163`, called at `services/credit_service.py:681`) becomes `body_max_bonus(dex)`, and a new credit, mana spent in combat and survived, read from the events' `mana_pct` deltas at ingest, feeds `mana_max_bonus` on the same bounded `_bonus` shape with its own cap; both travel in the refresh frame's `vitals` object and decay at the half rate. Standing entries it must respect: D-VITALS, D-CREDIT, D-PREDICT, D-DEATH.
- **Scope:** D-GROWPOOL
- **Acceptance:**
  - A body that dodges and sneaks grows `body_max_bonus` and not `mana_max_bonus`; a body that spends mana in combat and survives grows `mana_max_bonus`, each pinned by a test.
  - Both bonuses decay at the vitals' half rate through either death door.
  - The oracle gates pass from `oracle/`.

### A3 — Oracle: the floor's defeat shares

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Generate `pool_on_defeat` per floor from a curve beside `heal_on_kill` (`oracle/isekai_oracle/floors/curves.py:166`, set at `floors/document.py:191`, filled at `floors/fill.py:253`), deterministic for the seed, with the starting shares in D-DEFEATPAY and a lower share on boss floors as D-HEAL does; the offline local generator emits the same curve. Standing entries it must respect: D-FLOOR, D-HEAL, D-CADENCE.
- **Scope:** D-DEFEATPAY
- **Acceptance:**
  - Every generated floor carries `pool_on_defeat`, the boss-floor share is lower, and generation is deterministic for the seed.
  - The oracle and the local generator agree for floors 0 to 10, pinned by a parity test.
  - Stored floor documents are never edited, and the oracle gates pass.

### A4 — Oracle: the evolve entry

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S4
- **Context:** `offer_service.py`'s `_select_candidates` (`:540`) builds the new-skill candidates; beside it, list every held skill at or above the usage gate as the `evolve` entry, and route a chosen `evolve` pick into the evolution path `skill_service.py:280` already runs at `EVOLUTION_THRESHOLD`, marking the row evolved the same way. The passive route is untouched. Standing entries it must respect: D-ALIVE, D-SCHEMA, D-LLM, D-ORDER.
- **Scope:** D-EVOLVEPICK
- **Acceptance:**
  - An offer for a body holding a skill at proficiency 30 carries it in `evolve`, and a skill at 20 is absent, pinned by a test.
  - A chosen `evolve` pick produces one evolution request answered from a recorded fixture, and the evolved skill replaces its parent as the passive route does.
  - An offer with no candidates and a qualifying skill is not `exhausted`, and the oracle gates pass.

### A5 — Oracle: fusion

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S3, S4
- **Context:** At ingest, count each pair of a body's held skills seen together (the Event's fired-skill ids in one resolution, a fired skill on a verb whose `infused_type` another held skill carries, or a `chain` window linking them), list pairs at or past the count as the `fuse` entry, and run a chosen pair as one evolution request with both parents: `lineage` both, the elder parent's trigger, the larger parent motif budget, and both parents removed from the ledger. Standing entries it must respect: D-PREDICT, D-SCHEMA, D-BUDGET, D-BACKLASH, D-LLM.
- **Scope:** D-FUSE
- **Acceptance:**
  - Five recorded co-fires of two skills put the pair in `fuse` and four do not, pinned by a test over replayed events.
  - A chosen fuse yields one skill with both parent ids in `lineage`, the elder's trigger, a budget no larger than the larger parent's, and neither parent left in the ledger.
  - A refused or failed fusion leaves both parents held, and the oracle gates pass.

### B1 — Game: the body pool

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Add a body pool component in `ManaComponent`'s shape (`game/actors/mana_component.gd`) with its params resource, charge every verb's cost to it (`verb_controller.gd:691-706` gate, `:735` charge), keep a fired skill's `costs.mana` on mana (`:740`), roll red against the short pool (`_roll_the_red`, `:442`; `red_roll.gd:31`), report `body_pct` on the Event, draw the body bar, and apply `body_max_bonus` from the refresh frame. New code goes in new files so the gdlint caps on `verb_controller.gd` and `player_actor.gd` hold. Standing entries it must respect: D-AUTH, D-RED, D-EXHAUST, D-WALL, D-JOIN.
- **Scope:** D-POOLS, D-BODYCOST, D-GROWPOOL
- **Acceptance:**
  - In combat a strike and an intimidate lower body by their costs and leave mana untouched, and a firing skill lowers mana by its `costs.mana`, each pinned by a test.
  - A verb short in body rolls red against body with that pool's deficit, the Event's `red` names the pool, and a failed red still adds exhaustion.
  - Out of combat both pools recover at the existing rate, a late joiner sees both bars, and the replay harness is deterministic.

### B2 — Game: a defeat pays both pools, a level-up neither, and levels slow

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1, S2
- **Context:** `_record_hostile_defeat` (`game/run/run_state.gd:273`) already heals the victor once per defeat (`_heal_victor`, `:301`); refund each pool by the floor's `pool_on_defeat` there, change both level-up `_restore` calls (`run_level_up.gd:283`, `:727`) to restore HP and neither pool, have meditation fill both (`meditation.gd:56`), and raise `XP_LEVEL_STEP` (`run_level_up.gd:30`) to D-LEVELPACE's starting value. Standing entries it must respect: D-HEAL, D-MEDITATE, D-ALIVE, D-ORDER.
- **Scope:** D-DEFEATPAY, D-LEVELPACE
- **Acceptance:**
  - A kill and a social neutralisation each refund both pools by the floor's shares exactly once, and a floor without the field refunds nothing.
  - A level-up restores HP and leaves both pools where they were; meditation fills both.
  - `xp_required_for_level` follows the new step, pinned by a test, and the full-run bot harness still clears its bounded descent.

### B3 — Game: infusion and the mana fallback

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1, S3
- **Context:** `battle_action_menu.gd`'s `_build` (`:189`) adds, for strike and each social verb, one infused button per engine type a held skill of the body carries, submitted through `request_battle_action` (`player_actor.gd:651`) to `request_verb` (`verb_controller.gd:215`) with the type; the authority charges body plus the infusion's mana, sets the strike's type where it is chosen today (`verb_controller.gd:336`) so `StrikeSwing.deal` applies resistance and the rider, attaches the rider on a landed infused social verb, stamps `infused_type`, and pays a verb body cannot cover wholly in mana at D-FALLBACK's markup, stamping `fallback`. Standing entries it must respect: D-INPUT, D-AUTH, D-TYPE, D-RIDER (RFC 0014), D-SOURCE.
- **Scope:** D-INFUSE, D-FALLBACK
- **Acceptance:**
  - A body holding a `heat` skill sees `strike + heat` and `intimidate + heat`, and a body holding no typed skill sees no infused button.
  - An infused strike charges body plus mana, lands typed, attaches the heat rider, and stamps `infused_type`; an infused intimidate that lands attaches its rider.
  - With body short, a verb is paid in mana at 2.0 times at equal pools and 1.25 times at a ratio of 2, stamps `fallback`, and a verb neither pool covers rolls red against body.

### B4 — Game: momentum

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1, S3
- **Context:** Track, per body on the authority, the verb of its last decision and a streak; the same verb again raises the streak and discounts its body cost by D-MOMENTUM's step up to the cap, a different verb, a miss or HP damage taken resets it, a board step or pass leaves it, and the Event stamps `streak`. The discount layers after D-VERBMOD and before backlash in `effect_interpreter.gd`'s composition order and never touches mana. Standing entries it must respect: D-AUTH, D-WALL, D-VERBMOD, D-JOIN.
- **Scope:** D-MOMENTUM
- **Acceptance:**
  - Five consecutive strikes cost 1.0, 0.9, 0.8, 0.7 and 0.6 of base body, and a sixth stays at 0.6, pinned by a test.
  - A dodge between strikes, a missed strike or a hit taken resets the streak, and a board step does not.
  - The streak is the authority's, a client never writes it, and a replay is deterministic.

### B5 — Game: the living forms

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** `effect_interpreter.gd` leaves `chain`, `convert` and `aura` and the `hp` and `will` regen targets unapplied (`:27-28`); apply each per D-LIVEFORMS on the authority: an open chain discounts the `to` verb's body cost inside `window_turns`, convert adds `ratio` of dealt damage to the target's other pool through the existing damage door, aura shifts disposition of bodies in radius each of the bearer's own turns, and regen restores per own turn for the duration, each paid by its skill's `costs.mana`. New code goes in new files to keep `effect_interpreter.gd` under the gdlint caps. Standing entries it must respect: D-TICKS, D-WALL, D-AUTH, D-SOCIAL, D-GEN.
- **Scope:** D-LIVEFORMS
- **Acceptance:**
  - A chain from dodge to strike with `window_turns` 2 discounts a strike one and two turns after a dodge and not three, pinned by a test.
  - A convert from hp to will at ratio 0.5 removes half a strike's HP damage from the target's will; an aura with a negative delta moves an in-radius hostile toward non-hostile; an hp regen of 5 for 3 turns restores 15 over three own turns.
  - A skill whose `costs.mana` cannot be paid does not apply its form, and the existing simple-effect behaviour is unchanged.

### B6 — Game: evolve and fuse on the level-up menu

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S4, A4
- **Context:** The level-up menu renders the offer's `evolve` and `fuse` entries beside its candidates; choosing one opens a second pick of the listed skill or pair, sent as the S4 pick message; the owed-pick hold, the D-ALIVE state readout and the wait bound with its canned fallback apply unchanged. Standing entries it must respect: D-ALIVE, D-ORDER, D-CARD, D-AUTH.
- **Scope:** D-EVOLVEPICK, D-FUSE
- **Acceptance:**
  - An offer with an `evolve` entry shows it, its second pick lists exactly the offered skills, and the chosen skill's evolved replacement lands in the ledger.
  - A fuse pick shows the pair, and after the grant neither parent is held and the fused skill is.
  - A held body in co-op stays protected until its last owed pick, as D-ORDER states, and a bot never chooses `evolve` or `fuse`.

### D1 — Game: the aggress stand-up

- **Epic:** IV
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** The aggress branch of `_apply_downed_outcome` (`game/scenes/game_over_flow.gd:191-196`) damages the downer and never clears `is_downed`; when that blow kills the downer, roll D-STAND's chance from the run's seeded draw and on success clear `is_downed` and `downed_by` and stand the body at the tuned share of its ceiling, the way the struggle branch does at `:188`. The #486 assertion (`game/tests/test_death_and_refresh.gd:216`) becomes two cases, one per branch. Standing entries it must respect: D-DOWNED, D-RATCHET, D-WALL, D-AUTH.
- **Scope:** D-STAND
- **Acceptance:**
  - With the chance at 1.0 an aggress kill stands the body at the tuned share of its ceiling, and with the chance at 0.0 it stays downed, both pinned by tests.
  - An aggress that lands but does not kill never stands the body, and the roll is deterministic for the seed.
  - The ratchet count and the XP and heal of the kill are unchanged.

### D2 — Game: aggress needs a living downer

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Aggress is offered and its sacrifice taken even when the downer is dead or untargetable, and the branch then does nothing (`game_over_flow.gd:191-196`); gate the option in `downed_resolver.gd` (`OPTIONS` at `:28`, affordability at `:124`, `:160`) and the panel (`downed_panel.gd:162`) on a living, targetable downer, so the falls-through-to-death rule still sees the remaining options. Standing entries it must respect: D-DOWNED, D-SACRIFICE, D-DEATH.
- **Scope:** D-STAND
- **Acceptance:**
  - A downed body whose downer has died is not offered aggress, and a request for it is refused with no sacrifice taken.
  - A body whose only remaining option was aggress falls through to the remaining options or to death as D-DEATH states.
  - A living downer keeps aggress offered exactly as today.

### D3 — Game: the downed panel shows a result

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** `downed_panel.gd` shows each option's price and chance (`_price_label` `:430`, `_chance_label` `:440`) and no outcome after an action; show the last action's result (landed or failed, and what was paid) in the plain register from the result `turn_based_combat.gd:676` already computes, on the authority's and a client's copy alike. Standing entries it must respect: D-CARD, D-AUTH, D-DOWNED.
- **Scope:** D-STAND
- **Acceptance:**
  - After a struggle, aggress, escape or call-out the panel shows whether it landed and what was paid until the next action.
  - A client shows the same text as the authority, driven by replicated state.
  - The gdlint caps hold in every touched file.

### E1 — Docs: playtest the economy

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A1, A2, A3, A5, B2, B3, B4, B5, B6, D1
- **Context:** Every number in Resolved decisions is a starting value; a bot run on fixed seeds and an operator playtest (including an intimidate-only run and a mana-leaning run) report what the pools, shares, fallback markup, momentum, chain discount, XP step, usage gate, fusion count and stand-up chance do, and what turning on the model's `damage_type` exposure adds (D-SETTINGS).
- **Scope:** D-POOLS, D-DEFEATPAY, D-FALLBACK, D-MOMENTUM, D-LEVELPACE, D-EVOLVEPICK, D-FUSE, D-STAND, D-SETTINGS
- **Acceptance:**
  - A dated report under `docs/playtests/` gives per-seed kills per level, pool levels at each fight's end, fallback and red counts, evolutions and fusions per run, and whether a fresh body still beats floor 0.
  - It covers an intimidate-only run and a mana-leaning run and says whether a mage-leaning body is ever locked out of acting.
  - It recommends keep or change for each starting value and decides nothing.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 3
- **Depends on:** E1
- **Context:** Restate D-POOLS, D-BODYCOST, D-DEFEATPAY, D-GROWPOOL, D-INFUSE, D-FALLBACK, D-LIVEFORMS, D-MOMENTUM, D-LEVELPACE, D-EVOLVEPICK, D-FUSE and D-STAND in `ARCHITECTURE.md` in one pull request, supersede D-MANA, reword D-SOCIAL, D-SOURCE, D-RED, D-VITALS, D-READ, D-ALIVE, D-SCHEMA and D-DOWNED each with a Reworded line, and cite `See [RFC 0015]`; the operator merges it, and no `confirmed by the operator` line is written unless the operator gave one.
- **Scope:** D-POOLS, D-BODYCOST, D-DEFEATPAY, D-GROWPOOL, D-INFUSE, D-FALLBACK, D-LIVEFORMS, D-MOMENTUM, D-LEVELPACE, D-EVOLVEPICK, D-FUSE, D-STAND, D-SETTINGS, D-LATER
- **Acceptance:**
  - Each decision appears once with a See line, and the PR body names every standing entry it supersedes or rewords.
  - Starting values E1 changed are stated as tuning, not contract.
  - D-LATER is recorded as deferred, with new verbs named as a future D-VERBS decision.

## References

- `game/resources/mana_params.gd:8-9` — `max_mana` 100 and the out-of-combat regen of 18 (D-POOLS).
- `game/resources/verb_params.gd:45-57` — the Thirteen's costs and cooldowns; the cost column becomes body (B1).
- `game/actors/mana_component.gd:30`, `:67` — `reset` and `recharge_out_of_combat`, the shape the body pool copies (B1).
- `game/actors/verb_controller.gd:215` — `request_verb`; `:336` where a strike's type is chosen; `:353-356` the red roll's entry; `:442` `_roll_the_red`; `:691-706` the mana gate; `:735` and `:740-741` the verb and skill charges; `:832` the fired-skills stamp (B1, B3, B4).
- `game/combat/red_roll.gd:31-39` — `chance` and `deficit_pct` (B1).
- `game/net/effect_interpreter.gd:27-28` — the unapplied forms and regen targets; `:147`, `:172-177` the skill cost and fired ids (B5, A5).
- `game/ui/battle_action_menu.gd:189`, `:246-261` — the panel's build and submit (B3).
- `game/actors/player_actor.gd:651` — `request_battle_action` (B3).
- `game/run/run_state.gd:227`, `:273-307` — the defeat ledger, the XP payout and `_heal_victor` (B2).
- `game/run/run_level_up.gd:29-30`, `:248`, `:283`, `:727` — the XP constants, the level curve and both level-up refills (B2).
- `game/scenes/meditation.gd:47-56` — meditation's gate and refill (B2).
- `game/scenes/game_over_flow.gd:180-196` — `_apply_downed_outcome` and the aggress branch (D1, D2).
- `game/combat/downed_resolver.gd:17`, `:28`, `:124`, `:160` — aggress, the options and affordability (D2).
- `game/ui/downed_panel.gd:162`, `:430`, `:440` — the panel's refresh, price and chance labels (D2, D3).
- `game/combat/turn_based_combat.gd:639-693` — `request_downed_action` and the resolve (D1, D3).
- `game/tests/test_death_and_refresh.gd:181-216` — the #486 aggress assertion that flips (D1).
- `contract/schema/event.json:52-65` — `mana_pct` and the `red` context (S1, S3).
- `contract/schema/common.json:481` — the target enum's count statement (S1).
- `contract/schema/floor.json:54-58`, `:95` — `heal_on_kill` (S2).
- `contract/schema/skill.json:11-14`, `:41-46` — `lineage` and `costs` (S4).
- `oracle/isekai_oracle/contract/effect.py:102-121` — the chain, convert and aura models and their docstrings (D-LIVEFORMS).
- `oracle/isekai_oracle/contract/link_offer.py:51-66` — the offer result and `exhausted` (S4).
- `oracle/isekai_oracle/contract/floor.py:346` — `heal_on_kill` (S2).
- `oracle/isekai_oracle/skills/clamps.py:38-53` — the clamp table (S1).
- `oracle/isekai_oracle/balance/fight.py:166-175`, `:288`, `:317-348`, `:528` — `RoundState`, `red_chance`, `initial_state`, `resolve_round`, `_spend` (A1).
- `oracle/isekai_oracle/balance/stats.py:52`, `:83` — the mana seed (A1).
- `oracle/isekai_oracle/domain/vitals.py:71`, `:163-170` — `MANA_MAX_BONUS_CAP` and `mana_max_bonus(dex)` (A2).
- `oracle/isekai_oracle/services/credit_service.py:681` — where the bonus is computed (A2).
- `oracle/isekai_oracle/floors/curves.py:166-171`, `floors/document.py:191`, `floors/fill.py:253` — the `heal_on_kill` curve and its use (A3).
- `oracle/isekai_oracle/domain/skill_progress.py:61` — `EVOLUTION_THRESHOLD` (A4).
- `oracle/isekai_oracle/services/skill_service.py:280` — the passive evolution queue (A4).
- `oracle/isekai_oracle/services/offer_service.py:540` — `_select_candidates` (A4).
- RFC 0004, Motivation and D-MANA — why stamina went; RFC 0013 — the `answer` op and the record-mode stance; RFC 0014 — the riders an infused verb carries, and its open C1.

## Handoff Brief

**Authored:** 2026-11-11 at 36736f82
**Exit:** 1 sprint block

### Decisions

- **D-1 — Breadth comes from inside the grammar, not new verbs.** Rationale: D-VERBS and D-TRUTH make a fourteenth verb a cosmology change, and three Effect forms plus two regen targets were already shipped and dead. The operator wants new verbs invented later from live play data. Reverses at: never for this RFC.
- **D-2 — Two pools: body pays the verb, mana pays the pour.** Rationale: the operator chose to rework mana once, whole, so that magic can act on its own and in support of physical moves; D-SOURCE already says a typed effect is paid in mana. Reverses at: S1's plan review, if a second pool cannot be carried without breaking the replay harness.
- **D-3 — Every verb, social included, costs body.** Rationale: one rule a player can guess, which keeps mana's meaning clean. The mage concern is answered by D-FALLBACK and D-GROWPOOL, not by an exemption. Reverses at: E1, if social play cannot be told apart from physical play by per-verb costs.
- **D-4 — Infusion is a choice on the verb, with a mana-paid fallback.** Rationale: it is the smallest change that makes a desperate play possible and lets the action set grow with the typed skills a body holds. Reverses at: B3's plan review.
- **D-5 — Momentum rewards repetition within a fight.** Rationale: the cheapest in-fight repetition reward, and RFC 0013's `answer` already counters it across rotations. Reverses at: E1.
- **D-6 — Levels slow, stop refilling, and offer picked evolution and fusion behind a usage gate.** Rationale: the operator wants chosen skills to evolve more often, and fusion fixes the sprawl that keeps evolution rare. Reverses at: A4's or A5's plan review.
- **D-7 — An aggress kill may stand the body up.** Rationale: the operator's decision before this session; the two defects ride with it. Reverses at: never for this RFC.

### Rejected approaches

- **Amending D-VERBS with new verbs now** — it costs the world's one law (D-TRUTH); the operator defers it until there is play data to invent from.
- **Skills as panel actions** — it rewrites the passive trigger model (D-PREDICT, `effect_interpreter`) and turns every skill into a button; infusion gets the deliberate choice without it.
- **A bigger pool and nothing else** — the level-up refill stays the economy, so slowing levels would starve the pool.
- **Regen every turn in combat, or a `resource.mana.regen` target** — waiting it out becomes optimal, and rewarding stalling is not a tactic.
- **Social verbs on mana** — mana would mean two things, and an intimidate-only run would compete with its own infusions.
- **Splitting the pool by verb** — no rule a player could guess.
- **Deferring the pool split until after a playtest** — the operator chose one swing over the evidence-first path.
- **Your figure pays for itself (a fired skill refunds instead of costing)** — two systems to tune at once before momentum has been seen in play.
- **Shared proficiency credit across sibling skills** — no player choice, and it rewrites the proficiency and decay maths.
- **A modified-use gate on every evolution** — too slow, and it makes infusion, chains and momentum mandatory for growth.

### Evidence

- See `## References` and *Motivation*; each reference was read on `origin/main` at `36736f82` or its parent.

### Do not re-adjudicate

- **Cut from scope:** new verbs, NPCs helping a player in a fight, movement infusion, momentum on mana, skills as panel actions, the corner status strip, items or equipment (D-SCOPE), and any setting flip.
- **Deferred:** every starting value → E1. NPC combat help → a later design session. The status strip → after this sprint's playtest. Which pool an exhaustion stage drains → E1 if the shared exhaustion proves wrong.
- **Exit choice:** Exit 1, a sprint block, because the work supersedes one standing entry, rewords eight more, and spans the contract, both runtimes and four epics.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC; then dispatch by wave. S1 and S3 edit `event.json` and run in that order; S1 and S4 both touch oracle contract models and should not run in parallel with each other. D2 and D3 are independent of everything and can ship first. B-lane files near the gdlint cap (`verb_controller.gd`, `effect_interpreter.gd`, `player_actor.gd`, `turn_based_combat.gd`) must not grow; new behaviour goes in new files.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR, including this RFC; E1 needs the operator at the machine; C1 is the operator's `ARCHITECTURE.md` pull request.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: Epics #967 (I), #968 (II), #969 (III), #970 (IV). Tickets S1 #971, S2 #972, S3 #973, S4 #974, A1 #975, A2 #976, A3 #977, A4 #978, A5 #979, B1 #980, B2 #981, B3 #982, B4 #983, B5 #984, B6 #985, D1 #986, D2 #987, D3 #988, E1 #989, C1 #990. Pulled in: #775 (closes on B5), #234 (B1's prerequisite), #487 (closes on B1 and B3).
