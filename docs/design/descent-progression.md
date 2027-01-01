# The Descent — what a character learns

[Design discussion 2 of 6](the-descent.md) · 31 December 2026 · Agreed direction

A novice tries to squeeze a third strike into a [commitment window](descent-combat.md).
They overextend and get hit. Later they can feel the strain coming. Eventually
the same swing is routine. Three things changed independently. **Capacity**
determines what fits. **Control** determines how reliably they can execute it.
**Judgment** tells them what will happen before they commit.

## A taste of the future

Let every build burst from the beginning. On paper a starter might sustain
two actions and attempt three. The floor-five specialist might sustain four
and attempt five or six. Tune those separately. Keep one clean strike enough
for an ordinary grunt. A continuous solo descent should remain inviting.

Let players push a whole sequence or a single motion. Choose a quicker cut,
a harder blow, a measured swing or the expensive combination of speed and
force. Similar choices apply to dodging, bracing and eventually magic. Default
to comfortable effort. Offer coarse choices early. Earn finer adjustments.
A healthy beginner can exert themselves without immediately risking injury.
Desperation begins when demands outrun recovery.

Comfortable motions are dependable. Beyond practice, both execution and
self-knowledge vary. Show uncertainty in projected impacts and recovery.
A beginner who protects a dodge might still misjudge the preceding swing.
Show the consequence plainly. Let players review intended and actual events at
their own pace within the limits of what they perceived. Feedback can grow
from “you overextended” to identifying weight committed to the second swing,
then predicting exposure and suggesting a shorter cut. A player who figures
it out early can act on that insight.

## Where growth comes from

- **Placed points** grant immediate raw capability. Preview a primary benefit
  before spending. Keep secondary uses and synergies discoverable. A player
  who invested in Charisma to intimidate might try persuasion for the first
  time and talk an entire group into surrendering.
- **Natural growth** follows how an action was executed, the circumstances
  and the challenge. Five hundred heavy swings, rapid cuts and patient
  counters should shape different people. Placement creates no direct penalty
  to natural growth. A gifted fighter may need to find harder challenges.
  Clearing an ordinary room in one sequence or protecting someone while
  doing it counts. Failure under real strain teaches. Safe repetition offers
  diminishing returns.
- **Proficiency** improves consistency, efficiency and precision. **Familiarity**
  concerns this weapon, creature, companion or situation. **Instinct** suggests
  possibilities from personal history. **Mastery** permits new combinations,
  redirects and practiced responses. Evolution and fusion can make those
  habits individual. A seasoned veteran can outfight a gifted amateur.
- **Specialization** can keep producing extraordinary results. Experienced
  limitations encourage diversification. Complementary capabilities may
  come from deliberate investment or use. Exceptional practice, magic or
  unusual techniques can compensate. No particular point spread, level gate
  or formal mastery ranks were chosen.

Keep placement price, benefit per point, natural growth, influence on individual
mechanics and synergies independently tunable. Increasing marginal cost is a
possible balancing tool, especially for Luck. Preserve shipped placement caps
and tuning during design.

## Seven attributes

Recovery depends on the problem. Several attributes can offer different
solutions to the same failure.

- **Strength** produces, transfers and controls force. Break resistance, brace,
  throw, arrest a heavy swing or recover muscular control.
- **Dexterity** gives bodily speed, coordination, precision and awareness of
  one's own motion. Tune step speed and attack cadence independently. Regain
  footing or turn with momentum. Moving fast can outrun situational awareness.
- **Constitution** sustains exertion and helps withstand injury, physical
  ailments and extraordinary acceleration. Recover health and physical
  resilience. A successful breach can still cost a shoulder.
- **Wisdom** perceives, anticipates and restores composure. Sense danger before
  knowing why. Notice posture, fear, sensory cues, internal strain and magical
  disturbances. Familiarity can turn unease into recognition.
- **Intelligence** reasons, coordinates simultaneous processes, handles
  contingencies and stabilizes disrupted magic. Wisdom spots disturbed dust
  beside a chest. Intelligence explains the mechanism. Experience recalls
  what happened last time. A clever player can always devise a clever plan.
- **Charisma** shapes the response of others through persuasion, deception,
  intimidation, leadership, morale, attention and trust. Recover from a social
  misstep. At extraordinary levels sway a formation or resolve a suitable
  boss encounter socially. Circumstances still matter.
- **Luck** favors possible outcomes, from a useful encounter or recovered
  valuables to a spectacular escape or accidental discovery. Extreme Luck
  can make wildly improbable chains plausible. Surviving genuine risks can
  develop it. Watch for a universal advantage across unrelated mechanics.

## Four resources

Give every pool a reliable baseline gain at level-up, continuous gains through
meaningful use and occasional breakthroughs under exceptional circumstances.
Keep a refill distinct from a larger maximum. Preserve the chance for a
level-up to restore HP in time to turn a fight. Future items might alter
healing at particular levels. Avoid making deliberate waste the best training.

- **HP** measures physical integrity. Surviving a desperate beating can deepen
  vitality. A physical specialist still risks HP when they exceed their limits.
- **Body** pays for physical exertion. Efficient movement and practiced recovery
  let a fighter sustain a pace they once managed for a single burst.
- **Mana** is independently trainable through use. A healer keeping others
  alive through repeated costly casts should develop deep reserves. Explore
  unconscious reinforcement, deliberate infusion, transfer and sacrificing
  one resource for another during the magic discussion.
- **Will** resists social and mental pressure and sustains extraordinary
  determination. Maintain concentration while wounded, withstand fear, contest
  a spell or briefly push through incapacitation. Ordinary planning is free.
  The cost and aftermath of exceeding a limit remain to be worked out.

A frontline taunt might draw attention through Charisma, carry credibility
through Strength, require Will to hold under pressure and use mana to amplify
it. A healer might recognize danger through Wisdom, maintain several effects
through Intelligence, inspire allies through Charisma, endure pain through
Will and power the work with mana. Protection, sacrifice, medicine, draining
an opponent or rallying allies could all produce healers through play. Keep
solo play viable without a required class or companion.

### What exists today

At main `6ae1697b`, [vital credit](../../oracle/isekai_oracle/domain/vitals.py)
rewards damage survived, Will damage dealt or taken, certain physical verbs
(dodge, jump, sneak, parry) and mana spent in combat and survived. Spending
Body on a strike doesn't itself earn Body credit. [Payment](../../game/combat/verb_payment.gd)
normally charges Body, with mana for infusions and a marked-up fallback.
[Social resolution](../../game/actors/social_resolution.gd) applies player
Wisdom against incoming Will damage. [Level-up picks](../../game/run/run_level_up.gd)
restore HP. The [survival upgrade](../../game/run/run_upgrades.gd) separately
raises maximum HP and mana. Universal baseline gains and the broader Will
role above are proposed changes. Reconcile these paths with D-VITALS,
D-MANA, D-RED, D-EXHAUST and the current six attributes before implementation.

## Adversity leaves a history

Pushing makes execution less certain and can commit future recovery even
after the last enemy falls. General strain raises the risk. The circumstances
determine what gives way. A missed sprint might carry you too far. A blade
caught at full extension might strain your shoulder. Ordinary injuries heal
naturally. Adapting technique lets you continue while protecting the injury.
Overloading it again risks aggravation. Keep what you learned after healing.
The [first room](../rfcs/0022-the-commitment-window.md) tests strain,
overshoot, stumble and recovery before localized injury.

Speed can generate tremendous impact. Strength, technique and direction
affect how much reaches the target. Constitution helps survive the remainder.
A shoulder injury might force a speed specialist to use the other hand,
learn to kick, negotiate or experiment with reinforcement. Ordinary functional
injuries should recover fully without turning descent into injury management.

Develop general resilience and specific adaptations. Surviving crushing
blows and enduring venom can both develop Constitution while teaching very
different responses. As a hazard becomes trivial, so does its training value.
Exceptional adversity might inspire a trait or technique. In later worlds a
serious injury could leave a lasting limitation with paths to adaptation,
treatment or transformation. Restoring sight needn't erase learned spatial
awareness.

## Two tests of the ceiling

**The troll's club.** A fast fighter can evade. A practiced planner might
jump onto the moving club, drive it down on two enemies, flip toward the
troll and strike before landing. Wisdom catches a delayed downswing. A
companion can supply the strength to redirect the club. Repeated coordination
might eventually produce a joint technique. Keep the ceiling in mind, literally.

**The room at mastery.** A physical specialist sees several plausible charts,
edits one and commits. A companion sees a blur and an empty room. A rival
can follow each contact and spot a moment to intervene. Twenty familiar cuts
may demand less attention than one complicated leap. Intelligence governs
comfortable complexity. Practice frees attention. Mental overexertion risks
timing errors, lost concentration and exhaustion. A wild spell might drain
every reserve, fail harmlessly, knock the caster out or cause serious harm.
Leave room for spectacular success too.

These are aspirations. Define recognition, interruption, spell construction
and their limits in later discussions. Measure whether players can tell what
changed even when the number of hits to kill stays the same.

Next read [Battlefield and enemy awareness](descent-battlefield.md).
