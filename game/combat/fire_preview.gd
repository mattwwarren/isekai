class_name FirePreview
extends RefCounted

## RFC 0016 B3 (D-HOLD, D-PREDICT): what the next unheld press would fire, shown on the
## battle panel and the touch surface. A presentation prediction. The authority decides
## what fires (D-AUTH); this only reads the same selection it runs.
##
## `read` calls `EffectInterpreter.select_fired`, the function `effective_spec` runs, so
## there is no second copy of the matcher, the order or the mana gate. The prediction is
## exact on the listen-server host and in solo play, where the authority's `EventSink`
## window is local. A remote guest's window is empty (the sink is filled only on the
## authority), so `available` is false there and the preview line is hidden rather than
## showing a wrong "fires: none". The replicated, authority-computed preview for guests is
## filed as #1121.


## Reads the set the next unheld press would fire for `actor`:
## `{"ids": Array, "names": Array, "mana": float}`, in armed order. Pure: it writes no
## gate-fail stamp, so calling it does not change what the authority reports.
static func read(actor: Actor) -> Dictionary:
	if actor == null:
		return {"ids": [], "names": [], "mana": 0.0}
	var selection := EffectInterpreter.select_fired(actor)
	var names: Array = []
	for skill: Dictionary in selection["skills"]:
		names.append(str(skill.get("name", skill.get("id", ""))))
	return {"ids": selection["ids"], "names": names, "mana": selection["mana_cost"]}


## The one-line preview text. Held: nothing fires and no skill mana is paid. Unheld: the
## fired names and their summed mana, or "fires: none".
static func line(preview: Dictionary, holding: bool) -> String:
	if holding:
		return "HOLD: no skill fires, no skill mana"
	var names: Array = preview.get("names", [])
	if names.is_empty():
		return "fires: none"
	return "fires: %s (mana %.0f)" % [", ".join(names), float(preview.get("mana", 0.0))]


## Whether the preview is shown on this peer. False on a connected client's replica (the
## authority's event window is not replicated there); true offline and on the listen-server
## host. `ActorAttributes.is_replica` already encodes that condition.
static func available(actor: Actor) -> bool:
	return actor != null and not ActorAttributes.is_replica(actor)
