extends GdUnitTestSuite

## The mark a typed blow's rider leaves on a body's colour (RFC 0014 B4): heat
## and chill each tint the body by `RiderMark.STRENGTH` toward their own colour,
## in list order, read off the replicated `Actor.stat_modifiers` alone. Nothing
## else marks, and the mark never writes a modifier (D-AUTH). The precedence
## against the hit flash, the windup flash and the exhaustion tell is in
## `test_actor_visuals.gd`; replication to a client is
## `test_networking_hostile_rider.gd`.

const RIDER_MARK_PATH := "res://actors/rider_mark.gd"
## The smallest RGB distance two colours a viewer must tell apart may sit at.
## Tuning, not contract: the closest pair this suite checks today is the heated
## hostile against the windup flash, about 0.17 apart.
const MIN_DISTANCE := 0.15
## The literal neighbours, spelled here rather than read off the production
## constants, as `test_actor_visuals.gd` does.
const WINDUP_FLASH := Color("ff5a3c")
const WILL_BAR_BLUE := Color("2e86de")
const EPSILON := 0.0001


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_no_entries_return_the_base_colour_exactly() -> void:
	var actor := _actor([])

	assert_that(RiderMark.tint(actor, Actor.COLOR_HOSTILE)).is_equal(Actor.COLOR_HOSTILE)


func test_heat_alone_pulls_toward_the_heat_colour_and_keeps_the_base_alpha() -> void:
	var base := PlayerActor.COLOR_PLAYER_AWAY
	var actor := _actor([_entry("heat")])

	var tinted := RiderMark.tint(actor, base)

	var expected := base.lerp(RiderMark.COLOR_HEAT, RiderMark.STRENGTH)
	expected.a = base.a
	_assert_color(tinted, expected)
	assert_float(tinted.a).is_equal(base.a)


func test_chill_alone_pulls_toward_the_chill_colour_and_keeps_the_base_alpha() -> void:
	var base := PlayerActor.COLOR_PLAYER_AWAY
	var actor := _actor([_entry("chill")])

	var tinted := RiderMark.tint(actor, base)

	var expected := base.lerp(RiderMark.COLOR_CHILL, RiderMark.STRENGTH)
	expected.a = base.a
	_assert_color(tinted, expected)
	assert_float(tinted.a).is_equal(base.a)


func test_both_riders_chain_in_list_order() -> void:
	var base := Actor.COLOR_HOSTILE
	var heat_first := RiderMark.tint(_actor([_entry("heat"), _entry("chill")]), base)
	var chill_first := RiderMark.tint(_actor([_entry("chill"), _entry("heat")]), base)

	var expected := base.lerp(RiderMark.COLOR_HEAT, RiderMark.STRENGTH).lerp(
		RiderMark.COLOR_CHILL, RiderMark.STRENGTH
	)
	expected.a = base.a
	_assert_color(heat_first, expected)
	(
		assert_bool(heat_first.is_equal_approx(chill_first))
		. override_failure_message("the later entry has to weigh more")
		. is_false()
	)


func test_the_marks_are_heat_and_chill_only() -> void:
	assert_array(RiderMark.MARKS.keys()).contains_exactly_in_any_order(["heat", "chill"])
	assert_that(RiderMark.MARKS["heat"]).is_equal(RiderMark.COLOR_HEAT)
	assert_that(RiderMark.MARKS["chill"]).is_equal(RiderMark.COLOR_CHILL)


## R5: the two marks read apart from each other and from the body they sit on,
## for every base a body draws.
func test_the_marks_are_distinct_from_each_other_and_from_every_base() -> void:
	_assert_apart(RiderMark.COLOR_HEAT, RiderMark.COLOR_CHILL, "heat against chill")
	var bases := {
		"hostile": Actor.COLOR_HOSTILE,
		"neutral": Actor.COLOR_NEUTRAL,
		"friendly": Actor.COLOR_FRIENDLY,
		"player": PlayerActor.COLOR_PLAYER,
	}
	for name: String in bases:
		var base: Color = bases[name]
		var heated := RiderMark.tint(_actor([_entry("heat")]), base)
		var chilled := RiderMark.tint(_actor([_entry("chill")]), base)
		_assert_apart(heated, chilled, "%s: heated against chilled" % name)
		_assert_apart(heated, base, "%s: heated against the base" % name)
		_assert_apart(chilled, base, "%s: chilled against the base" % name)


func test_a_marked_hostile_reads_apart_from_the_windup_flash_and_the_will_bar() -> void:
	for type: String in ["heat", "chill"]:
		var tinted := RiderMark.tint(_actor([_entry(type)]), Actor.COLOR_HOSTILE)
		_assert_apart(tinted, WINDUP_FLASH, "%s hostile against the windup flash" % type)
		_assert_apart(tinted, WILL_BAR_BLUE, "%s hostile against the will bar" % type)


func test_a_rider_with_no_mark_leaves_the_colour_unchanged() -> void:
	for type: String in ["shock", "dark", "light", "zzz"]:
		var tinted := RiderMark.tint(_actor([_entry(type)]), Actor.COLOR_HOSTILE)
		assert_that(tinted).override_failure_message(type).is_equal(Actor.COLOR_HOSTILE)


## A fired skill's timed attribute debuff is a `stat_modifiers` entry too, but
## it is not a rider and draws nothing.
func test_a_skills_attribute_debuff_does_not_tint() -> void:
	var debuff := {
		"skill": "skill:foo", "effect": 0, "target": "attr.con", "delta": -3.0, "until_turn": 4
	}

	assert_that(RiderMark.tint(_actor([debuff]), Actor.COLOR_HOSTILE)).is_equal(
		Actor.COLOR_HOSTILE
	)
	var beside := RiderMark.tint(_actor([debuff, _entry("heat")]), Actor.COLOR_HOSTILE)
	_assert_color(beside, RiderMark.tint(_actor([_entry("heat")]), Actor.COLOR_HOSTILE))


func test_malformed_entries_are_ignored_without_raising() -> void:
	var entries: Array = [
		{"effect": 0, "target": "attr.con"},
		{"skill": 5},
		{"skill": null},
		"rider:heat",
		null,
		{"skill": "rider:"},
	]

	assert_that(RiderMark.tint(_actor(entries), Actor.COLOR_HOSTILE)).is_equal(Actor.COLOR_HOSTILE)


func test_a_duplicate_type_counts_once_at_its_first_position() -> void:
	var once := RiderMark.tint(_actor([_entry("heat"), _entry("chill")]), Actor.COLOR_HOSTILE)
	var twice := RiderMark.tint(
		_actor([_entry("heat"), _entry("chill"), _entry("heat")]), Actor.COLOR_HOSTILE
	)
	var doubled := RiderMark.tint(_actor([_entry("heat"), _entry("heat")]), Actor.COLOR_HOSTILE)

	_assert_color(twice, once)
	_assert_color(doubled, RiderMark.tint(_actor([_entry("heat")]), Actor.COLOR_HOSTILE))


func test_type_of_reads_the_skill_string_only() -> void:
	assert_str(RiderMark.type_of(_entry("heat"))).is_equal("heat")
	assert_str(RiderMark.type_of(_entry("chill"))).is_equal("chill")
	assert_str(RiderMark.type_of(_entry("shock"))).is_equal("shock")
	assert_str(RiderMark.type_of({"skill": "skill:foo"})).is_equal("")
	assert_str(RiderMark.type_of({"target": "attr.con"})).is_equal("")
	assert_str(RiderMark.type_of({"skill": 5})).is_equal("")
	assert_str(RiderMark.type_of("rider:heat")).is_equal("")
	assert_str(RiderMark.type_of(null)).is_equal("")


## R4: a client never compares turns. "Ended" is the entry leaving the list,
## so the turn fields cannot move the colour either way.
func test_the_turn_fields_never_move_the_colour() -> void:
	var late := _entry("heat")
	late["until_turn"] = 1_000_000
	var due := _entry("heat")
	due["until_turn"] = 0
	var late_actor := _actor([late])
	late_actor.turns_taken = 0
	var due_actor := _actor([due])
	due_actor.turns_taken = 99

	_assert_color(
		RiderMark.tint(late_actor, Actor.COLOR_HOSTILE),
		RiderMark.tint(due_actor, Actor.COLOR_HOSTILE)
	)
	due_actor.stat_modifiers = []
	assert_that(RiderMark.tint(due_actor, Actor.COLOR_HOSTILE)).is_equal(Actor.COLOR_HOSTILE)


func test_the_tint_never_writes_a_modifier_on_the_authority() -> void:
	var enemy := auto_free(TestSupport.make_enemy()) as EnemySquare
	add_child(enemy)
	enemy.set_physics_process(false)
	assert_bool(ActorAttributes.is_replica(enemy)).is_false()
	StatModifiers.set_timed(enemy, "rider:heat", 0, "attr.con", -3.0, 3)
	StatModifiers.set_timed(enemy, "rider:chill", 0, "attr.dex", -3.0, 3)
	assert_array(enemy.stat_modifiers).has_size(2)

	await _assert_never_writes(enemy)


func test_the_tint_never_writes_a_modifier_on_a_replica() -> void:
	var side := _replica_side()
	var replica: EnemySquare = auto_free(TestSupport.make_enemy("enemy:replica"))
	(side["root"] as Node).add_child(replica)
	replica.set_physics_process(false)
	assert_bool(ActorAttributes.is_replica(replica)).is_true()
	replica.stat_modifiers = [_entry("heat"), _entry("chill")]

	await _assert_never_writes(replica)

	(side["root"] as Node).remove_child(replica)
	_free_replica_side(side)


func test_a_heated_hostile_draws_the_mark_and_a_cleared_list_draws_the_base() -> void:
	var enemy := auto_free(TestSupport.make_enemy()) as EnemySquare
	add_child(enemy)
	enemy.set_physics_process(false)
	var body: ColorRect = enemy.get_node("VisualOffset/Body")
	await get_tree().process_frame
	var unmarked := body.color

	StatModifiers.set_timed(enemy, "rider:heat", 0, "attr.con", -3.0, 3)
	await get_tree().process_frame

	(
		assert_bool(body.color.is_equal_approx(unmarked))
		. override_failure_message("a heat rider has to change the body's colour")
		. is_false()
	)
	_assert_color(body.color, _drawn(enemy, RiderMark.tint(enemy, enemy.body_color())))

	StatModifiers.clear(enemy)
	await get_tree().process_frame

	_assert_color(body.color, unmarked)


func test_a_player_body_draws_the_mark_too() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.set_physics_process(false)
	var body: ColorRect = player.get_node("VisualOffset/Body")
	await get_tree().process_frame
	var unmarked := body.color

	StatModifiers.set_timed(player, "rider:chill", 0, "attr.dex", -3.0, 3)
	await get_tree().process_frame

	(
		assert_bool(body.color.is_equal_approx(unmarked))
		. override_failure_message("a chill rider has to change the player's colour")
		. is_false()
	)
	_assert_color(body.color, _drawn(player, RiderMark.tint(player, player.body_color())))


## The class is a pure read: no list write, no clock, no random stream (D-AUTH,
## D-WALL). Comments are skipped, so its header may name what it never does.
func test_the_source_writes_no_list_and_reads_no_clock_or_random_stream() -> void:
	var source := FileAccess.get_file_as_string(RIDER_MARK_PATH)
	assert_str(source).override_failure_message("rider_mark.gd is missing").is_not_empty()
	var write := RegEx.create_from_string("stat_modifiers\\s*=[^=]")
	var lines := source.split("\n")
	for index in lines.size():
		var code := SourceSweep.split_comment(lines[index])[0]
		var where := "rider_mark.gd:%d: %s" % [index + 1, code]
		assert_object(write.search(code)).override_failure_message(where).is_null()
		for forbidden: String in ["Time.", "randi", "randf", "RandomNumberGenerator"]:
			assert_bool(code.contains(forbidden)).override_failure_message(where).is_false()


## Holds the list `actor` has, tints it, runs two real frames, and asserts the
## list is the same Array (no reassignment) with the same contents.
func _assert_never_writes(actor: Actor) -> void:
	var ref: Array = actor.stat_modifiers
	var copy := ref.duplicate(true)

	RiderMark.tint(actor, actor.body_color())
	await get_tree().process_frame
	await get_tree().process_frame

	(
		assert_bool(is_same(ref, actor.stat_modifiers))
		. override_failure_message("the list was reassigned")
		. is_true()
	)
	assert_array(actor.stat_modifiers).is_equal(copy)


## What `Actor._update_body_visual` draws for `tint` on a standing body with no
## exhaustion and no flash: the height fill, alpha untouched.
static func _drawn(actor: Actor, tint: Color) -> Color:
	var fill := HeightLayer.fill_multiplier(actor.height_layer)
	return Color(tint.r * fill, tint.g * fill, tint.b * fill, tint.a)


func _actor(entries: Array) -> Actor:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.stat_modifiers = entries
	return actor


static func _entry(type: String) -> Dictionary:
	return {
		"skill": "rider:%s" % type,
		"effect": 0,
		"target": "attr.con",
		"delta": -3.0,
		"until_turn": 3,
	}


func _assert_color(actual: Color, expected: Color) -> void:
	(
		assert_bool(actual.is_equal_approx(expected))
		. override_failure_message("expected %s, got %s" % [expected, actual])
		. is_true()
	)


func _assert_apart(first: Color, second: Color, what: String) -> void:
	var distance := Vector3(first.r - second.r, first.g - second.g, first.b - second.b).length()
	(
		assert_float(distance)
		. override_failure_message("%s: %.3f apart" % [what, distance])
		. is_greater_equal(MIN_DISTANCE)
	)


## `test_blow_rider.gd`'s `_replica_side`, copied: a subtree whose multiplayer
## API holds a client peer that never connects, so a body added under it is a
## replica (`ActorAttributes.is_replica`). No shared extraction here.
func _replica_side() -> Dictionary:
	var root := Node.new()
	root.name = "ReplicaRoot"
	get_tree().root.add_child(root)
	var api := SceneMultiplayer.new()
	var peer := ENetMultiplayerPeer.new()
	assert_int(peer.create_client("127.0.0.1", 9)).is_equal(OK)
	api.multiplayer_peer = peer
	get_tree().set_multiplayer(api, root.get_path())
	return {"root": root, "peer": peer, "api": api}


func _free_replica_side(side: Dictionary) -> void:
	var root: Node = side["root"]
	(side["api"] as SceneMultiplayer).multiplayer_peer = null
	(side["peer"] as ENetMultiplayerPeer).close()
	get_tree().set_multiplayer(null, root.get_path())
	root.free()
