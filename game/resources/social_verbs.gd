class_name SocialVerbs

## The four social wedge verb names, spelled exactly once. `PlayerActor.WEDGE_ANGLES`,
## `PlayerActor.wedge_for_input()`, and `FeedbackParams.social_wedge_color()` all
## key off these constants instead of re-spelling the strings — a typo or
## rename in any one of the three used to compile clean and drift silently out
## of step, since `social_wedge_color()`'s own default branch swallows an
## unmatched verb by drawing it white.
##
## No `extends Resource`/`Node`: a `Resource` (`FeedbackParams`) and a `Node`
## script (`PlayerActor`) both need this, and neither owns the other, so the
## shared source is neither.
const PERSUADE := "persuade"
const INTIMIDATE := "intimidate"
const DECEIVE := "deceive"
const SOOTHE := "soothe"
