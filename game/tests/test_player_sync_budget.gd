extends GdUnitTestSuite

# The player body's always-synced state must fit one packet, however far into a
# run it is. Godot sends a node's "always" properties together on an unreliable
# channel and drops the whole send, silently but for an error line, when it
# outgrows one MTU (1350 bytes): the client then stops hearing about its own
# body -- hp, mana, `is_downed` and with it the downed panel. A live playtest hit
# exactly that at about level 6: `Node states bigger than MTU will not be sent
# (1419 > 1350): .../Player...`, 91,056 times, and the player was stuck downed
# with no panel.
#
# What grows with a run is a handful of properties, not the fixed fields: the
# skill-fire ring (eight skill ids), the verb modifiers (one entry per credited
# verb) and the attributes. Each is replaced wholesale, never mutated in place
# (`VerbController.set_verb_modifiers`, `ActorAttributes`, `EffectInterpreter.
# stamp_applied`), which is what lets them replicate on change: the on-change
# channel is reliable and its ceiling is 64 KiB, not one MTU.

const MTU := 1350
## What the always-synced fields may total once the body is worn in. Well under
## the MTU so a property added later has room before this fails.
const BUDGET := 900
const GROWN_PROPERTIES := [
	".:recent_skill_fires",
	"VerbController:verb_modifiers",
	".:attributes",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_worn_in_players_always_synced_state_fits_one_packet() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:budget"))
	add_child(player)
	_wear_in(player)

	# A guard against measuring the wrong synchronizer and passing on nothing.
	assert_int(_config_of(player).get_properties().size()).is_greater(40)
	var bytes := _always_synced_bytes(player)

	(
		assert_int(bytes)
		. override_failure_message(
			(
				"always-synced player state is %d bytes, over the %d budget (one packet is %d)"
				% [bytes, BUDGET, MTU]
			)
		)
		. is_less(BUDGET)
	)


func test_the_properties_that_grow_with_a_run_replicate_on_change() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:budget"))
	add_child(player)
	var config := _config_of(player)

	for path: String in GROWN_PROPERTIES:
		(
			assert_int(config.property_get_replication_mode(NodePath(path)))
			. override_failure_message("%s must replicate on change, not every sync tick" % path)
			. is_equal(SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
		)


## The fullest each growing property gets: a full ring of UUID-shaped skill ids,
## every verb credited with every column, and a full attribute set.
func _wear_in(player: PlayerActor) -> void:
	var ids := PackedStringArray()
	for index in EffectInterpreter.FIRE_RING_SIZE:
		ids.append("skill:%s" % str(index).sha256_text().substr(0, 36))
	player.recent_skill_fires = ids
	var modifiers := {}
	for verb: String in VerbParams.VERB_IDS:
		var columns := {}
		for field: String in EffectInterpreter.FIELDS:
			columns[field] = 1.25
		modifiers[verb] = columns
	player.verb_controller.verb_modifiers = modifiers
	player.attributes = {"str": 99, "dex": 99, "con": 99, "wis": 99, "cha": 99, "lck": 99}


## The server-to-client synchronizer: the body also carries a three-property one
## for the owner's predicted state, which is not the packet that overflowed.
func _config_of(player: PlayerActor) -> SceneReplicationConfig:
	var sync := player.get_node("ServerStateSynchronizer") as MultiplayerSynchronizer
	return sync.replication_config


## The size of every property the body's synchronizer sends each tick, encoded
## the way a variant goes on the wire (`var_to_bytes` is the same encoding up to
## a few bytes of framing, which the budget's headroom covers).
func _always_synced_bytes(player: PlayerActor) -> int:
	var config := _config_of(player)
	var total := 0
	for path: NodePath in config.get_properties():
		if (
			config.property_get_replication_mode(path)
			!= SceneReplicationConfig.REPLICATION_MODE_ALWAYS
		):
			continue
		var text := String(path)
		var node := player.get_node(NodePath(text.get_slice(":", 0)))
		var rest := text.substr(text.find(":") + 1)
		total += var_to_bytes(node.get_indexed(NodePath(rest))).size()
	return total
