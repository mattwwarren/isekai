class_name EffectInterpreter
extends RefCounted

## Where a granted skill stops being a document and starts changing the game.
##
## `VerbController.resolve` hands this the verb's authored `VerbSpec` and gets
## back an effective copy, the extra stamina any skill that fired charges, and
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
## `VerbSpec`'s two integer columns, rounded after scaling rather than truncated
## so a fold cannot lose a millisecond to the cast alone.
const INT_FIELDS := ["window_ms", "cooldown_ms"]
const FIELDS := ["cost", "window_ms", "range", "cooldown_ms", "power"]


## `{"spec": VerbSpec, "skill_stamina_cost": float, "fired_skill_ids": Array}`.
## Called on the authority only, from inside `resolve`.
static func effective_spec(
	actor: Actor, verb: String, base_spec: VerbSpec, ctx: Dictionary
) -> Dictionary:
	var folded: VerbSpec = base_spec.duplicate(true)
	var fired_skill_ids: Array = []
	var skill_stamina_cost := 0.0
	for skill: Dictionary in SkillLedger.skills_for(actor.actor_id):
		if not _trigger_matches(actor, skill):
			continue
		var cost := _stamina_cost(skill)
		# Checked against the verb's own *unmodified* cost, not against one a
		# skill earlier in this loop may already have changed: the question is
		# "can this actor afford this verb plus this skill", and answering it
		# against a moving number would make the verdict depend on ledger order.
		if not actor.stamina_component.can_spend(base_spec.cost + cost):
			actor.last_skill_stamina_gate_fail_at_ms = Time.get_ticks_msec()
			actor.last_skill_stamina_gate_fail_id = str(skill["id"])
			continue
		var scale := effect_scale_for_proficiency(float(skill.get("proficiency", 0.0)))
		for effect: Variant in skill.get("effects", []):
			_fold(folded, verb, effect, scale, ctx)
		skill_stamina_cost += cost
		fired_skill_ids.append(str(skill["id"]))
		actor.last_skill_fired_at_ms = Time.get_ticks_msec()
		actor.last_skill_fired_id = str(skill["id"])
	return {
		"spec": folded,
		"skill_stamina_cost": skill_stamina_cost,
		"fired_skill_ids": fired_skill_ids,
	}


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
	var window := _window_for(actor.actor_id, int(motif.get("window_ms", 0)))
	return not MotifMatcher.evaluate(motif, window).is_empty()


## This actor's submitted events inside `window_ms`, oldest first — the shape
## `MotifMatcher` expects. `EventSink` is one global ring, so the filter is
## where per-actor windowing happens.
##
## Walks the ring backwards and breaks on the first event older than the
## window, since entries are appended in ascending `t_ms` order — proportional
## to the window's size rather than always the full 256-entry ring.
static func _window_for(actor_id: String, window_ms: int) -> Array:
	var oldest := Time.get_ticks_msec() - window_ms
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


static func _stamina_cost(skill: Dictionary) -> float:
	var costs: Variant = skill.get("costs", {})
	if typeof(costs) != TYPE_DICTIONARY:
		return 0.0
	# `costs: {}` and `costs: {"stamina": 0}` are indistinguishable in the
	# schema, so they must behave identically: no extra charge either way.
	return float((costs as Dictionary).get("stamina", 0.0))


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
	var field := _field_for(verb, str(simple.get("target", "")))
	if field.is_empty():
		return
	var when: Variant = simple.get("when")
	if when != null and not MotifMatcher.evaluate_condition(when, ctx):
		return
	var op := str(simple.get("op", ""))
	var scaled := scale_toward_neutral(float(simple.get("value", 0.0)), op, scale)
	var current := float(spec.get(field))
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
	spec.set(field, roundi(folded) if field in INT_FIELDS else folded)


## The `VerbSpec` column a target path names for this verb, or "" when the path
## belongs to another verb or to a family this ticket does not apply (A4).
static func _field_for(verb: String, target: String) -> String:
	var prefix := "verb.%s." % verb
	if not target.begins_with(prefix):
		return ""
	var field := target.substr(prefix.length())
	return field if field in FIELDS else ""
