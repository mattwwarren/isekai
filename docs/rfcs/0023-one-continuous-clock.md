# RFC 0023 — One Continuous Clock

**Status:** draft — 2 January 2027. Proposed solo integration after the
Commitment Window playtest. Architecture requires operator merge. No change
to the default ruleset, public release or authorization to file issues.

## Summary

Walk onto an ordinary generated floor. Watch a group approach. Pick apart
the front rank or back through a doorway, knowing the next blow may already
be on its way. Tap once to act quickly or chart several actions. Both
choices spend time on the same authority clock.

The first Windows handoff uses the game's floor, collision, actors and
action panel. It needs no account, live Oracle or campaign writes. Subsequent
handoffs carry pursuit between rooms and bring the remaining verbs, downing,
accounting and progression onto that clock. Keep ordinary runs playable
throughout. The player decides whether a real descent still invites another
encounter.

## Motivation

The [Commitment Window](https://github.com/mattwwarren/isekai/blob/df34e5473612eaba14f34f190a93fa5a123a4bbb/docs/rfcs/0022-the-commitment-window.md)
proved that a moving line can be resolved and replayed from committed
inputs. Its room owns neither the dungeon nor progression. Importing that
scene into the game would bypass both the floor and the authority's existing
verb pipeline. Keep the room as a control.

Current combat tests reach, freezes hostile movement outside a beat and
resolves the player first. Outside combat, an action can immediately count
toward travel recovery. [#1269](https://github.com/mattwwarren/isekai/issues/1269)
describes waiting out of striking distance without risk. Merely extending
the strike radius would leave the same problem at the next boundary.
[#406](https://github.com/mattwwarren/isekai/issues/406) asks how a player
can pass a group without engaging it. Keep noticing, pursuit, contact and
floor clearance separate.

## Design

### Epic I — Walk into a fight

Enter a generated solo floor in a private Windows build. Move, wait, strike,
reserve a defense and retreat through the regular controls. See the result
the authority resolved. Keep a short path from a fresh launch to another
attempt at the same seed.

### Epic II — Carry the fight through the doorway

Leave reach, force a miss, turn a corner and emerge in another room.
Hostiles spend their own time closing the gap. Preserve carried work and
resources through changes in distance, attention and allegiance. Keep
peaceful solutions and downed decisions available.

### Epic III — Preserve the run and its history

Make the same fight survive replay, delayed delivery, a restart during
credit and rollback of new writers. Prove the old and new histories remain
readable before enabling live progression for new solo runs.

### Run boundary and ownership

Select a versioned solo ruleset at run creation on the authority. An absent
version on an existing run selects the legacy rules. Reject an unknown
version before any mutation. Reject joins to the solo ruleset at admission,
including a later join to a listen server. Do not convert a network run,
an existing save or an in-flight message. Pin the fixture, initial state,
seed, floor revision and timing parameters for replay.

Use one integration owner for the floor scene, run selection and the call
from the authority to combat. Keep clock scheduling, input presentation and
Oracle ingestion separately owned. Extract pure motion and ordering rules
behind game-owned interfaces with parity fixtures. Never load the practice
scene, test assets, its fake roster or its persistence layer in a run.
Maintain the offline control independently. No dependency on an unmerged
development branch may enter a default build.

The floor and actor registry own occupancy. The clock owns pending work
and advances time once. The verb controller still validates and pays for
actions and emits their Events. Separate validation and effect calculation
from mutation so every compatible impact sees the same pre-consequence
state. Keep existing clash, resource, skill and defeat handlers as the
single writers of their respective outcomes. The UI consumes witness
projections. It cannot deal damage or ask the resolver for a better target.

### Order at a boundary

1. Freeze perceived facts and private NPC orders at the opening. Preview
   without drawing randomness. Validate the chart revision and actor. A
   duplicate request returns its original receipt. Reject a conflicting
   reuse of the same key. Rejections spend no time, resources or draws.
2. Admit new starts in the half-open span from opening through just before
   close. Carry reservations, wind-ups, committed aim, recovery, strain and
   debt. If a body has no decision available, advance its pending work
   without soliciting a fictitious action.
3. At each instant settle legal movement together using the existing
   walkability and occupancy rules. Resolve competing arrivals with stable
   seeded precedence. Collect due contacts, defenses and eligible reactions
   against the resulting positions. Arbitrate competing charges against the
   same resource before applying compatible outcomes together.
4. Record consequences, including concurrent downings, once. Finish that
   instant before prompting for a downed choice or a level-up. Resume the
   remaining span with the same pending work. Resolve work due exactly at
   close once before opening the next chart. New starts there belong to
   the next span. Finish a pending contact before any incompatible floor
   transition. Carry recovery across a permitted transition.
5. Animate only what that witness could perceive. Entering a new room,
   changing frame rate or skipping playback cannot call the resolver twice.
   Hold movement by submitting successive ordinary charts. Release or a
   newly perceived threat stops renewal. A hidden actor alone cannot stop
   travel or change displayed pace, previews or estimates.

### Pursuit and escape

Open an engagement on a recognized hostile commitment or pursuit, including
a player's attack, before pricing the initiating action. An unaware group
on a nearby walkable route need not join. Use existing perception and floor
geometry. Each pursuer spends actions toward a perceived target or its own
last known position. Without fresh evidence, reaching that position and
finding it empty ends that search. An unreachable last position ends the
search when the authority establishes no legal route. Re-evaluate on new
evidence. Never consult the hidden target's current coordinates to guide a
search. Richer search, communication and coordinated flanking belong to
the Living Battlefield.

Keep overlapping pursuits connected while a participant is shared.
A disengagement requires every relevant pursuit to finish, be abandoned
under those rules or end by defeat or loss of hostility, and every pending
hostile contact to settle. A single missed swing cannot end a chase.
Re-evaluate eligibility at the change tick. No retroactive travel refill.
An enemy that gives up can remain alive and hostile. Preserve encounter IDs,
floor clear requirements, spent strong blows within a continuing fight and
all outstanding recovery even after the last kill.

### Time and credit

- Keep integer authority ticks for elapsed work. Keep `t_ticks` at actual
  resolution. A window is an input opportunity. An ordinary action is a
  started step, wait, chosen response or verb. Give each a per-body
  ordinal at start. Advance its own-action count once on completion,
  including a paid miss. Completion is the end of the motion's own
  recovery, before any separate stumble or exertion debt. With no recovery,
  complete after resolving that instant's effects. Advance own-turn expiry
  at completion before admitting another start. Stamp a verb Event with the body's count of
  completed prior actions. A skipped conditional, rejected input, passive
  recovery or drawn reaction adds no decision. Record spent failed attempts
  separately from skips. Preserve any legacy absence of `actor_turn`.
- Retain own-action units for turn effects, chain windows and motif gaps.
  Test the precise expiry edge against a legacy one-action control. Keep
  elapsed overlay lifetimes distinct. Apply cooldown modifiers in their
  declared units before deriving readiness. For a new run, use the body's
  comfortable interval for that motion at start as the unit for each
  remaining cooldown turn. Count the resolving action's own turn once.
  A one-turn cooldown allows the next otherwise-ready action. A two-turn
  cooldown leaves one comfortable interval after completion. Never extend
  a frozen deadline by recomputing it after a stat change.
- Snapshot the duration once per start. Apply spawn speed only once.
  Capabilities and effort change motion durations. Preserve unresolved
  recovery, extra debt, paid responses, bounded reactions, stumble and
  opening expiry. No repeated payment at a window boundary. Preserve red,
  exhaustion and payment rules in the game. The room's special treatment
  of unaffordable actions and its suppression of rewards stay in the room.
- Split elapsed time at membership and eligibility changes. Integrate Body
  per eligible body with fractional remainder. Retain existing rates and
  caps, out-of-fight mana rules and defeat payouts. No travel refill for
  combat ticks. No double refill for overlapping participants. Mirror the
  accounting in the balance model before live use.

### Delivery and recovery

Negotiate ruleset support separately from link capability. Keep legacy
Events valid. Add a versioned envelope for new simultaneous groups. Include
run identity, monotonic group sequence, tick, expected member count and
canonical member ordinal assigned by the authority. Preserve opaque Event
IDs for idempotency. Never use their spelling or network arrival order to
decide a tie. Keep gameplay precedence separate from canonical storage order.

Persist the group before acknowledging it. Reject conflicting duplicate
members. Buffer gaps and split groups without downstream observations.
Apply complete groups in sequence. Make credit and a durable record of
remaining work atomic. Resume incomplete stages by group and consumer.
Make motif updates, attribution, teaching, rewards and offers idempotent
through restart, including a crash after an effect but before acknowledgement.
An uninterrupted run and a recovered one must agree on state and emitted
results. Preserve old readers and old motif windows. First upgrade readers
instance-wide, then authorities and eligible clients, then writers. Roll back
writers first. Retain readers for stored, buffered and mining-window data.
If support is missing, refuse the new live run before it starts.

### Executable examples

Use fixture ticks for repeatability. They set no production tuning.

- **Pursuit.** Place a mobile grunt on an open route with an edge gap of
  128 px, inside the reported safe band. Wait repeatedly. It must spend
  time closing and threaten a strike. Repeat behind a wall with a route
  around it. A strike cannot travel through the wall. A hidden change in
  the player route cannot redirect an uninformed pursuer.
- **Last step.** In a 1,400-tick span start an action at 1,300. It hits
  at 1,440 and finishes recovery at 1,650. At 1,400 show the remaining
  commitment. After a legal retreat out of the arc at 1,440 resolve a
  paid miss. With no retreat resolve contact. No second cost or start.
  Start with zero completed actions and a 350-tick comfortable interval.
  Both outcomes stamp `actor_turn = 0`. A drawn reaction at 1,500 sees
  zero. At 1,650 the count becomes one. A one-turn cooldown permits a
  repeat at 1,650, a two-turn cooldown at 2,000. Reverse submission order
  and replay at 30 and 60 FPS.
- **Doorway.** A prepared strong blow misses for range alone. Its stumble
  remains owed through a corner. Two pursuers share the fight. Lose one,
  then both. Verify the second keeps fight accounting active until it
  finishes its search. Crossing back before that point cannot rearm the
  blow. A subsequent genuine engagement can.
- **History.** Two ordinary actions in one chart and a third in the next
  produce prior counts 0, 1 and 2 from a fresh body. Insert a drawn reaction
  and an automatic carry span. The three counts remain unchanged. Deliver
  a two-member group as second, duplicate second, first. Crash after credit,
  restart and resubmit. Match every effect of first, second delivered once.

## Phasing

- Sprint 1 delivers the first private Windows floor. S1 and A1 establish
  the rules and scheduler, A2 connects the game controls. C1 can prepare
  compatible readers in parallel after S1. No live writers.
- Sprint 2 tests pursuit through connected rooms, then social outcomes,
  resources, effects and downing. C2 proves interrupted delivery separately.
- Sprint 3 integrates the run and tests opt-in live use and rollback.
  Keep a runnable Windows checkpoint at each handoff. Review actual play
  before changing the default or expanding the scope.

## Resolved decisions

- **D-TURN — Solo commitment ruleset.** Apply the proposed D-TURN addition only after operator merge. Bind at creation. Preserve legacy and multiplayer behavior, the isolated room and the fourteen [roadmap decisions](https://github.com/mattwwarren/isekai/blob/df34e5473612eaba14f34f190a93fa5a123a4bbb/docs/design/descent-roadmap.md#decision-ledger).
- **D-CLOCK — Single authority.** Extend the existing run clock. Resolve arrivals before compatible contacts, then consequences. Freeze charts and carry work. D-ORDER, D-SPEED, D-PACE and D-GROUP keep their legacy application.
- **D-INPUT — Common decisions.** Send quick, held and edited actions through one resolver. Use perceived evidence for forecasts and renewal.
- **D-BIGBLOW — Engagement continuity.** Keep pursuit and pending contact independent of distance. Preserve spent blows, stumble and earned recovery through retreat.
- **D-BODYFILL — Eligible time.** Count each interval once. Preserve production payments, D-MANA and D-POINTPAY.
- **D-TICKS — Explicit units.** Separate elapsed readiness, completed own actions and canonical group order. Keep D-WALL histories meaningful.
- **D-SPLIT — Recoverable delivery.** Godot resolves the world. Oracle consumes complete groups in authority order and resumes durable downstream work once.

## Tickets

### S1 — Pin solo runs and capture the legacy control

- **Epic:** I
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Start only on a base containing the approved D-TURN amendment. Preserve a repeatable ordinary floor and a separate offline comparison.
- **Scope:** D-TURN, D-CLOCK
- **Acceptance:**
  - Pin a version and fixed timing policy on new explicitly selected solo runs. Reject unsupported, mixed or joining clients before mutation. Exercise default, legacy, reconnect and replay paths.
  - Record a deterministic game-owned control for an open approach and a connected pair of rooms. Verify old run signatures unchanged, including point-pool, first-loan and protected-player behavior.
  - Inventory every turn and tick reader, active record, buffered message, simulation consumer and writer. Freeze unit, expiry and replay examples before parallel development. No live writes or playtest dependencies.

### A1 — Resolve private charts on the floor clock

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Extend the authority scheduler and verb pipeline with the Last step and History examples. Keep the ordinary rules available.
- **Scope:** D-CLOCK, D-TICKS
- **Acceptance:**
  - Cover step, wait, strike, interception, prepared defense and pushed recovery on game actors. Validate costs, readiness, seeded conflicts, target loss, same-tick arrivals and mutual downing.
  - Compare one-action controls and fast charts. Test due exactly at close, work spanning multiple windows, invalid input, identical retries, altered retries and reversed actor insertion.
  - Compare authoritative outcomes and projected traces against portable examples from RFC 0022 without shipping or running the practice scene inside a game.

### A2 — Walk from exploration into a real encounter

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A1
- **Context:** Deliver the first private Windows checkpoint using the regular game scene and a reproducible generated floor with live hostiles.
- **Scope:** D-TURN, D-INPUT, D-CLOCK
- **Acceptance:**
  - Launch directly onto the floor, walk into danger, chart attacks, edit, commit, watch, retreat and retry the seed without a live account or persisted campaign writes. Include moving opponents and legal collision.
  - Check keyboard, pointer and touch equivalence. A newly perceived cue stops the next held action. Hidden permutations cannot change input stops, estimates or playback before observation.
  - Launch a clean extracted archive on Windows and record its digest, revision, seed and controls privately. Show pending action and recovery. Ask whether choosing an approach and retreat remains enjoyable.

### B1 — Carry pursuit and payments between rooms

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A2
- **Context:** Reproduce the safe waiting band from #1269 and test the combat boundary in #406 against the Pursuit and Doorway examples.
- **Scope:** D-BIGBLOW, D-BODYFILL, D-CLOCK
- **Acceptance:**
  - Show a mobile enemy closes an open gap while time passes. Test a hidden detour, blocked search, renewed sight, two overlapping pursuers, a non-hostile survivor and genuine disengagement.
  - Assert no new blow, travel refill or dropped payment from stepping across reach or a room edge. Preserve debt through a kill and floor transition. Check fractional refill under interval subdivision.
  - Verify the same choices on a fresh Windows checkpoint and preserve the first one. Keep floor clear tied to defeat or non-hostility.

### B2 — Resolve all verbs and downed choices on one timeline

- **Epic:** II
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** B1
- **Context:** Restore the full game consequences that were deliberately absent from the offline room. Exercise peaceful and violent resolutions on the same floor.
- **Scope:** D-TURN, D-TICKS, D-BODYFILL
- **Acceptance:**
  - Exercise each of the thirteen verbs under both rulesets. Verify stance payment, reaction limits, openings, red outcomes, proficiency, modifiers, chains, cooldowns, effects and a paid failure versus an unstarted action.
  - Test simultaneous downings, all five downed answers with existing eligibility, social breaks before and at impact, one defeat payout, level-up and pending choice resume. No double rewards or free elapsed time.
  - Mirror timing and costs in the balance model. Check paired fixtures and replay at varied frame rates. Package the third private Windows checkpoint without live writers.

### C1 — Read complete ordered groups alongside legacy Events

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Add a versioned transport and compatible readers independently of the game scheduler. Keep production writers off.
- **Scope:** D-SPLIT, D-TICKS
- **Acceptance:**
  - Specify envelope, sequence, stable membership, size bounds, capability negotiation and acknowledgement. Add paired positive and negative Godot and Oracle fixtures. Do not add undeclared fields to closed Event objects.
  - Preserve old payloads and unknown history. Exercise interleaved runs, split batches, missing predecessors, out-of-order delivery, conflicting duplicates, unsupported versions and restart with incomplete groups.
  - Verify no partial group reaches a consumer. Document deployment and rollback order for mixed versions including retained histories.

### C2 — Resume credit and downstream work after interruption

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** C1
- **Context:** Use complete groups to reconcile credit claims with subsequent motif, attribution, teaching, reward and offer processing.
- **Scope:** D-SPLIT, D-TICKS
- **Acceptance:**
  - Persist claim and recoverable work atomically. Kill and restart between each stage and after commit before acknowledgement. Re-deliver without loss or double application.
  - Prove the History example under reordered IDs and arbitrary transport splits. Compare final credit, attribution, motif windows, effects and visible results with uninterrupted delivery.
  - Exercise real database transactions, migration and rollback under the project harness. Leave live writers disabled.

### C3 — Verify an opt-in solo descent and rollback

- **Epic:** III
- **Wave:** 5
- **Sprint:** 3
- **Depends on:** B2, C2
- **Context:** Integrate only after all compatible readers, authority and recovery checks pass. Verify the run with a controlled deployment before any live rollout.
- **Scope:** D-TURN, D-CLOCK, D-SPLIT
- **Acceptance:**
  - Replay a seeded solo run through exploration, pursuit, a social solution, downing and progression. Compare state, witness traces and downstream effects under retry, interrupted delivery and restart.
  - Rehearse reader-first deployment and writer-first rollback. Reject mismatched capabilities. Preserve legacy sessions, stored history and all six required CI jobs. Confirm no practice resources or records in ordinary exports.
  - Deliver a private Windows candidate with an explicit solo opt-in and ordinary control. Record test limitations separately from player feedback. Keep default activation, live deployment, multiplayer changes and further milestones pending separate decisions.

## Handoff Brief

**Authored:** 2027-01-02 at d96ab1a9
**Exit:** 1 sprint block

### Decisions

The resolved decisions above apply to the opt-in path. Architecture sets
the boundary. Revisit implementation details at ticket review if executable
controls contradict them. A change to standing rules requires operator review.

### Rejected approaches

- Extending reach moves the safe waiting band and lets a corner reset costs.
- Loading the practice scene would put a rewardless resolver in a campaign.
- Sorting by opaque IDs or arrival order cannot recreate simultaneous groups.

### Evidence

The references below connect the policy to the reach check, the two action
counters and downstream processing. Use seeded controls for correctness and
a human playtest for enjoyment. Never infer a verdict from session duration.

### Do not re-adjudicate

Preserve the fourteen ledger decisions. Exclude equipment, physical
multi-contact, new verb types, a forecast unlock level, tactical formations,
localized injuries, tuning, demo work and unrelated milestones. Keep existing
floor generation and multiplayer behavior. The player owns acceptance.

### Orchestrator brief

Keep A1 through B2 sequential under one game integration owner. C1 and C2
own contract and Oracle delivery, with the game adapter handed to the
integration owner at C3. Use exclusive file lists before parallel dispatch.
Run each Windows handoff on a reviewed revision. No automated promotion
from playtest success. Filing, dispatch and deployment are separate steps.

## References

- `ARCHITECTURE.md:561` — D-TURN and the development room boundary.
- `game/combat/timeline_clock.gd:59` — rescheduling, own turns and modifier expiry.
- `game/combat/turn_based_combat.gd:196` — combat uses reach.
- `game/combat/turn_based_combat.gd:409` — travel recovery.
- `game/combat/turn_based_combat.gd:463` — player-first resolution and fight refill.
- `game/combat/big_blow.gd:58` — reset of a spent strong blow.
- `game/actors/verb_controller.gd:638` — cooldown reads the verb counter.
- `game/actors/verb_controller.gd:863` — Event time and own turns.
- `contract/schema/event.json:14` — actor turn semantics.
- `oracle/isekai_oracle/motifs/engine.py:246` — tick and opaque ID ordering.
- `oracle/isekai_oracle/services/credit_service.py:581` — Event claims.
- `oracle/isekai_oracle/services/link_service.py:1051` — credited batch reaches motif processing.

## Issues

Issues: _(filled by `/sprint-buildout`)_
