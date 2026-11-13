# RFC 0016 — The armed hand

**Status:** filed — milestone [v0.13.0](https://github.com/mattwwarren/isekai/milestone/14) filed, issues #1022–#1031, with #992 pulled in

## Summary

Every skill a body holds fires on every press its trigger matches, as long as
the mana pool can carry it. Nothing caps what fires (D-KEEP), and the player
cannot see which skills will fire, choose between them, or keep mana back for
an infusion. By floor nine of a strike-only run the body held twenty generated
skills and fired a stack of them on almost every strike. That is a reasonable
shape for level 100, but much too strong for the depth the game reaches today.

This RFC keeps the passive trigger model, so a skill still fires only when the
player makes its figure (D-PREDICT, D-LOAN). It adds an **armed set**. A body
arms a subset of what it holds, only armed skills fire, and the size of the
set follows a fixed curve on run level. The armed set changes only outside a
fight. Inside a fight the panel offers one more choice, **hold**, which plays a
verb plain and fires no skill. The panel also previews which armed skills match
the press and what they cost.

Two measurements come with it. The oracle's balance check reports the armed
stack, not only each skill alone. The headless full-run bot reports fight pace
(turns per fight, skills fired per press, pools at a fight's end) on fixed seeds
with a recorded skill ledger. Neither one gates anything yet: the operator sets
the target band from the report.

## Motivation

From the operator's 2026-11-12 playtest (turn-based, live oracle, floor index 9):

- "The skills activate but I don't really know I'm using them or how to switch
  between them." The only feedback for a fire is a floating line per skill
  (`game/actors/hit_feedback_component.gd:217`). Nothing shows what is held,
  what is armed, or what a press will cost.
- "I don't have an option to not use them, to reserve resources." A matching
  skill fires before the verb resolves and takes its `costs.mana`
  (`game/net/effect_interpreter.gd:139-167`). Under D-POOLS mana does not
  regenerate in combat and is meant for infusion (D-INFUSE). Automatic fires
  spend it first.
- "By the end, I'm just skill spamming ... definitely overtorqued for where
  we're at right now." The body's twenty generated skills (oracle `skills`
  table, actor `player:1161734654`): eighteen raise `verb.strike.power`. Five
  sit on `mined:tier0_striker`, five are gated on a strike-strike-strike
  streak, and five on high HP. On a third consecutive strike at high HP against
  a tier-0 tell about fifteen match, and their summed `costs.mana` is about 200
  against a 100 pool. So the first presses of each fight empty the pool in
  ledger order.
- "I'm not sure we also have a good measurement on fighting pace." D-PACE is
  presentation only. RFC 0015 E1 (#989) measures kills per level and pools at
  each fight's end, but not turns per fight or fires per press. The full-run
  bot prints one `FULL_RUN_VERB` line per verb (#865) with no `skills_fired`,
  no fight boundaries, and no per-fight totals, and offline it holds only the
  loan.
- The balance gate prices each skill against the baseline on its own
  (`oracle/isekai_oracle/balance/check.py:210`). No check ever sees the stack
  a body actually fires.

RFC 0015 rejected "skills as panel actions" because it rewrites the passive
trigger model. This RFC keeps that rejection. Arming chooses *which* passive
skills may fire. It does not turn a skill into a button.

## Design

### Epic I — The armed hand

A body arms a subset of the skills it holds, and only an armed skill can fire.
A skill fires when it is armed, its trigger matches, and the pool can pay. That
is today's rule with one more condition. The armed list is ordered, and the
order decides which armed skill the pool pays first when mana runs short. How
many skills a body may arm is a fixed curve on run level. It starts at two and
grows by one every five levels (starting values, tuning). The curve is a pure
function, with golden vectors in `contract/` so both runtimes read the same
number. The cap resets with the run, as level does. What a body holds stays
uncapped.

The armed set changes only outside a fight, on an Armed screen reached from the
HUD, desktop and touch. The screen shows each held skill's trigger, effects
and mana cost in the plain register (D-CARD), and lets the player arm, disarm
and reorder up to the cap. A new grant is armed at once when the set has room,
and otherwise it is held unarmed, with a notice saying so. An unarmed skill
earns no credit and no proficiency while unarmed, and loses nothing: skills
decay only at death.

Inside a fight the battle panel offers **hold** on any verb. A held press fires
no skill and pays no skill mana. It is not a decision of its own: it rides on
the verb like infusion, and it combines with infusion, so the strike is
infused and fires no skill. Before the press is committed the panel previews
which armed skills match it and their summed mana cost. The preview is
presentation: the authority decides what fires (D-AUTH).

### Epic II — Pricing and pace

The balance check also prices the stack. On an offer candidate, which carries
the body's `level` on the link, the sim fights the strongest cap-sized subset
of the body's held skills plus the candidate, at the crossing's tier. That is a
worst case, because the oracle never sees which skills are armed. The verdict
is recorded on the job row beside the candidate's own verdict, never as a
refusal, so D-BUDGET's "scale, do not reject" holds. A
crossing grant carries no level and gets no stack verdict.

The full-run bot gains a fight-pace report. It marks each fight's start and end
and records `skills_fired` per verb. Per floor it reports turns per fight,
skills fired per press and both pools at each fight's end, in
`FULL_RUN_RESULT`. It can run with a recorded skill ledger, a fixture made from
the 2026-11-12 run's twenty skills, so stacking is reproducible offline on
fixed seeds (D-LLM). The bot stays a mechanics gate, never a grant gate
(D-SIM). A dated report compares the same seeds before and after arming. The
operator sets a target band from it. The report decides nothing.

## Phasing

| Wave | Track A | Track B |
|------|---------|---------|
| 0 (seams) | S1 — the armed cap curve | T1 — the bot's fight-pace report |
| 1 | A1 — the sim prices the armed stack | B1 — only armed skills fire |
| 2 | — | B2 — the Armed screen · B3 — hold and the fire preview |
| 3 | E1 — before and after arming | C1 — ARCHITECTURE.md |

B1, B2 and B3 start only after RFC 0015 B4 (#983, PR #1020) and B5 (#984) have
merged. Both edit `effect_interpreter.gd` and the verb's payment.

## Resolved decisions

- **D-ARMED — Only an armed skill fires.** A body holds any number of skills and arms an ordered subset of them, up to D-ARMCAP. A skill fires only when it is armed, its trigger matches, and the pool can pay its `costs.mana`. When mana runs short the armed order decides who is paid first. The armed set changes only outside a fight. A new grant is armed when the set has room and held unarmed otherwise. An unarmed skill earns no credit or proficiency and loses nothing. D-KEEP's "nothing caps what a body holds or what fires" is reworded to "nothing caps what a body holds; D-ARMED caps what fires". D-SCOPE gains one line: arming a held skill is not declaring a skill. Passive triggers, D-PREDICT and D-LOAN are unchanged.
- **D-ARMCAP — The armed count is a fixed curve on run level.** `armed_cap(level) = 2 + floor((level - 1) / 5)` (starting values, tuning). It is a pure function with golden vectors in `contract/fixtures/armed_cap/`, read by both runtimes. It is run-owned and resets with the run, as level does. The word "slot" stays D-KEEP's; the armed count is never called a slot.
- **D-HOLD — A press can go plain.** The battle panel offers hold on any verb. A held press fires no skill and pays no skill mana. Hold is not a decision of its own: it rides on the verb as infusion does, and combines with it. Before commit the panel previews the armed skills that match the press and their summed mana cost. The preview is presentation, and the authority decides what fires (D-AUTH).
- **D-STACK — The balance check reports the armed stack.** For an offer candidate, the sim also fights the strongest `armed_cap(level)`-sized subset of the body's held skills plus the candidate, at the crossing's tier, using the `level` the offer request carries. The stack verdict is recorded and never refuses. Each skill's own verdict and D-BUDGET are unchanged. A crossing grant carries no level and gets no stack verdict.
- **D-FIGHTPACE — Fight pace is measured, never gated.** The full-run bot reports per floor turns per fight, skills fired per press, and body and mana at each fight's end, on fixed seeds, optionally with a recorded skill ledger. The target band is the operator's, set from the report. D-SIM is unchanged: the bot is a mechanics gate, never a grant gate.

## Tickets

### S1 — Contract: the armed cap curve

- **Epic:** none
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add `contract/fixtures/armed_cap/01_vectors.json` (level to cap, covering level 1, each step boundary and a deep level) and the one function on each side, `game/run/armed_cap.gd` (`ArmedCap.for_level`) and `oracle/isekai_oracle/domain/armed_cap.py`, each held to the vectors by a test, the same pattern as `contract/fixtures/pool_on_defeat/` and `contract/fixtures/gap_curve/`.
- **Scope:** D-ARMCAP
- **Acceptance:**
  - Both runtimes read the vector file in CI and fail on any row they disagree with.
  - `armed_cap(1)` is 2 and the cap rises by one at each fifth level after it.
  - No schema, link frame or floor document changes.

### T1 — Game: the full-run bot's fight-pace report

- **Epic:** II
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** `game/tools/bot/full_run_bot.gd` prints `FULL_RUN_VERB` per verb (#865) but no fight boundaries or `skills_fired`; add fight start and end detection from `TurnBasedCombat` battle state, add `skills_fired` to the verb line, aggregate turns per fight, skills fired per press, and body and mana at each fight's end per floor into `FULL_RUN_RESULT`, and add a launch switch that seeds the body's `SkillLedger` from a recorded ledger fixture under `game/tests/fixtures/` built from the 2026-11-12 run's twenty skills; `full_run_bot.gd` is 938 lines, so the aggregation goes in a new file.
- **Scope:** D-FIGHTPACE
- **Acceptance:**
  - `FULL_RUN_RESULT` carries a per-floor `pace` object with turns per fight, fires per press and end-of-fight pools, and `scripts/gameplay-test.sh` still passes with it.
  - With the recorded-ledger switch set, a fixed seed reproduces the same `pace` numbers on two runs.
  - Without the switch, the bot's existing result fields and its pass/fail are byte-for-byte unchanged.

### A1 — Oracle: the sim prices the armed stack

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `balance/check.py:210` `check_balance` simulates one skill against the baseline; for an offer candidate (`offer_service._select_candidates`, `services/offer_service.py:851`, whose request carries `level`, `contract/schema/link_message.json:322`) also simulate the strongest `armed_cap(level)`-sized subset of the actor's held skills plus the candidate through `fight.simulate` (`balance/fight.py:415`), and record the stack verdict on the job row beside `balance_code` without changing the candidate's own verdict or refusing; offers already miss their 55 s deadline (#918), so the stack sim runs after the candidate's own verdict is recorded and never delays the offer, and it inherits the sim's unmodeled-condition blind spot (#768), flagged the same way.
- **Scope:** D-STACK, D-ARMCAP
- **Acceptance:**
  - An offer candidate's job row records a stack verdict and the stack's size, and the candidate's `balance_code` is the same as without this ticket on every recorded fixture.
  - A crossing grant records no stack verdict.
  - The stack verdict never refuses a candidate, in `enforce` or `record` mode.
  - A migration adds the stack columns, with one alembic head and a formatted migration file.
  - The time from an offer request to its candidates being marked ready is unchanged by the stack sim on the recorded offer fixtures.

### B1 — Game: only armed skills fire

- **Epic:** I
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S1
- **Context:** Start only after RFC 0015 B4 (#983, PR #1020) and B5 (#984) have merged, since both edit `game/net/effect_interpreter.gd` and the verb payment; filter `effective_spec`'s held list (`effect_interpreter.gd:139`) to the body's armed list, in armed order, so `fired_skill_ids`, the mana charge and `skills_fired` cover armed skills only; the armed list is per body on the authority, replicated in the run-state snapshot, capped by `ArmedCap.for_level(RunState.level)`, and a grant is armed when there is room; the armed list and its replication live in a new file that `effect_interpreter.gd` only reads, so firing stays the interpreter's and arming state does not.
- **Scope:** D-ARMED, D-ARMCAP
- **Acceptance:**
  - An unarmed skill whose trigger matches never fires, never charges mana and never appears in `skills_fired`.
  - With mana short, armed skills are paid in armed order and the first one the pool cannot carry and every one after it are skipped, as today's ledger-order gate does.
  - A grant arriving while the armed set is below the cap is armed, and one arriving at the cap is held unarmed.
  - The armed list survives a peer joining (D-JOIN) and resets with the run.
  - The loan (D-LOAN) is armed at run start.

### B2 — Game: the Armed screen

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** A screen reached from the HUD outside a fight lists every held skill with its trigger, effects and mana cost through `game/ui/skill_readout.gd`, marks the armed ones in order, and lets the player arm, disarm and reorder up to the cap, desktop and touch (`game/ui/touch_controls.gd` is 988 of gdlint's 1000 `max-file-lines`, so the touch entry goes in a new file, and #992's touch downed-result line is pulled in to share that split), each change sent to the authority, which re-checks the cap and the out-of-fight rule; the screen opens through the same modal frame the conversation and level-up screens use, so movement freezes while it is open, and a grant held unarmed raises a notice through `game/ui/skill_notices.gd`.
- **Scope:** D-ARMED, D-ARMCAP
- **Acceptance:**
  - The screen cannot be opened, and an arm request is refused, while the body is in a fight (`TurnBasedCombat.is_combat_for`).
  - The authority refuses a request that exceeds the cap or names a skill the body does not hold, and the screen shows the authority's list after any refusal.
  - The screen reads in the plain register (D-CARD) and works on touch.

### B3 — Game: hold and the fire preview on the battle panel

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B1
- **Context:** Add a hold toggle to the battle panel (`game/ui/battle_action_menu.gd`) and the touch controls beside the infusion buttons (`battle_infusion_buttons.gd`, `touch_infusion.gd`), carried in the verb's `aim` the way `Infusion.AIM_KEY` is, validated by the authority, which then resolves the verb with no skill fired and no skill mana charged; the panel previews, per offered verb, the armed skills whose trigger matches now and their summed mana cost, computed client-side from the replicated ledger as a prediction (D-PREDICT, D-AUTH); `game/ui/touch_controls.gd` is near gdlint's line cap, so any touch-side addition goes in a new file.
- **Scope:** D-HOLD, D-ARMED
- **Acceptance:**
  - A held press fires no skill, charges no skill mana, and reports an empty `skills_fired`.
  - Hold combines with an infused strike: the type is applied and the infusion's mana is charged, and no skill fires.
  - The preview lists exactly the armed skills the authority fires on an unheld press in the gameplay test's scripted fight.
  - The hold option adds no decision and no turn.

### E1 — Docs: fight pace before and after arming

- **Epic:** II
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** T1, A1, B1, B2, B3
- **Context:** Run T1's bot with the recorded ledger on fixed seeds at the commit before B1 and at the sprint's head, and run an operator playtest, and report what arming, hold and the cap curve do to fight pace; RFC 0015 E1 (#989) measures under the same commit, so the two reports should name the regime they ran under.
- **Scope:** D-FIGHTPACE, D-ARMCAP, D-STACK
- **Acceptance:**
  - A dated report under `docs/playtests/` gives, per seed and floor, turns per fight, fires per press and end-of-fight pools, before and after arming.
  - It reports the stack verdicts A1 recorded during the playtest.
  - It proposes a target band for turns per fight and a keep or change for the cap curve's starting values, and decides nothing.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** E1
- **Context:** Add D-ARMED, D-ARMCAP, D-HOLD, D-STACK and D-FIGHTPACE, reword D-KEEP's "nothing caps what a body holds or what fires" and add D-SCOPE's arming line, each with its date and this RFC's link; the operator approves and merges this pull request.
- **Scope:** D-ARMED, D-ARMCAP, D-HOLD, D-STACK, D-FIGHTPACE
- **Acceptance:**
  - Every decision in this RFC appears in ARCHITECTURE.md, reworded only where E1's report changed a starting value.
  - The pull request is opened for the operator to merge and is never merged by an agent.

## References

- `game/net/effect_interpreter.gd:139` — `effective_spec`'s held list, where every matching skill fires today (B1).
- `game/net/effect_interpreter.gd:149` — the per-skill mana gate, which skips a skill the pool cannot carry (B1).
- `game/actors/hit_feedback_component.gd:217` — `_say_skills_fired`, today's only fire feedback (B2, B3).
- `game/ui/battle_action_menu.gd` — the battle panel the hold toggle and preview join (B3).
- `game/ui/battle_infusion_buttons.gd` — the infusion buttons hold sits beside (B3).
- `game/ui/touch_infusion.gd` — the touch infusion circle (B3).
- `game/combat/infusion.gd` — `Infusion.AIM_KEY`, the aim carry hold reuses (B3).
- `game/ui/skill_readout.gd` — the skill rendering the Armed screen reuses (B2).
- `game/ui/skill_notices.gd` — the notice for a grant held unarmed (B2).
- `game/run/run_state.gd:60` — `RunState.level`, the input to the cap curve (B1).
- `game/combat/turn_based_combat.gd:187` — `is_combat_for`, the in-fight rule for arming (B2).
- `game/tools/bot/full_run_bot.gd:15` — the `FULL_RUN_VERB` line (#865) the pace report extends (T1).
- `game/tools/bot/full_run_policy.gd:170` — `verb_log_line` (T1).
- `oracle/isekai_oracle/balance/check.py:210` — `check_balance`, one skill against the baseline (A1).
- `oracle/isekai_oracle/balance/fight.py:415` — `simulate` (A1).
- `oracle/isekai_oracle/services/offer_service.py:851` — `_select_candidates` (A1).
- `contract/schema/link_message.json:322` — the offer request's `level`, the oracle's only view of the run level (A1).
- `oracle/isekai_oracle/services/skill_service.py:1` — decay happens only at death, so an unarmed skill loses nothing (D-ARMED).

## Handoff Brief

**Authored:** 2026-11-12 at f5bd94fb
**Exit:** 1 sprint block

### Decisions

- **D-1 — Passive triggers plus an armed set, not skills as buttons.** Rationale: it answers knowing, switching and holding back without rewriting D-PREDICT or D-LOAN, and it keeps RFC 0015's rejection of skills as panel actions. Reverses at: never for this RFC.
- **D-2 — The armed count is a fixed curve on run level.** Rationale: it is the operator's "fine at level 100, overtorqued now" dial, game-side, with no new link field. Reverses at: E1, for the starting values only.
- **D-3 — The armed set changes any time outside a fight.** Rationale: it answers "how to switch" directly and keeps the fight decision to verb, infusion and hold. Neutral-ground-only arming (a bonfire-style commitment) is the tightening to try if E1 finds this too loose. Reverses at: E1.
- **D-4 — Pace is measured by the bot with a recorded ledger, plus a stack verdict in the sim.** Rationale: only the bot gives a same-seed before and after; the band is the operator's. Reverses at: T1's plan review, if the bot cannot detect fight boundaries reliably.

### Rejected approaches

- **Skills as panel actions** — rejected again: it turns D-PREDICT's "you made the figure" into "you pressed it", and D-LOAN's loan stops meaning anything.
- **One skill fires per press, best match** — the smallest change, but it gives no reserve choice and no switching, which the operator asked for.
- **Arming at any turn as a free action** — swapping the right set in on every press is skills-as-buttons again.
- **Arming only on neutral ground** — genre-native, but at most one change per floor and harder to learn; kept as a later tightening.
- **An "arm one more" level-up entry** — needs a new `offer_entries` kind, and it appears only when an offer succeeds; it can be layered on the curve later.
- **Armed slots bought on the let-go panel** — a later run would start floor 0 already wide, the opposite of the goal.
- **Sim-only or log-parsing pace measurement** — the sim never sees a real fight, and logs are not reproducible.

### Evidence

- See `## References` and `## Motivation`; each reference was read at `f5bd94fb`. The skill inventory was read from the local oracle database during the 2026-11-12 playtest.

### Do not re-adjudicate

- **Cut from scope:** the skills' sameness (eighteen of twenty raise strike power, and duplicate grants on one motif) and the world-to-skill disconnect, both invention-side, for a separate design session. The floor-9 stairs and stuck-NPC playtest bugs are tracked separately, waiting on the operator's repro details. An "arm one more" upgrade is also cut.
- **Deferred:** the turns-per-fight target band → the operator, from E1. The cap curve's starting values → E1.
- **Exit choice:** Exit 1, because the work rewords D-KEEP and D-SCOPE, adds five decisions, and spans the contract, both runtimes and the bot.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC, then dispatch by wave. S1, T1 and A1 are independent of RFC 0015's open tickets and can run beside them. B1, B2 and B3 wait for RFC 0015 B4 (#983, PR #1020) and B5 (#984) to merge, because they share `effect_interpreter.gd` and the verb payment. `touch_controls.gd` (988), `full_run_bot.gd` (938) and `verb_controller.gd` (893) sit near gdlint's 1000-line cap, so new behaviour in those areas goes in new files. A1 adds a migration on `invention_job`, and so do #930 and #931, so keep one alembic head when they run near each other.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR, including this RFC; E1 needs the operator at the machine; C1 is the operator's `ARCHITECTURE.md` pull request.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Milestone: [v0.13.0 — The armed hand](https://github.com/mattwwarren/isekai/milestone/14)

- Epic I — The armed hand: #1022
- Epic II — Pricing and pace: #1023
- S1: #1024
- T1: #1025
- A1: #1026
- B1: #1027
- B2: #1028
- B3: #1029
- E1: #1030
- C1: #1031
- Pulled in at the buildout gate: #992 (lands with B2; shares `game/ui/touch_controls.gd`)
