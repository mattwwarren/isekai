class_name LinkCapabilities
extends RefCounted

## What the oracle on the current socket has said it can read, and the frames
## that wait on it (RFC 0012 proposal, #739). Each side of the link lists on its
## `hello` what it can read (`hello.capabilities`): this game lists
## `shape_effect`, a grant or offer whose skill carries a shape,
## `mined_motif`, a grant carrying the document of its mined trigger (#781), and
## `skill_proficiency`, a refresh carrying its skills' proficiency (#784), and
## the oracle lists `world_shaped`. This game also lists `grant_report` (#786),
## the one member that says what it will send rather than what it reads: a
## `grant_report` for every grant it is sent. No `REQUIRES` line gates it, since
## an oracle that predates the member refuses the whole hello. It lists
## `offer_entries` (#1015) too, a reader like the first three: it gates what the
## oracle emits (evolve and fuse entries), not a frame the game writes, so it has
## no `REQUIRES` line either. It lists `offer_upgrade` and `skill_xp` (#1066, B1)
## last, two more readers: the skill offer renders a candidate's `upgrade`, and
## the skill-offer gate reads a refresh's `skill_xp`. Neither has a `REQUIRES`
## line, and their order is fixture `194`'s.
##
## A frame named in `REQUIRES` is written only once the oracle has listed the
## capability it maps to on this socket; `OracleLink._flush`, the one transmit
## point, asks `permits` for every frame, a fresh one and a replayed one alike.
## A later gated frame is one line in `REQUIRES`. Per link session, like the
## socket: `OracleLink` resets it whenever the socket opens, drops or shuts
## down, so a new session starts with nothing advertised, and the oracle's next
## `hello` says again what it reads.
##
## Also the per-seq record of which skipped frames were already logged, so a
## skip is logged once however many flushes see it, a flush cut short by a
## failed write included.

## What this game can read, and that it reports its grants, sent on every hello.
## `CAPABILITY_OFFER_ENTRIES` is listed because the game validates the evolve
## and fuse entries (RFC 0015 S4) and B6 (#985) renders them, even an
## evolve-only or fuse-only offer (#1015). Without it the oracle's capability
## filter would withhold those entries from this game.
## `CAPABILITY_OFFER_UPGRADE` is listed because the skill offer renders an offer
## candidate's `upgrade` (RFC 0017 S1) as an evolve or fuse card (#1066). Without
## it the oracle would never send one, which a build that cannot read `upgrade`
## must not be sent. `CAPABILITY_SKILL_XP` is listed because the skill-offer gate
## reads a refresh's `skill_xp` (RFC 0017 A2). There is no `placed` member: that
## frame has no gate (`contract/README.md`, "Placed attributes").
const ADVERTISED := [
	ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
	ContractLinkChecks.CAPABILITY_MINED_MOTIF,
	ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
	ContractLinkChecks.CAPABILITY_GRANT_REPORT,
	ContractLinkChecks.CAPABILITY_OFFER_ENTRIES,
	ContractLinkChecks.CAPABILITY_OFFER_UPGRADE,
	ContractLinkChecks.CAPABILITY_SKILL_XP,
]
## Frame type to the capability the oracle must have advertised for it to be written.
const REQUIRES := {
	ContractLinkChecks.TYPE_WORLD_SHAPED: ContractLinkChecks.CAPABILITY_WORLD_SHAPED,
}

## What this game build declares, `ADVERTISED` unless a suite models an older
## build. Not touched by `reset`: it describes the build, not the session.
var advertised: Array = ADVERTISED.duplicate()
var _oracle: Array = []
var _logged: Dictionary = {}


## Takes what the oracle's hello lists, already held to the contract by
## `ContractLoader.validate`. A hello without the field advertises nothing, and
## replaces whatever an earlier hello on this socket listed.
func note_oracle_hello(payload: Dictionary) -> void:
	_oracle = (payload.get("capabilities", []) as Array).duplicate()


## A new link session: nothing advertised, nothing logged.
func reset() -> void:
	_oracle = []
	_logged.clear()


## Whether a frame of `frame_type` may be written to the current socket.
func permits(frame_type: String) -> bool:
	if not REQUIRES.has(frame_type):
		return true
	return _oracle.has(REQUIRES[frame_type])


## The `capabilities` value this game's hello carries.
func hello_field() -> Array:
	return advertised.duplicate()


## Whether this game reports every grant it is sent (#786): it declares
## `grant_report`, so it sends one, whatever the oracle listed.
func reports_grants() -> bool:
	return advertised.has(ContractLinkChecks.CAPABILITY_GRANT_REPORT)


## True the first time the frame at `seq` is skipped in this session, so its
## skip is logged once.
func note_withheld(seq: int) -> bool:
	if _logged.has(seq):
		return false
	_logged[seq] = true
	return true


## The seqs whose skip was logged this session, oldest first.
func logged_withheld() -> Array:
	return _logged.keys()
