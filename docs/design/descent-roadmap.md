# The Descent — decision ledger and roadmap

1 January 2027 · [Vision](the-descent.md) · [First RFC for review](../rfcs/0022-the-commitment-window.md)

The first test is whether someone chooses to play the same room again with
nothing left to earn. A fighter who went home before ten might still raise
the generation that gets there. These questions operate on different scales.
Test the first without making it depend on the second.

## Decision ledger

The operator settled these choices during the readiness review. Numbers
identify design decisions in this document. Only [ARCHITECTURE.md](../../ARCHITECTURE.md)
carries standing D-* decisions. Benchmarks, formulas, release boundaries
and the proposed implementation below remain subject to review.

1. **Follow through.** A strike aimed at a person follows within perception,
   reach and ability to adjust. A strike aimed at a place stays there. No
   free step or replacement victim. Mastery can improve adjustment.
2. **Prepared stance.** Reserve a span for a specified response. Repeat
   while readiness, time and resources permit. A failed parry can leave the
   next attack unanswered. Mastery can combine defense and offense.
3. **Physical interference.** A companion can obstruct a swing. Pull it if
   capable or risk injuring them. Route sharing grants no permission.
   Resolve deliberate abuse before co-op release. PvP stays outside scope.
4. **Defensive priority.** Default to the first recognized threat. Players
   can specify priorities based on what they can perceive. Learned habits
   suggest priorities without overriding instructions.
5. **Contested traversal.** Anyone can attempt a physically plausible pass.
   Space, motion, awareness and capability matter. Practice improves
   reliability. An ordinary step cannot displace an occupant.
6. **Overexertion.** Pushing beyond comfort adds execution uncertainty and
   future recovery. Killing the last target cannot erase the cost.
7. **Repercussions.** Accumulate general strain. Circumstances shape the
   consequence. A caught blade and an overlong stride expose different risks.
8. **Recovery.** Ordinary injuries heal naturally. Adapt to keep moving,
   risk aggravation by overloading the injury, and retain learned technique.
   Treatment, conditioning or magic can help. Routine fights need no healer.
9. **Voluntary return.** Attempt retreat whenever physically possible.
   Get home alive to recover, recruit, try again or retire. Teaching and
   alternative lives come later.
10. **Persistent character.** A living return preserves development,
    including attributes, conditioning, skills and lasting consequences.
    Later the village and other lives can change while someone is away.
11. **Changing occupation.** A clear removes the threats dealt with.
    Subsequent occupation needs a cause, such as survivors reorganizing,
    migration or a secured outpost. Neither a timer nor permanent safety
    explains every return.
12. **Separate endings.** Death can end a character. A wipe can end an
    expedition. The Wheel turns on a world's conclusion. Allow extraordinary
    discoveries that transcend death. Capability alone ends nothing.
13. **Any eligible life.** Choose a willing existing character, a prepared
    successor or a fresh villager. Existing people retain their histories,
    limits, relationships and abilities. Succession planning is optional.
14. **First increment.** Test commitment and exertion, including strain,
    overshoot, stumble and recovery across windows. Defer localized injuries,
    alternative limbs and lasting physical consequences.

## Survey baseline

- Design input at `255d77f11b45833064a314c5c4bbe7121ecc2392`.
- Independently fetched main at `6ae1697b022d2f1234b70b3ace5abdd5a398f2e8`.
  No newer commits since the six discussions' runtime baseline.
- The branch split at `1da6beb9`. Main subsequently carried point-pool
  decisions (`3a9a4e28`), bounded a bot's free press loop (`3a98ae62`),
  bounded the loan response wait (`a2b57ab4`) and fixed movement carry
  (`6ae1697b`). Preserve all four when integrating. Runtime and architecture
  lines here refer to fetched main. Design references point to this branch.

The point-pool report records a continuous descent to ten, 20 Dexterity
and 1 Strength placed by five, one downing before ten and 338 strike
attempts through nine. The player wanted another room and couldn't tell
if they'd become fast. The original 2,079 trials preceded final tuning.
Later placement trials split points and omitted natural growth. Their raw
comparison data wasn't committed. No experiment isolated this build.
See [the report](../playtests/2026-12-24-1291-point-pool.md#operator-playtest),
lines 15–30, 94–116, 747–863 and 934–997. Keep milestone 19 intact.

## Proposed dependencies and evidence

These are nine candidate RFC boundaries. Only the first has a draft. Use
each human finding to decide whether the next investment is warranted.
Sequence dependencies by the behavior needed, rather than reserving
milestone numbers or estimating a ticket count.

### 1. The Commitment Window

[Combat](descent-combat.md) and [evaluation](descent-evaluation.md).
Prove one authoritative room, quick input, explicit ordering, preparation,
failure and exertion. Compare the floor-five build against matched controls.
Stop for human review if extra capacity feels dull, the player cannot
explain a miss or a routine room becomes a chore. See RFC 0022 for the
proposed exception and rollback.

### 2. One Continuous Clock

Depends on 1. Expand to all verbs, exploration, downing, social breaks,
refill, combat accounting and production replay. Preserve D-AUTH, D-INPUT
and the Godot/Oracle split. Reconcile D-TURN, D-CLOCK, D-ORDER, D-SPEED,
D-WINDOW, D-COOLDOWN, D-TICKS, D-OPENING, D-LADDER and D-BODYFILL.
Track pursuit independently of reach. A corner mustn't reset D-BIGBLOW,
buy free refill or release a pending blow. See [#406](https://github.com/mattwwarren/isekai/issues/406)
and [#1269](https://github.com/mattwwarren/isekai/issues/1269).

Keep old turn fields meaningful. Define new units before migrating.
`game/actors/verb_controller.gd:638–639,863–876` and
`game/combat/timeline_clock.gd:59–66` use different counters.
Oracle motif batches sort by tick and opaque ID, while fire attribution
can depend on arrival order. Credit claims commit before downstream work.
Require a canonical ordinal, complete simultaneous groups and recoverable
stage receipts before live ingestion. Verify batch splits, duplicate
delivery, interrupted processing and restart against the same result.
See `oracle/isekai_oracle/motifs/engine.py:246,322`,
`services/credit_service.py:581–619` and `services/link_service.py:1017–1084`
under that package.

### 3. The Living Battlefield

Depends on 2. [Battlefield](descent-battlefield.md) adds individual
evidence, Observe, Sneak, facing, patrols, doors and interrupted warnings.
Keep D-FLOOR walkability, D-ENCOUNTER membership and D-SOCIAL clear rules.
Revisit D-NOTICE, D-GROUP, D-READOUT and D-PACE. Preserve the Thirteen
unless an interaction genuinely needs a new verb.

`game/combat/turn_based_combat.gd:196–233,291–330` currently holds enemies
and can disclose the fastest unseen body. Compare two hidden patrol routes.
Previews, auto-walk stops and playback must agree until evidence differs.
Let the guard hear running, the patrol hear only a crash, and the player
lure the guard out by deliberately failing a breach. Measure each objective.
Keep walls intact. General structural collapse comes later.

### 4. The Body You Build

Depends on 2 and evidence from 3. [Progression](descent-progression.md)
adds Intelligence beside Wisdom, seven meaningful specializations, four
resource pools, growth under challenge and recoverable injuries. Preserve
D-PLACED and distinguish maxima from refills. Reconcile D-ATTR, D-VITALS,
D-CREDIT, D-BLEED, D-MANA, D-SOCIAL, D-RED and D-EXHAUST.

Body currently excludes strikes from its growth credit. Mana growth infers
spending from readings. Record actual debit, source, challenge, recipient,
survival and contribution separately from refunds. Credit genuine failures,
never skipped work. Check a healer's final cast, rapid cuts, safe repetition
and a level-up saving a fighter. See `oracle/isekai_oracle/domain/vitals.py:190–224`,
`game/combat/verb_payment.gd:100–118` and `game/run/run_level_up.gd:334,829`.
Compare earned builds, including deaths before five. Swap pilots. Look for
dead investments and missing opportunities before considering restrictions.

### 5. What Becomes Instinct

Depends on 2–4. [Instinct](descent-instinct.md) separates automatic
recognition from selective development. Keep physical mastery viable.
Separate fallback payment, infusion, reinforcement and accepting help.
Reflection uses witnessed history. Dreams can imagine faster hands and
be wrong. Training tests the earned body in world time. Only the development
playground can test an invented body against full authority. Ask what the
player practiced differently afterward.

Keep D-SPLIT, D-PREDICT and D-MOTIF. Extend D-GEN, D-SCHEMA, D-READ and
D-SOURCE only through validated, priced, executable effects. A chain
discounts cost today (`game/combat/live_forms.gd:6–20`). Timing composition
needs explicit semantics. Compare observed usefulness with balance verdicts
under the [evaluation rubric](../evaluations/README.md). D-CLASHSIM records
enforcement despite RFC 0013's proposed record mode. Surface disagreement
before changing any grant policy. Require demonstrated harm to play before
limiting capability.

Fusion currently deletes parents and infers retirement on resend. Separate
ancestry from retirement and credit by event, actor and applied skill ID
before retaining parents. Preserve legacy history, reconcile D-KEEP with
armed and held caps, then migrate offers, grants, viewer and pair evidence.
Under `oracle/isekai_oracle/` see `invention/service.py:2100–2125`,
`services/skill_pair_service.py:210–247`, `services/skill_service.py:282–308`
and `tests/integration/test_fuse_pick.py:148–190`.

### 6. Fighting Together

Depends on 2–3 and stable identity. Joint techniques also need 5.
[Multiplayer](descent-multiplayer.md) adds private simultaneous submission,
voluntary sharing, revocable help, prepared responses, earned decisions
and per-witness playback. Filter before transport. Today's whole floor
and shared snapshot expose more than a witness should receive
(`game/scenes/arena.gd:347–357`, `game/run/run_state.gd:661–689`).
Reconcile D-JOIN, D-SAME, D-ORDER, D-OVERLAY and D-READOUT. Resolve
[#499](https://github.com/mattwwarren/isekai/issues/499) and
[#503](https://github.com/mattwwarren/isekai/issues/503) before promising
same-body reconnect. Preserve deliberate rejoin after Game Over.

Reinforcement can save the shoulder while the door holds. The healer can
see a slip and miss the knife. Thought Acceleration buys understanding
without adding reach. Pause one timeline, collect eligible choices privately
and advance world time before another conscious exchange. Ask each companion
independently whether waiting was worthwhile. No mandatory decision timer.
Define safe withdrawal, unfinished joint actions on removal and abuse controls
before co-op. Independent expeditions sharing space extend D-SCOPE later.

### 7. The Way Home

Start solo integration after 2–4. Combine 5–6 for complete first-descent
evaluation. Keep floors 0–10, clearing by defeat or non-hostility, the
bravest and the first boss. Preserve the meaningful choice at ten alongside
earlier retreat. Test getting home wounded, recruiting and returning stronger.
A door a player secured should have a history, including who occupied it next.

D-ASCENT and D-RETURN describe refills. RFC 0019's proposed D-CLEANSE
already ships in `game/floors/floor_state.gd:229–254` and
`game/tests/test_floor_cleansed.gd:63–138`. Keep cleared threats gone and
record causes of new occupation separately from immutable floor documents.
Reconcile D-BOTTOM, D-RETURN, D-RUN and D-DEATH before persisting development
across expeditions. Decide which transient conditions survive the trip.
Keep a failed expedition separate from a world's end before allowing
successive expeditions in one continuing world.

### 8. Those Who Follow

Depends on 7 and durable identity. Introduce retirement, mentoring,
occupations, willing successors and unrelated new lives. Test a village
whose next generation benefits from the last one's sacrifices without
inheriting its build. Extend D-SCOPE, D-KEEP and D-MEMORY deliberately.
Resolve consent, eligibility and what each successor knows. Wider regions,
other settlements and alternate objectives can grow from this foundation.

### 9. The Turning Wheel

Depends on explicit expedition, character and world lifecycles from 7–8.
Today a death close turns the Wheel (`ARCHITECTURE.md:86–128`,
`oracle/isekai_oracle/services/run_service.py:217–305`). Amend D-RUN and
D-WHEEL when separating those endings. Expand D-GROW, D-LEAN and D-MEMORY
only with validated operations and operator control. Keep variation,
inherited consequences and intentional corrections distinguishable.

Let someone choose to destroy the world or spend centuries building it.
A successor might favor feints after a counterfighter destroyed armies.
Can someone learn to redirect arrows next? Compare histories across worlds.
A repeated loss of meaningful choices warrants investigation. One spectacular
ending can be the point. Ending recognition, permitted laws and autonomous
rotation remain open.

## Production transition

For stages that change stored or transmitted data, inventory old readers,
stored copies and in-flight messages first. Ship compatible Oracle readers
instance-wide, then capable authorities and peers, then writers. Negotiate
rulesets separately from Oracle hello capabilities. Pin runs to their rules.
Avoid reinterpreting old attributes, turn counts, floors or skill lineages.
On rollback stop writers first and retain readers while any new records
remain, including mining windows ([#1275](https://github.com/mattwwarren/isekai/issues/1275)).
See D-POINTWRITER, `contract/README.md:968–999,1044–1068` and
`game/net/link_capabilities.gd:20–45`. The first room writes none of these.
