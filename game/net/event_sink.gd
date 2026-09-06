extends Node

## Where B1's Events land. Everything is validated against the same contract the
## oracle validates against on the way in, because drift between the two sides
## has to be loud at the moment it happens rather than at the CI matrix diff.

## Fires once per accepted event, after it is durably in the ring and before any
## eviction can trim it — never for a rejected one. `OracleLink` is what listens:
## this signal is the whole mechanism by which events flow up to the oracle.
signal event_submitted(event: Dictionary)

const RING_SIZE := 256

var _events: Array = []


func submit(event: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate("event", event)
	if not errors.is_empty():
		push_error("event: %s rejected: %s" % [str(event.get("id", "?")), str(errors)])
		return false
	print("event: %s %s %s" % [event["actor"], event["verb"], event["outcome"]])
	_events.append(event)
	event_submitted.emit(event)
	if _events.size() > RING_SIZE:
		_events = _events.slice(_events.size() - RING_SIZE)
	return true


func events() -> Array:
	return _events


func clear() -> void:
	_events.clear()
