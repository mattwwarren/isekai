class_name Body
extends FloorTrigger

## What a death leaves behind (D-DEATH): the currency the player was carrying,
## standing where they fell, recoverable by walking back to it. Drawn as a
## flattened rect with the currency it holds above it (#85) — an invisible
## trigger box left no way to see the body at the death spot.
##
## Built in code under the floor's own root like `Checkpoint` and `Stairs`, so it
## is torn down with the floor it belongs to — `CorpseLedger` keeps the durable
## record (which floor, where, how much, whose) and remounts the node when that
## floor is built again. Bodies are keyed per player (`CorpseLedger._bodies`), so
## a second death only ever replaces that same player's own prior body, and only
## that player can recover it -- not one player's death freeing another's, nor
## anyone but the owner walking off with its currency (#17 cycle 3 MUST_FIX).
##
## `touch()` also refuses the owner's own dead body and, when a respawn lands
## overlapping the corpse it just dropped (#96), the owner's own just-respawned
## body until they leave and come back: the death delay drops the corpse right
## where the player stood, and a checkpoint-less respawn can teleport them right
## back onto it, so without these guards a still-dead or just-placed player
## would recover their own body for free — walking off with the risk the drop
## was supposed to hold. A respawn that lands clear of the corpse (a distant
## checkpoint) needs no such cycle -- the first walk-in recovers it.

const BODY_WIDTH_PX := 24.0
const BODY_FLATTENED_HEIGHT_PX := 10.0
const MUTED_COLOR_MULTIPLIER := 0.55
const CURRENCY_LABEL_GAP_PX := 4.0
const CURRENCY_LABEL_HEIGHT_PX := 16.0

## The currency waiting here. Read by `CorpseLedger.recover_body`, which is the
## only thing that ever spends it.
var currency := 0
## Whose death dropped this body. `CorpseLedger.recover_body` is where ownership
## is actually enforced (the one place currency changes hands and the node is
## freed); carried here so the node itself can be identified without a lookup
## back into `CorpseLedger._bodies`.
var owner_actor_id := ""


func _ready() -> void:
	super()
	_build_visual()
	body_exited.connect(_on_body_exited)


## Two children built once `currency`/`owner_actor_id` are already set by
## `CorpseLedger._mount_body` (before `add_child` triggers this): a flattened
## rect standing in for the fallen body, muted from the living player's colour,
## and the currency it holds above it. No z-index needed — `_mount_body` always
## appends `Body` as the last child of `floor_root`, which is already slotted
## ahead of `Actors` in `Arena`'s own child order, so this draws over the floor
## and under every actor for free.
func _build_visual() -> void:
	var fill := ColorRect.new()
	fill.name = "Fill"
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill.size = Vector2(BODY_WIDTH_PX, BODY_FLATTENED_HEIGHT_PX)
	fill.position = -fill.size * 0.5
	fill.color = _muted_owner_color()
	add_child(fill)

	var label := Label.new()
	label.name = "CurrencyLabel"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.size = Vector2(BODY_WIDTH_PX, CURRENCY_LABEL_HEIGHT_PX)
	label.text = str(currency)
	label.position = Vector2(
		fill.position.x, fill.position.y - CURRENCY_LABEL_GAP_PX - CURRENCY_LABEL_HEIGHT_PX
	)
	add_child(label)


func _muted_owner_color() -> Color:
	var base := PlayerActor.COLOR_PLAYER
	return Color(
		base.r * MUTED_COLOR_MULTIPLIER,
		base.g * MUTED_COLOR_MULTIPLIER,
		base.b * MUTED_COLOR_MULTIPLIER,
		base.a
	)


## Recovering is the authority's call like every other floor-state decision
## (D-AUTH) — a client that recovered its own body would be minting currency the
## server never watched it earn. `CorpseLedger.recover_body` is also where the
## ownership check lives: touching a body that is not yours falls through its
## `body != recoverable_body(player.actor_id)` guard and is a no-op, not a theft.
##
## The two guards ahead of that delegate are this method's own: a still-dead
## toucher is the death-delay window itself, not a walk back, and a toucher
## whose respawn landed overlapping this same corpse (#96) must leave and
## re-enter first — `CorpseLedger.must_leave_first` is what `_on_body_exited`
## clears once they actually do, so the respawn's own teleport can never
## recover the corpse it just dropped.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var player := body as PlayerActor
	if player.is_dead:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	var ledger := arena.corpse_ledger
	if ledger.must_leave_first(player.actor_id):
		return false
	return ledger.recover_body(player, self)


## Clears the owner's leave/re-enter gate the instant they actually step off
## this corpse's tile (#96), so the next walk back in is a genuine return
## rather than the respawn's own landing. Authority-gated inline like `touch()`
## itself: unlike `mark_respawned`/`drop_body`, which only ever run behind an
## already-gated `Arena` caller, this is a new signal call site with nothing
## upstream checking authority for it.
func _on_body_exited(body: Node2D) -> void:
	if not is_multiplayer_authority():
		return
	if not body is PlayerActor:
		return
	var player := body as PlayerActor
	if player.actor_id != owner_actor_id:
		return
	var arena := Arena.containing(self)
	if arena == null:
		return
	arena.corpse_ledger.clear_must_leave_first(player.actor_id)
