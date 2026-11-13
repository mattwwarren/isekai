class_name StatModifiers
extends RefCounted

## Timed `attr.*` and `resource.*` effects (RFC 0012 B6): what a fired skill's
## `{"turns": n}` effect on an attribute or a resource maximum does to the body,
## and the n of the body's own turns it lasts (D-TICKS in ARCHITECTURE.md:
## counted in `Actor.turns_taken`, never in milliseconds).
##
## Every live modifier is one entry of `Actor.stat_modifiers`,
## `{skill, effect, target, delta, until_turn}`, keyed on the body and never on a
## peer (D-SAME in ARCHITECTURE.md). An attribute
## entry never touches `Actor.attributes`, which the refresh frame replaces whole:
## `ActorAttributes.effective` reads the stored base plus the live deltas, so its
## restore is exact by construction. A resource entry moves `hp_max`, `will_max`
## or the mana or body maximum (`mana_params.max_mana`, `body_params.max_body`) by
## the delta it records, the `apply_vitals` discipline, and its expiry subtracts
## exactly that delta again.
## A current value is clamped down under a shrunk maximum and never raised.
##
## Static, like `BacklashRemap` and `ActorAttributes`: `Actor` and `PlayerActor`
## are at gdlint's public-method ceiling, and every piece of state lives on the
## body. Every write reassigns the list rather than editing it in place, because
## a `MultiplayerSynchronizer` watches the property, not the Array behind it.
## `set_timed` is the one writer that is not a fired skill's: the rider a landed
## typed blow attaches (RFC 0014 B1).
## Every write is the authority's: a null actor and a replica
## (`ActorAttributes.is_replica`) are no-ops, the list reaching a client by
## replication (D-AUTH). Emits no Event and logs nothing: the Event a firing verb
## submits is unchanged, so a replay without these skills is byte-identical.

const ATTR_PREFIX := "attr."
const HP_MAX_TARGET := "resource.hp.max"
const WILL_MAX_TARGET := "resource.will.max"
const MANA_MAX_TARGET := "resource.mana.max"
## RFC 0015 B1, proposal D-GROWPOOL: the body pool's maximum, the same number the
## contract's `resource.body.max` addresses.
const BODY_MAX_TARGET := "resource.body.max"
const PREPARED_SKILL_KEY := "skill"
const PREPARED_EFFECT_KEY := "effect"
const PREPARED_TARGET_KEY := "target"
const PREPARED_OP_KEY := "op"
const PREPARED_VALUE_KEY := "value"
const PREPARED_TURNS_KEY := "turns"
const ENTRY_SKILL_KEY := "skill"
const ENTRY_EFFECT_KEY := "effect"
const ENTRY_TARGET_KEY := "target"
const ENTRY_DELTA_KEY := "delta"
const ENTRY_UNTIL_TURN_KEY := "until_turn"
## The resource targets the game has a field for. The two `regen` targets stay
## regen targets are not maxima: they are per-turn restores (`REGEN_TARGETS`),
## and their `delta` is per turn, so a reversal is a no-op.
const RESOURCE_TARGETS := [HP_MAX_TARGET, WILL_MAX_TARGET, MANA_MAX_TARGET, BODY_MAX_TARGET]
## RFC 0015 B5 (#984): per-own-turn restores, applied by `RegenTick` on each advance.
const HP_REGEN_TARGET := "resource.hp.regen"
const WILL_REGEN_TARGET := "resource.will.regen"
const REGEN_TARGETS := [HP_REGEN_TARGET, WILL_REGEN_TARGET]
## The most live entries one body keeps: the sync budget's worst case
## (`test_player_sync_budget.gd`). `_cap` drops the oldest past it.
const MAX_ENTRIES := 8
## Mirror of `oracle/isekai_oracle/skills/clamps.py`'s `_ATTR_CLAMP`: an attribute
## is nudged by an `add` inside (-5.0, 10.0), never multiplied (the game half of
## D-NET in ARCHITECTURE.md). D-SPLIT keeps the
## two runtimes independent, so retuning either side means retuning both. The
## resource and duration bounds are the oracle gate's alone and are not mirrored.
const ATTR_ADD_MIN := -5.0
const ATTR_ADD_MAX := 10.0
const RESOURCE_OPS := ["add", "mul"]
## No timed modifier, and no reversal of one, takes a maximum below this.
const MAXIMUM_FLOOR := 1.0


## What `effect`, the `index`th of skill `skill_id`'s effects, would apply at
## proficiency `scale`: `{skill, effect, target, op, value, turns}` with `value`
## already scaled toward neutral (`EffectInterpreter.scale_toward_neutral`, the
## oracle scaling drawbacks too) and an attribute's `value` clamped to the
## `_ATTR_CLAMP` mirror. No delta and no deadline: a resource delta is read off
## the body's current maximum in `apply`. `{}` for anything else: a form, a verb
## or regen target, an attribute `mul` or `set`, a resource `set`, an `instant`
## or `while` duration, and a `when` that does not hold against `ctx` and `world`
## (`MotifMatcher.evaluate_condition`, read once, at fire time).
static func prepare(
	skill_id: String, index: int, effect: Variant, scale: float, ctx: Dictionary, world: Dictionary
) -> Dictionary:
	if typeof(effect) != TYPE_DICTIONARY or (effect as Dictionary).has("form"):
		return {}
	var simple: Dictionary = effect
	var target := str(simple.get("target", ""))
	var op := str(simple.get("op", ""))
	var turns := _turns_of(simple.get("duration"))
	if not _applies(target, op) or turns <= 0:
		return {}
	var when: Variant = simple.get("when")
	if when != null and not MotifMatcher.evaluate_condition(when, ctx, world):
		return {}
	var value := EffectInterpreter.scale_toward_neutral(float(simple.get("value", 0.0)), op, scale)
	if target.begins_with(ATTR_PREFIX):
		value = clampf(value, ATTR_ADD_MIN, ATTR_ADD_MAX)
	if target in REGEN_TARGETS and value <= 0.0:
		return {}
	return {
		PREPARED_SKILL_KEY: skill_id,
		PREPARED_EFFECT_KEY: index,
		PREPARED_TARGET_KEY: target,
		PREPARED_OP_KEY: op,
		PREPARED_VALUE_KEY: value,
		PREPARED_TURNS_KEY: turns,
	}


## Applies `prepared` (`prepare` results, in ledger then effect order) to
## `actor`. A (skill, effect) pair already live only has its deadline moved, so a
## re-fire refreshes rather than stacks. A new entry lasts until
## `turns_taken + turns`, the `BacklashRemap.apply` convention: read before this
## decision's own turn is counted, so the turn it fires on is the first of its n
## (D-COOLDOWN's reading). Called from `VerbController._resolve` on the same
## "only if `_apply` is reached" gate the skill's mana cost uses.
static func apply(actor: Actor, prepared: Array) -> void:
	if actor == null or prepared.is_empty() or ActorAttributes.is_replica(actor):
		return
	var entries: Array = actor.stat_modifiers.duplicate(true)
	for modifier: Dictionary in prepared:
		var until_turn := actor.turns_taken + int(modifier[PREPARED_TURNS_KEY])
		var live := _index_of(
			entries, str(modifier[PREPARED_SKILL_KEY]), int(modifier[PREPARED_EFFECT_KEY])
		)
		if live >= 0:
			entries[live][ENTRY_UNTIL_TURN_KEY] = until_turn
			continue
		var target := str(modifier[PREPARED_TARGET_KEY])
		var delta := float(modifier[PREPARED_VALUE_KEY])
		if target in RESOURCE_TARGETS:
			var current := _maximum(actor, target)
			var wanted := (
				current * delta if str(modifier[PREPARED_OP_KEY]) == "mul" else current + delta
			)
			delta = _move_maximum(actor, target, wanted - current)
		(
			entries
			. append(
				{
					ENTRY_SKILL_KEY: str(modifier[PREPARED_SKILL_KEY]),
					ENTRY_EFFECT_KEY: int(modifier[PREPARED_EFFECT_KEY]),
					ENTRY_TARGET_KEY: target,
					ENTRY_DELTA_KEY: delta,
					ENTRY_UNTIL_TURN_KEY: until_turn,
				}
			)
		)
	actor.stat_modifiers = _cap(actor, entries)


## The writer a blow's rider uses (RFC 0014 B1, `BlowRider`): one `attr.*` entry
## on `actor`, keyed on (`skill`, `index`) as `apply` keys its own, lasting until
## `turns_taken + turns`. Unlike `apply`, a (skill, effect) pair already live takes
## the larger of the two deltas (both are negative, so the more negative wins: the
## larger strength) and always has its deadline reset to this one. It does not
## clamp: `BlowRider` bounds the delta before it gets here, and `prepare`, which
## holds the other clamp, is not called. The entry is the same five keys `apply`
## writes. A null actor and a replica are no-ops, as everywhere in this class.
static func set_timed(
	actor: Actor, skill: String, index: int, target: String, delta: float, turns: int
) -> void:
	if actor == null or ActorAttributes.is_replica(actor):
		return
	var entries: Array = actor.stat_modifiers.duplicate(true)
	var until_turn := actor.turns_taken + turns
	var live := _index_of(entries, skill, index)
	if live >= 0:
		entries[live][ENTRY_DELTA_KEY] = minf(float(entries[live][ENTRY_DELTA_KEY]), delta)
		entries[live][ENTRY_UNTIL_TURN_KEY] = until_turn
	else:
		(
			entries
			. append(
				{
					ENTRY_SKILL_KEY: skill,
					ENTRY_EFFECT_KEY: index,
					ENTRY_TARGET_KEY: target,
					ENTRY_DELTA_KEY: delta,
					ENTRY_UNTIL_TURN_KEY: until_turn,
				}
			)
		)
	actor.stat_modifiers = _cap(actor, entries)


## Drops every entry whose deadline the body's own turn count has reached, in
## list order, reversing each resource delta. Called by `TimelineClock.advance`,
## the one place `turns_taken` moves, so a body no clock advances keeps its
## modifiers.
static func expire_due(actor: Actor) -> void:
	if actor == null or actor.stat_modifiers.is_empty() or ActorAttributes.is_replica(actor):
		return
	var kept: Array = []
	for entry: Dictionary in actor.stat_modifiers:
		if int(entry[ENTRY_UNTIL_TURN_KEY]) <= actor.turns_taken:
			_reverse(actor, entry)
		else:
			kept.append(entry)
	if kept.size() != actor.stat_modifiers.size():
		actor.stat_modifiers = kept


## Reverses every entry and empties the list: a death keeps nothing but the kept
## skill (D-DEATH).
static func clear(actor: Actor) -> void:
	if actor == null or actor.stat_modifiers.is_empty() or ActorAttributes.is_replica(actor):
		return
	for entry: Dictionary in actor.stat_modifiers:
		_reverse(actor, entry)
	actor.stat_modifiers = []


## The sum of every live delta on attribute `key`, 0.0 for none.
static func attribute_delta(actor: Actor, key: String) -> float:
	var target := ATTR_PREFIX + key
	var total := 0.0
	for entry: Dictionary in actor.stat_modifiers:
		if str(entry[ENTRY_TARGET_KEY]) == target:
			total += float(entry[ENTRY_DELTA_KEY])
	return total


## Whether any live entry is on attribute `key`.
static func modifies(actor: Actor, key: String) -> bool:
	var target := ATTR_PREFIX + key
	for entry: Dictionary in actor.stat_modifiers:
		if str(entry[ENTRY_TARGET_KEY]) == target:
			return true
	return false


## Whether `op` on `target` is one this ticket applies: an `add` on one of the
## six attributes, or an `add` or `mul` on a maximum the game has a field for.
static func _applies(target: String, op: String) -> bool:
	if target.begins_with(ATTR_PREFIX):
		return op == "add" and target.substr(ATTR_PREFIX.length()) in ActorAttributes.ATTRIBUTE_KEYS
	if target in REGEN_TARGETS:
		return op == "add"
	return target in RESOURCE_TARGETS and op in RESOURCE_OPS


## Keeps the newest `MAX_ENTRIES` of `entries`, dropping the oldest in list order
## and reversing each dropped entry, so a dropped maximum gives its delta back.
static func _cap(actor: Actor, entries: Array) -> Array:
	while entries.size() > MAX_ENTRIES:
		var dropped: Dictionary = entries.pop_front()
		_reverse(actor, dropped)
	return entries


## A `{"turns": n}` duration's n inside the contract's range, or 0 for `instant`,
## `while` and anything else.
static func _turns_of(duration: Variant) -> int:
	if typeof(duration) != TYPE_DICTIONARY:
		return 0
	var raw: Variant = (duration as Dictionary).get("turns")
	if not ContractChecks.is_integer(raw):
		return 0
	var turns := int(raw)
	if turns < ContractLoader.DURATION_TURNS_MIN or turns > ContractLoader.DURATION_TURNS_MAX:
		return 0
	return turns


static func _index_of(entries: Array, skill_id: String, index: int) -> int:
	for position: int in entries.size():
		var entry: Dictionary = entries[position]
		if str(entry[ENTRY_SKILL_KEY]) == skill_id and int(entry[ENTRY_EFFECT_KEY]) == index:
			return position
	return -1


static func _reverse(actor: Actor, entry: Dictionary) -> void:
	var target := str(entry[ENTRY_TARGET_KEY])
	if target in RESOURCE_TARGETS:
		_move_maximum(actor, target, -float(entry[ENTRY_DELTA_KEY]))


static func _maximum(actor: Actor, target: String) -> float:
	match target:
		HP_MAX_TARGET:
			return actor.hp_max
		WILL_MAX_TARGET:
			return actor.will_max
		BODY_MAX_TARGET:
			return actor.body_component.body_params.max_body
		_:
			return actor.mana_component.mana_params.max_mana


## Moves `target`'s maximum by `delta`, floored at `MAXIMUM_FLOOR`, clamps the
## current value down under it, and returns the change actually made. Another
## writer (the scar cut, the downed ceiling, `apply_vitals`) can move a maximum
## while an entry is live, so the reversal floors too.
static func _move_maximum(actor: Actor, target: String, delta: float) -> float:
	var before := _maximum(actor, target)
	var after := maxf(MAXIMUM_FLOOR, before + delta)
	match target:
		HP_MAX_TARGET:
			actor.hp_max = after
			actor.hp = minf(actor.hp, after)
		WILL_MAX_TARGET:
			actor.will_max = after
			actor.will = minf(actor.will, after)
		BODY_MAX_TARGET:
			actor.body_component.body_params.max_body = after
			actor.body_component.current = minf(actor.body_component.current, after)
		_:
			actor.mana_component.mana_params.max_mana = after
			actor.mana_component.current = minf(actor.mana_component.current, after)
	return after - before
