class_name LiveForms
extends RefCounted

## RFC 0015 B5 (#984), D-LIVEFORMS: the chain and convert forms. The aura form
## is `AuraForm`; regen is a timed entry (`StatModifiers`, `RegenTick`).
##
## Chain (`fold`, from `EffectInterpreter.effective_spec`). A fired skill's
## `{form: chain, from, to, window_turns}` discounts the `to` decision's cost by
## `CHAIN_SHARE` (once per resolution, multiplicative, after momentum). `to` must
## be a decision verb (`TurnBasedCombat.TURN_ACTIONS`); any other `to` is refused
## here, never discounted. Chain magnitude is not scaled by proficiency.
##
## Chain-open predicate (pinned here; the oracle re-implements it for D-FUSE). A
## chain `{from, to, window_turns}` held by body B is open at B's decision on `to`
## when the EventSink ring holds an Event with `actor == B`, `verb == from`,
## `outcome != "fail"`, a stamped `actor_turn`, and
## `0 <= B.turns_taken - actor_turn <= window_turns`. The in-flight verb is not in
## the ring yet, so a decision never opens its own chain. An Event with no
## `actor_turn` never opens a chain. Window is in the body's own turns, counted
## from `turns_taken` now.
##
## Convert (`fold` carries, `convert` applies). Each fired `{form: convert, from,
## to, ratio}` lands on the effective spec's meta as `{from, to, ratio}`, `ratio`
## scaled by proficiency. `StrikeSwing.resolve` and `SocialResolution.resolve` call
## `convert` with the landed loss. `to == hp` goes through the damage door, no
## rider and no recursion. `to == will` is floored at `WILL_FLOOR`: a convert never
## lowers will below the floor it started above, never raises it, and starts no
## break (Decision 4).
##
## Stateless: the chain reads the EventSink ring and `turns_taken`, the convert
## rides the spec meta. Authority only (D-AUTH), replays deterministically (D-WALL).
## Two read accessors serve the status strip (RFC 0018 H2, #1085), the forms that
## last across turns: `open_chains` (the windows `fold` would discount now) and
## `running_regens` (the timed regen entries still to restore). Both read
## authority-only state, so a guest gets them through `StatusFeed`.

## E1-tunable; starting value from D-LIVEFORMS. The chain's discount on `to`.
const CHAIN_SHARE := 0.3
## E1-tunable; a convert into will never empties it. Also the floor it is held at.
const WILL_FLOOR := 1.0
## The spec meta key that carries the converts to `convert`.
const META_KEY := "live_forms_converts"
const POOL_HP := "hp"
const POOL_WILL := "will"
const FORM_KEY := "form"
const CHAIN_FORM := "chain"
const CONVERT_FORM := "convert"
const AURA_FORM := "aura"
const FROM_KEY := "from"
const TO_KEY := "to"
const WINDOW_KEY := "window_turns"
const RATIO_KEY := "ratio"


## The fired skills' `form` effects, in ledger then effect order, as
## `{effect, scale}` rows; `scale` is the skill's proficiency scale. `fired_skill_ids`
## is the set `EffectInterpreter.effective_spec` already gated on trigger and mana.
static func fired_effects(actor: Actor, fired_skill_ids: Array, form: String) -> Array:
	var rows: Array = []
	for skill: Dictionary in SkillLedger.skills_for(actor.actor_id):
		if not fired_skill_ids.has(str(skill["id"])):
			continue
		var scale := EffectInterpreter.effect_scale_for_proficiency(
			float(skill.get("proficiency", 0.0))
		)
		for effect: Variant in skill.get("effects", []):
			if typeof(effect) != TYPE_DICTIONARY:
				continue
			if str((effect as Dictionary).get(FORM_KEY, "")) == form:
				rows.append({"effect": effect, "scale": scale})
	return rows


## Hook from `effective_spec`, after the momentum discount: discounts `spec.cost`
## once for an open chain on `verb`, and carries the converts on the spec meta.
static func fold(actor: Actor, spec: VerbSpec, verb: String, fired_skill_ids: Array) -> void:
	var chain_open := false
	for row: Dictionary in fired_effects(actor, fired_skill_ids, CHAIN_FORM):
		var chain: Dictionary = row["effect"]
		if str(chain.get(TO_KEY, "")) != verb or not TurnBasedCombat.TURN_ACTIONS.has(verb):
			continue
		if _chain_open(actor, chain):
			chain_open = true
	if chain_open:
		spec.cost *= 1.0 - CHAIN_SHARE
	var converts: Array = []
	for row: Dictionary in fired_effects(actor, fired_skill_ids, CONVERT_FORM):
		var convert: Dictionary = row["effect"]
		(
			converts
			. append(
				{
					FROM_KEY: str(convert.get(FROM_KEY, "")),
					TO_KEY: str(convert.get(TO_KEY, "")),
					RATIO_KEY:
					EffectInterpreter.scale_toward_neutral(
						float(convert.get(RATIO_KEY, 0.0)), "add", float(row["scale"])
					),
				}
			)
		)
	if not converts.is_empty():
		spec.set_meta(META_KEY, converts)


## Applies the converts held on `spec` whose `from` is `from_pool`, moving `amount`
## of landed loss by each `ratio`. A target no longer targetable is skipped.
static func convert(
	attacker: Actor, spec: VerbSpec, target: Actor, from_pool: String, amount: float
) -> void:
	if target == null or amount <= 0.0 or not spec.has_meta(META_KEY):
		return
	if not target.is_targetable():
		return
	for entry: Dictionary in spec.get_meta(META_KEY):
		if not target.is_targetable():
			return
		var to := str(entry[TO_KEY])
		if str(entry[FROM_KEY]) != from_pool or to == from_pool:
			continue
		var portion := amount * float(entry[RATIO_KEY])
		if to == POOL_HP:
			StrikeSwing.deal(target, portion, attacker.actor_id, "", "")
		else:
			target.will = maxf(minf(target.will, WILL_FLOOR), target.will - portion)


## Each chain the next decision on its `to` would discount, as `{from, to,
## turns_left}`: the decisions left that `fold` still discounts, this one included,
## `window_turns - offset + 1`. Offset 0 is open (a non-decision `from`, or a body no
## clock advanced), so a row can read `window_turns + 1`. One row per `to`, the
## larger `turns_left` kept. Gated on the fired set `fold` is given, so an unarmed,
## unmatched or mana-gated chain does not show. A body holding no chain skill
## returns before the trigger matcher runs.
static func open_chains(actor: Actor) -> Array:
	if not _holds_chain(actor):
		return []
	var fired: Array = EffectInterpreter.select_fired(actor)["ids"]
	var by_to := {}
	for row: Dictionary in fired_effects(actor, fired, CHAIN_FORM):
		var chain: Dictionary = row["effect"]
		var to := str(chain.get(TO_KEY, ""))
		if not TurnBasedCombat.TURN_ACTIONS.has(to):
			continue
		var offset := _chain_offset(actor, chain)
		if offset < 0:
			continue
		var turns_left := int(chain.get(WINDOW_KEY, 0)) - offset + 1
		if by_to.has(to) and int(by_to[to]["turns_left"]) >= turns_left:
			continue
		by_to[to] = {"from": str(chain.get(FROM_KEY, "")), "to": to, "turns_left": turns_left}
	return by_to.values()


## Each timed regen entry with restores left, as `{pool, turns_left}` with `pool`
## the `PoolReadout` id (`hp`, `will`). `turns_left` is `until_turn - turns_taken`:
## `TimelineClock.advance` restores, then `expire_due` drops the entry at
## `until_turn <= turns_taken`, so a three-turn entry reads 3, 2, 1, then is gone.
## One row per pool, the larger kept, in `StatModifiers.REGEN_TARGETS` order.
static func running_regens(actor: Actor) -> Array:
	var left_by_pool := {}
	for entry: Variant in actor.stat_modifiers:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var target := str((entry as Dictionary).get(StatModifiers.ENTRY_TARGET_KEY, ""))
		if not StatModifiers.REGEN_TARGETS.has(target):
			continue
		var until := int((entry as Dictionary).get(StatModifiers.ENTRY_UNTIL_TURN_KEY, 0))
		var left := until - actor.turns_taken
		if left > int(left_by_pool.get(target, 0)):
			left_by_pool[target] = left
	var rows: Array = []
	for target: String in StatModifiers.REGEN_TARGETS:
		if left_by_pool.has(target):
			var pool := POOL_HP if target == StatModifiers.HP_REGEN_TARGET else POOL_WILL
			rows.append({"pool": pool, "turns_left": int(left_by_pool[target])})
	return rows


static func _holds_chain(actor: Actor) -> bool:
	for skill: Dictionary in SkillLedger.skills_for(actor.actor_id):
		for effect: Variant in skill.get("effects", []):
			if typeof(effect) != TYPE_DICTIONARY:
				continue
			if str((effect as Dictionary).get(FORM_KEY, "")) == CHAIN_FORM:
				return true
	return false


## The chain-open predicate pinned in this class's doc comment.
static func _chain_open(actor: Actor, chain: Dictionary) -> bool:
	return _chain_offset(actor, chain) >= 0


## The smallest offset of an Event that opens `chain` for `actor`, or -1 when the
## chain is closed. The ring is walked newest first, so the first match is it.
static func _chain_offset(actor: Actor, chain: Dictionary) -> int:
	var from := str(chain.get(FROM_KEY, ""))
	var window := int(chain.get(WINDOW_KEY, 0))
	var events: Array = EventSink.events()
	for index: int in range(events.size() - 1, -1, -1):
		var event: Dictionary = events[index]
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) != actor.actor_id:
			continue
		if not event.has(ContractVocabulary.EVENT_ACTOR_TURN_FIELD):
			continue
		var offset := actor.turns_taken - int(event[ContractVocabulary.EVENT_ACTOR_TURN_FIELD])
		if offset < 0:
			continue
		if offset > window:
			break
		if (
			str(event.get(ContractVocabulary.EVENT_VERB_FIELD, "")) == from
			and (
				str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, ""))
				!= VerbMomentumComponent.OUTCOME_FAIL
			)
		):
			return offset
	return -1
