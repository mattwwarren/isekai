class_name EnemyParams
extends Resource

## How the scripted square decides to come at you. Kept apart from VerbParams
## on purpose: `strike.range` is melee balance data shared by every actor, and
## reusing it as a detection radius would tie how far an enemy notices you to
## how far a sword reaches.

## Deliberately wider than any verb's reach, so an enemy across the arena still
## commits rather than standing still forever.
@export var aggro_range: float = 320.0
## A closing enemy is readable only if it is slower than the player can retreat.
@export var approach_speed_factor: float = 0.8
