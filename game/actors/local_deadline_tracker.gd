class_name LocalDeadlineTracker
extends RefCounted

## The shape `AttentionLine._is_revealed()` and `TeachPrompt._is_standing_broken()`
## both need: a replicated deadline (`Actor.observed_by`'s entries,
## `Actor.will_break_until_ms`) is meaningful only on the process that wrote it,
## so a reader on any other process keeps its own local deadline instead, keyed
## by id, and only reads the replicated raw value to notice *that* a fresh mark
## landed. Extracted here so the two consumers share one implementation instead
## of two copies that can drift.

var _raw_seen: Dictionary = {}
var _until_ms: Dictionary = {}


## Treats any change in `raw_value` as a fresh mark and (re)starts a local
## countdown of `duration_ms`, rather than comparing `raw_value` itself — often
## the authority's clock — against this process's own. A `raw_value` of zero
## means the underlying replicated state has gone empty, so both entries are
## forgotten instead of reseeded.
func mark(id: String, raw_value: int, duration_ms: int) -> void:
	if raw_value == 0:
		forget(id)
		return
	if _raw_seen.get(id) != raw_value:
		_raw_seen[id] = raw_value
		_until_ms[id] = Time.get_ticks_msec() + duration_ms  # wall-clock: presentation


## Whether `id`'s local countdown, as last seeded by `mark()`, is still running.
func is_active(id: String) -> bool:
	return Time.get_ticks_msec() < int(_until_ms.get(id, 0))  # wall-clock: presentation


func forget(id: String) -> void:
	_raw_seen.erase(id)
	_until_ms.erase(id)
