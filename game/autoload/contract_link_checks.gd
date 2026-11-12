class_name ContractLinkChecks
extends RefCounted

## The link envelope and every payload shape it carries: hello, event, ack,
## grant, death, meditate, refresh, the four offer messages, downed,
## panel_resolved, returned, run_ended, world_shaped and grant_report. Split out of
## `ContractLoader` the way `ContractChecks` was (#158) — the loader owns what a
## document type is and dispatches to here; this owns what a link payload looks
## like. Stateless: the verb list and the event/skill validators that some of
## these payloads need are loader state, so they arrive as arguments rather than
## being reached back for.

## The link envelope's seventeen types live in link_message.json, not in the shared
## vocabulary, because nothing but the link speaks them. Each spelling is
## defined exactly once here (#278) and every dispatch site elsewhere in the
## game references the constant identifier, the way `ContractBacklashChecks`'s
## `OP_*` consts do for the backlash-op vocabulary.
const TYPE_HELLO := "hello"
const TYPE_EVENT := "event"
const TYPE_ACK := "ack"
const TYPE_GRANT := "grant"
const TYPE_DEATH := "death"
const TYPE_MEDITATE := "meditate"
const TYPE_REFRESH := "refresh"
const TYPE_OFFER_REQUEST := "offer_request"
const TYPE_OFFER := "offer"
const TYPE_OFFER_CHOICE := "offer_choice"
const TYPE_OFFER_STATUS := "offer_status"
const TYPE_DOWNED := "downed"
const TYPE_PANEL_RESOLVED := "panel_resolved"
const TYPE_RETURNED := "returned"
const TYPE_RUN_ENDED := "run_ended"
const TYPE_WORLD_SHAPED := "world_shaped"
const TYPE_GRANT_REPORT := "grant_report"
const LINK_MESSAGE_TYPES := [
	TYPE_HELLO,
	TYPE_EVENT,
	TYPE_ACK,
	TYPE_GRANT,
	TYPE_DEATH,
	TYPE_MEDITATE,
	TYPE_REFRESH,
	TYPE_OFFER_REQUEST,
	TYPE_OFFER,
	TYPE_OFFER_CHOICE,
	TYPE_OFFER_STATUS,
	TYPE_DOWNED,
	TYPE_PANEL_RESOLVED,
	TYPE_RETURNED,
	TYPE_RUN_ENDED,
	TYPE_WORLD_SHAPED,
	TYPE_GRANT_REPORT,
]
## The keys of the one `panel_vocabulary` Dictionary `_validate_link_message`
## takes in place of three panel-only arrays, which kept it under gdlint's
## ten-argument ceiling once `world_shaped` needed the damage types. Used where
## the loader builds it and where the `panel_resolved` arm unpacks it.
const PANEL_DOWNED_OPTIONS := "downed_options"
const PANEL_OUTCOMES := "outcomes"
const PANEL_PAID_WITH := "paid_with"
const OFFER_ID_FIELD := "offer_id"
const OFFER_CANDIDATES_FIELD := "candidates"
const OFFER_EXHAUSTED_FIELD := "exhausted"
const OFFER_EVOLVE_FIELD := "evolve"
const OFFER_FUSE_FIELD := "fuse"
const OFFER_CHOICE_SKILL_ID_FIELD := "skill_id"
const OFFER_CHOICE_DECLINED_FIELD := "declined"
const OFFER_CHOICE_EVOLVE_ID_FIELD := "evolve_id"
const OFFER_CHOICE_FUSE_IDS_FIELD := "fuse_ids"
const MAX_OFFER_CANDIDATES := 3
## The ceiling on `offer_status.latency_ms`, in milliseconds: the game's own cap on
## how long a menu listens (`RunLevelUp.MAX_LISTENING_WAIT_S`, 600 s), so a figure
## beyond it means nothing to the game. The schema's `maximum` and the oracle
## model's `le` are the same number, and a test pins this one to the schema.
const MAX_OFFER_STATUS_LATENCY_MS := 600_000
## The payer an absent `paid_with` means on `panel_resolved` (RFC 0007 S1): the
## ceiling, the only payer a game from before RFC 0007 has.
const PAID_WITH_DEFAULT := "hp_max"
## The one payer that names what paid for it: `skill_id` rides exactly this one.
const PAID_WITH_SKILL := "skill"
## A permanent-for-the-run cut to the ceiling, counted as one scar per option.
const PAID_WITH_SCAR := "scar"
## A listen server's practical body count. Each named actor costs the oracle
## about 3 queries on hello, so this keeps the worst case around 24.
const MAX_HELLO_ACTORS := 8
## A dying body keeps at most this many skills into its next run (RFC 0011).
const MAX_KEPT_SKILLS := 5
const KEPT_SKILLS_FIELD := "kept_skills"
const BOUGHT_SLOT_FIELD := "bought_slot"
const ATTRIBUTES_FIELD := "attributes"
const SLOTS_FIELD := "slots"
const SLOTS_HELD_FIELD := "held"
const SLOTS_UNLOCKED_FIELD := "unlocked"
const SLOTS_NEXT_PRICE_FIELD := "next_price"
## The optional `refresh` key carrying the oracle's proficiency of the skills a
## body holds (#784), and the message a list naming one skill id twice draws,
## spelled as the oracle model's error type (JSON Schema cannot say it).
const SKILLS_FIELD := "skills"
const SKILLS_DUPLICATE_ID := "skills_duplicate_id"
## The game's one spelling of the `vitals` and `meditate` payload field names
## (#234). `contract/schema/link_message.json` is the authority and a test pins
## these to it; `test_link_field_literals` fails on a second quoted spelling.
const HP_MAX_BONUS_FIELD := "hp_max_bonus"
const WILL_MAX_BONUS_FIELD := "will_max_bonus"
const MANA_MAX_BONUS_FIELD := "mana_max_bonus"
const CALM_BONUS_FIELD := "calm_bonus"
const BODY_MAX_BONUS_FIELD := "body_max_bonus"
const VITALS_REQUIRED_FIELDS := [HP_MAX_BONUS_FIELD, WILL_MAX_BONUS_FIELD, MANA_MAX_BONUS_FIELD]
const VITALS_OPTIONAL_FIELDS := [CALM_BONUS_FIELD, BODY_MAX_BONUS_FIELD]
const EXHAUSTION_CLEARED_FIELD := "exhaustion_cleared"
const EXHAUSTION_RESIDUE_FIELD := "exhaustion_residue"
## How a run ended on the wire (RFC 0010). The oracle's own
## `abandoned` close, for a run a dead process left open, never travels.
const RUN_END_REASONS := ["death", "returned"]
const OFFER_STATUS_STATES := ["queued", "thinking", "validating"]
## The world's account is one paragraph of at most this many characters.
const MAX_ACCOUNT_TEXT_LEN := 600
## What a side of the link can read, advertised on its `hello` (RFC 0012
## proposal): `shape_effect` a grant or offer whose skill carries a shape (the
## game lists it), `world_shaped` that frame (the oracle lists it), `mined_motif`
## a grant carrying `motif`, the document of a mined trigger (the game lists
## it), `skill_proficiency` a refresh carrying `skills` (#784, the game lists
## it), `grant_report` the game will send a `grant_report` for every grant it is
## sent (#786, the game lists it, and it names what a side sends rather than
## what it reads), `offer_entries` an offer carrying `evolve` or `fuse`, a pick
## naming `evolve_id` or `fuse_ids` and a grant carrying `retires` (RFC 0015 S4;
## the game validates it but does not list it until B6 renders the entries, #1004
## and #985). Closed, so a new member is itself a reader-first change; a
## test pins it to the schema, in the schema's order.
const CAPABILITY_SHAPE_EFFECT := "shape_effect"
const CAPABILITY_WORLD_SHAPED := "world_shaped"
const CAPABILITY_MINED_MOTIF := "mined_motif"
const CAPABILITY_SKILL_PROFICIENCY := "skill_proficiency"
const CAPABILITY_GRANT_REPORT := "grant_report"
const CAPABILITY_OFFER_ENTRIES := "offer_entries"
const LINK_CAPABILITIES := [
	CAPABILITY_SHAPE_EFFECT,
	CAPABILITY_WORLD_SHAPED,
	CAPABILITY_MINED_MOTIF,
	CAPABILITY_SKILL_PROFICIENCY,
	CAPABILITY_GRANT_REPORT,
	CAPABILITY_OFFER_ENTRIES,
]
## What the game did with one `grant` (#786): `applied` when it holds the skill
## after the call, `refused` otherwise, with a closed `reason` exactly then.
const GRANT_REPORT_APPLIED := "applied"
const GRANT_REPORT_REFUSED := "refused"
const GRANT_REPORT_OUTCOMES := [GRANT_REPORT_APPLIED, GRANT_REPORT_REFUSED]
## `frame_invalid` the whole grant frame failed validation; `apply_failed` it
## validated but the skill is not held (defensive); `motif_refused` the skill
## applied but its mined motif document was refused, so its trigger is unresolved.
const REASON_FRAME_INVALID := "frame_invalid"
const REASON_APPLY_FAILED := "apply_failed"
const REASON_MOTIF_REFUSED := "motif_refused"
const GRANT_REPORT_REASONS := [REASON_FRAME_INVALID, REASON_APPLY_FAILED, REASON_MOTIF_REFUSED]
## The two ways the reason rule can be broken, spelled as the oracle model's
## error types (JSON Schema says it with `if`/`then`/`else`).
const GRANT_REPORT_REASON_MISSING := "grant_report_reason_missing"
const GRANT_REPORT_REASON_UNEXPECTED := "grant_report_reason_unexpected"
## The optional `grant` key carrying the document of the skill's mined trigger
## (#781), and the message a document whose `id` is not `skill.trigger` draws,
## spelled as the oracle model's error type.
const GRANT_MOTIF_FIELD := "motif"
const GRANT_MOTIF_ID_MISMATCH := "grant_motif_id_mismatch"
## `grant.retires` (RFC 0015 S4): the one or two skill ids the game removes from the
## actor's ledger with the grant. Never the granted skill itself, which JSON Schema
## cannot say (`GRANT_RETIRES_SELF`).
const GRANT_RETIRES_FIELD := "retires"
const MAX_GRANT_RETIRES := 2
const GRANT_RETIRES_SELF := "grant_retires_self"
const GRANT_RETIRES_DUPLICATE := "grant_retires_duplicate"
## An offer's `evolve` repeating an id, or its `fuse` repeating a pair; a pair, or a
## pick's `fuse_ids`, naming one skill twice (RFC 0015 S4).
const OFFER_ENTRY_DUPLICATE := "offer_entry_duplicate"
const FUSE_PAIR_REPEATS_SKILL := "fuse_pair_repeats_skill"
## One message per way `hello.capabilities` can be wrong, the oracle model's
## error types spelled the same.
const CAPABILITIES_NULL := "capabilities_null"
const CAPABILITIES_NOT_A_LIST := "capabilities_not_a_list"
const CAPABILITIES_EMPTY := "capabilities_empty"
const CAPABILITY_UNKNOWN := "capability_unknown"
const CAPABILITY_DUPLICATE := "capability_duplicate"


static func _validate_link_message(
	doc: Variant,
	where: String,
	errors: Array,
	known_verbs: Array,
	known_backlash_ops: Array,
	panel_vocabulary: Dictionary,
	known_damage_types: Array,
	validate_event: Callable,
	validate_skill: Callable,
	validate_motif: Callable
) -> void:
	if not ContractChecks.shape(doc, ["type", "seq", "payload"], [], where, errors):
		return
	ContractChecks.enum_value(doc, "type", LINK_MESSAGE_TYPES, where, errors)
	ContractChecks.integer(doc, "seq", 1.0, where, errors)
	if not doc.has("payload") or not doc.has("type"):
		return
	var payload: Variant = doc["payload"]
	var payload_where := "%s.payload" % where
	match doc["type"]:
		TYPE_HELLO:
			_validate_link_hello(payload, payload_where, errors)
		TYPE_EVENT:
			validate_event.call(payload, payload_where, errors)
		TYPE_ACK:
			_validate_link_ack(payload, payload_where, errors)
		TYPE_GRANT:
			_validate_link_grant(payload, payload_where, errors, validate_skill, validate_motif)
		TYPE_DEATH:
			_validate_link_death(payload, payload_where, errors, known_verbs, known_damage_types)
		TYPE_MEDITATE:
			_validate_link_meditate(payload, payload_where, errors)
		TYPE_REFRESH:
			_validate_link_refresh(payload, payload_where, errors, known_verbs, known_backlash_ops)
		TYPE_OFFER_REQUEST:
			_validate_link_offer_request(payload, payload_where, errors)
		TYPE_OFFER:
			_validate_link_offer(payload, payload_where, errors, validate_skill)
		TYPE_OFFER_CHOICE:
			_validate_link_offer_choice(payload, payload_where, errors)
		TYPE_OFFER_STATUS:
			_validate_link_offer_status(payload, payload_where, errors)
		TYPE_DOWNED:
			_validate_link_downed(payload, payload_where, errors)
		TYPE_PANEL_RESOLVED:
			_validate_link_panel_resolved(
				payload,
				payload_where,
				errors,
				panel_vocabulary[PANEL_DOWNED_OPTIONS],
				panel_vocabulary[PANEL_OUTCOMES],
				panel_vocabulary[PANEL_PAID_WITH]
			)
		TYPE_RETURNED:
			_validate_link_returned(payload, payload_where, errors)
		TYPE_RUN_ENDED:
			_validate_link_run_ended(payload, payload_where, errors)
		TYPE_WORLD_SHAPED:
			_validate_link_world_shaped(payload, payload_where, errors, known_damage_types)
		TYPE_GRANT_REPORT:
			_validate_link_grant_report(payload, payload_where, errors)


## What the game did with one `grant` frame (#786): game to oracle only, and not
## an Event. `actor`, `skill_id` and `grant_seq` (the oracle's own outbound seq of
## the grant frame) name the grant; `reason` is present exactly when `outcome` is
## `refused`, and never null. Registered as a public doc type too, so
## `OracleLink` validates a report before it enqueues one.
static func _validate_link_grant_report(payload: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "skill_id", "grant_seq", "outcome"]
	if not ContractChecks.shape(payload, required, ["reason"], where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.non_empty_string(payload, "skill_id", where, errors)
	ContractChecks.integer(payload, "grant_seq", 1.0, where, errors)
	ContractChecks.enum_value(payload, "outcome", GRANT_REPORT_OUTCOMES, where, errors)
	ContractChecks.enum_value(payload, "reason", GRANT_REPORT_REASONS, where, errors)
	var outcome: Variant = payload.get("outcome")
	if outcome == GRANT_REPORT_REFUSED and not payload.has("reason"):
		errors.append("%s: %s" % [where, GRANT_REPORT_REASON_MISSING])
	elif outcome == GRANT_REPORT_APPLIED and payload.has("reason"):
		errors.append("%s: %s" % [where, GRANT_REPORT_REASON_UNEXPECTED])


## What a `grant_report` echoes of the grant `frame` names (#786): its `actor`,
## its `skill.id` and its own `seq` as `grant_seq`, or `{}` when the frame cannot
## name a grant. Trusts nothing in the frame beyond these checks, and copies
## nothing else, so an invalid frame can still be reported on; the oracle matches
## the three against its own pending record, so a garbled id simply fails to match.
static func grant_report_identity(frame: Variant) -> Dictionary:
	if not (frame is Dictionary and frame.get("type") == TYPE_GRANT):
		return {}
	var seq: Variant = frame.get("seq")
	var payload: Variant = frame.get("payload")
	if not (ContractChecks.is_integer(seq) and seq >= 1 and payload is Dictionary):
		return {}
	var actor: Variant = payload.get("actor")
	var skill: Variant = payload.get("skill")
	var skill_id: Variant = skill.get("id") if skill is Dictionary else null
	if not (_is_name(actor) and _is_name(skill_id)):
		return {}
	return {"actor": actor, "skill_id": skill_id, "grant_seq": int(seq)}


## Why a grant that validated is refused, or `""` when it applied (#786): not
## held after the call is `apply_failed` (defensive), held with its mined motif
## document refused is `motif_refused`. A resend of a held skill is applied.
static func grant_refusal_reason(held: bool, motif_registered: bool) -> String:
	if not held:
		return REASON_APPLY_FAILED
	if not motif_registered:
		return REASON_MOTIF_REFUSED
	return ""


static func _is_name(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not (value as String).is_empty()


## A `shape` effect wrote cells on a floor (RFC 0012 proposal): game to oracle
## only, and not an Event, so it never reaches credit or motif detection. `floor`
## is the floor index the caster stands on; `cell_count` is the count actually
## written, 0 legal, with no maximum; `t_ticks` is in an Event's unit. `epoch` is
## the sending game process's link epoch (#335) — optional and never null, as on
## `death`. Registered as a public doc type too, so a later `submit_*` validates
## the payload at the sink.
static func _validate_link_world_shaped(
	payload: Variant, where: String, errors: Array, known_damage_types: Array
) -> void:
	var required := ["actor", "floor", "damage_type", "cell_count", "t_ticks"]
	if not ContractChecks.shape(payload, required, ["epoch"], where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.enum_value(payload, "damage_type", known_damage_types, where, errors)
	ContractChecks.integer(payload, "cell_count", 0.0, where, errors)
	ContractChecks.integer(payload, "t_ticks", 0.0, where, errors)
	ContractChecks.non_empty_string(payload, "epoch", where, errors)


## Opens a connection in either direction. `actors` names the bodies this client
## hosts, which is what scopes the oracle's resend of persisted growth — absent
## or empty asks for none. `taunts` carries the taunt fired for each of those
## actors this run (D-TAUNT, RFC 0008) — absent or empty means none has fired.
## `run` names the run the game is in and `account` is the world's paragraph
## (RFC 0010); both optional and never null. `capabilities` lists what the
## sender can read (RFC 0012 proposal); optional and never null too.
static func _validate_link_hello(payload: Variant, where: String, errors: Array) -> void:
	var optional := ["actors", "taunts", "run", "account", "capabilities"]
	if not ContractChecks.shape(payload, ["world", "last_ack"], optional, where, errors):
		return
	ContractChecks.non_empty_string(payload, "world", where, errors)
	ContractChecks.integer(payload, "last_ack", 0.0, where, errors)
	ContractChecks.string_array(payload, "actors", where, errors)
	if payload.has("actors") and typeof(payload["actors"]) == TYPE_ARRAY:
		if payload["actors"].size() > MAX_HELLO_ACTORS:
			errors.append("%s.actors: at most %d actors" % [where, MAX_HELLO_ACTORS])
	_validate_taunts(payload, where, errors)
	ContractChecks.non_empty_string(payload, "run", where, errors)
	if payload.has("account"):
		_validate_account(payload["account"], "%s.account" % where, errors)
	_validate_capabilities(payload, where, errors)


## `hello.capabilities`: at most one message, naming the first way it is wrong —
## null, not an array, empty, a member outside the closed enum (a non-string
## included), then a repeat. Absent is legal and says nothing.
static func _validate_capabilities(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has("capabilities"):
		return
	var field := "%s.capabilities" % where
	var value: Variant = payload["capabilities"]
	if typeof(value) == TYPE_NIL:
		errors.append("%s: %s" % [field, CAPABILITIES_NULL])
		return
	if typeof(value) != TYPE_ARRAY:
		errors.append("%s: %s" % [field, CAPABILITIES_NOT_A_LIST])
		return
	if value.is_empty():
		errors.append("%s: %s" % [field, CAPABILITIES_EMPTY])
		return
	for member: Variant in value:
		if typeof(member) != TYPE_STRING or not LINK_CAPABILITIES.has(member):
			errors.append("%s: %s (%s)" % [field, CAPABILITY_UNKNOWN, _member_text(member)])
			return
	var seen: Array = []
	for member: String in value:
		if seen.has(member):
			errors.append("%s: %s (%s)" % [field, CAPABILITY_DUPLICATE, member])
			return
		seen.append(member)


## A refused member as the message names it. JSON has one number type, so a `7`
## on the wire reads back as `7.0`; a whole number is printed as the integer sent.
static func _member_text(member: Variant) -> String:
	if typeof(member) == TYPE_FLOAT and is_equal_approx(member, roundf(member)):
		return "%d" % int(member)
	return str(member)


## The account of the stair above, one paragraph (RFC 0010):
## `rotation` is the turn it was written at, `text` the paragraph itself.
static func _validate_account(account: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(account, ["rotation", "text"], [], where, errors):
		return
	ContractChecks.integer(account, "rotation", 0.0, where, errors)
	ContractChecks.non_empty_string(account, "text", where, errors)
	ContractChecks.bounded_string(account, "text", MAX_ACCOUNT_TEXT_LEN, where, errors)


## A run is over (RFC 0010): `death` or `returned`, never the
## oracle's own `abandoned`. `actors` names the bodies the run held, one to
## `MAX_HELLO_ACTORS`; `epoch` is required, unlike on `death`, because the game
## buffers this frame and resends the identical one.
static func _validate_link_run_ended(payload: Variant, where: String, errors: Array) -> void:
	var required := ["run", "reason", "deepest_floor", "actors", "epoch"]
	if not ContractChecks.shape(payload, required, [], where, errors):
		return
	ContractChecks.non_empty_string(payload, "run", where, errors)
	ContractChecks.enum_value(payload, "reason", RUN_END_REASONS, where, errors)
	ContractChecks.integer(payload, "deepest_floor", 0.0, where, errors)
	ContractChecks.string_array(payload, "actors", where, errors)
	ContractChecks.non_empty_string(payload, "epoch", where, errors)
	if payload.has("actors") and typeof(payload["actors"]) == TYPE_ARRAY:
		var count: int = payload["actors"].size()
		if count < 1 or count > MAX_HELLO_ACTORS:
			errors.append("%s.actors: expected 1 to %d actors" % [where, MAX_HELLO_ACTORS])


## An optional `taunts` array, the same on a `hello` (the resend) and a
## `refresh` (the one live push). Each taunt names its own body, so neither
## frame needs an `actor` beside it.
static func _validate_taunts(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has("taunts"):
		return
	var taunts: Variant = payload["taunts"]
	if typeof(taunts) != TYPE_ARRAY:
		errors.append("%s.taunts: expected an array" % where)
		return
	for index in taunts.size():
		_validate_taunt(taunts[index], "%s.taunts[%d]" % [where, index], errors)


## The boss below's one line, fired when floor five's bravest are bested
## (D-TAUNT, RFC 0008). `boss_name` is the speaking boss's name; `text` is
## bounded the way a persona's own text is.
static func _validate_taunt(taunt: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "floor", "boss_name", "text"]
	if not ContractChecks.shape(taunt, required, [], where, errors):
		return
	ContractChecks.non_empty_string(taunt, "actor", where, errors)
	ContractChecks.integer(taunt, "floor", 0.0, where, errors)
	ContractChecks.non_empty_string(taunt, "boss_name", where, errors)
	ContractChecks.non_empty_string(taunt, "text", where, errors)
	ContractChecks.bounded_string(taunt, "text", ContractLoader.PERSONA_TEXT_MAX_LEN, where, errors)


## A body walked back up and ended its run alive (D-RETURN, RFC 0008): a death
## without a killer and without the ledger prune. Registered as a public doc
## type too, for `death`'s reason. `epoch` is the sending game process's link
## epoch (#335) — optional and never null, as on `death`.
static func _validate_link_returned(payload: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(payload, ["actor", "deepest_floor"], ["epoch"], where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "deepest_floor", 0.0, where, errors)
	ContractChecks.non_empty_string(payload, "epoch", where, errors)


## A body on the floor fell (C4). Registered as a public doc type too, so
## `EventSink.submit_death` validates the payload on the way in rather than
## discovering it is off-contract when the socket closes.
## `kept_skills` names the skills the dying body keeps into its next run, each at
## the proficiency it held (D-DEATH, RFC 0011) -- unique non-empty
## ids, at most `MAX_KEPT_SKILLS`, optional, and absent means the body kept
## nothing; an explicit null is refused as a non-array. `bought_slot` is
## optional and boolean; the authority sends it, true, only when the let go it
## accepted bought a slot (`DownedKeep`). `uniqueItems` has no
## GDScript spelling, so `_validate_kept_skills` checks size and repeats by hand.
## `epoch` names the sending game process's own link epoch (#335), which the
## oracle folds into this frame's replay key — optional and never null too.
## `overkill`, `verb` and `damage_type` describe the killing blow (RFC 0013 S1,
## D-OVERKILL): its damage over the HP the body had before it, at least 1.0 and
## computed once by the authority; its verb; and its type, absent for an untyped
## kill. A null is refused (`null` is not a number and not in either vocabulary).
## `overkill` and `verb` are required, as the schema requires them: since B2
## (#799) `_report_persona_death` (`game/scenes/game_over_flow.gd`) sends both
## on every death. The oracle's model still accepts their absence (a frame from
## an older game build), which is why no invalid fixture omits them.
static func _validate_link_death(
	payload: Variant, where: String, errors: Array, known_verbs: Array, known_damage_types: Array
) -> void:
	var optional_keys := [
		ContractVocabulary.DAMAGE_TYPE_FIELD,
		KEPT_SKILLS_FIELD,
		BOUGHT_SLOT_FIELD,
		"epoch",
	]
	var required_keys := [
		"actor",
		"floor",
		"killer",
		"t_ms",
		ContractVocabulary.OVERKILL_FIELD,
		ContractVocabulary.EVENT_VERB_FIELD,
	]
	if not ContractChecks.shape(payload, required_keys, optional_keys, where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.non_empty_string(payload, "killer", where, errors)
	ContractChecks.integer(payload, "t_ms", 0.0, where, errors)
	ContractChecks.number(payload, ContractVocabulary.OVERKILL_FIELD, 1.0, INF, where, errors)
	ContractChecks.enum_value(
		payload, ContractVocabulary.EVENT_VERB_FIELD, known_verbs, where, errors
	)
	ContractChecks.enum_value(
		payload, ContractVocabulary.DAMAGE_TYPE_FIELD, known_damage_types, where, errors
	)
	_validate_kept_skills(payload, where, errors)
	ContractChecks.bool_value(payload, BOUGHT_SLOT_FIELD, where, errors)
	ContractChecks.non_empty_string(payload, "epoch", where, errors)


static func _validate_kept_skills(payload: Dictionary, where: String, errors: Array) -> void:
	ContractChecks.string_array(payload, KEPT_SKILLS_FIELD, where, errors)
	if not payload.has(KEPT_SKILLS_FIELD) or typeof(payload[KEPT_SKILLS_FIELD]) != TYPE_ARRAY:
		return
	var kept: Array = payload[KEPT_SKILLS_FIELD]
	if kept.size() > MAX_KEPT_SKILLS:
		errors.append("%s.%s: at most %d skills" % [where, KEPT_SKILLS_FIELD, MAX_KEPT_SKILLS])
	var seen := {}
	for entry in kept:
		if typeof(entry) != TYPE_STRING:
			continue
		if seen.has(entry):
			errors.append("%s.%s: expected unique skill ids" % [where, KEPT_SKILLS_FIELD])
			return
		seen[entry] = true


## A player meditated at a checkpoint (#143, D-MEDITATE). Registered as a public doc type too,
## for the same reason `death` is: `EventSink.submit_meditate` validates on the way
## in rather than finding out when the socket closes. Narrower than a death —
## nothing is attributed, so there is no `killer` to carry. The two exhaustion
## figures say how much the meditation cleared and what remained (RFC 0006 A3),
## on the same 0..100 scale as an event's `ctx.exhaustion`.
static func _validate_link_meditate(payload: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "floor", "t_ms", EXHAUSTION_CLEARED_FIELD, EXHAUSTION_RESIDUE_FIELD]
	if not ContractChecks.shape(payload, required, [], where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.integer(payload, "t_ms", 0.0, where, errors)
	ContractChecks.number(
		payload, EXHAUSTION_CLEARED_FIELD, 0.0, ContractLoader.PCT_MAX, where, errors
	)
	ContractChecks.number(
		payload, EXHAUSTION_RESIDUE_FIELD, 0.0, ContractLoader.PCT_MAX, where, errors
	)


## A body's HP reached zero and it is downed rather than dead (D-DOWNED,
## RFC 0006 S2). `downed_by` is whoever emptied its HP, or the body's own id
## when the harm was its own (D-BLEED). There is no `killer` — a downed body
## has not been killed — and the death that may follow is the ordinary death
## frame, whose `killer` is this frame's `downed_by`. Nothing here can check
## that: a validator judges one frame, and the pairing is stream order.
## `hp_max` is the ceiling at entry, and 0 is a legal ceiling.
## `downing_ordinal` is which of the body's downings this run this one is,
## counting from 1 (D-RATCHET, RFC 0007 S1); absent means the game did not count.
static func _validate_link_downed(payload: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "floor", "downed_by", "hp_max", "t_ms"]
	if not ContractChecks.shape(payload, required, ["downing_ordinal"], where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.non_empty_string(payload, "downed_by", where, errors)
	ContractChecks.number(payload, "hp_max", 0.0, INF, where, errors)
	ContractChecks.integer(payload, "t_ms", 0.0, where, errors)
	ContractChecks.integer(payload, "downing_ordinal", 1.0, where, errors)


## One panel option a downed body took (D-DOWNED, RFC 0006 S2). `outcome` is the
## resolver's verdict on that one option and says nothing about whether the body
## leaves the downed state. `paid_with` names what paid (D-SACRIFICE, RFC 0007
## S1) and an absent one means the ceiling; `skill_id` names the skill that gave
## up proficiency, present exactly when `paid_with` is skill — written out by
## hand, as `_validate_link_offer_choice`'s pairing is. `cost` is the amount paid
## in the payer's own units — HP points off the `hp_max` ceiling (never off the
## current pool, which is already 0), proficiency points, or a count of scars —
## and may be 0; `hp_max` is the ceiling left after that spend. No price and no
## death threshold is fixed here. `epoch` is the sending game process's link
## epoch, for the death frame's reason (#335) — optional and never null.
static func _validate_link_panel_resolved(
	payload: Variant,
	where: String,
	errors: Array,
	known_downed_options: Array,
	known_outcomes: Array,
	known_paid_with: Array
) -> void:
	var required := ["actor", "floor", "option", "outcome", "cost", "hp_max", "t_ms"]
	var optional := ["paid_with", "skill_id", "epoch"]
	if not ContractChecks.shape(payload, required, optional, where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.enum_value(payload, "option", known_downed_options, where, errors)
	ContractChecks.enum_value(payload, "outcome", known_outcomes, where, errors)
	ContractChecks.number(payload, "cost", 0.0, INF, where, errors)
	ContractChecks.number(payload, "hp_max", 0.0, INF, where, errors)
	ContractChecks.integer(payload, "t_ms", 0.0, where, errors)
	ContractChecks.enum_value(payload, "paid_with", known_paid_with, where, errors)
	ContractChecks.non_empty_string(payload, "skill_id", where, errors)
	ContractChecks.non_empty_string(payload, "epoch", where, errors)
	var paid_with: Variant = payload.get("paid_with", PAID_WITH_DEFAULT)
	if typeof(paid_with) != TYPE_STRING:
		return
	if payload.has("skill_id") != (paid_with == PAID_WITH_SKILL):
		errors.append(
			"%s: skill_id names the skill that paid, exactly when paid_with is skill" % where
		)


## The named floor's document has moved; re-read it (C4). `vitals`, `verbs`,
## `attributes`, `backlashes`, `slots` and `skills` ride along when the credit
## engine has grown something on one body, a backlash has befallen it, it holds
## slots (RFC 0011), or the oracle has its skills' proficiency (#784) — not
## floor state, and the one thing on this frame a
## re-fetch could not recover. Any of the six obliges the frame to name its
## `actor`: a floor is a place and needs no owner, but growth belongs to a body,
## and this listen server may hold several.
## Written out by hand because GDScript has no `dependentRequired`. `taunts`
## (D-TAUNT, RFC 0008) is the one taunt just stored, pushed once; it names its
## own body and so obliges no `actor`.
static func _validate_link_refresh(
	payload: Variant, where: String, errors: Array, known_verbs: Array, known_backlash_ops: Array
) -> void:
	var growth := ["vitals", "verbs", ATTRIBUTES_FIELD, "backlashes", SLOTS_FIELD, SKILLS_FIELD]
	var optional := growth + ["actor", "taunts"]
	if not ContractChecks.shape(payload, ["floor"], optional, where, errors):
		return
	ContractChecks.integer(payload, "floor", 0.0, where, errors)
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	for key in growth:
		if payload.has(key) and not payload.has("actor"):
			errors.append("%s: %s needs the actor it grew on" % [where, key])
	if payload.has("vitals"):
		_validate_vitals(payload["vitals"], "%s.vitals" % where, errors)
	if payload.has("verbs"):
		_validate_verb_modifiers(payload["verbs"], "%s.verbs" % where, errors, known_verbs)
	if payload.has(ATTRIBUTES_FIELD):
		_validate_attributes(payload[ATTRIBUTES_FIELD], "%s.%s" % [where, ATTRIBUTES_FIELD], errors)
	if payload.has("backlashes"):
		_validate_backlashes(
			payload["backlashes"], "%s.backlashes" % where, errors, known_backlash_ops, known_verbs
		)
	if payload.has(SLOTS_FIELD):
		_validate_slots(payload[SLOTS_FIELD], "%s.%s" % [where, SLOTS_FIELD], errors)
	if payload.has(SKILLS_FIELD):
		_validate_skill_proficiencies(
			payload[SKILLS_FIELD], "%s.%s" % [where, SKILLS_FIELD], errors
		)
	_validate_taunts(payload, where, errors)


## The proficiency of the skills a body holds (#784): an array of at least one
## `{id, proficiency}` object, each id a non-empty string and each proficiency a
## percent in [0, 100]. Each id at most once, a rule JSON Schema cannot say, so
## it is checked here after the per-entry checks, over the entries whose id is a
## non-empty string, and named once for the first repeat, as
## `capability_duplicate` is.
static func _validate_skill_proficiencies(skills: Variant, where: String, errors: Array) -> void:
	if typeof(skills) != TYPE_ARRAY:
		errors.append("%s: expected an array" % where)
		return
	if skills.is_empty():
		errors.append("%s: expected at least one entry" % where)
		return
	var ids: Array = []
	for index in skills.size():
		var entry: Variant = skills[index]
		var entry_where := "%s[%d]" % [where, index]
		if not ContractChecks.shape(entry, ["id", "proficiency"], [], entry_where, errors):
			continue
		ContractChecks.non_empty_string(entry, "id", entry_where, errors)
		ContractChecks.number(entry, "proficiency", 0.0, 100.0, entry_where, errors)
		var skill_id: Variant = entry.get("id")
		if typeof(skill_id) == TYPE_STRING and not skill_id.is_empty():
			ids.append(skill_id)
	var seen: Array = []
	for skill_id: String in ids:
		if seen.has(skill_id):
			errors.append("%s: %s (%s)" % [where, SKILLS_DUPLICATE_ID, skill_id])
			return
		seen.append(skill_id)


## A body's slots (RFC 0011). All three keys are required together, for
## `_validate_vitals`'s reason. `held` counts slots (an integer, at least 1, no
## maximum here), `unlocked` is true once the body has bested floor five's
## bravest, and `next_price` is in proficiency points and meaningful only when
## `unlocked` and `held` is below 5; this check holds the shape, not that meaning.
static func _validate_slots(slots: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		slots, [SLOTS_HELD_FIELD, SLOTS_UNLOCKED_FIELD, SLOTS_NEXT_PRICE_FIELD], [], where, errors
	):
		return
	ContractChecks.integer(slots, SLOTS_HELD_FIELD, 1.0, where, errors)
	ContractChecks.bool_value(slots, SLOTS_UNLOCKED_FIELD, where, errors)
	ContractChecks.number(slots, SLOTS_NEXT_PRICE_FIELD, 0.0, INF, where, errors)


## Grown pools as bonuses over the player's starting numbers (D-VITALS). The
## three pool bonuses are required together: a payload naming only what moved
## could not be told apart from one reporting a zero. `calm_bonus` (D-CALM) is
## the one optional figure — a bonus over the base meditation depth, so an
## absent key means the base depth, which an explicit 0.0 says too. A null is
## not absence: `number()` skips a key that is missing and refuses one that is
## present and not a number.
static func _validate_vitals(vitals: Variant, where: String, errors: Array) -> void:
	var required := VITALS_REQUIRED_FIELDS
	# body_max_bonus (RFC 0015 S1, proposal D-POOLS) is optional beside calm_bonus.
	var optional := VITALS_OPTIONAL_FIELDS
	if not ContractChecks.shape(vitals, required, optional, where, errors):
		return
	for key in required + optional:
		ContractChecks.number(vitals, key, 0.0, INF, where, errors)


## The credit engine's six attributes as absolute values (D-ATTR). All six are
## required together for `_validate_vitals`'s reason: an object naming only what
## moved could not be told apart from one reporting a zero.
static func _validate_attributes(attributes: Variant, where: String, errors: Array) -> void:
	var required := ActorAttributes.ATTRIBUTE_KEYS
	if not ContractChecks.shape(attributes, required, [], where, errors):
		return
	for key in required:
		ContractChecks.number(attributes, key, 0.0, INF, where, errors)


## Backlashes that have befallen the player, each held to the same grammar a
## standalone backlash document is (D-BACKLASH).
static func _validate_backlashes(
	backlashes: Variant, where: String, errors: Array, known_ops: Array, known_verbs: Array
) -> void:
	if typeof(backlashes) != TYPE_ARRAY:
		errors.append("%s: expected an array" % where)
		return
	for index in backlashes.size():
		ContractBacklashChecks._validate_backlash(
			backlashes[index], "%s[%d]" % [where, index], errors, known_ops, known_verbs
		)


## Per-verb offsets onto the contract's four verb columns. Every column is optional and
## unbounded in both directions — a modifier that lowers a cost is as ordinary
## as one that raises a power.
static func _validate_verb_modifiers(
	verbs: Variant, where: String, errors: Array, known_verbs: Array
) -> void:
	if typeof(verbs) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	var columns := ["cost", "range", "cooldown_turns", "power"]
	for verb in verbs.keys():
		if not verb in known_verbs:
			errors.append("%s: %s is not a verb" % [where, str(verb)])
			continue
		var verb_where := "%s.%s" % [where, str(verb)]
		var modifier: Variant = verbs[verb]
		if not ContractChecks.shape(modifier, [], columns, verb_where, errors):
			continue
		for column in columns:
			ContractChecks.number(modifier, column, -INF, INF, verb_where, errors)


static func _validate_link_ack(payload: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(payload, ["seq"], [], where, errors):
		return
	ContractChecks.integer(payload, "seq", 1.0, where, errors)


## A granted skill and its actor. `motif`, when present, is the document of the
## skill's mined trigger: a motif the contract accepts, never null, whose `id`
## equals `skill.trigger` (`GRANT_MOTIF_ID_MISMATCH`; JSON Schema cannot compare
## two fields). `retires`, when present, is one or two unique skill ids and never
## the granted skill's own id.
static func _validate_link_grant(
	payload: Variant,
	where: String,
	errors: Array,
	validate_skill: Callable,
	validate_motif: Callable
) -> void:
	var optional := [GRANT_MOTIF_FIELD, GRANT_RETIRES_FIELD]
	if not ContractChecks.shape(payload, ["actor", "skill"], optional, where, errors):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	if payload.has("skill"):
		validate_skill.call(payload["skill"], "%s.skill" % where, errors)
	_validate_grant_retires(payload, where, errors)
	if not payload.has(GRANT_MOTIF_FIELD):
		return
	var motif_where := "%s.%s" % [where, GRANT_MOTIF_FIELD]
	var motif: Variant = payload[GRANT_MOTIF_FIELD]
	validate_motif.call(motif, motif_where, errors)
	var skill: Variant = payload.get("skill")
	if not (motif is Dictionary and skill is Dictionary):
		return
	var motif_id: Variant = motif.get("id")
	var trigger: Variant = skill.get("trigger")
	if typeof(motif_id) != TYPE_STRING or typeof(trigger) != TYPE_STRING:
		return
	if motif_id != trigger:
		errors.append("%s.id: %s" % [motif_where, GRANT_MOTIF_ID_MISMATCH])


## `grant.retires` (RFC 0015 S4): one or two unique non-empty skill ids, none of them
## the granted skill's own id (`GRANT_RETIRES_SELF`, a cross-field rule).
static func _validate_grant_retires(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has(GRANT_RETIRES_FIELD):
		return
	var retires_where := "%s.%s" % [where, GRANT_RETIRES_FIELD]
	var retires: Variant = payload[GRANT_RETIRES_FIELD]
	if typeof(retires) != TYPE_ARRAY:
		errors.append("%s: expected an array" % retires_where)
		return
	if retires.is_empty() or retires.size() > MAX_GRANT_RETIRES:
		errors.append("%s: between 1 and %d skill ids" % [retires_where, MAX_GRANT_RETIRES])
	if not _unique_non_empty_strings(retires, GRANT_RETIRES_DUPLICATE, retires_where, errors):
		return
	var skill: Variant = payload.get("skill")
	if typeof(skill) != TYPE_DICTIONARY:
		return
	var skill_id: Variant = skill.get("id")
	if typeof(skill_id) == TYPE_STRING and retires.has(skill_id):
		errors.append("%s: %s" % [retires_where, GRANT_RETIRES_SELF])


## Whether `ids` is made of non-empty strings, each once; the first failure is
## appended, a repeat as `duplicate_code`, and stops the check, as
## `_validate_kept_skills` does.
static func _unique_non_empty_strings(
	ids: Array, duplicate_code: String, where: String, errors: Array
) -> bool:
	var seen := {}
	for entry in ids:
		if typeof(entry) != TYPE_STRING or entry.is_empty():
			errors.append("%s: expected non-empty strings" % where)
			return false
		if seen.has(entry):
			errors.append("%s: %s" % [where, duplicate_code])
			return false
		seen[entry] = true
	return true


## The actor reached a level and wants candidates to pick from (#141).
static func _validate_link_offer_request(payload: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		payload, ["actor", "level", OFFER_ID_FIELD, "prefetch"], [], where, errors
	):
		return
	ContractChecks.non_empty_string(payload, "actor", where, errors)
	ContractChecks.integer(payload, "level", 1.0, where, errors)
	ContractChecks.non_empty_string(payload, OFFER_ID_FIELD, where, errors)
	ContractChecks.bool_value(payload, "prefetch", where, errors)


## The candidates one offer_request produced, and, for RFC 0015 S4, the optional
## `evolve` (held skill ids) and `fuse` (held `[elder, younger]` pairs) the menu may
## offer. `exhausted` is true exactly when there are no candidates, no `evolve` and
## no `fuse`, so an empty offer reads as an answer rather than a gap.
static func _validate_link_offer(
	payload: Variant, where: String, errors: Array, validate_skill: Callable
) -> void:
	if not ContractChecks.shape(
		payload,
		[OFFER_ID_FIELD, OFFER_CANDIDATES_FIELD, OFFER_EXHAUSTED_FIELD],
		[OFFER_EVOLVE_FIELD, OFFER_FUSE_FIELD],
		where,
		errors
	):
		return
	ContractChecks.non_empty_string(payload, OFFER_ID_FIELD, where, errors)
	ContractChecks.bool_value(payload, OFFER_EXHAUSTED_FIELD, where, errors)
	_validate_offer_evolve(payload, where, errors)
	_validate_offer_fuse(payload, where, errors)
	if not payload.has(OFFER_CANDIDATES_FIELD):
		return
	var candidates: Variant = payload[OFFER_CANDIDATES_FIELD]
	if typeof(candidates) != TYPE_ARRAY:
		errors.append("%s.candidates: expected an array" % where)
		return
	if candidates.size() > MAX_OFFER_CANDIDATES:
		errors.append("%s.candidates: at most %d candidates" % [where, MAX_OFFER_CANDIDATES])
	for index in candidates.size():
		validate_skill.call(candidates[index], "%s.candidates[%d]" % [where, index], errors)
	if typeof(payload.get(OFFER_EXHAUSTED_FIELD)) != TYPE_BOOL:
		return
	var nothing_offered: bool = (
		candidates.is_empty()
		and not payload.has(OFFER_EVOLVE_FIELD)
		and not payload.has(OFFER_FUSE_FIELD)
	)
	if payload[OFFER_EXHAUSTED_FIELD] != nothing_offered:
		(
			errors
			. append(
				(
					"%s: exhausted is true exactly when candidates, evolve and fuse are all empty or absent"
					% where
				)
			)
		)


## An offer's `evolve`: one to `MAX_OFFER_CANDIDATES` held skill ids, none repeated.
static func _validate_offer_evolve(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has(OFFER_EVOLVE_FIELD):
		return
	var evolve_where := "%s.%s" % [where, OFFER_EVOLVE_FIELD]
	var evolve: Variant = payload[OFFER_EVOLVE_FIELD]
	if typeof(evolve) != TYPE_ARRAY:
		errors.append("%s: expected an array" % evolve_where)
		return
	if evolve.is_empty() or evolve.size() > MAX_OFFER_CANDIDATES:
		errors.append("%s: between 1 and %d skills" % [evolve_where, MAX_OFFER_CANDIDATES])
	_unique_non_empty_strings(evolve, OFFER_ENTRY_DUPLICATE, evolve_where, errors)


## An offer's `fuse`: one to `MAX_OFFER_CANDIDATES` pairs, none repeated. The same
## pair in reverse order is not a repeat, because a pair is ordered elder first.
static func _validate_offer_fuse(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has(OFFER_FUSE_FIELD):
		return
	var fuse_where := "%s.%s" % [where, OFFER_FUSE_FIELD]
	var fuse: Variant = payload[OFFER_FUSE_FIELD]
	if typeof(fuse) != TYPE_ARRAY:
		errors.append("%s: expected an array" % fuse_where)
		return
	if fuse.is_empty() or fuse.size() > MAX_OFFER_CANDIDATES:
		errors.append("%s: between 1 and %d pairs" % [fuse_where, MAX_OFFER_CANDIDATES])
	var seen: Array = []
	for index in fuse.size():
		_validate_fuse_pair(fuse[index], "%s[%d]" % [fuse_where, index], errors)
		if seen.has(fuse[index]):
			errors.append("%s: %s" % [fuse_where, OFFER_ENTRY_DUPLICATE])
			return
		seen.append(fuse[index])


## One fuse pair, an offer's entry or a pick's `fuse_ids`: exactly two distinct
## non-empty skill ids, elder first (RFC 0015 S4).
static func _validate_fuse_pair(pair: Variant, where: String, errors: Array) -> void:
	if typeof(pair) != TYPE_ARRAY:
		errors.append("%s: expected an array" % where)
		return
	if pair.size() != 2:
		errors.append("%s: expected exactly two skill ids" % where)
	for entry in pair:
		if typeof(entry) != TYPE_STRING or entry.is_empty():
			errors.append("%s: expected non-empty strings" % where)
			return
	if pair.size() == 2 and pair[0] == pair[1]:
		errors.append("%s: %s" % [where, FUSE_PAIR_REPEATS_SKILL])


## Exactly one outcome for an offer: the candidate taken (`skill_id`), one listed
## `evolve` skill (`evolve_id`), one listed `fuse` pair (`fuse_ids`), or a decline.
static func _validate_link_offer_choice(payload: Variant, where: String, errors: Array) -> void:
	var optional := [
		OFFER_CHOICE_SKILL_ID_FIELD,
		OFFER_CHOICE_DECLINED_FIELD,
		OFFER_CHOICE_EVOLVE_ID_FIELD,
		OFFER_CHOICE_FUSE_IDS_FIELD,
	]
	if not ContractChecks.shape(payload, [OFFER_ID_FIELD], optional, where, errors):
		return
	ContractChecks.non_empty_string(payload, OFFER_ID_FIELD, where, errors)
	ContractChecks.non_empty_string(payload, OFFER_CHOICE_SKILL_ID_FIELD, where, errors)
	ContractChecks.non_empty_string(payload, OFFER_CHOICE_EVOLVE_ID_FIELD, where, errors)
	if payload.has(OFFER_CHOICE_FUSE_IDS_FIELD):
		_validate_fuse_pair(payload[OFFER_CHOICE_FUSE_IDS_FIELD], "%s.fuse_ids" % where, errors)
	ContractChecks.bool_value(payload, OFFER_CHOICE_DECLINED_FIELD, where, errors)
	var declined: Variant = payload.get(OFFER_CHOICE_DECLINED_FIELD, false)
	if typeof(declined) != TYPE_BOOL:
		return
	var outcomes := int(payload.has(OFFER_CHOICE_SKILL_ID_FIELD))
	outcomes += int(payload.has(OFFER_CHOICE_EVOLVE_ID_FIELD))
	outcomes += int(payload.has(OFFER_CHOICE_FUSE_IDS_FIELD)) + int(declined)
	if outcomes != 1:
		errors.append("%s: names exactly one of skill_id, evolve_id, fuse_ids or declined" % where)


## An oracle-to-game report of where one offer stands (RFC 0012 S5). `latency_ms`
## is optional and never null, so a null is "expected an integer" like any other
## non-integer. `ContractChecks.integer` takes a floor and no ceiling, so the
## ceiling is checked here by hand, as `_validate_backlash_duration` does.
static func _validate_link_offer_status(payload: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(payload, [OFFER_ID_FIELD, "state"], ["latency_ms"], where, errors):
		return
	ContractChecks.non_empty_string(payload, OFFER_ID_FIELD, where, errors)
	ContractChecks.enum_value(payload, "state", OFFER_STATUS_STATES, where, errors)
	ContractChecks.integer(payload, "latency_ms", 0.0, where, errors)
	if (
		payload.has("latency_ms")
		and ContractChecks.is_integer(payload["latency_ms"])
		and payload["latency_ms"] > MAX_OFFER_STATUS_LATENCY_MS
	):
		errors.append("%s.latency_ms: exceeds %d" % [where, MAX_OFFER_STATUS_LATENCY_MS])
