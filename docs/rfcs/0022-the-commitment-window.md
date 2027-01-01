# RFC 0022 — The Commitment Window

**Status:** draft — 1 January 2027. Prepared for operator review. No architecture change, filing, experiment or implementation authorized.

## Summary

Three grunts are in reach. A fourth is approaching. Draw a path, choose
whom to hit and decide how much of the exchange to leave for defense.
Commit once. If the fourth grunt arrives late, the swing you aimed at
the entrance cuts air. You still owe the recovery.

Build one development-only Godot room where the player can try that
exchange, stand still and counter, or push for one more strike. Give the
player a quick way to do the obvious thing and an immediate way to try
a different idea. The question is whether they want another attempt
after they've already won.

## Motivation

On 31 December the player reached ten with 20 Dexterity and 1 Strength
placed by five. They wanted to keep going but couldn't tell whether
they'd become fast. D-ODDS can reduce dodges and counters. D-SPEED
reads spawn speed. D-TURN gives the player one decision before waiting
attacks land. Today's placement cannot produce that player's intended
multi-attack.

The [point-pool playtest](../playtests/2026-12-24-1291-point-pool.md#operator-playtest)
didn't isolate that allocation. Even reaction odds can be hard to see.
In one earlier bot arm, 3,051 of 3,081 defending strikes spent openings
and bypassed the draw. Keep the merged tuning and all milestone 19 work
untouched. Test an alternative decision structure on matched bodies.

[Fourteen design decisions](../design/descent-roadmap.md#decision-ledger)
bound this draft. Decisions 1–7 and 14 apply directly. Test the immediate
cost of strain before building injuries, growth or campaign persistence.

## Design

### Epic I — Resolve one commitment

Give the authority one integer timeline for the room. Preserve the
existing actor geometry, strike parameters, opposition math and clash
odds. Split calculation from mutation where the current resolver changes
a victim immediately. No loop of ordinary player presses can reproduce
the exchange. It would settle casualties, trigger waiting attacks and
refresh counters between strikes that should share a commitment.

#### Chart and commit

- Freeze world time while drawing, reviewing or editing. Show a dotted
  path with impact marks, predicted exposure and the first instant free
  after recovery. Show estimates distinctly from observed tells. A carried
  phase occupies the beginning of the next chart.
- Offer an ordinary step or strike in one input, plus wait, undo, reorder,
  clear, commit and reuse of a previous chart. A quick action commits the
  same full span. Reuse creates an editable copy. Never silently replace
  a missing target. Stop held travel before its next commitment on a
  significant perceived change.
- Each participant chooses privately from the same starting instant.
  The enemy policy reads its own evidence and scripted objective, never
  the player's draft. A visible tell can come from an existing commitment.
  A predicted future choice remains an estimate.
- Accept one immutable chart per actor and window. Validate ownership,
  current revision, shape, known target handles, legal actions and positive
  durations. Reject a malformed chart without advancing time. An exact
  retry returns the same receipt. Conflicting or stale submissions change
  nothing. A hidden obstacle cannot change submission success.
- Each new action must have a projected start inside the window. Its impact
  and recovery may extend arbitrarily far. A short chart idles to the end.
  A fully occupied window advances committed work without asking for an
  empty chart. A fighter cannot edit an outstanding commitment.

#### Ordering and failure

Use half-open spans `[start, end)` for starts and reservation triggers.
On reaching a boundary, settle all
arrivals, impacts and other consequences already due there exactly once
before offering new input. A new action can start there after that settlement.
No newly chosen action can affect an impact already due.

1. Advance elapsed recovery and eligible replenishment once. Expire intervals
   ending here. Establish arrivals and defenses becoming effective here.
2. Take one post-arrival snapshot. Determine reach, facing, obstruction,
   readiness and competing claims on each defense or opening. A cue first
   recognized now cannot initiate a response that also lands now.
3. Evaluate compatible impacts together. Reserve each scarce response and
   its cost once. Order competing claims by the chosen priority, then
   recognition time, then a stable seeded tie keyed to the encounter and
   the contenders. Never use packet order, scene order or lexical Event ID.
4. Apply the combined result. Reciprocal lethal hits both land. Two hits on
   one grunt can connect, with one defeat. Incapacitation cancels subsequent
   voluntary work. One actor's earlier defeat leaves a later swing empty.
5. Publish outcomes and witness evidence. Start newly due sequential work
   from actual readiness and position. Every physical response takes
   positive time. Record one canonical ordinal per outcome within its
   simultaneous group. Serialization grants no initiative. At a window
   boundary, honor carried work before admitting newly charted starts.

If the player is down, finish that instant and offer review or retry.
Do not invoke death, rebirth or a world close. If the last enemy falls,
finish the commitment, including any remaining swings at empty space.
Show remaining recovery before offering a voluntary reset.

A delayed action shifts its dependent sequence, even across windows.
Retain already committed delayed work ahead of new input. At a breakpoint
the one supported condition is “I reached this position.” A false condition
drops the section through the next breakpoint. The next sequential action
may start sooner. A scheduled defense keeps its appointed span. A late
fighter loses the unavailable portion and can prepare only if enough span
remains. Missing the entire span loses the defense. No automatic redraw.

A step into an occupied destination fails and spends its duration even
when the earlier intended kill failed. If two ordinary arrivals want the
same empty space, both stop. For this room, reject ordinary swaps and
crossing paths that would overlap bodies. Allow entry into a space vacated
earlier. Resolve a move onto a victim's square at the instant of the killing
blow as blocked because arrivals precede impacts. Death clears collision
before the next instant.

#### Time and capacity

Keep integral run ticks and positive phase lengths. Compute durations once
at the start of the motion from the authority's current state. Quantize
cumulative offsets deterministically, preserving order and a positive
minimum for physical work. A later modifier cannot move an impact backward.
A cancellation, skip or extra cheap input cannot erase recovery.

The following is a proposed **fixture**, with no change to production
values. Take two existing base intervals of 700 ticks as one test window.
Scale the paper example by 14. Use a comfortable strike lasting 700 ticks
for the neutral actor and 350 for the specialist. The corresponding impacts
are 280 and 140 ticks after starting. Test a positive monotone cadence
curve between the anchors and preview the marginal gain from a single
point. Use a separate step curve. Keep hostile spawn speed applied once.
Freeze and record the actual curves, rounding and effort settings with
each comparison. Test other timings if the experience calls for them.

For example, a strike starting at 1,120 with impact at 1,260 and recovery
ending at 1,470 occupies the first 70 ticks of the next window. A strike
started near the end can also owe its entire impact. Count a completed
comfortable cycle separately from a late start. The latter cannot inflate
sustainable capacity.

- Readiness replaces the room's basic strike cooldown. Model dodge and
  parry as preparation, effective motion and recovery. An opening is specific
  to the attacker and defender, consumed on first eligible contact. Start
  with a two-base-interval lifetime measured from successful defense.
  A successful chosen dodge or parry opens the attacker to the next
  eligible strike. Resolve that contact without a draw. Refresh overlapping
  openings on the same attacker instead of stacking them.
- A drawn reaction remains a separate paid non-player response without
  a skill fire. Allow at most one between that body's own completed ordinary
  actions. Simultaneous hits compete for the same allowance. A stumble adds
  one comfortable action interval to readiness in the fixture. Record it
  once even if the window ends first.
- Integrate Body refill using elapsed eligible ticks and retain fractional
  remainder. A room stays one engagement through wait, pursuit and loss of
  reach. No idle refill during planning. Keep nominal fight refill as the
  starting reference. No kill refund, XP, persistent skill, motif matching,
  offer, big blow, level-up or campaign transition in this isolated sample.
  Record the cost that would otherwise be hidden by resetting between tries.
- Keep a local action ordinal and a separate time coordinate. The room
  neither redefines `actor_turn` nor emits new contract Events. Production
  cooldown, modifier, chain and motif conversion belongs to the next RFC.

### Epic II — Let the player take a risk

The same rules should reward a planned interception, a patient counter
and an ambitious burst. A fighter who cannot complete a comfortable
sequence can still attempt something extraordinary.

#### Aim and movement

Select a perceived person or a location. Follow a person only while still
perceived, in reach and within the motion's remaining turning allowance.
Start with a bounded turn during wind-up and a fixed final direction at
release. Show the projected arc. On losing sight keep the last aim.
A location never follows its expected occupant. Resolve contact on the
actual line of attack. An intervening body may be struck. This is physical
contact, never a search for a better target.

Use one scripted companion crossing the line to test obstruction without
networking. Allow a charted instruction to pull the blow on recognizing
an ally while control remains. A late recognition can still result in
contact. Keep elapsed time, cost and recovery. Record what was perceived.

Provide one explicit passing maneuver through a narrow gap beside a guard.
Use actual free space and swept body clearance. Compare time to clear the
gap with the guard's earliest physically available interception from its
own evidence. On a tie the passage is contested and the runner stops at
the last legal position. A wall or a completely sealed gap cannot be
traversed this way. Preserve consequences of failure. No general vault,
throw, forced displacement or joint simulation is required.

#### Prepared defense

Reserve a span for a directional dodge or a parry followed by a return
strike. Include preparation. A novice's parry and return are separate
motions. The return requires a successful parry and follows the actual
attacker. A mastery comparison combines them in one paid motion. This
is a fixture capability, never a granted skill.

Use the first recognized eligible threat by default. Offer one explicit
alternative, a preferred side, with first recognized as fallback. A stance
can repeat once ready while its span remains open. A trigger inside the
span can carry motion and recovery beyond it. Charge only actual responses.
A missed cue, failed response or unready body gets no free retry against
that same threat. A passive opponent wastes the reservation. Two simultaneous
blows can exceed one fighter's ability to respond.

#### Exertion and aftermath

Default to comfortable effort. Let the player push a single motion or the
whole sequence. Show expected time saved, Body cost, uncertainty and the
occupied part of the next window. Keep movement and strike effort tunable
independently. Preserve a dependable comfortable baseline on a fresh body.

Use one local strain value. A pushed motion buys a shorter nominal duration
at additional Body cost and adds strain when attempted. Sample a keyed
execution result only at execution. Higher strain increases exposure to
error. Even a successful burst owes extra recovery. Accumulate that debt
through consecutive pushed motions. Settle it at the last motion's
recovery, an interruption or the end of the chart, whichever stops the
burst. A carried motion retains its debt until recovery. Starting another
chart cannot extend the burst to avoid payment. A skipped motion adds no
debt. A failed one retains the effort already spent.

Use three observable cases. A clean burst finishes early but leaves debt.
An overlong stride carries the fighter toward the next free position along
the approach, stopping at contact. A deflected pushed strike can cause
a stumble. Rebase subsequent steps on the actual landing. Report one reason
for each delay and distinguish it from ordinary recovery. No localized
injury, automatic mana fallback or change to D-EXHAUST. Use sufficient
Body for the benchmark. For an unexpected shortfall in this physical-only
fixture, record a failed effort, consume the attempted time and never debit
unavailable resources. This simplified case cannot establish production
red behavior.

Reduce strain through elapsed recovery and idle time. Preserve remaining
debt if the last opponent falls. Let the player finish the route or wait
and inspect the aftermath. Explicit retry restores the starting snapshot
and labels a new attempt. Measure readiness before retry. The fixture's
costs, strain decay, error chances and turning limits are tuning hypotheses.
Do not balance around an assumed maximum number of strikes.

### Epic III — Make the result observable

The player sees their plan beside what they could perceive. The evaluator
can inspect the complete trace. The pilot, whether human or bot, gets only
the former. Keep those data paths separate even in one process.

#### Components and local interfaces

Use a development scene under `game/tools/` that boots the real actors
and shared calculations. Permit no Oracle link, network admission,
campaign writes or normal launch entry. Verify export isolation explicitly.
Current presets include all resources. A hidden menu alone is insufficient.

- **Input and view.** The action menu, touch controls, keyboard and test
  pilot submit the same local `Chart` with actor, window, revision, ordered
  actions, aim, effort, section condition and reservations. No input sends
  resolved time, damage, success or hidden actor references.
- **Authority.** A room coordinator owns acceptance, the immutable roster
  for this attempt, pending phases, readiness, stance, strain and draw keys.
  Reuse `TimelineClock` timing primitives. Keep the ordinary
  `TurnBasedCombat` queue inactive in this room. Never advance both clocks.
- **Rules.** Extract shared reads from `VerbController`, `StrikeSwing`,
  `Clash` and payment code before adding staged application. The ordinary
  game retains its original call order and observable behavior. Keep timing
  policy outside the menu and the already large controllers.
- **Results.** A local record names window, tick, simultaneous group,
  ordinal, actor, action, target or point, outcome, costs, effective
  position, outstanding work and reason. Record skips separately from
  attempts. One derived view per witness contains only known cues, facts,
  estimates and perceived consequences. Use that same view for preview,
  threat strip, playback, repetition stops and review.
- **Replay.** Capture initial geometry, roster and stable actor identities,
  versioned settings, seed, starting capabilities, accepted inputs and
  policy choices. Key draws by purpose, actor, action and relevant subject.
  Include pending work and per-witness digests after each instant. Exclude
  render frames, wall-time metrics and transient instance IDs. Report the
  first differing instant. Keep traces local to evaluation and separate
  from player memory. No save or shared schema migration.

#### Matched encounters

Use one room with resettable arrangements. Start with a fresh actor.
Compare four copies of the same floor-five snapshot with 21 points
available. Place 20 Dexterity and 1 Strength, reverse those placements,
place 7 each in Strength, Constitution and Dexterity, or leave all unspent.
Hold use-derived values, level, upgrades, training, familiarity, initial
pools, readiness, enemy configuration and starting positions fixed. Use
no gear, magic or help in the comparison. Neutral 50 plus 20 gives 70
before other modifiers. Do not substitute the debug maximum or claim to
reconstruct the historical character.

1. **One grunt.** A clean ordinary strike fells the reference grunt.
   Measure the cost of entering the command. A reaction is a separate case.
2. **Four grunts.** Put A, B and C in reach. D approaches a free reachable
   interception point beside C. With the paper timings, A, B, D, C can
   connect at 10, 35, 60 and 85. D arrives at 60. A late D makes the third
   swing miss. In the alternate order D can trade at 85. Test an earlier
   arrival from one more point even where the attack count stays constant.
3. **Broken route.** A counter leaves A standing. The step fails. Compare
   an unconditional follow-up with a skipped section and a separately
   scheduled defense. Repeat with a late stumble and a moved victim.
   Include one case where a reserved dodge triggers just before its span
   closes and finishes in the next window, and one where recovery prevents
   it from starting.
4. **Stand still.** Compare a charging pack with a foe that waits outside
   reach. Test two directions at once, a single prepared response versus
   repeated responses, novice versus mastery and two counterfighters.
5. **Push through.** Offer more targets than comfortably fit. Compare the
   same chart at comfortable and pushed effort, then a deflection late in
   the burst. Check the cost of the next window even after a clear.
   Include a pass beside a guard and the companion crossing as separate
   variations so neither confounds the placement comparison.

#### Automated acceptance

- Characterize ordinary attack, step, clash, payment, idle protection and
  replay before extraction. Keep those assertions green for normal launches.
  Separately prove that leaving the chart open beyond the ordinary idle
  bound changes no tick, tell, HP, targeting, readiness or random stream.
- Pin exact results for the paper fixture, including boundary contact,
  delayed recovery over multiple windows and a late reservation. Replay
  at fixed, alternate and unfixed FPS, with reversed actor insertion and
  submission order, duplicate submissions and different playback speeds.
  Require identical authoritative and witness digests.
- Assert mutual lethal contact, two hits with one defeat, no replacement
  victim, blocked movement, swap, occupied pass, earlier vacancy, pullable
  and late collateral contact, missed appointments and no recursive
  same-instant response. Assert actual resource deltas and debt once.
- Vary an unseen actor, private plan or future draw in isolation. Until
  evidence differs, require identical previews, validations, visible pace,
  pilot choices and stop behavior. Do not give the pilot arena enumeration.
- Verify all input surfaces produce equivalent charts. Check short labels,
  distinction without color alone and no overlapping controls at 844×390.
  Confirm an ordinary exported build cannot start or load the playground.
- Extend gdUnit and the existing game CI job for the room. Retain
  `scripts/game-tests.sh`, `scripts/gameplay-test.sh`, the normal loop and
  both contract fixture matrices. Keep all six required jobs. No live
  model calls. A measured combat outcome is never a CI enjoyment threshold.

#### Human review

Let the operator play the starter without coaching beyond the controls.
Vary the order of the matched builds. Before revealing allocation, ask
which route became possible, why a miss happened and what they would
change. Offer a rewardless retry and a changed approach. Record refusals,
stops and unfinished fights alongside victories. Ask whether the stance
felt chosen and whether the extra strike was worth the risk.

Separate comfortable cycles, starts, misses, skips, defenses, contacts,
defeats, distance, exposure, resources and next readiness. Hold policy
fixed first, then exchange tactics between builds. Record time spent
thinking, editing, repeating, watching and waiting separately from ticks.
Keep absent observations distinct from zero.

A player who finds a new route, explains a failure, changes tactics and
wants another room supplies evidence for proceeding. If four strikes fit
but feel dull, invite the player to demonstrate the desired motion. If
the quick path is tedious, simplify input before adding capabilities. If
only one pilot succeeds, inspect its evidence and policy. A spectacular
clear alone warrants no restriction. Report observed harm and alternatives
before proposing a limit. The operator judges whether to continue, revise
or abandon this approach. One room cannot establish full-descent balance.

## Phasing

- **Wave 0.** Review the draft and the exception below. Before changing
  behavior, obtain operator merge of the architecture wording and refresh
  main. Establish ordinary behavior and export isolation.
- **Wave 1.** Extract calculation boundaries under existing tests. Establish
  the local chart, phase, evidence and replay records and matched snapshots.
- **Wave 2.** Connect chart input, quick actions, movement, strikes,
  simultaneous resolution, failure, carry, stance, exertion, witness
  playback and retry. Start with the four grunts and a pushed variant.
  This is the earliest playable checkpoint.
- **Wave 3.** Add the other arrangements, contested passage, scripted
  interference, mastery comparison and restricted pilot. Verify ordinary
  launch and all CI paths.
- **Wave 4.** Conduct the authorized human review. Report results before
  proposing any campaign change or a second RFC.

Rollback removes the development entry, local records and room-specific
scheduling. Retain shared extractions only with demonstrated ordinary parity.
Revert an extraction if parity fails. Retire the exception through operator
review if the room is abandoned. No database, skill, floor, network or
production replay format changes to unwind.

## Resolved decisions

These are the proposed confines of the playtest. The following paragraph
is draft wording for an operator-approved exception under D-TURN. It has
no effect on the standing contract until merged there.

- **D-TURN — Development room exception.** In the isolated, offline Commitment Window room only, the authority may accept one chart per participant for a shared fixed span, resolve phases together on integer ticks and carry outstanding work across boundaries. Charting has no idle timeout. Actor capabilities and effort may alter motion durations. The room uses explicit person or place targeting, prepared responses and elapsed readiness. Ordinary launches keep their existing turn rules. The room cannot award progression, join a run, send Events or enter a release build.

This exception would displace the player-first schedule and spawn-only
cadence in D-CLOCK, D-ORDER and D-SPEED for the room. It also scopes
D-GROUP and D-PACE to perceived participants, replaces beat-long defense
and turn accounting under D-WINDOW, D-COOLDOWN, D-REACT, D-LADDER,
D-OPENING and D-BODYFILL as described above, and isolates payment and
aftermath from D-RED, D-EXHAUST, D-DOWNED and D-POINTPAY. Include these
limits in the architecture review. Keep D-AUTH, D-INPUT, D-WALL, D-SPLIT,
D-VERBS and the production D-TICKS field meanings. No new standing ID
is proposed. Production replacement requires its own review.

## Tickets

Reserved pending operator review. This draft is intentionally incomplete
for sprint parsing. No breakdown or filing is authorized.

## References

Runtime and architecture references use main `6ae1697b`. The design branch
predates the latest architecture carry-in.

- `docs/design/descent-combat.md:10–49` — ordering example and comparison.
- `docs/design/descent-progression.md:11–31` — exertion and self-knowledge.
- `docs/design/descent-evaluation.md:15–65` — matched controls and pilot limits.
- `docs/playtests/2026-12-24-1291-point-pool.md:94–116,934–997` — bypassed draws and operator experience.
- `ARCHITECTURE.md:561–764` — D-TURN through D-ORDER and time units.
- `ARCHITECTURE.md:811–979,1602–1615` — D-CLASH through D-READOUT and fight refill.
- `game/combat/timeline_clock.gd:9–72` — intervals, tie keys and modifier expiry.
- `game/combat/turn_based_combat.gd:291–330,463–507,813–868` — projection, refill and waiting attacks.
- `game/actors/verb_controller.gd:302–401,863–883` — immediate effects and existing Event identity.
- `game/combat/strike_swing.gd:44–105` — contact, reaction and mutation.
- `game/combat/clash.gd:205–268,381–400` — reaction eligibility and openings.
- `game/combat/strike_aim.gd:15–27` — nearest-target fallback to avoid after commitment.
- `game/resources/defaults/verb_params.tres:6–31` — baseline costs, reach and power.
- `game/tools/play/play_main.gd:1–18` — development entry into the real game.
- `game/tools/debug_loadout.gd:4–17` — exaggerated values unsuitable for controls.
- `game/export_presets.cfg:13–15` — all-resource export.
- `game/tools/bot/full_run_targets.gd:12–53` — unrestricted actor search.
- `game/tools/bot/full_run_pace.gd:10–48` — completed fights and missing misses.
- `game/tests/test_timeline_clock.gd:215–267` — schedule and grouping tests.
- `game/tests/test_turn_idle_bound.gd:145–169` — solo protection and cancelled tell.
- `game/tests/clash_support.gd:9–42` — seeded clash fixtures.
- `oracle/isekai_oracle/contract/link_placed.py:28–48` — six placement keys and ceiling.
- `oracle/isekai_oracle/domain/placed.py:64–100` — balance and additive layer.
- `scripts/gameplay-test.sh:185–205,229–276` — selected replay signatures.
- `.github/workflows/ci.yml:154–194,259–306` — game, loop and fixture parity.

## Handoff Brief

**Authored:** 2027-01-01 at 255d77f1

**Exit:** 1 sprint block, paused for RFC review.

### Decisions

- **D-TURN — Development room exception.** See Resolved decisions and the
  [ledger](../design/descent-roadmap.md#decision-ledger). Isolate the
  smallest playable test because production time and progression have
  coupled consumers. Revisit the proposed mechanism at architecture review
  and the payoff at human review. Timings are hypotheses throughout.

### Rejected approaches

- Repeated ordinary presses give free replanning and sequential casualties.
- Increasing damage alone cannot demonstrate a route enabled by speed.
- Mandatory reaction prompts disrupt solo pace and spend no earned ability.
- Fixed aim for every attack removes ordinary follow-through. Automatic
  retargeting erases a missed prediction.
- Guaranteed bursts and consequence-free room clears hide exertion costs.
- Localized injuries and a full campaign would confound the first playtest.

### Evidence

- `docs/playtests/2026-12-24-1291-point-pool.md:949–997` — attempts, allocation and desire to continue.
- `game/combat/turn_based_combat.gd:463–507` — why the existing beat cannot resolve a chart.
- `game/actors/verb_controller.gd:638–639,793,876` — cooldown and event counters differ.

### Do not re-adjudicate

- Preserve the fourteen ledger decisions and point-pool tuning.
- Defer production time conversion, full resource credit, magic, injuries,
  co-op, persistent lives and the Wheel to the roadmap. The operator
  evaluates the room before expanding scope.
- The RFC exit keeps architecture approval and eventual sprint provenance
  together. No other plan document is required.

### Orchestrator brief

- **Drives:** operator review of this draft. Only after authorization,
  complete the ticket breakdown and hand off to sprint buildout.
- **Gates:** no filing, dispatch, experiment or implementation now.
  Architecture changes require operator approval and operator merge.
  No agent may arm or merge that PR. Human playtesting judges enjoyment.
- **Terminal state:** for this review, a decision on the proposed room.
  Eventual delivery requires reproducible traces, unchanged ordinary play
  and an operator verdict on the experience.

## Issues

Issues: _(none filed)_
