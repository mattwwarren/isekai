extends GdUnitTestSuite

# Observe already bought a 20s reveal, but nothing on screen said the mark had
# landed — so a player who pressed it had no way to tell a spent verb from a
# refused one until a line happened to appear. The eye ring is that
# acknowledgement: a short pulse on the body that was marked, and nothing more.
#
# Its whole design constraint is that it is *not* the reveal. The two run on
# independent clocks — 300ms against 20s — and this suite pins that they cannot
# expire together, because a ring that outlived its own window would quietly
# become a second, wrong account of how long the reveal has left.

const _SLACK_MS := 120

var _player: PlayerActor
var _enemy: EnemySquare
var _watched: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = _spawn_quiet_enemy("enemy:marked", Vector2(40.0, 0.0))
	_watched = _spawn_quiet_enemy("enemy:watched", Vector2(90.0, 0.0))


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_fresh_observe_spawns_a_300ms_eye_ring_on_the_target() -> void:
	var params := _player.feedback_params
	var event: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("success")

	await _settle()

	var ring := _telegraph().active_eye_ring()
	(
		assert_object(ring)
		. override_failure_message("a landed observe has to acknowledge itself on the marked body")
		. is_not_null()
	)
	assert_int(ring.duration_ms).is_equal(params.eye_ring_duration_ms)

	await _wait_ms(params.eye_ring_duration_ms + _SLACK_MS)

	(
		assert_object(_telegraph().active_eye_ring())
		. override_failure_message("the ring is an acknowledgement, not the reveal window itself")
		. is_null()
	)


## The independence the ring's whole design turns on. Built the same way
## `test_attention_line.gd` builds its own geometry cases — an observer, a
## marked square, and something that square is attending to — so both suites
## read the reveal through the same query.
func test_the_eye_ring_expires_well_before_the_20s_reveal_line() -> void:
	var params := _player.feedback_params
	var line := _attach_attention_line()
	_player.verb_controller.resolve("observe", {"target": _enemy})
	_enemy.attention_id = _watched.actor_id

	await _settle()

	assert_object(_telegraph().active_eye_ring()).is_not_null()
	assert_array(line.visible_segments()).has_size(1)

	await _wait_ms(params.eye_ring_duration_ms + _SLACK_MS)

	(
		assert_object(_telegraph().active_eye_ring())
		. override_failure_message("the ring's own 300ms has to close on its own clock")
		. is_null()
	)
	(
		assert_array(line.visible_segments())
		. override_failure_message("the 20s reveal must outlive the ring that announced it")
		. has_size(1)
	)


## Mirrors `test_a_fresh_observe_renews_an_already_running_local_countdown` in
## `test_attention_line.gd`, against the ring's own fresh-mark detection. The
## raw deadline is poked directly rather than re-resolving the verb, because
## observe's own 800ms cooldown would refuse a second press inside the ring's
## 300ms window — the same idiom that suite uses to fake a fresh mark.
func test_a_second_observe_mid_ring_re_arms_it() -> void:
	_player.verb_controller.resolve("observe", {"target": _enemy})

	await _settle()

	var first_until: int = _telegraph().active_eye_ring().until_ms

	# A distinctly different ttl from the one `_observe()` wrote, so the raw
	# value differs even if both marks land in the same millisecond.
	_enemy.observed_by[_player.actor_id] = Time.get_ticks_msec() + 45000

	await _settle()

	var ring := _telegraph().active_eye_ring()
	(
		assert_object(ring)
		. override_failure_message("a fresh mark has to re-announce itself")
		. is_not_null()
	)
	(
		assert_int(ring.until_ms)
		. override_failure_message(
			"a second observe re-arms the ring, it does not ride the old one"
		)
		. is_greater(first_until)
	)


func test_no_eye_ring_when_nothing_has_been_observed() -> void:
	await _settle()

	(
		assert_object(_telegraph().active_eye_ring())
		. override_failure_message("a body nobody has marked announces nothing")
		. is_null()
	)


func _telegraph() -> VerbTelegraphComponent:
	return _enemy.verb_telegraph_component


## The line is attached in code on the owning player's own client, never baked
## into the replicated scene — the same construction `PlayerActor` uses, so this
## suite exercises the real one rather than a stand-in.
func _attach_attention_line() -> AttentionLine:
	var line := AttentionLine.new()
	line.name = "AttentionLine"
	line.owner_actor = _player
	line.ttl_ms = _player.verb_controller.social_params.observed_by_ttl_ms
	_player.add_child(line)
	return line


## `_physics_process` is the only thing driving `EnemySquare.tick()`, so
## switching it off leaves the body fully intact as a target while making the
## real frames this suite waits out deterministic.
func _spawn_quiet_enemy(actor_id: String, offset: Vector2) -> EnemySquare:
	var enemy := auto_free(TestSupport.make_enemy(actor_id)) as EnemySquare
	add_child(enemy)
	enemy.set_physics_process(false)
	enemy.global_position = _player.global_position + offset
	return enemy


## Three frames, the same wait `test_hit_feedback.gd` uses: the telegraph
## component diffs `observed_by` in its own `_process`, which runs after the
## actor's, so a mark landed between frames needs more than one tick to reach
## the ring.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _wait_ms(milliseconds: int) -> void:
	await get_tree().create_timer(milliseconds / 1000.0).timeout
