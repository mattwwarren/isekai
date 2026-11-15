extends GdUnitTestSuite

# RFC 0018 B2: the frame art as data (`SigilFrames`) and the view's layout as data (`SigilView`).
# The frames are pinned as geometry, not as pixels: the operator judges the drawing from captures.

const FORMS := ["simple", "chain", "convert", "aura", "shape"]
const RECT := Rect2(Vector2.ZERO, Vector2(60.0, 22.0))


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _points_of(ops: Array[Dictionary]) -> Array[Vector2]:
	var all: Array[Vector2] = []
	for op: Dictionary in ops:
		if op["op"] == VerbMark.OP_POLYLINE:
			for point: Vector2 in op["points"]:
				all.append(point)
		else:
			all.append(op["center"] + Vector2(op["radius"], 0.0))
			all.append(op["center"] - Vector2(op["radius"], 0.0))
			all.append(op["center"] + Vector2(0.0, op["radius"]))
			all.append(op["center"] - Vector2(0.0, op["radius"]))
	return all


func test_the_five_frames_are_distinct_as_drawn_geometry() -> void:
	var seen := {}
	for form: String in FORMS:
		var key := str(SigilFrames.outline(form, RECT))
		assert_bool(seen.has(key)).is_false()
		seen[key] = true
	assert_int(seen.size()).is_equal(5)


func test_the_frame_table_keys_equal_the_effect_forms() -> void:
	assert_array(SigilFrames.OUTLINES.keys()).contains_exactly(SkillSigil.forms())
	assert_array(SkillSigil.forms()).contains_exactly(FORMS)
	for form: String in FORMS:
		var ends: Dictionary = SigilFrames.OUTLINES[form]
		if ends["left"] == SigilFrames.END_ROUND:
			assert_str(str(ends["right"])).is_equal(SigilFrames.END_ROUND)
		if ends["right"] == SigilFrames.END_ROUND:
			assert_str(str(ends["left"])).is_equal(SigilFrames.END_ROUND)


func test_simple_frame_is_the_p1_rectangle() -> void:
	var ops := SigilFrames.outline("simple", RECT)
	assert_int(ops.size()).is_equal(1)
	assert_str(str(ops[0]["op"])).is_equal(VerbMark.OP_POLYLINE)
	assert_float(float(ops[0]["width"])).is_equal(1.0)
	var points: PackedVector2Array = ops[0]["points"]
	assert_vector(points[0]).is_equal(Vector2(0.5, 0.5))
	assert_vector(points[1]).is_equal(Vector2(59.5, 0.5))
	assert_vector(points[2]).is_equal(Vector2(59.5, 21.5))
	assert_vector(points[3]).is_equal(Vector2(0.5, 21.5))
	assert_vector(points[4]).is_equal(points[0])
	assert_bool(SigilFrames.INK == UITokens.INK_MUTED).is_true()


func test_every_outline_stays_inside_its_rect() -> void:
	for form: String in FORMS:
		for point: Vector2 in _points_of(SigilFrames.outline(form, RECT)):
			assert_bool(RECT.has_point(point)).is_true()


func test_frame_room_is_zero_for_flat_and_chamfer_and_positive_for_point_and_round() -> void:
	assert_vector(SigilFrames.room("simple")).is_equal(Vector2(0.0, 0.0))
	assert_vector(SigilFrames.room("shape")).is_equal(Vector2(0.0, 0.0))
	assert_vector(SigilFrames.room("chain")).is_equal(Vector2(0.0, 4.0))
	assert_vector(SigilFrames.room("convert")).is_equal(Vector2(4.0, 4.0))
	assert_vector(SigilFrames.room("aura")).is_equal(Vector2(4.0, 4.0))


func test_unknown_form_draws_the_simple_frame() -> void:
	assert_array(SigilFrames.outline("zigzag", RECT)).is_equal(SigilFrames.outline("simple", RECT))


func test_sigil_view_layout_width_and_modifier_scale() -> void:
	var simple := {"frame": "simple", "marks": ["dodge"], "modifier": "", "count": 0}
	var geometry := SigilView.layout(simple, 16)
	# 2*3 pad + 1*16 + 0 gaps + 0 room.
	assert_float(geometry["size"].x).is_equal(22.0)
	assert_float(geometry["size"].y).is_equal(22.0)
	assert_vector(geometry["marks"][0]["origin"]).is_equal(Vector2(3.0, 3.0))

	var pointed := {"frame": "chain", "marks": ["dodge", "strike"], "modifier": "", "count": 0}
	var pointed_geometry := SigilView.layout(pointed, 16)
	# 6 + 2*16 + 1*2 + room (0 + 4) = 44.
	assert_float(pointed_geometry["size"].x).is_equal(44.0)
	assert_vector(pointed_geometry["marks"][0]["origin"]).is_equal(Vector2(3.0, 3.0))

	var round_mod := {
		"frame": "aura", "marks": ["dodge", "strike"], "modifier": "count", "count": 2
	}
	var modifier_geometry := SigilView.layout(round_mod, 16)
	# 6 + 32 + 2 + (2 + 11) + room (4 + 4) = 61.
	assert_float(modifier_geometry["size"].x).is_equal(61.0)
	assert_int(int(modifier_geometry["modifier"]["px"])).is_equal(11)
	var bottom: float = (
		modifier_geometry["modifier"]["origin"].y + modifier_geometry["modifier"]["px"]
	)
	assert_float(bottom).is_equal(modifier_geometry["size"].y - 3.0)
	assert_float(SigilView.width_for(round_mod, 16)).is_equal(61.0)


func test_the_view_paints_marks_only_through_verb_mark_and_frames_only_through_sigil_frames(
) -> void:
	var view_text := FileAccess.get_file_as_string("res://ui/sigil_view.gd")
	var draw_call := RegEx.create_from_string("\\bdraw_[a-z_]+\\(")
	assert_array(SourceSweep.code_lines_matching(view_text, draw_call)).is_empty()
	assert_int(SourceSweep.calls(view_text, "SigilFrames.paint").size()).is_equal(1)
	assert_int(SourceSweep.calls(view_text, "VerbMark.paint").size()).is_greater_equal(2)

	var frames_text := FileAccess.get_file_as_string("res://ui/sigil_frames.gd")
	assert_int(SourceSweep.code_lines_matching(frames_text, draw_call).size()).is_equal(2)
	(
		assert_int(
			(
				SourceSweep
				. code_lines_matching(frames_text, RegEx.create_from_string("draw_polyline\\("))
				. size()
			)
		)
		. is_equal(1)
	)
	(
		assert_int(
			(
				SourceSweep
				. code_lines_matching(frames_text, RegEx.create_from_string("draw_arc\\("))
				. size()
			)
		)
		. is_equal(1)
	)
	(
		assert_array(
			SourceSweep.code_lines_matching(
				frames_text, RegEx.create_from_string("draw_rect|draw_line|draw_circle")
			)
		)
		. is_empty()
	)

	for path: String in ["res://ui/skill_sigil.gd", "res://ui/sigil_button.gd"]:
		(
			assert_array(
				SourceSweep.code_lines_matching(FileAccess.get_file_as_string(path), draw_call)
			)
			. is_empty()
		)


func test_sigil_view_sources_use_tokens_only() -> void:
	var colour := RegEx.create_from_string("\\bColor\\(")
	var font_size := RegEx.create_from_string("font_size")
	for path: String in [
		"res://ui/skill_sigil.gd",
		"res://ui/sigil_frames.gd",
		"res://ui/sigil_view.gd",
		"res://ui/sigil_button.gd"
	]:
		var text := FileAccess.get_file_as_string(path)
		assert_array(SourceSweep.code_lines_matching(text, colour)).is_empty()
		assert_array(SourceSweep.code_lines_matching(text, font_size)).is_empty()


func test_the_sigil_sheet_harness_builds_from_the_real_control() -> void:
	var sheet: Node = auto_free(load("res://tools/sigil_sheet/sigil_sheet.tscn").instantiate())
	sheet.layout = "sheet"
	add_child(sheet)
	var views := sheet.find_children("*", "SigilView", true, false)
	var expected := 3 * (SkillSigil.forms().size() + 1) + MotifCatalog.motif_ids().size()
	assert_int(views.size()).is_equal(expected)
	for label: Node in sheet.find_children("*", "Label", true, false):
		assert_str((label as Label).text).is_not_empty()

	var bar: Node = auto_free(load("res://tools/sigil_sheet/sigil_bar.tscn").instantiate())
	bar.layout = "bar"
	add_child(bar)
	var buttons := bar.find_children("*", "Button", true, false)
	assert_int(buttons.size()).is_equal(MotifCatalog.motif_ids().size())
	for button: Node in buttons:
		assert_str((button as Button).text).is_not_empty()
		assert_int(button.find_children("*", "SigilView", false, false).size()).is_equal(1)
