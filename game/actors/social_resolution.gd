class_name SocialResolution
extends RefCounted

## One social verb, resolved on the authority (D-SOCIAL): what it spends from
## the target's will, and which break the verb that emptied the bar picks.
## Stateless and static, like `StrikeSwing`. Moved out of `VerbController`
## (#757), which sat near gdlint's `max-file-lines` ceiling;
## `VerbController._apply` calls `resolve` for its social branch and then
## `VerbController._stamp_social` on the outcome. `actor` is the caster and
## `params` its `SocialParams`; every piece of state lives on the bodies.


## D-SOCIAL: a social verb spends the same power column a strike reads for hp,
## against will instead — except soothe, which buys disposition and never
## empties anything. Will at zero is a decision, not a death.
static func resolve(
	actor: Actor, params: SocialParams, verb: String, spec: VerbSpec, target: Actor
) -> String:
	if target == null:
		return "fail"
	if verb == VerbParams.SOOTHE:
		_soothe(actor, params, target)
		return "success"
	var damage := _social_will_damage(actor, params, verb, spec, target)
	target.will = maxf(0.0, target.will - damage)
	if target.will <= 0.0:
		_break_will(actor, params, verb, target)
	LiveForms.convert(actor, spec, target, LiveForms.POOL_WILL, damage)
	return "success"


## The only social verb that cannot break a will. Enough accumulated goodwill
## makes the square come along instead — which is not a break, but runs on the
## same clock as one.
static func _soothe(actor: Actor, params: SocialParams, target: Actor) -> void:
	var gain := params.soothe_disposition_gain
	target.disposition = clampf(target.disposition + gain, -1.0, 1.0)
	if target.is_will_broken():
		return
	if target.disposition >= params.follow_disposition_threshold:
		_focus(target, actor)
		target.last_extracted_rumor_text = ""
		target.enter_break_state(SocialParams.FOLLOW_STATE, params.follow_duration_ms)


## Power times how the target already feels about you: a hostile square is easy
## to threaten and hard to talk round, and a friendly one is the reverse.
## Deceive reads the target's own attention instead of its disposition, and the
## player's WIS defends against all three.
static func _social_will_damage(
	actor: Actor, params: SocialParams, verb: String, spec: VerbSpec, target: Actor
) -> float:
	var factor := 1.0
	match verb:
		VerbParams.PERSUADE:
			factor = 1.0 + target.disposition
		VerbParams.INTIMIDATE:
			factor = 1.0 - target.disposition
		VerbParams.DECEIVE:
			if target.is_observed_by(actor.actor_id):
				factor = params.deceive_observed_multiplier
	var damage := maxf(0.0, spec.power * factor)
	if target is PlayerActor:
		var defence := 1.0 - (target as PlayerActor).wis / params.wis_divisor
		damage *= maxf(0.0, defence)
	return damage


## Which verb emptied the bar picks what the square does next (D-SOCIAL). Will
## comes back full in every branch — `enter_break_state` is what restores it.
static func _break_will(actor: Actor, params: SocialParams, verb: String, target: Actor) -> void:
	# Cleared before the branch that might restamp it, so what one break took out
	# of this pocket cannot still be hanging off the body when the next, unrelated
	# break lands and the banner reads it as freshly extracted.
	target.last_extracted_rumor_text = ""
	match verb:
		VerbParams.PERSUADE:
			# A yield is the one break that changes what the square *is* rather
			# than only what it is doing, which is why it clears a floor.
			target.disposition = maxf(target.disposition, 0.0)
			target.dialogue_affordance_open = true
			# A square talked round gives up what it knows, the same as one
			# threatened into it (`_break_into_flight`): the acceptance criterion
			# names both verbs, and only intimidate ever did.
			if target.has_rumor():
				_extract_rumor(actor, target)
			_focus(target, null)
			target.enter_break_state(SocialParams.YIELD_STATE, params.yield_duration_ms)
		VerbParams.INTIMIDATE:
			_break_into_flight(actor, params, target)
		VerbParams.DECEIVE:
			_focus(target, _nearest_ally_of(actor, target))
			target.enter_break_state(SocialParams.BETRAY_STATE, params.betray_duration_ms)


## Intimidate's two branches: a square already hurt just runs, and one that is
## not gives up what it knows on the way out — unless it knows nothing, in
## which case it runs too.
static func _break_into_flight(actor: Actor, params: SocialParams, target: Actor) -> void:
	_focus(target, actor)
	if target.hp_percent() >= params.extract_hp_pct and target.has_rumor():
		_extract_rumor(actor, target)
		target.enter_break_state(SocialParams.EXTRACT_STATE, params.flee_duration_ms)
		return
	target.enter_break_state(SocialParams.FLEE_STATE, params.flee_duration_ms)


## One rumor, moved out of the target's pocket and into the caster's — and
## stamped back onto the target as plain text, because the banner that reads it
## is drawn by the body that gave the rumor up rather than by the one that took
## it (the same receiving-end convention `VerbController._stamp_social` follows).
static func _extract_rumor(actor: Actor, target: Actor) -> void:
	var rumor := target.take_rumor()
	actor.rumors.append(rumor)
	target.last_extracted_rumor_text = str(rumor.get("text", ""))


## A break state is a change of focus as much as a change of behaviour, and
## `attention_id` is what an observer's line reads — so the two move together.
## `Actor.set_attention` (overridden on `EnemySquare` to also keep
## `attack_target` in sync) owns what "focus" means for a given body, so this
## has no reason to know which kind of `Actor` it is aiming.
static func _focus(target: Actor, on: Actor) -> void:
	target.set_attention(on)


## Who a betrayed body turns on: the nearest body on its own side — its own
## disposition band — other than the deceiver, measured from the betrayed body
## rather than from the deceiver, since it is the one that has to walk there. A
## deceived square turns on another hostile; a deceived player turns on another
## neutral body, never a monster (D-SOCIAL: a player's will breaks exactly as
## any body's does). Same search `Actor.nearest_peer_in_range` already
## generalizes for the player's aim and the enemy's own target search.
static func _nearest_ally_of(actor: Actor, target: Actor) -> Actor:
	var side := target.disposition_kind()
	return target.nearest_peer_in_range(
		INF, func(other: Actor) -> bool: return other == actor or other.disposition_kind() != side
	)
