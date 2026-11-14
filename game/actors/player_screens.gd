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

## The false bottom's question (D-BOTTOM), named once for the lookup and the
## touch-surface list below.
const BOTTOM_SCREEN_PATH := "BottomLayer/BottomScreen"
## The account from above (RFC 0010 B2), named once for the lookup and the
## touch-surface list below.
const ACCOUNT_SCREEN_PATH := "AccountLayer/AccountScreen"
## The armed list (RFC 0016 B2), named once for the lookup and the touch-surface list.
const ARMED_SCREEN_PATH := "ArmedLayer/ArmedScreen"

@onready var _player := get_parent() as PlayerActor


func death_overlay() -> DeathOverlay:
	return _player.get_node_or_null("DeathLayer/DeathOverlay") as DeathOverlay


func run_event_screen() -> RunEventScreen:
	return _player.get_node_or_null("RunEventLayer/RunEventScreen") as RunEventScreen


func build_screen() -> BuildScreen:
	return _player.get_node_or_null("BuildLayer/BuildScreen") as BuildScreen


func warp_menu() -> WarpMenu:
	return _player.get_node_or_null("WarpMenu") as WarpMenu


func battle_action_menu() -> BattleActionMenu:
	return _player.get_node_or_null("BattleActionLayer/BattleActionMenu") as BattleActionMenu


func downed_panel() -> DownedPanel:
	return _player.get_node_or_null("DownedPanelLayer/DownedPanel") as DownedPanel


func break_status() -> BreakStatus:
	return _player.get_node_or_null("BreakStatusLayer/BreakStatus") as BreakStatus


func teach_prompt() -> TeachPrompt:
	return _player.get_node_or_null("TeachPromptLayer/TeachPrompt") as TeachPrompt


func conversation_screen() -> ConversationScreen:
	return _player.get_node_or_null("ConversationLayer/ConversationScreen") as ConversationScreen


func game_over_screen() -> GameOverScreen:
	return _player.get_node_or_null("GameOverLayer/GameOverScreen") as GameOverScreen


func bottom_screen() -> BottomScreen:
	return _player.get_node_or_null(BOTTOM_SCREEN_PATH) as BottomScreen


func is_bottom_screen_open() -> bool:
	var screen := bottom_screen()
	return screen != null and screen.is_open()


func account_screen() -> AccountScreen:
	return _player.get_node_or_null(ACCOUNT_SCREEN_PATH) as AccountScreen


func is_account_screen_open() -> bool:
	var screen := account_screen()
	return screen != null and screen.is_open()


func armed_screen() -> ArmedScreen:
	return _player.get_node_or_null(ARMED_SCREEN_PATH) as ArmedScreen


func is_armed_screen_open() -> bool:
	var screen := armed_screen()
	return screen != null and screen.is_open()


func is_run_event_screen_open() -> bool:
	var screen := run_event_screen()
	return screen != null and screen.is_open()


func is_conversation_screen_open() -> bool:
	var screen := conversation_screen()
	return screen != null and screen.is_open()


func is_game_over_screen_open() -> bool:
	var screen := game_over_screen()
	return screen != null and screen.is_open()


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
		PlayerLocalSurfaces.ORIGIN_INTRO_PATH,
		PlayerLocalSurfaces.ORIGIN_SCREEN_PATH,
		PlayerActor.TAUNT_CARD_PATH,
		"ConversationLayer/ConversationScreen",
		BOTTOM_SCREEN_PATH,
		ACCOUNT_SCREEN_PATH,
		ARMED_SCREEN_PATH,
		"LevelUpLayer/LevelUpScreen",
		"BuildLayer/BuildScreen",
		"RunEventLayer/RunEventScreen",
		"DeathLayer/DeathOverlay",
		"WarpMenu",
	]:
		var candidate := _player.get_node_or_null(path) as Control
		if candidate != null and candidate.visible:
			return candidate
	return null
