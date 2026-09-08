class_name DebugLoadout
extends RefCounted

## Development-only tuning for the local playground. Nothing in this file is
## used by an ordinary launch; GameBootstrap opts into it only when a
## `--max=`/`--max-stats` argument is present.
##
## The values are intentionally theatrical. This is a way to exercise the
## mechanics and their feedback in a single session, not a second balance table
## that the shipped game has to preserve.

const ALL_CATEGORIES := ["dodge", "sneak", "speed", "strength", "social", "survival"]
const MAX_RESOURCE := 1000.0
const MAX_ATTRIBUTE := 200.0
const MAX_REACH_PX := 1600.0
const MAX_SPEED_PX_S := 1200.0
const MAX_ACCEL_PX_S2 := 12000.0
const MAX_WINDOW_MS := 5000
const MAX_SOCIAL_DURATION_MS := 120000


## Parses the comma-separated developer flag without touching a player, so the
## launch parser and a headless suite can share the same vocabulary.
static func parse_categories(value: String) -> Array[String]:
	var parsed: Array[String] = []
	for raw in value.split(","):
		var category := raw.strip_edges().to_lower()
		if category == "all":
			return ALL_CATEGORIES.duplicate()
		if category in ALL_CATEGORIES and not parsed.has(category):
			parsed.append(category)
	return parsed


static func display_name(categories: Array) -> String:
	if categories.is_empty():
		return ""
	return ", ".join(categories)


## Applies one or more independent playground dimensions to a player's private
## duplicated resources. The authority owns the copy that resolves verbs; a
## listen-server host therefore gets the complete effect immediately, and a
## remote client can still use the same flag when it is hosting the session.
static func apply(player: PlayerActor, categories: Array) -> Array[String]:
	if player == null:
		return []
	var selected: Array[String] = []
	for category in categories:
		var normalized := String(category).strip_edges().to_lower()
		if normalized == "all":
			selected = ALL_CATEGORIES.duplicate()
			break
		if normalized in ALL_CATEGORIES and not selected.has(normalized):
			selected.append(normalized)
	if selected.is_empty():
		return selected

	# `max-stats` means every fixed verb is available at once. The category
	# branches below then give the named dimensions their more specific flavor.
	if selected.size() == ALL_CATEGORIES.size():
		_max_every_verb(player)
	if selected.has("dodge"):
		_max_dodge(player)
	if selected.has("sneak"):
		_max_sneak(player)
	if selected.has("speed"):
		_max_speed(player)
	if selected.has("strength"):
		_max_strength(player)
	if selected.has("social"):
		_max_social(player)
	if selected.has("survival"):
		_max_survival(player)
	return selected


static func _max_every_verb(player: PlayerActor) -> void:
	for verb in player.verb_controller.verb_params.verbs():
		var spec: VerbSpec = player.verb_controller.verb_params.get_spec(verb)
		if spec == null:
			continue
		spec.cost = 0.0
		spec.cooldown_ms = 0
		spec.range = MAX_REACH_PX
		spec.window_ms = MAX_WINDOW_MS
		spec.power = MAX_RESOURCE
	# A block's power is a damage multiplier, so its strongest value is zero
	# damage rather than the offensive value used by strike/social verbs.
	player.verb_controller.verb_params.block.power = 0.0


static func _max_dodge(player: PlayerActor) -> void:
	_max_zero_cost_spec(player.verb_controller.verb_params.dodge)
	player.verb_controller.verb_params.dodge.window_ms = MAX_WINDOW_MS
	player.verb_controller.verb_params.dodge.range = MAX_REACH_PX
	_max_zero_cost_spec(player.verb_controller.verb_params.parry)
	player.verb_controller.verb_params.parry.window_ms = MAX_WINDOW_MS
	_max_zero_cost_spec(player.verb_controller.verb_params.block)
	player.verb_controller.verb_params.block.power = 0.0
	_max_zero_cost_spec(player.verb_controller.verb_params.jump)
	_max_zero_cost_spec(player.verb_controller.verb_params.crouch)


static func _max_sneak(player: PlayerActor) -> void:
	var movement := player.movement_component.movement_params
	movement.sneak_max_speed = MAX_SPEED_PX_S
	movement.sneak_perception_multiplier = 0.05
	var sneak := player.verb_controller.verb_params.sneak
	sneak.cost = 0.0
	sneak.cooldown_ms = 0
	sneak.window_ms = MAX_WINDOW_MS


static func _max_speed(player: PlayerActor) -> void:
	var movement := player.movement_component.movement_params
	movement.walk_accel = MAX_ACCEL_PX_S2
	movement.walk_max_speed = MAX_SPEED_PX_S
	movement.sprint_max_speed = MAX_SPEED_PX_S
	movement.sneak_max_speed = MAX_SPEED_PX_S
	movement.ground_friction = MAX_ACCEL_PX_S2
	var sprint := player.verb_controller.verb_params.sprint
	sprint.cost = 0.0
	sprint.cooldown_ms = 0


static func _max_strength(player: PlayerActor) -> void:
	var strike := player.verb_controller.verb_params.strike
	strike.cost = 0.0
	strike.cooldown_ms = 0
	strike.range = MAX_REACH_PX
	strike.power = MAX_RESOURCE


static func _max_social_verbs(player: PlayerActor) -> void:
	for verb in ["persuade", "intimidate", "deceive", "soothe"]:
		var social: VerbSpec = player.verb_controller.verb_params.get_spec(verb)
		_max_zero_cost_spec(social)
		social.power = MAX_RESOURCE


static func _max_social(player: PlayerActor) -> void:
	var observe := player.verb_controller.verb_params.observe
	_max_zero_cost_spec(observe)
	var social_params := player.verb_controller.social_params
	social_params.observed_by_ttl_ms = MAX_SOCIAL_DURATION_MS
	social_params.soothe_disposition_gain = 1.0
	social_params.follow_disposition_threshold = -1.0
	social_params.yield_duration_ms = MAX_SOCIAL_DURATION_MS
	social_params.flee_duration_ms = MAX_SOCIAL_DURATION_MS
	social_params.betray_duration_ms = MAX_SOCIAL_DURATION_MS
	social_params.follow_duration_ms = MAX_SOCIAL_DURATION_MS
	# This makes a maxed social player maximally resistant if another player
	# tries the same experiment against them.
	player.wis = MAX_ATTRIBUTE
	_max_social_verbs(player)


static func _max_survival(player: PlayerActor) -> void:
	player.hp_max = MAX_RESOURCE
	player.hp = MAX_RESOURCE
	player.will_max = MAX_RESOURCE
	player.will = MAX_RESOURCE
	var stamina := player.stamina_component.stamina_params
	stamina.max_stamina = MAX_RESOURCE
	stamina.regen_per_s = MAX_RESOURCE
	stamina.regen_delay_s = 0.0
	player.stamina_component.reset()


static func _max_zero_cost_spec(spec: VerbSpec) -> void:
	if spec == null:
		return
	spec.cost = 0.0
	spec.cooldown_ms = 0
	spec.range = MAX_REACH_PX
