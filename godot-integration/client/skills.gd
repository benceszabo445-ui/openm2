extends RefCounted
## OpenM2 v4 skill state; server responses own levels and active effects.
var learned := {}
var affects := []
var group := 0

static func raise_skill(skill: int) -> PackedByteArray:
	return PackedByteArray([25,skill])

static func use_skill(skill: int, target: int = 0) -> PackedByteArray:
	if target == 0:
		return PackedByteArray([24,skill,0])
	var p := PackedByteArray([24,skill,1,0,0,0,0])
	p.encode_u32(3,target)
	return p

static func motion_kind(skill: int, job: int) -> int:
	var n := skill-30*job
	if job < 0 or job > 3 or not (n in range(1,7) or n in range(16,22)):
		return -1
	return 128+n

func apply(p: PackedByteArray) -> bool:
	if p.is_empty():
		return false
	match p[0]:
		35:
			if p.size() != 2 or p[1] > 2:
				return false
			group = p[1]
			return true
		34:
			if p.size() < 3:
				return false
			var n := p.decode_u16(1)
			if n > 255 or p.size() != 3+7*n:
				return false
			var next := {}
			for i in range(n):
				var at := 3+7*i
				if p[at] == 0 or p[at+1] < 1 or p[at+1] > 40 or p[at+2] > 3:
					return false
				next[p[at]] = {"level":p[at+1],"grade":p[at+2],"next_read":p.decode_u32(at+3)}
			learned = next
			return true
		52:
			if p.size() < 3:
				return false
			var n := p.decode_u16(1)
			if n > 64 or p.size() != 3+10*n:
				return false
			var next := []
			for i in range(n):
				var at := 3+10*i
				next.append({"skill":p[at],"point":p[at+1],"amount":p.decode_s32(at+2),"seconds":p.decode_u32(at+6)})
			affects = next
			return true
	return false

func level(skill: int) -> int:
	return learned.get(skill,{}).get("level",0)
