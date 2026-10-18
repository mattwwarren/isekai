class_name MotifMatcher
extends RefCounted

## Stateless approximation of the oracle's motif detection
## (`oracle/isekai_oracle/motifs/evaluators.py` + `conditions.py`), run
## synchronously on the authority per D-PREDICT. Holds no persisted score, no
## decay or dormancy math, and no invention, balance, or credit authority —
## every durable consequence stays the oracle's, computed from the same events
## replayed up the link. Where the two disagree the oracle is right.
## See docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions.
##
## Every window arrives newest-last and already trimmed to the motif's own
## reach in the body's turns (`window_turns`, #442), the shape the Python
## documents. Matching is anchored on
## `window[-1]` and walks backwards, so each step binds to the most recent
## qualifying occurrence and one stream can never credit two overlapping hits
## that share a step.
##
## Gaps and spans count the acting body's own turns (`actor_turn`), never the
## clock (D-WALL). A turn count means something only within one body, so a
## match is made of the newest event's own actor's events and any other body's
## are passed over — the oracle's windows fold in watched events (D-NPC), and
## this port keeps the same rule even though the authority's windows are one
## actor's own.
##
## Purely functional, like `Attack`: no state, no signals, nothing persisted.


## The events that formed one match, oldest first, or an empty array when the
## motif did not fire. Empty is the only "no" — an unknown kind, a malformed
## pattern and an unmet pattern are the same answer, because a motif is a
## predicate over gameplay and none of those is gameplay that satisfied it.
static func evaluate(motif: Dictionary, window: Array) -> Array:
	var pattern: Dictionary = motif.get("pattern", {})
	match str(motif.get("kind", "")):
		"frequency":
			return _evaluate_frequency(pattern, window)
		"context":
			return _evaluate_context(pattern, window)
		"sequence":
			return _match_backwards(window, _steps(pattern), _gap(pattern), false)
		"social":
			return _match_backwards(
				window, _steps(pattern), _gap(pattern), bool(pattern.get("same_target", false))
			)
	return []


## The shared `Condition` tree, which `Effect.when` also speaks — so this is
## deliberately free of motif vocabulary: it reads mappings and returns a
## verdict. An unknown field, an ordering comparison against a non-number, and a
## membership test against a scalar are all false rather than errors: a context
## that does not carry the field has not satisfied it.
##
## A leaf on a world field (`ContractConditionChecks.is_world_field`: terrain,
## last damage type, opponents in reach) reads only `world`, never `ctx`, even
## when `ctx` carries a key of the same name; every other leaf reads only `ctx`
## (RFC 0012 B7). An absent datum makes its leaf a silent false under every op,
## `ne` included, and all/any/not stay plain boolean over it, so `not` over an
## absent world leaf is true: `terrain ne heat` and `not terrain eq heat`
## differ when there is no terrain. The game's world comes from `WorldReader`
## (RFC 0012 B10, an RFC 0012 proposal), which never populates
## `opponents_in_reach`. `contract/fixtures/condition_vectors/` pins all of
## this, and the oracle's evaluator is held to the same file.
static func evaluate_condition(condition: Variant, ctx: Dictionary, world: Dictionary = {}) -> bool:
	if typeof(condition) != TYPE_DICTIONARY:
		return false
	var tree: Dictionary = condition
	if tree.has("all"):
		for branch in tree["all"]:
			if not evaluate_condition(branch, ctx, world):
				return false
		return true
	if tree.has("any"):
		for branch in tree["any"]:
			if evaluate_condition(branch, ctx, world):
				return true
		return false
	if tree.has("not"):
		return not evaluate_condition(tree["not"], ctx, world)
	return _evaluate_leaf(tree, ctx, world)


static func _evaluate_leaf(leaf: Dictionary, ctx: Dictionary, world: Dictionary) -> bool:
	var field := str(leaf.get("field", ""))
	var source := world if ContractConditionChecks.is_world_field(field) else ctx
	if not source.has(field):
		return false
	var actual: Variant = source[field]
	var value: Variant = leaf.get("value")
	match str(leaf.get("op", "")):
		"eq":
			return actual == value
		"ne":
			return actual != value
		"in":
			return typeof(value) == TYPE_ARRAY and actual in value
		"lt":
			return _is_number(actual) and _is_number(value) and actual < value
		"le":
			return _is_number(actual) and _is_number(value) and actual <= value
		"gt":
			return _is_number(actual) and _is_number(value) and actual > value
		"ge":
			return _is_number(actual) and _is_number(value) and actual >= value
	return false


## N uses of one verb inside a span, ending on the newest event. The span is
## measured back from the newest event rather than across the whole window,
## which is why three dodges spread wider than `span_turns` do not fire.
static func _evaluate_frequency(pattern: Dictionary, window: Array) -> Array:
	if window.is_empty():
		return []
	var newest: Dictionary = window[-1]
	if not _has_turn(newest):
		return []
	var verb := str(pattern.get("verb", ""))
	if str(newest.get(ContractVocabulary.EVENT_VERB_FIELD, "")) != verb:
		return []
	var span_turns := int(pattern.get("span_turns", 0))
	var count := int(pattern.get("count", 0))
	var within: Array = []
	for entry: Dictionary in window:
		if (
			_has_turn(entry)
			and _same_body(entry, newest)
			and str(entry.get(ContractVocabulary.EVENT_VERB_FIELD, "")) == verb
			and _turn(newest) - _turn(entry) <= span_turns
		):
			within.append(entry)
	if within.size() < count:
		return []
	return within.slice(within.size() - count)


## How many of a body's own turns back from its newest event `motif` can
## reach — the port of `motifs/window.py::window_turns` (D-PREDICT). A motif
## carries no authored window (#442): a sequence or social pattern spends at
## most `max_gap_turns` between each consecutive pair of steps, so it reaches
## its gap times its steps less one; a frequency pattern reaches its span; a
## context pattern reads only the newest event, so it reaches nothing. An
## unknown kind reaches nothing either, the same "no" `evaluate` gives it.
static func window_turns(motif: Dictionary) -> int:
	var pattern: Variant = motif.get("pattern", {})
	if typeof(pattern) != TYPE_DICTIONARY:
		return 0
	match str(motif.get("kind", "")):
		"sequence", "social":
			return _gap(pattern) * maxi(_steps(pattern).size() - 1, 0)
		"frequency":
			return int((pattern as Dictionary).get("span_turns", 0))
		_:
			return 0


## A single verb use under a condition, read off the newest event's own ctx.
static func _evaluate_context(pattern: Dictionary, window: Array) -> Array:
	if window.is_empty():
		return []
	var newest: Dictionary = window[-1]
	if not _matches(pattern, newest):
		return []
	if not evaluate_condition(
		pattern.get("where"), newest.get(ContractVocabulary.EVENT_CTX_FIELD, {})
	):
		return []
	return [newest]


static func _steps(pattern: Dictionary) -> Array:
	var steps: Variant = pattern.get("steps", [])
	return steps if typeof(steps) == TYPE_ARRAY else []


static func _gap(pattern: Dictionary) -> int:
	return int(pattern.get("max_gap_turns", 0))


## An event written before `actor_turn` existed has unknown turn position and
## cannot participate in a turn-based match until the window refills.
static func _has_turn(event: Dictionary) -> bool:
	return (
		event.has(ContractVocabulary.EVENT_ACTOR_TURN_FIELD)
		and event[ContractVocabulary.EVENT_ACTOR_TURN_FIELD] != null
	)


static func _turn(event: Dictionary) -> int:
	return int(event[ContractVocabulary.EVENT_ACTOR_TURN_FIELD])


static func _same_body(event: Dictionary, other: Dictionary) -> bool:
	return (
		str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, ""))
		== str(other.get(ContractVocabulary.EVENT_ACTOR_FIELD, ""))
	)


## The backwards walk both the sequence and social kinds share. `same_target`
## pins every step to whatever the newest event targeted, which is what makes
## "read someone, then lean on that same someone" a different motif from
## "read someone, then lean on anyone".
static func _match_backwards(
	window: Array, steps: Array, max_gap_turns: int, same_target: bool
) -> Array:
	if (
		window.is_empty()
		or steps.is_empty()
		or not _has_turn(window[-1])
		or not _matches(steps[-1], window[-1])
	):
		return []
	var required_target: Variant = (window[-1] as Dictionary).get(
		ContractVocabulary.EVENT_TARGET_FIELD
	)
	var matched: Array = [window[-1]]
	var cursor := window.size() - 1
	for index in range(steps.size() - 2, -1, -1):
		var found := _previous_match(
			window, cursor, steps[index], max_gap_turns, same_target, required_target
		)
		if found < 0:
			return []
		cursor = found
		matched.append(window[cursor])
	matched.reverse()
	return matched


## The index of the newest earlier event satisfying `step`, or -1. The gap is
## measured against the step that already bound, not against the newest event in
## the window, so `max_gap_turns` is a per-hop budget rather than a total.
static func _previous_match(
	window: Array,
	cursor: int,
	step: Dictionary,
	max_gap_turns: int,
	same_target: bool,
	required_target: Variant
) -> int:
	var later: Dictionary = window[cursor]
	if not _has_turn(later):
		return -1
	for index in range(cursor - 1, -1, -1):
		var candidate: Dictionary = window[index]
		if not _same_body(candidate, later):
			continue
		if not _has_turn(candidate):
			return -1
		if _turn(later) - _turn(candidate) > max_gap_turns:
			return -1
		if not _matches(step, candidate):
			continue
		if (
			not same_target
			or candidate.get(ContractVocabulary.EVENT_TARGET_FIELD) == required_target
		):
			return index
	return -1


## A step's `outcome` is optional: absent or null means the step does not care
## which way the verb went.
static func _matches(step: Dictionary, event: Dictionary) -> bool:
	if str(event.get(ContractVocabulary.EVENT_VERB_FIELD, "")) != str(step.get("verb", "")):
		return false
	var outcome: Variant = step.get("outcome")
	return (
		outcome == null
		or str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")) == str(outcome)
	)


## Booleans are not numbers here, matching the Python's own `_is_number` — an
## ordering comparison against `true` is a category error, not a tall number.
static func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT
