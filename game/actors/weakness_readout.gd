class_name WeaknessReadout
extends Node2D

const RankLook := preload("res://ui/rank_look.gd")
const NODE_NAME := "WeaknessReadout"

## Observe's second payoff (RFC 0012 B5, D-TYPE). While a body's reveal for this
## player is running, one phrase floats over it, `weak to heat`, naming the damage
## type a strike deals extra damage with, and never the resistance figure behind
## it: a word is something to act on, a number is something to compute. A body
## with no weakness shows nothing, exactly as before.
##
## The same window also names the reaction the body leans to (RFC 0020 B4), `leans to
## counter`, one line above the weakness when both show. It is derived here from the
## replicated `archetype` through `Clash.lean_of`, never from the live odds, and shown
## whatever the body's disposition, since a soothed body can still react.
##
## And it names what a body's points bought (RFC 0021 B4), `fast, fast, crushing`, one word
## a purchase, above the other two and never a figure. That line only a ranked body has.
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
## The same baseline for a body with a spend line: over its bars, whose top is 49 px up.
const ABOVE_BARS_PX := 55.0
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


## Every observed peer that leans to one reaction, as `visible_words` gives a weakness:
## its id, the reaction and where it is.
func visible_leans() -> Array[Dictionary]:
	var leans: Array[Dictionary] = []
	for body in _observed():
		var lean := _lean_of(body)
		if not lean.is_empty():
			leans.append({"actor_id": body.actor_id, "word": lean, "at": body.global_position})
	return leans


## Every observed peer whose points bought something, as `visible_words` gives a weakness:
## its id, the line of words and where it is.
func visible_spends() -> Array[Dictionary]:
	var spends: Array[Dictionary] = []
	for body in _observed():
		var line := _spend_line_of(body)
		if not line.is_empty():
			spends.append({"actor_id": body.actor_id, "word": line, "at": body.global_position})
	return spends


## The phrase the player reads. Static so a test pins the copy without a viewport.
static func text_for(word: String) -> String:
	return "weak to %s" % word


static func lean_text_for(reaction: String) -> String:
	return "leans to %s" % reaction


## The phrases an observed `body` shows, from the one nearest it up.
static func lines_over(body: Actor) -> Array[String]:
	var lines: Array[String] = []
	var weakness := Attack.weakness_of(body.resist)
	if not weakness.is_empty():
		lines.append(text_for(weakness))
	var lean := _lean_of(body)
	if not lean.is_empty():
		lines.append(lean_text_for(lean))
	var spends := _spend_line_of(body)
	if not spends.is_empty():
		lines.append(spends)
	return lines


## How far above `body`'s centre the first line's baseline stands. Three lines would run
## through the bars, so a body with a spend line starts its stack over them.
static func first_line_lift(body: Actor) -> float:
	if _spend_line_of(body).is_empty():
		return body.half_extent() + MARGIN_PX
	return ABOVE_BARS_PX


## Each of `lines_over` with `at`, the global left end of its baseline: centred over the
## body and stacked upward from `first_line_lift`.
static func placed_lines_over(body: Actor) -> Array[Dictionary]:
	var placed: Array[Dictionary] = []
	var lift := first_line_lift(body)
	for text: String in lines_over(body):
		var size := ThemeDB.fallback_font.get_string_size(
			text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE
		)
		placed.append({"text": text, "at": body.global_position - Vector2(size.x * 0.5, lift)})
		lift += size.y
	return placed


## Every stack `_draw()` puts on screen: its body, and its lines as `placed_lines_over`
## gives them.
func placed_stacks() -> Array[Dictionary]:
	var stacks: Array[Dictionary] = []
	for body in _observed():
		var lines := placed_lines_over(body)
		if not lines.is_empty():
			stacks.append({"body": body, "lines": lines})
	return stacks


func _draw() -> void:
	for stack: Dictionary in placed_stacks():
		for line: Dictionary in stack["lines"]:
			draw_string(
				ThemeDB.fallback_font,
				to_local(line["at"]),
				line["text"],
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				FONT_SIZE,
				TEXT_COLOR
			)


## The reaction `body` leans to, or "". Only an `EnemySquare` has an archetype.
static func _lean_of(body: Actor) -> String:
	return Clash.lean_of((body as EnemySquare).archetype) if body is EnemySquare else ""


## What `body`'s points bought, in words, or "". Only an `EnemySquare` has spends.
static func _spend_line_of(body: Actor) -> String:
	return RankLook.spend_line((body as EnemySquare).spends) if body is EnemySquare else ""


## Observed peers that have a weakness to name.
func _revealed() -> Array[Actor]:
	return _observed().filter(
		func(body: Actor) -> bool: return not Attack.weakness_of(body.resist).is_empty()
	)


## Peers whose reveal for this player is running: the body's mark for this player is
## still ahead of the run clock (`Actor.is_observed_by`), against the same replicated
## tick the authority stamped it on.
func _observed() -> Array[Actor]:
	var found: Array[Actor] = []
	if owner_actor == null:
		return found
	for peer in owner_actor.peers():
		var other: Actor = peer
		if other.is_observed_by(owner_actor.actor_id):
			found.append(other)
	return found
