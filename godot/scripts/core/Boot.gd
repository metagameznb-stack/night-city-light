# core/Boot.gd — game entry point (main scene).
#
# A new start draws ONE entropy master seed (Seed.get_master_seed()) and builds
# the whole world from it (Integration.build_world). Because every generation
# process derives its own sub-seed from that master, each start is a DIFFERENT
# but fully-coherent city: the same constraints that make one seed sensible make
# every seed sensible. Use `--seed <N>` (or a fixed seed) for a reproducible,
# debuggable start — the fingerprint printed below then repeats exactly.
extends Node2D

func _ready() -> void:
	var H = load("res://scripts/core/Hashing.gd")
	var Seed = load("res://scripts/core/Seed.gd")
	var SB = load("res://scripts/core/SeedBank.gd")
	var I = load("res://scripts/core/Integration.gd")

	var master = Seed.get_master_seed()
	var w = I.build_world(master)

	var blocks = w["city"].get("blocks", []) as Array
	var npcs = w["npc_state"].get("npcs", []) as Array
	var fp = H.fnv1a_32(str(blocks.size()) + "|" + str(npcs.size()) + "|" +
		str(w["seed"]) + "|" + str(w["city"]) + "|" + str(w["npc_state"]) +
		"|" + str(w["combat"]) + "|" + str(w["crime"]) + "|" + str(w["faction"]))

	print("[NIGHT CITY LIGHT] new start — master seed = " + str(master) + "  (" + Seed.origin() + ")")
	for l in ["roads", "districts", "buildings", "loot", "npcs", "economy", "events"]:
		print("[NCL]   derive(" + l + ") = " + str(SB.derive(master, l)))
	print("[NCL] world: " + str(blocks.size()) + " blocks, " + str(npcs.size()) +
		" npcs — city fingerprint = " + str(fp))
