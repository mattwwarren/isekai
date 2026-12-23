class_name BacklashRemap
extends RefCounted

## What a dark-energy backfire actually does to the next few verbs (D-BACKLASH):
## the panel shuffles, one verb comes out as another, or the aim goes wide — and
## then it stops, which is the half that makes a backlash a loss of control
## rather than a punishment.
##
## Stateless and built per resolution, like `RedRoll` and `EffectInterpreter`.
## Every piece of state lives on the `Actor` it is handed (the replicated
## `active_backlash_*` fields), so this holds neither the actor nor the arena
## between calls and `VerbController` owns no remap logic of its own.

## Where the shuffled verb table lives inside `active_backlash_data`, and where
## `remap_aim` records the drift it applied. `VerbController` folds the recorded
## drift onto the resolving verb's `range`, the same way woozy folds
## `cooldown_turns` — a body that cannot line the shot up cannot reach as far.
const MAPPING_KEY := "mapping"
const DRIFT_KEY := "drift"


## Stamps a drawn backlash onto `actor`, its deadline included. `rng` is the same
## seeded stream the backfire drew the backlash from, so the panel-shuffle
## permutation replays identically on the authority and every peer — an unseeded
## shuffle would desync the two even when `red.backlash_id` matched everywhere.
static func apply(actor: Actor, backlash: Dictionary, rng: RandomNumberGenerator) -> void:
	if actor == null or backlash.is_empty():
		return
	var op := str(backlash.get("op", ""))
	var data := backlash.duplicate(true)
	if op == ContractBacklashChecks.OP_PANEL_SHUFFLE:
		data[MAPPING_KEY] = shuffled_mapping(_verbs_for(actor), rng)
	actor.active_backlash_id = str(backlash.get("id", ""))
	actor.active_backlash_op = op
	actor.active_backlash_data = data
	# D-BACKLASH: a bounded number of the body's own turns, counted on the body
	# itself so it holds with or without an `Arena` and across fights.
	actor.active_backlash_until_turn = actor.turns_taken + int(backlash.get("duration_turns", 1))


## A derangement-ish permutation of the verb list, drawn from `rng` alone —
## Fisher-Yates over a copy, then paired positionally against the original. A
## verb that happens to map to itself is left as is: the shuffle is a scrambled
## panel, not a guarantee that every button lies.
static func shuffled_mapping(verbs: Array, rng: RandomNumberGenerator) -> Dictionary:
	var shuffled: Array = verbs.duplicate()
	for index in range(shuffled.size() - 1, 0, -1):
		var swap := rng.randi_range(0, index)
		var held: Variant = shuffled[index]
		shuffled[index] = shuffled[swap]
		shuffled[swap] = held
	var mapping: Dictionary = {}
	for index in verbs.size():
		mapping[str(verbs[index])] = str(shuffled[index])
	return mapping


## What the press actually comes out as. Unchanged for every actor carrying no
## backlash, which is nearly all of them.
static func remap_verb(actor: Actor, verb: String) -> String:
	if actor == null:
		return verb
	match actor.active_backlash_op:
		ContractBacklashChecks.OP_PANEL_SHUFFLE:
			var mapping: Variant = actor.active_backlash_data.get(MAPPING_KEY, {})
			if typeof(mapping) != TYPE_DICTIONARY:
				return verb
			return str((mapping as Dictionary).get(verb, verb))
		ContractBacklashChecks.OP_VERB_SUBSTITUTE:
			if verb == str(actor.active_backlash_data.get("from", "")):
				return str(actor.active_backlash_data.get("to", verb))
			return verb
		_:
			return verb


## Records the drift the aim is carrying. A duplicate rather than the caller's
## own dictionary: an aim is built fresh per press on the client and re-read on
## the authority, and mutating it in place would leave the drift on a dictionary
## the caller still thinks it owns.
static func remap_aim(actor: Actor, aim: Dictionary) -> Dictionary:
	if actor == null or actor.active_backlash_op != ContractBacklashChecks.OP_AIM_DRIFT:
		return aim
	var drifted := aim.duplicate()
	drifted[DRIFT_KEY] = float(actor.active_backlash_data.get("magnitude", 0.0))
	return drifted


## How much of this actor's reach the drift is eating, as a fraction in [0, 1].
## Zero for every aim that carries no drift.
static func drift_of(aim: Dictionary) -> float:
	return clampf(float(aim.get(DRIFT_KEY, 0.0)), 0.0, 1.0)


## A drifting aim cannot line the shot up, so it costs reach — mutates
## `effective.range` in place, the same pattern `VerbController._apply_woozy`
## already uses for its own per-resolution fold. A no-op for every aim that
## carries no drift.
static func apply_drift(effective: VerbSpec, aim: Dictionary) -> void:
	var drift := drift_of(aim)
	if drift > 0.0:
		effective.range *= maxf(0.0, 1.0 - drift)


## Clears the backlash once the body has taken its turns, restoring the
## unshuffled mapping. Called at resolve entry, so the first verb past the
## deadline is already clean.
static func expire_if_due(actor: Actor) -> void:
	if actor == null or actor.active_backlash_op.is_empty():
		return
	if actor.turns_taken >= actor.active_backlash_until_turn:
		clear(actor)


## One of the body's own turns that the clock does not count (D-BACKLASH): an
## action its real-time state machine took. Brings the deadline one turn closer.
static func spend_off_clock_turn(actor: Actor) -> void:
	if actor == null or actor.active_backlash_op.is_empty():
		return
	actor.active_backlash_until_turn -= 1
	expire_if_due(actor)


static func clear(actor: Actor) -> void:
	actor.active_backlash_id = ""
	actor.active_backlash_op = ""
	actor.active_backlash_data = {}
	actor.active_backlash_until_turn = 0


## The thirteen, read off the actor's own verb table rather than re-listed here —
## D-VERBS keeps one copy of that list on this side and `VerbParams` owns it.
static func _verbs_for(actor: Actor) -> Array:
	if actor == null or actor.verb_controller == null:
		return []
	return actor.verb_controller.verb_params.verbs()
