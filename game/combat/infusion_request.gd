class_name InfusionRequest
extends RefCounted

## The one request path every battle surface uses for an infused press (RFC 0015 B3,
## #1012; D-INPUT: a new surface is a new way to ask, never a new thing that can be
## asked). Each predicate here is the authority's own, called rather than copied, so a
## press is never sent that the authority would silently demote or refuse. The authority
## still re-checks everything; this only keeps the client from asking for the impossible.


## The type the authority would honour for this press, or "" when it would demote it
## (an unheld type, a non-infusable verb, or an empty name).
static func legal_type(player: PlayerActor, verb: String, damage_type: String) -> String:
	return Infusion.chosen_type(player, verb, Infusion.aim_for(verb, damage_type))


## Whether a press of `verb` is dispatched at all: the turn gate and the body gate that
## `PlayerActor.request_battle_action` runs first. Exact, so "dispatched" means handed on.
static func can_press(player: PlayerActor, verb: String) -> bool:
	if player == null:
		return false
	var arena := Arena.containing(player)
	if arena == null:
		return false
	return arena.turn_controller.is_player_turn(player) and player._can_request_battle_action(verb)


## Whether the hotkey cycle may advance on this body: own turn, not a dead, downed or
## game-over body (`is_player_turn` rejects those), and no level-up pending.
static func can_cycle(player: PlayerActor) -> bool:
	if player == null:
		return false
	var arena := Arena.containing(player)
	if arena == null:
		return false
	return (
		arena.turn_controller.is_player_turn(player) and not arena.run_level_up.has_pending(player)
	)


## Sends one press. An empty `damage_type` is a plain request. A non-empty one is sent
## only when the authority would honour it; otherwise nothing is sent and false is
## returned. Never demotes a typed request to plain. True only after dispatch.
static func press(player: PlayerActor, verb: String, damage_type := "", hold := false) -> bool:
	if not can_press(player, verb):
		return false
	if damage_type.is_empty():
		player.request_battle_action(verb, null, 0, "", hold)
		return true
	if legal_type(player, verb, damage_type) != damage_type:
		return false
	player.request_battle_action(verb, null, 0, damage_type, hold)
	return true


## A press from a surface that carries the armed type and the hold flag in a selector
## (the number keys, the strike and social buttons, touch). Only an infusable verb takes
## the armed type; a non-infusable one goes plain and leaves it armed. The selector's type
## is consumed only when the press was dispatched with a non-empty type; its hold flag is
## consumed (one-shot, R2) whenever the press was dispatched at all.
static func press_armed(player: PlayerActor, verb: String, selector: InfusionSelector) -> bool:
	var armed := ""
	if player != null and verb in Infusion.INFUSABLE_VERBS:
		armed = selector.armed(Infusion.held_types(player.actor_id))
	var holding := selector.is_holding()
	var sent := press(player, verb, armed, holding)
	if sent and not armed.is_empty():
		selector.consume()
	if sent and holding:
		selector.consume_hold()
	return sent


## Whether an infused press of `verb` is short in mana now (the hint's condition). Reads
## the same authored spec the authority passes to `VerbPayment.begin`.
static func short_on_mana(player: PlayerActor, verb: String) -> bool:
	var params := player.verb_controller.verb_params
	if params == null:
		return false
	var spec := params.get_spec(verb)
	return spec != null and VerbPayment.infusion_short(player, spec)
