# core/Noise.gd — deterministic value noise (static, functional).
# Seeded bilinear value noise over a coarse integer grid, interpolated with a
# quintic smoothstep. Pure function of (seed, x, y) -> [-1, 1]; identical across
# runs/platforms. Used for district wealth gradients (§3.1/§8) and later by M3
# for interior/loot variation. All math stays positive and < 2^31, so nothing
# overflows Godot's signed i64.

const CELL := 13.0   # coarse noise cell size, in blocks

static func _cell(seed: int, ix: int, iy: int) -> float:
	var H = load("res://scripts/core/Hashing.gd")
	var h = H.fnv1a_32(str(seed) + ":" + str(ix) + ":" + str(iy))
	return float(h) / 4294967296.0   # [0,1)

static func _smooth(t: float) -> float:
	# Quintic smoothstep: 6t^5 - 15t^4 + 10t^3, C2-continuous.
	return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)

static func lerp_(a: float, b: float, t: float) -> float:
	return a + (b - a) * t

# Continuous value noise in [-1, 1] at float coords (fx, fy).
static func value2d(seed: int, fx: float, fy: float) -> float:
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - float(x0)
	var ty := fy - float(y0)
	var v00 := _cell(seed, x0, y0)
	var v10 := _cell(seed, x0 + 1, y0)
	var v01 := _cell(seed, x0, y0 + 1)
	var v11 := _cell(seed, x0 + 1, y0 + 1)
	var u := _smooth(tx)
	var w := _smooth(ty)
	var top := lerp_(v00, v10, u)
	var bot := lerp_(v01, v11, u)
	return lerp_(top, bot, w) * 2.0 - 1.0

# Integer-sample noise (cheap, no interpolation) in [0,1).
static func value2d_int(seed: int, ix: int, iy: int) -> float:
	return _cell(seed, ix, iy)
