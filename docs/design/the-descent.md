# The Descent — what a turn can become

Design vision · 1 January 2027 · Discovery and all six discussions complete

> By floor five, a player who put twenty points into dexterity should be able to
> draw a turn that a player who put twenty into strength couldn't execute.

Picture a room full of grunts. One player traces a dotted path through the pack,
chooses the order of the strikes and finishes beside the far door. Another walks
to the middle and waits. Each incoming blow gives that fighter a chance to turn
it against the attacker. At mastery, either player can clear the room in one
sequence. A companion at the door might only see where the first fighter landed.

Both players made a plan. Both could have died getting it wrong.

## Reading order

1. [Combat timeline and action economy](descent-combat.md) records the shared
   window, what survives a broken plan and when someone can intervene.
2. [Attributes and progression](descent-progression.md) records seven attributes,
   four resources and how an ambitious mistake becomes a practiced technique.
3. [Battlefield and enemy awareness](descent-battlefield.md) follows a guard,
   a patrol and a player through the same breach on one continuous clock.
4. [Instinct, magic and skill development](descent-instinct.md) follows an
   extraordinary stride from first sensation to a technique you can repeat.
5. [Multiplayer and intervention](descent-multiplayer.md) follows two
   companions through a failed breach and back to the village.
6. [Bot evaluation and human playtesting](descent-evaluation.md) asks what
   the fighter can do, what the player enjoys and what they dream of trying next.

The six discussions settled conceptual direction. Their notes refine the
discovery examples below. Benchmarks are hypotheses to test.
[ARCHITECTURE.md](../../ARCHITECTURE.md) remains the contract. Implementation,
tuning, changes to standing decisions and release scope require separate work.

## What to protect

The [point-pool playtest](../playtests/2026-12-24-1291-point-pool.md#operator-playtest)
ended with a player who made it from floor zero to ten in one descent and
wanted to keep going. By five they had placed 20 points in dexterity and one
in strength. They wanted to become a fast attacker and couldn't tell if the
investment was getting them there. One run tells us what the player missed.
It cannot establish which build wins most often.

Keep that appetite for another room. The village needs help and its most
capable remaining member has stepped up. A capable amateur can kill an ordinary
grunt with one clean strike and keep walking. Let danger accumulate through
position, numbers, enemy combinations and bad commitments. Routine fights
shouldn't require a breather, equipment or a companion healer.

The opening also felt crowded with special enemies. Floor zero had one heavy,
one rare and fifteen grunts, each grunt with a point spent. Ask separately how
often an unusual move happens, how loudly it announces itself and how many
high-ranking enemies are present. Keep the [point pool](../rfcs/0021-the-point-pool.md)
and its playtest tuning intact while exploring this.

## One room, one clock

**Chart.** The world advances with decisions, including deliberate waits.
Patrols can move outside combat. Taking time to think costs no game time.
Start planning before anyone notices you. Draw a dotted route on the room,
place actions and targets along it, and see where known enemy actions intersect
it. Leave room for a quick ordinary move. Having more options shouldn't make
a familiar corridor slower to cross.

**Commit.** Everyone plans over the same fixed span of world time. Speed
determines how much a body can fit into it. Planning four strikes means choosing
how to spend that time, including where to stand afterward. A short plan still
commits the whole window. A high-speed character can act many times while
another moves once. Learned techniques can reward preparing a sequence or
maintaining momentum.

**Resolve.** Actions interleave on the shared clock. A patrol can reach you
halfway through your route. A companion can beat you to the target. A beginner
owns the consequences. No automatic retarget, refunded time or free chance to
redraw the plan when it goes wrong.

**React.** Idling spends the remaining time. Reserving time for a prepared
response gives it a purpose. A beginner might specify “dodge left if attacked”.
Later, a duelist might redirect a committed strike, or a protector might spend
reserved time intercepting a blow meant for someone else. Ordinary prepared
responses execute as charted. Rare, earned opportunities for conscious
intervention pause the shared timeline. Only a character who can perceive and
reach the event can meaningfully intervene.

**A broken plan.** Dash, strike a grunt, move through its square, shock the
heavy, then dodge. The grunt counters and stays put. The blocked step spends
time. A breakpoint can skip the attack on the heavy. The independently
scheduled dodge still depends on readiness. See [what survives a broken
plan](descent-combat.md#what-survives-a-broken-plan).

### Starting benchmarks

- Start with roughly two basic actions per window. Try two strikes from
  reach, a short approach and a strike, or a strike and a dodge.
- By floor five, try roughly twice that capacity from specialization alone.
  Four comparable strikes in the same window would make speed visible.
  Count executable attempts separately from hits and kills.
- Recreate the 20 dexterity, 1 strength run. Compare against an equal budget
  spent elsewhere. Isolate natural growth, learned techniques and equipment
  before attributing the difference to dexterity.
- Also test the stationary counterfighter. Early defense consumes reserved
  time. Mastery can combine defense and offense in one motion, exploit an
  attacker's momentum or redirect several blows. A passive opponent or distant
  archer changes that matchup. Bound reaction chains so the clock advances.

The illustrative 100-unit window, 25-unit step and 50-unit strike were
conversation aids. Duration, reach, rounding, action costs, starting resources
and every conversion from points to time remain open. In particular, doubling
the number of clean strikes is a poor victory if drawing them takes so long
that the player no longer wants another room.

## How a build becomes personal

These avenues answer different questions about the same action.

- **Attributes** determine raw capacity. Keep each point worthwhile. Allow
  extreme specialization to trivialize some encounters and leave real weaknesses.
- **Proficiency** improves execution through meaningful use. Failure still
  teaches. Repeating a harmless action against one safe target should be a
  poor substitute for practice under pressure.
- **Familiarity** comes from experience with a creature, situation or companion.
  Knowing wolves gives you a head start against another wolf.
- **Instinct** suggests actions, sequences and eventually whole turns.
  Capabilities constrain what's possible. Past behavior drives what comes to
  mind. Outcomes refine when an instinct surfaces. A reckless fighter can
  become exceptionally good at reckless charges. The player can accept, edit
  or ignore every suggestion. The game never quietly corrects their judgment.
- **Mastery** gives everyone who practices a capability a path to new ways of
  using it. Combining actions or recovering during a sequence can change what
  fits in a turn.
- **Evolution and fusion** make that expertise individual. Habits, chosen
  refinements and personal ambitions shape evolution. Fusion preserves both
  parents. What limits execution is the complexity of the resulting technique
  and what the body and universe can sustain. A long lineage can yield one cut.
- **Magic** can alter the body's limits, an opponent or the environment.
  Purely physical mastery can also produce feats worth retelling.

For example, two players learn to parry and strike in one motion. One habitually
faces heavy hitters and learns to return their force. The other holds a doorway
and learns to redirect blows across a crowd. Each should recognize their own
history in the result. The named moves are examples, never guaranteed grants.

**Recognition is automatic. Development is selective.** The chart shows
your plan and a few possibilities that come naturally to you. At level-up,
the Oracle can name a pattern, refine it or reveal an unexpected application.
Keep unchosen discoveries available for experimentation. Reflection compares
intent with what you perceived. Later, meditation and training can give you
room to set ambitions and explore connections. See [how the player finds
out](descent-instinct.md#how-the-player-finds-out).

### Seven attributes

Keep Strength, Dexterity, Constitution, Wisdom, Charisma and Luck. Add
Intelligence as a distinct design direction. Test the split against real choices
before settling formulas. Roles include force for Strength, movement
and cadence for Dexterity, resilience and follow-through for Constitution,
influence for Charisma and uncertain outcomes for Luck.

**Wisdom reads the situation. Intelligence handles complexity.** A perceptive
scout sees a patrol avoiding a patch of stone. A clever companion studies the
exposed trap and works out how to redirect it. In combat, one might anticipate
danger earlier and the other prepare more elaborate contingencies. An insightful
player can always devise a clever route, whatever their character's Intelligence.
Neither stat gets a longer commitment window by default.

### Observe and learn

Begin with the group. Where is it heading? Who is guarding the passage? With
practice, distinguish individuals, their intentions, elemental vulnerabilities
and likely responses. Familiar information becomes passive. Active Observe
investigates unfamiliar details. Keep basic attack tells readable to beginners.

An experienced scout might see a likely interception move as they redraw their
route. Show which parts are predictions. Don't reveal a future random outcome
or an unseen enemy by letting the player probe every possible route for free.
Choose the [focus of Observe](descent-battlefield.md#what-you-can-know)
to trade breadth for detail. Individual study keeps its place.

## The room is part of the fight

Use larger interconnected rooms, corridors, alternate approaches and moving
patrols to make range, speed, stealth and elements matter. The first descent
retains its clear requirement. Sneaking past a group can buy position or a
better moment to negotiate. Hostiles still need to be defeated or made
non-hostile before the floor clears.

Start world interaction with **doors**. Consider listening, opening, locking,
forcing, breaking, barricading and preparing an ambush. The list supplies
examples for discussion. A strong, fast fighter could breach a door and get
two hits in before anyone responds, or bounce off it and alert the room.
Keep walls intact. General material simulation, structural collapse and
destructible floors are outside this starting scope.

Enemies perceive individually, draw conclusions and communicate. A guard could
see a fallen companion, investigate, then try to raise an alarm. A fast player
can intercept the messenger. A deceiver can send the patrol the wrong way.
Scheduling enemies together doesn't give them shared knowledge.

Species sets plausible limits. Training, individual variation and experience
shape competence within them. Extraordinary circumstances can change those
limits. A deep-floor wolf can be a superb pack hunter without understanding
military tactics. Consider senses, reasoning, memory, communication,
coordination and adaptability separately. Even a genius can be ambushed.

## Companions see different fights

Plan simultaneously against one battlefield. Plans are private until shared.
Mark a target or communicate a route. Distinguish your dotted plan, a
companion's declared intention, an inferred movement, a threat and a suggestion
without requiring five permanent overlays. A shared intention can go wrong.

Resolve the window once. A scout might follow every strike yet lack the speed
to act. Someone else might see only a blur and the fallen grunts. Distinguish
what happened, what each witness perceived and what each understood. A shared
pause mustn't tell the whole party where a concealed attacker is hiding.

New companions can waste both attacks on the same grunt. Practiced companions
recognize each other's preparations and eventually develop joint techniques.
One launches an enemy into the other's path. A protector saves time to shield
an ally. Enemy formations can have protectors too. Familiarity predicts a
partner's habits without granting access to their private plan.

[Thought Acceleration](descent-multiplayer.md#thought-acceleration) can let
two fighters experience an entire exchange before a companion can respond.
The party can wait for them. Back in the village, the three can compare
memories and practice what they discovered together.

## The false bottom

On the way to five, learn to survive. By five, recognize the build. Meeting
the village's bravest gives weight to the stories told above. By ten the
player should have a complete adventure worth repeating. Defeating the boss
poses the question that matters most. Do you take what you've earned back up
through the refilled floors, or find out what you're becoming?

**Magic is opt-in.** A desperate sprint carries you farther than expected.
Instinct remembers a sensation. You can pursue it, decline and return to it
floors later, or keep developing extraordinary physical capabilities alone.
Declining sacrifices nothing. After opting in, you might reinforce your legs
unconsciously before learning to direct it. A physical master can bring a
lifetime of technique to that discovery. Awakening should be possible early,
unusual before ten and increasingly encouraged by deeper environments.
Some complete boss runs will never encounter it.

Understanding transfers. You can try applying a principle discovered in
your legs to your fist. Mastery gives finer control. Experiments cost time
and attention, even in a cleared room. A healer who learned to strengthen
bones might work out how to reinforce a companion's shoulder at impact.
The pair might call it *Explode Door*.

All builds can discover magic. A warrior might reinforce a stance, a scout
suppress their presence, a protector strengthen an ally, or a duelist weaken
an opponent just before impact. Light and shadow could change who sees whom.
Intelligence could help sustain complex effects without becoming a universal
entry fee. Early infusion, learned skills and conscious control need distinct
payoffs. The richest combinations belong to deeper exploration.

## Later versions and revolutions

Keep the larger world out of the first descent's design scope. Beyond ten,
branching routes could grow into interconnected regions. Passage might require
survival, investigation, negotiation, protection or simply reaching an exit.
Avoiding every guard to recover something and escape could be a complete
success. Other villages, a boss holding back a dimensional breach or a
staircase leading up from another settlement are possibilities. None is the
obligatory secret behind the first boss.

Let the world remember extraordinary deeds through accounts and rumors. It
can remember that someone held a doorway alone without inheriting their build.
The discrepancy between what witnesses saw and what actually happened is a
source of stories.

Future revolutions can mix inherent variation with history. Favor several
modest changes and measure their combined effect. A world might slow the rate
at which players earn points while preserving what each point buys. That
could give practiced techniques more room to shine. Other worlds might
amplify a thriving tradition. Avoid automatic punishment for successful
specialization. Repeated need for dramatic corrections is evidence to
investigate the mechanics themselves.

## How we'll know

The [point-pool report](../playtests/2026-12-24-1291-point-pool.md) gives a
pace reference. The original 2,079 runs predate the last tuning changes.
Later placement comparisons divided points among strength, constitution and
dexterity. They didn't test the player's specialization. A seed alone doesn't
guarantee the same roster across versions.

1. **Controlled encounters.** Hold layout, bodies, positions, equipment and
   point budget constant. Compare each single-attribute extreme, an even split
   and an unspent control. Start with the isolated grunt, the blocked route,
   a converging patrol, a ranged threat and the stationary counterfighter.
   Compare available actions, attempted actions, outcomes, distance, time
   lost to interruption and cost of recovery.
2. **Full descents.** Earn points on the way down. Try policies that actually
   use each build, then swap policies to separate the pilot from the build.
   Track when the builds diverge, depth reached, boss clears, downings,
   resources, skill use and evolution. Include social resolutions, companions
   and rare failure modes as those capabilities become available. Look for
   dominant strategies, dead investments and loops that deny all response.
   Different builds should excel in different rooms. Equal win rates aren't
   the goal.
3. **Human play.** Play through the first boss if you can. Ask what the
   player understood and wanted to try. Give them a playground, starting
   with the character they earned, then let them invent freely. Take the
   invention into unfamiliar rooms. [Dreaming](descent-evaluation.md#dreaming)
   brings part of that experience into solo reflection.

### Lives outside the descent

Eventually recovery could give someone a reason to try a different life.
An injured adventurer might undertake suitable work at a desk or a forge.
Time spent learning metalwork could later reveal a weakness in an opponent's
armor. A merchant could learn to negotiate, a guard to cooperate, a retired
fighter to forge better weapons. Let occupations emerge through activity.
Keep employment and extended downtime optional and outside the first descent.

### What should the next world learn?

Imagine healers discover how to draw life from the land. They conquer death
and eventually drain the world dry. A successor might inherit warnings in
its stories, life that resists the transfer, or predators attracted to the
residue. Preserve the possibility of extraordinary healing. One disastrous
world can be a great story. The same trivial exploit ending every world calls
for a closer look at the underlying rule.

Separate inherent variation, consequences of history and deliberate balance
corrections. Give builds occasions to show what they can do. A fleeing
messenger can reveal speed better than a longer enemy health bar. Check
stacked changes, runaway loops and investments that never pay off.

Keep shared foundations with configurable physical and magical laws. A
revolution can introduce new functionality or redistribute power by changing
how momentum transfers or how long mana persists. A technique central to
an entire fighting style might stop working. Generating new laws within
validated limits is a longer-term ambition. See [what a revolution can
change](descent-instinct.md#what-a-revolution-can-change).

**Operator control is the starting assumption.** The open-source deployment
could make autonomy configurable. Options discussed include fixed laws with
fresh seeds, operator review of proposed changes, automatic changes inside
operator limits and experimental autonomy within a validated grammar. Keep
these as possible future modes. No unattended rotation policy or objective
for the universe was settled. Consider inspectable histories of causes,
changes and outcomes, and forks to compare different successors.

On main at `6ae1697b`, D-WHEEL turns on a wipe, D-MEMORY bounds the record,
and D-GROW and D-LEAN constrain mechanical changes. Discussion 6 extends the
[vision for the Wheel](descent-evaluation.md#let-players-break-the-world)
to worlds that reach other conclusions, including deliberate destruction.
How to recognize those endings remains open. “D-WORLD” was conversational
shorthand. It has no standing entry.

## Implementation readiness review

Copy this prompt into a session on the design branch.

```text
Use ideate's Survey path to take The Descent from six completed design
discussions to an implementation-ready first increment and a dependency
map for the rest. Start on design/descent-vision. In docs/design/ read
the-descent.md, descent-combat.md, descent-progression.md,
descent-battlefield.md, descent-instinct.md, descent-multiplayer.md and
descent-evaluation.md. Preserve settled intent. Treat illustrative timings
and benchmarks as hypotheses. Check for contradictions across all seven.

Fetch origin/main independently. Record both SHAs and check what changed
since 6ae1697b. Read current CLAUDE.md, ARCHITECTURE.md, project config,
relevant RFCs, glossary, playtests (especially 2026-12-24-1291-point-pool),
evaluations and active work. Trace actual Godot, Oracle, contract, UI,
network, persistence, bot, replay and CI paths, including tests and fixtures.
Distinguish shipped behavior, standing decisions, proposals and evidence.
Report unavailable sources. Cite file:line and D-* for material findings.

Lead with blockers, conflicts and reusable mechanisms. For each discussion
identify what stands, what needs an operator-approved architecture change,
what needs evidence and what can wait. Check authority, hidden information,
simultaneous actions, failure and recovery across windows, time units,
growth and resource credit, skill grammar, client compatibility, stored
data, rollout and replay. Separate first descent from later revolutions.

Walk through the 20 Dexterity / 1 Strength floor-five comparison, failed
breach with guard, patrol and healer, stationary counterfighter, subjective
time and party waits. Preserve solo pace, player ingenuity, dreams and the
freedom to break the world. Require evidence before limiting capability.
Explain what would falsify each proposed payoff and who can witness it.

Recommend the smallest playable slice that tests combat enjoyment. Map
subsequent slices, dependencies and risks. For the first, specify player
behavior, edge cases, owners and interfaces, data changes, ordering,
rollback, observable acceptance criteria, automated checks and human
playtest. Name unresolved decisions that prevent implementation. Resolve
technical calls from evidence. Ask one concrete product question at a time
with three named options, tradeoffs and a recommendation. Keep a ledger.

Work in chat through review and decisions. End with a readiness verdict
and the proposed ideate exit for approval. Leave milestone 19, its demo,
tuning and workers alone. No experiments, edits, RFCs, tickets, dispatch
or implementation during review.
```

## Discovery survey

These boundaries were recorded at `1da6beb9` before the design discussions.
Recheck them as design proceeds. Carry the floor-five comparison through
every discussion.

- **Time.** D-TURN spends one decision on a verb or step. D-CLOCK and D-ORDER
  schedule bodies in one queue. D-SPEED reads spawn speed. D-PACE separates
  presentation from resolution. [RFC 0009](../rfcs/0009-the-clock.md) explains
  the clock. [RFC 0005](../rfcs/0005-the-gap-the-clock-and-the-descent.md)'s
  D-TEMPO remains a proposal. Charting, targets, simultaneous commitments,
  player timeouts and the unit for cooldowns and motif windows need design.
- **Defense.** D-WINDOW, D-REACT, D-LADDER and D-OPENING distinguish chosen
  defenses, drawn reactions, lost actions and openings. Drawn reactions have
  limits and don't fire skills. Decide how a player's prepared response can
  support mastery without enabling unlimited free counters.
- **Growth.** D-ATTR, D-PLACED, D-GAP and D-ODDS describe the current six
  attributes, placement caps, bounded comparisons and reaction odds. Consistent
  investment doesn't settle those limits. D-CREDIT already rewards use.
  [Shipped motifs](../../contract/motifs/shipped.json) include parry then strike.
  [Skill progression](../../oracle/isekai_oracle/domain/skill_progress.py)
  distinguishes proficiency, evolution and fusion. D-GEN constrains invention
  to the [effect grammar](../../contract/schema/effect.json). A [chain](../../game/combat/live_forms.gd)
  can discount cost today. Combining actions in time needs new semantics.
- **Perception.** D-NOTICE, D-GROUP and D-READOUT separate detection,
  scheduling and visible feedback. [Private observation](../../game/actors/attention_line.gd)
  already exists alongside shared clash words. Encounter boundaries remain
  open in [the aggro design note](https://github.com/mattwwarren/isekai/issues/406).
  D-ELEMENT gives heat, chill and shock tactical effects. Dark and light
  are reserved and disabled in [attack resolution](../../game/combat/attack.gd).
- **World.** D-SOCIAL, D-CADENCE, D-BOTTOM and D-RETURN define clearing,
  boss cadence, the online descent beyond ten and the climb home. D-WHEEL
  turns the world on a wipe. D-MEMORY and D-GROW bound what carries over and
  what can vary. XP curves aren't rotation parameters today. [Other stairs
  and villages](../lore/0003-the-account-from-above.md#reserved-ground) remain
  open territory.
