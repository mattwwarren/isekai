class_name OracleHttp
extends RefCounted

## The one shared shape of every oracle HTTP call: the auth header, the
## success code, and how to build headers from a token. `FloorLoader` and
## `DecayClient` each talk to a different pair of routes, but both stand
## behind the same `X-Isekai-Token` secret (`core.auth.require_isekai_token`)
## and read the same success code back.

const AUTH_HEADER := "X-Isekai-Token"
const HTTP_OK := 200


## No token means no header at all, matching the oracle's own semantics for an
## empty `ORACLE_TOKEN`.
static func build_headers(token: String) -> PackedStringArray:
	if token.is_empty():
		return PackedStringArray()
	return PackedStringArray(["%s: %s" % [AUTH_HEADER, token]])
