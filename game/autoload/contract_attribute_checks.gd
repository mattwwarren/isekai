class_name ContractAttributeChecks
extends RefCounted

## The attribute grammar on the link: the credit engine's six attributes as
## absolute values on a `refresh` (`attributes`, D-ATTR), the placed attribute
## layer beside them (`placed`, RFC 0017 S3, D-PLACED), and the `placement` frame
## that spends a level-up's points (game to oracle). Split out of
## `ContractLinkChecks` the way `ContractFloorChecks` was: the link file owns the
## envelope and the other payloads, and this owns the attribute shapes. Stateless.
##
## `PLACED_CEILING` is an E1 placeholder (#989), not a product ruling. It mirrors
## the schema's `placed_points` and placement `points` maxima and
## `link_placed.PLACED_CEILING` on the oracle; a retune edits all of them.
##
## The two `*_OUTSIDE_RANGE` tokens are local message text inside this game's
## `errors` array. They are not wire error codes: they appear in no schema or
## fixture, and the oracle raises pydantic's own errors, not these. Below-minimum
## and over-ceiling share one token on purpose: the schema states the range, and
## `bounded_integer` takes one code per call.

const PLACED_FIELD := "placed"
const PLACED_CEILING := 20
const PLACEMENT_POINTS_OUTSIDE_RANGE := "placement_points_outside_range"
const PLACED_OUTSIDE_RANGE := "placed_outside_range"
const ACTOR_FIELD := "actor"
const ATTRIBUTE_FIELD := "attribute"
const POINTS_FIELD := "points"
const LEVEL_UP_ORDINAL_FIELD := "level_up_ordinal"
const PLACEMENT_KEYS := [ACTOR_FIELD, ATTRIBUTE_FIELD, POINTS_FIELD, LEVEL_UP_ORDINAL_FIELD]
const EPOCH_FIELD := "epoch"
const PLACEMENT_OPTIONAL_KEYS := [EPOCH_FIELD]


## The credit engine's six attributes as absolute values (D-ATTR). All six are
## required together for `ContractLinkChecks._validate_vitals`'s reason: an object
## naming only what moved could not be told apart from one reporting a zero.
static func validate_attributes(attributes: Variant, where: String, errors: Array) -> void:
	var required := ActorAttributes.ATTRIBUTE_KEYS
	if not ContractChecks.shape(attributes, required, [], where, errors):
		return
	for key in required:
		ContractChecks.number(attributes, key, 0.0, INF, where, errors)


## The placed layer (RFC 0017 S3): all six keys required together, each a whole
## number from 0 to the placeholder ceiling. Absent on a refresh means no placed
## layer, not zero, so the six are named together the way `attributes` is.
static func validate_placed(placed: Variant, where: String, errors: Array) -> void:
	var required := ActorAttributes.ATTRIBUTE_KEYS
	if not ContractChecks.shape(placed, required, [], where, errors):
		return
	for key in required:
		ContractFloorChecks.bounded_integer(
			placed, key, [0, PLACED_CEILING], PLACED_OUTSIDE_RANGE, where, errors
		)


## One `placement` frame (RFC 0017 S3): the body, the attribute, whole points from
## 1 to the ceiling, and the level-up ordinal from 1. Ordering and the cumulative
## cap are the oracle's (A3) and are not checked here. `epoch`, optional, is the
## sending game process's own link epoch (#335), a non-empty string, never null.
static func validate_placement(payload: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(payload, PLACEMENT_KEYS, PLACEMENT_OPTIONAL_KEYS, where, errors):
		return
	ContractChecks.non_empty_string(payload, ACTOR_FIELD, where, errors)
	ContractChecks.non_empty_string(payload, EPOCH_FIELD, where, errors)
	ContractChecks.enum_value(
		payload, ATTRIBUTE_FIELD, ActorAttributes.ATTRIBUTE_KEYS, where, errors
	)
	ContractFloorChecks.bounded_integer(
		payload, POINTS_FIELD, [1, PLACED_CEILING], PLACEMENT_POINTS_OUTSIDE_RANGE, where, errors
	)
	ContractChecks.integer(payload, LEVEL_UP_ORDINAL_FIELD, 1.0, where, errors)
