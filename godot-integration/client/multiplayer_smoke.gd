extends SceneTree
# CI-only test client: no real identity provider UI or permanent credentials.
var peer := WebSocketPeer.new()
var stage := "auth_connect"
var account := PackedByteArray()
var ticket := PackedByteArray()
var verifier := ""
var request: HTTPRequest
var pos := 0
var invalid := false
var vid := 0
var phase := 0
var got_points := false
var got_clock := false
var got_spawn := false
var entered := false
var failed := false
const Movement = preload("res://movement.gd")
var role := ""
var own_point := Vector2i.ZERO
var other_vid := 0
var other_point := Vector2i.ZERO
var own_target := Vector2i.ZERO
var server_clock := 0
var clock_local := 0
var sent_at := 0
var finished_at := 0
var stopped := false
var invalid_sent := false
var refused := false
var remote_move := false
var remote_arrival := 0
var remote_from := Vector3.ZERO
var remote_target := Vector3.ZERO
var remote_duration := 0
const ORIGIN := Vector2i(960000,270000)

func _initialize() -> void:
	call_deferred("start")

func start() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1 or args[0] not in ["Alpha","Beta"]:
		fail("Expected Alpha or Beta")
		return
	role = args[0]
	request = HTTPRequest.new()
	root.add_child(request)
	request.request_completed.connect(grant_ready)
	create_timer(60).timeout.connect(func(): fail("Session timeout"))
	open_peer("auth")

func fail(message: String) -> void:
	if not failed:
		failed = true
		printerr(message)
		quit(1)

func open_peer(route: String) -> void:
	peer = WebSocketPeer.new()
	if peer.connect_to_url("ws://127.0.0.1:8765/" + route) != OK:
		fail("Connection initiation failed")

func put_text(out: PackedByteArray, value: PackedByteArray) -> PackedByteArray:
	var n := value.size()
	out.append_array(PackedByteArray([n & 255, n >> 8]))
	out.append_array(value)
	return out

func take_text(packet: PackedByteArray, limit: int) -> PackedByteArray:
	if pos + 2 > packet.size():
		invalid = true
		return PackedByteArray()
	var n := packet.decode_u16(pos)
	pos += 2
	if n > limit or pos + n > packet.size():
		invalid = true
		return PackedByteArray()
	var value := packet.slice(pos, pos + n)
	pos += n
	return value

func send(packet: PackedByteArray) -> void:
	if peer.send(packet, WebSocketPeer.WRITE_MODE_BINARY) != OK:
		fail("Binary send failed")

func _process(_delta: float) -> bool:
	if failed:
		return false
	peer.poll()
	if peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
		if stage == "auth_connect" or stage == "game_connect":
			stage = "auth_hello" if stage == "auth_connect" else "game_hello"
			send(put_text(PackedByteArray([1,4,0]), "Godot-CI-v3".to_utf8_buffer()))
		while peer.get_available_packet_count() > 0 and not failed:
			var packet := peer.get_packet()
			if peer.was_string_packet() or packet.is_empty() or packet.size() > 4096:
				fail("Invalid frame")
				break
			if handle_packet(packet):
				break
	elif peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
		fail("Connection closed in " + stage)
	if stage == "in_world" and not failed:
		tick_movement()
	return false

func handle_packet(p: PackedByteArray) -> bool:
	match p[0]:
		1:
			if p.size() < 5 or p.decode_u16(1) != 4 or p.size() != 5 + p.decode_u16(3):
				fail("Bad Welcome")
			elif stage == "auth_hello":
				stage = "options"
				send(PackedByteArray([27]))
			elif stage == "game_hello":
				stage = "character_list"
				send(put_text(put_text(PackedByteArray([4]), account), ticket))
				ticket.clear()
		2, 6, 10:
			fail("Server refused session/character")
		3:
			if p.size() != 1:
				fail("Bad heartbeat")
			else:
				send(PackedByteArray([2]))
		36:
			if stage != "options" or p.size() < 3 or p.decode_u16(1) != 1:
				fail("Expected one CI provider")
				return false
			pos = 3
			invalid = false
			var provider := take_text(p,16).get_string_from_utf8()
			var _name := take_text(p,64)
			var endpoint := take_text(p,512).get_string_from_utf8()
			var client_id := take_text(p,256).get_string_from_utf8()
			var nonce := take_text(p,64).get_string_from_utf8()
			if invalid or provider != "ci" or client_id != "godot-ci" or endpoint != "http://127.0.0.1:18881/authorize" or nonce.length() != 32 or pos + 1 != p.size():
				fail("Unexpected CI sign-in options")
				return false
			verifier = base64url(Crypto.new().generate_random_bytes(32))
			var challenge := base64url(verifier.sha256_buffer())
			stage = "grant"
			if request.request("http://127.0.0.1:18881/test-grant?nonce=" + nonce.uri_encode() + "&challenge=" + challenge.uri_encode() + "&subject=" + role) != OK:
				fail("Grant request failed")
		37:
			if stage != "login":
				fail("Unexpected ticket")
				return false
			pos = 1
			invalid = false
			account = take_text(p,64)
			ticket = take_text(p,32)
			if invalid or account.is_empty() or ticket.size() != 32 or pos != p.size():
				fail("Bad ticket")
				return false
			print("OIDC_AUTH_OK")
			peer.close()
			stage = "game_connect"
			open_peer("game")
			return true
		4:
			if p.size() != 2:
				fail("Bad phase")
				return false
			phase = p[1]
			if phase == 3 and stage == "loading":
				entered = true
		8:
			if stage != "character_list" or phase != 1 or p.size() != 3 or p.decode_u16(1) != 0:
				fail("Expected empty character list")
				return false
			var create := put_text(PackedByteArray([5,0]), ("Godot" + role).to_utf8_buffer())
			create.append_array(PackedByteArray([0,1,3]))
			stage = "creating"
			send(create)
		9:
			if stage != "creating" or p.size() < 6 or p[1] != 0:
				fail("Character creation failed")
				return false
			print("CHARACTER_CREATED_OK")
			stage = "loading"
			send(PackedByteArray([6,0]))
		11:
			if stage != "loading" or phase != 2 or p.size() < 25:
				fail("Main character missing")
				return false
			vid = p.decode_u32(1)
			if vid == 0:
				fail("Invalid entity ID")
				return false
			print("MAIN_CHARACTER_OK")
			send(PackedByteArray([7]))
		23:
			if p.size() >= 3 and p.size() == 3 + p.decode_u16(1) * 5 and p.decode_u16(1) > 0:
				got_points = true
		12:
			if p.size() == 5:
				got_clock = true
				server_clock = p.decode_u32(1)
				clock_local = Time.get_ticks_msec()
		15:
			if p.size() != 33:
				fail("Bad EntitySpawn")
				return false
			var entity := p.decode_u32(1)
			var point := Vector2i(p.decode_s32(7),p.decode_s32(11))
			if entity == vid:
				got_spawn = true
				own_point = point
			elif p[19] == 6:
				other_vid = entity
				other_point = point
				print("PEER_VISIBLE ", role)
		17:
			var move := Movement.parse_move(p)
			if move.is_empty():
				fail("Bad EntityMove")
				return false
			if move.vid == other_vid and move.kind == 1:
				var expected := other_point + (Vector2i(300,0) if role == "Beta" else Vector2i(0,300))
				if move.point != expected or move.duration_ms <= 0 or move.duration_ms > 3000:
					fail("Unexpected peer movement")
					return false
				remote_move = true
				remote_arrival = Time.get_ticks_msec()
				remote_duration = move.duration_ms
				remote_from = Movement.to_godot(other_point,ORIGIN)
				remote_target = Movement.to_godot(move.point,ORIGIN)
				print("REMOTE_MOVE_OK ", role)
		38:
			var correction := Movement.parse_refused(p)
			if not invalid_sent or correction.is_empty() or correction.point.distance_to(own_target) > 200:
				fail("Unexpected movement refusal")
				return false
			refused = true
			print("SERVER_REJECTS_INVALID_MOVE ", role)
	if stage == "loading" and entered and got_points and got_clock and got_spawn and not failed:
		stage = "in_world"
		print("GODOT_OPENM2_WORLD_ENTRY_OK ", role)
	return false

func server_now() -> int:
	return server_clock + Time.get_ticks_msec() - clock_local

func tick_movement() -> void:
	var now := Time.get_ticks_msec()
	if other_vid != 0 and sent_at == 0:
		own_target = own_point + (Vector2i(300,0) if role == "Alpha" else Vector2i(0,300))
		sent_at = now
		send(Movement.move_packet(1,90 if role == "Alpha" else 0,own_target,server_now()))
	elif sent_at > 0 and not stopped and now - sent_at > 2000:
		stopped = true
		send(Movement.move_packet(0,90 if role == "Alpha" else 0,own_target,server_now()))
	elif stopped and not invalid_sent and now - sent_at > 2500:
		invalid_sent = true
		send(Movement.move_packet(0,0,Vector2i(0,0),server_now()))
	if remote_move and refused and now - remote_arrival >= remote_duration:
		var arrived := Movement.interpolate(remote_from,remote_target,now - remote_arrival,remote_duration)
		if arrived.distance_to(remote_target) > 0.001:
			fail("Interpolation failed")
			return
		if finished_at == 0:
			finished_at = now
		elif now - finished_at >= 1500:
			print("GODOT_MULTIPLAYER_MOVEMENT_OK ",role)
			quit(0)

func base64url(bytes: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(bytes).replace("+","-").replace("/","_").replace("=","")

func grant_ready(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if stage != "grant" or result != HTTPRequest.RESULT_SUCCESS or code != 200:
		fail("Test identity provider failed")
		return
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not parsed is Dictionary or not parsed.has("code"):
		fail("Missing authorization code")
		return
	var auth_code := str(parsed["code"])
	var packet := put_text(PackedByteArray([28]), "ci".to_utf8_buffer())
	packet = put_text(packet, auth_code.to_utf8_buffer())
	packet = put_text(packet, verifier.to_utf8_buffer())
	packet = put_text(packet, "http://127.0.0.1:18882/callback".to_utf8_buffer())
	verifier = ""
	stage = "login"
	send(packet)
