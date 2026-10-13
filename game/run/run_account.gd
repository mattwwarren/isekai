class_name RunAccount
extends Node

## The account from above (RFC 0010 B2, #535; D-ACCOUNT (proposed; ARCHITECTURE.md
## entry pending #538)): one paragraph per world from the people the Descent left
## behind, shown to each body once per rotation, in the hub. It is UI that carries
## lore, not a card (D-CARD): plain, on the body's own screen, and it gates nothing
## (D-LORE).
##
## A flat sibling of `RunState`, `RunTaunt` and `RunBottom` under `arena.tscn`,
## reached as `arena.run_account`, and shaped like `RunBottom`: this node holds the
## rules, and the per-body screen state lives on `RunState.account_screens`, which
## owns the run snapshot, so a joining peer reads its screen from the same sync
## every other per-body run dictionary rides (D-JOIN). The authority decides every
## offer and every dismissal (D-AUTH); a remote body's screen dismisses over one
## guarded RPC and closes on the replicated state change.
##
## The paragraph held here is the latest one this process has: a connected
## launch's from the hello (`OracleLink.account_received`), whose `rotation` is the
## turn it was written at, or an offline human launch's shipped one
## (`hold_shipped`, from `GameBootstrap`). It never goes back to an older
## rotation. A body is offered it when it stands in floor zero's entry room
## (D-HUB) and the held rotation is above the highest it has seen; a paragraph
## that lands while its screen is open waits behind it and is offered on the first
## tick after the dismissal, so the open text is never swapped under the reader.
##
## What a body has seen is this process's memory, keyed by `actor_id`: a `static
## var` that outlives a new run and the scene reload a restart makes, and dies
## with the process. Nothing is written to disk. So a relaunched game shows the
## same paragraph again, and a guest that reconnects under a new peer id is a new
## `actor_id` and is shown it again.
##
## The offer is a per-physics-tick check (D-SIM), never a clock (D-WALL).

## The two states of a body's replicated entry. No entry is "never offered".
const OPEN := "open"
const SEEN := "seen"
## The rotation the shipped paragraph is served at (RFC 0010 A4).
const SHIPPED_ROTATION := 0
## The offline paragraph: a deliberate copy of the oracle's
## `floors.turn.SHIPPED_ACCOUNT` (Lore 0003's last three sentences), because
## D-SPLIT keeps the runtimes independent. `test_offline_record_parity.py` holds
## the two byte for byte, so a retune of one alone fails there.
const SHIPPED_ACCOUNT := (
	"But we are only delaying the inevitable. No one makes it past floor 5."
	+ " And the monsters always come back."
)

## `actor_id -> ` the highest rotation that body has seen in this process. Written
## only on the authority, by `_mark_seen`; `TestSupport.assert_input_flag_clear`
## clears it between suites.
static var _seen: Dictionary = {}

## Whether the authority marks the bodies this process owns seen at the offer,
## with no screen. Set once per launch by `GameBootstrap._ready` from
## `GameBootstrap.account_auto_dismissed` — a scripted capture, `--skip-intro`, a
## bot that does not answer the screen — and false for every human launch and
## every suite. A remote client reads it on its own screen for its own body.
var auto_dismiss := false
## The paragraph this process holds, `{rotation, text}`, or empty for none.
var account: Dictionary = {}


## Forgets every body's seen rotation: the process's memory, cleared.
static func forget_seen() -> void:
	_seen.clear()


## The highest rotation `actor_id` has seen in this process, or -1 for none.
static func seen_rotation(actor_id: String) -> int:
	return int(_seen.get(actor_id, -1))


static func offer_log_line(actor_id: String, rotation: int, state: String, auto: bool) -> String:
	return "account: %s offered rotation %d (state=%s, auto=%s)" % [actor_id, rotation, state, auto]


static func dismiss_log_line(actor_id: String, rotation: int) -> String:
	return "account: %s dismissed rotation %d" % [actor_id, rotation]


## Never lowers a body's memory: an older rotation seen later changes nothing.
static func _mark_seen(actor_id: String, rotation: int) -> void:
	_seen[actor_id] = maxi(seen_rotation(actor_id), rotation)


func _ready() -> void:
	OracleLink.account_received.connect(_on_account_received)


## Takes `text` at `rotation` when that is not older than the paragraph held, so
## a stale paragraph never replaces a newer one. True when taken.
func hold_account(rotation: int, text: String) -> bool:
	if rotation < _held_rotation():
		return false
	account = {"rotation": rotation, "text": text}
	return true


## The offline paragraph at rotation zero.
func hold_shipped() -> bool:
	return hold_account(SHIPPED_ROTATION, SHIPPED_ACCOUNT)


## `OPEN`, `SEEN`, or empty for a body never offered this run.
func state_for(player: PlayerActor) -> String:
	return String(entry_for(player).get("state", ""))


## The body's replicated entry, or empty for a body never offered this run.
func entry_for(player: PlayerActor) -> Dictionary:
	var arena := _arena()
	if arena == null or player == null:
		return {}
	var entry: Variant = arena.run_state.account_screens.get(player.actor_id)
	return entry as Dictionary if entry is Dictionary else {}


## Takes one body's dismissal. Only from `OPEN`, so a second press, or a late
## RPC landing after a re-press, changes nothing. The authority's alone. The
## entry keeps its rotation and drops its text: a seen paragraph is never sent
## again in the snapshot.
func dismiss(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return false
	if state_for(player) != OPEN:
		return false
	var rotation := int(entry_for(player)["rotation"])
	_mark_seen(player.actor_id, rotation)
	arena.run_state.account_screens[player.actor_id] = {"state": SEEN, "rotation": rotation}
	print(dismiss_log_line(player.actor_id, rotation))
	arena._sync_run_state_to_all_players()
	return true


## The owner's dismissal, checked against the body the sender actually owns. No
## result RPC: the run-state sync `dismiss` sends is what closes the screen.
@rpc("any_peer", "call_remote", "reliable")
func _request_account_dismiss(actor_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_account_dismiss"):
		return
	dismiss(player)


## The gate only: who may be offered the held paragraph this tick. The offer
## itself, and whether it is owed, is `_offer_to`'s.
func _physics_process(_delta: float) -> void:
	var arena := _arena()
	if (
		arena == null
		or account.is_empty()
		or not arena.is_multiplayer_authority()
		or not arena.run_state.is_active()
		or not arena.is_floor_loaded()
	):
		return
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var player := child as PlayerActor
		if player.is_dead or player.is_game_over:
			continue
		if arena.floor_transitions.is_in_the_hub(player):
			_offer_to(player)


## Offers the held paragraph to one body, when it is owed: no entry is `OPEN` for
## it, and the held rotation is above both what it has seen and what its entry
## last carried. A body this process owns under `auto_dismiss` is marked seen at
## once, through the same `_mark_seen` a dismissal takes. The authority's alone.
## Checks neither the hub nor the floor, which are `_physics_process`'s. True when
## it wrote an entry.
func _offer_to(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return false
	if account.is_empty():
		return false
	var entry := entry_for(player)
	if String(entry.get("state", "")) == OPEN:
		return false
	var rotation := _held_rotation()
	if rotation <= maxi(seen_rotation(player.actor_id), int(entry.get("rotation", -1))):
		return false
	var local_peer_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	var auto := auto_dismiss and player.owner_peer_id == local_peer_id
	var screens := arena.run_state.account_screens
	if auto:
		screens[player.actor_id] = {"state": SEEN, "rotation": rotation}
		_mark_seen(player.actor_id, rotation)
	else:
		screens[player.actor_id] = {
			"state": OPEN, "rotation": rotation, "text": String(account["text"])
		}
	var state := SEEN if auto else OPEN
	print(offer_log_line(player.actor_id, rotation, state, auto))
	arena._sync_run_state_to_all_players()
	return true


## The held paragraph's rotation; an empty one counts as -1, below every turn.
func _held_rotation() -> int:
	return int(account.get("rotation", -1))


## `OracleLink.account_received`'s adapter: the frame's fields, nothing decided.
func _on_account_received(received: Dictionary) -> void:
	hold_account(int(received["rotation"]), String(received["text"]))


func _arena() -> Arena:
	return get_parent() as Arena
