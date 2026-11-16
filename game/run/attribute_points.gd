class_name AttributePoints
extends RefCounted

## The attribute points a level-up awards (RFC 0017 / 0019 B1, #1066), one ledger
## entry per body on `RunState.attribute_points`: `actor_id -> {ordinal, unspent}`.
## `ordinal` is the body's own count of level-ups since its own last death, from 1,
## and `unspent` the points not yet placed. B2 sends the ordinal as
## `placement.level_up_ordinal`, and `spend` lowers `unspent`. Spending is
## `RunPlacement`'s, by observed growth of the oracle's layer, never at send time.
## Stateless and static, like `ArmedHand`: the ledger is the authority's,
## replicated through the run snapshot (D-JOIN).
##
## One body's entry clears in exactly three places: its death settle
## (`GameOverFlow._settle_one_death`, `REASON_DEATH`), its leaving
## (`RunLevelUp._forget_body`, `REASON_LEFT`; a rejoin is a new actor id, #499),
## and `RunState.start_run` for the whole ledger. A downing that stands back up
## reaches none of them.

## Points one level-up awards. Mirrors `POINTS_PER_LEVEL_UP` in
## `oracle/isekai_oracle/domain/placed.py`, which `test_attribute_points.gd` reads
## so the two cannot drift. A placeholder: E1 tunes it.
const POINTS_PER_LEVEL_UP := 3
const ORDINAL_KEY := "ordinal"
const UNSPENT_KEY := "unspent"
## Why a body's entry was dropped: the `reason` of `forgotten_log_line`.
const REASON_DEATH := "death"
const REASON_LEFT := "left"


## One level-up for `actor_id`: raises its ordinal by one and its unspent points by
## `POINTS_PER_LEVEL_UP`, and returns the new entry.
static func award(ledger: Dictionary, actor_id: String) -> Dictionary:
	var entry := {
		ORDINAL_KEY: ordinal_for(ledger, actor_id) + 1,
		UNSPENT_KEY: unspent_for(ledger, actor_id) + POINTS_PER_LEVEL_UP,
	}
	ledger[actor_id] = entry
	return entry


## Lowers `actor_id`'s unspent points by `points`, clamped to what is there, and
## returns what it took: 0 for an amount of 0 or less or an unknown body. The
## ordinal never moves.
static func spend(ledger: Dictionary, actor_id: String, points: int) -> int:
	if points <= 0 or not ledger.has(actor_id):
		return 0
	var entry: Dictionary = ledger[actor_id]
	var taken := mini(points, int(entry.get(UNSPENT_KEY, 0)))
	entry[UNSPENT_KEY] = int(entry.get(UNSPENT_KEY, 0)) - taken
	return taken


## Erases `actor_id`'s entry and returns it, or `{}` when there was none.
static func forget(ledger: Dictionary, actor_id: String) -> Dictionary:
	var entry: Dictionary = ledger.get(actor_id, {})
	ledger.erase(actor_id)
	return entry


static func ordinal_for(ledger: Dictionary, actor_id: String) -> int:
	return int((ledger.get(actor_id, {}) as Dictionary).get(ORDINAL_KEY, 0))


static func unspent_for(ledger: Dictionary, actor_id: String) -> int:
	return int((ledger.get(actor_id, {}) as Dictionary).get(UNSPENT_KEY, 0))


## Factored out like `RunLevelUp.listening_open_log_line`: a `print()` line's
## content is otherwise not assertable.
static func award_log_line(actor_id: String, entry: Dictionary) -> String:
	return (
		"progress: %s level-up %d awards %d attribute point(s), %d unspent"
		% [actor_id, int(entry[ORDINAL_KEY]), POINTS_PER_LEVEL_UP, int(entry[UNSPENT_KEY])]
	)


static func forgotten_log_line(actor_id: String, entry: Dictionary, reason: String) -> String:
	return (
		"progress: %s %s drops attribute points ordinal=%d unspent=%d"
		% [actor_id, reason, int(entry[ORDINAL_KEY]), int(entry[UNSPENT_KEY])]
	)


static func dropped_log_line(count: int) -> String:
	return "progress: run start drops attribute points for %d body(ies)" % count


## One spend that observed growth paid for. `unspent` is what is left.
static func spend_log_line(actor_id: String, taken: int, unspent: int) -> String:
	return "progress: %s places %d attribute point(s), %d unspent" % [actor_id, taken, unspent]


## Growth the ledger could not pay for: the layer grew by more than `unspent` held.
static func overgrowth_log_line(actor_id: String, growth: int, unspent: int) -> String:
	return "progress: %s layer grew by %d, ledger held %d unspent" % [actor_id, growth, unspent]
