class_name TouchPager
extends RefCounted

## Paging state and the swipe-or-tap gesture holder for one row of touch circles (#1194). The
## phone's one bottom row holds one; a downed body's keep choices are pages of it (#1197). Pure:
## it reads `UITokens` only and never
## touches `Input`; `TouchControls` replays a tap as a synthetic touch and releases it when `step`
## says so.
##
## A page is `{"kind", "first", "count"}`: the half-open range `[first, first + count)` of the
## source list `kind` names. A hit is `{"kind", "value"}`, plus `"row"` when a row is given:
## `value` is the action `String` for `KIND_ACTION` and `KIND_SOCIAL`, the entry `Dictionary` for
## `KIND_PAYER` and `KIND_KEEP`, and null for `KIND_PAGER` and `KIND_NONE`.

## One page of the action row is one old grid row.
const PAGE_SIZE := 4
## A horizontal drag this far from where the touch began is a swipe.
const SWIPE_PX := float(UITokens.SPACE_5)
## A drag under this far from where the touch began is still a tap.
const SLOP_PX := 8.0
## Physics ticks a replayed tap is held before its synthetic touch is released.
const TAP_HOLD_TICKS := 2
## A replayed tap's synthetic index is `REPLAY_BASE - finger_index`, never a real finger's.
const REPLAY_BASE := -2

const KIND_ACTION := "action"
const KIND_SOCIAL := "social"
const KIND_PAYER := "payer"
const KIND_KEEP := "keep"
const KIND_PAGER := "pager"
const KIND_NONE := "none"

const ROW_ACTION := "action"
const ROW_KEEP := "keep"

var _pages: Array[Dictionary] = []
var _page := 0
var _state_key := ""
var _overlay := false
## Touch index -> {start, hit, swiped, dead}.
var _held: Dictionary = {}
## Synthetic touch index -> physics ticks left.
var _replays: Dictionary = {}


## `ceil(total / per_page)` pages of `kind`, the last one shorter. `per_page` under 1 counts as 1.
static func chunks(kind: String, total: int, per_page: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var size := maxi(1, per_page)
	var first := 0
	while first < total:
		out.append({"kind": kind, "first": first, "count": mini(size, total - first)})
		first += size
	return out


## The action row's pages, each `PAGE_SIZE` circles: the state's actions, then a downed body's
## keep entries while its keep row is shown, then its payer entries (#1197). Let go is the last
## option, so its keep choices sit next to it and who pays comes after; with no keep entries the
## pages are the actions then the payers. The social overlay is not a page; it is `sync`'s
## `overlay` flag.
static func pages(action_count: int, payer_count: int, keep_count := 0) -> Array[Dictionary]:
	var out := chunks(KIND_ACTION, action_count, PAGE_SIZE)
	out.append_array(chunks(KIND_KEEP, keep_count, PAGE_SIZE))
	out.append_array(chunks(KIND_PAYER, payer_count, PAGE_SIZE))
	return out


static func make_hit(kind: String, value: Variant = null, row := "") -> Dictionary:
	var hit := {"kind": kind, "value": value}
	if not row.is_empty():
		hit["row"] = row
	return hit


## Stores `pages` and the overlay flag, clamps the page into range, and returns to page 0 when
## `state_key` is not the key last synced.
func sync(pages_now: Array[Dictionary], state_key: String, overlay_now := false) -> void:
	_pages = pages_now
	_overlay = overlay_now
	if state_key != _state_key:
		_state_key = state_key
		_page = 0
	_page = clampi(_page, 0, count() - 1)


func page() -> int:
	return _page


func count() -> int:
	return maxi(1, _pages.size())


func overlay() -> bool:
	return _overlay


## Whether the pager target is drawn and claims touches.
func visible() -> bool:
	return count() > 1 or _overlay


func current() -> Dictionary:
	if _pages.is_empty():
		return {}
	return _pages[clampi(_page, 0, _pages.size() - 1)]


## The slice of `actions` the current page shows: nothing on a payer page or under the overlay.
func shown(actions: Array[String]) -> Array[String]:
	var out: Array[String] = []
	var page_now := current()
	if _overlay or page_now.is_empty() or page_now["kind"] != KIND_ACTION:
		return out
	var first: int = page_now["first"]
	for index: int in range(first, mini(actions.size(), first + int(page_now["count"]))):
		out.append(actions[index])
	return out


## The slice of `entries` (source `kind`'s list) the current page shows: nothing on another
## kind's page or under the overlay.
func entries_shown(kind: String, entries: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var page_now := current()
	if _overlay or page_now.is_empty() or page_now["kind"] != kind:
		return out
	var first: int = page_now["first"]
	for index: int in range(first, mini(entries.size(), first + int(page_now["count"]))):
		out.append(entries[index])
	return out


## Item `index` of source `kind`'s place on the current page, or -1 when it is not on it.
func slot(kind: String, index: int) -> int:
	var page_now := current()
	if _overlay or page_now.is_empty() or page_now["kind"] != kind:
		return -1
	var local := index - int(page_now["first"])
	return local if local >= 0 and local < int(page_now["count"]) else -1


func go(delta: int, wrap := false) -> void:
	if _overlay:
		return
	if wrap:
		_page = posmod(_page + delta, count())
	else:
		_page = clampi(_page + delta, 0, count() - 1)


## Starts owning touch `index`, which began at `at` on `picked` (a hit). Overwrites a stale hold.
func begin(index: int, at: Vector2, picked: Dictionary) -> void:
	_held[index] = {"start": at, "hit": picked, "swiped": false, "dead": false}


func owns(index: int) -> bool:
	return _held.has(index)


## False when `index` is not owned. Otherwise the touch is consumed: the first horizontal-dominant
## displacement of `SWIPE_PX` pages once (left is next, right is previous, clamped), and any other
## displacement past `SLOP_PX` means the touch is no longer a tap.
func drag(index: int, at: Vector2) -> bool:
	if not _held.has(index):
		return false
	var hold: Dictionary = _held[index]
	if hold["swiped"]:
		return true
	var delta: Vector2 = at - (hold["start"] as Vector2)
	if absf(delta.x) >= SWIPE_PX and absf(delta.x) > absf(delta.y):
		hold["swiped"] = true
		go(-1 if delta.x > 0.0 else 1)
	elif delta.length() > SLOP_PX:
		hold["dead"] = true
	return true


## The tap the release of `index` makes: empty for an unowned, swiped or dead touch or one that
## began on no target. Otherwise the begin hit plus `"at"`; a hit that is not the pager also gets
## `"replay"`, the synthetic index to replay it as, registered for `step`.
func end(index: int) -> Dictionary:
	if not _held.has(index):
		return {}
	var hold: Dictionary = _held[index]
	_held.erase(index)
	var picked: Dictionary = hold["hit"]
	if hold["swiped"] or hold["dead"] or picked.get("kind", KIND_NONE) == KIND_NONE:
		return {}
	var tap := picked.duplicate()
	tap["at"] = hold["start"]
	if tap["kind"] != KIND_PAGER:
		tap["replay"] = REPLAY_BASE - index
		_replays[tap["replay"]] = TAP_HOLD_TICKS
	return tap


func cancel(index: int) -> void:
	_held.erase(index)


## One physics tick: the synthetic indexes whose hold ran out, forgotten as they are returned.
func step() -> Array[int]:
	var done: Array[int] = []
	for synthetic: int in _replays.keys():
		_replays[synthetic] = int(_replays[synthetic]) - 1
		if int(_replays[synthetic]) <= 0:
			done.append(synthetic)
	for synthetic: int in done:
		_replays.erase(synthetic)
	return done


func reset() -> void:
	_held.clear()
	_replays.clear()
	_page = 0
	_state_key = ""
