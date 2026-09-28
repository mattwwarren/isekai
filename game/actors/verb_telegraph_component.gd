class_name VerbTelegraphComponent
extends Node

## What a verb looks like from the *acting* end, and the one receiving-end
## channel that is about attention rather than damage.
##
## Sibling to `HitFeedbackComponent` rather than part of it: that class's own
## docstring scopes it to "what a landed verb looks like from the receiving
## end", and R4's channel discipline is only worth anything if the channels stay
## in separate files. This one owns the dodge trail and strike arc on the body
## that acted, and the social ring, eye ring, break banner and break marker on
## the body that was acted upon.
##
## Reads its triggers exactly the way `HitFeedbackComponent` reads hp and will:
## by diffing the actor's own replicated breadcrumbs in `_process`. A verb
## resolves on the authority, which a remote peer never runs, so the fields are
## what actually reach every peer and the fields are what the visuals watch. A
## signal at the resolution site would fire on exactly one process.

## Every field this component diffs is stamped by `VerbController` and
## replicated by both scenes' server-owned `SceneReplicationConfig`.
var _prev_dodge_at_ms := 0
var _prev_strike_at_ms := 0
var _prev_social_at_ms := 0
var _prev_observed_deadline := 0
var _prev_break_until_ms := 0

## The dodge trail is spawned across several frames rather than all at once, so
## it needs a countdown of its own between the diff that started it and the last
## image it owes. Driven off the same wall clock the spacing is specified in,
## not off a frame count.
var _afterimages_owed := 0
var _next_afterimage_at_ms := 0

var _afterimages: Array[DodgeAfterimage] = []
var _strike_arc: StrikeArc = null
var _social_ring: SocialRing = null
var _eye_ring: EyeRing = null
var _break_marker: BreakMarker = null

@onready var _actor := get_parent() as Actor


## Seeded from whatever the body already carries, the same way
## `HitFeedbackComponent` seeds `_prev_hp`. A body that spawns with breadcrumbs
## already replicated onto it must not draw somebody else's dodge on its first
## frame.
##
## The standing badge is the one exception: `_process()` only announces a
## *rise* in `will_break_until_ms`, so a peer whose component attaches after a
## yield/follow is already active (late join, reconnect) would never see one —
## nothing rises for it, ever. Spawning the marker here too, on the state this
## body already carries, covers that peer without waiting for a diff that will
## never come.
func _ready() -> void:
	_prev_dodge_at_ms = _actor.last_dodge_at_ms
	_prev_strike_at_ms = _actor.last_strike_at_ms
	_prev_social_at_ms = _actor.last_social_at_ms
	_prev_observed_deadline = _max_observed_deadline()
	_prev_break_until_ms = _actor.will_break_until_ms
	if SocialParams.is_standing_break_state(_actor.will_break_state):
		_spawn_break_marker()


func _process(_delta: float) -> void:
	_forget_freed()
	if _actor.last_dodge_at_ms != _prev_dodge_at_ms:
		_prev_dodge_at_ms = _actor.last_dodge_at_ms
		_arm_dodge_trail()
	_tick_dodge_trail()
	if _actor.last_strike_at_ms != _prev_strike_at_ms:
		_prev_strike_at_ms = _actor.last_strike_at_ms
		_spawn_strike_arc()
	if _actor.last_social_at_ms != _prev_social_at_ms:
		_prev_social_at_ms = _actor.last_social_at_ms
		_spawn_social_ring()
	# A break is a deadline that was just pushed out. Unlike `observed_by`'s,
	# this one also comes *back* — `EnemySquare._leave_break_state()` zeroes it
	# when the break ends — so the previous value is tracked in both directions
	# and only a rise announces. Latching a high-water mark instead would
	# swallow, say, a 12s flee that lands after an expired 30s yield.
	if _actor.will_break_until_ms != _prev_break_until_ms:
		var rose := _actor.will_break_until_ms > _prev_break_until_ms
		_prev_break_until_ms = _actor.will_break_until_ms
		if rose:
			_announce_break()
	# Strictly greater rather than merely different: `observed_by` entries are
	# only ever pushed further out, and a mark that expired and was erased must
	# not read as a fresh one.
	var deadline := _max_observed_deadline()
	if deadline > _prev_observed_deadline:
		_prev_observed_deadline = deadline
		_spawn_eye_ring()


func active_afterimage_count() -> int:
	return _afterimages.size()


func active_afterimage_spawned_at_ms() -> Array:
	var stamps: Array = []
	for image in _afterimages:
		stamps.append(image.spawned_at_ms)
	return stamps


func active_strike_arc() -> StrikeArc:
	return _strike_arc


func active_social_ring() -> SocialRing:
	return _social_ring


func active_eye_ring() -> EyeRing:
	return _eye_ring


func active_break_marker() -> BreakMarker:
	return _break_marker


## Each visual frees itself on its own deadline, so this component's references
## go stale without anything telling it. Cleared at the top of every tick rather
## than through a `tree_exited` signal per node: one sweep of at most six
## references is cheaper than six connections that have to be torn down again.
func _forget_freed() -> void:
	var live: Array[DodgeAfterimage] = []
	for image in _afterimages:
		if _is_live(image):
			live.append(image)
	_afterimages = live
	if not _is_live(_strike_arc):
		_strike_arc = null
	if not _is_live(_social_ring):
		_social_ring = null
	if not _is_live(_eye_ring):
		_eye_ring = null
	if not _is_live(_break_marker):
		_break_marker = null


func _arm_dodge_trail() -> void:
	_afterimages_owed = _actor.feedback_params.dodge_afterimage_count
	_next_afterimage_at_ms = Time.get_ticks_msec()  # wall-clock: presentation


## One image per tick at most, on the first frame at or after each interval's
## deadline. A second dodge mid-trail re-arms the counter rather than queueing
## behind it — the trail belongs to the roll happening now.
func _tick_dodge_trail() -> void:
	# wall-clock: presentation
	if _afterimages_owed <= 0 or Time.get_ticks_msec() < _next_afterimage_at_ms:
		return
	_spawn_afterimage()
	_afterimages_owed -= 1
	_next_afterimage_at_ms = (
		# wall-clock: presentation
		Time.get_ticks_msec()
		+ _actor.feedback_params.dodge_afterimage_interval_ms
	)


func _spawn_afterimage() -> void:
	var params := _actor.feedback_params
	var image := DodgeAfterimage.new()
	image.at = _actor.global_position
	# Derived from the collision shape rather than read off the drawn rect, so a
	# resized body (`EnemySquare.resize_body`) carries the trail with it.
	image.body_size = Vector2.ONE * _actor.half_extent() * 2.0
	image.tint = _actor.body_color()
	image.fade_ms = params.dodge_afterimage_fade_ms
	add_child(image)
	_afterimages.append(image)


func _spawn_strike_arc() -> void:
	var params := _actor.feedback_params
	if _is_live(_strike_arc):
		_strike_arc.queue_free()
	var arc := StrikeArc.new()
	arc.center = _actor.global_position
	arc.direction = _actor.last_strike_direction
	arc.radius_px = params.strike_arc_radius_px
	arc.degrees = params.strike_arc_degrees
	var base := (
		params.strike_arc_landed_color if _actor.last_strike_landed else params.strike_arc_color
	)
	arc.color = Color(base, params.strike_arc_alpha)
	arc.duration_ms = _actor.verb_controller.modified_spec("strike").window_ms
	add_child(arc)
	_strike_arc = arc


func _spawn_social_ring() -> void:
	var params := _actor.feedback_params
	if _is_live(_social_ring):
		_social_ring.queue_free()
	var ring := SocialRing.new()
	ring.verb = _actor.last_social_verb
	ring.color = params.social_color(ring.verb)
	ring.collapsing = _actor.last_social_outcome == "success"
	ring.from = _actor.last_social_from_position
	ring.owner_actor = _actor
	# Off the verb's own spec, not a field of its own: the ring lasts exactly as
	# long as the verb does, so retuning the balance moves the visual with it —
	# and reading the *modified* spec means a trained verb's longer ring is drawn
	# the same on every peer (D-VERBMOD).
	var spec := _actor.verb_controller.modified_spec(ring.verb)
	ring.duration_ms = 0 if spec == null else spec.window_ms
	add_child(ring)
	_social_ring = ring


func _spawn_eye_ring() -> void:
	var params := _actor.feedback_params
	if _is_live(_eye_ring):
		_eye_ring.queue_free()
	var ring := EyeRing.new()
	ring.owner_actor = _actor
	ring.radius_px = params.eye_ring_radius_px
	ring.color = params.eye_ring_color
	ring.duration_ms = params.eye_ring_duration_ms
	add_child(ring)
	_eye_ring = ring


## What a break looks like: one line naming who stopped fighting and what they
## did about it, in the colour of the verb that turned them, plus a standing
## badge for the two states that are a status rather than an exit.
##
## The line is floated through `DamageNumbers.request_text` rather than through a
## surface of its own, the same channel `HitFeedbackComponent._say_last_words()`
## already uses for a persona's last words — a break and a death are both a body
## saying one thing over itself and then being done.
func _announce_break() -> void:
	var params := _actor.feedback_params
	DamageNumbers.request_text(
		_actor,
		_break_text(),
		params.social_color(_actor.last_social_verb),
		params.break_banner_fade_ms
	)
	if SocialParams.is_standing_break_state(_actor.will_break_state):
		_spawn_break_marker()


## A private match rather than a verb/state-to-text map beside
## `FeedbackParams.social_color()`: four templates that no other caller wants are
## a match, not an abstraction.
##
## Extract reuses flee's wording because extract *is* flee — a square that had
## something to give up on the way out — and the rumor it gave up is what
## distinguishes the two, on its own second line.
func _break_text() -> String:
	var who := _who()
	var line := ""
	match _actor.will_break_state:
		SocialParams.YIELD_STATE:
			line = "%s yields" % who
		SocialParams.FLEE_STATE, SocialParams.EXTRACT_STATE:
			line = "%s flees" % who
		SocialParams.BETRAY_STATE:
			line = "%s betrays" % who
		SocialParams.FOLLOW_STATE:
			line = "%s follows you" % who
	if _actor.last_extracted_rumor_text.is_empty():
		return line
	return '%s\n"%s"' % [line, _actor.last_extracted_rumor_text]


## Who the banner names: a persona's own name first, then an ordinary
## hostile's floor-document archetype ("husk" -> "Husk") — most hostiles carry
## no persona, so without this every one of them read as "NPC" — and only
## "NPC" once neither is known.
func _who() -> String:
	if not _actor.persona_name.is_empty():
		return _actor.persona_name
	if _actor is EnemySquare:
		var archetype := archetype_display_name((_actor as EnemySquare).archetype)
		if not archetype.is_empty():
			return archetype
	return "NPC"


## Shared plain-register normalization for floor-document archetypes. Callers
## supply any context-specific fallback or pluralization around this helper.
static func archetype_display_name(archetype: String) -> String:
	if archetype.is_empty():
		return ""
	return archetype.substr(0, 1).to_upper() + archetype.substr(1)


## Fetches `VerbController` by path rather than through `_actor.verb_controller`
## — that property is itself `@onready`, populated only once `_actor`'s own
## `_ready()` runs, which is *after* every child's, this component's included
## (see `Node._ready()`). Called from this component's own `_ready()` (the
## late-attach case above), `_actor.verb_controller` would still read null.
func _spawn_break_marker() -> void:
	var params := _actor.feedback_params
	if _is_live(_break_marker):
		_break_marker.queue_free()
	var marker := BreakMarker.new()
	marker.owner_actor = _actor
	marker.radius_px = params.break_marker_radius_px
	marker.color = params.social_color(_actor.last_social_verb)
	var controller := _actor.get_node("VerbController") as VerbController
	# A local deadline, not `_actor.will_break_until_ms` itself — see
	# `BreakMarker.is_still_marked()` for why the replicated field cannot be
	# read cross-process.
	marker.duration_ms = SocialParams.standing_break_duration_ms(
		_actor.will_break_state, controller.social_params
	)
	add_child(marker)
	_break_marker = marker


## Folded across every observer rather than tracked per observer the way
## `AttentionLine` does: the reveal line is private to the player who bought it,
## but the ring is the marked body acknowledging that *somebody* looked, which
## is symmetric. Zero for a body nobody has marked.
func _max_observed_deadline() -> int:
	var latest := 0
	for deadline: Variant in _actor.observed_by.values():
		latest = maxi(latest, int(deadline))
	return latest


## `queue_free()` leaves a node valid until the end of the frame, so "still a
## valid instance" and "still going to be here next frame" are two different
## questions and this asks both.
##
## Deliberately `Variant` rather than `Node`: by the time this is called the
## reference has usually already been freed, and GDScript refuses to bind a
## freed object to a typed `Node` parameter — the check itself would be the
## thing that errored.
static func _is_live(node: Variant) -> bool:
	return node != null and is_instance_valid(node) and not node.is_queued_for_deletion()
