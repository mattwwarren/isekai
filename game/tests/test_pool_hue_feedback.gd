extends GdUnitTestSuite

# RFC 0018 H4 (#1086): the pool hue on numbers and on the colours that used to say which social
# verb was pressed. A damage number takes its colour from the pool it came off, so no other hue
# is possible; the four per-verb social colours are gone and nothing reads them; and the
# disposition colours on bodies and bars are untouched. Cost chips and the refusal flash have
# their own suites (`test_verb_cost_chips.gd`, `test_mana_gate_flash.gd`). No test here hits a
# model (D-LLM).

const _DELETED_COLOR_NAMES := [
	"social_persuade_color",
	"social_intimidate_color",
	"social_deceive_color",
	"social_soothe_color",
	"social_color(",
]

var _player: PlayerActor


func before_test() -> void:
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)


func after_test() -> void:
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Damage numbers -----------------------------------------------------------


func test_a_damage_number_takes_the_hue_of_the_pool_it_came_off() -> void:
	var expected := {"hp": UITokens.POOL_HP, "will": UITokens.POOL_WILL}
	for pool: String in expected:
		DamageNumbers.clear()
		DamageNumbers.request(_player, 7.0, pool)
		assert_int(DamageNumbers.live_count()).is_equal(1)
		var label := DamageNumbers.live_labels()[0]
		assert_str(str(label.get_meta("pool"))).is_equal(pool)
		TestSupport.assert_color(
			self, _label_color(label), expected[pool], "a %s number reads in its pool hue" % pool
		)


func test_every_live_pool_number_carries_one_of_the_two_pool_hues() -> void:
	DamageNumbers.request(_player, 3.0, "hp")
	DamageNumbers.request(_player, 4.0, "will")
	DamageNumbers.request_text(_player, "Rested.", UITokens.INK, 500)
	var seen := 0
	for label: Label in DamageNumbers.live_labels():
		if str(label.get_meta("pool")) == "death":
			continue
		seen += 1
		var color := _label_color(label)
		(
			assert_bool(
				color.is_equal_approx(UITokens.POOL_HP) or color.is_equal_approx(UITokens.POOL_WILL)
			)
			. override_failure_message("a pool number drew a colour that is no pool's hue")
			. is_true()
		)
	assert_int(seen).is_equal(2)


## A caller can no longer pass a colour: `request` takes the actor, the amount and the pool. A
## four-argument call would not compile, so the signature is read off the method list.
func test_request_takes_no_colour() -> void:
	var found := false
	for method: Dictionary in DamageNumbers.get_method_list():
		if method["name"] == "request":
			found = true
			assert_int((method["args"] as Array).size()).is_equal(3)
	assert_bool(found).is_true()


# --- The retired social colours -----------------------------------------------


func test_break_color_is_the_will_hue_except_for_a_hijack() -> void:
	var params := FeedbackParams.new()
	TestSupport.assert_color(
		self,
		params.break_color(SocialParams.CAUSE_HIJACK),
		params.hijack_color,
		"a hijack keeps its own colour"
	)
	for cause: String in ["", "persuade", "anything else"]:
		TestSupport.assert_color(
			self,
			params.break_color(cause),
			UITokens.POOL_WILL,
			"cause '%s' reads in the will hue" % cause
		)


func test_nothing_declares_or_reads_the_deleted_social_colours() -> void:
	var files: Array[String] = []
	SourceSweep.collect_files_with_suffix(
		"res://", ["res://addons", "res://tests"], [".gd", ".tres", ".tscn"], files
	)
	assert_int(files.size()).is_greater(100)
	var hits: Array[String] = []
	for path: String in files:
		var lines := FileAccess.get_file_as_string(path).split("\n")
		for index: int in lines.size():
			var code := SourceSweep.split_comment(lines[index])[0]
			for name: String in _DELETED_COLOR_NAMES:
				if code.contains(name):
					hits.append("%s:%d %s" % [path, index + 1, name])
	assert_array(hits).is_empty()

	var matcher := RegEx.create_from_string("^social_.*_color$")
	for property: Dictionary in FeedbackParams.new().get_property_list():
		(
			assert_object(matcher.search(str(property["name"])))
			. override_failure_message("FeedbackParams still has %s" % property["name"])
			. is_null()
		)


# --- What does not change -----------------------------------------------------


## The guard for the ticket's acceptance that body disposition colours and bar fills stay: the
## literals are spelled out here, not read off the constants under test.
func test_body_disposition_and_bar_colours_are_unchanged() -> void:
	TestSupport.assert_color(self, Actor.COLOR_HOSTILE, Color(0.72, 0.24, 0.28, 1), "hostile body")
	TestSupport.assert_color(self, Actor.COLOR_NEUTRAL, Color(0.55, 0.55, 0.58, 1), "neutral body")
	TestSupport.assert_color(self, Actor.COLOR_FRIENDLY, Color(0.3, 0.65, 0.35, 1), "friendly body")
	TestSupport.assert_color(self, Actor.WILL_BAR_FILL_COLOR, Color("2e86de"), "will fill")
	TestSupport.assert_color(self, Actor.WILL_BAR_FRIENDLY_COLOR, Color("27ae60"), "will friendly")
	TestSupport.assert_color(self, Actor.WILL_BAR_HOSTILE_COLOR, Color("c0392b"), "will hostile")
	TestSupport.assert_color(self, BodyBar.FILL_COLOR, Color("d4ac0d"), "body fill")


func test_the_will_bar_still_tints_by_disposition() -> void:
	_player.disposition = 1.0
	TestSupport.assert_color(
		self, _player._will_bar_fill_color(), Color("27ae60"), "a friendly will bar"
	)
	_player.disposition = -1.0
	TestSupport.assert_color(
		self, _player._will_bar_fill_color(), Color("c0392b"), "a hostile will bar"
	)


func _label_color(label: Label) -> Color:
	return label.get_theme_color("font_color")
