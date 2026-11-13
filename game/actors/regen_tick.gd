class_name RegenTick
extends RefCounted

## RFC 0015 B5 (#984): one own turn's regeneration. Each live `resource.hp.regen`
## or `resource.will.regen` entry in `Actor.stat_modifiers` adds its per-turn
## `delta` to the pool, capped at its maximum. An hp restore needs hp above zero, so
## a downed body is never raised by regen (the downed ceiling is not regen's to lift).
## `TimelineClock.advance` calls this before `StatModifiers.expire_due`, so a
## three-turn entry restores on advances 1, 2 and 3 and expires on the third.
## Nearest sibling: `HazardTick`, another per-turn static applier on the authority.
## Authority only (a replica is a no-op); no clock, no rng (D-WALL, D-TICKS).


static func apply(body: Actor) -> void:
	if body == null or body.stat_modifiers.is_empty() or ActorAttributes.is_replica(body):
		return
	for entry: Dictionary in body.stat_modifiers:
		var target := str(entry[StatModifiers.ENTRY_TARGET_KEY])
		var delta := float(entry[StatModifiers.ENTRY_DELTA_KEY])
		if target == StatModifiers.HP_REGEN_TARGET and body.hp > 0.0:
			body.hp = minf(body.hp_max, body.hp + delta)
		elif target == StatModifiers.WILL_REGEN_TARGET and body.hp > 0.0:
			body.will = minf(body.will_max, body.will + delta)
