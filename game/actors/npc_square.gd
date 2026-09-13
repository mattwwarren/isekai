class_name NPCSquare
extends Actor

## A body on the floor that is not a fight. No combat FSM at all — `Actor`
## already carries every field a persona describes (`disposition`, `will_max`,
## `hp_max`, `rumors`), so what makes this class an NPC is what it does *not*
## inherit: no telegraph, no approach, no strike. Social verbs still land on it
## through the same `VerbController` every other body uses, which is what keeps
## the verb set at thirteen (D-VERBS).


## Copies a floor document's persona onto this body verbatim. The contract
## carries the numbers outright (`contract/schema/floor.json`), so nothing here
## derives or scales them — a band computed on this side would be a second,
## drifting opinion about a body the oracle already described.
## `rumor_pool` maps rumor id to the rumor object, as `Arena` builds it from the
## floor document: a persona holds ids, and a body holds the objects those ids
## name (R4). An id with no match is skipped rather than erroring, matching the
## "an empty persona is legal" convention above — a floor that under-fills a
## pocket is still a floor.
func apply_persona(persona: Dictionary, rumor_pool: Dictionary = {}) -> void:
	if persona.is_empty():
		return
	persona_id = str(persona.get("id", ""))
	persona_name = str(persona.get("name", ""))
	disposition = float(persona.get("disposition", disposition))
	hp_max = float(persona.get("hp_max", hp_max))
	hp = hp_max
	will_max = float(persona.get("will_max", will_max))
	will = will_max
	persona_text = str(persona.get("text", ""))
	var held: Array[Dictionary] = []
	for rumor_id: String in persona.get("rumors", []):
		var rumor: Variant = rumor_pool.get(rumor_id)
		if rumor is Dictionary:
			held.append(rumor)
	rumors = held
