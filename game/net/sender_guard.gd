class_name SenderGuard
extends RefCounted

## The authority's check that the peer sending an `any_peer` RPC owns the body
## the RPC would act on (#508). Proposed for D-AUTH in #508, not yet contract.
##
## Two shapes reach a body. A node bound to one body (`VerbController`) compares
## the remote sender with that body's `owner_peer_id`. A request that names an
## actor id resolves the body from the sender and refuses a mismatched claim. A
## refusal is a no-op on the authority, logged with `push_warning`, never a
## reply to the forging peer. Pure and static: it holds nothing and emits no
## Event.
##
## A sender id of 0 is a direct, non-RPC call, so it is the authority's own
## process and is trusted. `get_remote_sender_id()` reads 0 outside the RPC
## frame, so every caller reads it before any `await`.


## Whether `sender_id` is a remote peer other than the body's owner. A sender of
## 0 is a direct local call and never foreign.
static func is_foreign(sender_id: int, owner_peer_id: int) -> bool:
	return sender_id != 0 and sender_id != owner_peer_id


## For a node bound to one body: true when there is no body to act on (silently)
## or when the RPC now running on `node` was sent by a peer that does not own
## `body` (logged).
static func refuses_body(node: Node, body: Actor, site: String) -> bool:
	if body == null:
		return true
	var sender_id := node.multiplayer.get_remote_sender_id()
	if not is_foreign(sender_id, body.owner_peer_id):
		return false
	push_warning(refusal_line(site, sender_id, body.actor_id, body.owner_peer_id))
	return true


## For an RPC that names an actor id: `body` is the sender's own body, already
## resolved from `sender_id`. True when the sender has no body (silently: a
## dropped or despawned peer racing its last request) or when the id it named is
## not that body's (logged).
static func refuses_claim(
	body: Actor, claimed_actor_id: String, sender_id: int, site: String
) -> bool:
	if body == null:
		return true
	if body.actor_id == claimed_actor_id:
		return false
	push_warning(refusal_line(site, sender_id, claimed_actor_id, body.owner_peer_id))
	return true


## The one refusal log line. The resolved body is the node's own body for
## `refuses_body` and the sender's own body for `refuses_claim`. The named id is
## whatever the peer sent, so it is truncated and escaped before it is logged.
static func refusal_line(
	site: String, sender_id: int, named_actor_id: String, owner_peer_id: int
) -> String:
	return (
		"authority: refused %s: peer %d named %s, resolved body is owned by peer %d"
		% [site, sender_id, named_actor_id.left(64).c_escape(), owner_peer_id]
	)
