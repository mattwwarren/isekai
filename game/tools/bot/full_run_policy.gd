class_name FullRunPolicy
extends RefCounted

## The full-run bot's pure policy: which rooms a floor walk visits, the room
## route between two of them, the step toward a point, which floor events the bot
## can meet, which offered choice the bot takes, and how it defends when asked to.
## Stateless and static, and
## unit-tested directly by `test_full_run_bot.gd`. Moved out of
## `FullRunBot` (#813), which sat near gdlint's `max-file-lines` ceiling; the bot
## that drives a body along these answers stays there.


## The room path is a pure graph walk over the edges the builder drew a
## corridor for (`corridor_paths`, `FloorBuilder.PATHS_KEY`): loop edges the
## builder skipped are not edges (#864), since their corridor would walk into a
## wall. It first uses the edges whose centers the builder placed in a straight
## line; the rest are kept as a fallback for hand-authored documents whose
## embedding does not expose that invariant. This means generated floors provide
## enough information to play without hard-coding their room count or layout.
## `corridor_paths` is required, not defaulted, so a caller cannot route over
## every document edge by passing nothing.
static func room_route(
	floor_doc: Dictionary,
	room_centers: Dictionary,
	start_id: String,
	goal_id: String,
	corridor_paths: Dictionary
) -> Array[String]:
	if start_id.is_empty() or goal_id.is_empty() or not room_centers.has(start_id):
		return []
	if not room_centers.has(goal_id):
		return []
	if start_id == goal_id:
		return [start_id]
	var aligned := _room_adjacency(floor_doc, room_centers, corridor_paths, true)
	var route := _bfs(aligned, start_id, goal_id)
	if not route.is_empty():
		return route
	return _bfs(_room_adjacency(floor_doc, room_centers, corridor_paths, false), start_id, goal_id)


## The document's edges, in document order, that the builder drew a corridor
## for: those whose `FloorBuilder.corridor_group_name` is a key of
## `corridor_paths`. A loop edge whose preferred elbow meets a wall has none.
static func routed_edges(floor_doc: Dictionary, corridor_paths: Dictionary) -> Array:
	var routed: Array = []
	for edge: Array in floor_doc.get("edges", []):
		if edge.size() < 2:
			continue
		if corridor_paths.has(FloorBuilder.corridor_group_name(String(edge[0]), String(edge[1]))):
			routed.append(edge)
	return routed


## The room one hop from the checkpoint toward the entry, else any room that
## shares a drawn corridor with it.
static func checkpoint_neighbour(
	floor_doc: Dictionary,
	room_centers: Dictionary,
	checkpoint_room: String,
	entry_room: String,
	corridor_paths: Dictionary
) -> String:
	var route := room_route(floor_doc, room_centers, checkpoint_room, entry_room, corridor_paths)
	if route.size() >= 2:
		return route[1]
	for edge: Array in routed_edges(floor_doc, corridor_paths):
		if String(edge[0]) == checkpoint_room:
			return String(edge[1])
		if String(edge[1]) == checkpoint_room:
			return String(edge[0])
	return ""


## The board step that closes `delta`: one axis at a time, or a diagonal on a tie.
static func step_direction(delta: Vector2, align_px: float) -> Vector2:
	var direction := Vector2.ZERO
	if absf(delta.x) > align_px and absf(delta.y) > align_px:
		# Align the smaller offset first. A body that was stopped at a doorway
		# can be slightly off the corridor's centerline; taking the long axis
		# first would drive into the wall and wait forever.
		if absf(delta.x) < absf(delta.y):
			direction.x = signf(delta.x)
		else:
			direction.y = signf(delta.y)
	elif absf(delta.x) > absf(delta.y) + FullRunBot.AXIS_TIE_PX:
		direction.x = signf(delta.x)
	elif absf(delta.y) > absf(delta.x) + FullRunBot.AXIS_TIE_PX:
		direction.y = signf(delta.y)
	else:
		# A diagonal is only used for a genuine tie. The graph's tree edges are
		# axis-aligned, so this is mostly a deterministic fallback for a custom
		# document or a body that was pushed off a corridor by combat.
		direction = delta.normalized()
	return direction


## The policy visits the entry, every other room in document order, then the
## stairs room last. Walking every room is intentionally a little wasteful: it
## verifies that a generated floor's graph, corridors, spawns, events and ending
## are all reachable without embedding a second list of expected rooms in CI.
##
## Keyed on `stairs_room` rather than the boss, which only a boss floor has
## (D-CADENCE) — the stairs are on every floor, and they are the ending the walk
## is actually checking is reachable.
static func run_room_ids(floor_doc: Dictionary) -> Array[String]:
	var entry_id := ""
	var stairs_id := String(floor_doc.get("stairs_room", ""))
	var ordinary: Array[String] = []
	for room: Dictionary in floor_doc.get("rooms", []):
		var room_id := String(room.get("id", ""))
		if room_id.is_empty():
			continue
		if String(room.get("kind", "")) == FloorState.ENTRY_ROOM_KIND:
			entry_id = room_id
		elif room_id != stairs_id:
			ordinary.append(room_id)
	var result: Array[String] = []
	if not entry_id.is_empty():
		result.append(entry_id)
	result.append_array(ordinary)
	if not stairs_id.is_empty() and not result.has(stairs_id):
		result.append(stairs_id)
	return result


## The floor document's events the game presents: the ones
## `RunEventTrigger.is_presented` accepts, in document order (#1176). A stored
## floor may still name a retired shop, firepit or social event, which has no
## trigger, so the bot must not walk to it or wait on it.
static func presented_events(floor_doc: Dictionary) -> Array[Dictionary]:
	var presented: Array[Dictionary] = []
	for event: Dictionary in floor_doc.get("events", []):
		if RunEventTrigger.is_presented(event):
			presented.append(event)
	return presented


## Select the strength branch when it is actually legal, otherwise take the
## first affordable option. Only a shop choice is priced, and a shop no longer
## reaches the bot (#1176), so the affordability check is a guard that keeps a
## priced choice from deadlocking the bot.
static func preferred_choice(choices: Array, points: int, embers: int) -> String:
	# RFC 0015 B6: the bot never opens an entry (evolve or fuse). Its own escape for
	# an entry-only menu is the canned fallback, in `FullRunBot`.
	var fallback := ""
	for choice: Dictionary in choices:
		if LevelUpEntries.is_entry(choice):
			continue
		var id := String(choice.get("id", ""))
		if fallback.is_empty():
			fallback = id
		var affordable := (
			points >= int(choice.get("cost_points", 0))
			and embers >= int(choice.get("cost_embers", 0))
		)
		if affordable and String(choice.get("category", "")) == RunUpgrades.STRENGTH_CATEGORY:
			return id
	for choice: Dictionary in choices:
		if LevelUpEntries.is_entry(choice):
			continue
		var affordable := (
			points >= int(choice.get("cost_points", 0))
			and embers >= int(choice.get("cost_embers", 0))
		)
		if affordable:
			return String(choice.get("id", ""))
	return fallback


static func _room_adjacency(
	floor_doc: Dictionary, centers: Dictionary, corridor_paths: Dictionary, aligned_only: bool
) -> Dictionary:
	var adjacency: Dictionary = {}
	for room: Dictionary in floor_doc.get("rooms", []):
		adjacency[String(room.get("id", ""))] = []
	for edge: Array in routed_edges(floor_doc, corridor_paths):
		var left := String(edge[0])
		var right := String(edge[1])
		if not centers.has(left) or not centers.has(right):
			continue
		if aligned_only:
			var left_center: Vector2 = centers[left]
			var right_center: Vector2 = centers[right]
			if not (
				is_equal_approx(left_center.x, right_center.x)
				or is_equal_approx(left_center.y, right_center.y)
			):
				continue
		(adjacency[left] as Array).append(right)
		(adjacency[right] as Array).append(left)
	return adjacency


static func _bfs(adjacency: Dictionary, start_id: String, goal_id: String) -> Array[String]:
	if not adjacency.has(start_id) or not adjacency.has(goal_id):
		return []
	var queue: Array[String] = [start_id]
	var previous: Dictionary = {start_id: ""}
	var head := 0
	while head < queue.size():
		var current := queue[head]
		head += 1
		if current == goal_id:
			break
		for next: String in adjacency.get(current, []):
			if previous.has(next):
				continue
			previous[next] = current
			queue.append(next)
	if not previous.has(goal_id):
		return []
	var result: Array[String] = []
	var cursor := goal_id
	while not cursor.is_empty():
		result.push_front(cursor)
		cursor = String(previous[cursor])
	return result


## The opt-in defence's choice for one decision (#1282): the verb to press, or "" to
## leave the decision to the ordinary fight. An opening is struck first. Otherwise a tell
## is answered with dodge and block by turns, dodge first, falling to the other when one
## is not usable, and never on two decisions running, so the fight still moves on.
## `memory` is the caller's, `{answered, next}`, empty at the start; it is updated here.
## No clock and no RNG, so the same battle gives the same choices (D-WALL).
static func defence_verb(
	memory: Dictionary, opening: bool, tell: bool, can_dodge: bool, can_block: bool
) -> String:
	var answered: bool = memory.get("answered", false)
	memory["answered"] = false
	if opening:
		return VerbParams.STRIKE
	if answered or not tell:
		return ""
	var usable := {VerbParams.DODGE: can_dodge, VerbParams.BLOCK: can_block}
	var other := {VerbParams.DODGE: VerbParams.BLOCK, VerbParams.BLOCK: VerbParams.DODGE}
	var turn: String = memory.get("next", VerbParams.DODGE)
	for verb: String in [turn, other[turn]]:
		if usable[verb]:
			memory["answered"] = true
			memory["next"] = other[verb]
			return verb
	return ""


## One `FULL_RUN_VERB` stdout line for a verb event, with the player's bars as
## they read right after it (#865). Tooling only: it carries the mana and
## exhaustion and body trajectory the `event:` line leaves out, so a playtest can
## read what a fight cost. `vitals` is `hp_pct`, `mana`, `mana_pct`, `exhaustion`,
## `body` and `body_pct`, read off the live body by the caller; this stays a pure
## formatter. The body columns are appended, and so is `skills_fired`, the count
## of skills the event lists as fired (pre-gate, the count the oracle credits),
## so the old line is a prefix of it.
static func verb_log_line(frame: int, event: Dictionary, vitals: Dictionary) -> String:
	var target: Variant = event.get("target")
	return (
		(
			"FULL_RUN_VERB frame=%d actor=%s verb=%s outcome=%s target=%s"
			% [
				frame,
				str(event.get("actor", "")),
				str(event.get("verb", "")),
				str(event.get("outcome", "")),
				"none" if target == null else str(target),
			]
		)
		+ (
			" hp_pct=%.1f mana=%.1f mana_pct=%.1f exhaustion=%.1f body=%.1f body_pct=%.1f"
			% [
				float(vitals.get("hp_pct", 0.0)),
				float(vitals.get("mana", 0.0)),
				float(vitals.get("mana_pct", 0.0)),
				float(vitals.get("exhaustion", 0.0)),
				float(vitals.get("body", 0.0)),
				float(vitals.get("body_pct", 0.0)),
			]
		)
		+ (
			" skills_fired=%d"
			% (event.get(ContractVocabulary.EVENT_SKILLS_FIRED_FIELD, []) as Array).size()
		)
	)
