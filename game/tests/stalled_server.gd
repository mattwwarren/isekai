class_name StalledServer
extends RefCounted

## A loopback host that accepts a connection and never answers (#498, #510), so a
## request is genuinely in flight until its own timeout fires. Shared by every
## suite that asserts a stated maximum wait. Lives apart from `TestSupport` so
## that file stays under gdlint's `max-file-lines`.

var _server: TCPServer = null
var _peers: Array[StreamPeerTCP] = []


## Listens on a port the OS chose and returns it, or -1 on bind failure — the
## caller asserts, as `NodeLoopback.connect_peers` leaves it to its caller.
func listen() -> int:
	_server = TCPServer.new()
	if _server.listen(0, "127.0.0.1") != OK:
		return -1
	return _server.get_local_port()


## Takes every connection waiting in the backlog and holds it open and
## unanswered. Without `take_connection()` the server never counts a connection
## at all. Returns the number of connections held so far.
func drain() -> int:
	if _server != null:
		while _server.is_connection_available():
			_peers.append(_server.take_connection())
	return _peers.size()


## Drains first: a connection still in the backlog would otherwise read as a
## request that never arrived.
func connection_count() -> int:
	return drain()


## Idempotent, and safe on an instance that never listened.
func close() -> void:
	for peer in _peers:
		peer.disconnect_from_host()
	_peers.clear()
	if _server != null:
		_server.stop()
	_server = null
