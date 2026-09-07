class_name PhysicsLayers
extends RefCounted

## The two collision bits this game has, as ids rather than as the engine
## default every `CollisionObject2D` in the tree was silently sitting on. A
## dodge has to stop colliding with bodies without also stopping colliding with
## the room it is rolling across (#86), and that is only expressible once the
## two are separate bits.
##
## Placed and shaped like `HeightLayer`: a small file of pure ids for one axis,
## rather than the same constants copied onto every class that happens to sit on
## that axis.

## Rooms and corridors. Godot's own default bit, which is what every
## `StaticBody2D` the floor builder emits already sits on -- so nothing about
## the walls has to change for the split.
const WALL := 1
## Every `Actor`: players, enemies and NPCs alike. A body, not a boundary.
const ACTOR := 2
## Both bits together -- what a query has to collide with to see everything
## solid, actor and wall alike, so the two call sites that need exactly that
## spell one name rather than the same bitwise-OR twice.
const ACTOR_AND_WALL := ACTOR | WALL
