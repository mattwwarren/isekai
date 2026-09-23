class_name PlayerScreens
extends Node

## Where the local player's screens are looked up from.
##
## `PlayerLocalSurfaces`'s `_attach_*` methods add each screen under its own
## `CanvasLayer` child of the *actor*, so every lookup here is deliberately
## rooted at `_player` rather than at this node: a bare `get_node_or_null()`
## would resolve against this component's own empty child list and return
## `null` for every screen, silently, since the accessors are all null-checked
## by their callers.

@onready var _player := get_parent() as PlayerActor


func decay_screen() -> DecayScreen:
	return _player.get_node_or_null("DecayLayer/DecayScreen") as DecayScreen


func death_overlay() -> DeathOverlay:
	return _player.get_node_or_null("DeathLayer/DeathOverlay") as DeathOverlay


func run_event_screen() -> RunEventScreen:
	return _player.get_node_or_null("RunEventLayer/RunEventScreen") as RunEventScreen


func rebirth_screen() -> RebirthScreen:
	return _player.get_node_or_null("RebirthLayer/RebirthScreen") as RebirthScreen


func build_screen() -> BuildScreen:
	return _player.get_node_or_null("BuildLayer/BuildScreen") as BuildScreen


func warp_menu() -> WarpMenu:
	return _player.get_node_or_null("WarpMenu") as WarpMenu


func battle_action_menu() -> BattleActionMenu:
	return _player.get_node_or_null("BattleActionLayer/BattleActionMenu") as BattleActionMenu


func downed_panel() -> DownedPanel:
	return _player.get_node_or_null("DownedPanelLayer/DownedPanel") as DownedPanel


func teach_prompt() -> TeachPrompt:
	return _player.get_node_or_null("TeachPromptLayer/TeachPrompt") as TeachPrompt


func conversation_screen() -> ConversationScreen:
	return _player.get_node_or_null("ConversationLayer/ConversationScreen") as ConversationScreen


func game_over_screen() -> GameOverScreen:
	return _player.get_node_or_null("GameOverLayer/GameOverScreen") as GameOverScreen


func is_run_event_screen_open() -> bool:
	var screen := run_event_screen()
	return screen != null and screen.is_open()


func is_rebirth_screen_open() -> bool:
	var screen := rebirth_screen()
	return screen != null and screen.is_open()


func is_conversation_screen_open() -> bool:
	var screen := conversation_screen()
	return screen != null and screen.is_open()


func is_game_over_screen_open() -> bool:
	var screen := game_over_screen()
	return screen != null and screen.is_open()


func is_decay_screen_open() -> bool:
	var screen := decay_screen()
	return screen != null and screen.visible


## Returns the highest-priority local surface that should receive a phone tap.
## TouchControls lives on a later CanvasLayer than the ordinary menus, so it
## cannot rely on Godot's normal GUI dispatch: it asks this registry first and
## forwards the tap to the existing Button/LineEdit instead. The order mirrors
## the explicit CanvasLayer priorities and the attachment order in
## PlayerLocalSurfaces.
func active_touch_surface() -> Control:
	if _player == null or not is_instance_valid(_player):
		return null
	for path in [
		"GameOverLayer/GameOverScreen",
		"OriginLayer/IntroSequence",
		"OriginLayer/OriginScreen",
		"ConversationLayer/ConversationScreen",
		"LevelUpLayer/LevelUpScreen",
		"BuildLayer/BuildScreen",
		"RebirthLayer/RebirthScreen",
		"RunEventLayer/RunEventScreen",
		"DecayLayer/DecayScreen",
		"DeathLayer/DeathOverlay",
		"WarpMenu",
	]:
		var candidate := _player.get_node_or_null(path) as Control
		if candidate != null and candidate.visible:
			return candidate
	return null
