# core/Boot.gd — game entry point (main scene). Prints a seeded world fingerprint
# so a playthrough is reproducible/ddebuggable.
extends Node2D

func _ready() -> void:
	var H = load("res://scripts/core/Hashing.gd")
	var master = H.fnv1a_32("NIGHT_CITY_LIGHT_v0")
	var labels := ["roads", "districts", "buildings", "loot", "npcs", "economy", "events"]
	print("[NIGHT CITY LIGHT] core loaded; master seed = " + str(master))
	for l in labels:
		var d = H.fnv1a_32(str(master) + ":" + l)
		print("[NCL]   derive(" + l + ") = " + str(d))
