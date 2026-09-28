class_name EffectInterpreter
extends RefCounted

## Where a granted skill stops being a document and starts changing the game.
##
## `VerbController.resolve` hands this the verb's authored `VerbSpec` and gets
## back an effective copy, the extra mana any skill that fired charges, and
## the ids of the skills that fired. Nothing else in the pipeline changes: the
## gate, the apply and the Event all read the effective spec as though it had
## been the authored one.
##
## Stateless and built per resolution, like `Attack` — the returned spec is a
## duplicate, so a fold lasts exactly one verb and the shared `verb_params`
## resource is never edited.
##
## A3: the trigger window is the actor's *already-submitted* history. The verb
## in flight is not spliced into its own trigger's window, because at the point
## effects must apply the game has not decided that verb's outcome yet, and
## several shipped motifs gate on `outcome`. A pattern that completes on this
## resolution therefore fires on the next qualifying one.
##
## A4: only `verb.<verb>.*` targets are folded this ticket. `resource.*` and
## `attr.*` targets, and the chain/convert/aura forms, stay schema-valid and
## unapplied.
##
## Composition order (B3, D-VERBMOD): base spec -> verb modifier -> skill effects
## in `SkillLedger.skills_for` order -> the per-resolution backlash and
## exhaustion adjustments `VerbController` already makes. The verb modifier is
## the proficiency layer, and it goes underneath the skills because D-CREDIT puts
## proficiency there ("even before any generated skill exists"). The order is a
## real choice rather than a convention: `add` commutes with `add` but not with
## `mul` or `set`, so modifier-first means a skill's multiplier scales the
## *trained* value and a skill's `set` is an absolute a proficiency offset cannot
## shift. It is also not re-scaled by `effect_scale_for_proficiency` — the oracle
## already derived it from proficiency, and scaling it here would apply
## proficiency twice.

## Mirror of `oracle/isekai_oracle/domain/skill_progress.py`'s
## EFFECT_SCALE_MIN / EFFECT_SCALE_MAX. D-SPLIT keeps the two runtimes
## independent, so retuning either side means retuning both — the same standing
## arrangement `balance/stats.py` has with `game/resources/*.gd`.
const EFFECT_SCALE_MIN := 0.6
const EFFECT_SCALE_MAX := 1.0
const PCT_SCALE := 100.0
## `scale_toward_neutral`'s two neutrals: the least powerful *legal* value for
## each op, so any scale in [0, 1] lands inside the clamp.
const NEUTRAL_MULTIPLIER := 1.0
const NEUTRAL_ADDEND := 0.0
const MS_PER_TURN := 700.0
## `VerbSpec`'s two integer columns, rounded after scaling rather than truncated
## so a fold cannot lose a millisecond to the cast alone.
const INT_FIELDS := ["window_ms", "cooldown_ms"]
## Contract fields accepted by the game layer. `cooldown_turns` is translated
## to the existing millisecond resource column until the resource is migrated.
const FIELDS := ["cost", "window_ms", "range", "cooldown_ms", "cooldown_turns", "power"]


## `{"spec": VerbSpec, "skill_mana_cost": float, "fired_skill_ids": Array}`.
## Called on the authority only, from inside `resolve`. The returned spec is the
## composition order in the class docstring, run top to bottom.
static func effective_spec(
	actor: Actor, verb: String, base_spec: VerbSpec, ctx: Dictionary
) -> Dictionary:
	var folded := apply_verb_modifier(base_spec, verb, actor.verb_controller.verb_modifiers)
	# The verb's real cost once proficiency is in it, captured before the loop
	# for the gate below.
	var proficient_cost := folded.cost
	var fired_skill_ids: Array = []
	var skill_mana_cost := 0.0
	for skill: Dictionary in SkillLedger.skills_for(actor.actor_id):
		if not _trigger_matches(actor, skill):
			continue
		var cost := _mana_cost(skill)
		# Checked against the verb's own cost unmodified *by skills*, not against
		# one a skill earlier in this loop may already have changed: the question
		# is "can this actor afford this verb plus this skill", and answering it
		# against a moving number would make the verdict depend on ledger order.
		# The verb modifier is already in it, because a trained verb's real cost
		# is the modified one.
		if not actor.mana_component.can_spend(proficient_cost + cost):
			actor.last_skill_mana_gate_fail_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
			actor.last_skill_mana_gate_fail_id = str(skill["id"])
			continue
		var scale := effect_scale_for_proficiency(float(skill.get("proficiency", 0.0)))
		for effect: Variant in skill.get("effects", []):
			_fold(folded, verb, effect, scale, ctx)
		skill_mana_cost += cost
		fired_skill_ids.append(str(skill["id"]))
		actor.last_skill_fired_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
		actor.last_skill_fired_id = str(skill["id"])
	return {
		"spec": folded,
		"skill_mana_cost": skill_mana_cost,
		"fired_skill_ids": fired_skill_ids,
	}


## The proficiency layer: one additive, unscaled offset per column, laid over a
## *copy* of the authored spec. Always returns a duplicate, so the per-actor
## `VerbParams` is never the thing that moves and a RunState survival upgrade or
## a DebugLoadout write to the base still composes with it rather than being
## clobbered by a base-plus-bonus write (the lesson `apply_vitals` documents).
##
## `modifiers` is the whole stored set (`VerbController.verb_modifiers`), keyed
## by verb, so a caller hands it straight across instead of picking the entry out
## first. An absent verb, an absent column and a malformed entry all layer
## nothing.
##
## Each result is floored at 0.0: a negative cost would refund mana on every
## press, and the same floor covers a base the oracle has not seen. The magnitude
## clamp itself belongs to the oracle (A3), not here.
static func apply_verb_modifier(
	base_spec: VerbSpec, verb: String, modifiers: Dictionary
) -> VerbSpec:
	var layered: VerbSpec = base_spec.duplicate(true)
	var offsets: Variant = modifiers.get(verb)
	if typeof(offsets) != TYPE_DICTIONARY:
		return layered
	var deltas: Dictionary = offsets
	for field: String in FIELDS:
		if not deltas.has(field):
			continue
		var spec_field := _spec_field(field)
		var raw_delta: Variant = deltas[field]
		if typeof(raw_delta) not in [TYPE_INT, TYPE_FLOAT]:
			continue
		# Link verb modifiers are additive offsets. Their cooldown_turns value
		# is still contract turns until this boundary; other columns are already
		# in the VerbSpec's units.
		var delta := _modifier_delta_ms(field, float(raw_delta))
		var moved := maxf(0.0, float(layered.get(spec_field)) + delta)
		layered.set(spec_field, roundi(moved) if spec_field in INT_FIELDS else moved)
	return layered


## How much of a skill's authored strength its owner can express. Port of
## `skill_progress.effect_scale_for_proficiency` — linear across the band, not
## logistic, because the curve's diminishing returns are already spent on
## reaching the proficiency and applying them twice would make the first half of
## every skill's life feel inert.
static func effect_scale_for_proficiency(proficiency: float) -> float:
	var fraction := clampf(proficiency, 0.0, PCT_SCALE) / PCT_SCALE
	return EFFECT_SCALE_MIN + (EFFECT_SCALE_MAX - EFFECT_SCALE_MIN) * fraction


## Port of `budget.scale_toward_neutral` for the simple-effect case: move the
## authored value `scale` of the way from neutral back toward itself.
static func scale_toward_neutral(value: float, op: String, scale: float) -> float:
	var neutral := NEUTRAL_MULTIPLIER if op == "mul" else NEUTRAL_ADDEND
	return neutral + scale * (value - neutral)


static func _trigger_matches(actor: Actor, skill: Dictionary) -> bool:
	var motif := MotifCatalog.document_for(str(skill.get("trigger", "")))
	if motif.is_empty():
		return false
	var window := _window_for(
		actor.actor_id, int(motif.get("window_ticks", 0)), Arena.now_tick_of(actor)
	)
	return not MotifMatcher.evaluate(motif, window).is_empty()


## This actor's submitted events inside `window_ticks` of `now_tick`, oldest
## first — the shape `MotifMatcher` expects. `EventSink` is one global ring, so
## the filter is where per-actor windowing happens. An Event's `t_ms` is stamped
## on the run clock (D-WALL), and so is `now_tick`, so the motif's
## `window_ticks` compares like with like against it.
##
## Walks the ring backwards and breaks on the first event older than the
## window, since entries are appended in ascending `t_ms` order — proportional
## to the window's size rather than always the full 256-entry ring.
static func _window_for(actor_id: String, window_ticks: int, now_tick: int) -> Array:
	var oldest := now_tick - window_ticks
	var events: Array = EventSink.events()
	var window: Array = []
	for index in range(events.size() - 1, -1, -1):
		var event: Dictionary = events[index]
		if int(event["t_ms"]) < oldest:
			break
		if str(event.get("actor", "")) == actor_id:
			window.append(event)
	window.reverse()
	return window


static func _mana_cost(skill: Dictionary) -> float:
	var costs: Variant = skill.get("costs", {})
	if typeof(costs) != TYPE_DICTIONARY:
		return 0.0
	# `costs: {}` and `costs: {"mana": 0}` are indistinguishable in the
	# schema, so they must behave identically: no extra charge either way.
	return float((costs as Dictionary).get("mana", 0.0))


## Folds one effect into `spec` when it addresses this verb. Silently ignores
## everything else — a chain/convert/aura form, another verb's column, and an
## unmet `when` are all "not applicable here", not errors: an effect outside the
## grammar was already refused at grant time by `ContractLoader.validate`.
static func _fold(
	spec: VerbSpec, verb: String, effect: Variant, scale: float, ctx: Dictionary
) -> void:
	if typeof(effect) != TYPE_DICTIONARY:
		return
	var simple: Dictionary = effect
	if simple.has("form"):
		return
	var target := str(simple.get("target", ""))
	var field := _field_for(verb, target)
	if field.is_empty():
		return
	var when: Variant = simple.get("when")
	if when != null and not MotifMatcher.evaluate_condition(when, ctx):
		return
	var op := str(simple.get("op", ""))
	if op not in ["add", "mul", "set"]:
		return
	var value := float(simple.get("value", 0.0))
	# Skill add/set cooldown values are contract turns; a multiplier is a
	# dimensionless ratio. Convert only after the operation is known.
	value = _effect_value_ms(field, value, op)
	var scaled := scale_toward_neutral(value, op, scale)
	var spec_field := _spec_field(field)
	var current := float(spec.get(spec_field))
	var folded := current
	match op:
		"add":
			folded = current + scaled
		"mul":
			folded = current * scaled
		"set":
			folded = scaled
		_:
			return
	spec.set(spec_field, roundi(folded) if spec_field in INT_FIELDS else folded)


## The `VerbSpec` column a target path names for this verb, or "" when the path
## belongs to another verb or to a family this ticket does not apply (A4).
static func _field_for(verb: String, target: String) -> String:
	var prefix := "verb.%s." % verb
	if not target.begins_with(prefix):
		return ""
	var field := target.substr(prefix.length())
	return field if field in FIELDS else ""


static func _spec_field(field: String) -> String:
	return "cooldown_ms" if field == "cooldown_turns" else field


static func _modifier_delta_ms(field: String, value: float) -> float:
	match field:
		"cooldown_turns":
			return value * MS_PER_TURN
		_:
			return value


static func _effect_value_ms(field: String, value: float, op: String) -> float:
	if field != "cooldown_turns":
		return value
	match op:
		"add", "set":
			return value * MS_PER_TURN
		"mul":
			return value
		_:
			return value
