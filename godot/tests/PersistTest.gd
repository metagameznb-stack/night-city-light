# tests/PersistTest.gd — base-state + categorized delta persistence (static, §2.1).
# Storage-layer design note: JSON cannot preserve non-string dict keys (int/array
# keys become strings on round-trip), so the persistence layer uses STRING keys
# ("7"). In-memory WorldState (§13) may use typed keys; only the on-disk base is
# string-keyed. Category constants alias Persistence.Category (no class_name
# registration under headless --script).

const CAT_GENERATED := 0
const CAT_OBSERVED := 1
const CAT_MODIFIED := 2
const CAT_QUEST_BOUND := 3

static func verify() -> Dictionary:
	var passed := 0
	var failed := 0
	var details := []

	var wsl = load("res://scripts/core/WorldState.gd")
	var pld = load("res://scripts/core/Persistence.gd")

	var ws = wsl.create()
	wsl.write(ws, ["crime", "wanted", "7"], 2)
	wsl.write(ws, ["identity", "npc", "7"], {"role": "cop", "block": 3})
	wsl.write(ws, ["item_legality", "stolen", "42"], true)

	var p = pld.create()
	pld.apply(p, CAT_MODIFIED, ["crime", "wanted", "7"], 4, 2)
	pld.apply(p, CAT_GENERATED, ["identity", "npc", "7"], {"role": "cop", "block": 3}, 1)
	pld.apply(p, CAT_QUEST_BOUND, ["quests", "q1", "active"], true, 2)

	if pld.delta_count(p) == 3:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: delta_count got " + str(pld.delta_count(p)))

	var path := OS.get_user_data_dir() + "/ncl_persist_test.json"
	pld.save(p, path)

	var p2 = pld.create()
	if pld.load_file(p2, path):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: reload failed")

	if pld.peek_base(p2, ["crime", "wanted", "7"]) == 4:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: persisted crime wanted got " + str(pld.peek_base(p2, ["crime", "wanted", "7"])))
	var id = pld.peek_base(p2, ["identity", "npc", "7"])
	if id is Dictionary and id["role"] == "cop" and id["block"] == 3:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: persisted identity got " + str(id))
	if pld.peek_base(p2, ["quests", "q1", "active"]) == true:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: persisted quest flag")

	var pf = pld.create()
	if pld.load_text(pf, "{}"):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: empty-object parse")

	return {"passed": passed, "failed": failed, "details": details}
