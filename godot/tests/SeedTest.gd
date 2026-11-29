# tests/SeedTest.gd — the per-start entropy seed source (M21).
#
# Proves the mechanism that makes every start different while staying sensible:
#   * mix_entropy spreads distinct entropy tuples into distinct 32-bit masters
#     (so changing the seed reshuffles every generation process), and
#   * get_master_seed() returns a valid master seed for the current start.
extends MainLoop

var _done = false

static func verify() -> Dictionary:
	var Seed = load("res://scripts/core/Seed.gd")
	var TOP = {"passed": 0, "failed": 0, "details": []}
	var TOPcall = func(msg: String, cond: bool):
		if cond:
			TOP["passed"] += 1
		else:
			TOP["failed"] += 1
			TOP["details"].append("FAIL: " + msg)

	# distinct entropy tuples -> distinct masters (the mix spreads entropy)
	var m1 = Seed.mix_entropy(1, 2, 3)
	var m2 = Seed.mix_entropy(3, 2, 1)
	var m3 = Seed.mix_entropy(1000000, 987654321, 4242)
	var m4 = Seed.mix_entropy(1000001, 987654321, 4242)
	TOPcall.call("mix_entropy: inputs differing in one source still diverge", m1 != m2 and m3 != m4)
	TOPcall.call("mix_entropy: masters stay in range",
		m1 >= 0 and m2 >= 0 and m3 >= 0 and m4 >= 0)
	# every master must actually reshuffle the sub-seed bank (distinct labels differ)
	var SB = load("res://scripts/core/SeedBank.gd")
	TOPcall.call("a distinct master reshuffles every generation process",
		SB.derive(m1, "roads") != SB.derive(m2, "roads") and
		SB.derive(m1, "npcs") != SB.derive(m2, "npcs") and
		SB.derive(m1, "economy") != SB.derive(m2, "economy"))

	# get_master_seed returns a valid master for the current start
	var ms = int(Seed.get_master_seed())
	TOPcall.call("get_master_seed returns a valid int master", ms >= 0)

	return TOP

func _process(_delta: float) -> bool:
	var r = verify()
	var block = "\n=== SeedTest ===\n"
	for d in r["details"]:
		block += "  " + d + "\n"
	var report = block + "\n=============================\nRESULT: %d passed, %d failed\n" % [r["passed"], r["failed"]]
	var f = FileAccess.open("/tmp/ncl_test_result.txt", FileAccess.WRITE)
	f.store_string(report)
	f.close()
	print(report)
	return false
