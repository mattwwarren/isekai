class_name Body
extends FloorTrigger

## What a death leaves behind (D-DEATH): the currency the player was carrying,
## standing where they fell, recoverable by walking back to it.
##
## Built in code under the floor's own root like `Checkpoint` and `Stairs`, so it
## is torn down with the floor it belongs to — `Arena` keeps the durable record
## (which floor, where, how much, whose) and remounts the node when that floor
## is built again. Bodies are keyed per player (`Arena._bodies`), so a second
## death only ever replaces that same player's own prior body, and only that
## player can recover it -- not one player's death freeing another's, nor
## anyone but the owner walking off with its currency (#17 cycle 3 MUST_FIX).

## The currency waiting here. Read by `Arena.recover_body`, which is the only
## thing that ever spends it.
var currency := 0
## Whose death dropped this body. `Arena.recover_body` is where ownership is
## actually enforced (the one place currency changes hands and the node is
## freed); carried here so the node itself can be identified without a lookup
## back into `Arena._bodies`.
var owner_actor_id := ""


## Recovering is the authority's call like every other floor-state decision
## (D-AUTH) — a client that recovered its own body would be minting currency the
## server never watched it earn. `Arena.recover_body` is also where the
## ownership check lives: touching a body that is not yours falls through its
## `body != recoverable_body(player.actor_id)` guard and is a no-op, not a theft.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	return arena.recover_body(body as PlayerActor, self)
