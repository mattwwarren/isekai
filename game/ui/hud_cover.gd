extends RefCounted

## What the local player's own screen hides of the world, so a word that hangs over a body
## can stand where it is read (RFC 0021 B4). The panels that are up all through a fight: the
## pools, the turn list, and the battle bar or the touch controls. A menu the player opens
## over the world is not here; it is meant to cover it.
##
## Rects are in world coordinates, the space the words are placed in. `player` is the local
## one, which `PlayerLocalSurfaces` has given its panels. Preloaded by its readers, as
## `rank_look.gd` is.

## Clear air a word keeps from a panel, in screen pixels.
const MARGIN_PX := 2.0
## Longer than any status line, so the line is taken at the widest it can be: a word does not
## move when the line's text changes.
const WIDEST_STATUS_PX := 1.0e6


## The part of the world on `player`'s screen.
static func world_view(player: PlayerActor) -> Rect2:
	return _to_world(player) * player.get_viewport_rect()


static func world_rects(player: PlayerActor) -> Array[Rect2]:
	var to_world := _to_world(player)
	var rects: Array[Rect2] = []
	for rect: Rect2 in _screen_rects(player):
		rects.append(to_world * rect.grow(MARGIN_PX))
	return rects


static func _to_world(player: PlayerActor) -> Transform2D:
	return player.get_viewport().get_canvas_transform().affine_inverse()


static func _screen_rects(player: PlayerActor) -> Array[Rect2]:
	var pool := player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	var turn := player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	var rects: Array[Rect2] = [pool.panel_rect(), turn.panel_rect()]
	var strip := pool.status_strip()
	if strip.is_visible_in_tree():
		rects.append(strip.get_global_transform() * Rect2(Vector2.ZERO, strip.size))
	var bar := player.screens.battle_action_menu()
	if bar.visible:
		var screen := player.get_viewport_rect().size
		rects.append(Rect2(0.0, bar.bar_top(), screen.x, screen.y - bar.bar_top()))
	rects.append_array(_touch_rects(player))
	return rects


## The touch controls, each circle as the box round it. An action circle's box reaches down
## over the cost chips, which hang below a small one.
static func _touch_rects(player: PlayerActor) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	var controls := player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls
	if controls == null:
		return rects
	var social_open := controls._social_menu_open
	var discs := TouchCluster.discs(controls)
	if social_open:
		var radius := TouchLayout.button_radius(controls)
		for action: String in TouchControls.SOCIAL_ACTIONS:
			discs.append({"center": controls.social_button_center(action), "radius": radius})
	var chips := TouchVerbCost.SECOND_ROW_Y_PX + VerbCostChip.CHIP_HEIGHT_PX * 0.5
	for disc: Dictionary in discs:
		var centre: Vector2 = disc["center"]
		var radius: float = disc["radius"]
		var box := Rect2(centre - Vector2.ONE * radius, Vector2.ONE * radius * 2.0)
		rects.append(box.expand(centre + Vector2(0.0, chips)))
	if TurnStrip.is_active(Arena.containing(player), player):
		rects.append(TouchLayout.status_rect(controls, WIDEST_STATUS_PX, social_open))
	return rects
