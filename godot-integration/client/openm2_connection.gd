extends Node
## Protocol v4 development connector. Local test bridge only.
signal welcomed(server_name: String)
signal sign_in_options(packet: PackedByteArray)
signal heartbeat
signal connection_failed(reason: String)

var peer := WebSocketPeer.new()
var hello_sent := false
var failed := false
var ready_for_sign_in := false
const PROTOCOL := 4

func connect_local() -> Error:
	peer = WebSocketPeer.new()
	hello_sent = false
	failed = false
	ready_for_sign_in = false
	return peer.connect_to_url("ws://127.0.0.1:8765")

func send_packet(packet: PackedByteArray) -> void:
	if peer.send(packet, WebSocketPeer.WRITE_MODE_BINARY) != OK:
		fail("Send failed")

func fail(reason: String) -> void:
	if failed:
		return
	failed = true
	peer.close()
	connection_failed.emit(reason)

func _process(_delta: float) -> void:
	if failed:
		return
	peer.poll()
	if peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
		if hello_sent:
			fail("Disconnected")
		return
	if peer.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	if not hello_sent:
		var build := "Godot-mobile-v1".to_utf8_buffer()
		var hello := PackedByteArray([1, PROTOCOL, 0, build.size(), 0])
		hello.append_array(build)
		hello_sent = true
		send_packet(hello)
	while peer.get_available_packet_count() > 0 and not failed:
		var packet := peer.get_packet()
		if peer.was_string_packet() or packet.is_empty() or packet.size() > 4096:
			fail("Invalid packet")
			return
		match packet[0]:
			1:
				if ready_for_sign_in or packet.size() < 5 or packet.decode_u16(1) != PROTOCOL:
					fail("Invalid Welcome")
					return
				var n := packet.decode_u16(3)
				if n > 64 or packet.size() != 5 + n:
					fail("Invalid server name")
					return
				ready_for_sign_in = true
				welcomed.emit(packet.slice(5).get_string_from_utf8())
				send_packet(PackedByteArray([27]))
			2:
				fail("Server refused protocol")
			3:
				if packet.size() != 1:
					fail("Invalid Ping")
					return
				send_packet(PackedByteArray([2]))
				if not failed:
					heartbeat.emit()
			36:
				if not ready_for_sign_in:
					fail("Unexpected SignInOptions")
					return
				sign_in_options.emit(packet)
