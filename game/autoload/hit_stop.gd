extends Node

## The one place allowed to freeze the picture on a landed hit.
##
## Deliberately NOT `Engine.time_scale` (R3): slowing the engine would slow the
## simulation every peer shares, which turns one client's hit into everyone
## else's rubber band. This stops the *local* client's viewport from drawing
## while the world underneath it keeps ticking at full rate — the freeze is a
## rendering fact, not a gameplay one, so it never crosses the wire.
##
## An autoload rather than per-actor state because there is exactly one viewport
## to arbitrate: two bodies struck in the same frame must not each independently
## disable and restore it, or the second one's restore cancels the first one's
## freeze.

## Test seam. `AUTO` asks `GameBootstrap`; the two forced values let a suite pin
## either answer without standing up a real bootstrap and binding a socket.
enum HeadlessOverride { AUTO, FORCE_SERVER, FORCE_CLIENT }

## Root node name `main.tscn` gives its `GameBootstrap`.
const BOOTSTRAP_NODE := "Main"

var headless_override := HeadlessOverride.AUTO
## Wall-clock deadline, the same convention the guard windows use. Public so a
## suite can back-date it rather than wait out a real 60ms.
var until_ms := 0
## How many times the freeze has been armed from cold. The assertion that two
## hits in one frame share one freeze is a statement about this counter.
var arm_count := 0
var last_duration_ms := 0

var _armed := false


## Polled rather than driven by a `SceneTreeTimer`: nothing here touches
## `Engine.time_scale`, so a per-frame deadline check is already exact, and it
## is the only version a suite can test by back-dating `until_ms`.
func _process(_delta: float) -> void:
	if _armed and Time.get_ticks_msec() >= until_ms:  # wall-clock: presentation
		_restore()


## Extends an in-flight freeze, never shortens one: a 30ms will hit landing
## inside a 120ms parry hold must not cut the parry's read short.
func trigger(duration_ms: int) -> void:
	if is_headless_server():
		return
	last_duration_ms = duration_ms
	until_ms = maxi(until_ms, Time.get_ticks_msec() + duration_ms)  # wall-clock: presentation
	if _armed:
		return
	_armed = true
	arm_count += 1
	_set_update_mode(RenderingServer.VIEWPORT_UPDATE_DISABLED)


func is_armed() -> bool:
	return _armed


## Null when nothing named `Main` is in the tree — true of every gdUnit4 suite,
## which has no bootstrap at all — and a body with no bootstrap over it is not a
## headless server, so the freeze still fires under test.
func is_headless_server() -> bool:
	match headless_override:
		HeadlessOverride.FORCE_SERVER:
			return true
		HeadlessOverride.FORCE_CLIENT:
			return false
	var bootstrap := get_tree().root.get_node_or_null(BOOTSTRAP_NODE) as GameBootstrap
	return bootstrap != null and bootstrap.is_headless_server()


## Back to a viewport that draws, whatever state a suite left it in.
func reset() -> void:
	headless_override = HeadlessOverride.AUTO
	until_ms = 0
	arm_count = 0
	last_duration_ms = 0
	_armed = false
	_set_update_mode(RenderingServer.VIEWPORT_UPDATE_WHEN_VISIBLE)


func _restore() -> void:
	_armed = false
	until_ms = 0
	_set_update_mode(RenderingServer.VIEWPORT_UPDATE_WHEN_VISIBLE)


func _set_update_mode(mode: RenderingServer.ViewportUpdateMode) -> void:
	var viewport := get_viewport()
	if viewport == null:
		return
	RenderingServer.viewport_set_update_mode(viewport.get_viewport_rid(), mode)
