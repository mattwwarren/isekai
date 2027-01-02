class_name ImpactBatch
extends RefCounted


## All decisions read the same post-arrival world. The caller applies the
## health, payment and readiness deltas only after every claim is settled.
static func decide(
	state: Dictionary,
	swings: Dictionary,
	pools: Dictionary,
	spent: Dictionary,
	responses: Dictionary,
	openings: Dictionary,
	stagger: Dictionary
) -> Dictionary:
	var batch := {"hits": {}, "damage": {}, "answers": {}, "rungs": {}, "grants": {}, "used": []}
	var claims := {}
	var actors := {}
	var ids := swings.keys()
	ids.sort()
	for id: String in ids:
		var swing: Dictionary = swings[id]
		var hit := PracticeAim.contact(state, id, swing)
		batch.hits[id] = hit
		hit.damage = 0.0
		hit.outcome = Practice.SHORTFALL if swing.cost == 0 else Practice.EMPTY
		var victim: String = hit.target
		if victim.is_empty():
			continue
		var pair := [id, victim]
		var opened: bool = openings.get(pair, 0) > state.tick
		if opened:
			batch.used.append(pair)
		var defense: Dictionary = responses.get(victim, {})
		if defense.get("kind") == "parry" and _matches(defense, id, swing):
			batch.grants[victim] = id
			hit.outcome = "prevented"
			continue
		for who: String in [id, victim]:
			if not actors.has(who):
				var actor := Actor.new()
				if who == state.actor:
					actor.attributes = Practice.physical(state)
				actors[who] = actor
		var power := (
			Practice.PARAMS.strike.power
			if id == state.actor
			else float(LocalFloorGenerator.hostile_strike_power(0))
		)
		hit.damage = power * StrikeSwing.opposition_multiplier(actors[id], actors[victim])
		hit.outcome = Practice.HIT
		if not opened and not stagger.has(victim) and _eligible(state, spent, id, victim):
			if not claims.has(victim):
				claims[victim] = []
			claims[victim].append(id)
	for victim: String in responses:
		var motion: Dictionary = responses[victim]
		var id: String = motion.striker
		if motion.kind != "dodge" or not swings.has(id) or not _matches(motion, id, swings[id]):
			continue
		if motion.to == motion.from or batch.hits[id].target == victim:
			continue
		# Test the claimed ray against the old square with all other
		# arrivals in place. An interception cannot earn an opening.
		var before := state.duplicate()
		if victim == state.actor:
			before.player = motion.from
		else:
			before.positions = state.positions.duplicate()
			before.positions[victim] = motion.from
		if PracticeAim.contact(before, id, swings[id]).target == victim:
			batch.grants[victim] = id
	for victim: String in claims:
		for id: String in order(state, victim, claims[victim], swings):
			var swing: Dictionary = swings[id]
			var key := "%s:%d:%s" % [id, swing.ordinal, victim]
			var rng := LocalFloorGenerator.keyed_rng(state.seed, swing.window, "reaction", key)
			var odds := Clash.chances("", actors[victim], actors[id])
			for reaction: String in Clash.REACTIONS:
				if not pools[victim].can_spend(_cost(reaction)):
					odds[reaction] = 0.0
			var answer := Clash.draw(odds, rng)
			if answer == Clash.NONE:
				continue
			batch.answers[victim] = {"outcome": answer, "cost": _cost(answer), "striker": id}
			var hit: Dictionary = batch.hits[id]
			if answer == Clash.BLOCK:
				hit.damage *= Practice.PARAMS.block.power
			else:
				hit.damage = 0.0
				hit.outcome = "prevented"
			if answer == Clash.COUNTER:
				var rung := _rung(state, id, victim)
				batch.rungs[id] = rung
				if rung == Clash.CHIP:
					batch.damage[id] = Clash.CHIP_DAMAGE
			break
	for hit: Dictionary in batch.hits.values():
		if hit.damage > 0:
			batch.damage[hit.target] = batch.damage.get(hit.target, 0.0) + hit.damage
	for actor: Actor in actors.values():
		actor.free()
	return batch


static func _eligible(state: Dictionary, spent: Dictionary, id: String, victim: String) -> bool:
	return (
		state.reactions
		and victim != state.actor
		and not spent.has(victim)
		and state.status.get(victim, "") == ""
		and PracticeAim.sees(state, victim, id)
	)


static func _cost(answer: String) -> float:
	return Practice.PARAMS.get_spec(Clash.REACTION_VERBS[answer]).cost


static func _matches(motion: Dictionary, id: String, swing: Dictionary) -> bool:
	return (
		motion.cost > 0 and motion.striker == id and motion.claim == [swing.window, swing.ordinal]
	)


## A null preference selects the original draw stream. Zero means first
## threat on the separate prepared stream. Canonicalize before assigning RNG.
static func order(
	state: Dictionary, victim: String, ids: Array, swings: Dictionary, prefer: Variant = null
) -> Array:
	var keys := PackedStringArray()
	var ranked := ids.duplicate()
	ranked.sort()
	for id: String in ranked:
		keys.append("%s:%d:%d" % [id, swings[id].window, swings[id].ordinal])
	keys.sort()
	var rng := LocalFloorGenerator.keyed_rng(
		state.seed,
		state.tick,
		"claim" if prefer == null else "prepared",
		victim + "/" + ",".join(keys)
	)
	# Sample a permutation without replacement so even an RNG collision
	# cannot leave a prepared tie to lexical order.
	var tie := {}
	if prefer != null:
		var remaining := ranked.duplicate()
		for index in ranked.size():
			var picked: String = remaining.pop_at(rng.randi_range(0, remaining.size() - 1))
			tie[picked] = index
	var seen := {}
	var preferred := {}
	for id: String in ranked:
		if prefer == null:
			tie[id] = rng.randi()
			seen[id] = swings[id].recognized.get(victim, state.tick)
			preferred[id] = false
		else:
			var cue: Dictionary = swings[id].cues[victim]
			seen[id] = cue.tick
			preferred[id] = cue.side == prefer
	ranked.sort_custom(
		func(a, b):
			if preferred[a] != preferred[b]:
				return preferred[a]
			return tie[a] < tie[b] if seen[a] == seen[b] else seen[a] < seen[b]
	)
	return ranked


static func _rung(state: Dictionary, striker: String, counter: String) -> String:
	var pressure := 0.0
	var constitution: float = state.con if striker == state.actor else ActorAttributes.NEUTRAL
	var origin := PracticeAim.position(state, striker)
	for id: String in state.hp.keys() + [state.actor]:
		if id == striker or not PracticeAim.alive(state, id):
			continue
		var hostile := Practice.enemy(state, id) != Practice.enemy(state, striker)
		if (
			id != counter
			and not (
				hostile
				and PracticeAim.in_reach(
					state, origin, PracticeAim.position(state, id), Practice.PARAMS.strike.range
				)
			)
		):
			continue
		var strength: float = state.str if id == state.actor else ActorAttributes.NEUTRAL
		pressure += Clash.BODY_WEIGHT * GapCurve.gap(strength, constitution)
	return Clash.rung_for(pressure)


static func reach(drifting: bool) -> float:
	if not drifting:
		return Practice.PARAMS.strike.range
	var spec: VerbSpec = Practice.PARAMS.strike.duplicate()
	BacklashRemap.apply_drift(spec, {"drift": drift().magnitude})
	return spec.range


static func drift() -> Dictionary:
	for entry: Dictionary in BacklashCatalog.canned():
		if entry.op == ContractBacklashChecks.OP_AIM_DRIFT:
			return entry
	return {}
