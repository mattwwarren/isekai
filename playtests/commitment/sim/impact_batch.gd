class_name ImpactBatch
extends RefCounted


## All decisions read the same post-arrival world. The caller applies the
## health, payment and readiness deltas only after every claim is settled.
static func decide(
	state: Dictionary, swings: Dictionary, pools: Dictionary, spent: Dictionary
) -> Dictionary:
	var batch := {"hits": {}, "damage": {}, "answers": {}, "rungs": {}}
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
		for who: String in [id, victim]:
			if not actors.has(who):
				var actor := Actor.new()
				if who == state.actor:
					actor.attributes = {"str": state.str, "dex": state.dex}
				actors[who] = actor
		var power := (
			Practice.PARAMS.strike.power
			if id == state.actor
			else float(LocalFloorGenerator.hostile_strike_power(0))
		)
		hit.damage = power * StrikeSwing.opposition_multiplier(actors[id], actors[victim])
		hit.outcome = Practice.HIT
		if _eligible(state, spent, id, victim):
			if not claims.has(victim):
				claims[victim] = []
			claims[victim].append(id)
	for victim: String in claims:
		for id: String in _order(state, victim, claims[victim], swings):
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


## Equal priority. Earlier recognition wins. The tie stream names the
## canonical set, so changing dictionary insertion order changes nothing.
static func _order(state: Dictionary, victim: String, ids: Array, swings: Dictionary) -> Array:
	var keys := PackedStringArray()
	for id: String in ids:
		keys.append("%s:%d:%d" % [id, swings[id].window, swings[id].ordinal])
	keys.sort()
	var rng := LocalFloorGenerator.keyed_rng(
		state.seed, state.tick, "claim", victim + "/" + ",".join(keys)
	)
	var tie := {}
	var seen := {}
	for id: String in ids:
		tie[id] = rng.randi()
		seen[id] = swings[id].recognized.get(victim, state.tick)
	ids.sort_custom(func(a, b): return tie[a] < tie[b] if seen[a] == seen[b] else seen[a] < seen[b])
	return ids


static func _rung(state: Dictionary, striker: String, counter: String) -> String:
	var pressure := 0.0
	var origin := PracticeAim.position(state, striker)
	for id: String in state.hp.keys() + [state.actor]:
		if id == striker or not PracticeAim.alive(state, id):
			continue
		var hostile: bool = (id == state.actor) != (striker == state.actor)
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
		pressure += Clash.BODY_WEIGHT * GapCurve.gap(strength, ActorAttributes.NEUTRAL)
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
