class_name TouchPager
extends RefCounted

## Paging state and the swipe-or-tap gesture holder for one row of touch circles (#1194).
## STUB: inert bodies, filled by the implementation commit.

const PAGE_SIZE := 4
const SWIPE_PX := float(UITokens.SPACE_5)
const SLOP_PX := 8.0
const TAP_HOLD_TICKS := 2
const REPLAY_BASE := -2

const KIND_ACTION := "action"
const KIND_SOCIAL := "social"
const KIND_PAYER := "payer"
const KIND_KEEP := "keep"
const KIND_PAGER := "pager"
const KIND_NONE := "none"

const ROW_ACTION := "action"
const ROW_KEEP := "keep"


static func chunks(_kind: String, _total: int, _per_page: int) -> Array[Dictionary]:
	return []


static func pages(_action_count: int, _payer_count: int) -> Array[Dictionary]:
	return []


static func make_hit(kind: String, value: Variant = null, row := "") -> Dictionary:
	var hit := {"kind": kind, "value": value}
	if not row.is_empty():
		hit["row"] = row
	return hit


func sync(_pages: Array[Dictionary], _state_key: String, _overlay := false) -> void:
	pass


func page() -> int:
	return 0


func count() -> int:
	return 1


func overlay() -> bool:
	return false


func visible() -> bool:
	return false


func current() -> Dictionary:
	return {}


func shown(_actions: Array[String]) -> Array[String]:
	return []


func slot(_kind: String, _index: int) -> int:
	return -1


func go(_delta: int, _wrap := false) -> void:
	pass


func begin(_index: int, _at: Vector2, _picked: Dictionary) -> void:
	pass


func owns(_index: int) -> bool:
	return false


func drag(_index: int, _at: Vector2) -> bool:
	return false


func end(_index: int) -> Dictionary:
	return {}


func cancel(_index: int) -> void:
	pass


func step() -> Array[int]:
	return []


func reset() -> void:
	pass
