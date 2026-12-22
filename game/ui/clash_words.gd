extends RefCounted

## The word floated over a body for each clash mark (RFC 0020 B4). A reaction's word
## goes over the body that drew it, a rung's over the striker it cost. Words only:
## no odds, rate or pressure is ever shown (D-PLAIN). Each is a row of the glossary's
## "The clash" table and of `plain_words.json`, which the suite holds to this one.
##
## Preloaded by its one reader rather than named with `class_name`, so it adds no row
## to the tracked class cache.

const WORDS := {
	Clash.DODGE: "Dodged",
	Clash.BLOCK: "Blocked",
	Clash.COUNTER: "Countered",
	Clash.TURNED: "Turned",
	Clash.STUMBLE: "Stumbled",
	Clash.CHIP: "Hurt",
	Clash.BACKLASH: "Backlash",
}


## The word for an index into `Clash.MARKS`, or "" for one outside it.
static func word_for(index: int) -> String:
	if index < 0 or index >= Clash.MARKS.size():
		return ""
	return WORDS[Clash.MARKS[index]]
