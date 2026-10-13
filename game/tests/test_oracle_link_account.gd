extends GdUnitTestSuite

## The account from above reaches the game on a hello (RFC 0010 B2, #535): the
## oracle sends `account = {rotation, text}` on every hello (A4), and `OracleLink`
## relays it as `account_received`, unconditionally and without dedup, the way it
## relays a taunt. Whether the paragraph shows is `RunAccount`'s question, not the
## socket's. Every frame here is a recorded fixture from
## `contract/fixtures/link_message/`, delivered through the peer-factory seam
## against a stub socket: no test opens a real one or reaches a model (D-LLM).
## The account hello is its own concern, so these live beside `test_oracle_link.gd`.

const VALID_ACCOUNT_HELLO := "fixtures/link_message/valid/47_hello_with_account.json"
const INVALID_ACCOUNT_HELLO := (
	"fixtures/link_message/invalid/" + "62_hello_account_negative_rotation.json"
)

var _peer: LinkSupport.StubPeer
var _seen: Array = []


func before_test() -> void:
	EventSink.clear()
	_seen = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	OracleLink.account_received.connect(_on_account)


func after_test() -> void:
	if OracleLink.account_received.is_connected(_on_account):
		OracleLink.account_received.disconnect(_on_account)
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_recorded_hello_with_an_account_emits_it_once_as_sent() -> void:
	LinkSupport.connect_oracle_link()
	var frame := _fixture(VALID_ACCOUNT_HELLO)
	var sent: Dictionary = (frame["payload"] as Dictionary)["account"]

	_peer.deliver(frame)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_seen).has_size(1)
	if _seen.size() != 1:
		return
	var relayed: Dictionary = _seen[0]
	assert_int(int(relayed["rotation"])).is_equal(int(sent["rotation"]))
	assert_str(String(relayed["text"])).is_equal(String(sent["text"]))


func test_a_hello_without_an_account_emits_nothing() -> void:
	LinkSupport.connect_oracle_link()

	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_seen).override_failure_message("an absent account is not an account").is_empty()


## The contract refuses a negative rotation, so the whole frame is dropped before
## any subscriber sees it.
func test_a_hello_whose_account_breaks_the_contract_is_dropped_whole() -> void:
	LinkSupport.connect_oracle_link()

	_peer.deliver(_fixture(INVALID_ACCOUNT_HELLO))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_seen).is_empty()


## A reconnect's hello carries the account again, and the link relays it again:
## "once per rotation" is decided by `RunAccount`, never by the socket.
func test_a_second_hello_relays_the_account_again() -> void:
	LinkSupport.connect_oracle_link()
	var account := {"rotation": 3, "text": "The stair went on without them."}

	_peer.deliver(LinkSupport.make_hello_frame(1, [], account))
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.deliver(LinkSupport.make_hello_frame(2, [], account))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_seen).has_size(2)
	# int(): the frame went over JSON, which has one number type.
	for relayed: Dictionary in _seen:
		assert_int(int(relayed["rotation"])).is_equal(3)
		assert_str(String(relayed["text"])).is_equal(String(account["text"]))


## The account rides a hello only (A4): a refresh is the live push of growth and
## taunts, and never carries it.
func test_a_refresh_never_emits_an_account() -> void:
	LinkSupport.connect_oracle_link()

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 0}})
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_seen).is_empty()


func _on_account(account: Dictionary) -> void:
	_seen.append(account)


## A recorded frame, its `_reason` annotation erased: the schema has no such key,
## so the frame would otherwise be refused for that alone.
func _fixture(relative: String) -> Dictionary:
	var frame := TestSupport.make_floor_doc("%s/%s" % [ContractLoader.contract_dir(), relative])
	assert_dict(frame).is_not_empty()
	frame.erase("_reason")
	return frame
