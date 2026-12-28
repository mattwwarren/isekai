class_name FloorOverlay
extends Node

## The floor overlay at run reach (RFC 0012 B8, B11 / D-OVERLAY (proposal)): one
## sparse layer of terrain over the current floor, kept off `Arena` like
## `FloorState` and `CorpseLedger`. A plain child node of `arena.tscn`, and a node
## rather than a field because it carries its own `@rpc`: its path,
## `/Arena/FloorOverlay`, is the same on every peer.
##
## A cell is one tile of the lattice `cell_of` names and holds a type, an
## intensity and an `expires_at_tick`. Under every cell lies the floor document's
## `ambient`, a baseline read wherever no live cell stands and never stored per
## tile; it does not expire. The layer is the run's, not the visit's: leaving a
## floor sets its cells aside by floor index and coming back restores them,
## minus whatever lapsed on the run clock while the party was away
## (`switch_floor`, called by `FloorState.enter_floor`). The baseline is not set
## aside: it is re-seeded from the arriving document on every build. A run's end
## drops every cell (`end_run`), and a new run is a new `Arena` with a new node,
## so it starts with only the floor's `ambient`. Nothing here edits the floor
## document (D-FLOOR): the baseline is a copy. What is kept is floor state keyed
## by floor index alone, never by actor or peer (D-SAME).
##
## The authority's to write (D-AUTH). Every seed, switch, run end and write opens
## with the replica guard, so a client's own `build_floor` reaches this node and changes
## nothing. A client takes its copy only through `apply_snapshot`, fed by the one
## reliable snapshot `Arena.sync_floor_to_peer` sends right after the floor
## document, on the same ordered channel, stamped with the floor it describes.
## The snapshot carries no tick: a client may read a cell as live slightly longer
## than the authority does because the replicated run clock (`current_tick`) lags
## on the client, not because of the snapshot. That is presentational; the
## authority decides any damage. Only the current floor is ever sent: a floor the
## party has left stays on the authority until the party returns, and a client
## takes that floor's cells as the snapshot of the floor it enters (D-JOIN).
##
## Expiry is read lazily against the run clock (D-CLOCK), at the moment a cell is
## asked about, with `now >= expires_at_tick` expired — the convention
## `Arena.now_tick_of` reads. There is no per-frame sweep; expired cells
## are pruned on a write and whenever the floor changes. Nothing here emits an Event, draws from a
## seeded stream or reads the wall clock (D-WALL), so a floor replays the same
## with or without this node.
##
## A floor's `resilience` is not stored here. A reader takes it from
## `floor_state.floor_doc.get("resilience")` and picks its own default when it is
## absent.

## A cell that stays until the run ends.
const NO_EXPIRY := -1
## How many cells one floor holds. Structural, not contract: a ceiling on memory
## and on the snapshot, not a number any document states. A write past it is
## capped, not refused. The ceiling is per floor: a floor the party has left
## keeps its own cells and they do not count against the one it stands on.
const MAX_CELLS := 2048
## The ambient's own keys, which are also what `cell_at` answers with.
const TYPE_KEY := "damage_type"
const INTENSITY_KEY := "intensity"
const EXPIRES_KEY := "expires_at_tick"
const BASELINE_KEY := "baseline"
const CELLS_KEY := "cells"
## One snapshot row: `[x, y, type, intensity, expires_at_tick]`. Flat, so no
## `Vector2i` key crosses the wire.
const ROW_SIZE := 5

## `{}`, or `{damage_type, intensity}` copied from the document's `ambient`.
var _baseline: Dictionary = {}
## Lattice `Vector2i` -> `{damage_type, intensity, expires_at_tick}`. Sparse
## overrides of the baseline, never handed out: every read copies.
var _cells: Dictionary = {}
## Floor index -> that floor's `_cells`, for each floor the party has left and
## still has live cells on. Never sent to a client, never handed out, and an
## instance field: a `static` one would outlive the scene reload a restart does.
var _kept: Dictionary = {}


## The lattice cell `position` falls in: whole tiles from the origin, floored, so
## a point just left of or above the origin is in cell -1. A lattice cell can
## straddle a wall: room edges sit on half-tiles when a room's `w` or `h` is odd,
## so one cell can cover a room's edge and the wall beside it.
static func cell_of(position: Vector2) -> Vector2i:
	return Vector2i(floori(position.x / Arena.TILE_PX), floori(position.y / Arena.TILE_PX))


## What stands at `position`: `{damage_type, intensity}` from a live stored cell,
## else the baseline, else `{}` for no datum — the absent-key shape a motif's
## `world` dict already reads as false. An expired stored cell falls back to the
## baseline.
func cell_at(position: Vector2) -> Dictionary:
	var stored: Dictionary = _cells.get(cell_of(position), {})
	if not stored.is_empty() and _is_live(stored):
		return {TYPE_KEY: stored[TYPE_KEY], INTENSITY_KEY: stored[INTENSITY_KEY]}
	return _baseline.duplicate()


## The type standing at `position`, or null for no datum (never an empty string).
func terrain_at(position: Vector2) -> Variant:
	var cell := cell_at(position)
	return cell[TYPE_KEY] if cell.has(TYPE_KEY) else null


## The intensity standing at `position`, or 0 for no datum.
func intensity_at(position: Vector2) -> int:
	return int(cell_at(position).get(INTENSITY_KEY, 0))


## Writes `type` at `intensity` into every lattice cell in `cells`, in array
## order, until `expires_at_tick` (or `NO_EXPIRY`). The last write to a cell wins,
## and an overwrite of a stored cell is accepted at the cap; a new cell is
## accepted only while fewer than `MAX_CELLS` are stored. Types are stored
## verbatim. Returns how many distinct cells were written: 0 on a replica, for an
## empty type, an intensity under 1, or a tick that has already expired.
func write_cells(cells: Array, type: String, intensity: int, expires_at_tick: int) -> int:
	if multiplayer.has_multiplayer_peer() and not is_multiplayer_authority():
		return 0
	_prune()
	if type.is_empty() or intensity < ContractFloorChecks.WORLD_INTENSITY_MIN:
		return 0
	if not _is_live_until(expires_at_tick):
		return 0
	var written: Dictionary = {}
	for cell: Variant in cells:
		if not cell is Vector2i:
			continue
		if not _cells.has(cell) and _cells.size() >= MAX_CELLS:
			continue
		_cells[cell] = {TYPE_KEY: type, INTENSITY_KEY: intensity, EXPIRES_KEY: expires_at_tick}
		written[cell] = true
	return written.size()


## Takes the baseline from `doc`'s `ambient`, as a copy; an absent, empty or
## malformed one leaves no baseline. Leaves the stored cells alone, and so prunes
## nothing: `switch_floor` is what moves cells between floors.
func seed_from_floor(doc: Dictionary) -> void:
	if multiplayer.has_multiplayer_peer() and not is_multiplayer_authority():
		return
	_baseline = _baseline_from(doc.get(ContractFloorChecks.AMBIENT_FIELD, {}))


## The overlay's half of a floor build (`FloorState.enter_floor`): sets aside the
## cells of `leaving_floor`, when a floor was loaded, then restores
## `arriving_floor`'s, then seeds the baseline from `doc`, the arriving document.
## A cell that lapsed while its floor was left is gone on the restore, not
## before; nothing sweeps a left floor. A rebuild of the floor the party is on
## sets aside and restores the same cells, so they survive and only the baseline
## is re-seeded. The other kept floors are pruned too, so what is kept stays live
## cells.
func switch_floor(
	leaving_floor: int, arriving_floor: int, was_loaded: bool, doc: Dictionary
) -> void:
	if multiplayer.has_multiplayer_peer() and not is_multiplayer_authority():
		return
	if was_loaded:
		_prune()
		if _cells.is_empty():
			_kept.erase(leaving_floor)
		else:
			_kept[leaving_floor] = _cells
	_cells = _kept.get(arriving_floor, {})
	_kept.erase(arriving_floor)
	_prune()
	_prune_kept()
	seed_from_floor(doc)


## The run is over: drops every cell, on the floor the party stands on and on
## every floor it left, and sends the empty overlay to each connected client the
## way a write is sent. The baseline stays, as it is the floor's own `ambient`.
## Called by `GameOverFlow.end_game` on the authority.
func end_run() -> void:
	if multiplayer.has_multiplayer_peer() and not is_multiplayer_authority():
		return
	_cells.clear()
	_kept.clear()
	sync_to_all_peers()


## `{"baseline": {...}, "cells": [[x, y, type, intensity, expires_at_tick], ...]}`:
## the live cells only, sorted by x then y. Read-only, and a copy.
func snapshot() -> Dictionary:
	var live: Array[Vector2i] = []
	for cell: Vector2i in _cells:
		if _is_live(_cells[cell]):
			live.append(cell)
	live.sort_custom(
		func(a: Vector2i, b: Vector2i) -> bool: return a.x < b.x or (a.x == b.x and a.y < b.y)
	)
	var rows: Array = []
	for cell: Vector2i in live:
		var stored: Dictionary = _cells[cell]
		rows.append([cell.x, cell.y, stored[TYPE_KEY], stored[INTENSITY_KEY], stored[EXPIRES_KEY]])
	return {BASELINE_KEY: _baseline.duplicate(), CELLS_KEY: rows}


## The one place a replica takes the overlay: replaces the baseline and every
## cell with `payload`'s, a `snapshot()` from the authority, dropping any row that
## is not a well-formed cell. Changes nothing and returns false when `floor` is
## not the floor this arena is on — a snapshot can race the document it follows
## on a late join — or when this is the authority of a networked game. Offline,
## where this node is its own authority, it applies, so a suite can drive it.
func apply_snapshot(floor: int, payload: Dictionary) -> bool:
	if floor != Arena.floor_index_of(self):
		return false
	if _is_networked() and is_multiplayer_authority():
		return false
	_baseline = _baseline_from(payload.get(BASELINE_KEY, {}))
	_cells = {}
	var rows: Variant = payload.get(CELLS_KEY, [])
	if rows is Array:
		for row: Variant in rows:
			_apply_row(row)
	return true


## Sends `peer_id` the whole overlay for the current floor, even when it is
## empty, so a floor change clears a client's stale cells. The authority's to
## send; called from `Arena.sync_floor_to_peer` right after the floor document.
func sync_to_peer(peer_id: int) -> void:
	if not _is_networked() or not is_multiplayer_authority():
		return
	if peer_id <= 0 or peer_id == multiplayer.get_unique_id():
		return
	if RunRestart.withholds(self, peer_id):
		return
	_receive_snapshot.rpc_id(peer_id, peer_id, Arena.floor_index_of(self), snapshot())


## Sends every connected peer the whole overlay, one `sync_to_peer` each, on the
## same reliable path: how a live write reaches clients (RFC 0012 B9, an RFC 0012
## proposal), once per resolution that wrote. The authority's to send; offline
## and on a replica it sends nothing.
func sync_to_all_peers() -> void:
	if not _is_networked() or not is_multiplayer_authority():
		return
	for peer_id in multiplayer.get_peers():
		sync_to_peer(int(peer_id))


## How many cells are stored, live or not yet pruned. For the cap and for suites;
## the container itself is never handed out.
func stored_count() -> int:
	return _cells.size()


@rpc("authority", "call_remote", "reliable")
func _receive_snapshot(target_peer_id: int, floor: int, payload: Dictionary) -> void:
	if is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	apply_snapshot(floor, payload)


## Whether a real peer is set. Not `has_multiplayer_peer()` alone: with no
## network a scene's API still holds an `OfflineMultiplayerPeer`, and that answers
## true.
func _is_networked() -> bool:
	return (
		multiplayer.has_multiplayer_peer()
		and not multiplayer.multiplayer_peer is OfflineMultiplayerPeer
	)


func _is_live(stored: Dictionary) -> bool:
	return _is_live_until(int(stored[EXPIRES_KEY]))


func _is_live_until(expires_at_tick: int) -> bool:
	return expires_at_tick == NO_EXPIRY or Arena.now_tick_of(self) < expires_at_tick


func _prune() -> void:
	_prune_cells(_cells)


## Drops the expired cells of every kept floor, and a floor left with none.
func _prune_kept() -> void:
	for floor: int in _kept.keys():
		var cells: Dictionary = _kept[floor]
		_prune_cells(cells)
		if cells.is_empty():
			_kept.erase(floor)


func _prune_cells(cells: Dictionary) -> void:
	for cell: Vector2i in cells.keys():
		if not _is_live(cells[cell]):
			cells.erase(cell)


## One snapshot row into `_cells`, if it is a well-formed cell and there is room.
func _apply_row(row: Variant) -> void:
	if not row is Array or (row as Array).size() != ROW_SIZE:
		return
	var fields: Array = row
	if not (fields[0] is int and fields[1] is int and fields[3] is int and fields[4] is int):
		return
	if not fields[2] is String or (fields[2] as String).is_empty():
		return
	if int(fields[3]) < ContractFloorChecks.WORLD_INTENSITY_MIN:
		return
	var cell := Vector2i(int(fields[0]), int(fields[1]))
	if not _cells.has(cell) and _cells.size() >= MAX_CELLS:
		return
	_cells[cell] = {TYPE_KEY: fields[2], INTENSITY_KEY: fields[3], EXPIRES_KEY: fields[4]}


## `{damage_type, intensity}` from an `ambient`, or `{}` when it is absent, empty
## or malformed: not a dictionary, a key missing, an empty type, or an intensity
## that is not a number of at least 1.
static func _baseline_from(ambient: Variant) -> Dictionary:
	if not ambient is Dictionary:
		return {}
	var type: Variant = (ambient as Dictionary).get(TYPE_KEY)
	var intensity: Variant = (ambient as Dictionary).get(INTENSITY_KEY)
	if not (type is String or type is StringName) or String(type).is_empty():
		return {}
	if not (intensity is int or intensity is float):
		return {}
	if int(intensity) < ContractFloorChecks.WORLD_INTENSITY_MIN:
		return {}
	return {TYPE_KEY: String(type), INTENSITY_KEY: int(intensity)}
