class_name RunUpgrades
extends RefCounted

## The run's upgrade catalogue and the menus derived from it: the canned
## `UPGRADE_DEFS`, the choices a run event or a canned level-up offers, and what
## one upgrade level does to a body. Stateless and static, like
## `SocialResolution`. Moved out of `RunState` and `RunLevelUp` (#813), which
## both sat near gdlint's `max-file-lines` ceiling; the
## counters these read — `upgrade_levels`, `MAX_UPGRADE_LEVEL` — stay on
## `RunState`, which owns the run snapshot they travel in, and `RunState` still
## applies a pick (`_apply_upgrade`).

const DODGE_CATEGORY := "dodge"
const SNEAK_CATEGORY := "sneak"
const SPEED_CATEGORY := "speed"
const STRENGTH_CATEGORY := "strength"
const SOCIAL_CATEGORY := "social"
const SURVIVAL_CATEGORY := "survival"
const REST_CHOICE_ID := "rest"
const LEAVE_CHOICE_ID := "leave"
const SHOP_EVENT_KIND := "shop"

const UPGRADE_DEFS := [
	{
		"id": "quickstep",
		"category": DODGE_CATEGORY,
		"name": "Quickstep",
		"description": "-1 turn to dodge and parry cooldowns.",
	},
	{
		"id": "shadow",
		"category": SNEAK_CATEGORY,
		"name": "Living Shadow",
		"description": "+18 sneak speed and quieter perception.",
	},
	{
		"id": "windrunner",
		"category": SPEED_CATEGORY,
		"name": "Windrunner",
		"description": "+30 movement speed and +300 acceleration.",
	},
	{
		"id": "executioner",
		"category": STRENGTH_CATEGORY,
		"name": "Executioner",
		"description": "+6 strike power and +10 strike reach.",
	},
	{
		"id": RunState.SILVER_TONGUE_UPGRADE_ID,
		"category": SOCIAL_CATEGORY,
		"name": "Silver Tongue",
		"description": "+5 social power and cheaper conversations.",
	},
	{
		"id": "second_wind",
		"category": SURVIVAL_CATEGORY,
		"name": "Second Wind",
		"description": "+20 maximum HP and +15 maximum mana.",
	},
]


static func event_choices(run_state: RunState, event: Dictionary) -> Array:
	var event_id := String(event.get("id", ""))
	var kind := String(event.get("kind", ""))
	var rng := run_state.rng_for(event_id)
	var pool: Array = UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	var upgrade_limit := 2 if kind == SHOP_EVENT_KIND else 3
	for definition: Dictionary in pool:
		if choices.size() >= upgrade_limit:
			break
		var category := String(definition["category"])
		var level := int(run_state.upgrade_levels.get(String(definition["id"]), 0))
		if level >= RunState.MAX_UPGRADE_LEVEL:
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
					"cost_points": 1 if kind == SHOP_EVENT_KIND else 0,
					"cost_embers": 1 if kind == SHOP_EVENT_KIND else 0,
				}
			)
		)
	if choices.is_empty():
		(
			choices
			. append(
				{
					"id": REST_CHOICE_ID,
					"name": "Rest",
					"category": SURVIVAL_CATEGORY,
					"description": "Everything is already at its current ceiling.",
					"level": RunState.MAX_UPGRADE_LEVEL,
					"cost_points": 0,
					"cost_embers": 0,
				}
			)
		)
	if kind == SHOP_EVENT_KIND:
		(
			choices
			. append(
				{
					"id": LEAVE_CHOICE_ID,
					"name": "Leave",
					"category": SURVIVAL_CATEGORY,
					"description": "Keep your resources and leave the shop.",
					"level": 0,
					"cost_points": 0,
					"cost_embers": 0,
				}
			)
		)
	return choices


## A level-up is a moment to choose how the run is taking shape. The same
## upgrade definitions used by rooms are sampled from a seed, so the choices
## are reproducible without becoming a fixed class tree.
static func level_up_choices(run_state: RunState) -> Array:
	var rng := run_state.rng_for("level-up:%d" % run_state.level)
	var pool: Array = UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	for definition: Dictionary in pool:
		var id := String(definition["id"])
		var current_level := int(run_state.upgrade_levels.get(id, 0))
		if current_level >= RunState.MAX_UPGRADE_LEVEL:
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
					"id": REST_CHOICE_ID,
					"name": "Rest",
					"category": SURVIVAL_CATEGORY,
					"description": "Every run upgrade is already at its ceiling.",
					"level": RunState.MAX_UPGRADE_LEVEL,
					"next_level": RunState.MAX_UPGRADE_LEVEL,
				}
			)
		)
	return choices


## The `UPGRADE_DEFS` entry carrying `upgrade_id`, or an empty dictionary. The
## lookup exists so a leaning that names an upgrade this build does not have is
## refused loudly rather than silently recording a level nothing reads.
static func _upgrade_definition(upgrade_id: String) -> Dictionary:
	for definition: Dictionary in UPGRADE_DEFS:
		if String(definition["id"]) == upgrade_id:
			return definition
	return {}


static func _apply_upgrade_delta(player: PlayerActor, category: String, delta: int) -> void:
	if delta == 0:
		return
	var spec: VerbSpec
	match category:
		DODGE_CATEGORY:
			for verb: String in ["dodge", "parry"]:
				spec = player.verb_controller.verb_params.get_spec(verb)
				spec.cooldown_turns = maxi(0, spec.cooldown_turns - delta)
		SNEAK_CATEGORY:
			player.movement_component.movement_params.sneak_max_speed += 18.0 * delta
			player.movement_component.movement_params.sneak_perception_multiplier = clampf(
				(
					player.movement_component.movement_params.sneak_perception_multiplier
					- 0.05 * delta
				),
				0.1,
				1.0
			)
		SPEED_CATEGORY:
			player.movement_component.movement_params.walk_accel += 300.0 * delta
			player.movement_component.movement_params.walk_max_speed += 30.0 * delta
			player.movement_component.movement_params.sprint_max_speed += 30.0 * delta
		STRENGTH_CATEGORY:
			player.verb_controller.verb_params.strike.power += 6.0 * delta
			player.verb_controller.verb_params.strike.range += 10.0 * delta
		SOCIAL_CATEGORY:
			for verb in VerbController.SOCIAL_VERBS:
				spec = player.verb_controller.verb_params.get_spec(verb)
				spec.power += 5.0 * delta
				spec.cost = maxf(0.0, spec.cost - 1.0 * delta)
		SURVIVAL_CATEGORY when not ActorAttributes.is_replica(player):
			player.hp_max += 20.0 * delta
			player.hp = minf(player.hp_max, player.hp + 20.0 * delta)
			player.mana_component.mana_params.max_mana += 15.0 * delta
			player.mana_component.current = player.mana_component.mana_params.max_mana
