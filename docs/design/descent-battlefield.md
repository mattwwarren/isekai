# The Descent — battlefield and enemy awareness

[Design discussion 3 of 6](the-descent.md) · 1 January 2027 · Agreed direction

You hit the door shoulder first. It holds. On the other side, a guard
reaches for the handle. That might be exactly what you wanted.

## One door, three outcomes

```text
     ┌──────────────────────────┐
     │                  P →     ├── Alarm
     │                          │
     │       G ↑                │
     │                          │
     └───────╫──────────────────┘
             ·
             ·
            You
```

We can see the whole room on paper. The player sees a closed wooden door.
Behind it a heavy guard faces away. A patrol is heading toward an alarm.
Assume the door is unlocked and two clean hits will fell the guard. Hold
training, familiarity, Wisdom and equipment constant. Compare a starter with
the floor-five player who placed **20 Dexterity and 1 Strength**.

**Listen and enter quietly.** You hear breathing close by and footsteps
receding. You suspect someone stayed behind. Listening longer might tell you
when the patrol turns, at the cost of letting it get there. The guard can
hear your approach under the same rules. If you ease the latch and close
unheard, the starter might land one blow before the guard turns. The faster
fighter might land both and reach the patrol. Both can misread the sounds.

**Run through.** To isolate strike cadence, suppose both fighters get through
at 30, in reach and ready to swing. Use the [combat example](descent-combat.md)
of a 100-unit window. These times illustrate order only.

```text
 20   Guard hears running. Someone is coming.
 30   Door gives way. Patrol hears a crash and starts to investigate.
 40   Specialist's first impact. Guard recognizes the threat.
 50   Starter's first impact in the alternate run.
 65   Specialist's second impact.
 75   Guard's shield could be in place if still standing.
100   Starter's second impact if the swing continues.
```

The specialist earned two chances to hit before the shield came up.
An experienced sentry who recognized the run-up at 20 might already have
braced. A patrol that heard only a crash still has to discover its cause.
Keep the chart's estimates separate from what each witness actually perceived.

**The door holds.** A cracked frame, an injured shoulder and a guard coming
to investigate can all follow the same impact. A planned step through the
door fails and spends time. A condition on reaching the room can skip the
attacks beyond it. A player who meant to draw the guard out could instead
reserve a strike for the door opening. Someone who improvises on seeing the
handle turn needs an earned interrupt and enough time to act. The guard can
stand aside, call for help or prepare a response too.

## One continuous battlefield

Planning takes no world time. Moving, listening and waiting advance the
same clock through exploration, ambush, pursuit and escape. Patrols move
outside fights. Chart a sequence in an empty room or walk past a fight.
On floors 0–10 every hostile still has to die or become non-hostile to clear
the floor. Sneaking past buys position and time to negotiate.

Holding a direction submits successive ordinary commitments. A significant
perceived change stops the next automatic commitment. Spotting an arrowhead
halfway through a step leaves the current commitment in force. A prepared
response or an earned intervention can still save you. An undetected archer
mustn't reveal itself by stopping your walk.

Keep ordinary travel quick. Cautious travel can combine Sneak, closer attention
and time reserved for defense. Hurrying accepts more exposure. Each uses the
same rules as a sequence drawn by hand.

## What you can know

Conspicuous cues arrive passively. Deliberate listening separates sounds.
Practice makes details you once stopped for apparent in passing. A veteran
sentry can hear your approach while occupied. Silence proves little.

Focus **Observe** to trade breadth for detail. Study a room for routes and
hazards, a group for leadership and coordination, an individual for attention,
condition and likely reactions, or a particular hinge, wound or sound. Keep
basic tells readable to beginners. Wisdom helps notice danger, Intelligence
helps reason about it and familiarity helps recognize a pattern.

Redrawing a route updates predictions using only what the character knows.
Show where a known patrol might intercept a sprint or hear a hurried step.
Distinguish observed facts from estimates. Changing the route must never
probe for a hidden listener, a private decision or a future random result.
Let the player make a better guess than the character.

## Moving quietly and moving too fast to answer

**Sneak** is a toggle and an ability trained through use and achievement.
Players cannot place points in it. Default to quiet execution across the
sequence. Push an individual movement for speed and accept more noise, or
make noise deliberately. Estimate how loudly you expect to move. Whether
anyone hears depends on the listener and surroundings. With practice, a
sprint can become as quiet as a beginner's walk.

**Surprise** is possible throughout a fight. A defender can hear a threat,
recognize it and still be unable to answer that particular strike. A shield
already covering the doorway matters even if its bearer missed the approach.
Start with simple directional facing. A body can turn instantly when it gets
an opportunity to turn. It cannot automatically track every passing step.
A speed specialist can keep circling an outclassed opponent. A veteran might
back into a corner, sweep a wide arc or bait the next pass. Independent gaze,
facing and movement are a longer-term direction.

## How a warning spreads

Suppose the guard falls without a word. The patrol hears armor hit stone.
It turns, sees a stranger over a body and starts shouting. Each meaningful
fragment takes time and reaches only those who can perceive it.

- Cut the warning short at a gasp and a listener might investigate the crash.
- After “Intruder!” a listener knows the warning, and might recognize the
  speaker and infer their post.
- After “West door!” the listener has a location. Stopping the messenger
  now can still prevent a description or a wider alarm.

Interruption is evidence in itself. A trained squad might convey a maneuver
in one whistle. A player can learn that signal. Distance, walls, doors and
competing noise affect hearing. Relays can reach the whole floor. One guard
may hear the words, another only shouting and a third see a companion draw
a weapon. Sharing a clock entry or encounter grants no shared knowledge.

Ordinary creatures remember relevant evidence and weigh plausible responses
according to training, temperament, condition and obligations. Some can plan
several moves ahead. A sentry may stay at the stairs while a commander sends
two guards around opposite sides. A wolf might follow scent. Keep reasoning
within individual and species capabilities, local to the simulation, with
no model call during resolution.

After losing sight of you, search from the last known place and time.
Uncertainty grows. Enemies can guess wrong, be deceived or learn a habitual
escape route. They can remember an intruder while being surprised again.

## What breaks

Doors are the first step toward destructible environments. Begin with doors,
bodies and existing solid obstacles. Keep walls intact. Consider material,
construction, condition, opening direction, fastenings and resistance. A
barred door might yield to a charge, sustained force or a precise attack
on a compromised hinge. Listening, locking, barricading and knocking can
change who approaches and from which side.

Meaningful damage persists. The frame splinters, a hinge bends, the next
impact tears it loose. Repeated taps on iron may accomplish nothing. Speed
and a run-up generate momentum. Strength and technique help transfer and
control it. Constitution helps the fighter survive the result.

A door can hit a guard who knocks another body into a wall. Follow the
consequences until resistance, deformation and displacement dissipate the
force. Preserve noise, collateral harm and lost footing. Resolve consequential
contacts on the shared clock. General structural collapse and destructible
floors belong to later exploration.

## What needs reconciliation with the game

At main `6ae1697b`, [combat entry](../../game/combat/turn_based_combat.gd)
uses targeted reach and [enemy movement](../../game/actors/enemy_square.gd)
pauses under turn control. D-TURN and D-CLOCK need a way to advance patrols
without exposing hidden enemies. Define how recovery, fight accounting and
once-per-fight abilities work across pursuit and escape (D-MANA, D-BODYFILL,
D-BIGBLOW). Repeatedly ducking around a corner shouldn't reset a fight.

[Notice and reactions](../../game/combat/clash.gd) use distance scaled by
the striker's perception multiplier (D-NOTICE, D-REACT). Reconcile that check
with evidence, facing and readiness. Preserve individual resolution under
D-GROUP and D-ENCOUNTER. Revisit private [observation](../../game/actors/attention_line.gd)
alongside shared clash feedback (D-READOUT). Keep the fixed verbs in view
when mapping door interactions (D-VERBS), walkable routes under D-FLOOR
and the [floor clear](../../game/scenes/arena.gd) under D-SOCIAL.

Next discuss [Instinct, magic and skill development](the-descent.md#next-discussion).
