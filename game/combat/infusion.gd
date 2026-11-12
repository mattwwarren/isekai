class_name Infusion
extends RefCounted

## D-INFUSE (RFC 0015 B3): a verb may carry one damage type the actor holds. The
## client names it in `aim` under `AIM_KEY`; the authority never trusts the name.
## `chosen_type` honours it only when the verb is infusable, the type is one
## `Attack.engine_type` accepts, and the acting body's own `SkillLedger` carries
## it. Anything else resolves the plain verb with no error.
##
## Static and stateless, like `BacklashRemap`: `VerbController` learns *that* a
## press is infused and reads the type through here, never how it is validated.

## The `aim` key the infusion rides under (the same carry `BacklashRemap` uses
## for its drift).
const AIM_KEY := "infusion"

## The shared social-verb collection. This helper is dependency-neutral, so the
## controller and both battle-panel surfaces can consume one ordered source.
const SOCIAL_VERBS := [
	SocialVerbs.PERSUADE,
	SocialVerbs.INTIMIDATE,
	SocialVerbs.DECEIVE,
	SocialVerbs.SOOTHE,
]

## Only the strike and the four social verbs can be infused (D-INFUSE). Spelled
## with the shared social collection so this file does not form a script cycle
## with the controller.
const INFUSABLE_VERBS := (
	[
		VerbParams.STRIKE,
	]
	+ SOCIAL_VERBS
)


## The damage types `actor_id` holds, in `ContractLoader.damage_types()` order so
## every peer reads one order. A body holds a type when one of its skills carries
## an effect typed with it, a simple effect or a `shape`, whatever the target,
## op or `when`. Empty for a body that may not apply skills (#922).
static func held_types(actor_id: String) -> Array:
	if not EffectInterpreter.may_apply_skills(actor_id):
		return []
	var carried := {}
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		for effect: Variant in skill.get("effects", []):
			if typeof(effect) != TYPE_DICTIONARY:
				continue
			var raw := str((effect as Dictionary).get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))
			var type := Attack.engine_type(raw)
			if not type.is_empty():
				carried[type] = true
	var held: Array = []
	for type: String in ContractLoader.damage_types():
		if carried.has(type):
			held.append(type)
	return held


## The type `aim` names for this press, or "" when there is none to honour: no
## name, a name that is not a string or is empty, a verb that cannot be infused,
## or a type the actor does not hold.
static func chosen_type(actor: Actor, verb: String, aim: Dictionary) -> String:
	if not verb in INFUSABLE_VERBS:
		return ""
	var named: Variant = aim.get(AIM_KEY, "")
	if typeof(named) != TYPE_STRING:
		return ""
	var damage_type := str(named)
	if damage_type.is_empty() or not damage_type in held_types(actor.actor_id):
		return ""
	return damage_type


## The `aim` fragment a client sends for an infused press. Empty for a plain verb
## or a non-infusable one, so merging it is always safe.
static func aim_for(verb: String, damage_type: String) -> Dictionary:
	if damage_type.is_empty() or not verb in INFUSABLE_VERBS:
		return {}
	return {AIM_KEY: damage_type}


## The panel's key for an infused button, e.g. `strike+heat`.
static func button_key(verb: String, damage_type: String) -> String:
	return "%s+%s" % [verb, damage_type]


## The panel's label for an infused button, e.g. `strike + heat`.
static func label(verb: String, damage_type: String) -> String:
	return "%s + %s" % [verb, damage_type]
