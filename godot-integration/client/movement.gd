extends RefCounted
## OpenM2 protocol 4 movement primitives. X east, Y south, world units cm.
static func move_packet(kind: int, angle: int, point: Vector2i, server_ms: int) -> PackedByteArray:
	var p := PackedByteArray()
	p.resize(17)
	p[0] = 9
	p[1] = kind
	p[2] = 0
	p.encode_u16(3, posmod(angle,360))
	p.encode_s32(5, point.x)
	p.encode_s32(9, point.y)
	p.encode_u32(13, server_ms & 0xffffffff)
	return p

static func parse_move(p: PackedByteArray) -> Dictionary:
	if p.size() != 21 or p[0] != 17:
		return {}
	return {"vid":p.decode_u32(1),"kind":p[5],"angle":p.decode_u16(7)%360,"point":Vector2i(p.decode_s32(9),p.decode_s32(13)),"duration_ms":p.decode_u32(17)}

static func parse_refused(p: PackedByteArray) -> Dictionary:
	if p.size() != 9 or p[0] != 38:
		return {}
	return {"point":Vector2i(p.decode_s32(1),p.decode_s32(5))}

static func to_godot(point: Vector2i, map_origin_cm: Vector2i, height: float = 0.0) -> Vector3:
	var local := Vector2(point - map_origin_cm) / 100.0
	return Vector3(local.x,height,local.y)

static func to_server(point: Vector3, map_origin_cm: Vector2i) -> Vector2i:
	return Vector2i(roundi(point.x * 100.0),roundi(point.z * 100.0)) + map_origin_cm

static func interpolate(from: Vector3, target: Vector3, elapsed_ms: int, duration_ms: int) -> Vector3:
	if duration_ms <= 0:
		return target
	return from.lerp(target,clampf(float(elapsed_ms)/float(duration_ms),0.0,1.0))
