extends RefCounted
## OpenM2 v4 inventory codec; only server messages mutate the local mirror.
var items: Dictionary = {}
var quickslots: Dictionary = {}

static func use_item(slot: int) -> PackedByteArray:
	var p := PackedByteArray([10,1,0,0])
	p.encode_u16(2,slot)
	return p

static func move_item(from_slot: int, to_slot: int, count: int) -> PackedByteArray:
	var p := PackedByteArray([11,1,0,0,1,0,0,0])
	p.encode_u16(2,from_slot)
	p.encode_u16(5,to_slot)
	p[7] = count
	return p

static func set_quickslot(index: int, kind: int, position: int) -> PackedByteArray:
	return PackedByteArray([12,index,kind,position])

static func clear_quickslot(index: int) -> PackedByteArray:
	return PackedByteArray([13,index])

func apply(p: PackedByteArray) -> bool:
	if p.is_empty():
		return false
	match p[0]:
		25:
			if p.size() < 31 or p[1] != 1:
				return false
			var slot := p.decode_u16(2)
			var vnum := p.decode_u32(4)
			var count := p[8]
			var n := p.decode_u16(29)
			if n > 7 or p.size() != 31+3*n:
				return false
			if vnum == 0 or count == 0:
				items.erase(slot)
			else:
				var bonuses := []
				for i in range(n):
					var off := 31+3*i
					bonuses.append({"kind":p[off],"value":p.decode_u16(off+1)})
				items[slot] = {"vnum":vnum,"count":count,"flags":p.decode_u32(9),"anti_flags":p.decode_u32(13),"sockets":[p.decode_u32(17),p.decode_u32(21),p.decode_u32(25)],"bonuses":bonuses}
			return true
		31:
			if p.size() != 4 or p[1] >= 32:
				return false
			quickslots[p[1]] = {"kind":p[2],"position":p[3]}
			return true
		32:
			if p.size() != 2 or p[1] >= 32:
				return false
			quickslots.erase(p[1])
			return true
	return false

func number_at(slot: int) -> int:
	return items.get(slot,{}).get("vnum",0)

func count_at(slot: int) -> int:
	return items.get(slot,{}).get("count",0)

func find_in_bag(vnum: int) -> int:
	for slot in range(90):
		if number_at(slot) == vnum:
			return slot
	return -1
