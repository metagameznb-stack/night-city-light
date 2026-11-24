# core/SeedBank.gd — derive independent per-subsystem seeds from one master seed.
# derive(master_seed, label) is stable and deterministic: changing one subsystem's
# algorithm does NOT reshuffle unrelated content (§2.1). Called statically.
static func derive(master_seed: int, label: String) -> int:
	var H := load("res://scripts/core/Hashing.gd")
	return H.fnv1a_32(str(master_seed) + ":" + label)
