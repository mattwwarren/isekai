class_name PlayerLocalSurfaces
extends Node

## Builds the local player's UI stack — every screen, menu, overlay and prompt
## that belongs to the peer actually holding the controller — and runs the
## origin flow's attach and teardown.
##
## Every surface is attached at runtime rather than baked into
## `player_actor.tscn`, because that scene is replicated to every peer: a menu
## sitting in it would ride each remote mirror too, and one player's own
## selection would be drawn on everybody else's screen. `PlayerActor._ready`
## calls `attach_all()` from inside its `is_local_player()` gate, and never from
## this node's own `_ready` — Godot refuses `add_child` on a parent whose
## children are still setting themselves up.
##
## The order `attach_all()` uses is load-bearing. CanvasLayers sharing a `layer`
## draw in tree order, so a surface attached later sits above the ones before
## it; only the game over screen (100) and the origin flow (90) state a
## priority explicitly. The taunt card needs none: it waits for every other
## modal to close before it opens, so attach order only has to put it over the
## HUD and the default-layer surfaces.
##
## Every tree operation is rooted at `_player`, never at this node. The surfaces
## must be children of the *actor*: `PlayerScreens` looks each one up from
## there, and a lookup rooted here would resolve against this component's own
## empty child list.

const RankWordPlacer := preload("res://actors/rank_word_placer.gd")

## The origin flow's layer, and the two lookups under it. This class creates the
## layer, so it owns the name; `PlayerScreens`, `PlayerActor` and the tests read
## the paths from here rather than spelling them again.
const ORIGIN_LAYER := "OriginLayer"
const ORIGIN_INTRO_PATH := ORIGIN_LAYER + "/IntroSequence"
const ORIGIN_SCREEN_PATH := ORIGIN_LAYER + "/OriginScreen"
## The persistent pool panel (RFC 0018 H1, #1082) and the lookup its tests use.
const POOL_PANEL_LAYER := "PoolPanelLayer"
const POOL_PANEL_PATH := POOL_PANEL_LAYER + "/PoolPanel"
const DEATH_LAYER := "DeathLayer"
const DEATH_OVERLAY_PATH := DEATH_LAYER + "/DeathOverlay"
const RUN_EVENT_LAYER := "RunEventLayer"
const RUN_EVENT_SCREEN_PATH := RUN_EVENT_LAYER + "/RunEventScreen"
const BUILD_LAYER := "BuildLayer"
const BUILD_SCREEN_PATH := BUILD_LAYER + "/BuildScreen"
const LEVEL_UP_LAYER := "LevelUpLayer"
const LEVEL_UP_SCREEN_PATH := LEVEL_UP_LAYER + "/LevelUpScreen"
const BATTLE_ACTION_LAYER := "BattleActionLayer"
const BATTLE_ACTION_MENU_PATH := BATTLE_ACTION_LAYER + "/BattleActionMenu"
const TURN_STRIP_LAYER := "TurnStripLayer"

@onready var _player := get_parent() as PlayerActor


## The whole local stack, in the order it must be attached in (later draws over earlier):
## the pool panel first, so every modal draws above it and it never covers one (H1); death
## and run event before build, as before; the battle bar before the build screen, so the
## build screen draws over the docked bar and its in-fight line, "You cannot place points
## during a fight.", stays readable (#1165); the bar is thereby also under level-up, which is
## harmless because the bar hides while a level-up is pending; then the turn strip, break
## status, downed, bottom, account, armed, conversation, teach, touch controls and taunt, and
## last the game over (100) and origin (90) layers, which state a priority. A build screen over
## the bar means the bar's mouse buttons are not clickable while build is open.
func attach_all() -> void:
	_attach_pool_panel()
	_attach_attention_line()
	_attach_weakness_readout()
	_attach_rank_word_placer()
	_attach_skill_notices()
	_attach_social_radial()
	_attach_strike_target_marker()
	_attach_warp_menu()
	_attach_death_overlay()
	_attach_run_event_screen()
	_attach_battle_action_menu()
	_attach_build_screen()
	_attach_level_up_screen()
	_attach_turn_strip()
	_attach_break_status()
	_attach_downed_panel()
	_attach_bottom_screen()
	_attach_account_screen()
	_attach_armed_screen()
	_attach_conversation_screen()
	_attach_teach_prompt()
	_attach_touch_controls()
	_attach_taunt_card()
	_attach_game_over_screen()
	_attach_origin_flow()


## A reveal that rode every replicated copy would show every player what every
## *other* player has observed, which is exactly what observe is supposed to be
## spent on.
func _attach_attention_line() -> void:
	var line := AttentionLine.new()
	line.name = "AttentionLine"
	line.owner_actor = _player
	_player.add_child(line)


## The line's twin: the word a reveal buys is the observer's own read of a body,
## so it is attached here for the same reason, right behind the line it sits
## beside, and never rides a replicated copy.
func _attach_weakness_readout() -> void:
	var readout := WeaknessReadout.new()
	readout.name = WeaknessReadout.NODE_NAME
	readout.owner_actor = _player
	_player.add_child(readout)


## The rank words belong to the bodies they name; where they can be read is this player's own
## screen's business (RFC 0021 B4).
func _attach_rank_word_placer() -> void:
	var placer := RankWordPlacer.new()
	placer.name = RankWordPlacer.NODE_NAME
	placer.owner_actor = _player
	_player.add_child(placer)


## The body's own proficiency steps and evolutions (#782). A plain `Node`, so its
## place in the order does not matter; local for the reason the two above are:
## a notice is this player's news, and a replicated copy would announce it to
## every peer.
func _attach_skill_notices() -> void:
	var notices := SkillNotices.new()
	notices.name = "SkillNotices"
	notices.owner_actor = _player
	_player.add_child(notices)


## And again for the radial: the menu is this player's own selection, so drawing
## it on every replicated copy would show the whole table what one player is
## about to say.
func _attach_social_radial() -> void:
	var menu := SocialRadialMenu.new()
	menu.name = "SocialRadialMenu"
	menu.owner_player = _player
	_player.add_child(menu)


## The ring on the body a strike would hit. Local-only, like the menu above, and
## named explicitly so the by-name lookup in the suite can find it.
func _attach_strike_target_marker() -> void:
	var marker := StrikeTargetMarker.new()
	marker.name = StrikeTargetMarker.NODE_NAME
	marker.owner_player = _player
	_player.add_child(marker)


## Where the local player has been is the local player's screen's business, so
## the menu is attached here rather than baked into the replicated scene every
## peer receives.
func _attach_warp_menu() -> void:
	var menu := WarpMenu.new()
	menu.name = "WarpMenu"
	menu.arena = Arena.containing(_player)
	menu.player = _player
	_player.add_child(menu)


## Under its own `CanvasLayer` rather than straight onto the body: a Control
## parented to a Node2D rides the camera's transform, and a full-screen dim that
## scaled with the square would not cover the screen at all.
func _attach_death_overlay() -> void:
	var layer := CanvasLayer.new()
	layer.name = DEATH_LAYER
	var overlay := DeathOverlay.new()
	overlay.name = "DeathOverlay"
	layer.add_child(overlay)
	_player.add_child(layer)


## The boss below's one line (D-TAUNT, RFC 0008 B2), in the opening's register:
## the world speaking, on its own `IntroSequence` so `_is_origin_open()` keeps
## meaning the opening alone. After every default-layer surface, touch controls
## included, so a modal that opens while it plays sits under it and one press
## answers the card first; before the two explicit layers, which it never shares
## the screen with.
func _attach_taunt_card() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TauntLayer"
	var card := IntroSequence.new()
	card.name = "TauntCard"
	layer.add_child(card)
	_player.add_child(layer)


## Last in the local UI stack and on an explicit high CanvasLayer: game over is
## terminal, so a lower build, combat, or conversation surface cannot
## remain interactive underneath it.
func _attach_game_over_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "GameOverLayer"
	layer.layer = 100
	var screen := GameOverScreen.new()
	screen.name = "GameOverScreen"
	screen.arena = Arena.containing(_player)
	layer.add_child(screen)
	_player.add_child(layer)


## The authority's local body gets the opening cards and the First Loan. A
## joining body gets the same First Loan directly once the authoritative
## per-body pending bit reaches it. The client renders and requests; the
## authority commits the answer.
##
## On its own high `CanvasLayer` for the reason the game-over screen is on one:
## the run has not started yet, so nothing underneath may be reachable. The
## intro is added after the screen so the cards draw over it while they play.
func _attach_origin_flow() -> void:
	var arena := Arena.containing(_player)
	if not _origin_flow_eligible(arena) or _player.get_node_or_null(ORIGIN_LAYER) != null:
		return
	var layer := CanvasLayer.new()
	layer.name = ORIGIN_LAYER
	layer.layer = 90
	var screen := OriginScreen.new()
	screen.name = "OriginScreen"
	screen.arena = arena
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)
	if arena.is_multiplayer_authority():
		var intro := IntroSequence.new()
		intro.name = "IntroSequence"
		intro.finished.connect(_on_intro_finished)
		layer.add_child(intro)
		intro.play()
	else:
		screen.open(_player)


## Attaches the origin flow the first time a loan is owed, and reopens its screen
## when one is owed again: a body reborn from its origin mid-run (D-LOAN, RFC
## 0007 B3) already has the layer from its first loan. The reopen goes straight
## to the question — the opening cards belong to the run's first moment only.
func ensure_origin_flow() -> void:
	var arena := Arena.containing(_player)
	if not _origin_flow_eligible(arena):
		return
	if _player.get_node_or_null(ORIGIN_LAYER) == null:
		_attach_origin_flow()
		return
	var intro := _player._intro_sequence()
	var screen := _player._origin_screen()
	if (
		screen == null
		or screen.is_open()
		or (intro != null and intro.is_playing())
		or _player.is_dead
		or _player.is_game_over
	):
		return
	screen.open(_player)


## Whether this body is owed the origin flow at all: there is an arena, the body
## is the local one, this peer may answer for the run (the authority, or a client
## on a connected ENet transport), and the loan is still pending. Shared by the
## first attach and the per-frame retry. It stops short of the "layer already
## exists" check on purpose: `ensure_origin_flow` must still pass this when the
## layer is there, to reopen the screen on a rebirth.
func _origin_flow_eligible(arena: Arena) -> bool:
	return (
		arena != null
		and _player.is_local_player()
		and (arena.is_multiplayer_authority() or _has_remote_origin_transport())
		and arena.run_state._origin_pending_for(_player)
	)


func _has_remote_origin_transport() -> bool:
	if not _player.multiplayer.has_multiplayer_peer():
		return false
	var peer := _player.multiplayer.multiplayer_peer
	return (
		peer is ENetMultiplayerPeer
		and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)


func _on_intro_finished() -> void:
	var screen := _player._origin_screen()
	if screen != null:
		screen.open(_player)


## A body that goes down before it answered gives the loan up. `is_targetable`
## should make this unreachable -- nothing may attack a run that has not begun --
## so this is the second line rather than the first: a question nobody can answer
## must still stop being asked, or every screen behind it stays unreachable.
func watch_origin_abandoned() -> void:
	if not _player.is_dead and not _player.is_game_over:
		return
	var layer := _player.get_node_or_null(ORIGIN_LAYER)
	if layer == null:
		return
	var intro := _player._intro_sequence()
	if intro != null and intro.is_playing():
		intro.skip()
	var screen := _player._origin_screen()
	if screen != null and screen.is_open():
		screen.close()
	var arena := Arena.containing(_player)
	if arena != null and arena.is_multiplayer_authority():
		arena.run_state._forgo_origin_for(_player)


func _attach_run_event_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = RUN_EVENT_LAYER
	var screen := RunEventScreen.new()
	screen.name = "RunEventScreen"
	screen.arena = Arena.containing(_player)
	layer.add_child(screen)
	_player.add_child(layer)


func _attach_build_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = BUILD_LAYER
	var screen := BuildScreen.new()
	screen.name = "BuildScreen"
	screen.arena = Arena.containing(_player)
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)


func _attach_level_up_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = LEVEL_UP_LAYER
	var screen := LevelUpScreen.new()
	screen.name = "LevelUpScreen"
	screen.arena = Arena.containing(_player)
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)


## The readable battle controls live on a CanvasLayer for the same reason as
## BuildScreen: a panel parented directly to the player's square would move with
## the camera. It is attached only to the local player, never to replicated
## copies.
func _attach_battle_action_menu() -> void:
	var layer := CanvasLayer.new()
	layer.name = BATTLE_ACTION_LAYER
	var menu := BattleActionMenu.new()
	menu.name = "BattleActionMenu"
	menu.arena = Arena.containing(_player)
	menu.player = _player
	layer.add_child(menu)
	_player.add_child(layer)


## First of the local stack, so every modal, the battle menu, the strip and the
## touch controls draw above it and it never covers them. Local only (D-SELF): a
## replicated copy would put one player's numbers on every screen. It hides the
## five over-body bars of this body, so the same number is not shown twice.
func _attach_pool_panel() -> void:
	var layer := CanvasLayer.new()
	layer.name = POOL_PANEL_LAYER
	var panel := PoolPanel.new()
	panel.name = "PoolPanel"
	panel.player = _player
	layer.add_child(panel)
	_player.add_child(layer)
	PoolPanel.hide_own_bars(_player)


## Above the battle panel and on its own CanvasLayer for the same reason. It
## ignores the mouse, so drawing over the panel never takes a click from it.
func _attach_turn_strip() -> void:
	var layer := CanvasLayer.new()
	layer.name = TURN_STRIP_LAYER
	var strip := TurnStrip.new()
	strip.name = "TurnStrip"
	strip.arena = Arena.containing(_player)
	strip.player = _player
	layer.add_child(strip)
	_player.add_child(layer)


## The break's own status line (#863), on its own CanvasLayer for the reason
## every other local surface is. Right after the strip, because it places itself
## under the strip's panel and must find it. Local only: the line is this
## player's own news, and a replicated copy would print it on every peer.
func _attach_break_status() -> void:
	var layer := CanvasLayer.new()
	layer.name = "BreakStatusLayer"
	var status := BreakStatus.new()
	status.name = "BreakStatus"
	status.player = _player
	status.turn_strip = _player.get_node_or_null(TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	layer.add_child(status)
	_player.add_child(layer)


## Beside the battle panel and on its own CanvasLayer for the same reason: a
## panel parented to the square would ride the camera. The two never show at
## once — a downed body is never in combat, since it is not targetable.
func _attach_downed_panel() -> void:
	var layer := CanvasLayer.new()
	layer.name = "DownedPanelLayer"
	var panel := DownedPanel.new()
	panel.name = "DownedPanel"
	panel.player = _player
	layer.add_child(panel)
	_player.add_child(layer)


## The false bottom's question (D-BOTTOM, RFC 0008 B3), on its own CanvasLayer for
## the reason every other local surface is. It waits out every other modal before
## it opens, so attach order only has to keep it under the taunt card, which
## waits for it in turn.
func _attach_bottom_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "BottomLayer"
	var screen := BottomScreen.new()
	screen.name = "BottomScreen"
	screen.arena = Arena.containing(_player)
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)


## The account from above (RFC 0010 B2), on its own CanvasLayer for the same
## reason. It waits out every other modal, so attach order only has to keep it
## under the taunt card and game over, which attach later.
func _attach_account_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "AccountLayer"
	var screen := AccountScreen.new()
	screen.name = "AccountScreen"
	screen.arena = Arena.containing(_player)
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)


func _attach_armed_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "ArmedLayer"
	var screen := ArmedScreen.new()
	screen.name = "ArmedScreen"
	screen.arena = Arena.containing(_player)
	screen.player = _player
	layer.add_child(screen)
	_player.add_child(layer)


func _attach_conversation_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "ConversationLayer"
	var screen := ConversationScreen.new()
	screen.name = "ConversationScreen"
	screen.arena = Arena.containing(_player)
	layer.add_child(screen)
	_player.add_child(layer)


## Attached after the conversation screen it points at, on its own CanvasLayer
## for the same reason every other local surface is: a prompt parented to the
## player's square would ride the camera.
func _attach_teach_prompt() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TeachPromptLayer"
	var prompt := TeachPrompt.new()
	prompt.name = "TeachPrompt"
	prompt.player = _player
	layer.add_child(prompt)
	_player.add_child(layer)


## Touch is an opt-in local surface: a desktop needs `--touch`, while a phone
## advertises itself through the display server. Like the camera rig and every
## other local UI, this is attached after the replicated player exists and
## never appears on a remote mirror.
func _attach_touch_controls() -> void:
	if not TouchControls.should_show(
		DisplayServer.is_touchscreen_available(), OS.get_cmdline_user_args()
	):
		return
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	var controls := TouchControls.new()
	controls.name = "TouchControls"
	controls.player = _player
	layer.add_child(controls)
	_player.add_child(layer)
	var battle_menu := _player.screens.battle_action_menu()
	if battle_menu != null:
		battle_menu.touch_controls_active = true
	var downed_panel := _player.screens.downed_panel()
	if downed_panel != null:
		downed_panel.touch_controls_active = true
	var teach_prompt := _player.screens.teach_prompt()
	if teach_prompt != null:
		teach_prompt.touch_controls_active = true
	# Order is load-bearing: the status strip's tap layer goes after the touch layer,
	# so its `_input` runs first and a tap on an entry is not taken by the controls
	# (RFC 0018 H2). No panel, no tap layer.
	var panel := _player.get_node_or_null(POOL_PANEL_PATH) as PoolPanel
	if panel != null and panel.status_strip() != null:
		TouchStatusTap.attach(_player, panel.status_strip())
