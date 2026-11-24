# core/RNG.gd — deterministic PRNG stream (static, functional state).
# State is a Dictionary {"state": int}. Pass it around; next() advances it in
# place and returns the 32-bit value. Same seed -> identical stream, every run.
# This is the entropy source for all procedural generation (§2.1).
# Called statically: load("res://scripts/core/RNG.gd").new_state(42)

static func new_state(seed: int) -> Dictionary:
	var H := load("res://scripts/core/Hashing.gd")
	return {"state": H.seed_mix(seed)}

static func next(state: Dictionary) -> int:
	var H := load("res://scripts/core/Hashing.gd")
	var s = H.xorshift32(state["state"])
	if s == 0:
		s = 0x1234567
	state["state"] = s
	return s

# Inclusive integer range [a, b].
static func rand_int(state: Dictionary, a: int, b: int) -> int:
	var span := b - a + 1
	if span <= 1:
		return a
	var v := next(state)
	return a + (v % span)

# Float in [0, 1).
static func rand_float(state: Dictionary) -> float:
	return float(next(state)) / 4294967296.0

# Integer in [0, n).
static func rand_below(state: Dictionary, n: int) -> int:
	return next(state) % n

# Deterministic boolean (~50%).
static func rand_bool(state: Dictionary) -> bool:
	return (next(state) & 1) == 0
