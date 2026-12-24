class_name Clash
extends RefCounted

## The odds that a struck body reacts, the draw of one reaction (RFC 0020 S1),
## the reaction itself (B1), and what a drawn counter costs its striker (B2):
## `StrikeSwing.resolve` calls `react` on a blow that is about to reach its target,
## and `answer_counter` when that drew a counter. The rules are `ARCHITECTURE.md`'s
## D-CLASH, D-ODDS, D-REACT, D-PRESSURE and D-LADDER. A ranked body (RFC 0021 B1)
## reacts by its rare row (D-ODDS) and presses by its points (D-PRESSURE, D-LADDER).
##
## Stateless, like `RedRoll`: every entry point is static. `draw` takes its
## `RandomNumberGenerator` from the caller; `react` hands it the striker's own
## resolution stream, seeded by the run (D-WALL).
##
## D-ODDS: a chance is a base rate times twice the gap curve, held to `CEILING`.
## Twice the gap is exactly 1.0 between equals, so a base rate is the chance
## between equals.
##
## The attributes each chance is read off are the contract's
## (`ContractLoader.clash_table`, S2); the numbers here are tuning. The oracle's
## twin is `oracle/isekai_oracle/balance/clash.py` (D-SPLIT), which reads the same
## table. A retune of the odds edits both sides.
##
## What a strike met is recorded as it resolves and stamped on its Event (B5,
## D-CLASHFIELDS): the caller passes `react` and `answer_counter` one record, which
## rides on the effective VerbSpec as `VerbPayment`'s plan does.

const NONE := "none"
const DODGE := VerbParams.DODGE
const BLOCK := VerbParams.BLOCK
const COUNTER := "counter"
## The draw order over one sample; `NONE` takes the remainder.
const REACTIONS: Array[String] = [DODGE, BLOCK, COUNTER]
## reaction -> the verb whose cost it pays and whose Event it emits (D-REACT).
const REACTION_VERBS := {
	DODGE: VerbParams.DODGE,
	BLOCK: VerbParams.BLOCK,
	COUNTER: VerbParams.PARRY,
}

## Not `Attack.OPPOSITION_FACTOR`: that is damage tuning (D-OPPOSE), and a
## retune of it must not move what a base rate means here.
const GAP_FACTOR := 2.0
## The most any one reaction's chance can be. No row below reaches it; it guards
## a retune.
const CEILING := 0.9

## Each archetype's chances between equals. Starting values, retuned from E1's
## report. A row sums to at most 0.5: the gap at most doubles it, so the chances
## never sum past 1.0 and need no normalising, which would let a stronger target
## lose a chance.
const BASE_RATES := {
	"husk": {DODGE: 0.03, BLOCK: 0.05, COUNTER: 0.07},
	"pikeman": {DODGE: 0.03, BLOCK: 0.08, COUNTER: 0.04},
	"censer-bearer": {DODGE: 0.04, BLOCK: 0.07, COUNTER: 0.04},
	"kennel-hound": {DODGE: 0.08, BLOCK: 0.02, COUNTER: 0.05},
	"stitched-choir": {DODGE: 0.07, BLOCK: 0.03, COUNTER: 0.05},
	"lamp-thief": {DODGE: 0.09, BLOCK: 0.02, COUNTER: 0.04},
	"the-bravest": {DODGE: 0.09, BLOCK: 0.09, COUNTER: 0.12},
	"the-warden": {DODGE: 0.08, BLOCK: 0.22, COUNTER: 0.15},
	"the-choirmaster": {DODGE: 0.20, BLOCK: 0.10, COUNTER: 0.15},
	"the-first-descender": {DODGE: 0.13, BLOCK: 0.12, COUNTER: 0.20},
	"the-kennel-master": {DODGE: 0.22, BLOCK: 0.08, COUNTER: 0.15},
}
## For a body with no row of its own, such as an NPC.
const DEFAULT_BASE_RATES := {DODGE: 0.05, BLOCK: 0.05, COUNTER: 0.05}
## The ranks whose ordinary bodies react more (D-ODDS): the leading reaction's rate
## times the first factor, the others' times the second. Starting values, and every
## scaled row still sums to at most 0.5. The oracle's twin holds the same three.
const RARE_RANKS := ["rare", "unique"]
const RARE_LEAD_FACTOR := 4.0
const RARE_OTHER_FACTOR := 2.0

## D-LADDER's rungs, in rising order of what the counter costs the striker.
const TURNED := "turned"
const STUMBLE := "stumble"
const CHIP := "chip"
const BACKLASH := "backlash"
const RUNGS: Array[String] = [TURNED, STUMBLE, CHIP, BACKLASH]
## What `Actor.clash_mark` can name: the reactions, then the rungs. The index
## crosses the wire.
const MARKS: Array[String] = [DODGE, BLOCK, COUNTER, TURNED, STUMBLE, CHIP, BACKLASH]
## The pressure each rung above `TURNED` starts at, inclusive. These, the chip and
## the weights are approved starting values, retuned from E1's report.
const STUMBLE_PRESSURE := 1.2
const CHIP_PRESSURE := 2.0
const BACKLASH_PRESSURE := 2.6
## The HP the chip rung takes.
const CHIP_DAMAGE := 4.0
## What one body's gap counts for in the pressure: a ranked body counts `BODY_WEIGHT`
## once per point. Every gap is below 1.0, so a lone boss needs the weight to press
## harder than three fodder.
const BODY_WEIGHT := 1.0
const BOSS_WEIGHT := 5.0
## The backlash pick's own stream, so it moves no reaction or red roll draw.
const BACKLASH_TAG := "clash_backlash"
## Where the effective VerbSpec carries this resolution's record.
const META_KEY := "clash_record"


## `archetype`'s row, or the default, as a copy the caller may edit. A rare or unique
## `rank` scales it, except for a boss and the bravest. A flat row has no leading
## reaction, so all three take the lesser factor.
static func base_rates(archetype: String, rank := "") -> Dictionary:
	var rates: Dictionary = BASE_RATES.get(archetype, DEFAULT_BASE_RATES).duplicate()
	if not rank in RARE_RANKS or _keeps_its_row(archetype):
		return rates
	var leading := leading_reaction(rates)
	for reaction: String in REACTIONS:
		rates[reaction] *= RARE_LEAD_FACTOR if reaction == leading else RARE_OTHER_FACTOR
	return rates


static func _keeps_its_row(archetype: String) -> bool:
	return (
		archetype == ContractVocabulary.BRAVEST_ARCHETYPE
		or archetype in LocalFloorGenerator.BOSS_ARCHETYPES
	)


## The reaction a body of `archetype` leans to, which observe names; "" when it
## leans to none. Off the base rates alone, never the live odds, so it gives away
## nothing about either body's attributes.
static func lean_of(archetype: String) -> String:
	return leading_reaction(base_rates(archetype))


## The reaction with the highest rate in `rates`, the first in `REACTIONS` on a tie,
## or "" when all three are equal.
static func leading_reaction(rates: Dictionary) -> String:
	var leading := REACTIONS[0]
	var all_equal := true
	for reaction: String in REACTIONS:
		all_equal = all_equal and is_equal_approx(rates[reaction], rates[REACTIONS[0]])
		if rates[reaction] > rates[leading]:
			leading = reaction
	return "" if all_equal else leading


## One reaction's chance, in [0, `CEILING`]. The factor comes first, so it is
## exactly `base_rate` between equals. A non-finite base rate is reported and
## never reacts; a non-finite attribute reads as equals (`GapCurve.gap`).
static func chance(base_rate: float, target_value: float, striker_value: float) -> float:
	if not is_finite(base_rate):
		push_error("clash: chance needs a finite base rate, got %s" % base_rate)
		return 0.0
	var factor := GAP_FACTOR * GapCurve.gap(target_value, striker_value)
	return clampf(base_rate * factor, 0.0, CEILING)


## `{dodge, block, counter, none}` for `striker`'s blow on `target`, summing to
## 1.0. Attributes are read live, so a timed modifier moves the odds, and the rank is
## read off `target`.
static func chances(archetype: String, target: Actor, striker: Actor) -> Dictionary:
	var rank := (target as EnemySquare).rank if target is EnemySquare else ""
	return chances_with(base_rates(archetype, rank), target, striker)


## `chances` from explicit base `rates`: the seam the golden vectors drive.
static func chances_with(rates: Dictionary, target: Actor, striker: Actor) -> Dictionary:
	var table := ContractLoader.clash_table()
	var odds := {}
	var total := 0.0
	for reaction: String in REACTIONS:
		var pair: Dictionary = table[reaction]
		var odd := chance(
			float(rates[reaction]),
			ActorAttributes.effective(target, str(pair["target"])),
			ActorAttributes.effective(striker, str(pair["striker"]))
		)
		odds[reaction] = odd
		total += odd
	odds[NONE] = 1.0 - total
	return odds


## The outcome `sample` in [0, 1] lands on, walking `REACTIONS` in order. A
## reaction `odds` does not name has no chance, and `odds[NONE]` is not read:
## none is whatever the reactions leave.
static func pick(odds: Dictionary, sample: float) -> String:
	var total := 0.0
	for reaction: String in REACTIONS:
		total += float(odds.get(reaction, 0.0))
		if sample < total:
			return reaction
	return NONE


## One reaction drawn from `rng`. Always consumes exactly one sample, so the
## stream position never depends on the odds.
static func draw(odds: Dictionary, rng: RandomNumberGenerator) -> String:
	return pick(odds, rng.randf())


## The reaction `target` answers `attacker`'s strike with: drawn, paid for and
## reported here, and applied to the blow by the caller. `NONE` means nothing was
## spent or emitted, and leaves the body its reaction. The answer is local to this
## blow: it opens no i-frames and holds no block. A player is never drawn for; it
## answers by decision (D-CLASH). Runs on the authority, like the strike it
## answers (D-AUTH).
##
## `record` takes what the blow met: `met_by` for every draw, `none` included, and
## `opening` beside a `met_by` of `none` when the blow spent one. A body that was not
## drawn for leaves it empty.
static func react(attacker: Actor, target: Actor, record: Dictionary = {}) -> String:
	var arena := Arena.containing(target)
	if arena == null or not arena.clash_enabled or arena.run_state == null:
		return NONE
	# An opening is spent by any strike that reaches the body, so it is asked
	# before whether the body could have reacted at all.
	if spend_opening(attacker, target):
		record[ContractConditionChecks.EVENT_CTX_MET_BY_FIELD] = NONE
		record[ContractConditionChecks.EVENT_CTX_OPENING_FIELD] = true
		return NONE
	if target is PlayerActor or not _may_react(attacker, target):
		return NONE
	var archetype := (target as EnemySquare).archetype if target is EnemySquare else ""
	var odds := chances(archetype, target, attacker)
	var guard := target.verb_controller
	var can_react := false
	# What the body cannot pay for is not drawn; its share falls to `NONE`.
	for reaction: String in REACTIONS:
		if not guard.can_afford_reaction(REACTION_VERBS[reaction]):
			odds[reaction] = 0.0
		can_react = can_react or float(odds[reaction]) > 0.0
	if not can_react:
		return NONE
	# Salted with the target, so one striker's draws against two bodies differ.
	var drawn := draw(odds, attacker.verb_controller.resolution_rng("clash", target.actor_id))
	record[ContractConditionChecks.EVENT_CTX_MET_BY_FIELD] = drawn
	if drawn != NONE:
		guard.resolve_reaction(REACTION_VERBS[drawn], attacker)
		target.reacted_at_turn = target.turn_count
		_stamp_reaction(target, drawn)
		_announce(target, drawn)
	return drawn


## Whether `striker`'s blow spends an opening on `target`, which then cannot
## react (`OpeningComponent`, RFC 0020 B3).
static func spend_opening(striker: Actor, target: Actor) -> bool:
	return striker.opening_component.spend(target)


## A player dodged this blow by decision, which opens the attacker to it.
static func note_chosen_dodge(attacker: Actor, target: Actor) -> void:
	target.opening_component.record(attacker)


## A player's block turned this blow into a parry, which opens the attacker to it.
## A block that only softens a blow never gets here.
static func note_chosen_block(attacker: Actor, target: Actor) -> void:
	target.opening_component.record(attacker)


## `target` drew a counter to `attacker`'s blow: the pressure on the attacker picks
## what that costs (D-LADDER). Reached only from an authority-resolved strike
## (D-AUTH). A player's chosen parry never comes here; it keeps its fixed stagger.
## `record` takes the pressure, whichever rung it reaches.
static func answer_counter(attacker: Actor, target: Actor, record: Dictionary = {}) -> void:
	var total := pressure(attacker, target)
	record[ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD] = total
	land_rung(attacker, target, total)


## Writes this resolution's record onto its Event's `ctx`. A no-op for a verb that
## never reached a clash, whose spec carries none.
static func stamp(ctx: Dictionary, effective: VerbSpec) -> void:
	if effective.has_meta(META_KEY):
		ctx.merge(effective.get_meta(META_KEY))


## How hard `striker` is pressed when `countering` counters it (D-PRESSURE): the gap
## of `str` over the striker's `con`, weighted, summed over the countering body and
## every other standing hostile that has the striker in its own strike reach. Asked
## by reach at this moment and never by horde group (D-GROUP). A pure read: a
## joining body pays nothing and emits nothing.
static func pressure(striker: Actor, countering: Actor) -> float:
	var total := 0.0
	for body: Actor in _pressers(striker, countering):
		total += _press_of(body, striker)
	return total


## Who `pressure` sums: `countering`, then each peer that joins it, in that order.
static func _pressers(striker: Actor, countering: Actor) -> Array[Actor]:
	var pressers: Array[Actor] = [countering]
	for peer: Actor in countering.peers():
		if peer != striker and _joins(peer, striker):
			pressers.append(peer)
	return pressers


## What `clash_rung_landed` says of one counter: `total`, who pressed, and the rank
## points among them, which an unranked body adds nothing to.
static func _measure(striker: Actor, countering: Actor, total: float) -> Dictionary:
	var contributors: Array[String] = []
	var points := 0
	for body: Actor in _pressers(striker, countering):
		contributors.append(body.actor_id)
		if body is EnemySquare:
			points += (body as EnemySquare).points
	return {"pressure": total, "contributors": contributors, "points": points}


## The highest rung whose threshold `total` reaches.
static func rung_for(total: float) -> String:
	if total >= BACKLASH_PRESSURE:
		return BACKLASH
	if total >= CHIP_PRESSURE:
		return CHIP
	if total >= STUMBLE_PRESSURE:
		return STUMBLE
	return TURNED


## Applies the rung `total` reaches to `striker` and returns it. Announced before it
## is applied, so a chip that ends the fight is still counted in it. Both bodies stand
## in an arena: `react` draws nothing outside one.
static func land_rung(striker: Actor, countering: Actor, total: float) -> String:
	var rung := rung_for(total)
	var turns := Arena.containing(countering).turn_controller
	turns.clash_rung_landed.emit(striker.actor_id, rung, _measure(striker, countering, total))
	_announce(striker, rung)
	match rung:
		STUMBLE:
			stumble(striker, turns)
		CHIP:
			striker.last_hit_from_position = countering.global_position
			StrikeSwing.deal(striker, CHIP_DAMAGE, countering.actor_id, VerbParams.PARRY, "")
			if striker.hp > 0.0:
				stumble(striker, turns)
		BACKLASH:
			var rng := striker.verb_controller.resolution_rng(BACKLASH_TAG, countering.actor_id)
			BacklashRemap.apply(striker, BacklashCatalog.pick(rng), rng)
	return rung


## One action lost. A body the turn clock commits loses its next turn. A driven body
## outside it, such as a soothed one striking from the real-time state machine, never
## has a turn counted and would stumble for good, so it loses one action's worth of
## the run clock instead. Also what a big blow costs its striker
## (`EnemySquare.resolve_turn_attack`), which is no rung and is announced as none.
static func stumble(striker: Actor, turns: TurnBasedCombat) -> void:
	if striker is PlayerActor or turns.should_pause_enemy(striker as EnemySquare):
		striker.stumble()
	else:
		striker.stagger(TimelineClock.interval(striker))


## Whether `body` adds its weight against `striker`. `Actor.peers` has already left
## out the dead.
static func _joins(body: Actor, striker: Actor) -> bool:
	return (
		body is EnemySquare
		and body.disposition_kind() == Actor.DISPOSITION_HOSTILE
		and body.edge_distance_to(striker) <= (body as EnemySquare).strike_reach_px()
	)


static func _press_of(body: Actor, striker: Actor) -> float:
	return (
		_weight_of(body)
		* GapCurve.gap(
			ActorAttributes.effective(body, ActorAttributes.STR),
			ActorAttributes.effective(striker, ActorAttributes.CON)
		)
	)


## The boss's own weight, a ranked body's points, or one body's (D-PRESSURE).
static func _weight_of(body: Actor) -> float:
	if body.actor_id == FloorSpawner.BOSS_ACTOR_ID:
		return BOSS_WEIGHT
	var points := (body as EnemySquare).points if body is EnemySquare else 0
	return points * BODY_WEIGHT if points > 0 else BODY_WEIGHT


## D-REACT's eligibility: standing, unbroken, not under a shock's delay, not already
## spent since the body's last decision, and aware of the striker.
static func _may_react(attacker: Actor, target: Actor) -> bool:
	return (
		not target.is_staggered()
		and not target.is_will_broken()
		and not target.is_shocked()
		and target.reacted_at_turn != target.turn_count
		and _notices(target, attacker)
	)


## D-NOTICE's rule asked of one pair: a hostile notices inside its aggro radius,
## any other driven body inside its perception range, each scaled by how quiet the
## striker is. The same formula as `EnemySquare._nearest_opponent_in_aggro_range`.
static func _notices(target: Actor, striker: Actor) -> bool:
	var radius := 0.0
	if target is EnemySquare:
		radius = (target as EnemySquare).enemy_params.aggro_range
	else:
		radius = target.movement_component.movement_params.perception_range
	return target.edge_distance_to(striker) <= radius * striker.perception_multiplier()


## Leaves `mark` on `body` for every peer to name (`HitFeedbackComponent`).
static func _announce(body: Actor, mark: String) -> void:
	body.clash_mark = Vector2i(body.clash_mark.x + 1, MARKS.find(mark))


## The breadcrumb a chosen dodge or parry leaves, so every peer draws the drawn
## one too. A block has none.
static func _stamp_reaction(target: Actor, reaction: String) -> void:
	match reaction:
		DODGE:
			target.last_dodge_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
		COUNTER:
			target.last_parry_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
