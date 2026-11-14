class_name SkillXp
extends RefCounted

## The skill XP an offer costs, a curve on the deepest floor with a seeded jitter
## (RFC 0017 S2, proposal D-SKILLXP, not yet in ARCHITECTURE.md). The threshold is
## the per-offer cost, not a cumulative total: the consumer accrues skill XP and
## resets it at each offer. Every number is a starting value, tuning, for the
## operator's E1 report; none is a product ruling. No consumer calls it yet:
## RFC 0017 wires it in later (A2, B1, A4).
##
## Through FLAT_FLOORS the curve is flat at BASE_REQUIRED with no jitter. Past it
## the base grows by INFLATE_PERCENT of BASE_REQUIRED a floor and the jitter's
## half-width by one for every JITTER_FLOORS_PER_STEP floors. The jitter is a pure
## function of (seed, ordinal) through `jitter_hash`; the floor only sets the
## band's width. The "earned inflates too" half of D-SKILLXP is the earn side,
## which this class does not build.
##
## Unit assumption: a newly banked pattern is one skill XP and a typical run banks
## about one a floor, so a five XP offer opens near floor 5 and near floor 10.
##
## D-SPLIT: the deliberate twin of `oracle/isekai_oracle/domain/skill_xp.py`.
## Both sides assert the golden vectors in `contract/fixtures/skill_xp/`
## (`test_skill_xp.gd` here, `test_skill_xp.py` there), so the two cannot drift.
## The word "slot" stays D-KEEP's.

## Starting values, tuning, mirrored from `domain/skill_xp.py`. A retune edits
## both and regenerates `contract/fixtures/skill_xp/` in the same change.
const FLAT_FLOORS := 10
const BASE_REQUIRED := 5
const INFLATE_PERCENT := 20
const JITTER_FLOORS_PER_STEP := 2
## The upper bound on seed, ordinal and deepest floor: it keeps the four-byte hash
## feed and the oracle's unbounded integers in agreement with this int64.
const MAX_INPUT := 0x7FFFFFFF

const _HASH_BASIS := 2166136261
const _HASH_PRIME := 16777619
const _HASH_MASK := 0x7FFFFFFF
const _HASH_FOLD := 15
const _HASH_BYTES := 4


## The un-jittered threshold at `deepest_floor`: flat, then rising. Integer-exact:
## `floori` over a float quotient, exact here because the numerator stays far
## below 2^53 for every input under MAX_INPUT.
static func base(deepest_floor: int) -> int:
	var over := maxi(0, deepest_floor - FLAT_FLOORS)
	return BASE_REQUIRED + floori((BASE_REQUIRED * over * INFLATE_PERCENT) / 100.0)


## The half-width of the jitter band at `deepest_floor`; zero through FLAT_FLOORS.
static func jitter_width(deepest_floor: int) -> int:
	return floori(maxi(0, deepest_floor - FLAT_FLOORS) / float(JITTER_FLOORS_PER_STEP))


## The raw 31-bit hash of (`rng_seed`, `ordinal`), a pure function of the two.
## FNV-1a over eight bytes, the four little-endian bytes of the seed then of the
## ordinal, masked to 31 bits after each multiply, then folded by `v ^= v >> 15`.
## The first step's value is under 2^32 and every later one under 2^31, so a
## product stays under 2^57 and int64 never overflows (the argument
## `LocalFloorGenerator.seed_for_world` makes). The step is written fully
## parenthesised, exactly as the oracle writes it.
static func jitter_hash(rng_seed: int, ordinal: int) -> int:
	var value := _HASH_BASIS
	for part: int in [rng_seed, ordinal]:
		for index: int in _HASH_BYTES:
			value = ((value ^ ((part >> (8 * index)) & 0xFF)) * _HASH_PRIME) & _HASH_MASK
	return value ^ (value >> _HASH_FOLD)


## The signed offset on the threshold, within the band of `deepest_floor`. Both
## operands of `%` are non-negative, so it agrees with Python's.
static func jitter(rng_seed: int, ordinal: int, deepest_floor: int) -> int:
	var width := jitter_width(deepest_floor)
	return jitter_hash(rng_seed, ordinal) % (2 * width + 1) - width


## The skill XP offer `ordinal` costs at `deepest_floor` under `rng_seed`. Always
## at least one: the band's half-width is under half the base.
##
## An ordinal outside 1..MAX_INPUT, a deepest floor or a seed outside 0..MAX_INPUT
## is a caller error. The game reports it and answers the flat threshold, as
## `ArmedCap.for_level` answers its level-one cap rather than crash. The oracle's
## `bool` refusal has no twin here: GDScript has no bool-as-int.
static func required(ordinal: int, deepest_floor: int, rng_seed: int) -> int:
	if ordinal < 1 or ordinal > MAX_INPUT:
		push_error(
			(
				"skill_xp: required needs an ordinal of at least 1 and at most %d, got %d"
				% [MAX_INPUT, ordinal]
			)
		)
		return BASE_REQUIRED
	if deepest_floor < 0 or deepest_floor > MAX_INPUT:
		push_error(
			(
				"skill_xp: required needs a deepest floor of at least 0 and at most %d, got %d"
				% [MAX_INPUT, deepest_floor]
			)
		)
		return BASE_REQUIRED
	if rng_seed < 0 or rng_seed > MAX_INPUT:
		push_error("skill_xp: required needs a seed in 0..%d, got %d" % [MAX_INPUT, rng_seed])
		return BASE_REQUIRED
	return base(deepest_floor) + jitter(rng_seed, ordinal, deepest_floor)
