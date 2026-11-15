class_name StrikeAim
extends RefCounted

## The strike's default aim (#1044). The nearest hostile in reach wins; with
## none in reach, the nearest non-hostile body (neutral, friendly or follower)
## is aimed. Pure and stateless: the result is a function of positions and
## dispositions at read time, so the marker and the status line can call it
## every frame without changing anything. Another player is never aimed. Social
## verbs keep their own nearest-body query and do not come through here.
##
## Hostile is `Actor.is_opponent_of`, not a concept of its own.


## The body a strike would hit by default, or null when nothing is in reach.
static func aimed(player: PlayerActor) -> Actor:
	var spec := player.verb_controller.modified_spec(VerbParams.STRIKE)
	if spec == null:
		return null
	var hostile := player.nearest_peer_in_range(
		spec.range,
		func(other: Actor) -> bool: return other is PlayerActor or not player.is_opponent_of(other)
	)
	if hostile != null:
		return hostile
	return player.nearest_peer_in_range(
		spec.range, func(other: Actor) -> bool: return other is PlayerActor
	)


static func is_hostile(player: PlayerActor, body: Actor) -> bool:
	return player.is_opponent_of(body)


## What the body is called on screen: persona name, then the enemy archetype,
## then the actor id.
static func display_name(body: Actor) -> String:
	if not body.persona_name.is_empty():
		return body.persona_name
	if body is EnemySquare:
		var label := VerbTelegraphComponent.archetype_display_name((body as EnemySquare).archetype)
		if not label.is_empty():
			return label
	return "Enemy" if body is EnemySquare else "NPC"


## The status-line form: a neutral body carries a "(neutral)" tag.
static func status_name(player: PlayerActor, body: Actor) -> String:
	if is_hostile(player, body):
		return display_name(body)
	return "%s (neutral)" % display_name(body)
