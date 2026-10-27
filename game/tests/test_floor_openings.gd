extends GdUnitTestSuite

# Every door a built floor cuts has to lead somewhere a body can walk, and every
# corridor it draws has to be walkable end to end (#864). The oracle owns the
# graph and audits it on its side (`test_layout_edge_audit.py`); this side
# audits the embedding `FloorBuilder` makes of it, for the mirror's documents
# and, through the shared vectors in `contract/fixtures/floor_openings/`, for
# documents the oracle emitted. A loop edge whose preferred elbow meets a wall
# is skipped, not drawn (A1, A3): it stays in the document with no corridor and
# no door, and the sweeps count it rather than call it an offence.

## Tree edges the builder's placement leaves blocked on deep floors (class C,
## `FloorBuilder._place_beside`), the same set before and after #864. Known and
## unfixed: a fix moves a room, which a stored floor may not do. `floor=F seed=S
## edge=(a,b) code=C`, over the two mirror sweeps, in sweep order; none is on a
## floor the mirror serves in play (it stops at 10). A listed entry that stops
## occurring fails too, so a fix has to empty this list.
const KNOWN_UNFIXED: Array[String] = [
	"floor=52 seed=2 edge=(room:17,room:25) code=path_hits_wall",
	"floor=39 seed=6 edge=(room:4,room:16) code=path_hits_wall",
	"floor=36 seed=8 edge=(room:18,room:23) code=path_hits_wall",
	"floor=47 seed=9 edge=(room:14,room:25) code=path_hits_wall",
	"floor=36 seed=10 edge=(room:5,room:19) code=path_hits_wall",
	"floor=36 seed=10 edge=(room:5,room:20) code=path_hits_wall",
	"floor=36 seed=10 edge=(room:19,room:24) code=path_hits_wall",
	"floor=42 seed=12 edge=(room:11,room:23) code=path_hits_wall",
	"floor=48 seed=991 edge=(room:9,room:25) code=path_hits_wall",
	"floor=64 seed=1367618275 edge=(room:16,room:18) code=path_hits_wall",
	"floor=190 seed=1367618275 edge=(room:4,room:25) code=path_hits_wall",
	"floor=225 seed=1367618275 edge=(room:5,room:24) code=path_hits_wall",
	"floor=250 seed=1367618275 edge=(room:4,room:24) code=path_hits_wall",
	"floor=266 seed=1367618275 edge=(room:15,room:20) code=path_hits_wall",
	"floor=463 seed=1367618275 edge=(room:14,room:25) code=path_hits_wall",
	"floor=492 seed=1367618275 edge=(room:10,room:19) code=path_hits_wall",
	"floor=540 seed=1367618275 edge=(room:9,room:25) code=path_hits_wall",
	"floor=793 seed=1367618275 edge=(room:12,room:20) code=path_hits_wall",
	"floor=901 seed=1367618275 edge=(room:9,room:23) code=path_hits_wall",
	"floor=907 seed=1367618275 edge=(room:5,room:18) code=path_hits_wall",
	"floor=921 seed=1367618275 edge=(room:5,room:17) code=path_hits_wall",
	"floor=921 seed=1367618275 edge=(room:17,room:22) code=path_hits_wall",
	"floor=921 seed=1367618275 edge=(room:17,room:24) code=path_hits_wall",
	"floor=921 seed=1367618275 edge=(room:5,room:25) code=path_hits_wall",
	"floor=947 seed=1367618275 edge=(room:7,room:25) code=path_hits_wall",
	"floor=957 seed=1367618275 edge=(room:9,room:21) code=path_hits_wall",
]

## The mirror sweep over the world every other floor suite builds: floors
## `0..MIRROR_FLOORS - 1` for each of `FloorFixtures.SWEEP_SEEDS`.
const MIRROR_WORLD := "world-1"
const MIRROR_FLOORS := 60
const REPORTED := 5


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_every_edge_audit_vector_reports_exactly_its_offenders() -> void:
	var cases: Array = FloorFixtures.opening_vectors(FloorFixtures.EDGE_AUDIT_FILE).get("cases", [])
	assert_int(cases.size()).override_failure_message("no edge audit vectors").is_greater(0)
	for case: Dictionary in cases:
		(
			assert_array(FloorFixtures.edge_offenders(case["rooms"], case["edges"]))
			. override_failure_message("%s: edge offenders" % case["id"])
			. is_equal(case["offenders"])
		)


## Each document the oracle emitted, embedded: its graph offenders, its opening
## offenders on the builder as it stands, and, where the case names them, the
## loop edges the builder must leave undrawn.
func test_every_embedding_regression_builds_to_exactly_its_offenders() -> void:
	var cases: Array = FloorFixtures.opening_vectors(FloorFixtures.EMBEDDING_REGRESSIONS_FILE).get(
		"cases", []
	)
	assert_int(cases.size()).override_failure_message("no embedding vectors").is_greater(0)
	for case: Dictionary in cases:
		var doc := {"rooms": case["rooms"], "edges": case["edges"]}
		(
			assert_array(FloorFixtures.edge_offenders(FloorFixtures.room_ids_of(doc), doc["edges"]))
			. override_failure_message("%s: edge offenders" % case["id"])
			. is_equal(case["edge_offenders"])
		)
		var built := FloorFixtures.build_floor(self, doc)
		(
			assert_array(FloorFixtures.opening_offenders(built, doc))
			. override_failure_message("%s: opening offenders" % case["id"])
			. is_equal(case["opening_offenders"])
		)
		if case.has("skipped_edges"):
			(
				assert_array(_skipped_loop_edges(built, doc))
				. override_failure_message("%s: skipped loop edges" % case["id"])
				. is_equal(case["skipped_edges"])
			)


func test_no_mirror_floor_over_sixty_floors_and_the_sweep_seeds_opens_a_dead_end() -> void:
	var docs: Array[Dictionary] = []
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
		for floor: int in MIRROR_FLOORS:
			(
				docs
				. append(
					{
						"floor": floor,
						"seed": run_seed,
						"doc": LocalFloorGenerator.build(MIRROR_WORLD, floor, run_seed),
					}
				)
			)
	_assert_sweep("mirror-%s" % MIRROR_WORLD, docs)


func test_no_mirror_floor_of_the_thousand_floor_sweep_opens_a_dead_end() -> void:
	var seed := LocalFloorGenerator.seed_for_world(FloorFixtures.MIRROR_SWEEP_WORLD)
	var docs: Array[Dictionary] = []
	for floor: int in FloorFixtures.MIRROR_SWEEP_FLOORS:
		(
			docs
			. append(
				{
					"floor": floor,
					"seed": seed,
					"doc": LocalFloorGenerator.build(FloorFixtures.MIRROR_SWEEP_WORLD, floor, seed),
				}
			)
		)
	_assert_sweep("mirror-%s" % FloorFixtures.MIRROR_SWEEP_WORLD, docs)


## A2: a stored floor's document is never edited and no room of it moves, so a
## player standing in one stays where they stand; only the drawing of a loop
## corridor a body cannot walk changes. `02_deeper_floor` and the bundled floor
## 1 are the same graph, and its loop edge room:1 -> room:4 turns down into
## room:5's doorless up wall on its preferred elbow. The other elbow would walk,
## and is deliberately not drawn (A3): no door position a stored floor never had.
## The other-only oracle document is the same case; on the neither one no elbow
## walks at all.
func test_a_stored_floor_keeps_its_document_and_rooms_and_skips_an_unroutable_loop_corridor(
) -> void:
	for case: Dictionary in _stored_floor_cases():
		var label: String = case["label"]
		var doc: Dictionary = case["doc"]
		var snapshot := doc.duplicate(true)
		var built := FloorFixtures.build_floor(self, doc)
		assert_dict(doc).override_failure_message("%s: document changed" % label).is_equal(snapshot)
		(
			assert_dict(built["room_centers"])
			. override_failure_message("%s: rooms moved: %s" % [label, built["room_centers"]])
			. is_equal(case["centers"])
		)
		(
			assert_bool(built["floor_rect"] == case["floor_rect"])
			. override_failure_message("%s: floor_rect %s" % [label, built["floor_rect"]])
			. is_true()
		)
		(
			assert_bool(built["floor_rect"] == _rooms_bounds(built["room_rects"]))
			. override_failure_message("%s: a corridor reaches past the rooms' bounds" % label)
			. is_true()
		)
		var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
		for group_name: String in paths:
			var hits := FloorFixtures.path_wall_hits(built, paths[group_name])
			(
				assert_array(hits)
				. override_failure_message("%s: %s walks into %s" % [label, group_name, hits])
				. is_empty()
			)
		(
			assert_array(_skipped_loop_edges(built, doc))
			. override_failure_message("%s: skipped loop edges" % label)
			. is_equal(case["skipped"])
		)
		for edge: Array in case["skipped"]:
			_assert_nothing_drawn(built, String(edge[0]), String(edge[1]), label)
		for edge: Array in case.get("kept", []):
			var group_name := FloorBuilder.corridor_group_name(String(edge[0]), String(edge[1]))
			var group := (built["root"] as Node2D).get_node("Corridors").get_node_or_null(
				group_name
			)
			(
				assert_int(group.get_child_count() if group != null else -1)
				. override_failure_message("%s: %s is not two segment nodes" % [label, group_name])
				. is_equal(2)
			)


## The three stored floors with a loop edge and the two class-B oracle documents
## (one loop edge each, other-only and neither), with their room centres and
## `floor_rect` recorded from the builder before #864 changed which loop
## corridors it draws.
func _stored_floor_cases() -> Array[Dictionary]:
	var deeper_centers := {
		"room:0": Vector2(0.0, 0.0),
		"room:1": Vector2(336.0, 0.0),
		"room:2": Vector2(0.0, 272.0),
		"room:3": Vector2(656.0, 0.0),
		"room:4": Vector2(0.0, 592.0),
		"room:5": Vector2(384.0, 592.0),
	}
	var deeper_rect := Rect2(-176.0, -112.0, 912.0, 864.0)
	var deeper_skipped := [["room:1", "room:4"]]
	var cases: Array[Dictionary] = [
		{
			"label": "02_deeper_floor",
			"doc": FloorFixtures.read_doc(FloorFixtures.floor_fixture_path("02_deeper_floor.json")),
			"centers": deeper_centers,
			"floor_rect": deeper_rect,
			"skipped": deeper_skipped,
		},
		{
			"label": "floor_1",
			"doc": FloorFixtures.read_doc(FloorLoader.LOCAL_FLOOR_PATH % 1),
			"centers": deeper_centers,
			"floor_rect": deeper_rect,
			"skipped": deeper_skipped,
		},
		{
			"label": "05_miniboss_bravest",
			"doc":
			FloorFixtures.read_doc(FloorFixtures.floor_fixture_path("05_miniboss_bravest.json")),
			"centers":
			{
				"room:0": Vector2(0.0, 0.0),
				"room:1": Vector2(272.0, 0.0),
				"room:2": Vector2(0.0, 288.0),
				"room:3": Vector2(592.0, 0.0),
				"room:4": Vector2(-304.0, 0.0),
				"room:5": Vector2(272.0, -272.0),
				"room:6": Vector2(-640.0, 0.0),
				"room:7": Vector2(-640.0, 336.0),
				"room:8": Vector2(-304.0, -336.0),
			},
			"floor_rect": Rect2(-768.0, -432.0, 1504.0, 864.0),
			"skipped": [],
			# Aligned (both centres at y 0): a straight run through room:0 and
			# room:4 on their tree doors, so it walks and stays drawn, as two
			# segment nodes with the second leg zero-length.
			"kept": [["room:1", "room:6"]],
		},
	]
	var recorded := {
		"class_b_other_only_skipped_though_the_other_elbow_is_open":
		{
			"centers":
			{
				"room:0": Vector2(0.0, 0.0),
				"room:1": Vector2(304.0, 0.0),
				"room:2": Vector2(592.0, 0.0),
				"room:3": Vector2(304.0, 288.0),
				"room:4": Vector2(0.0, 272.0),
				"room:5": Vector2(656.0, 288.0),
				"room:6": Vector2(864.0, 0.0),
				"room:7": Vector2(1232.0, 0.0),
				"room:8": Vector2(592.0, -272.0),
			},
			"floor_rect": Rect2(-144.0, -368.0, 1552.0, 768.0),
		},
		"class_b_neither_elbow_walkable":
		{
			"centers":
			{
				"room:0": Vector2(0.0, 0.0),
				"room:1": Vector2(384.0, 0.0),
				"room:2": Vector2(0.0, 272.0),
				"room:3": Vector2(-384.0, 0.0),
				"room:4": Vector2(272.0, 272.0),
				"room:5": Vector2(848.0, 0.0),
				"room:6": Vector2(0.0, 592.0),
				"room:7": Vector2(-272.0, 272.0),
				"room:8": Vector2(384.0, -304.0),
			},
			"floor_rect": Rect2(-576.0, -432.0, 1600.0, 1168.0),
		},
	}
	var vectors: Array = (
		FloorFixtures.opening_vectors(FloorFixtures.EMBEDDING_REGRESSIONS_FILE).get("cases", [])
	)
	for vector: Dictionary in vectors:
		if not recorded.has(vector["id"]):
			continue
		var pinned: Dictionary = recorded[vector["id"]]
		(
			cases
			. append(
				{
					"label": vector["id"],
					"doc": {"rooms": vector["rooms"], "edges": vector["edges"]},
					"centers": pinned["centers"],
					"floor_rect": pinned["floor_rect"],
					"skipped": vector["skipped_edges"],
				}
			)
		)
	assert_int(cases.size()).override_failure_message("a vector case is missing").is_equal(5)
	return cases


## Builds every document of a sweep, one at a time and freed straight after, and
## holds the lot to the graph audit and the opening audit. Prints one
## `OPENINGS_SWEEP` and one `OPENINGS_CLASSIFY` line, the counts the PR quotes.
func _assert_sweep(label: String, docs: Array[Dictionary]) -> void:
	var offenders: Array[String] = []
	var graph_offenders: Array[String] = []
	var entries: Array[Dictionary] = []
	for item: Dictionary in docs:
		var doc: Dictionary = item["doc"]
		var where := "floor=%d seed=%d" % [item["floor"], item["seed"]]
		for line: String in FloorFixtures.edge_offenders(
			FloorFixtures.room_ids_of(doc), doc["edges"]
		):
			graph_offenders.append("game %s %s" % [where, line])
		var built := FloorBuilder.build(doc)
		for line: String in FloorFixtures.opening_offenders(built, doc):
			offenders.append("%s %s" % [where, line])
		entries.append_array(FloorFixtures.classify_loop_edges(built, doc))
		(built["root"] as Node).free()
	var tally := FloorFixtures.tally_classes(entries)
	print(
		(
			"OPENINGS_SWEEP %s floors=%d loop_edges=%d drawn=%d skipped=%d offenders=%d"
			% [
				label,
				docs.size(),
				entries.size(),
				tally["routed"],
				tally["skipped"],
				offenders.size()
			]
		)
	)
	print(
		(
			"OPENINGS_CLASSIFY %s preferred=%d other_only=%d neither=%d late_door=%d routed=%d"
			% [
				label,
				tally[FloorFixtures.ELBOW_PREFERRED],
				tally[FloorFixtures.ELBOW_OTHER_ONLY],
				tally[FloorFixtures.ELBOW_NEITHER],
				tally["late_door"],
				tally["routed"],
			]
		)
	)
	(
		assert_array(graph_offenders)
		. override_failure_message("%s graph offenders:\n%s" % [label, "\n".join(graph_offenders)])
		. is_empty()
	)
	var unknown: Array[String] = []
	var seen: Dictionary = {}
	for line: String in offenders:
		var key := _known_key(line)
		seen[key] = true
		if not KNOWN_UNFIXED.has(key):
			unknown.append("game %s" % line)
	(
		assert_array(unknown)
		. override_failure_message(
			(
				"%s: %d opening offenders; first: %s"
				% [label, unknown.size(), "\n".join(unknown.slice(0, REPORTED))]
			)
		)
		. is_empty()
	)
	var stale: Array[String] = []
	for key: String in KNOWN_UNFIXED:
		if key.begins_with("floor=") and _sweeps(label, key) and not seen.has(key):
			stale.append(key)
	assert_array(stale).override_failure_message("fixed, unlist: %s" % [stale]).is_empty()


## An offender line as `KNOWN_UNFIXED` lists it: `floor=F seed=S edge=(a,b) code=C`.
static func _known_key(line: String) -> String:
	return "%s code=%s" % [line.get_slice(" rooms=", 0), line.get_slice(" code=", 1)]


## Whether `key` belongs to the sweep `label` built: its seed is one of its seeds.
func _sweeps(label: String, key: String) -> bool:
	var seed := int(key.get_slice("seed=", 1).get_slice(" ", 0))
	if label == "mirror-%s" % MIRROR_WORLD:
		return FloorFixtures.SWEEP_SEEDS.has(seed)
	return seed == LocalFloorGenerator.seed_for_world(FloorFixtures.MIRROR_SWEEP_WORLD)


## The loop edges of `doc` (index `rooms - 1` and up), as listed, that the
## builder drew no corridor for.
static func _skipped_loop_edges(built: Dictionary, doc: Dictionary) -> Array:
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	var edges: Array = doc["edges"]
	var skipped: Array = []
	for index in range(maxi(0, (doc["rooms"] as Array).size() - 1), edges.size()):
		var edge: Array = edges[index]
		if not paths.has(FloorBuilder.corridor_group_name(String(edge[0]), String(edge[1]))):
			skipped.append([String(edge[0]), String(edge[1])])
	return skipped


func _assert_nothing_drawn(built: Dictionary, a: String, b: String, label: String) -> void:
	var group_name := FloorBuilder.corridor_group_name(a, b)
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	var drawn := {
		"corridor group": corridors.get_node_or_null(group_name) != null,
		"corridor path": (built[FloorBuilder.PATHS_KEY] as Dictionary).has(group_name),
		"door gap": (built["door_gaps"] as Dictionary).has(group_name),
		"door side": (built[FloorBuilder.DOOR_SIDES_KEY] as Dictionary).has(group_name),
	}
	for what: String in drawn:
		(
			assert_bool(drawn[what])
			. override_failure_message("%s: %s -> %s still has a %s" % [label, a, b, what])
			. is_false()
		)


static func _rooms_bounds(rects: Dictionary) -> Rect2:
	var bounds := Rect2()
	var first := true
	for room_id: String in rects:
		bounds = rects[room_id] if first else bounds.merge(rects[room_id])
		first = false
	return bounds
