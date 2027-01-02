# RFC 0022 — The Commitment Window

**Status:** draft — 1 January 2027. The operator endorsed the combat direction and hybrid delivery approach. The revised Build 1 plan and architecture exception await review. No filing, dispatch, experiment or implementation authorized.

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

**First handoff.** Open a standalone Windows playtest straight into four
visible grunts. Click targets in order, edit the sequence, commit and
watch it resolve. Retry as the fighter who placed 20 Dexterity and
1 Strength by floor five. Can you draw an attack you couldn't draw before?
The [five playable builds](#phasing) add movement, defense, exertion and
evaluation to this same room. The [Build 1 delivery plan](#build-1-delivery)
defines the earliest handoff. The three epics below describe the complete
increment across all five builds.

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

Keep the room source under a proposed `playtests/commitment/` at the
repository root, outside the exported `game/` tree. Stage it into a
temporary Godot project alongside the real actors and shared calculations
for local runs, tests and playtest exports. The ordinary presets pack all
resources. Keeping the dependency one-way prevents a normal export from
including the room, even if the playtest entry point is never selected.
Permit no Oracle link, network admission or campaign writes.

- **Input and view.** The action menu, touch controls, keyboard and test
  pilot submit the same local `Chart` with actor, window, revision, ordered
  actions, aim, effort, section condition and reservations. No input sends
  resolved time, damage, success or hidden actor references.
- **Authority.** A room coordinator owns acceptance, the immutable roster
  for this attempt, pending phases, readiness, stance, strain and draw keys.
  Reuse `TimelineClock` timing primitives. Keep the ordinary
  `TurnBasedCombat` queue inactive in this room. Never advance both clocks.
- **Rules.** Start with existing read-only calculations. Extract additional
  reads from `VerbController`, `StrikeSwing`, `Clash` and payment code when
  a build first needs them, under characterization tests. The ordinary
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

Deliver five cumulative builds from one Godot room. Each adds a question
the operator can answer by playing. Keep the last working package so a
new behavior can be compared with the previous one. The complete design
and automated acceptance above remain the finish line. Apply each relevant
invariant from the first build that uses it.

### Build 1 — Can I draw my attack?

Start with all four grunts visible, stationary and in reach. Draw an
ordered **attack sequence** from a fixed position. Movement comes next.
Use the clean-contact control described below so a missed draw cannot
obscure the timing comparison. Play the starter and specialist, change
order, commit once and retry immediately. Hand this build over as soon as
the [first package checks](#first-package-checks) pass.

**Watch for** whether placement is felt in the sequence itself. A player
who sees a larger number but still feels like they're pressing Strike
four times has identified an input or playback problem worth fixing now.

### Build 2 — Can my plan go wrong?

Move D to the approach. Restore the arrival, late intercept and reciprocal
impact cases. Add dotted steps, moving targets, place aim, the normal
enemy reaction draw, collision, the reached-position condition and recovery
across windows. Try the blocked route with and without the condition.
Reproduce the Build 1 control under its original settings.

**Watch for** whether the player can explain why a swing cut air and
change the next plan deliberately. Compare the starter and specialist
on earlier arrival before another whole action fits.

### Build 3 — Can I become a counterfighter?

Add scheduled and repeating defenses, priority, openings, the charging pack,
the opponent who waits and the mastery comparison. Include contested passage
and the scripted companion obstructing a blow. Replay simultaneous threats
and two counterfighters. No recursive response at a frozen instant.

**Watch for** whether standing still feels like a decision and whether
the player changes tactics when the opponent refuses the invitation.

### Build 4 — Can I push beyond my limits?

Add individual and whole-chart effort, strain, overshoot, deflection,
stumble and recovery debt. Show what happens after the final kill. Try
the same route at both effort levels and compare the next available action.
This completes the combat scope of ledger decision 14.

**Watch for** whether the fifth strike is tempting, whether the player
can explain its cost and whether the consequences invite another attempt.

### Build 5 — Is it still fun?

Complete the matched builds, perception-limited pilots, hidden-information
comparisons, replay matrix, touch parity and human review. Include quick
travel, chart reuse, the isolated grunt and unfamiliar arrangements. Bring
forward the earlier traces, name incompatible settings and repeat the
controls. Run the complete ordinary-game regression and export checks.

**Watch for** voluntary retries, meaningful specialization and solo pace.
Preserve unexpected winning strategies. Ask the operator whether the
experience warrants production integration.

## Build 1 delivery

### Critical path

The goal is the first private, playable **Windows x64** package. The
December 31 playtest used that client. A local Godot run is the earliest
preview on the development machine. The Windows player should need only
to extract the ZIP and double-click the executable. No editor, account,
server, console arguments, campaign or saved character.

1. **Clear the gate.** Obtain explicit execution authorization and operator
   merge of the bounded D-TURN exception below before changing behavior.
   Refresh main. Preserve the design branch's documentation and main's
   intervening fixes. Start from a clean integration worktree. Establish
   the current ordinary behavior and the release isolation boundary.
2. **Agree on one example.** The integration owner supplies the two
   snapshots, one valid and one invalid chart, expected public marks and
   an ordered result for each valid case. Pin field names and edge semantics
   in executable examples. A hand-authored UI sample is development input
   only. The package must resolve actual player choices.
3. **Work concurrently.** Start the three owners below against that
   example. While they work, the integration owner prepares the isolated
   launcher, validates template availability and proves an empty room
   can be packaged. Start integration on the first single strike.
4. **Close the loop.** Replace sample presentation with the resolver's
   witnessed trace. Verify one strike, then a reordered sequence, then
   both profiles and retry. Stamp one clean commit. Test and package
   that exact tree. Any change after verification invalidates its package.
5. **Hand over immediately.** Provide the local artifact and smoke status
   in the session. If the player is on a different machine, use an
   authorized transfer location. Confirm the transfer route during setup,
   before the work splits. Prefer a direct session attachment if supported.
   Otherwise use an operator-approved shared folder and verify the copied
   digest. A build-host path alone doesn't establish delivery. Keep the
   playtest private. No release tag or public upload. Collect the first
   impression before explaining the timings.

The first playable depends on the shared example, the longest of the
parallel tasks, integration and package verification. Avoid a separate
merge queue for each component. There is no measured completion time yet.
Record elapsed time to first launch and to first player feedback.

### One worktree and four owners

One coordinator and three implementation agents share one integrated
change. These are proposed ownership boundaries under the playtest root.

- **Coordinator — entry scene, shared types, fixture, integration and
  packaging.** Own all shared files, staging, project settings, test
  invocation and the final diff. Resolve interface changes centrally.
- **Simulation — rules and their tests.** Consume the snapshot and chart.
  Produce timing marks, commitments, contacts and next state. Reuse
  `VerbParams`, `TimelineClock.BASE_INTERVAL_TICKS` and
  `StrikeSwing.opposition_multiplier`. Keep gameplay time in the resolver.
- **Input — editor and its tests.** Own target selection, sequence
  editing, undo, clear, profile selection, commit and retry. Display the
  resolver's public preview. Never infer damage, affordability or timing.
- **Presentation — room and its tests.** Own stationary actor views, aim
  lines, numbered impacts, pending/landed feedback and replay animation.
  Play the supplied public trace at any pace. Never apply damage.

For Build 1 use this integrated session for tightly coupled work. Keep
the plan, review, CI and PR together. Use cw for independently reviewable
work in separate worktrees once authorized, particularly later arrangements,
evaluation and packaging changes with disjoint ownership. One swing can
hold a coupled change. Never enqueue its children alongside it. If an
epic branch is used, verify its protection and diff ceiling and set its
existing remote base on every child. Do not depend on an epic branch
to launch the first local room.

The observed isekai lane and client ceilings were both four on 1 January.
That is a limit on cw rows, not a guarantee of four free workers or a
reason to duplicate in-session work. Recheck at dispatch. Keep shared
controllers and schemas under a single owner. A build handoff can precede
the implementation PR's merge. All required reviews and checks still apply
to merging. Continue independent authorized work during feedback and hold
changes that depend on the answer.

### Smallest real exchange

- **Setup.** Use four distinct reachable positions around the player.
  Read real actor extents, strike reach, base cost, power and opposition.
  Start each reference grunt at 10 HP against a neutral 12-power strike.
  Pin starting Body sufficient for four ordinary costs. Copy the same
  neutral snapshot for the specialist, changing only placed Dexterity
  and Strength. No theatrical debug maxima.
- **Control.** All four hold position for this timing exercise. Suppress
  enemy reaction draws and incoming attacks explicitly in this fixture.
  Label it “Practice”. No fake hits, scripted deaths or hard-coded attack
  counts. A reference hit uses shared damage math. Other fixture modes
  later restore enemy responses. This sample tests authorship and cadence,
  and says little about risk, survival or full combat enjoyment.
- **Input.** Start on the starter. Click visible targets to append attacks.
  Draw numbered lines in order. Undo the last selection or clear and
  redraw. In the proposed desktop controls, left-click appends, Backspace
  undoes, Enter commits and R retries after playback. Right-click an
  enemy for a quick strike only when the chart is empty. Show equivalent
  named buttons and keep the profile switch visible. Commit locks the
  chart through playback. A short chart spends the whole window. Offer another window
  for survivors. Retry resets the entire snapshot. Switching profile
  starts a fresh attempt and keeps the layout and seed.
- **Resolution.** Use the common local chart and integer phase model.
  The two profiles use the timing anchors above. Both divide the window
  exactly. An extra strike would start at or after the boundary. Mark
  that entry outside the window and require editing before commit.
  Build 2 exercises actual carry. Each started strike pays once. Repeating
  a defeated target produces a paid empty swing. Never substitute a living
  neighbor.
- **Expected example.** At the proposed 1,400 ticks, selecting B then A
  as the starter produces impacts at 280 and 980. C and D remain. Selecting
  B, A, D, C as the specialist produces 140, 490, 840 and 1,190. Both
  finish recovery at 1,400. Selecting B twice leaves A untouched on the
  second swing. These are fixture assertions, never balance promises.

### Package from a clean commit

Use a single proposed local helper, `scripts/build-commitment.sh`, for
staging, preview, verification and packaging. The following commands are
its intended interface after implementation. They do not exist yet.

```sh
./scripts/build-commitment.sh preview
./scripts/build-commitment.sh verify
./scripts/build-commitment.sh windows
```

- Stage tracked `game/` files and the playtest directory from the same
  revision into a fresh temporary project. Keep the tracked class cache
  and runtime contract payload. Import after adding the room. Exclude
  unrelated worktree files, credentials and user data. Preview may use
  the working copy during integration. Packaging requires a clean pinned
  source tree and passing checks for that revision.
- In the staged copy only, set a separate application name and user-data
  directory and set `run/main_scene` to the room. Retain required catalogs,
  inputs, theme and resources. Bypass `main.tscn` and `GameBootstrap`.
  Keep OracleLink unconfigured. Reject network or Oracle launch arguments.
  No campaign scenes, menu detours or loading a prior save.
- Use Godot 4.7.2 stable. Preflight the matching official Windows x64
  debug template before integration. The ordinary release workflow caches
  release templates only. Provision the matching debug template separately
  when authorized. On this survey host Godot was installed and the default
  template directory was empty. A missing template blocks Windows packaging
  only. Continue preview and verification meanwhile.
- Import with `godot --headless --path "$stage" --import`. Launch the local
  preview with `godot --path "$stage"`. Use the staged Windows Desktop
  preset with its embedded pack and a fresh absolute output path via
  `godot --headless --path "$stage" --export-debug "Windows Desktop" "$exe"`.
  Do not invoke the normal desktop pair or change the release workflow.
- Produce `builds/commitment/b1-<short-sha>/commitment-b1-windows-x64.zip`
  with `Commitment.exe`, required companion files, licenses matching
  `scripts/build-desktop.sh` and a short controls/readme file. Include
  the commit, Godot version, fixture revision and seed. Record ZIP SHA-256
  beside it. Keep this unsigned development build separate from ordinary
  exports. Retain the prior verified ZIP until the next handoff succeeds.

### First package checks

- From a clean stage, import and run the room's focused gdUnit suites in
  the foreground with a timeout and `--ignoreHeadlessMode`. Explicitly
  select the staged suites and assert a nonzero expected case count.
  The normal test script enumerates tracked `game/tests/` files and
  cannot discover external room suites. Add the staged verification to
  game CI as part of integration. Keep ordinary regression coverage.
- Assert the example timings, actual damage and costs, target order,
  repeated victim, no input during resolution, wrong revision, idle
  invariance, restart and deterministic final state at two playback rates.
  Compare the resolver output with the public trace used by playback.
- Launch the staged project with a display. Exercise selection, editing,
  commit, retry and profile switch through the actual controls. Check
  readable order, visible contact and no overlapping UI. Assert no
  listener, Oracle connection, campaign write or submitted Event.
- Confirm no playtest paths, settings or dependencies in the ordinary
  project or its export. Inspect the fresh ZIP and validate its digest.
  Check the packaged executable on Windows when available. Record host
  smoke, archive checks and Windows launch separately. If Windows is
  unavailable here, deliver the candidate clearly marked Windows launch
  unverified and ask for a first-launch check. Never infer it from export
  success. Resolve startup failures before interpreting feedback.
- Ask the player to show the sequence they wanted to try next. If
  drawing the sequence is tedious, fix that before adding complexity.
  If it feels good, keep that control available while introducing the
  moving fourth grunt.

### Rollback

Remove the playtest staging entry and room source. Restore the previous
verified package for comparison. Keep shared extractions only with
demonstrated ordinary parity. Revert an extraction if parity fails.
Retire the exception through operator review if the room is abandoned.
No database, skill, floor, network or production replay changes to unwind.

## Resolved decisions

These are the proposed confines of the playtest. The following paragraph
is draft wording for an operator-approved exception under D-TURN. It has
no effect on the standing contract until merged there.

- **D-TURN — Development room exception.** In the isolated, offline Commitment Window room only, the authority may accept one chart per participant for a shared fixed span, resolve phases together on integer ticks and carry outstanding work across boundaries. Charting has no idle timeout. Actor capabilities and effort may alter motion durations. The room uses explicit person or place targeting, prepared responses and elapsed readiness. A labeled practice control may hold enemies still and omit incoming attacks and D-CLASH draws. Only a separate playtest project may package the room. Ordinary launches keep their existing turn rules. The room cannot award progression, join a run, send Events or enter a release build.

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

Reserved for separately authorized buildout. Playable builds are feedback
checkpoints. They imply no fixed number of tickets, PRs or milestones.
This draft is intentionally incomplete for sprint parsing.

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
- `game/project.godot:12–15,39–51` — normal main scene, catalogs and autoloads.
- `game/net/game_bootstrap.gd:4–8,473–479` — normal launch owns networking.
- `game/net/oracle_link.gd:215–237,457–465` — offline configuration and inert polling.
- `game/export_presets.cfg:37–61` — Windows x86_64, embedded pack and all-resource export.
- `scripts/build-desktop.sh:16–24` — normal desktop pair and license bundle.
- `scripts/export-godot.sh:19–31` — ordinary project and release export.
- `.github/workflows/release.yml:43–66` — cached desktop templates and normal release job.
- `docs/playtests/2026-12-24-1291-point-pool.md:934–945` — previous Windows client.
- `game/tools/bot/full_run_targets.gd:12–53` — unrestricted actor search.
- `game/tools/bot/full_run_pace.gd:10–48` — completed fights and missing misses.
- `game/tests/test_timeline_clock.gd:215–267` — schedule and grouping tests.
- `game/tests/test_turn_idle_bound.gd:145–169` — solo protection and cancelled tell.
- `game/tests/clash_support.gd:9–42` — seeded clash fixtures.
- `scripts/game-tests.sh:33–52` — tracked suite discovery and explicit selections.
- `oracle/isekai_oracle/contract/link_placed.py:28–48` — six placement keys and ceiling.
- `oracle/isekai_oracle/domain/placed.py:64–100` — balance and additive layer.
- `scripts/gameplay-test.sh:185–205,229–276` — selected replay signatures.
- `.github/workflows/ci.yml:154–194,259–306` — game, loop and fixture parity.

## Handoff Brief

**Authored:** 2027-01-01 at 255d77f1

**Exit:** 1 sprint block. Hybrid delivery proposed within that exit.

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

### Windows resumption

Fetch both branches and record their tips. Read this RFC and the roadmap
from `origin/design/descent-vision`. Check the standing decisions and
project configuration against fresh `origin/main`. Use a separate worktree
based on main for authorized changes. Verify the approved D-TURN amendment
is on main before starting behavior work.

For the first local play on Windows, locate the native Godot 4.7.2 stable
executable. Once the isolated stage exists, use PowerShell with absolute
paths in `$godot` and `$stage`. Wait for a successful import before launch.

```powershell
& $godot --headless --path $stage --import | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Room import failed" }
& $godot --path $stage
```

Confirm the room opens directly and retry works. Give the player controls
and a way to relaunch while package verification continues. Record feedback
against the preview revision. Verify the exported executable separately.

### Orchestrator brief

- **Drives:** review the revised delivery plan. After separate authorization,
  scope the first breakdown to Build 1, including the architecture prerequisite.
  Coordinate the room in one worktree. Use cw for independent changes.
- **Gates:** no filing, dispatch, experiment or implementation now.
  Architecture changes require operator approval and operator merge.
  No agent may arm or merge that PR. Human playtesting judges enjoyment.
- **Terminal state:** first handoff is a verified playtest package with
  target-platform smoke status and a request for feedback. Completion of
  RFC 0022 requires all five builds' evidence, unchanged ordinary play
  and an operator verdict on the experience.

## Issues

Issues: #1343–#1352 under [milestone v0.19.0](https://github.com/mattwwarren/isekai/milestone/20).

- Epics I–III are #1343, #1344 and #1345.
- Sprint 2 covers A1 #1346 and A2 #1347.
- Sprint 3 covers B1 #1348 and B2 #1349.
- Sprint 4 covers C1 #1350.
- Sprint 5 covers D1 #1351 and D2 #1352.

The draft above predates filing. The operator merged the D-TURN amendment
in #1342 and played Build 1. Start with the long wave in #1346. Pause for
player feedback before moving on to each subsequent build.
