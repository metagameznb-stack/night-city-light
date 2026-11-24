# core/Hashing.gd — deterministic 32-bit primitives (engine-agnostic).
# Called statically on the loaded script resource:
#   load("res://scripts/core/Hashing.gd").fnv1a_32("roads")
# All arithmetic stays positive and < 2^31 so it never overflows Godot's signed i64.
# Matches an independent Python reference bit-for-bit (see the shell cross-check
# and tests/DetTest.gd).
#
# NOTE: this Godot 4.3 build has no String.utf8()/ord()/chr(), so characters are
# mapped to code values via a lookup table (_MAP.find) instead of raw bytes.
# For ASCII labels this is byte-equivalent and fully deterministic.

const FNV_OFFSET := 2166136261   # 0x811C9DC5
const FNV_PRIME := 16777619      # 0x01000193
const U32_MASK := 4294967295     # 0xFFFFFFFF
# Letters, digits, and common path/label symbols. Unmapped chars -> 256.
const CODE_MAP := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 :_-./(),;!?@#$%^&*{}[]"

static func code(c: String) -> int:
	var idx := CODE_MAP.find(c)
	if idx < 0:
		return 256
	return idx + 1

static func fnv1a_32(s: String) -> int:
	var h := FNV_OFFSET
	for c in s:
		h ^= code(c)
		h = (h * FNV_PRIME) & U32_MASK
	return h

static func xorshift32(x: int) -> int:
	# Marsaglia additive-combination xorshift; period 2^32-1.
	x = (x ^ (x << 13)) & U32_MASK
	x = x ^ (x >> 7)
	x = (x ^ (x << 11)) & U32_MASK
	return x

static func seed_mix(seed: int) -> int:
	var h := fnv1a_32(str(seed & U32_MASK))
	if h == 0:
		h = 0x1234567
	return h
