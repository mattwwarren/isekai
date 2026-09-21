class_name PlayerSocialAim
extends Node

## The social radial's aim, as local input state: whether the menu is held, and
## which of its four wedges the stick is pointing at. None of it is body state —
## it is not in the scene's replication config, and only the owning peer ever
## writes it — so it lives beside `PlayerCameraRig` and `PlayerLocalSurfaces`
## rather than on the replicated actor.
##
## No back-reference to the actor: this is pure state plus one `Input` read, and
## `PlayerActor` owns the poll that feeds it `_movement_input()`.

## The radial's four wedges while `social_menu` is held, as the angle each one
## is drawn at — the menu *is* the movement stick, redirected, so up is
## persuade, right intimidate, and so round. Godot's +y runs down the screen, so
## up is the negative quarter-turn. Keyed off `SocialVerbs` rather than spelled
## out here — see that file for why.
const WEDGE_ANGLES := {
	SocialVerbs.PERSUADE: -PI * 0.5,
	SocialVerbs.INTIMIDATE: 0.0,
	SocialVerbs.DECEIVE: PI * 0.5,
	SocialVerbs.SOOTHE: PI,
}
## How far the stick has to leave centre before it counts as an aim. Below it
## the menu is open with nothing selected, which is what makes releasing on
## nothing a cancel rather than a coin flip between two wedges.
const SOCIAL_AIM_DEAD_ZONE := 0.2

var menu_open := false

var _wedge := ""


## Which wedge an aim vector selects, or "" for none. Dominant axis wins, and a
## dead heat between them resolves vertical — so a perfect diagonal still lands
## on exactly one wedge rather than on whichever comparison happened to run
## first.
static func wedge_for_input(vector: Vector2) -> String:
	if vector.length() < SOCIAL_AIM_DEAD_ZONE:
		return ""
	if absf(vector.x) > absf(vector.y):
		return SocialVerbs.INTIMIDATE if vector.x > 0.0 else SocialVerbs.SOOTHE
	return SocialVerbs.DECEIVE if vector.y > 0.0 else SocialVerbs.PERSUADE


## The radial as one step: while the menu is held the aim only moves the
## selection, and the verb fires on release — so a mis-tap can be aimed off
## before letting go, and releasing on nothing cancels. Returns the verb to
## fire, or "".
##
## Kept apart from `Input` and from the RPC that carries the verb, the same split
## `EnemySquare.tick()` uses, so a headless suite can drive the mechanic without
## a multiplayer peer to make `_physics_process` run.
func update_aim(aim: Vector2) -> String:
	if menu_open:
		_wedge = wedge_for_input(aim)
		return ""
	var fired := _wedge
	_wedge = ""
	return fired


## What the drawn menu reads, and the only two things about it a headless run can
## see.
func aimed_wedge() -> String:
	return _wedge


func is_menu_visible() -> bool:
	return menu_open


## Held rather than tapped: the radial menu is open for as long as the key is
## down, and the social verb fires from the menu's selection.
func is_menu_held() -> bool:
	return Input.is_action_pressed("social_menu")
