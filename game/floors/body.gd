class_name Body
extends FloorTrigger

## What a death leaves behind (D-DEATH): the currency the player was carrying,
## standing where they fell, recoverable by walking back to it.
##
## Built in code under the floor's own root like `Checkpoint` and `Stairs`, so it
## is torn down with the floor it belongs to — `Arena` keeps the durable record
## (which floor, where, how much) and remounts the node when that floor is built
## again. Exactly one is recoverable at a time: a second death replaces the
## first, which is what stops a careful player banking two runs at once.

## The currency waiting here. Read by `Arena.recover_body`, which is the only
## thing that ever spends it.
var currency := 0


## Recovering is the authority's call like every other floor-state decision
## (D-AUTH) — a client that recovered its own body would be minting currency the
## server never watched it earn.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	return arena.recover_body(body as PlayerActor, self)
