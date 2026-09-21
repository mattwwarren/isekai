extends GdUnitTestSuite

## The teardown invariants themselves, pinned independently of any screen (#151,
## #223). A suite that reaches a handler directly leaves the viewport's
## process-wide input-handled flag set for whichever suite runs next, so every
## suite ends by putting it back; the first two cases pin that the shared helper
## does put it back. The `OracleLink` autoload is process-wide too, and a suite
## that configures it leaves every later suite's level-up menu waiting on an
## oracle; the last two pin the reset the same helper delegates to.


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


## Reset inside the case: the delegated guard runs in this file's own
## `after_test`, so a link left live here would fail this suite's teardown.
func test_reset_oracle_link_reports_and_clears_a_live_link() -> void:
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure("http://oracle.invalid:8000", "world-1", "")
	assert_bool(OracleLink.is_active()).is_true()

	assert_bool(TestSupport.reset_oracle_link()).is_true()

	assert_bool(OracleLink.is_active()).is_false()


func test_reset_oracle_link_is_a_noop_when_nothing_is_configured() -> void:
	assert_bool(OracleLink.is_active()).is_false()

	assert_bool(TestSupport.reset_oracle_link()).is_false()

	assert_bool(OracleLink.is_active()).is_false()
