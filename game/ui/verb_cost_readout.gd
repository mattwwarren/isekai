class_name VerbCostReadout
extends RefCounted

## What a verb costs, read off the body for the cost chips (RFC 0018 H4, #1086): the pool it
## draws from, the amount the next press will charge, the mana an infused press adds and the
## turns left on its cooldown. Static and pure, shaped like `PoolReadout`, so a suite pins it
## without a scene and the battle bar and the touch circles read one answer. Colours are not
## chosen here; the chips ask `PoolReadout.hue`.
##
## Every verb is paid from the BODY pool (`VerbPayment.charge` takes `spec.cost` from it). Only
## an infusion draws MANA, at `VerbPayment.infusion_mana` of the authored spec, never discounted.
## No verb spends HP or will; they are only hit. A verb in `VerbController.DRAINED_WHILE_HELD`
## (block, sprint) is not charged on press but drained per second while held, undiscounted, so
## it reads `modified_spec(verb).cost` as a rate and skips the momentum preview.
##
## Authority only for the streak and the cooldown (RFC 0018 H2, #1085 replicates them to their
## owner): a connected guest holds neither, so it reads the base cost and no cooldown.
##
## Deliberately NOT previewed, because each is decided inside `VerbController._resolve` after
## the press:
## - skill folds on `verb.<id>.cost` (`EffectInterpreter.effective_spec` records momentum state,
##   so UI never calls it);
## - a skill's own mana cost (`skill_mana_cost`);
## - the backlash remap (`VerbController._through_backlash`), which can charge a different verb
##   than the button's;
## - exhaustion adjustments (the woozy cooldown, dark-energy power, the backlash drift's reach);
## - the fallback markup (`VerbPayment.fallback_markup`, mana paying the whole unit when body is
##   short).
##
## Callers ask only in combat: out of it nothing is charged (`VerbController._apply`).

## 15 times 0.8 can come out as 12.000000000000002, which a bare `ceili` would show as 13.
const AMOUNT_EPSILON := 0.001


## `{pool, amount, per_second, infusion_mana, cooldown}` for `verb`, or `{}` for a null body, a
## verb outside the fixed thirteen (`VerbController.modified_spec` asserts on one) or a verb with
## no spec. `amount` is whole points, rounded up so it never undershoots the charge, and 0 for
## a free verb. `infusion_mana` is non-zero only when `infused` and the verb can be infused.
static func read(player: Actor, verb: String, infused := false) -> Dictionary:
	if player == null or not verb in VerbParams.VERB_IDS:
		return {}
	var controller := player.verb_controller
	var spec := controller.modified_spec(verb)
	if spec == null:
		return {}
	var replica := ActorAttributes.is_replica(player)
	var cost := spec.cost
	var per_second := false
	if verb in VerbController.DRAINED_WHILE_HELD:
		per_second = true
	elif not replica:
		cost = player.verb_momentum_component.preview_cost(verb, cost)
	var amount := 0
	if cost > 0.0:
		amount = ceili(cost - AMOUNT_EPSILON)
	return {
		"pool": &"body",
		"amount": amount,
		"per_second": per_second and amount > 0,
		"infusion_mana": _infusion_mana(controller, verb) if infused else 0,
		"cooldown": 0 if replica else controller.cooldown_remaining_turns(verb),
	}


## Whole mana points an infused `verb` adds, from the authored spec exactly as
## `InfusionRequest.short_on_mana` reads it, so the chip and the "!" hint cannot disagree.
static func _infusion_mana(controller: VerbController, verb: String) -> int:
	if not verb in Infusion.INFUSABLE_VERBS:
		return 0
	var authored := controller.verb_params.get_spec(verb)
	if authored == null:
		return 0
	return ceili(VerbPayment.infusion_mana(authored))
