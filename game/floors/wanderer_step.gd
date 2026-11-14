class_name WandererStep
extends RefCounted

## Where a wanderer standing on one floor may stand after a floor transition (RFC
## 0019 B2, D-WANDER). Pure: the caller brings the cleansed predicate and the
## seeded stream, so the rule "never into an uncleansed floor" can be tested
## exhaustively with no arena. The stream is `RunState.rng_for`, never the wall
## clock (D-WALL).


## The floor a wanderer on `current` stands on next: one draw, uniform over
## staying put and each adjacent floor (`current - 1` when that is not below
## floor zero, and `current + 1`) for which `is_cleansed` answers true for its
## floor index.
##
## Only the destination is filtered. A wanderer on a floor that is not cleansed
## may step out of it: its body does not exist there (it is spawned only on a
## cleansed floor), so only the roster's integer moves, and what D-WANDER bars is
## entering an uncleansed floor.
static func next_floor(current: int, is_cleansed: Callable, rng: RandomNumberGenerator) -> int:
	var options: Array[int] = [current]
	for neighbour: int in [current - 1, current + 1]:
		if neighbour >= 0 and is_cleansed.call(neighbour):
			options.append(neighbour)
	return options[rng.randi_range(0, options.size() - 1)]
