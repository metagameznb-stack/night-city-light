# tests/VarietyTest.gd — per-start variety + reproducibility (§13, M21).
#
# Two properties a new start must have:
#   * variety  — different seeds produce different cities (all generation processes
#                derive from the master, so a new master reshuffles everything),
#   * sensible — every start is still a populated, well-formed city (the same
#                constraints that make one seed sensible make every seed sensible).
# Reproducibility (same seed -> identical) is the mirror guard: it is what lets a
# printed seed replay an exact start.
extends MainLoop

var _done = false

static func verify() -> Dictionary:
	var I = load("res://scripts/core/Integration.gd")
	var H = load("res://scripts/core/Hashing.gd")
	var TOP = {"passed": 0, "failed": 0, "details": []}
	var TOPcall = func(msg: String, cond: bool):
		if cond:
			TOP["passed"] += 1
		else:
			TOP["failed"] += 1
			TOP["details"].append("FAIL: " + msg)

	# --- reproducibility: same seed -> byte-identical world ---------------------
	var a = I.build_world(20261128)
	var b = I.build_world(20261128)
	TOPcall.call("reproducible: same seed -> identical world", str(a) == str(b))

	# --- variety + sensible: build each spread seed ONCE, reuse for both --------
	var spreads = [1, 13, 42, 1000, 7777, 12345, 20261124, 20261128]
	var worlds = {}
	var fps = {}
	for s in spreads:
		var w = I.build_world(s)
		worlds[s] = w
		fps[s] = H.fnv1a_32(str(w["city"]) + "|" + str(w["npc_state"]) +
			"|" + str(w["aware"]) + "|" + str(w["combat"]) +
			"|" + str(w["crime"]) + "|" + str(w["faction"]))
	# every pair of seeds is a different city (a reshuffled master touches all
	# processes: city layout, npcs, and the awareness/crime/combat/faction state)
	for i in spreads.size():
		for j in spreads.size():
			if i < j:
				TOPcall.call("distinct: seed " + str(spreads[i]) + " != seed " + str(spreads[j]) + " (city + all state)",
					fps[spreads[i]] != fps[spreads[j]])
	# every start is a populated, well-formed city (build_world does not inject a
	# player by default — that's a runtime concern for GameLoop — so we assert on
	# the city + npc population the generation actually produces)
	for s in spreads:
		var w = worlds[s]
		var blocks := w["city"].get("blocks", []) as Array
		var npcs := w["npc_state"].get("npcs", []) as Array
		TOPcall.call("populated: seed " + str(s) + " -> " + str(blocks.size()) +
			" blocks, " + str(npcs.size()) + " npcs",
			blocks.size() > 0 and npcs.size() > 0)

	return TOP

func _process(_delta: float) -> bool:
	var r = verify()
	var block = "\n=== VarietyTest ===\n"
	for d in r["details"]:
		block += "  " + d + "\n"
	var report = block + "\n=============================\nRESULT: %d passed, %d failed\n" % [r["passed"], r["failed"]]
	var f = FileAccess.open("/tmp/ncl_test_result.txt", FileAccess.WRITE)
	f.store_string(report)
	f.close()
	print(report)
	return false
