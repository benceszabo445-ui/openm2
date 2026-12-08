extends RefCounted
## OpenM2 v4 combat and rewards codec. Damage, stats and loot are server-owned.
static func entity_command(id: int, vid: int) -> PackedByteArray:
	var p := PackedByteArray()
	p.resize(5)
	p[0] = id
	p.encode_u32(1,vid)
	return p

static func target(vid: int) -> PackedByteArray:
	return entity_command(15,vid)

static func hit(vid: int, skill: int = 0) -> PackedByteArray:
	var p := entity_command(16,vid)
	p.append(skill)
	return p

static func pickup(vid: int) -> PackedByteArray:
	return entity_command(17,vid)

static func points(p: PackedByteArray) -> Dictionary:
	if p.size() < 3 or p[0] not in [23,24]:
		return {}
	var n := p.decode_u16(1)
	if n > 255 or p.size() != 3 + n*5:
		return {}
	var result := {}
	for i in range(n):
		var off := 3+i*5
		result[p[off]] = p.decode_u32(off+1)
	return result

static func damage(p: PackedByteArray) -> Dictionary:
	if p.size() != 10 or p[0] != 22:
		return {}
	return {"vid":p.decode_u32(1),"flags":p[5],"amount":p.decode_s32(6)}

static func spawn(p: PackedByteArray) -> Dictionary:
	if p.size() != 33 or p[0] != 15:
		return {}
	return {"vid":p.decode_u32(1),"point":Vector2i(p.decode_s32(7),p.decode_s32(11)),"kind":p[19],"race":p.decode_u16(20),"state":p[24]}

static func loot(p: PackedByteArray) -> Dictionary:
	if p.size() != 17 or p[0] != 26:
		return {}
	return {"vid":p.decode_u32(1),"vnum":p.decode_u32(5),"point":Vector2i(p.decode_s32(9),p.decode_s32(13))}
