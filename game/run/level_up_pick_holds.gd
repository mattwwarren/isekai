class_name LevelUpPickHolds
extends RefCounted

## Who an owed level-up pick holds, and when (#672, D-ORDER): whether the world
## waits on a pick (`holds_world`), and the once-a-frame pass that sets and
## releases each body's pick hold on the turn clock (`_poll_pick_holds`).
## Stateless and static, like `SocialResolution`. Moved out of `RunLevelUp`
## (#813), which sat near gdlint's `max-file-lines` ceiling; every piece of state
## it reads — the owed picks, the presented-menu markers, the live bodies — stays
## on `level_up`, the arena's `RunLevelUp`, and the hold machinery itself on
## `TurnBasedCombat`.


## Whether any body that is up owes a pick: where `holds_world` starts (R11). A
## dead, game-over, downed or rite-pending body's pick holds nothing. Called per
## square per frame, so nothing owed costs one dictionary check.
static func any_pending(level_up: RunLevelUp) -> bool:
	var arena := level_up._arena()
	if arena == null or arena.run_state == null or arena.run_state.level_ups_pending.is_empty():
		return false
	for player in level_up._live_players(arena):
		if level_up.has_pending(player) and _is_up(level_up, player):
			return true
	return false


## Whether an owed pick holds the world: `any_pending`, while no body that is up
## and shares the run is free to act, owing nothing (#672). A body that owes a
## pick never holds the others. An idle-protected body owing nothing is free.
static func holds_world(level_up: RunLevelUp) -> bool:
	if not any_pending(level_up):
		return false
	var arena := level_up._arena()
	for player in level_up._live_players(arena):
		if (
			_is_up(level_up, player)
			and not level_up.has_pending(player)
			and _shares_the_run(arena, player)
		):
			return false
	return true


## Able to answer a menu right now. A downed body (R16) or one still choosing its
## origin (R21) keeps its owed pick, but is never timed out of it and holds
## nothing while it cannot act.
static func _is_up(level_up: RunLevelUp, player: PlayerActor) -> bool:
	return not player.is_downed and not level_up._run_state()._origin_pending_for(player)


## The pick holds (#672, D-ORDER), once an authority frame: a body that owes a
## pick, may hold, and has company is held from the frame its menu is up; any
## other recorded hold is released, so a hold never outlives what set it. The
## menu and `enabled` are read only to set a hold, so a re-rendering menu cannot
## flap it. A leaving body is skipped: its hold drops when it frees, as an
## undecided protection does. Then the markers of bodies owing nothing are swept.
static func _poll_pick_holds(level_up: RunLevelUp) -> void:
	var arena := level_up._arena()
	var turns := arena.turn_controller
	if turns == null or not arena.is_multiplayer_authority():
		return
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var player := child as PlayerActor
		if not (
			level_up.has_pending(player)
			and _may_hold(level_up, arena, player)
			and _has_company(level_up, arena, player)
		):
			turns._release_pick_hold(player, TurnIdleBound.REASON_HOLD_ENDED)
		elif turns.enabled and level_up._menu_is_up(player):
			turns._hold_for_pick(player)
	var counts := arena.run_state.level_ups_pending
	for actor_id: String in level_up._presented_menu.keys():
		if not counts.has(actor_id):
			level_up._presented_menu.erase(actor_id)


## Live (not dead or game over), up (not downed or rite-pending) and not returned
## itself: the same rules `TurnIdleBound._left_play` clears a protection by, so a
## hold set here is never cleared again the same frame.
static func _may_hold(level_up: RunLevelUp, arena: Arena, player: PlayerActor) -> bool:
	if player.is_dead or player.is_game_over or not _is_up(level_up, player):
		return false
	return arena.run_bottom.state_for(player) != RunBottom.RETURNED


## For a body from `_live_players`: not leaving and not returned, the rule
## `GameOverFlow._no_living_player_remains` counts a living body by.
static func _shares_the_run(arena: Arena, other: PlayerActor) -> bool:
	return (
		not other.is_queued_for_deletion()
		and arena.run_bottom.state_for(other) != RunBottom.RETURNED
	)


## Some other body shares the run with `player`. A downed one does: it is alive.
static func _has_company(level_up: RunLevelUp, arena: Arena, player: PlayerActor) -> bool:
	for other in level_up._live_players(arena):
		if other != player and _shares_the_run(arena, other):
			return true
	return false
