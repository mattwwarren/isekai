# The Descent — one room, one clock

[Design discussion 1 of 6](the-descent.md) · 31 December 2026 · Agreed direction

The player draws a sequence on the battlefield. Speed changes what fits.
Experience changes what the player can trust. One bad read can spoil an
extraordinary plan. These are design decisions for exploration. The
[architecture](../../ARCHITECTURE.md) still governs the game.

## Same room, two plans

Three grunts are in reach. A fourth is approaching from the east. The player
expects D to arrive at 60, commit to an attack at 75 and hit at 85.

```text
        B
        |
    A — you — C      D ←
```

Use 100 units for one window on paper. A starter's strike takes 50, hitting
20 after it begins. The floor-five specialist's takes 25, hitting after 10.
All numbers illustrate ordering. Assume enough resources and one clean hit
per grunt. This is a capacity comparison, not a prediction of four kills.

- **Starter.** Strike A at 20, recover by 50. Reserve the second half for
  “dodge left if D attacks.” Shift weight by 55. D arrives at 60. The tell at
  75 triggers movement. Evade by 85 and recover by 95. Three grunts remain.
  Choosing a second strike instead risks taking D's blow.
- **20 Dexterity, 1 Strength placed by floor five.** Chart A, B, D, C. Impacts
  at 10, 35, 60 and 85. Aim the third strike at D's expected arrival square.
  D arrives just as the strike reaches it. If all four land cleanly, finish
  recovery at 100 in an empty room. Choose C third and D can trade a lethal
  blow with you at 85. If D arrives late, the third swing cuts air.

One decision to commit in either case. A multi-attack belongs to the player
who chose the order. The route itself should explain the value of speed.
Keep an ordinary step or attack quick to enter.

A point can matter before another strike fits. At 25 per step, three steps
reach a doorway at 75. At 23 they reach it at 69, beating a rival due at 72.
Preview the change on the path when placing points. Compare the same room
against an equal investment elsewhere, holding equipment, training, natural
growth and pilot policy constant. Swap policies separately. Record attempts,
hits, kills, distance, recovery and planning burden. Ask the human player what
changed, why a route broke and whether they want another room. The
[original trials](../playtests/2026-12-24-1291-point-pool.md#operator-playtest)
didn't isolate this build. Also test a stationary counterfighter against a
charging pack and against an archer who won't oblige.

## Chart, commit, resolve

- **Chart.** Think without advancing world time. Trace discrete steps. Each
  dot is a step, with independently tunable movement and strike timings.
  Select a person for ordinary targeting or a place to intercept movement.
  Tracking is limited by perception, reach and the ability to adjust. A
  target choice grants no extra step or substitute victim. A companion in
  the swing can obstruct it or be hurt if you cannot pull the blow. A
  place stays fixed even if the expected victim moves.
- **Commit.** Everyone plans privately over the same fixed span. Share intentions
  by choice. Waiting advances the world. Unused time never buys an earlier
  decision. Speed changes capacity within the window. Animation speed changes
  nothing about outcomes.
- **Act.** Separate wind-up, impact and recovery. A fighter can hit first and
  still be the last ready to act again. Any phase can cross the boundary.
  Starting a 25-unit strike at 80 with impact at 90 leaves five units of
  recovery committed next window. Even an impact several windows away stays
  committed. A new planning opportunity alone never cancels it.
- **Resolve once.** Establish positions for arrivals at the same instant,
  evaluate compatible impacts together, then apply consequences. Two fighters
  can down each other. Two allies can both hit the same grunt. A companion
  who got there earlier can leave you swinging at nothing. Witnesses may
  perceive or understand very different parts of the same event.
- **Contest space deliberately.** Ordinary arrivals competing for the same
  empty space both stop and spend their steps. Simply walking into someone
  cannot displace them. A charge or brace can contest passage through force,
  direction, momentum and footing. Anyone can try a physically plausible
  pass through occupied space. A gap, a distracted guard and a practiced
  sidestep can make the difference. Forced-movement contests still need rules.

## What survives a broken plan

```text
Strike A → step through A's position ◆ strike B → advance ◆ reserve dodge left
```

Suppose A counters and stays put. The step costs time and fails. A stumble
can delay the attempt as well. A companion kills B while you recover.
A breakpoint at ◆ saying “continue only if I reached that position” drops
the middle sequence. The independent dodge can still happen if you're free
and physically able. Without the condition, an impossible action fails at
its turn. A miss still takes the swing and recovery. Displacement changes
where later actions start. Incapacitation ends the sequence.

**Sequential actions** follow what precedes them. Delay one and the rest
shift later. Skip a section and the next valid sequential action can start
sooner. **Scheduled actions** stay anchored to an instant or span. Dropping
a section can leave a gap before them. No free redraw or refund. A late
fighter can miss a scheduled defense.

Beginners get simple conditions such as target down, position reached or time
remaining. Keep these short enough to avoid programming a decision tree.
Protect a scheduled dodge by making the preceding strike conditional on
finishing in time. An inexperienced fighter can misjudge that test. Once
committed, the swing still needs an earned intervention to cancel. More
complex contingencies grow through practice. Instinct can suggest a condition.
Only the player chooses whether to use it.

## Preparation, recovery and intervention

**Preparation** spends time in advance. A beginner chooses when, what and
which way to defend. Readiness can pay the wind-up while the fighter remains
committed. A reservation from 75 to 100 could spend five getting ready,
trigger at 95, move for ten and recover for ten, tying up the next window
until 115. Recognition at 95 may already be too late to evade. An unused
reservation consumes its time without charging for an unperformed dodge.
Maintaining a stance may itself take effort. Practice can broaden the moments
when a defense is possible or combine defense and offense in one motion.

During a prepared stance, repeat the chosen response while there is time
to initiate it, the fighter is ready and the cost can be met. If two
attacks compete for one response, default to the first recognized threat.
The player may set a priority. Instinct can suggest one. A priority can
only use evidence the fighter has.

**Recovery** happens automatically. Its form depends on what actually
happened. A clean follow-through, a miss, a deflection and a knockdown demand
different work. Keep recovery timing and the cost of active recovery separately
tunable from action capacity. Prefer physical readiness, resource limits,
magical stabilization and partner readiness to generic cooldowns. Retain
explicit cooldowns where the technique warrants them. Inserting cheap actions
shouldn't erase a real constraint.

An expert can redirect a much stronger opponent's two-handed axe with a
well-timed lateral strike. During the lift they might upset the stance.
During the downswing they can exploit momentum. After a miss they can deny
recovery. Bracing, experience and anticipation change those odds. Model
direction and commitment without simulating every joint.

**An opportunity** arises when the falling axe is about to hit stone.
A novice may simply stumble. A practiced wielder might turn with the swing.
An expert familiar with that weapon and its earth affinity might release a
shockwave on impact. The trait alone doesn't confer control. Check physical
capacity, perception, familiarity, proficiency, resources, traits and magic.
An accidental discovery can precede deliberate use.

Only an earned ability grants a conscious pause. Offer a very short list of
consequential, feasible choices, including natural recovery. Keep time costs,
risk and consequences. Companions and opponents can interrupt one another.
A foe might bait the habitual shockwave while an ally prepares to disrupt it.
With practice the player may authorize familiar responses to run automatically,
keep costly ones manual or ignore others. Automation inherits the character's
blind spots. It never acquires hidden information or overrides the player's
instructions.

[Multiplayer and intervention](descent-multiplayer.md) follows competing
interrupts through a shared pause and separates deliberation from absence.
Measure prompt frequency. A master should still enjoy ordinary rooms.

## What needs reconciliation with the game

At main `6ae1697b`, [TimelineClock](../../game/combat/timeline_clock.gd)
and [TurnBasedCombat](../../game/combat/turn_based_combat.gd) schedule bodies
by speed and prepare attacks before a player's next decision. D-TURN,
D-CLOCK, D-SPEED and D-ORDER would need a shared planning boundary and
interleaved phases. Keep authority, replayability and D-PACE. D-TEMPO in
[RFC 0005](../rfcs/0005-the-gap-the-clock-and-the-descent.md) remains a proposal.

Before implementation, decide what advances cooldowns, effects, motifs, openings,
body refill and reaction limits when one commitment contains several actions
(D-COOLDOWN, D-TICKS, D-WALL, D-OPENING, D-BODYFILL). Keep chosen preparation
distinct from the existing drawn reaction, which fires no skills. Revisit
D-WINDOW, D-REACT and D-LADDER before translating lost actions into time.
Durations, rounding, costs and resource curves remain open.

Next read [Attributes and progression](descent-progression.md).
