class_name RunEventTrigger
extends FloorTrigger

## A floor document's optional event made tangible. The trigger is intentionally
## data-only; Arena decides whether the room is safe and RunState decides what
## the offered build choice costs.

var event: Dictionary = {}
var _consumed := false


## Whether the game presents a floor document's event at all (#1176). Shop,
## firepit and social rooms are retired: a stored floor may still name one, and
## it gets no trigger, no card and no grant. #1041 decides their future.
static func is_presented(event_doc: Dictionary) -> bool:
	return String(event_doc.get("kind", "")) == ContractVocabulary.MINIBOSS_EVENT_KIND


func configure(event_doc: Dictionary) -> void:
	event = event_doc.duplicate(true)


func _physics_process(_delta: float) -> void:
	if _consumed or not is_multiplayer_authority():
		return
	# Area2D can enter before a miniboss dies. Polling keeps the event discoverable
	# after that fight without requiring the player to leave and re-enter the room.
	for body: Node2D in get_overlapping_bodies():
		if touch(body):
			break


func touch(body: Node2D) -> bool:
	if _consumed or not is_multiplayer_authority() or not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	if not arena.activate_run_event(event, body as PlayerActor):
		return false
	_consumed = true
	return true
