class_name PlayerActor
extends Actor

## D-AUTH draws the line here: movement and this player's own dodge start are
## predicted locally so the square answers the key immediately; everything a
## verb actually *decides* is the authority's, arriving back through the
## synchronizer.

const RECONCILE_EPSILON := 24.0
## One board-sized step makes every player move a legible decision (D-TURN).
const TURN_MOVE_STEP_PX := 32.0
## Whose square this is has to be legible at a glance, so the player's fill is
## an identity rather than a disposition reading like every other body's.
const COLOR_PLAYER := Color(0.85, 0.87, 0.9, 1)
## An idle-protected body is drawn dimmed on every peer (D-ORDER, #635).
const COLOR_PLAYER_AWAY := Color(0.85, 0.87, 0.9, 0.45)
## Position drift that warrants a hard camera cut when respawning. The authority
## now keeps `is_dead` set until the landing exists, so this threshold only
## distinguishes a teleport from a same-position respawn; it no longer decides
## whether the death beat has ended.
const RESPAWN_CUT_EPSILON_PX := 2.0
const TAUNT_CARD_PATH := NodePath("TauntLayer/TauntCard")

## The player's defence against a social verb, (1 - WIS/divisor) on incoming
## will damage: a view of `Actor.attributes`, which the refresh frame overwrites.
var wis: float:
	get:
		return ActorAttributes.value(attributes, ActorAttributes.WIS)
	set(value):
		attributes = ActorAttributes.with_value(attributes, ActorAttributes.WIS, value)

## Movement input zeroes the instant a key is released, but a standing player
## still faces somewhere — so the tick tracks the last direction actually
## travelled rather than the current input.
var facing_direction := Vector2.DOWN

## What this player is carrying and would lose (D-DEATH). Dropped whole onto a
## `Body` at the moment of death, and only recovered by walking back to it.
var carried_currency := 0
## True between the killing blow and the warp home. Server-owned like every other
## reading of what a verb decided.
var is_dead := false
## A terminal run state, also server-owned. Unlike `is_dead`, this is not cleared
## by the next death beat: it is the replicated latch that opens the local game
## over screen and keeps every gameplay action disabled until a restart.
var is_game_over := false
var game_over_reason := ""
## Server-owned turn membership and permission. Remote clients need these to
## stop predicting steps while another queued player has the decision.
var turn_queue_member := false
var turn_input_allowed := false
## Server-owned and replicated: the undecided front turn ran out and the body is
## out of every fight until its next input (D-ORDER, `TurnIdleBound`).
var turn_idle_protected := false

## The bonus over `Meditation.BASE_DEPTH` from the last vitals frame. 0.0 is
## the base depth, never zero depth. `Meditation.try_meditate` reads it to
## decide how deep a meditation clears (D-CALM, B4/#260). Authority-only and
## deliberately not replicated — `Arena._on_vitals_received` is the only
## writer's door. It sits among the public fields rather than beside
## `_applied_vitals_*`, where it belongs by subject, because gdlint's
## class-definitions-order puts every public field ahead of the private ones.
var calm_bonus := 0.0

var _predicted_position := Vector2.ZERO
var _turn_move_held := false
## A networked move stays latched until the authority pairs its target and
## request, so consecutive predictions cannot arrive as one large jump.
var _remote_move_sequence := 0
var _remote_move_pending := false
var _remote_move_waiting_for_turn := false
## A strike request this remote peer has sent and not yet seen a beat answer.
## Re-armed by `TurnBasedCombat.beat_playback_started`, which fires on every peer.
var _betray_request_latched := false
## The break as this peer last saw it replicate, so a change in either half is
## noticed on the next local tick (`_track_break_transition`).
var _seen_break_state := ""
var _seen_break_until := 0
var _beat_connected := false
## Open from the frame the death is noticed until the frame the respawn has
## actually moved the body. Local to the owning peer: the beat is a screen, and
## `is_dead` is the replicated state it watches.
var _death_beat_holding := false
var _death_spot := Vector2.ZERO
var _game_over_seen := false
var _run_state_requested := false
var _dodge_prediction_sequence := 0
## What the last vitals frame this body applied was worth. See `apply_vitals`.
var _applied_vitals_hp_bonus := 0.0
var _applied_vitals_will_bonus := 0.0
## Out-of-combat distance toward the next `TURN_MOVE_STEP_PX` turn (D-DOWNED),
## accumulated on the authority from where the last step ended.
var _turn_distance_px := 0.0
var _turn_distance_from := Vector2.ZERO
## What the death in flight keeps (D-DEATH, RFC 0011): the skills a
## let go named, in the order named, or empty for nothing kept. Stamped by
## `GameOverFlow._let_go`, read by the death frame at once and by the ledger
## once the death beat settles it, then cleared. Authority-only.
var _pending_death_kept_skill_ids := PackedStringArray()
## Whether that let go bought one more slot (RFC 0011). Stamped and
## cleared with the list above; the slots entry itself stays the oracle's.
var _pending_death_bought_slot := false

@onready var screens: PlayerScreens = $PlayerScreens
@onready var camera_rig: PlayerCameraRig = $PlayerCameraRig
@onready var local_surfaces: PlayerLocalSurfaces = $PlayerLocalSurfaces
@onready var social_aim: PlayerSocialAim = $PlayerSocialAim
@onready var _facing_tick: ColorRect = $VisualOffset/FacingTick


func _ready() -> void:
	super()
	_predicted_position = position
	if is_local_player():
		camera_rig._attach_local_camera()
		local_surfaces.attach_all()
		_ensure_beat_connection(Arena.containing(self))


func _process(delta: float) -> void:
	super(delta)
	if is_local_player():
		camera_rig._keep_camera_body_visible()


func _physics_process(_delta: float) -> void:
	if not is_local_player():
		_reconcile()
		return
	var arena := Arena.containing(self)
	_update_remote_move_gate()
	_ensure_beat_connection(arena)
	_track_break_transition()
	if (
		arena != null
		and not arena.is_multiplayer_authority()
		and not _run_state_requested
		and _has_active_multiplayer_peer()
	):
		_run_state_requested = true
		arena.run_state._request_run_state.rpc_id(1)
	if arena != null:
		arena.run_state._apply_pending_snapshot_for(self)
	local_surfaces.ensure_origin_flow()
	_watch_game_over()
	local_surfaces.watch_origin_abandoned()
	_watch_death_beat()
	camera_rig._update_camera_room_framing()
	# A player choosing what to lose is not also dodging, and neither is one who
	# is dead. The gate is here rather than inside each poll so movement stops
	# too: the body standing still is what makes either read as a pause rather
	# than an overlay. `_death_beat_holding` outlives `is_dead` by the frames a
	# cross-floor respawn spends loading, which is exactly the window where a
	# still-frozen screen must not accept a movement key. A downed body is held
	# the same way; its answer is a downed panel option, asked through
	# `request_downed_action` by the panel or the touch buttons (D-DOWNED).
	if (
		is_downed
		or is_game_over
		or is_dead
		or _death_beat_holding
		or screens.is_run_event_screen_open()
		or screens.is_conversation_screen_open()
		or _is_level_up_screen_open()
		or screens.is_bottom_screen_open()
		or screens.is_account_screen_open()
		or _is_origin_open()
		or _is_taunt_card_open()
		or (arena != null and not arena.is_floor_loaded())
	):
		movement_component.input_direction = Vector2.ZERO
		movement_component.hard_stop()
		# A listen server creates the player before FloorLoader finishes. The
		# placeholder is drawn ground only, with no collision bodies underneath it,
		# so accepting input in this window sends the body into the void. Keep the
		# body and its predicted copy still until a real floor owns the position.
		_predicted_position = position
		return
	# D-SOCIAL: for the break's duration the body is the break's, not the
	# player's, so no key and no panel reaches it. Gated on the replicated state
	# alone — the deadline is the authority's to judge (`is_will_broken`), and
	# `VerbController._tick_break_expiry` clears this string when it passes.
	if not will_break_state.is_empty():
		_tick_break_state()
		_predicted_position = position
		return
	# Every decision goes through the arena's turn resolver (D-TURN, D-INPUT), so
	# a body outside one reads no input at all. Its movement component is left to
	# whatever drives it directly, which outside an arena is only a test fixture.
	if arena == null:
		_predicted_position = position
		return
	var turn_based_combat := arena.turn_controller.is_combat_for(self)
	var touch_enabled := _touch_controls() != null
	if turn_based_combat:
		arena.turn_controller._begin_or_join_battle(self)
	# A protected body's panel owns its clicks too (D-ORDER, #635).
	_poll_turn_based(arena, turn_based_combat or turn_idle_protected, touch_enabled)


## The owning peer's input while the turn clock is on: nothing off this body's
## own turn, then one board step or one panel verb.
func _poll_turn_based(arena: Arena, turn_based_combat: bool, touch_enabled: bool) -> void:
	if not arena.turn_controller.is_player_turn(self):
		if _movement_input().is_zero_approx():
			_turn_move_held = false
		movement_component.input_direction = Vector2.ZERO
		movement_component.hard_stop()
		return
	# The action panel is the readable turn-based control for keyboard/mouse.
	# Touch supplies the same main actions plus a named social palette. The
	# social radial is deliberately unavailable: every movement and combat
	# decision must be discrete while the system is settling.
	social_aim.menu_open = false
	movement_component.input_direction = Vector2.ZERO
	if not social_aim.menu_open and _poll_turn_move():
		_predicted_position = position
		return
	var battle_menu := screens.battle_action_menu()
	# The visible buttons own their mouse/key actions. Skipping the low-level
	# polling while the panel is present prevents a left click on Strike from
	# resolving once through the button and once through InputMap. Touch mode
	# hides that panel and deliberately uses this same poll instead.
	if turn_based_combat and not touch_enabled and battle_menu != null and battle_menu.is_open():
		_predicted_position = position
		return
	_update_touch_facing()
	_poll_verbs(true)
	_predicted_position = position


func is_local_player() -> bool:
	# A headless offline run has no ENet peer, but it still has one authoritative
	# player. Treat that body as local so the same movement, overlays and camera
	# path are exercised by the sandbox and by the networked listen server.
	if not _has_active_multiplayer_peer():
		return is_multiplayer_authority()
	return multiplayer.get_unique_id() == owner_peer_id


func body_color() -> Color:
	if turn_idle_protected:
		return COLOR_PLAYER_AWAY
	return COLOR_PLAYER


## A corpse is not a body a verb can reach (#83). The whole inert rule reduces
## to this one override: `Actor.peers()` filters on it, so every target search,
## attention line and observer roll drops the dead player without knowing what a
## death is, and `VerbController._target_for()` refuses the two aim shapes that
## name a target without searching.
## A body whose run has not begun is not in the fight yet. Read off the
## authority-owned per-body origin state rather than off the local screens,
## so every peer answers this the same way -- `EnemySquare.prepare_turn_attack`,
## `TurnBasedCombat.is_combat_for` and `VerbController`'s aim filter all ask it,
## and a frozen body inside an aggro radius would otherwise be hit by an enemy
## it is not allowed to answer.
## An idle-protected body is out of reach the same way (D-ORDER, #635).
func is_targetable() -> bool:
	if turn_idle_protected:
		return false
	return not is_dead and not is_downed and not is_game_over and not _run_not_begun()


func _run_not_begun() -> bool:
	var arena := Arena.containing(self)
	return arena != null and arena.run_state._origin_pending_for(self)


## A player's corpse remains for the death beat and stands back up, so it does
## not use the short non-player fade.
func death_fade_ms() -> float:
	return 0.0


## Movement runs in a child physics callback, after PlayerActor's own callback.
## Re-read the room after the body has actually crossed a doorway so the camera
## releases/restores its limits in the same frame as the movement, rather than
## spending one rendered frame clamped to the room the body just left.
##
## Stays on the actor rather than moving to `PlayerCameraRig` with the methods it
## calls: `MovementComponent` reaches it duck-typed, as
## `_body.has_method("post_move_step")`, because `_body` is an `Actor` that is
## usually an NPC with no camera at all. One delegating hop keeps that guard
## honest.
func post_move_step() -> void:
	if is_multiplayer_authority():
		_count_turn_distance()
	if not is_local_player():
		return
	camera_rig._update_camera_room_framing()
	camera_rig._keep_camera_body_visible()


## Out of combat, each `TURN_MOVE_STEP_PX` walked is one turn-consuming decision
## (D-DOWNED). In combat the board step is already its own decision, so the
## distance is dropped rather than counted twice. A single jump longer than a
## board step is a warp (respawn, floor change), not a walk.
func _count_turn_distance() -> void:
	var arena := Arena.containing(self)
	if arena == null:
		return
	var from := _turn_distance_from
	_turn_distance_from = global_position
	if arena.turn_controller.is_combat_for(self):
		_turn_distance_px = 0.0
		return
	var step := global_position.distance_to(from)
	if step > TURN_MOVE_STEP_PX:
		return
	_turn_distance_px += step
	while _turn_distance_px >= TURN_MOVE_STEP_PX - 0.001:
		_turn_distance_px = maxf(0.0, _turn_distance_px - TURN_MOVE_STEP_PX)
		arena.on_turn_consumed(self)


## The one way a downed body answers (D-DOWNED): every surface — the panel's
## number keys and buttons, the touch buttons, the bot — asks with the option's
## contract name, the payer the body chose (D-SACRIFICE) and, for a skill, which
## one, and the authority decides (D-INPUT, D-AUTH). A let go also names the
## skills it keeps and whether it buys one more slot (RFC 0011).
func request_downed_action(
	option: String,
	paid_with := ContractLinkChecks.PAID_WITH_DEFAULT,
	skill_id := "",
	kept_skill_ids := PackedStringArray(),
	bought_slot := false,
) -> void:
	var arena := Arena.containing(self)
	if arena == null or not is_downed:
		return
	var turns := arena.turn_controller
	if _has_active_multiplayer_peer():
		turns.request_downed_action.rpc_id(
			1, actor_id, option, paid_with, skill_id, kept_skill_ids, bought_slot
		)
	else:
		turns.request_downed_action(
			actor_id, option, paid_with, skill_id, kept_skill_ids, bought_slot
		)


## Every skill this body could give up proficiency from on the downed panel
## (D-SACRIFICE): each one in the ledger with proficiency left, in the ledger's
## own order. A list for the body to choose from, never a pick.
func sacrificeable_skill_ids() -> Array[String]:
	var ids: Array[String] = []
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		if float(skill.get("proficiency", 0.0)) > 0.0:
			ids.append(String(skill.get("id", "")))
	return ids


func can_sacrifice_skill(skill_id: String) -> bool:
	return not skill_id.is_empty() and sacrificeable_skill_ids().has(skill_id)


## Every skill a let go may name as the one it keeps (D-DEATH, RFC 0007 B3): each
## one in the ledger whatever its proficiency, in the ledger's own order. A skill
## worn to zero is still the body's to keep, unlike one it could pay with, so
## this is the list the downed payer row offers — naming one still makes it a
## payer only if `can_sacrifice_skill` agrees.
func keepable_skill_ids() -> Array[String]:
	var ids: Array[String] = []
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		ids.append(String(skill.get("id", "")))
	return ids


## Whether every one of `skill_ids` is this body's to keep: none empty, each in
## `keepable_skill_ids`. Naming nothing is keeping nothing, which is always legal.
func can_keep_skills(skill_ids: PackedStringArray) -> bool:
	var keepable := keepable_skill_ids()
	for skill_id: String in skill_ids:
		if skill_id.is_empty() or not keepable.has(skill_id):
			return false
	return true


## A scar can pay while the ceiling is still above the floor no scar cuts below.
func can_sacrifice_scar() -> bool:
	return hp_max > RunState.SCAR_FLOOR_HP


## Spends this body's turn answering `target`'s open call-out (D-ORDER). The
## action panel and the touch surface both ask here, and the authority decides
## (D-INPUT, D-AUTH), the same split as `request_downed_action`.
func request_answer_call_out(target: PlayerActor) -> void:
	var arena := Arena.containing(self)
	if arena == null or target == null:
		return
	if _has_active_multiplayer_peer():
		arena.turn_controller.request_answer_call_out.rpc_id(1, actor_id, target.actor_id)
	else:
		arena.turn_controller.request_answer_call_out(actor_id, target.actor_id)


## Oracle-owned growth landing on this body's three maximums (D-VITALS, RFC 0004
## B2). A vitals frame states an absolute bonus over whatever the oracle has
## grown so far, but only the change since the last frame this body applied is
## written — because `hp_max` and `will_max` have other independent writers
## (`RunState`'s survival upgrades and its scars decay, `DebugLoadout`'s dev
## flag), and a base-plus-bonus write would reset the field to vitals-only and
## silently discard a spent upgrade point or a scar the run has already paid for.
## Composing rather than overwriting also makes a repeated frame a no-op, and
## makes a smaller frame (D-DEATH decay) move the field down by only the
## difference. `ManaComponent.apply_max_mana_bonus` carries the same pattern for
## the third maximum. Authority-only: `Arena._on_vitals_received` guards the call.
##
## `calm_bonus` (D-CALM) is the frame's one optional figure and is stored whole
## rather than composed: nothing else writes it. A frame that omits it states
## the base depth, which is what a zero bonus means, so an omitted key resets
## it — a vitals object is an absolute snapshot, not a diff about what moved.
func apply_vitals(vitals: Dictionary) -> void:
	var hp_bonus := float(vitals["hp_max_bonus"])
	var will_bonus := float(vitals["will_max_bonus"])
	hp_max += hp_bonus - _applied_vitals_hp_bonus
	will_max += will_bonus - _applied_vitals_will_bonus
	_applied_vitals_hp_bonus = hp_bonus
	_applied_vitals_will_bonus = will_bonus
	mana_component.apply_max_mana_bonus(float(vitals["mana_max_bonus"]))
	calm_bonus = float(vitals.get("calm_bonus", 0.0))
	hp = minf(hp, hp_max)
	will = minf(will, will_max)
	mana_component.current = minf(mana_component.current, mana_component.mana_params.max_mana)


func _level_up_screen() -> LevelUpScreen:
	return get_node_or_null("LevelUpLayer/LevelUpScreen") as LevelUpScreen


func _intro_sequence() -> IntroSequence:
	return get_node_or_null(PlayerLocalSurfaces.ORIGIN_INTRO_PATH) as IntroSequence


func _origin_screen() -> OriginScreen:
	return get_node_or_null(PlayerLocalSurfaces.ORIGIN_SCREEN_PATH) as OriginScreen


func _taunt_card() -> IntroSequence:
	return get_node_or_null(TAUNT_CARD_PATH) as IntroSequence


func _touch_controls() -> TouchControls:
	return get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls


## The touch layer never mutates the replicated actor. It only keeps the latest
## aim reading; the owning player copies that reading into the same facing field
## keyboard movement already updates, so strike input still travels through the
## existing poll and authority request path.
func _update_touch_facing() -> void:
	var controls := _touch_controls()
	if controls == null:
		return
	var direction := controls.strike_aim_direction()
	if not direction.is_zero_approx():
		facing_direction = direction


## True from the first opening card until the loan is taken. One predicate for
## both surfaces because the body is frozen for the same reason throughout: the
## run has not begun.
func _is_origin_open() -> bool:
	var intro := _intro_sequence()
	if intro != null and intro.is_playing():
		return true
	var screen := _origin_screen()
	return screen != null and screen.is_open()


func _is_level_up_screen_open() -> bool:
	var screen := _level_up_screen()
	return screen != null and screen.is_open()


func _is_taunt_card_open() -> bool:
	var card := _taunt_card()
	return card != null and card.is_playing()


## Whether any local modal other than the taunt card is up: the ones that answer
## `is_open()`, and the three that only ever show by turning `visible` on. The
## taunt card waits for every one of them (D-TAUNT, RFC 0008 B2), so it is never
## opened over another. Body state — downed, dead, the death beat — is not a
## screen and is read beside this, not through it.
func is_other_modal_open() -> bool:
	if (
		screens.is_run_event_screen_open()
		or screens.is_conversation_screen_open()
		or _is_level_up_screen_open()
		or screens.is_bottom_screen_open()
		or screens.is_account_screen_open()
		or _is_origin_open()
	):
		return true
	for surface: Control in [screens.build_screen(), screens.warp_menu(), screens.death_overlay()]:
		if surface != null and surface.visible:
			return true
	return false


## The beat, as two edges rather than as a duration: the frame the death is
## first seen, and the authority's signal that the final respawn landing is
## ready. The authority keeps `is_dead` set while a cross-floor destination
## loads, so the same state change works for local and remote bodies and for a
## checkpoint directly under the corpse.
##
## The camera cut is deliberately not smoothed: `Camera2D.position_smoothing` is
## what makes ordinary movement read as a follow, and letting it interpolate
## across a respawn would fly the view over the whole floor instead of cutting.
func _watch_death_beat() -> void:
	if is_game_over:
		return
	var overlay := screens.death_overlay()
	if overlay == null:
		return
	if is_dead and not _death_beat_holding:
		_death_beat_holding = true
		_death_spot = global_position
		# Freezing the input alone leaves friction to carry whatever the body had
		# when it fell, which is a corpse coasting for the length of the beat.
		movement_component.hard_stop()
		overlay.show_death(_floor_index(), Arena.floor_name_of(self))
		return
	# GameOverFlow keeps `is_dead` set until the final landing is in place,
	# including cross-floor loads. That state transition is the respawn signal;
	# position alone is insufficient when the checkpoint is exactly where the
	# player died.
	if _death_beat_holding and not is_dead:
		_death_beat_holding = false
		if global_position.distance_to(_death_spot) > RESPAWN_CUT_EPSILON_PX:
			var camera := get_node_or_null("Camera2D") as Camera2D
			if camera != null:
				camera.reset_smoothing()
		overlay.lift()


## The authority flips the replicated latch; this peer owns the screen that
## explains it. Closing the lower decision surfaces here also handles a run
## ending because another player exhausted the shared run's last resource.
func _watch_game_over() -> void:
	var screen := screens.game_over_screen()
	if not is_game_over:
		_game_over_seen = false
		if screen != null:
			screen.close()
		return
	if _game_over_seen:
		return
	_game_over_seen = true
	_death_beat_holding = false
	var overlay := screens.death_overlay()
	if overlay != null:
		overlay.lift()
	var level_up := _level_up_screen()
	if level_up != null:
		level_up.close()
	if screen != null:
		screen.open(self, game_over_reason, _floor_index(), Arena.floor_name_of(self))


## The floor the death happened on. `Arena.floor_index_of` is the one place
## the arena-fallback rule lives; `VerbController._floor_index` shares it too.
func _floor_index() -> int:
	return Arena.floor_index_of(self)


func _update_body_visual() -> void:
	super()
	# The corpse look is the `Body` node the death already drops at this spot —
	# a flattened, muted rect — so the swap is this square getting out of its
	# way rather than a second corpse colour to keep in step with it (#83).
	_body.visible = not is_dead and not is_game_over
	_facing_tick.visible = not is_dead and not is_game_over
	# Half the body's own size, so the tick sits on the edge it points at even
	# if the body's dimensions ever change — no separate constant to drift.
	var facing_tick_radius_px := _body.size.x * 0.5
	# `_body.position` is the drawn body's own top-left, already composed by
	# `super()` with the height offset and the exhaustion tremor (RFC 0006 B5) —
	# reading it here instead of the body's rest position is what keeps the tick
	# orbiting the body it actually draws rather than a stiller ghost of it.
	var body_center := _body.position + _body.size * 0.5
	_facing_tick.position = body_center + facing_direction * facing_tick_radius_px


func _movement_input() -> Vector2:
	return Input.get_vector("move_left", "move_right", "move_up", "move_down")


## One discrete move during turn-based combat. The held-direction latch makes a
## key press one action even if the player keeps it down while the enemy response
## and its next telegraph are being shown.
func _poll_turn_move() -> bool:
	var direction := _movement_input()
	if direction.is_zero_approx():
		_turn_move_held = false
		return false
	if _turn_move_held:
		return false
	_turn_move_held = true
	var arena := Arena.containing(self)
	if arena != null:
		arena.turn_controller.request_player_move_step(self, direction)
	return true


## `_on_break_entered` and `_leave_break_state` run on the authority only, so a
## remote client's own latches never see them. Its copy of the break arrives as
## the replicated state and deadline instead; a change in either is the break
## starting, ending, or being rewritten in place (`Actor.enter_break_state`
## rewrites the deadline on a re-break into the same state). Polled before the
## downed/loading gate so a held body still observes the transition.
func _track_break_transition() -> void:
	if will_break_state == _seen_break_state and will_break_until_ms == _seen_break_until:
		return
	_seen_break_state = will_break_state
	_seen_break_until = will_break_until_ms
	_turn_move_held = false
	_betray_request_latched = false


## `Arena.turn_controller` is `@onready`, so it can still be null when this
## body's own `_ready` runs; the tick retries until it connects once.
func _ensure_beat_connection(arena: Arena) -> void:
	if _beat_connected or arena == null or arena.turn_controller == null:
		return
	arena.turn_controller.beat_playback_started.connect(_on_beat_playback_started)
	_beat_connected = true


func _on_beat_playback_started(_duration_ms: int, _turn_number: int) -> void:
	_betray_request_latched = false


## A stale `true` from before this break started would eat the break's first
## turn-based step (see `_break_step_toward_or_away`'s own latch note).
func _on_break_entered() -> void:
	_turn_move_held = false
	_betray_request_latched = false


## The base clear already dropped `attention_id`; a stale `true` left over from
## an out-of-combat break would otherwise eat the first post-break key press.
func _leave_break_state() -> void:
	super()
	_turn_move_held = false
	_betray_request_latched = false


## What a broken player's body does with the break, dispatched the way
## `EnemySquare._tick_break_state` dispatches a square's. Every state with
## nowhere to go holds still and gives its turn up.
func _tick_break_state() -> void:
	match will_break_state:
		SocialParams.FLEE_STATE, SocialParams.EXTRACT_STATE:
			_break_step_toward_or_away(_attention_target(), true)
		SocialParams.FOLLOW_STATE:
			_tick_following()
		SocialParams.BETRAY_STATE:
			_tick_betrayal()
		_:
			_hold_still_and_pass_broken_turn()


## The four break branches with nowhere to go all give up the same way — held
## still, turn passed rather than left open (D-ORDER).
func _hold_still_and_pass_broken_turn() -> void:
	movement_component.input_direction = Vector2.ZERO
	movement_component.hard_stop()
	_pass_broken_turn()


## One move toward (or, fleeing, away from) `target`: one board step through
## the same request a movement key makes (D-INPUT), and only on this body's own
## turn (D-TURN). A body outside an arena has no turn to take and holds still.
##
## The step shares `_turn_move_held` with `_poll_turn_move`'s own edge
## latch: a step fires once, then holds until it stops being this player's
## turn. Out of combat `is_player_turn` never goes false on its own, so a break
## there takes exactly one step and holds for the rest of the break — the
## latch only clears again at `_on_break_entered`/`_leave_break_state` (the
## authority) or `_track_break_transition` (a replicated change). In an
## active fight the phase change after a real step clears it before the
## player's next turn, so the chase continues turn over turn.
func _break_step_toward_or_away(target: Actor, flee: bool) -> void:
	if target == null:
		_hold_still_and_pass_broken_turn()
		return
	var arena := Arena.containing(self)
	if arena == null:
		_hold_still_and_pass_broken_turn()
		return
	movement_component.input_direction = Vector2.ZERO
	movement_component.hard_stop()
	if not arena.turn_controller.is_player_turn(self):
		_turn_move_held = false
		return
	if _turn_move_held:
		return
	var toward := (target.global_position - global_position).normalized()
	if toward.is_zero_approx():
		_hold_still_and_pass_broken_turn()
		return
	_turn_move_held = true
	arena.turn_controller.request_player_move_step(self, -toward if flee else toward)


func _tick_following() -> void:
	var target := _attention_target()
	if (
		target == null
		or edge_distance_to(target) <= verb_controller.social_params.follow_distance_px
	):
		_hold_still_and_pass_broken_turn()
		return
	_break_step_toward_or_away(target, false)


## Walks at the body it was turned on and swings once in reach, through the same
## request a strike press makes — the authority still gates it (D-AUTH). A
## landed or refused swing is the turn's decision, so it needs no pass.
func _tick_betrayal() -> void:
	var target := _attention_target()
	if target == null:
		_hold_still_and_pass_broken_turn()
		return
	if edge_distance_to(target) <= verb_controller.modified_spec(VerbParams.STRIKE).range:
		if _betray_may_request():
			request_battle_action(VerbParams.STRIKE, target)
			if _betray_uses_beat_latch():
				_betray_request_latched = true
		return
	_betray_request_latched = false
	_break_step_toward_or_away(target, false)


## Keeps a refused swing from also spending a reliable RPC every physics frame it
## stays in reach. The server is the gate either way (D-AUTH); this only saves
## the network. Where this body reads its own cooldown it is edge-triggered on
## that; a remote client's `cooldowns` and `turn_count` do not replicate, so it
## reads 0 there, and its `is_player_turn` answers true whenever in combat
## (`TurnBasedCombat.is_player_turn`), so neither can throttle. It asks once per
## beat instead. The beat is the turn-native tick (D-TURN) with no wall-clock
## retry; how a cooldown counts in turns is D-TURN's open question, so nothing
## here decides it (D-COOLDOWN).
func _betray_may_request() -> bool:
	if _betray_uses_beat_latch():
		return not _betray_request_latched
	return verb_controller.cooldown_remaining_turns(VerbParams.STRIKE) <= 0


## A disabled controller never emits a beat, so the latch would never re-arm;
## that peer (a bare fixture) keeps the local read, as do the host and offline.
func _betray_uses_beat_latch() -> bool:
	if not _has_active_multiplayer_peer() or multiplayer.is_server():
		return false
	var arena := Arena.containing(self)
	return arena != null and arena.turn_controller.enabled


## A broken turn with nowhere to go is passed, not held open, or it would stall
## the shared queue (D-ORDER). A no-op outside a turn-based fight.
func _pass_broken_turn() -> void:
	var arena := Arena.containing(self)
	var turn_based_combat := (
		arena != null
		and arena.turn_controller.enabled
		and arena.turn_controller.is_combat_for(self)
	)
	if turn_based_combat and arena.turn_controller.is_player_turn(self):
		arena.turn_controller.pass_player_turn(self)


func request_battle_action(
	verb: String, target: Actor = null, dodge_prediction_id: int = 0
) -> void:
	if not _can_request_battle_action(verb):
		return
	var aim := {}
	if VerbController.TARGETED_VERBS.has(verb):
		if _has_active_multiplayer_peer():
			if target != null:
				aim["target_path"] = target.get_path()
			else:
				aim["target_path"] = _aimed_target_path(verb)
		else:
			# Unit fixtures have no SceneMultiplayer path resolver. Keep the same
			# target query, but pass its object directly to the local authority.
			aim["target"] = target if target != null else aimed_target_for_verb(verb)
	if _has_active_multiplayer_peer():
		verb_controller.request_verb.rpc_id(1, verb, aim, dodge_prediction_id)
	else:
		var event := verb_controller.resolve(verb, aim)
		if verb == "dodge" and dodge_prediction_id > 0:
			acknowledge_dodge_prediction(
				dodge_prediction_id, not event.is_empty() and event.get("outcome") == "success"
			)


func _can_request_battle_action(verb: String) -> bool:
	var arena := Arena.containing(self)
	if (
		is_dead
		or is_downed
		or is_game_over
		or (arena != null and arena.run_level_up.has_pending(self))
	):
		return false
	if not VerbController.TARGETED_VERBS.has(verb):
		if verb not in ["dodge", "block", "jump"]:
			return false
	return true


func _predict_dodge() -> int:
	_dodge_prediction_sequence += 1
	open_iframes()
	return _dodge_prediction_sequence


func acknowledge_dodge_prediction(prediction_id: int, accepted: bool) -> void:
	if prediction_id != _dodge_prediction_sequence or accepted:
		return
	close_iframes()


## The authority refused a step this peer predicted (D-AUTH, #497): the body goes
## back where the server accepted it, with no held key or walked remainder left
## over from the step that was undone.
func _apply_position_correction(to: Vector2) -> void:
	global_position = to
	velocity = Vector2.ZERO
	_predicted_position = position
	_turn_distance_from = global_position
	_turn_distance_px = 0.0
	_turn_move_held = false
	_remote_move_pending = false
	_remote_move_waiting_for_turn = false


func _begin_remote_move() -> int:
	_remote_move_sequence += 1
	_remote_move_pending = true
	return _remote_move_sequence


func _acknowledge_remote_move(
	sequence: int, accepted: bool, to: Vector2, queued: bool, input_allowed: bool
) -> void:
	if sequence != _remote_move_sequence:
		return
	if not accepted:
		_apply_position_correction(to)
	else:
		_remote_move_pending = false
	_remote_move_waiting_for_turn = accepted and queued and not input_allowed


func _update_remote_move_gate() -> void:
	if _remote_move_waiting_for_turn and (not turn_queue_member or turn_input_allowed):
		_remote_move_waiting_for_turn = false


func _poll_verbs(skip_social := false) -> void:
	if Input.is_action_just_pressed("talk") and open_conversation():
		return
	if Input.is_action_just_pressed("dodge"):
		# Predict locally so collision and presentation respond immediately. The
		# server-owned `dodging` value is reconciled by the authority's response.
		if _can_request_battle_action("dodge"):
			var prediction_id := _predict_dodge()
			last_dodge_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
			request_battle_action("dodge", null, prediction_id)
	if Input.is_action_just_pressed("jump"):
		request_battle_action("jump")
	if Input.is_action_just_pressed("strike"):
		request_battle_action("strike")
	if Input.is_action_just_pressed("block"):
		request_battle_action("block")
	elif Input.is_action_just_released("block"):
		if _has_active_multiplayer_peer():
			verb_controller.release_block.rpc_id(1)
		else:
			verb_controller.release_block()
	if Input.is_action_just_pressed("observe"):
		request_battle_action("observe")
	_poll_stance()
	if not skip_social:
		_poll_social()


func _poll_stance() -> void:
	_poll_stance_verb("sprint")
	_poll_stance_verb("crouch")
	_poll_stance_verb("sneak")


## Sprint, crouch and sneak are held stances: press starts the verb, release
## reverts it, mirroring block's own hold/release handling above.
func _poll_stance_verb(verb: String) -> void:
	if Input.is_action_just_pressed(verb):
		if _has_active_multiplayer_peer():
			verb_controller.request_verb.rpc_id(1, verb, {})
		else:
			verb_controller.request_verb(verb, {})
	elif Input.is_action_just_released(verb):
		if _has_active_multiplayer_peer():
			verb_controller.release_stance.rpc_id(1, verb)
		else:
			verb_controller.release_stance(verb)


func _poll_social() -> void:
	var fired := social_aim.update_aim(_movement_input())
	if fired.is_empty():
		return
	request_battle_action(fired)


## The nearest body inside the chosen verb's own range, by path so the
## authority resolves the reference rather than trusting a client-supplied one.
## The old helper always used strike.range, which made the social verbs appear
## unusable anywhere beyond melee even though their table ranges are larger.
func _aimed_target_path(verb := VerbParams.STRIKE) -> NodePath:
	var spec := verb_controller.modified_spec(verb)
	var reach := (
		verb_controller.modified_spec(VerbParams.STRIKE).range if spec == null else spec.range
	)
	var nearest := nearest_peer_in_range(
		reach, func(other: Actor) -> bool: return verb == VerbParams.STRIKE and other is PlayerActor
	)
	return NodePath() if nearest == null else nearest.get_path()


func aimed_target_for_verb(verb: String) -> Actor:
	var spec := verb_controller.modified_spec(verb)
	if spec == null:
		return null
	return nearest_peer_in_range(
		spec.range,
		func(other: Actor) -> bool: return verb == VerbParams.STRIKE and other is PlayerActor
	)


func nearest_conversation_target() -> NPCSquare:
	var nearest: NPCSquare = null
	var best := ConversationFlow.CONVERSATION_RANGE_PX
	for peer in peers():
		if not peer is NPCSquare:
			continue
		var candidate := peer as NPCSquare
		if candidate.persona_id.is_empty():
			continue
		var distance := edge_distance_to(candidate)
		if distance <= best:
			best = distance
			nearest = candidate
	return nearest


## Shared with `TeachPrompt`, which shows a prompt for this same eligibility
## but must never advertise a key T cannot actually press (see its own
## docstring) — one function so the two checks cannot drift apart.
func can_open_conversation() -> bool:
	var arena := Arena.containing(self)
	return (
		arena != null
		and not is_dead
		and not is_downed
		and not is_game_over
		and not arena.turn_controller.is_combat_for(self)
	)


func open_conversation(target: NPCSquare = null) -> bool:
	if not can_open_conversation():
		return false
	var arena := Arena.containing(self)
	var npc := target if target != null else nearest_conversation_target()
	if npc == null:
		return false
	if (
		npc.get_parent() != arena.actors
		or not npc.is_targetable()
		or npc.persona_id.is_empty()
		or edge_distance_to(npc) > ConversationFlow.CONVERSATION_RANGE_PX
	):
		return false
	var screen := screens.conversation_screen()
	return screen != null and screen.open(npc, self)


## The authority's position is the truth; prediction only survives while it
## stays close enough that correcting would read as a rubber band.
func _reconcile() -> void:
	if _predicted_position.distance_to(position) > RECONCILE_EPSILON:
		_predicted_position = position
