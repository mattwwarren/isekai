extends GdUnitTestSuite

## A ranked body tells itself apart before the fight (RFC 0021 B4): by drawn size and by
## one word at its corner. Size is drawn only, so collision, reach and the walk through a door
## are the same for every rank. `test_rank_spawns.gd` covers the fields themselves,
## `test_observe_weakness.gd` the spend words, `test_plain_words.gd` the wording.

const RankLook := preload("res://ui/rank_look.gd")
const POINTS_FIXTURE := "20_point_pool_full.json"
const BOSS_FIXTURE := "09_hostile_attributes_and_resist.json"
const MINIBOSS_FIXTURE := "05_miniboss_bravest.json"
const HEAVY_ID := "enemy:room:1:0:0"
const UNIQUE_ID := "enemy:room:3:1:0"
const UNRANKED_ID := "enemy:room:3:2:0"
## The fixture's unique entry, which a case re-ranks.
const UNIQUE_ENTRY := 1
const BODY_PX := 24.0
## Rank -> how many times the plain body it is drawn. Restated, so a retune is seen.
const SCALES := {"": 1.0, "grunt": 1.0, "heavy": 1.25, "rare": 1.5, "unique": 1.5}
const WORDS := {"": "", "grunt": "", "heavy": "Heavy", "rare": "Rare", "unique": "Unique"}
const FOUR_LEAVES := [["room:1", 6, 6], ["room:2", 6, 6], ["room:3", 6, 6], ["room:4", 6, 6]]
const WALK_STEP_PX := 4.0
const BARS := ["BodyBar", "HpBar", "WillBar", "ManaBar", "TelegraphBar"]

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	HitStop.reset()
	DamageNumbers.clear()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


# --- The word -------------------------------------------------------------------


func test_a_built_floor_names_its_ranked_bodies_and_no_other() -> void:
	_arena.build_floor(FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(POINTS_FIXTURE)))
	_assert_word(_spawned(HEAVY_ID), "Heavy")
	_assert_word(_spawned(UNIQUE_ID), "Unique")
	_assert_word(_spawned(UNRANKED_ID), "")


func test_a_built_rare_is_named_and_drawn_larger() -> void:
	var doc := FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(POINTS_FIXTURE))
	doc["spawns"][UNIQUE_ENTRY]["rank"] = "rare"
	doc["spawns"][UNIQUE_ENTRY].erase("name")
	_arena.build_floor(doc)
	var rare := _spawned(UNIQUE_ID)
	_assert_word(rare, "Rare")
	assert_vector(_drawn_scale(rare)).is_equal(Vector2.ONE * 1.5)


func test_a_boss_carries_no_rank_word_and_keeps_its_size() -> void:
	_arena.build_floor(FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(BOSS_FIXTURE)))
	var boss := _spawned(FloorSpawner.BOSS_ACTOR_ID)
	_assert_word(boss, "")
	assert_vector(_drawn_scale(boss)).is_equal(Vector2.ONE)
	assert_float(RankLook.half_extent_of(boss)).is_equal(FloorSpawner.BOSS_BODY_PX * 0.5)


func test_a_bravest_carries_no_rank_word_and_keeps_its_size() -> void:
	var doc := FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(MINIBOSS_FIXTURE))
	_arena.build_floor(doc)
	var bravest := _spawned(FloorSpawner.miniboss_actor_id(str(doc["events"][0]["id"])))
	_assert_word(bravest, "")
	assert_vector(_drawn_scale(bravest)).is_equal(Vector2.ONE)


func test_each_rank_has_its_word() -> void:
	for rank: String in WORDS:
		_assert_word(_ranked(rank), WORDS[rank])


## Off the lower right corner: clear of the drawn body, of its bars and of the big blow's
## diamond, whose edges are the lines |x| + |y| = radius.
func test_the_word_clears_the_body_the_bars_and_the_diamond() -> void:
	for rank: String in ["heavy", "rare", "unique"]:
		var body := _ranked(rank)
		body.big_blow_tell = true
		var word := _label(body).get_rect()
		var half := RankLook.half_extent_of(body)
		assert_float(word.size.x).is_greater(0.0)
		(
			assert_bool(word.intersects(Rect2(-Vector2.ONE * half, Vector2.ONE * half * 2.0)))
			. is_false()
		)
		for bar: String in BARS:
			assert_bool(word.intersects((body.get_node(bar) as Control).get_rect())).is_false()
		var radius: float = -_preview(body).big_blow_points()[0].y
		var stroke := WindupPreview.BIG_BLOW_WIDTH_PX * 0.5 * sqrt(2.0)
		assert_float(word.position.x + word.position.y).is_greater(radius + stroke)


## Bodies of one encounter spawn a tile apart around the strongest, in this order. The word
## meets none of the first four with their bars, so it cannot seem to name one of them.
func test_the_word_clears_the_bodies_an_encounter_stands_beside_it() -> void:
	for rank: String in ["heavy", "rare", "unique"]:
		var body := _ranked(rank)
		var word := _label(body).get_rect()
		var plain := _ranked("grunt")
		var taken := Rect2(-Vector2.ONE * BODY_PX * 0.5, Vector2.ONE * BODY_PX)
		for bar: String in BARS:
			taken = taken.merge((plain.get_node(bar) as Control).get_rect())
		for index: int in 4:
			var offset: Vector2 = FloorSpawner.ENTRY_SPAWN_OFFSETS[index]
			(
				assert_bool(word.intersects(Rect2(taken.position + offset, taken.size)))
				. override_failure_message("%s's word meets the body at %s" % [rank, offset])
				. is_false()
			)


## A player countered from further below has its own word float across the rank word, which
## gives way for that long. The body's own clash word rises off its centre and never does.
func test_the_word_gives_way_to_a_blows_word_that_crosses_it() -> void:
	DamageNumbers.clear()
	var body := _ranked("unique")
	var word := _label(body)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:below")
	player.global_position = body.global_position + Vector2(0.0, 79.0)

	_float_word(body, 1)
	await get_tree().process_frame
	await get_tree().process_frame
	assert_bool(word.visible).override_failure_message("its own reaction").is_true()

	_float_word(player, 2)
	await get_tree().process_frame
	await get_tree().process_frame
	assert_bool(word.visible).override_failure_message("the striker's rung").is_false()

	DamageNumbers.clear()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_bool(word.visible).override_failure_message("once it is gone").is_true()


## The word is watched on top of what every body does each frame, not in place of it.
func test_a_ranked_body_still_updates_its_bars() -> void:
	var body := _ranked("rare")
	body.will = body.will_max * 0.5
	await get_tree().process_frame
	await get_tree().process_frame
	var bar := body.get_node("WillBar") as ProgressBar
	assert_float(bar.value / bar.max_value).is_equal_approx(0.5, 0.01)


## A grunt has no word to bring back.
func test_a_grunts_empty_word_stays_hidden() -> void:
	var grunt := _ranked("grunt")
	await get_tree().process_frame
	await get_tree().process_frame
	assert_bool(_label(grunt).visible).is_false()


## A recycled label keeps the width of the longest thing it said; only its text counts.
func test_a_short_word_on_a_wide_label_does_not_move_the_rank_word() -> void:
	DamageNumbers.clear()
	var body := _ranked("rare")
	var word := _label(body)
	_float_word(body, 0)
	var floating: Label = DamageNumbers.live_labels()[0]
	floating.text = "1"
	floating.global_position = word.global_position - Vector2(20.0, 0.0)
	floating.size = Vector2(200.0, 23.0)
	assert_bool(RankLook.is_crossed(word)).is_false()
	DamageNumbers.clear()


# --- The size -------------------------------------------------------------------


func test_a_rank_scales_the_drawn_body() -> void:
	for rank: String in SCALES:
		var body := _ranked(rank)
		assert_vector(_drawn_scale(body)).override_failure_message("rank '%s'" % rank).is_equal(
			Vector2.ONE * float(SCALES[rank])
		)
		assert_float(RankLook.half_extent_of(body)).is_equal(BODY_PX * 0.5 * float(SCALES[rank]))


## A player and an NPC have no rank, and the same marks are drawn around them.
func test_a_body_that_is_no_hostile_is_drawn_at_its_own_size() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:plain")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:plain", Vector2(0.0, -80.0))
	)
	for body: Actor in [player, npc]:
		assert_float(RankLook.half_extent_of(body)).is_equal(body.half_extent())


func test_the_rank_size_composes_with_the_squash_and_the_height_layer() -> void:
	for rank: String in SCALES:
		for layer: int in [HeightLayer.GROUND, HeightLayer.CROUCHED, HeightLayer.AIRBORNE]:
			var body := _ranked(rank)
			body.state = EnemySquare.State.TELEGRAPH
			body.height_layer = layer
			body._update_body_visual()
			var expected := (
				body.feedback_params.windup_squash_scale
				* HeightLayer.scale(layer)
				* float(SCALES[rank])
			)
			assert_vector(body.squash_scale()).is_not_equal(Vector2.ONE)
			assert_vector(_drawn_scale(body)).is_equal_approx(expected, Vector2.ONE * 0.001)


func test_a_rank_moves_no_collision_and_no_reach() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:near")
	player.global_position = Vector2(100.0, 0.0)
	var plain := _ranked("")
	for rank: String in SCALES:
		var body := _ranked(rank)
		var box := (body.get_node("CollisionShape2D") as CollisionShape2D).shape
		assert_vector((box as RectangleShape2D).size).is_equal(Vector2.ONE * BODY_PX)
		assert_float(body.half_extent()).is_equal(BODY_PX * 0.5)
		assert_float(body.edge_distance_to(player)).is_equal(plain.edge_distance_to(player))
		assert_float(_preview(body).preview_radius_px()).is_equal(
			_preview(plain).preview_radius_px()
		)


# --- What is drawn around the body follows its drawn size -------------------------


## Mid-squash the outline sits a little off the body's centre, whatever its rank. A rank
## scales that with everything else and adds nothing of its own.
func test_the_windup_outline_traces_the_scaled_body() -> void:
	var plain_offset := Vector2.INF
	for rank: String in SCALES:
		var body := _ranked(rank)
		body.state = EnemySquare.State.TELEGRAPH
		body._update_body_visual()
		var outline := body.windup_outline_rect()
		var expected := _drawn_scale(body) * BODY_PX
		assert_vector(outline.size).is_equal_approx(expected, Vector2.ONE * 0.001)
		var offset := outline.get_center() - body.global_position
		if not plain_offset.is_finite():
			plain_offset = offset
		assert_vector(offset).is_equal_approx(
			plain_offset * float(SCALES[rank]), Vector2.ONE * 0.001
		)
		body.state = EnemySquare.State.IDLE
		body._update_body_visual()
		assert_vector(body.windup_outline_rect().get_center()).is_equal_approx(
			body.global_position, Vector2.ONE * 0.001
		)


func test_the_big_blow_diamond_encloses_the_drawn_body() -> void:
	for rank: String in SCALES:
		var body := _ranked(rank)
		assert_array(_preview(body).big_blow_points()).is_empty()
		body.big_blow_tell = true
		var top: Vector2 = _preview(body).big_blow_points()[0]
		# A square's corner touches a diamond of twice its half extent.
		assert_float(-top.y).is_equal_approx(BODY_PX * float(SCALES[rank]), 0.001)


func test_the_target_ring_stands_outside_the_drawn_body() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:aim")
	var marker := player.get_node(StrikeTargetMarker.NODE_NAME) as StrikeTargetMarker
	assert_float(marker.ring_radius_px()).is_equal(0.0)
	for rank: String in SCALES:
		var body := _ranked(rank)
		TestSupport.place_at_edge_gap(body, player, 10.0)
		assert_object(marker.current_target()).is_same(body)
		assert_float(marker.ring_radius_px()).is_equal(
			BODY_PX * 0.5 * float(SCALES[rank]) + StrikeTargetMarker.RING_PADDING_PX
		)
		body.free()


func test_the_dodge_afterimage_is_the_drawn_size() -> void:
	for rank: String in SCALES:
		var body := _ranked(rank)
		body.verb_telegraph_component._spawn_afterimage()
		var images := body.verb_telegraph_component.get_children().filter(
			func(node: Node) -> bool: return node is DodgeAfterimage
		)
		assert_array(images).has_size(1)
		assert_vector((images[0] as DodgeAfterimage).body_size).is_equal(
			Vector2.ONE * BODY_PX * float(SCALES[rank])
		)


func test_the_mist_is_the_drawn_size() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	for rank: String in SCALES:
		var body := _ranked(rank)
		body.hp = 0.0
		body.dissolves_to_mist = true
		body.hit_feedback_component._process(0.0)
		var mist := body.hit_feedback_component.active_mist()
		assert_object(mist).is_not_null()
		assert_float(mist.half_extent_px).is_equal(BODY_PX * 0.5 * float(SCALES[rank]))


# --- The name -------------------------------------------------------------------


func test_the_target_line_calls_a_unique_by_its_name() -> void:
	_arena.build_floor(FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(POINTS_FIXTURE)))
	assert_str(StrikeAim.display_name(_spawned(UNIQUE_ID))).is_equal("Harrow of the Ninth Kennel")
	assert_str(StrikeAim.display_name(_spawned(HEAVY_ID))).is_equal(
		VerbTelegraphComponent.archetype_display_name("pikeman")
	)


# --- The walk --------------------------------------------------------------------


## The size is the spawned rare's own collision box, so a rank that grew it would meet a
## door here.
func test_a_rare_passes_every_door_and_corridor_of_every_floor_we_build() -> void:
	var body_px := _ranked("rare").half_extent() * 2.0
	assert_float(body_px).is_equal(FloorBuilder.WALK_BOX_PX)
	var blocked: Array[String] = []
	var walked := 0
	for entry: Dictionary in FloorFixtures.walkable_cases():
		var built := FloorBuilder.build(entry["doc"])
		var edges: Array = entry["doc"]["edges"]
		var centers: Dictionary = built["room_centers"]
		for index in mini(edges.size(), (entry["doc"]["rooms"] as Array).size() - 1):
			var from: Vector2 = centers[String(edges[index][0])]
			var to: Vector2 = centers[String(edges[index][1])]
			walked += 1
			if not FloorFixtures.wall_rects_crossed(built["root"], from, to, body_px).is_empty():
				blocked.append("%s: %s" % [entry["label"], edges[index]])
		var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
		for group_name: String in paths:
			if not FloorFixtures.path_wall_hits(built, paths[group_name]).is_empty():
				blocked.append("%s: %s" % [entry["label"], group_name])
		(built["root"] as Node2D).free()
	assert_int(walked).is_greater(0)
	assert_array(blocked).override_failure_message("\n".join(blocked)).is_empty()


func test_a_rare_walks_the_shortest_corridors_through_physics() -> void:
	var built := FloorFixtures.build_floor(self, FloorFixtures.make_hub_doc(FOUR_LEAVES))
	add_child(built["root"])
	var rare: EnemySquare = auto_free(TestSupport.make_enemy("enemy:walker"))
	rare.rank = "rare"
	add_child(rare)
	rare.set_physics_process(false)
	await get_tree().physics_frame
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	assert_dict(paths).has_size(FOUR_LEAVES.size())
	for group_name: String in paths:
		var path: PackedVector2Array = paths[group_name]
		rare.global_position = path[0]
		for index in range(1, path.size()):
			while not rare.global_position.is_equal_approx(path[index]):
				var step := rare.global_position.move_toward(path[index], WALK_STEP_PX)
				var hit := rare.move_and_collide(step - rare.global_position)
				if hit != null:
					break
		(
			assert_vector(rare.global_position)
			. override_failure_message("%s stopped the rare" % group_name)
			. is_equal_approx(path[path.size() - 1], Vector2.ONE * 0.1)
		)


## A hostile of `rank`, ranked before it enters the tree as the spawner does it.
func _ranked(rank: String) -> EnemySquare:
	var body: EnemySquare = auto_free(TestSupport.make_enemy("enemy:%s" % rank))
	body.rank = rank
	_arena.actors.add_child(body, true)
	body.set_physics_process(false)
	return body


func _spawned(actor_id: String) -> EnemySquare:
	var body := _arena.actor_for_id(actor_id) as EnemySquare
	assert_object(body).override_failure_message("no body %s" % actor_id).is_not_null()
	return body


func _assert_word(body: EnemySquare, word: String) -> void:
	var label := _label(body)
	assert_str(label.text).is_equal(word)
	assert_bool(label.visible).is_equal(not word.is_empty())


func _label(body: EnemySquare) -> Label:
	return body.get_node("RankLabel") as Label


func _preview(body: EnemySquare) -> WindupPreview:
	return body.get_node("WindupPreview") as WindupPreview


func _drawn_scale(body: EnemySquare) -> Vector2:
	body._update_body_visual()
	return (body.get_node("VisualOffset/Body") as ColorRect).scale


## A clash word over `body`, `row` rows up, as `HitFeedbackComponent` raises one.
func _float_word(body: Actor, row: int) -> void:
	var params := body.feedback_params
	DamageNumbers.request_text(body, "Backlash", params.clash_word_color, 900, row)
