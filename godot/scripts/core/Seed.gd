# core/Seed.gd — the per-start master seed.
#
# Every generation process (roads/districts via Topology, Buildings, Utilities,
# NPCs, Awareness, Crime, Combat, FactionStrategy, ...) derives its own sub-seed
# from ONE master seed via SeedBank.derive(master, label). That makes the whole
# world a pure, testable function of the master — so it ALWAYS makes sense: the
# Balance / economy / crisis constraints apply to every seed, not just some.
#
# The single thing that has to differ per start is the master itself.
# get_master_seed() returns:
#   * an explicit override if launched with `--seed <N>` (reproducible debug /
#     a streaming repro), else
#   * an entropy-derived 32-bit seed from the monotonic microsecond clock, the
#     wall-clock second, and the process id.
#
# Usage (statically, like every core module):
#   load("res://scripts/core/Seed.gd").get_master_seed()
extends RefCounted

# Golden-ratio multipliers — mix each entropy source into a distinct 31-bit word
# before XOR-combining, so no single source dominates the low bits.
const _M_US := 0x9E3779B1
const _M_SEC := 0x85EBCA77
const _M_PID := 0xC2B2AE3D
const _MASK := 0x7FFFFFFF

# Deterministic mix of raw entropy words -> 32-bit master seed. Pure and unit
# testable: two distinct entropy tuples yield two distinct masters.
static func mix_entropy(us: int, sec: int, pid: int) -> int:
	var H = load("res://scripts/core/Hashing.gd")
	var ent := (us & _MASK) ^ (((sec * _M_SEC) & _MASK)) ^ (((pid * _M_PID) & _MASK))
	return int(H.seed_mix(ent))

# The master seed for the current start. Honours `--seed <N>` first, then falls
# back to real entropy.
static func get_master_seed() -> int:
	var override := _override_seed()
	if override >= 0:
		return override
	var us := int(Time.get_ticks_usec())
	var sec := int(Time.get_unix_time_from_system())
	var pid := int(OS.get_process_id())
	return mix_entropy(us, sec, pid)

# Parse `--seed <N>` from the command line for reproducible starts. Returns -1
# when absent (or when the value is not a valid integer). (Godot has String.
# is_valid_int(); there is no free-function is_valid_int(), so we call it on the
# parsed string.)
static func _override_seed() -> int:
	var args = OS.get_cmdline_args()
	for i in args.size():
		if args[i] == "--seed" and i + 1 < args.size():
			var v = str(args[i + 1])
			if v.is_valid_int():
				return int(v)
	return -1

# Human-readable note for the start banner.
static func origin() -> String:
	return "seed override" if _override_seed() >= 0 else "entropy"
