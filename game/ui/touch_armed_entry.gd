class_name TouchArmedEntry
extends RefCounted

## The touch surface's entry to the Armed screen (RFC 0016 B2): the one "armed"
## circle, which toggles the screen as the desktop key does. Kept out of
## `TouchControls`, which is at its line ceiling, shaped like `TouchInfusion`. It
## never reads `TouchControls`, so no load cycle forms.

const ACTION := "armed_menu"
const LABEL := "Armed"


## Opens the player's Armed screen, or closes it when it is open.
static func toggle(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var screen := player.screens.armed_screen()
	if screen != null:
		screen.toggle()


## Toggles the screen a local-menu button names: the build or warp screen, or the Armed screen.
static func toggle_local(player: PlayerActor, action: String) -> void:
	if player == null or not is_instance_valid(player):
		return
	if action == "build_menu":
		var build := player.screens.build_screen()
		if build != null:
			build.toggle()
	elif action == "warp_menu":
		var warp := player.screens.warp_menu()
		if warp != null:
			warp.toggle()
	elif action == ACTION:
		toggle(player)
