class_name WeaknessReadout
extends Node2D

const RankLook := preload("res://ui/rank_look.gd")
const HudCover := preload("res://ui/hud_cover.gd")
const WordRoom := preload("res://ui/word_room.gd")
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
## The line from a stack that had to leave its body, in the text's colour, and the dot it
## ends in on the body.
const LINK_WIDTH_PX := 1.0
const LINK_DOT_PX := 2.5
## Over the bodies and their bars, as the rank words are: hostiles join the tree after the
## player, and the line to a body in a crowd crosses the ones beside it.
const SPENDS_Z_INDEX := 1

var owner_actor: PlayerActor = null
## By body instance: what its stack's last search was made from, and the place it gave.
var _places := {}
## The same for the line that ties a moved stack to its body.
var _links := {}
var _searches := 0


func _ready() -> void:
	# World space, so the phrase sits over *other* bodies' positions rather than
	# being dragged around by the observing player's own transform.
	top_level = true


func _process(_delta: float) -> void:
	z_index = 0 if visible_spends().is_empty() else SPENDS_Z_INDEX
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


## Every stack `_draw()` puts on screen: its body, its lines as `placed_lines_over` gives
## them, and `link`, the line that ties a stack moved off its body's column to the body, else
## empty.
##
## A body with a spend line has its stack read whole wherever it stands on the screen: when a
## panel, another body or another word is in its place over the bars, it goes to the nearest
## clear one. Without spends, or with the body off the screen, the lines stay over the body.
func placed_stacks() -> Array[Dictionary]:
	var stacks: Array[Dictionary] = []
	var taken: Array[Rect2] = []
	for body in _observed():
		var lines := placed_lines_over(body)
		if lines.is_empty():
			continue
		var home := _rect_of(lines)
		var at := home
		var view := HudCover.world_view(owner_actor)
		if not _spend_line_of(body).is_empty() and view.intersects(RankLook.region_of(body)):
			at = _clear_place(home, body, view, taken)
			for line: Dictionary in lines:
				line["at"] += at.position - home.position
		var link := PackedVector2Array()
		if not _heads(at, home, body):
			link = _link(at, body)
		taken.append(at)
		stacks.append({"body": body, "lines": lines, "link": link})
	return stacks


func _draw() -> void:
	for stack: Dictionary in placed_stacks():
		var link: PackedVector2Array = stack["link"]
		if not link.is_empty():
			draw_line(to_local(link[0]), to_local(link[1]), TEXT_COLOR, LINK_WIDTH_PX)
			draw_circle(to_local(link[1]), LINK_DOT_PX, TEXT_COLOR)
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


## Whether the stack at `at` still reads as standing over `body` with nothing to tie it: no
## lower than its usual place `home`, and centred within the body's half width.
static func _heads(at: Rect2, home: Rect2, body: Actor) -> bool:
	var aside := absf(at.get_center().x - body.global_position.x)
	return at.position.y <= home.position.y and aside < RankLook.half_extent_of(body)


## Where the stack at `home` over `body` can be read in `view`, clear of the stacks already
## placed. Searched for only when something it depends on has moved: this runs every frame.
func _clear_place(home: Rect2, body: Actor, view: Rect2, placed: Array[Rect2]) -> Rect2:
	var hidden := HudCover.world_rects(owner_actor)
	hidden.append_array(placed)
	var crowd: Array[Rect2] = [RankLook.region_of(owner_actor)]
	for peer: Actor in owner_actor.peers():
		crowd.append(RankLook.region_of(peer))
		crowd.append(RankLook.drawn_rect_of(peer).grow(RankLook.WORD_ROOM_PX))
		var word := RankLook.word_rect_of(peer)
		if word.has_area():
			crowd.append(word)
	var region := RankLook.region_of(body)
	var id := body.get_instance_id()
	var key := [home, region, view, hidden, crowd]
	if not _places.has(id) or _places[id][0] != key:
		_searches += 1
		_places[id] = [key, WordRoom.nearest(home, region, view, hidden, crowd)]
	return _places[id][1]


## The line from the stack at `at` to `body`, clear of the rank word `body` shows.
func _link(at: Rect2, body: Actor) -> PackedVector2Array:
	var words: Array[Rect2] = []
	var others: Array[Rect2] = [RankLook.drawn_rect_of(owner_actor)]
	for peer: Actor in owner_actor.peers():
		if peer == body:
			continue
		others.append(RankLook.drawn_rect_of(peer))
		var word := RankLook.word_rect_of(peer)
		if word.has_area():
			words.append(word)
	var own := RankLook.word_rect_of(body)
	var drawn := RankLook.drawn_rect_of(body)
	var id := body.get_instance_id()
	var key := [at, drawn, own, words, others]
	if not _links.has(id) or _links[id][0] != key:
		_links[id] = [key, WordRoom.link(at, drawn, LINK_DOT_PX, own, words, others)]
	return _links[id][1]


## The rect the drawn `lines` fill.
static func _rect_of(lines: Array[Dictionary]) -> Rect2:
	var font := ThemeDB.fallback_font
	var rect := Rect2()
	for line: Dictionary in lines:
		var size := font.get_string_size(line["text"], HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE)
		var own := Rect2(line["at"] - Vector2(0.0, font.get_ascent(FONT_SIZE)), size)
		rect = rect.merge(own) if rect.has_area() else own
	return rect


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
