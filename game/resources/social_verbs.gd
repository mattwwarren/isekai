class_name SocialVerbs

## The four social wedge verb names, spelled exactly once. `PlayerSocialAim.WEDGE_ANGLES`,
## `PlayerSocialAim.wedge_for_input()`, and `FeedbackParams.social_ring_duration_ms()` all
## key off these constants instead of re-spelling the strings — a typo or
## rename in any one of the three used to compile clean and drift silently out
## of step.
##
## No `extends Resource`/`Node`: a `Resource` (`FeedbackParams`) and a `Node`
## script (`PlayerActor`) both need this, and neither owns the other, so the
## shared source is neither.
const PERSUADE := "persuade"
const INTIMIDATE := "intimidate"
const DECEIVE := "deceive"
const SOOTHE := "soothe"
