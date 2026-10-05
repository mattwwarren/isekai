class_name Checkpoint
extends FloorTrigger

## Where death sends you back to (D-DEATH), where the warp menu can send you
## forward to, and where a run is put back together: every touch also attempts a
## meditation (D-MEDITATE), which refills the player if they are standing on
## neutral ground and out of combat. Built in code by `Arena._place_triggers` at
## the room the document's own top-level `checkpoint` field names; the trigger
## scaffolding itself is `FloorTrigger`'s.
##
## It is also a landmark: the stairs' plate, a violet cross standing on a base,
## and copy that names it and says what it is for. Violet, because the stairs
## down are cyan, the stairs up amber and a cleared stairs green; a cross on a
## base, because it is a place to stop rather than a direction to go.

const MARKER_NAME := "CheckpointMarker"
const MARKER_ACCENT := Color(0.78, 0.52, 1.0, 1.0)
const TITLE_TEXT := "CHECKPOINT"
const SUBTITLE_TEXT := "MEDITATE HERE"

## The glyph sits in the plate's band the stairs' steps use (y -22..24), so
## both plates read equally full. The cross is centred at (0, -4).
const GLYPH_VERTICAL := "GlyphVertical"
const GLYPH_VERTICAL_POSITION := Vector2(-3.0, -22.0)
const GLYPH_VERTICAL_SIZE := Vector2(6.0, 36.0)
const GLYPH_HORIZONTAL := "GlyphHorizontal"
const GLYPH_HORIZONTAL_POSITION := Vector2(-18.0, -7.0)
const GLYPH_HORIZONTAL_SIZE := Vector2(36.0, 6.0)
const GLYPH_BASE := "GlyphBase"
const GLYPH_BASE_POSITION := Vector2(-16.0, 18.0)
const GLYPH_BASE_SIZE := Vector2(32.0, 6.0)

## The room this checkpoint stands in, so the arena can record *which* one was
## reached rather than only that one was.
@export var room_id := ""


## Built on every peer the same way: a client builds the floor from the
## authority's document, so the marker needs no replication of its own.
func _ready() -> void:
	super()
	_build_marker_backplate(MARKER_NAME, MARKER_ACCENT)
	_build_glyph()
	_build_marker_labels(TITLE_TEXT, SUBTITLE_TEXT, MARKER_ACCENT)


## Recording a checkpoint is the authority's (D-AUTH), for the same reason
## descent is: a client that recorded its own would be able to warp somewhere it
## had never stood. The meditation it also attempts is the authority's for a
## stronger reason still — it writes hp, mana and exhaustion.
##
## Every touch attempts one, the first included. #143 held the first touch back
## because a rest also rebuilt the roster, so resting on arrival would have
## handed back the fight the player had just walked through. Meditation rebuilds
## nothing, and the gate it does need — neutral ground, out of combat
## (`Meditation.try_meditate`) — already refuses exactly the case that rule was
## standing in for.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	var already_recorded := arena.floor_state.is_checkpoint_visited(arena.floor_index, room_id)
	arena.floor_state.record_checkpoint(arena.floor_index, room_id)
	var meditated := arena.meditation.try_meditate(body as PlayerActor)
	return not already_recorded or meditated


## Flat bars, the same way the stairs draw their steps: no asset to drift from
## the generated geometry. Vertical, horizontal, then base.
func _build_glyph() -> void:
	_add_glyph_bar(GLYPH_VERTICAL, GLYPH_VERTICAL_POSITION, GLYPH_VERTICAL_SIZE)
	_add_glyph_bar(GLYPH_HORIZONTAL, GLYPH_HORIZONTAL_POSITION, GLYPH_HORIZONTAL_SIZE)
	_add_glyph_bar(GLYPH_BASE, GLYPH_BASE_POSITION, GLYPH_BASE_SIZE)


func _add_glyph_bar(bar_name: String, bar_position: Vector2, bar_size: Vector2) -> void:
	var bar := ColorRect.new()
	bar.name = bar_name
	bar.position = bar_position
	bar.size = bar_size
	bar.color = MARKER_ACCENT
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bar)
