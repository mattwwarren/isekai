class_name LinkCapabilities
extends RefCounted

## What the oracle on the current socket has said it can read, and the frames
## that wait on it (RFC 0012 proposal, #739). Each side of the link lists on its
## `hello` what it can read (`hello.capabilities`): this game lists
## `shape_effect`, a grant or offer whose skill carries a shape,
## `mined_motif`, a grant carrying the document of its mined trigger (#781), and
## `skill_proficiency`, a refresh carrying its skills' proficiency (#784), and
## the oracle lists `world_shaped`.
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

## What this game can read, sent on every hello.
const ADVERTISED := [
	ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
	ContractLinkChecks.CAPABILITY_MINED_MOTIF,
	ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
]
## Frame type to the capability the oracle must have advertised for it to be written.
const REQUIRES := {
	ContractLinkChecks.TYPE_WORLD_SHAPED: ContractLinkChecks.CAPABILITY_WORLD_SHAPED,
}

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
	return ADVERTISED.duplicate()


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
