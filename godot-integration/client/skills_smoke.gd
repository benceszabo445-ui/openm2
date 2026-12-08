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
const Skills = preload("res://skills.gd")
const Combat = preload("res://combat.gd")
const Movement = preload("res://movement.gd")
var skills = Skills.new()
var stats := {}
var state := 0
var state_at := 0
var teacher := 0
var monster := 0
var own_point := Vector2i.ZERO
var clock := 0
var clock_at := 0
var teacher_opened := false
var skill_damage := false
var cooldown_refused := false
var mana_before := 0
var buff_seen := false
var skill_points := 0
var second_mana := 0
var hit_sent := false

func _initialize() -> void:
	call_deferred("start")

func start() -> void:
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
			send(put_text(PackedByteArray([1,4,0]), "Godot-CI-v6".to_utf8_buffer()))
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
		tick_skills()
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
			if request.request("http://127.0.0.1:18881/test-grant?nonce=" + nonce.uri_encode() + "&challenge=" + challenge.uri_encode()) != OK:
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
			var create := put_text(PackedByteArray([5,0]), "GodotTester".to_utf8_buffer())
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
		23,24:
			stats.merge(Combat.points(p),true)
			if p[0] == 23 and stats.get(1,0) == 5 and stats.get(28,0) >= 2:
				got_points = true
		12:
			if p.size() == 5:
				got_clock = true
				clock = p.decode_u32(1)
				clock_at = Time.get_ticks_msec()
		15:
			var e := Combat.spawn(p)
			if not e.is_empty():
				if e.vid == vid:
					got_spawn = true
					own_point = e.point
				elif e.kind == 1 and e.race == 1002:
					teacher = e.vid
				elif e.kind == 0 and e.race == 1001:
					monster = e.vid
		34,35,52:
			if not skills.apply(p):
				fail("Invalid skill state")
			if p[0] == 52:
				for a in skills.affects:
					if a.skill == 3 and a.point == 1 and a.amount > 0:
						buff_seen = true
		40:
			if p.size() == 8 and p.decode_u32(1) == teacher and p[5] == 0 and p[6] == 1 and p[7] == 5:
				teacher_opened = true
		22:
			var d := Combat.damage(p)
			if not d.is_empty() and d.vid == monster and d.amount > 0 and state == 5:
				skill_damage = true
		14:
			if p.size() >= 9 and p.size() == 9+p.decode_u16(7):
				var message := p.slice(9).get_string_from_utf8()
				if message.contains("skill is ready again"):
					cooldown_refused = true
		18:
			if p.size() == 5 and p.decode_u32(1) == vid:
				fail("Player died")
	if stage == "loading" and entered and got_points and got_clock and got_spawn and not failed:
		stage = "in_world"
		print("GODOT_OPENM2_WORLD_ENTRY_OK")
	return false

func advance() -> void:
	state += 1
	state_at = Time.get_ticks_msec()

func cast(skill: int, target: int = 0) -> void:
	send(Movement.move_packet(Skills.motion_kind(skill,0),90,own_point,clock+Time.get_ticks_msec()-clock_at))
	send(Skills.use_skill(skill,target))

func tick_skills() -> void:
	var now := Time.get_ticks_msec()
	if state > 0 and now-state_at > 12000:
		fail("Skill state timeout "+str(state))
		return
	match state:
		0:
			if teacher != 0 and monster != 0:
				skill_points = stats.get(28,0)
				send(Combat.entity_command(20,teacher))
				advance()
		1:
			if teacher_opened:
				send(Combat.entity_command(31,teacher))
				advance()
		2:
			if skills.group == 1:
				print("SKILL_TEACHER_OK")
				send(Skills.raise_skill(1))
				advance()
		3:
			if skills.level(1) == 1 and stats.get(28,0) == skill_points-1:
				send(Skills.raise_skill(3))
				advance()
		4:
			if skills.level(3) == 1 and stats.get(28,0) == skill_points-2:
				print("SKILL_POINTS_OK")
				mana_before = stats.get(7,0)
				cast(1,monster)
				advance()
		5:
			if stats.get(7,0) < mana_before and not hit_sent and now-state_at > 250:
				hit_sent = true
				send(Combat.hit(monster,1))
			if skill_damage:
				print("SKILL_DAMAGE_AND_MANA_OK")
				cast(1,monster)
				advance()
		6:
			if cooldown_refused:
				print("SKILL_COOLDOWN_OK")
				second_mana = stats.get(7,0)
				cast(3)
				advance()
		7:
			if buff_seen and stats.get(7,0) < second_mana:
				print("SKILL_BUFF_OK")
				advance()
		8:
			if skills.affects.is_empty():
				print("SKILL_BUFF_EXPIRED_OK")
				print("GODOT_SKILLS_OK")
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
