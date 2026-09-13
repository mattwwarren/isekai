class_name RunState
extends Node

## The solo run's durable choices. A run is deliberately not a save slot: it
## lives for one process, survives floor changes and death, and starts fresh on
## the next launch. The oracle still owns persistent skills and decay when it
## is configured; this node owns the local sandbox's build experimentation.

signal changed
signal build_changed
signal level_up_ready(level: int)

const MAX_UPGRADE_LEVEL := 5
const OFFLINE_SKILL_DECAY := 25.0
const START_LEVEL := 1
const XP_PER_LEVEL := 100
const XP_LEVEL_STEP := 50
const DEFEAT_XP_BASE := 50
const DEFEAT_XP_FLOOR_STEP := 10
const FLOOR_CLEAR_XP_BASE := 25
## Share of max HP a player recovers on the first credited defeat of a hostile.
## 1.0 is the playtest setting: floor-one enemies trade blow for blow and there
## is no other healing yet, so a fight should not carry its wounds into the next.
## Tune down here once balance work starts; do not bury the number in a caller.
const KILL_HEAL_FRACTION := 1.0

const UPGRADE_DEFS := [
	{
		"id": "quickstep",
		"category": "dodge",
		"name": "Quickstep",
		"description": "+45ms dodge and parry windows.",
	},
	{
		"id": "shadow",
		"category": "sneak",
		"name": "Living Shadow",
		"description": "+18 sneak speed and quieter perception.",
	},
	{
		"id": "windrunner",
		"category": "speed",
		"name": "Windrunner",
		"description": "+30 movement speed and +300 acceleration.",
	},
	{
		"id": "executioner",
		"category": "strength",
		"name": "Executioner",
		"description": "+6 strike power and +10 strike reach.",
	},
	{
		"id": "silver_tongue",
		"category": "social",
		"name": "Silver Tongue",
		"description": "+5 social power, +4 WIS and cheaper conversations.",
	},
	{
		"id": "second_wind",
		"category": "survival",
		"name": "Second Wind",
		"description": "+20 maximum HP and +15 maximum stamina.",
	},
]

var run_seed := 0
var current_floor := 0
var level := START_LEVEL
var experience := 0
var total_experience := 0
var pending_level_ups := 0
var embers := 0
var upgrade_points := 0
var rebirths := 0
var scars := 0
## The First Loan (docs/lore/0001-the-one-truth.md). `origin_pending` is the run
## asking; the two ids are what it was answered with, and stay empty for a
## launch that never asked — a bot, a headless server, or `--skip-intro`.
var origin_pending := false
var origin_leaning := ""
var origin_rite := ""
var upgrade_levels: Dictionary = {}
var claimed_events: Dictionary = {}
var rewarded_floors: Dictionary = {}
var defeated_actor_ids: Dictionary = {}
var active := false


## `with_origin` arms the First Loan for this run. Off by default, because the
## scripted launches — a bot, a capture driver, a headless server — have nobody
## to answer it and a run without a loan is a legal run, not a broken one.
func start_run(seed: int = 0, with_origin: bool = false) -> void:
	active = true
	run_seed = seed if seed != 0 else _fresh_seed()
	current_floor = 0
	level = START_LEVEL
	experience = 0
	total_experience = 0
	pending_level_ups = 0
	# A first ember and point make the first death/event a choice instead of a
	# soft-lock. Deeper floors replenish both, so dying remains an inconvenience
	# without making the run consequence-free.
	embers = 1
	upgrade_points = 1
	rebirths = 0
	scars = 0
	origin_pending = with_origin and OriginCatalog.is_offerable()
	origin_leaning = ""
	origin_rite = ""
	upgrade_levels = {}
	claimed_events = {}
	rewarded_floors = {}
	defeated_actor_ids = {}
	changed.emit()


func is_active() -> bool:
	return active


## Ends the current run without clearing its final snapshot. The snapshot is
## useful to the game-over screen and is replaced wholesale by `start_run()` on
## the next attempt.
func end_run() -> void:
	if not active:
		return
	active = false
	changed.emit()


func on_floor_built(floor: int) -> void:
	current_floor = floor
	changed.emit()


func on_floor_clear(floor: int, floor_doc: Dictionary = {}) -> bool:
	if not active or rewarded_floors.has(floor):
		return false
	rewarded_floors[floor] = true
	var reward := 1 + floor / 3
	var miniboss_bonus := 0
	for event: Dictionary in floor_doc.get("events", []):
		if String(event.get("kind", "")) == "miniboss":
			miniboss_bonus += 1
	upgrade_points += reward + miniboss_bonus
	embers += 1 + floor / 5 + miniboss_bonus
	add_experience(FLOOR_CLEAR_XP_BASE + floor * DEFEAT_XP_FLOOR_STEP)
	changed.emit()
	return true


## The sandbox's progression is usage-based rather than a fixed skill tree. A
## hostile defeat or a cleared floor fills this meter; crossing a threshold
## queues one sampled upgrade choice for the player to make.
func add_experience(amount: int) -> int:
	if amount <= 0:
		return 0
	var awarded := amount
	total_experience += awarded
	experience += awarded
	while experience >= xp_required_for_level(level):
		experience -= xp_required_for_level(level)
		level += 1
		pending_level_ups += 1
		level_up_ready.emit(level)
	changed.emit()
	build_changed.emit()
	return awarded


## Returns the amount of XP needed to move from `target_level` to the next
## level. Keeping the curve here makes combat tuning table-driven and easy to
## change without touching the UI or the floor generator.
func xp_required_for_level(target_level: int = level) -> int:
	return XP_PER_LEVEL + maxi(0, target_level - START_LEVEL) * XP_LEVEL_STEP


func xp_to_next_level() -> int:
	return xp_required_for_level(level)


func experience_percent() -> float:
	var required := xp_to_next_level()
	if required <= 0:
		return 0.0
	return float(experience) / float(required) * 100.0


## The authority records each actor once per floor. This is separate from
## `add_experience` so a replicated death, a delayed fade, and a social break
## cannot pay twice, while recurring generated actor ids on later floors can
## still award XP.
func record_defeat(actor_id: String, floor: int, tier := 0) -> int:
	var defeat_key := "%d:%s" % [floor, actor_id]
	if actor_id.is_empty() or defeated_actor_ids.has(defeat_key):
		return 0
	defeated_actor_ids[defeat_key] = true
	var amount := DEFEAT_XP_BASE + maxi(0, floor) * DEFEAT_XP_FLOOR_STEP
	amount += maxi(0, int(tier)) * DEFEAT_XP_FLOOR_STEP
	return add_experience(amount)


## A hostile's death or successful social neutralisation pays the same usage
## based XP. This stays beside the run ledger so authority and presentation
## cannot drift apart between combat and floor-clear rewards.
func _record_hostile_defeat(
	actor: Actor, floor: int, was_hostile := false, victor: Actor = null
) -> int:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or actor == null:
		return 0
	if (
		actor is PlayerActor
		or (not was_hostile and actor.disposition_kind() != Actor.DISPOSITION_HOSTILE)
	):
		return 0
	var tier := (actor as EnemySquare).tier if actor is EnemySquare else 0
	var gained := record_defeat(actor.actor_id, floor, tier)
	if gained <= 0:
		return 0
	print("progress: gained %d XP for defeating %s" % [gained, actor.actor_id])
	_heal_victor(victor)
	arena._sync_run_state_to_all_players()
	_present_level_up_screens()
	return gained


## The kill heals its author. Paid from the same once-per-defeat ledger as the
## XP so a replicated death cannot heal twice, and only a player benefits: an
## enemy finishing an NPC is not a kill the run rewards.
func _heal_victor(victor: Actor) -> void:
	if not victor is PlayerActor or victor.hp_max <= 0.0:
		return
	var restored := minf(victor.hp_max, victor.hp + victor.hp_max * KILL_HEAL_FRACTION)
	if restored <= victor.hp:
		return
	victor.hp = restored
	print("progress: %s restored to %.0f HP by the kill" % [victor.actor_id, restored])


func event_choices(event: Dictionary) -> Array:
	var event_id := String(event.get("id", ""))
	var kind := String(event.get("kind", ""))
	var rng := _rng_for(event_id)
	var pool: Array = UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	var upgrade_limit := 2 if kind == "shop" else 3
	for definition: Dictionary in pool:
		if choices.size() >= upgrade_limit:
			break
		var category := String(definition["category"])
		var level := int(upgrade_levels.get(String(definition["id"]), 0))
		if level >= MAX_UPGRADE_LEVEL:
			continue
		(
			choices
			. append(
				{
					"id": definition["id"],
					"name": definition["name"],
					"category": category,
					"description": definition["description"],
					"level": level,
					"cost_points": 1 if kind == "shop" else 0,
					"cost_embers": 1 if kind == "shop" else 0,
				}
			)
		)
	if choices.is_empty():
		(
			choices
			. append(
				{
					"id": "rest",
					"name": "Rest",
					"category": "survival",
					"description": "Everything is already at its current ceiling.",
					"level": MAX_UPGRADE_LEVEL,
					"cost_points": 0,
					"cost_embers": 0,
				}
			)
		)
	if kind == "shop":
		(
			choices
			. append(
				{
					"id": "leave",
					"name": "Leave",
					"category": "survival",
					"description": "Keep your resources and leave the shop.",
					"level": 0,
					"cost_points": 0,
					"cost_embers": 0,
				}
			)
		)
	return choices


## Takes the First Loan: one leaning, applied as the first level of an ordinary
## run upgrade so the starting boost and every later one spend one vocabulary,
## and one borrowed rite, granted through `SkillLedger` so the single authored
## skill in the game passes the validation an oracle grant passes (D-GEN).
##
## Authority-only, like every other durable run decision (D-AUTH). The loan is
## a property of the run rather than of a body, so a peer that joins a run
## already under way inherits the answer instead of being asked again.
func choose_origin(player: PlayerActor, leaning_id: String, rite_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or not active
		or not origin_pending
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	var leaning := OriginCatalog.leaning_for(leaning_id)
	var rite := OriginCatalog.rite_for(rite_id)
	if leaning.is_empty() or rite.is_empty():
		return false
	var upgrade_id := String(leaning.get("upgrade", ""))
	if _upgrade_definition(upgrade_id).is_empty():
		push_error("origin: leaning %s names unknown upgrade %s" % [leaning_id, upgrade_id])
		return false
	# The grant first: a rejected skill document must not leave the run holding
	# half a loan, and `apply_grant` is the one place a skill is validated.
	if not SkillLedger.apply_grant(player.actor_id, rite):
		return false
	_apply_upgrade(upgrade_id, player)
	origin_leaning = leaning_id
	origin_rite = rite_id
	origin_pending = false
	print("origin: %s took %s" % [player.actor_id, OriginCatalog.summary_line(leaning_id, rite_id)])
	arena._sync_run_state_to_all_players()
	changed.emit()
	build_changed.emit()
	return true


## Gives up a loan that can no longer be taken, so the run stops being owed one.
## Without this a body that goes down while the question is open leaves
## `origin_pending` true forever, and every later answer to it is refused —
## which is a decision nobody can make rather than a decision nobody made.
func forgo_origin() -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or not origin_pending:
		return false
	origin_pending = false
	print("origin: forgone; the run begins with nothing lent")
	arena._sync_run_state_to_all_players()
	changed.emit()
	build_changed.emit()
	return true


## The `UPGRADE_DEFS` entry carrying `upgrade_id`, or an empty dictionary. The
## lookup exists so a leaning that names an upgrade this build does not have is
## refused loudly rather than silently recording a level nothing reads.
func _upgrade_definition(upgrade_id: String) -> Dictionary:
	for definition: Dictionary in UPGRADE_DEFS:
		if String(definition["id"]) == upgrade_id:
			return definition
	return {}


## A level-up is a moment to choose how the run is taking shape. The same
## upgrade definitions used by rooms are sampled from a seed, so the choices
## are reproducible without becoming a fixed class tree.
func level_up_choices() -> Array:
	var rng := _rng_for("level-up:%d" % level)
	var pool: Array = UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	for definition: Dictionary in pool:
		var id := String(definition["id"])
		var current_level := int(upgrade_levels.get(id, 0))
		if current_level >= MAX_UPGRADE_LEVEL:
			continue
		(
			choices
			. append(
				{
					"id": id,
					"name": definition["name"],
					"category": definition["category"],
					"description": definition["description"],
					"level": current_level,
					"next_level": current_level + 1,
				}
			)
		)
		if choices.size() >= 3:
			break
	if choices.is_empty():
		(
			choices
			. append(
				{
					"id": "rest",
					"name": "Rest",
					"category": "survival",
					"description": "Every run upgrade is already at its ceiling.",
					"level": MAX_UPGRADE_LEVEL,
					"next_level": MAX_UPGRADE_LEVEL,
				}
			)
		)
	return choices


func choose_level_up(choice_id: String, player: PlayerActor) -> bool:
	if (
		not active
		or pending_level_ups <= 0
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in level_up_choices():
		if String(choice.get("id", "")) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	if choice_id != "rest":
		_apply_upgrade(choice_id, player)
	pending_level_ups -= 1
	changed.emit()
	build_changed.emit()
	return true


func _complete_level_up(player: PlayerActor, choice_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	if not choose_level_up(choice_id, player):
		return false
	arena._sync_run_state_to_all_players()
	return true


func _present_level_up_screens() -> void:
	var arena := _arena()
	if arena == null or not active or pending_level_ups <= 0:
		return
	var choices := level_up_choices()
	for child in arena.actors.get_children():
		if (
			not child is PlayerActor
			or (child as PlayerActor).is_dead
			or (child as PlayerActor).is_game_over
		):
			continue
		var player := child as PlayerActor
		var peer_id := player.owner_peer_id
		if peer_id == multiplayer.get_unique_id():
			var screen := player._level_up_screen()
			if screen != null and not screen.is_open():
				screen.open(player, choices)
		elif _peer_is_connected(peer_id):
			_present_level_up.rpc_id(peer_id, peer_id, choices, snapshot())


func choose_event_option(event: Dictionary, choice_id: String, player: PlayerActor) -> bool:
	var event_id := String(event.get("id", ""))
	if not active or event_id.is_empty() or claimed_events.has(event_id):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in event_choices(event):
		if String(choice["id"]) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	var points := int(selected["cost_points"])
	var required_embers := int(selected["cost_embers"])
	if upgrade_points < points or embers < required_embers:
		return false
	upgrade_points -= points
	embers -= required_embers
	claimed_events[event_id] = true
	if String(event.get("kind", "")) == "firepit" and player != null:
		player.hp = player.hp_max
		player.will = player.will_max
		player.stamina_component.reset()
	if choice_id != "rest" and choice_id != "leave":
		_apply_upgrade(choice_id, player)
	changed.emit()
	build_changed.emit()
	return true


func is_event_claimed(event_id: String) -> bool:
	return claimed_events.has(event_id)


func rebirth_options(player: PlayerActor) -> Array:
	var options: Array = []
	if player == null:
		return options
	if embers > 0:
		(
			options
			. append(
				{
					"id": "ember",
					"name": "Burn an ember",
					"description": "Come back unchanged. %d ember(s) remain." % embers,
				}
			)
		)
	for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
		var skill_id := String(skill.get("id", ""))
		var option_id := skill_id if skill_id.begins_with("skill:") else "skill:%s" % skill_id
		(
			options
			. append(
				{
					"id": option_id,
					"name": "Let %s fade" % String(skill["name"]),
					"description":
					"Sacrifice %.0f proficiency from this skill." % OFFLINE_SKILL_DECAY,
				}
			)
		)
	(
		options
		. append(
			{
				"id": "scar",
				"name": "Take a scar",
				"description":
				"Return without spending a resource; lose 8 maximum HP permanently this run.",
			}
		)
	)
	return options


func rebirth(player: PlayerActor, option_id: String) -> bool:
	if not active or player == null or player.is_game_over:
		return false
	var valid_option := false
	for option: Dictionary in rebirth_options(player):
		if String(option.get("id", "")) == option_id:
			valid_option = true
			break
	if not valid_option:
		return false
	if option_id == "ember":
		if embers <= 0:
			return false
		embers -= 1
	elif option_id.begins_with("skill:"):
		var skill_id := option_id.trim_prefix("skill:")
		for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
			var stored_skill_id := String(skill.get("id", ""))
			if stored_skill_id == option_id or stored_skill_id == skill_id:
				skill_id = stored_skill_id
				break
		if not SkillLedger.sacrifice_skill(player.actor_id, skill_id, OFFLINE_SKILL_DECAY):
			return false
	elif option_id == "scar":
		scars += 1
	else:
		return false
	rebirths += 1
	apply_to_player(player)
	changed.emit()
	return true


func snapshot() -> Dictionary:
	return {
		"run_seed": run_seed,
		"current_floor": current_floor,
		"level": level,
		"experience": experience,
		"total_experience": total_experience,
		"pending_level_ups": pending_level_ups,
		"embers": embers,
		"upgrade_points": upgrade_points,
		"rebirths": rebirths,
		"scars": scars,
		"origin_pending": origin_pending,
		"origin_leaning": origin_leaning,
		"origin_rite": origin_rite,
		"upgrade_levels": upgrade_levels.duplicate(true),
		"claimed_events": claimed_events.duplicate(true),
		"rewarded_floors": rewarded_floors.duplicate(true),
		"defeated_actor_ids": defeated_actor_ids.duplicate(true),
		"active": active,
	}


func apply_snapshot(state: Dictionary) -> void:
	if state.is_empty():
		return
	run_seed = int(state.get("run_seed", run_seed))
	current_floor = int(state.get("current_floor", current_floor))
	level = maxi(START_LEVEL, int(state.get("level", level)))
	experience = maxi(0, int(state.get("experience", experience)))
	total_experience = maxi(0, int(state.get("total_experience", total_experience)))
	pending_level_ups = maxi(0, int(state.get("pending_level_ups", pending_level_ups)))
	embers = int(state.get("embers", embers))
	upgrade_points = int(state.get("upgrade_points", upgrade_points))
	rebirths = int(state.get("rebirths", rebirths))
	scars = int(state.get("scars", scars))
	origin_pending = bool(state.get("origin_pending", origin_pending))
	origin_leaning = String(state.get("origin_leaning", origin_leaning))
	origin_rite = String(state.get("origin_rite", origin_rite))
	var incoming_levels: Variant = state.get("upgrade_levels", upgrade_levels)
	if incoming_levels is Dictionary:
		upgrade_levels = (incoming_levels as Dictionary).duplicate(true)
	var incoming_claims: Variant = state.get("claimed_events", claimed_events)
	if incoming_claims is Dictionary:
		claimed_events = (incoming_claims as Dictionary).duplicate(true)
	var incoming_rewards: Variant = state.get("rewarded_floors", rewarded_floors)
	if incoming_rewards is Dictionary:
		rewarded_floors = (incoming_rewards as Dictionary).duplicate(true)
	var incoming_defeats: Variant = state.get("defeated_actor_ids", defeated_actor_ids)
	if incoming_defeats is Dictionary:
		defeated_actor_ids = (incoming_defeats as Dictionary).duplicate(true)
	active = bool(state.get("active", active))
	changed.emit()
	build_changed.emit()


func apply_to_player(player: PlayerActor) -> void:
	if player == null:
		return
	var previous: Dictionary = player.get_meta("run_upgrade_levels", {})
	for definition: Dictionary in UPGRADE_DEFS:
		var id := String(definition["id"])
		var level := int(upgrade_levels.get(id, 0))
		var old_level := int(previous.get(id, 0))
		if level != old_level:
			_apply_upgrade_delta(player, String(definition["category"]), level - old_level)
	var old_scars := int(player.get_meta("run_scars", 0))
	if scars != old_scars:
		player.hp_max = maxf(20.0, player.hp_max - 8.0 * float(scars - old_scars))
		player.hp = minf(player.hp, player.hp_max)
	player.set_meta("run_upgrade_levels", upgrade_levels.duplicate())
	player.set_meta("run_scars", scars)


@rpc("authority", "call_remote", "reliable")
func _present_run_event(
	target_peer_id: int, event: Dictionary, choices: Array, run_snapshot: Dictionary
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player.run_event_screen()
	if screen == null:
		return
	screen.open_event(event, choices, player)


@rpc("any_peer", "call_remote", "reliable")
func _request_run_event_choice(actor_id: String, event_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	var pending: Variant = arena._pending_run_events.get(sender_id)
	if player == null or not pending is Dictionary:
		_send_run_event_cancel(sender_id, event_id)
		return
	if player.actor_id != actor_id:
		_send_run_event_result(sender_id, event_id, false, "That player does not own this body.")
		return
	var pending_event: Dictionary = pending as Dictionary
	if String(pending_event.get("event_id", "")) != event_id:
		_send_run_event_cancel(sender_id, event_id)
		return
	var event: Variant = pending_event.get("event", {})
	if not event is Dictionary:
		_send_run_event_cancel(sender_id, event_id)
		return
	var accepted := arena.complete_run_event(event as Dictionary, choice_id, player)
	_send_run_event_result(
		sender_id,
		event_id,
		accepted,
		"That choice is no longer affordable or valid." if not accepted else "",
	)


func _send_run_event_result(
	peer_id: int, event_id: String, accepted: bool, message: String
) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_receive_run_event_result.rpc_id(peer_id, peer_id, event_id, accepted, message, snapshot())


func _send_run_event_cancel(peer_id: int, event_id: String) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_cancel_run_event.rpc_id(peer_id, peer_id, event_id)


@rpc("authority", "call_remote", "reliable")
func _cancel_run_event(target_peer_id: int, event_id: String) -> void:
	var arena := _arena()
	if arena == null or target_peer_id != multiplayer.get_unique_id():
		return
	var player := arena.actor_for_peer(target_peer_id)
	if player == null:
		return
	var screen := player.run_event_screen()
	if screen != null:
		screen.cancel_event(event_id)


@rpc("authority", "call_remote", "reliable")
func _receive_run_event_result(
	target_peer_id: int,
	event_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	_refresh_build(player)
	var screen := player.run_event_screen()
	if screen != null:
		screen.resolve_choice(event_id, accepted, message)


@rpc("authority", "call_remote", "reliable")
func _receive_run_state(target_peer_id: int, run_snapshot: Dictionary) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	_refresh_build(player)


@rpc("authority", "call_remote", "reliable")
func _present_level_up(target_peer_id: int, choices: Array, run_snapshot: Dictionary) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen == null:
		return
	screen.open(player, choices)


@rpc("any_peer", "call_remote", "reliable")
func _request_level_up_choice(actor_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if player == null or player.actor_id != actor_id:
		_send_level_up_result(
			sender_id, actor_id, false, "That level-up choice is no longer available."
		)
		return
	var accepted := _complete_level_up(player, choice_id)
	_send_level_up_result(
		sender_id,
		actor_id,
		accepted,
		"That level-up choice is no longer valid." if not accepted else "",
	)


func _send_level_up_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_receive_level_up_result.rpc_id(peer_id, peer_id, actor_id, accepted, message, snapshot())


@rpc("authority", "call_remote", "reliable")
func _receive_level_up_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


@rpc("any_peer", "call_remote", "reliable")
func _request_rebirth_choice(actor_id: String, option_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if (
		player == null
		or player.actor_id != actor_id
		or not arena._rebirth_waiting
		or not arena._dying_players.has(player)
	):
		_send_rebirth_result(
			sender_id, actor_id, false, "That rebirth choice is no longer available."
		)
		return
	var accepted := arena.complete_rebirth(player, option_id)
	_send_rebirth_result(
		sender_id,
		actor_id,
		accepted,
		"That rebirth choice is no longer valid." if not accepted else "",
	)


func _send_rebirth_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_receive_rebirth_result.rpc_id(peer_id, peer_id, actor_id, accepted, message, snapshot())


@rpc("authority", "call_remote", "reliable")
func _present_rebirth(target_peer_id: int, options: Array, run_snapshot: Dictionary) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player.rebirth_screen()
	if screen == null:
		return
	screen.open(player, options)


@rpc("authority", "call_remote", "reliable")
func _receive_rebirth_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	_refresh_build(player)
	var screen := player.rebirth_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


func _apply_run_snapshot(
	target_peer_id: int, run_snapshot: Dictionary, expected_actor_id := ""
) -> PlayerActor:
	var arena := _arena()
	if arena == null or target_peer_id != multiplayer.get_unique_id():
		return null
	var player := arena.actor_for_peer(target_peer_id)
	if (
		player == null
		or (not expected_actor_id.is_empty() and player.actor_id != expected_actor_id)
	):
		return null
	apply_snapshot(run_snapshot)
	apply_to_player(player)
	_reconcile_level_up_screen(player)
	return player


func _reconcile_level_up_screen(player: PlayerActor) -> void:
	if player == null or pending_level_ups > 0:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.close()


func _refresh_build(player: PlayerActor) -> void:
	if player == null:
		return
	var build := player.build_screen()
	if build != null:
		build.refresh()


func _arena() -> Arena:
	return get_parent() as Arena


func _peer_is_connected(peer_id: int) -> bool:
	if peer_id == multiplayer.get_unique_id():
		return true
	if not multiplayer.has_multiplayer_peer():
		return false
	var scene_multiplayer := multiplayer as SceneMultiplayer
	return scene_multiplayer != null and scene_multiplayer.get_peers().has(peer_id)


func build_summary(player: PlayerActor) -> Array[String]:
	var summary: Array[String] = []
	summary.append("Level %d  •  %d/%d XP" % [level, experience, xp_to_next_level()])
	if not origin_leaning.is_empty():
		summary.append(OriginCatalog.summary_line(origin_leaning, origin_rite))
	if pending_level_ups > 0:
		summary.append("Choose %d level-up reward(s)" % pending_level_ups)
	for definition: Dictionary in UPGRADE_DEFS:
		var level := int(upgrade_levels.get(String(definition["id"]), 0))
		if level > 0:
			summary.append("%s %d/%d" % [definition["name"], level, MAX_UPGRADE_LEVEL])
	if summary.is_empty():
		summary.append("No run upgrades yet")
	if scars > 0:
		summary.append("Scars %d (-%d max HP)" % [scars, scars * 8])
	if player != null:
		for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
			summary.append("LLM: %s (%.0f%%)" % [skill["name"], float(skill["proficiency"])])
	return summary


func _apply_upgrade(choice_id: String, player: PlayerActor) -> void:
	var current := int(upgrade_levels.get(choice_id, 0))
	if current >= MAX_UPGRADE_LEVEL:
		return
	upgrade_levels[choice_id] = current + 1
	apply_to_player(player)


func _apply_upgrade_delta(player: PlayerActor, category: String, delta: int) -> void:
	if delta == 0:
		return
	var spec: VerbSpec
	match category:
		"dodge":
			player.verb_controller.verb_params.dodge.window_ms += 45 * delta
			player.verb_controller.verb_params.parry.window_ms += 45 * delta
		"sneak":
			player.movement_component.movement_params.sneak_max_speed += 18.0 * delta
			player.movement_component.movement_params.sneak_perception_multiplier = clampf(
				(
					player.movement_component.movement_params.sneak_perception_multiplier
					- 0.05 * delta
				),
				0.1,
				1.0
			)
		"speed":
			player.movement_component.movement_params.walk_accel += 300.0 * delta
			player.movement_component.movement_params.walk_max_speed += 30.0 * delta
			player.movement_component.movement_params.sprint_max_speed += 30.0 * delta
		"strength":
			player.verb_controller.verb_params.strike.power += 6.0 * delta
			player.verb_controller.verb_params.strike.range += 10.0 * delta
		"social":
			for verb in VerbController.SOCIAL_VERBS:
				spec = player.verb_controller.verb_params.get_spec(verb)
				spec.power += 5.0 * delta
				spec.cost = maxf(0.0, spec.cost - 1.0 * delta)
			player.wis += 4.0 * delta
		"survival":
			player.hp_max += 20.0 * delta
			player.hp = minf(player.hp_max, player.hp + 20.0 * delta)
			player.stamina_component.stamina_params.max_stamina += 15.0 * delta
			player.stamina_component.current = player.stamina_component.stamina_params.max_stamina


func _rng_for(event_id: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = int((run_seed ^ _stable_hash(event_id)) & 0x7FFFFFFFFFFFFFFF)
	return rng


func _fresh_seed() -> int:
	return int(Time.get_unix_time_from_system()) ^ Time.get_ticks_msec()


func _stable_hash(value: String) -> int:
	var result := 2166136261
	for byte in value.to_utf8_buffer():
		result = int((result ^ int(byte)) * 16777619) & 0x7FFFFFFF
	return result
