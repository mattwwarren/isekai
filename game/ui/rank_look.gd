extends RefCounted

## How a ranked body looks before a fight, and what observe says its points bought
## (RFC 0021 B4). Size is drawn only: collision, reach and navigation read
## `half_extent()`, which no rank moves. Words only, one a purchase: no points, rate or
## pressure is ever shown (D-PLAIN). Each word is a row of the glossary's "Ranks and
## builds" table and of `plain_words.json`, which the suite holds to these.
##
## Preloaded by its readers rather than named with `class_name`, as `clash_words.gd` is.

const RANK_WORDS := {"heavy": "Heavy", "rare": "Rare", "unique": "Unique"}
const SPEND_WORDS := {"might": "strong", "speed": "fast", "guard": "tough", "big_blow": "crushing"}
const SPEND_SEPARATOR := ", "
## How many times its plain size a rank is drawn. Tuning.
const BODY_SCALES := {"heavy": 1.25, "rare": 1.5, "unique": 1.5}
## Clear air between the drawn body's lower right corner and the rank word.
const LABEL_GAP := Vector2(1.0, 2.0)


## The word under a body of `rank`, or "" for a grunt and an unranked body.
static func word_for(rank: String) -> String:
	return RANK_WORDS.get(rank, "")


static func scale_for(rank: String) -> float:
	return BODY_SCALES.get(rank, 1.0)


## Half the width `body` is drawn at, for a mark that has to stand around it. Never for a
## range gate, which reads `half_extent()`.
static func half_extent_of(body: Actor) -> float:
	var rank := (body as EnemySquare).rank if body is EnemySquare else ""
	return body.half_extent() * scale_for(rank)


## How far from `body`'s centre a point of the big blow's diamond stands: twice the drawn
## half extent, where a diamond just takes in a square.
static func diamond_radius_of(body: Actor) -> float:
	return 2.0 * half_extent_of(body)


## Where the rank word's top left stands from `body`'s centre: off the lower right corner.
## Bodies of one encounter spawn a tile apart, first beside this one and then under it
## (`FloorSpawner.ENTRY_SPAWN_OFFSETS`), so a word straight under it would sit on the next
## body and seem to name that one. The corner is also where the diamond touches the
## square, so a word past it is clear of the diamond.
static func label_at(body: Actor) -> Vector2:
	return Vector2.ONE * half_extent_of(body) + LABEL_GAP


## Whether a word or number floating off a blow crosses `word`. A body can be struck from,
## and the striker's own word float over, any side of it, so no fixed place is clear.
## `DamageNumbers` recycles its labels at their last width, so the text's own is measured.
static func is_crossed(word: Label) -> bool:
	var taken := word.get_global_rect()
	for floating: Label in DamageNumbers.live_labels():
		if taken.intersects(Rect2(floating.global_position, floating.get_minimum_size())):
			return true
	return false


## One word a purchase, in the order they were bought, repeats kept.
static func spend_line(spends: Array[String]) -> String:
	var words := PackedStringArray()
	for spend: String in spends:
		words.append(SPEND_WORDS[spend])
	return SPEND_SEPARATOR.join(words)
