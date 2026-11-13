class_name AuraForm
extends RefCounted

## RFC 0015 B5 (#984), D-LIVEFORMS: the aura form. A fired skill's
## `{form: aura, radius, disposition_delta, when}` shifts the disposition of every
## non-player targetable body within `radius` px (edge to edge) by
## `disposition_delta`, scaled by proficiency and clamped to [-1, 1]. Additive, so a
## positive delta is friendlier (Decision 1): a hostile sits below -0.3, and a
## positive delta moves it toward non-hostile.
##
## Fire time only. `VerbController._resolve` calls `pulse` on the same "`_apply`
## was reached" gate the skill's mana uses, after `stamp_applied`. The pulse
## happens only for pulse verbs (`TurnBasedCombat.TURN_ACTIONS` less block and jump,
## Decision 2) and only while the body is in combat. Its mana is the existing
## once-per-fire charge in `_apply`; `pulse` charges nothing. Each body's `when` is
## read against a duplicate of the pre-payment `ctx` with the three target-keyed
## fields overlaid from `build_ctx(body)`, and `ctx` itself is never mutated.
##
## Records no defeat (Decision 3): no XP and no D-DEFEATPAY refund. Floor clear
## reads `disposition_kind`, so an aura neutralises for clearing only. The extension
## point for a later change is one line after the shift.

## Verbs that do not pulse: a block holds the body still and a jump is airborne.
const NON_PULSE_VERBS := [VerbParams.BLOCK, VerbParams.JUMP]
## The `VerbController.build_ctx` keys that depend on the candidate body. Pinned
## against `build_ctx` by a test, so a rename there fails loudly.
const TARGET_CTX_FIELDS := ["target_kind", "target_will_pct", "distance"]


## The verbs an aura pulses on: the turn actions less `NON_PULSE_VERBS`.
static func pulse_verbs() -> Array:
	var verbs: Array = []
	for verb: String in TurnBasedCombat.TURN_ACTIONS:
		if not NON_PULSE_VERBS.has(verb):
			verbs.append(verb)
	return verbs


## Shifts every eligible body near `actor` for each fired aura. `ctx` and `world`
## are the pre-payment read `_resolve` already holds.
static func pulse(
	actor: Actor, fired_skill_ids: Array, verb: String, ctx: Dictionary, world: Dictionary
) -> void:
	if not pulse_verbs().has(verb) or not actor.verb_controller.is_in_combat():
		return
	for row: Dictionary in LiveForms.fired_effects(actor, fired_skill_ids, LiveForms.AURA_FORM):
		var aura: Dictionary = row["effect"]
		var radius := float(aura.get("radius", 0.0))
		var delta := EffectInterpreter.scale_toward_neutral(
			float(aura.get("disposition_delta", 0.0)), "add", float(row["scale"])
		)
		var when: Variant = aura.get("when")
		for peer: Variant in actor.peers():
			var body: Actor = peer
			if body is PlayerActor or actor.edge_distance_to(body) > radius:
				continue
			var body_ctx: Dictionary = ctx.duplicate()
			var target_ctx := actor.verb_controller.build_ctx(body)
			for field: String in TARGET_CTX_FIELDS:
				body_ctx[field] = target_ctx[field]
			if when != null and not MotifMatcher.evaluate_condition(when, body_ctx, world):
				continue
			body.disposition = clampf(body.disposition + delta, -1.0, 1.0)
