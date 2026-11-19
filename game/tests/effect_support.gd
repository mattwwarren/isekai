class_name EffectSupport
extends RefCounted

## Typed-effect builders shared by the suites that grant a skill carrying a
## damage type. Not a test suite itself; `scripts/game-tests.sh` excludes it.
## Lives apart from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`. Promoted from `test_blow_rider.gd`, where the same two
## builders were private (RFC 0015 B3).


## `verb.strike.power` times `power`, typed `damage_type` unless that is empty.
static func strike_effect(damage_type: String, power: float = 1.0) -> Dictionary:
	var extra := {ContractVocabulary.DAMAGE_TYPE_FIELD: damage_type} if damage_type != "" else {}
	return effect("verb.strike.power", "mul", power, extra)


## One effect row in the skill contract's shape: `target`, `op`, `value`, with
## `when` null and `duration` instant; `extra` lands last.
static func effect(
	target: String, op: String, value: Variant, extra: Dictionary = {}
) -> Dictionary:
	var row := {"target": target, "op": op, "value": value, "when": null, "duration": "instant"}
	for key in extra:
		row[key] = extra[key]
	return row


## A `{"turns": turns}` simple effect on `target` (RFC 0012 B6, shared since RFC 0015 B5).
static func timed(target: String, op: String, value: float, turns: int) -> Dictionary:
	return {"target": target, "op": op, "value": value, "when": null, "duration": {"turns": turns}}


## A timed per-turn regeneration of `pool` (`hp` or `will`), `value` per own turn.
static func regen(pool: String, value: float, turns: int) -> Dictionary:
	return timed("resource.%s.regen" % pool, "add", value, turns)


## A `chain` form (RFC 0015 B5): `to` is discounted while an own `from` is recent.
static func chain(from: String, to: String, window_turns: int) -> Dictionary:
	return {"form": "chain", "from": from, "to": to, "window_turns": window_turns}


## A `convert` form (RFC 0015 B5): `ratio` of the `from` pool's loss moves to `to`.
static func convert(from: String, to: String, ratio: float) -> Dictionary:
	return {"form": "convert", "from": from, "to": to, "ratio": ratio}


## An `aura` form (RFC 0015 B5): bodies within `radius` px shift by `delta` disposition.
static func aura(radius: float, delta: float, when: Variant = null) -> Dictionary:
	return {"form": "aura", "radius": radius, "disposition_delta": delta, "when": when}


## A `verb.dodge.range` add effect of `value` (RFC 0016 B3 hold tests).
static func range_effect(value: float) -> Dictionary:
	return effect("verb.dodge.range", "add", value)


## Grants a full-proficiency skill with `costs.mana` when `mana > 0`, and the motif
## `trigger` when it is not empty (the default `make_skill` trigger otherwise). Returns
## the `apply_grant` result; the caller asserts it.
static func grant_costed(
	actor: Actor, skill_id: String, effects: Array, mana := 0.0, trigger := ""
) -> bool:
	var overrides := {"id": skill_id, "proficiency": 100.0}
	if mana > 0.0:
		overrides["costs"] = {"mana": mana}
	if trigger != "":
		overrides["trigger"] = trigger
	return SkillLedger.apply_grant(
		actor.actor_id, TestSupport.make_effect_skill(effects, overrides)
	)


## Sets the run level and seeds `player`'s armed hand from what it holds, with no priming
## dodges. The armed cap is `ArmedCap.BASE` 2 plus one per five levels past the first.
static func seed_hand(arena: Arena, player: PlayerActor, level: int) -> bool:
	arena.run_state.level = level
	return arena.run_state._seed_armed_for(player)


## Primes `dodge_burst` on `player`, then sets the run level and seeds the armed hand.
static func prime_and_seed(arena: Arena, player: PlayerActor, level: int) -> bool:
	TestSupport.prime_dodge_burst(player)
	return seed_hand(arena, player, level)


## One press of `verb` on `actor` with its cooldowns cleared first, so the gate cannot
## refuse it. Returns the Event. A dodge that needs the pools reset too is
## `TestSupport.resolve_dodge`.
static func press(actor: Actor, verb: String, aim := {}) -> Dictionary:
	actor.cooldowns.clear()
	return actor.verb_controller.resolve(verb, aim)


## `effective_spec` for a plain, unheld resolution of `verb` on `actor`.
static func read_effective(actor: Actor, verb: String) -> Dictionary:
	return EffectInterpreter.effective_spec(
		actor, verb, actor.verb_controller.verb_params.get_spec(verb), TestSupport.make_ctx()
	)


## Primes `dodge_burst` on `actor`, then grants `effects` as a skill, so no priming
## dodge fires it. Returns whether the grant was accepted.
static func prime_and_grant(actor: Actor, effects: Array, overrides := {}) -> bool:
	TestSupport.prime_dodge_burst(actor)
	return SkillLedger.apply_grant(
		actor.actor_id, TestSupport.make_effect_skill(effects, overrides)
	)


## Applies `effects` to `actor` as `skill_id` at `scale`, the way `VerbController`
## does on a fire: `StatModifiers.prepare` per effect (no ctx, no world), then
## `apply`. Promoted from `test_live_forms_regen.gd` (RFC 0018 H2).
static func apply_effects(actor: Actor, skill_id: String, effects: Array, scale := 1.0) -> void:
	var prepared: Array = []
	for index: int in effects.size():
		var entry := StatModifiers.prepare(skill_id, index, effects[index], scale, {}, {})
		if not entry.is_empty():
			prepared.append(entry)
	StatModifiers.apply(actor, prepared)
