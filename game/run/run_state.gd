class_name RunState
extends Node

## The solo run's durable choices. A run is deliberately not a save slot: it
## lives for one process, survives floor changes and death, and starts fresh on
## the next launch. The oracle still owns persistent skills and decay when it
## is configured; this node owns the local sandbox's build experimentation.

signal changed
signal build_changed

const MAX_UPGRADE_LEVEL := 5
const OFFLINE_SKILL_DECAY := 25.0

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
var embers := 0
var upgrade_points := 0
var rebirths := 0
var scars := 0
var upgrade_levels: Dictionary = {}
var claimed_events: Dictionary = {}
var rewarded_floors: Dictionary = {}
var active := false


func start_run(seed: int = 0) -> void:
	active = true
	run_seed = seed if seed != 0 else _fresh_seed()
	current_floor = 0
	# A first ember and point make the first death/event a choice instead of a
	# soft-lock. Deeper floors replenish both, so dying remains an inconvenience
	# without making the run consequence-free.
	embers = 1
	upgrade_points = 1
	rebirths = 0
	scars = 0
	upgrade_levels = {}
	claimed_events = {}
	rewarded_floors = {}
	changed.emit()


func is_active() -> bool:
	return active


func on_floor_built(floor: int) -> void:
	current_floor = floor
	changed.emit()


func on_floor_clear(floor: int, floor_doc: Dictionary = {}) -> bool:
	if rewarded_floors.has(floor):
		return false
	rewarded_floors[floor] = true
	var reward := 1 + floor / 3
	var miniboss_bonus := 0
	for event: Dictionary in floor_doc.get("events", []):
		if String(event.get("kind", "")) == "miniboss":
			miniboss_bonus += 1
	upgrade_points += reward + miniboss_bonus
	embers += 1 + floor / 5 + miniboss_bonus
	changed.emit()
	return true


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


func choose_event_option(event: Dictionary, choice_id: String, player: PlayerActor) -> bool:
	var event_id := String(event.get("id", ""))
	if event_id.is_empty() or claimed_events.has(event_id):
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
	if player == null:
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
		"embers": embers,
		"upgrade_points": upgrade_points,
		"rebirths": rebirths,
		"scars": scars,
		"upgrade_levels": upgrade_levels.duplicate(true),
		"claimed_events": claimed_events.duplicate(true),
		"rewarded_floors": rewarded_floors.duplicate(true),
		"active": active,
	}


func apply_snapshot(state: Dictionary) -> void:
	if state.is_empty():
		return
	run_seed = int(state.get("run_seed", run_seed))
	current_floor = int(state.get("current_floor", current_floor))
	embers = int(state.get("embers", embers))
	upgrade_points = int(state.get("upgrade_points", upgrade_points))
	rebirths = int(state.get("rebirths", rebirths))
	scars = int(state.get("scars", scars))
	var incoming_levels: Variant = state.get("upgrade_levels", upgrade_levels)
	if incoming_levels is Dictionary:
		upgrade_levels = (incoming_levels as Dictionary).duplicate(true)
	var incoming_claims: Variant = state.get("claimed_events", claimed_events)
	if incoming_claims is Dictionary:
		claimed_events = (incoming_claims as Dictionary).duplicate(true)
	var incoming_rewards: Variant = state.get("rewarded_floors", rewarded_floors)
	if incoming_rewards is Dictionary:
		rewarded_floors = (incoming_rewards as Dictionary).duplicate(true)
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


func build_summary(player: PlayerActor) -> Array[String]:
	var summary: Array[String] = []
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
