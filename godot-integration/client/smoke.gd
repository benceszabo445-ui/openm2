extends SceneTree
const Connection = preload("res://openm2_connection.gd")
var welcomed_ok := false
var options_ok := false
var pings := 0

func _initialize() -> void:
	call_deferred("start")

func start() -> void:
	var connection := Connection.new()
	root.add_child(connection)
	connection.welcomed.connect(func(server_name: String):
		print("WELCOME ", server_name)
		welcomed_ok = not server_name.is_empty())
	connection.sign_in_options.connect(check_options)
	connection.heartbeat.connect(func():
		pings += 1
		print("PING_PONG ", pings)
		if welcomed_ok and options_ok and pings >= 2:
			print("GODOT_OPENM2_SMOKE_OK")
			quit(0))
	connection.connection_failed.connect(func(reason: String):
		printerr(reason)
		quit(1))
	create_timer(25.0).timeout.connect(func():
		printerr("Timed out before two heartbeats")
		quit(1))
	if connection.connect_local() != OK:
		printerr("Cannot initiate WebSocket")
		quit(1)

func check_options(packet: PackedByteArray) -> void:
	# Local fixture has no OIDC providers and enables device-key login.
	if packet.size() < 6 or packet.decode_u16(1) != 0:
		printerr("Unexpected providers")
		quit(1)
		return
	var nonce_size := packet.decode_u16(3)
	if nonce_size != 32 or packet.size() != 6 + nonce_size or packet[5 + nonce_size] != 1:
		printerr("Invalid sign-in options")
		quit(1)
		return
	options_ok = true
	print("SIGN_IN_OPTIONS_OK")
