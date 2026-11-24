# tests/DetTest.gd — determinism, hashing, PRNG, state authority (static).
# Golden values computed by an independent Python reference.
# NB: method calls on a load()-ed script return untyped Variant, so use `=`
# (never `:=`) for those results.

static func verify() -> Dictionary:
	var passed := 0
	var failed := 0
	var details := []

	var H = load("res://scripts/core/Hashing.gd")
	var seedbank_ld = load("res://scripts/core/SeedBank.gd")
	var rng_ld = load("res://scripts/core/RNG.gd")
	var wsl = load("res://scripts/core/WorldState.gd")

	# ---- Golden hash values (independent reference) ----
	if H.fnv1a_32("") == 2166136261:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: fnv1a('') golden got " + str(H.fnv1a_32("")))
	if H.fnv1a_32("a") == 67918732:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: fnv1a('a') golden got " + str(H.fnv1a_32("a")))

	# ---- SeedBank reproducibility + isolation (§2.1) ----
	var labels := ["roads", "districts", "interiors", "loot", "npcs", "economy", "events"]
	var stable := true
	var collide := false
	for l in labels:
		if seedbank_ld.derive(999, l) != seedbank_ld.derive(999, l):
			stable = false
		if seedbank_ld.derive(999, l) == seedbank_ld.derive(1000, l):
			collide = true
	if stable:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: derive not stable across calls")
	if not collide:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: different masters collide")
	if seedbank_ld.derive(999, "districts") == 3036386934:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: derive(999,districts) golden got " + str(seedbank_ld.derive(999, "districts")))

	# ---- PRNG determinism + golden stream ----
	var golden := [2508930135, 3709511663, 750750048, 2572893810, 3184272526]
	var s1 = rng_ld.new_state(42)
	var stream := []
	for _i in 5:
		stream.append(rng_ld.next(s1))
	if stream == golden:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: PRNG stream(42) golden got " + str(stream))

	var s2 = rng_ld.new_state(42)
	var same_stream := true
	for i in 5:
		if rng_ld.next(s2) != golden[i]:
			same_stream = false
	if same_stream:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: same seed -> different stream")

	var a = rng_ld.new_state(42)
	var b = rng_ld.new_state(43)
	if rng_ld.next(a) != rng_ld.next(b):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: different seeds -> same first value")

	# ---- WorldState authority + snapshot isolation (§13, §2.3) ----
	var ws = wsl.create()
	wsl.write(ws, ["item_legality", "stolen", [7]], true)
	if wsl.read(ws, ["item_legality", "stolen", [7]]) == true:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: WS read/write")
	var snap = wsl.snapshot(ws)
	snap["item_legality"]["stolen"][7] = false
	if wsl.read(ws, ["item_legality", "stolen", [7]]) == true:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: snapshot mutated authoritative state")

	return {"passed": passed, "failed": failed, "details": details}
