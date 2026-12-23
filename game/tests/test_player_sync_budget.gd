extends GdUnitTestSuite

# A body's always-synced state must fit one packet, however far into a run it
# is. Godot drops a node's whole "always" send, with only an error line, when it
# outgrows one MTU (1350 bytes): the client then stops hearing about its own
# body -- hp, mana, `is_downed` and with it the downed panel. A live playtest hit
# exactly that at about level 6, on Godot 4.7.2: `Node states bigger than MTU
# will not be sent (1419 > 1350): .../Player...`, 91,056 times, and the player
# was stuck downed with no panel.
#
# What grows with a run is a handful of properties, not the fixed fields: the
# skill-fire ring (eight skill ids), the verb modifiers (one entry per credited
# verb), the attributes and the timed stat modifiers (one entry per live skill
# effect, uncapped: six of them are 1184 bytes). Each is replaced wholesale,
# never mutated in place (`VerbController.apply_verb_modifiers`,
# `ActorAttributes`, `EffectInterpreter.stamp_applied`, `StatModifiers`), which
# is what lets them replicate on change. On change has a larger ceiling: the
# same build logs `Synchronizer delta bigger than MTU will not be sent (104884 >
# 65535)` for the skill ledger's on-change property, so 65535 bytes, observed
# rather than read from Godot's source.
#
# Measured on the worn-in bodies below (`var_to_bytes`, the wire encoding up to a
# few bytes of framing per property). Before: a player with only the ring, verb
# modifiers and attributes filled was 2536 bytes, and six live stat modifiers
# alone were 1184. After, with every grower on change and everything else at its
# worst at once (a 13-verb panel-shuffle backlash, five observers, a 160-character
# rumor): the player is 1224 bytes and the boss 1188. The backlash document
# (484 of that) stays "always" on purpose: the owning peer reads it to predict a
# press (`BacklashRemap.remap_verb`), so it must arrive with its id and op.

const MTU := 1350
## What a worn-in body's always-synced fields may total: the MTU less 100 bytes
## for the packet's own framing. The worst case above leaves a few dozen bytes
## under it, so a new always-synced property must either replicate on change or
## raise this on purpose, and say why.
const BUDGET := 1250
const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
## Each body's growing properties, which must replicate on change.
const GROWN := {
	PLAYER_SCENE:
	[
		".:recent_skill_fires",
		".:fire_preview",
		"VerbController:verb_modifiers",
		".:attributes",
		".:stat_modifiers",
		"DownedResultComponent:downed_result",
		".:downed_by",
		"BodyComponent:current",
		"BodyComponent:body_params:max_body",
		".:clash_mark",
	],
	ENEMY_SCENE:
	[
		".:recent_skill_fires",
		".:attributes",
		".:stat_modifiers",
		"BodyComponent:current",
		"BodyComponent:body_params:max_body",
		".:clash_mark",
	],
}
const RUMOR_LENGTH := 160
const TOP_CONTRIBUTORS := 5


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_worn_in_players_always_synced_state_fits_one_packet() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:budget"))
	add_child(player)
	_assert_fits(player, "ServerStateSynchronizer", PLAYER_SCENE)


func test_a_worn_in_bosss_always_synced_state_fits_one_packet() -> void:
	var boss: EnemySquare = auto_free(TestSupport.make_enemy("enemy:boss"))
	add_child(boss)
	_assert_fits(boss, "MultiplayerSynchronizer", ENEMY_SCENE)


func test_the_properties_that_grow_with_a_run_replicate_on_change() -> void:
	for scene: String in GROWN:
		var body: Actor = auto_free(load(scene).instantiate())
		add_child(body)
		var config := _config_of(body, _synchronizer_name(scene))
		for path: String in GROWN[scene]:
			(
				assert_int(config.property_get_replication_mode(NodePath(path)))
				. override_failure_message(
					"%s on %s must replicate on change, not every tick" % [path, scene]
				)
				. is_equal(SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
			)


func _assert_fits(body: Actor, synchronizer: String, scene: String) -> void:
	var config := _config_of(body, synchronizer)
	# A guard against measuring the wrong synchronizer and passing on nothing.
	assert_int(config.get_properties().size()).is_greater(30)
	_wear_in(body)
	var sizes := _always_synced_sizes(body, config)
	var total := 0
	for size: Array in sizes:
		total += int(size[0])
	sizes.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var top := []
	for index in mini(TOP_CONTRIBUTORS, sizes.size()):
		top.append("%s %d" % [sizes[index][1], sizes[index][0]])
	(
		assert_int(total)
		. override_failure_message(
			(
				"%s always-synced state is %d bytes, over the %d budget (one packet is %d); largest: %s"
				% [scene, total, BUDGET, MTU, ", ".join(top)]
			)
		)
		. is_less(BUDGET)
	)


## The fullest each growing property gets, and every unbounded string and
## dictionary at a realistic worst case, so that what the budget measures is
## what the body can really hold and not its empty defaults.
func _wear_in(body: Actor) -> void:
	var ids := PackedStringArray()
	for index in EffectInterpreter.FIRE_RING_SIZE:
		ids.append("skill:%s" % str(index).sha256_text().substr(0, 36))
	body.recent_skill_fires = ids
	body.attributes = {"str": 99, "dex": 99, "con": 99, "wis": 99, "cha": 99, "lck": 99}
	var modifiers := []
	for index in StatModifiers.MAX_ENTRIES:
		(
			modifiers
			. append(
				{
					"skill": "skill:%s" % str(index).sha256_text().substr(0, 36),
					"effect": index,
					"target": "dodge.cooldown_turns",
					"delta": 1.5,
					"until_turn": 40 + index,
				}
			)
		)
	body.stat_modifiers = modifiers
	var mapping := {}
	for verb: String in VerbParams.VERB_IDS:
		mapping[verb] = verb
	body.active_backlash_data = {"id": "panel_shuffle", BacklashRemap.MAPPING_KEY: mapping}
	var observers := {}
	for index in 5:
		observers["player:%d" % (100000000 + index)] = true
	body.observed_by = observers
	# The one unbounded string is the rumor a persuaded body hands over (model
	# written, a sentence or two). The others are ids and short reasons.
	body.last_extracted_rumor_text = "x".repeat(RUMOR_LENGTH)
	body.set("game_over_reason", "downed_bodily_harm")
	body.attention_id = "enemy:room:12:34:5"
	body.set("persona_name", "The Bravest of the Bell-Carriers")
	if body.get("verb_controller") != null:
		var verbs := {}
		for verb: String in VerbParams.VERB_IDS:
			var columns := {}
			for field: String in EffectInterpreter.FIELDS:
				columns[field] = 1.25
			verbs[verb] = columns
		body.verb_controller.verb_modifiers = verbs


func _synchronizer_name(scene: String) -> String:
	return "ServerStateSynchronizer" if scene == PLAYER_SCENE else "MultiplayerSynchronizer"


## The server-to-client synchronizer. The player also carries a three-property
## one for the owner's predicted state, which is not the packet that overflowed.
func _config_of(body: Actor, synchronizer: String) -> SceneReplicationConfig:
	return (body.get_node(synchronizer) as MultiplayerSynchronizer).replication_config


## `[bytes, path]` for every property the synchronizer sends each tick, encoded
## the way a variant goes on the wire.
func _always_synced_sizes(body: Actor, config: SceneReplicationConfig) -> Array:
	var sizes := []
	for path: NodePath in config.get_properties():
		if (
			config.property_get_replication_mode(path)
			!= SceneReplicationConfig.REPLICATION_MODE_ALWAYS
		):
			continue
		var text := String(path)
		var node := body.get_node(NodePath(text.get_slice(":", 0)))
		var rest := text.substr(text.find(":") + 1)
		sizes.append([var_to_bytes(node.get_indexed(NodePath(rest))).size(), text])
	return sizes
