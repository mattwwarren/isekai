class_name WeaknessReadout
extends Node2D

const NODE_NAME := "WeaknessReadout"

## Observe's second payoff (RFC 0012 B5, D-TYPE). While a body's reveal for this
## player is running, one phrase floats over it, `weak to heat`, naming the damage
## type a strike deals extra damage with, and never the resistance figure behind
## it: a word is something to act on, a number is something to compute. A body
## with no weakness shows nothing, exactly as before.
##
## Nothing new is replicated. The word is derived on this peer from the body's
## replicated `resist` through `Attack.weakness_of`, the one decider B4's own
## multiplier is read from, gated on the replicated `observed_by` window exactly
## as `AttentionLine` gates its line. The authority gates the reveal by stamping
## that window, and every peer reads the same deadline against the same tick.
##
## Attached in code under the owning `PlayerActor` and only there, never baked
## into `player_actor.tscn`: that scene replicates to every peer, so a readout in
## it would ride each remote copy and show every player what everyone else has
## observed. Same mechanism, and same reason, as the attention line beside it.
##
## Split into a pure query and `_draw()` for the same reason `AttentionLine` is: a
## headless run has no viewport to read a drawing back out of.

const FONT_SIZE := 10
## Clear air between the top of the body and the baseline of the text.
const MARGIN_PX := 6.0
## Muted, so the phrase reads as a note on the body rather than a warning on it.
const TEXT_COLOR := Color(0.9, 0.85, 0.3, 0.9)

var owner_actor: PlayerActor = null


func _ready() -> void:
	# World space, so the phrase sits over *other* bodies' positions rather than
	# being dragged around by the observing player's own transform.
	top_level = true


func _process(_delta: float) -> void:
	queue_redraw()


## The query the suite drives: every observed peer with a weakness, as its id, the
## word and where it is. `at` is the body's world position, as `AttentionLine`'s
## `from` is; `_draw()` derives where the text goes from it, and that offset is
## presentation, which a headless run cannot read back.
func visible_words() -> Array[Dictionary]:
	var words: Array[Dictionary] = []
	for body in _revealed():
		(
			words
			. append(
				{
					"actor_id": body.actor_id,
					"word": Attack.weakness_of(body.resist),
					"at": body.global_position,
				}
			)
		)
	return words


## The phrase the player reads. Static so a test pins the copy without a viewport.
static func text_for(word: String) -> String:
	return "weak to %s" % word


func _draw() -> void:
	var font := ThemeDB.fallback_font
	for body in _revealed():
		var text := text_for(Attack.weakness_of(body.resist))
		var size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE)
		# `draw_string` anchors on the baseline and left edge, so the measured width
		# centres the text over the body.
		var lift := Vector2(size.x * 0.5, body.half_extent() + MARGIN_PX)
		var at := to_local(body.global_position) - lift
		draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE, TEXT_COLOR)


## Peers whose reveal for this player is running and that have a weakness to name.
## True while the body's mark for this player is still ahead of the run clock
## (`Actor.is_observed_by`), against the same replicated tick the authority
## stamped it on.
func _revealed() -> Array[Actor]:
	var found: Array[Actor] = []
	if owner_actor == null:
		return found
	for peer in owner_actor.peers():
		var other: Actor = peer
		if (
			other.is_observed_by(owner_actor.actor_id)
			and not Attack.weakness_of(other.resist).is_empty()
		):
			found.append(other)
	return found
