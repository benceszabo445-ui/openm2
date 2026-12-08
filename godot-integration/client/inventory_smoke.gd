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
const Inventory = preload("res://inventory.gd")
const Combat = preload("res://combat.gd")
var inventory = Inventory.new()
var stats := {}
var state := 0
var state_at := 0
var sword_slot := -1
var armour_slot := -1
var potion_slot := -1
var health_before := 0
var gear_update := false
var gear_removed := false
var armour_update := false
var npc_seen := false
var hurt_seen := false
var potion_count := 0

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
			send(put_text(PackedByteArray([1,4,0]), "Godot-CI-v5".to_utf8_buffer()))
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
		tick_inventory()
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
		23, 24:
			stats.merge(Combat.points(p),true)
			if p[0] == 23 and stats.get(5,0) > 0:
				got_points = true
		12:
			if p.size() == 5:
				got_clock = true
		15:
			var entity := Combat.spawn(p)
			if not entity.is_empty():
				if entity.vid == vid:
					got_spawn = true
				elif entity.kind == 0:
					npc_seen = true
		19:
			if p.size() >= 13 and p.decode_u32(1) == vid:
				if p.decode_u16(7) == 3001:
					gear_update = true
				elif gear_update and p.decode_u16(7) == 0:
					gear_removed = true
				if p.decode_u16(5) == 3003:
					armour_update = true
		22:
			var d := Combat.damage(p)
			if not d.is_empty() and d.vid == vid and d.amount > 0:
				hurt_seen = true
		25,31,32:
			if not inventory.apply(p):
				fail("Invalid inventory message")
		18:
			if p.size() == 5 and p.decode_u32(1) == vid:
				fail("Player died during inventory test")
	if stage == "loading" and entered and got_points and got_clock and got_spawn and not failed:
		stage = "in_world"
		print("GODOT_OPENM2_WORLD_ENTRY_OK")
	return false

func advance() -> void:
	state += 1
	state_at = Time.get_ticks_msec()

func tick_inventory() -> void:
	var now := Time.get_ticks_msec()
	if state > 0 and now-state_at > 12000:
		fail("Inventory state timed out: "+str(state))
		return
	match state:
		0:
			sword_slot = inventory.find_in_bag(3001)
			armour_slot = inventory.find_in_bag(3003)
			potion_slot = inventory.find_in_bag(3004)
			if sword_slot >= 0 and armour_slot >= 0 and potion_slot >= 0:
				potion_count = inventory.count_at(potion_slot)
				send(Inventory.move_item(sword_slot,45,1))
				advance()
		1:
			if inventory.number_at(45) == 3001 and inventory.number_at(sword_slot) == 0:
				print("INVENTORY_MOVE_OK")
				send(Inventory.use_item(45))
				advance()
		2:
			if inventory.number_at(94) == 3001 and inventory.number_at(45) == 0 and gear_update:
				print("WEAPON_EQUIP_OK")
				send(Inventory.use_item(94))
				advance()
		3:
			if inventory.number_at(94) == 0 and inventory.find_in_bag(3001) >= 0 and gear_removed:
				print("WEAPON_UNEQUIP_OK")
				send(Inventory.use_item(armour_slot))
				advance()
		4:
			if inventory.number_at(90) == 3003 and armour_update:
				print("ARMOUR_EQUIP_OK")
				send(Inventory.set_quickslot(0,1,potion_slot))
				advance()
		5:
			if inventory.quickslots.get(0,{}).get("position",-1) == potion_slot:
				print("QUICKSLOT_SET_OK")
				send(Inventory.clear_quickslot(0))
				advance()
		6:
			if not inventory.quickslots.has(0):
				if hurt_seen and stats.get(5,0) < stats.get(6,0) and stats.get(5,0) > 0:
					health_before = stats[5]
					send(Inventory.use_item(potion_slot))
					advance()
		7:
			if inventory.count_at(potion_slot) == potion_count-1 and stats.get(5,0) > health_before:
				print("POTION_HEAL_OK")
				print("GODOT_INVENTORY_OK")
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
