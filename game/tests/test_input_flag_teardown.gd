extends GdUnitTestSuite

## The teardown invariant itself, pinned independently of any screen (#151). A
## suite that reaches a handler directly leaves the viewport's process-wide
## input-handled flag set for whichever suite runs next, so every suite ends by
## putting it back; these two cases pin that the shared helper does put it back.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_assert_input_flag_clear_clears_a_dirty_flag() -> void:
	get_viewport().set_input_as_handled()
	assert_bool(get_viewport().is_input_handled()).is_true()

	TestSupport.assert_input_flag_clear(self)

	assert_bool(get_viewport().is_input_handled()).is_false()


func test_assert_input_flag_clear_is_a_noop_when_already_clean() -> void:
	assert_bool(get_viewport().is_input_handled()).is_false()

	TestSupport.assert_input_flag_clear(self)

	assert_bool(get_viewport().is_input_handled()).is_false()
