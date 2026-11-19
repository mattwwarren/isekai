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
## resource is never edited. The one thing that outlasts the verb is a timed
## modifier, and this only collects it: `StatModifiers` holds it on the body.
##
## A3: the trigger window is the actor's *already-submitted* history. The verb
## in flight is not spliced into its own trigger's window, because at the point
## effects must apply the game has not decided that verb's outcome yet, and
## several shipped motifs gate on `outcome`. A pattern that completes on this
## resolution therefore fires on the next qualifying one. `FirePreview.why` (#1172)
## reads that history through `trigger_matches`, `trigger_matched_before_newest` and
## `completing_verb`, three read-only views that never write the sink.
##
## A4: only `verb.<verb>.*` targets are folded into the spec. Since RFC 0012 B6
## an `attr.*` effect, and a `resource.hp.max`, `resource.will.max` or
## `resource.mana.max` or `resource.body.max` one, with a `{"turns": n}` duration
## is a timed modifier
## instead (`timed_modifiers`, applied by `StatModifiers`). The same targets with
## an `instant` or `while` duration stays schema-valid and unapplied. Regen is a timed entry
## (`RegenTick`); chain and convert fold via `LiveForms`, aura via `AuraForm`. A simple effect's
## `damage_type` is never folded; B4 (#700) reads
## it as the strike's type (`strike_damage_type`), which only a typed effect on
## `verb.strike.power` sets, and a type on any other target is inert, will
## included (D-TYPE in ARCHITECTURE.md).
##
## Composition order (B3, D-VERBMOD): base spec -> verb modifier -> skill effects
## in armed order when the body has a hand (RFC 0016 B1), else in
## `SkillLedger.skills_for` order -> the per-resolution backlash and
## exhaustion adjustments `VerbController` already makes. `LiveForms.fired_effects`
## rows (chain, convert, aura) stay in ledger order among the fired skills. The
## verb modifier is
## the proficiency layer, and it goes underneath the skills because D-CREDIT puts
## proficiency there ("even before any generated skill exists"). The order is a
## real choice rather than a convention: `add` commutes with `add` but not with
## `mul` or `set`, so modifier-first means a skill's multiplier scales the
## *trained* value and a skill's `set` is an absolute a proficiency offset cannot
## shift. It is also not re-scaled by `effect_scale_for_proficiency` — the oracle
## already derived it from proficiency, and scaling it here would apply
## proficiency twice.
##
## #922: only a player body and the boss apply skills (`may_apply_skills`). The
## oracle invents for those two alone (#859, #869), but its `skills` table still
## holds `npc:` and `enemy:` rows from before that gate, and floor spawn ids are
## deterministic, so an old row attaches to the same-id body in a later run. A
## body outside the allowlist folds, fires, charges and stamps nothing. What stays
## on every body is the verb modifier: proficiency is engine, not a skill
## (D-CREDIT, D-NPC).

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
## `VerbSpec`'s integer column, rounded after scaling rather than truncated so
## a fold cannot lose a turn to the cast alone.
const INT_FIELDS := ["cooldown_turns"]
## The contract's `verb.<verb>.*` leaves, which are `VerbSpec`'s own field names.
const FIELDS := ["cost", "range", "cooldown_turns", "power"]
## The one target a type rides (B4): the oracle sim's `stats.STRIKE_POWER`.
const STRIKE_POWER_TARGET := "verb.strike.power"
## The form a terrain-writing effect carries (RFC 0012 B9, an RFC 0012 proposal).
const SHAPE_FORM := "shape"
## `scaled_shape`'s neutrals: the contract minimum of each column, the oracle
## budget's `(1, 1, 700)`, so any scale in [0, 1] stays inside the contract.
const SHAPE_NEUTRAL_RADIUS := 1
const SHAPE_NEUTRAL_INTENSITY := 1
const SHAPE_NEUTRAL_DURATION := 700
## Result key consumed by `VerbController` and `StatModifiers`.
const TIMED_MODIFIERS_KEY := "timed_modifiers"
## How many applied skill ids `Actor.recent_skill_fires` keeps. Equal to the
## default `FeedbackParams.pool_cap`: a fire past it in one sync gap would have
## its floating line recycled by the label pool anyway.
const FIRE_RING_SIZE := 8
## The outcomes `completing_verb` tries for each verb (`contract/schema/common.json`).
const PROBE_OUTCOMES := ["success", "fail", "partial"]


## Whether `actor_id` is a body whose granted skills change the game: the boss,
## or a player (`player:` and a non-empty peer part). The game twin of the
## oracle's `social.invention_withheld_kind(actor) is None`, so the two sides
## agree on who can hold a skill. Everything else, miniboss and `npc:` ids
## included, holds none that applies (#922).
static func may_apply_skills(actor_id: String) -> bool:
	return (
		actor_id == FloorSpawner.BOSS_ACTOR_ID
		or (
			actor_id.begins_with(FloorSpawner.PLAYER_ACTOR_PREFIX)
			and actor_id.length() > FloorSpawner.PLAYER_ACTOR_PREFIX.length()
		)
	)


## `{"spec": VerbSpec, "skill_mana_cost": float, "fired_skill_ids": Array,
## "strike_damage_type": String, "shapes": Array, "timed_modifiers": Array}`,
## in that key order. `strike_damage_type` is the
## raw type of the last fired skill, in fire order (armed order when the body has
## a hand, else ledger order), whose
## effects type the strike ("" when none does); neutralising a disabled type is
## the caller's (`Attack.engine_type`). `shapes` is every fired skill's `shape`
## effect riding this verb, in fire order, already proficiency-scaled
## (`scaled_shape`); `ShapeCast` writes them (RFC 0012 B9, an RFC 0012 proposal).
## A shape never moves the spec and never types the strike. `timed_modifiers` is
## every fired skill's applicable `attr.*` and `resource.*` effect, in fire
## then effect order, as `StatModifiers.prepare` dictionaries with every empty
## result dropped (`[]` for a verb-only skill); `VerbController` hands them to
## `StatModifiers.apply` once the verb reaches its apply (RFC 0012 B6).
## `hold` (RFC 0016 B3, D-HOLD) is the held press: it selects no skill, so
## `fired_skill_ids` is `[]`, every skill total is zero and no gate-fail stamp is
## written. Called on the authority only, from inside `resolve`. It stamps nothing on the
## actor for a fire: `fired_skill_ids` is every armed skill (every held one for a
## body with no hand) whose trigger matched and whose mana the pool could still
## carry after the skills fired before it, and no skill after the first it could
## not carry, before the verb's gate, which is what the
## Event's `skills_fired` reports to the oracle. The applied-skill breadcrumb is
## `stamp_applied`'s, called by `VerbController` once the resolution reaches
## `_apply` (#782). The returned spec is the
## composition order in the class docstring, run top to bottom. `ctx` is the
## verb's event ctx; `world` is what a `when` on a world field reads
## (`MotifMatcher.evaluate_condition`, RFC 0012 B7). The production caller passes
## `WorldReader.read` (RFC 0012 B10, an RFC 0012 proposal); a world field with no
## datum is absent, so such a `when` is false and its effect is skipped.
static func effective_spec(
	actor: Actor,
	verb: String,
	base_spec: VerbSpec,
	ctx: Dictionary,
	world: Dictionary = {},
	hold := false
) -> Dictionary:
	var folded := apply_verb_modifier(base_spec, verb, actor.verb_controller.verb_modifiers)
	var fired_skill_ids: Array = []
	var skill_mana_cost := 0.0
	var strike_type := ""
	var shapes: Array = []
	var timed_modifiers: Array = []
	# A held press (RFC 0016 B3, D-HOLD) selects no skill: everything below is empty
	# by construction, and no gate-fail stamp is written (a held press never reaches
	# the mana gate).
	var selection := _empty_selection() if hold else select_fired(actor)
	if not hold and not str(selection["gate_failed_id"]).is_empty():
		actor.last_skill_mana_gate_fail_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
		actor.last_skill_mana_gate_fail_id = str(selection["gate_failed_id"])
	for skill: Dictionary in selection["skills"]:
		var scale := effect_scale_for_proficiency(float(skill.get("proficiency", 0.0)))
		var effects: Array = skill.get("effects", [])
		for index: int in effects.size():
			var effect: Variant = effects[index]
			_fold(folded, verb, effect, scale, ctx, world)
			if _is_shape_for(effect, verb):
				shapes.append(scaled_shape(effect, scale))
			var timed := StatModifiers.prepare(str(skill["id"]), index, effect, scale, ctx, world)
			if not timed.is_empty():
				timed_modifiers.append(timed)
		# Proficiency and `scale_toward_neutral` scale the fold, never the type.
		var typed := strike_damage_type(verb, skill.get("effects", []))
		if not typed.is_empty():
			strike_type = typed
	skill_mana_cost = float(selection["mana_cost"])
	fired_skill_ids = (selection["ids"] as Array).duplicate()
	actor.verb_momentum_component.discount(folded, verb)
	LiveForms.fold(actor, folded, verb, fired_skill_ids)
	return {
		"spec": folded,
		"skill_mana_cost": skill_mana_cost,
		"fired_skill_ids": fired_skill_ids,
		"strike_damage_type": strike_type,
		"shapes": shapes,
		TIMED_MODIFIERS_KEY: timed_modifiers,
	}


## The fire breadcrumb, stamped on the authority once a resolution's skill
## effects applied: `VerbController._resolve` calls it when the verb reaches
## `_apply`, on the gate the skill mana charge and the timed modifiers already
## use (#782). One count and one ring entry per skill id, in the order given,
## and the ring keeps the last `FIRE_RING_SIZE`. Reassigned rather than appended
## in place, for `SkillLedger.apply_grant`'s reason: a synchronizer notices a new
## value, and every peer draws the line off it (`HitFeedbackComponent`).
static func stamp_applied(actor: Actor, fired_skill_ids: Array) -> void:
	if fired_skill_ids.is_empty():
		return
	var ring := actor.recent_skill_fires
	for skill_id: Variant in fired_skill_ids:
		ring.append(str(skill_id))
	if ring.size() > FIRE_RING_SIZE:
		ring = ring.slice(ring.size() - FIRE_RING_SIZE)
	actor.recent_skill_fires = ring
	actor.skill_fire_seq += fired_skill_ids.size()


## A copy of the `shape` effect `effect` with its three numbers moved `scale` of
## the way from their neutrals back toward the authored values, each rounded
## (`roundi`, half away from zero). The scale is at least `EFFECT_SCALE_MIN` and
## the authored values are at least the neutrals, so the result stays inside the
## contract. `verb` and `damage_type` are carried untouched (RFC 0012 B9, an
## RFC 0012 proposal).
static func scaled_shape(effect: Dictionary, scale: float) -> Dictionary:
	var scaled := effect.duplicate(true)
	var neutrals := {
		"radius": SHAPE_NEUTRAL_RADIUS,
		"intensity": SHAPE_NEUTRAL_INTENSITY,
		"duration_ticks": SHAPE_NEUTRAL_DURATION,
	}
	for field: String in neutrals:
		var neutral := float(neutrals[field])
		scaled[field] = roundi(neutral + scale * (float(effect.get(field, neutral)) - neutral))
	return scaled


## The type one skill's effects give a strike: the `damage_type` of the last
## simple effect on `verb.strike.power` that carries one, "" for none and for
## any verb but strike. Port of the oracle sim's `stats.strike_damage_type`
## (R12), held to it by `contract/fixtures/strike_typing/01_vectors.json`: any
## such effect counts whatever its op or sign, and whether or not its `when`
## holds, since the type is the skill's, not the turn's. A typed effect on any
## other target is inert. Returns the raw type, `dark` and `light` included.
static func strike_damage_type(verb: String, effects: Array) -> String:
	if verb != "strike":
		return ""
	var typed := ""
	for effect: Variant in effects:
		if typeof(effect) != TYPE_DICTIONARY:
			continue
		var simple: Dictionary = effect
		if simple.has("form") or str(simple.get("target", "")) != STRIKE_POWER_TARGET:
			continue
		var raw: Variant = simple.get(ContractVocabulary.DAMAGE_TYPE_FIELD)
		if typeof(raw) == TYPE_STRING and not str(raw).is_empty():
			typed = str(raw)
	return typed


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
		var raw_delta: Variant = deltas[field]
		if typeof(raw_delta) not in [TYPE_INT, TYPE_FLOAT]:
			continue
		var moved := maxf(0.0, float(layered.get(field)) + float(raw_delta))
		layered.set(field, roundi(moved) if field in INT_FIELDS else moved)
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


## Which armed skills fire for `actor`'s next resolution, and their summed mana:
## `{"skills": Array, "ids": Array, "mana_cost": float, "gate_failed_id": String}`.
## The selection half of `effective_spec`, extracted so the authority and the
## battle panel's fire preview (`FirePreview`, RFC 0016 B3) share one matcher, one
## order and one mana gate. Pure: it writes nothing on the actor. Trigger matching
## reads only the actor's own past events, so the set does not depend on the verb.
## `gate_failed_id` names the first skill the running mana tally could not carry
## (every later one is dropped with it), or "" when none failed.
static func select_fired(actor: Actor) -> Dictionary:
	var skills: Array = []
	var ids: Array = []
	var mana_cost := 0.0
	var gate_failed_id := ""
	# RFC 0016 B1 (proposal D-ARMED): only armed skills, in armed order; a body
	# with no hand (the boss, a bare fixture) tries every held skill.
	var held: Array = (
		ArmedHand.fireable(actor, SkillLedger.skills_for(actor.actor_id))
		if may_apply_skills(actor.actor_id)
		else []
	)
	for skill: Dictionary in held:
		if not _trigger_matches(actor, skill):
			continue
		var cost := _mana_cost(skill)
		# Mana gates the skill's own `costs.mana` only: the verb's cost is body's
		# (RFC 0015 B1, proposal D-BODYCOST), so this never double-charges it. A
		# running tally: each costed skill must fit beside every skill already
		# paid, and the first that does not stops it and every later one (R1). A
		# free skill (cost 0) is never gated off by an empty or negative pool.
		if cost > 0.0 and not actor.mana_component.can_spend(mana_cost + cost):
			gate_failed_id = str(skill["id"])
			break
		skills.append(skill)
		mana_cost += cost
		ids.append(str(skill["id"]))
	return {
		"skills": skills,
		"ids": ids,
		"mana_cost": mana_cost,
		"gate_failed_id": gate_failed_id,
	}


static func _empty_selection() -> Dictionary:
	return {"skills": [], "ids": [], "mana_cost": 0.0, "gate_failed_id": ""}


static func _trigger_matches(actor: Actor, skill: Dictionary) -> bool:
	var motif := MotifCatalog.document_for(str(skill.get("trigger", "")))
	if motif.is_empty():
		return false
	var window := _window_for(actor.actor_id, MotifMatcher.window_turns(motif))
	return not MotifMatcher.evaluate(motif, window).is_empty()


## Whether `skill`'s trigger matches `actor`'s history now: the matcher half of
## `select_fired`, for `FirePreview.why`. Read-only.
static func trigger_matches(actor: Actor, skill: Dictionary) -> bool:
	return _trigger_matches(actor, skill)


## Whether `skill`'s trigger already matched before `actor`'s newest own event, so a skill
## that matches now matched on the move before it too (a steady fire), not on this move
## (fires next turn). False when the actor has no events or the motif is unknown. Works on
## a copy of the ring without that event; never writes the sink.
static func trigger_matched_before_newest(actor: Actor, skill: Dictionary) -> bool:
	var motif := MotifCatalog.document_for(str(skill.get("trigger", "")))
	if motif.is_empty():
		return false
	var events: Array = EventSink.events()
	var newest := -1
	for index in range(events.size() - 1, -1, -1):
		var event: Dictionary = events[index]
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) == actor.actor_id:
			newest = index
			break
	if newest < 0:
		return false
	var before: Array = events.duplicate()
	before.remove_at(newest)
	var window := _window_in(before, actor.actor_id, MotifMatcher.window_turns(motif))
	return not MotifMatcher.evaluate(motif, window).is_empty()


## The one verb whose next press would complete `skill`'s trigger, or "" when none does,
## when more than one does, or when the matcher cannot tell. One step deep: for each verb
## and outcome it appends one hypothetical own event to a copy of the ring and asks
## `MotifMatcher.evaluate`. The hypothetical carries the actor's own next turn stamp (its
## turns taken, never below its newest stamped one, D-WALL) and its newest event's target,
## and an empty ctx, so a context trigger (which reads ctx) names nothing. Never writes the
## sink.
static func completing_verb(actor: Actor, skill: Dictionary) -> String:
	var motif := MotifCatalog.document_for(str(skill.get("trigger", "")))
	if motif.is_empty():
		return ""
	var events: Array = EventSink.events()
	var turn := maxi(actor.turns_taken, 0)
	var target: Variant = null
	var seen_newest := false
	for index in range(events.size() - 1, -1, -1):
		var event: Dictionary = events[index]
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) != actor.actor_id:
			continue
		if not seen_newest:
			seen_newest = true
			target = event.get(ContractVocabulary.EVENT_TARGET_FIELD)
		if MotifMatcher._has_turn(event):
			turn = maxi(turn, MotifMatcher._turn(event))
	var window_turns := MotifMatcher.window_turns(motif)
	var found: Array[String] = []
	var probe: Array = events.duplicate()
	probe.append({})
	for verb: String in VerbParams.VERB_IDS:
		for outcome: String in PROBE_OUTCOMES:
			probe[-1] = ({
				ContractVocabulary.EVENT_ACTOR_FIELD: actor.actor_id,
				ContractVocabulary.EVENT_ACTOR_TURN_FIELD: turn,
				ContractVocabulary.EVENT_VERB_FIELD: verb,
				ContractVocabulary.EVENT_OUTCOME_FIELD: outcome,
				ContractVocabulary.EVENT_TARGET_FIELD: target,
				ContractVocabulary.EVENT_OBSERVERS_FIELD: [],
				ContractVocabulary.EVENT_CTX_FIELD: {},
			})
			var window := _window_in(probe, actor.actor_id, window_turns)
			if not MotifMatcher.evaluate(motif, window).is_empty() and verb not in found:
				found.append(verb)
	return found[0] if found.size() == 1 else ""


## This actor's submitted events within `window_turns` of its own turns,
## oldest first — the shape `MotifMatcher` expects, and the port of
## `motifs/window.py::trim_to_turns` for one body (D-PREDICT). The window is
## counted in the body's own turns back from its newest event, never on the
## clock (D-WALL, #442), so a slow body's pattern fits it as well as a fast
## one's.
##
## `EventSink` is one global ring, so the filter is where per-actor windowing
## happens: another body's events are passed over without ending the walk. The
## walk goes backwards from the ring's newest entry, anchors on this actor's
## maximum stamped turn, and stops at the first of this actor's events more than
## `window_turns` older than that or with no `actor_turn` — an unknown turn
## position that nothing older can be placed behind. The newest event is always
## kept, so a context motif's zero-turn window still holds it.
static func _window_for(actor_id: String, window_turns: int) -> Array:
	return _window_in(EventSink.events(), actor_id, window_turns)


## `_window_for` over any event array, so a read-only probe can trim a copy of the ring
## (`completing_verb`, `trigger_matched_before_newest`) by the same turn-counted rule.
static func _window_in(events: Array, actor_id: String, window_turns: int) -> Array:
	var window: Array = []
	var anchor := -1
	for event: Dictionary in events:
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) != actor_id:
			continue
		if MotifMatcher._has_turn(event):
			anchor = maxi(anchor, MotifMatcher._turn(event))
	for index in range(events.size() - 1, -1, -1):
		var event: Dictionary = events[index]
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) != actor_id:
			continue
		var stamped := MotifMatcher._has_turn(event)
		if window.is_empty():
			window.append(event)
			if not stamped:
				break
			continue
		if not stamped:
			window.append(event)
			break
		if anchor - MotifMatcher._turn(event) > window_turns:
			break
		window.append(event)
	window.reverse()
	return window


## Whether `effect` is a `shape` riding `verb`. Any other form or verb is not
## this resolution's to cast.
static func _is_shape_for(effect: Variant, verb: String) -> bool:
	if typeof(effect) != TYPE_DICTIONARY:
		return false
	var shape: Dictionary = effect
	return str(shape.get("form", "")) == SHAPE_FORM and str(shape.get("verb", "")) == verb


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
	spec: VerbSpec, verb: String, effect: Variant, scale: float, ctx: Dictionary, world: Dictionary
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
	if when != null and not MotifMatcher.evaluate_condition(when, ctx, world):
		return
	var op := str(simple.get("op", ""))
	if op not in ["add", "mul", "set"]:
		return
	var value := float(simple.get("value", 0.0))
	var scaled := scale_toward_neutral(value, op, scale)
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
