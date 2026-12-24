extends Node

## Puts each rank word on this player's screen where it names its own body (RFC 0021 B4).
## A word at a fixed corner lands under or on the next body of the same encounter, and
## behind whatever panel is there, so each takes the first of `RankLook.word_spots` that is
## clear. Attached in code under the local player only: which panels are up is that player's
## own screen's business, and every peer places its own copies of the words.
##
## The word's text and whether it is shown stay `EnemySquare`'s.

const RankLook := preload("res://ui/rank_look.gd")
const HudCover := preload("res://ui/hud_cover.gd")
const WordRoom := preload("res://ui/word_room.gd")
const NODE_NAME := "RankWordPlacer"

var owner_actor: PlayerActor = null


func _process(_delta: float) -> void:
	var bodies: Array[Actor] = [owner_actor]
	bodies.append_array(owner_actor.peers())
	var view := HudCover.world_view(owner_actor)
	bodies = bodies.filter(
		func(body: Actor) -> bool: return view.intersects(RankLook.region_of(body))
	)
	var named := bodies.filter(
		func(body: Actor) -> bool: return not RankLook.word_rect_of(body).size.is_zero_approx()
	)
	# Most frames have no ranked body in view, and reading the panels is the dear part.
	if named.is_empty():
		return
	var hidden := HudCover.world_rects(owner_actor)
	for body: EnemySquare in named:
		var size := RankLook.word_rect_of(body).size
		var taken: Array[Rect2] = hidden.duplicate()
		for other: Actor in bodies:
			if other != body:
				taken.append(RankLook.region_of(other))
				# A word's height more below, where the word would stand as that body's name.
				var room := RankLook.drawn_rect_of(other).grow(RankLook.WORD_ROOM_PX)
				taken.append(room.grow_side(SIDE_BOTTOM, size.y))
		var spots := RankLook.word_spots(body, size)
		var at := spots[-1]
		for spot: Vector2 in spots:
			if WordRoom.is_clear(Rect2(body.global_position + spot, size), view, taken):
				at = spot
				break
		RankLook.word_of(body).position = at
		hidden.append(Rect2(body.global_position + at, size))
