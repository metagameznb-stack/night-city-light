# tests/EconomyDetCheck.gd — dumps a deterministic fingerprint of the Economy
# module so we can prove it is byte-identical across separate Godot process
# runs (§2.1 gold standard). Driven with:
#   godot --headless --path <proj> --script res://tests/EconomyDetCheck.gd --quit-after 1
# Prints a FINGERPRINT: block to stdout; compare md5 across two invocations.
extends MainLoop

var _out := []
var _done := false

const FINGERPRINT_PATH := "/tmp/ncl_economy_fingerprint.txt"

func _printf(s: String) -> void:
	_out.append(s)

func _process(_delta: float) -> bool:
	if _done:
		return false
	_done = true
	_run()
	var text := "FINGERPRINT:\n" + "\n".join(_out)
	# §2.1 gold standard: headless buffers stdout (footgun #17), so the
	# cross-process probe writes to a fixed file and we byte-compare two runs.
	var f = FileAccess.open(FINGERPRINT_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()
	return false


func _run() -> void:
	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var C = load("res://scripts/core/Crime.gd")
	var E = load("res://scripts/core/Economy.gd")

	var city = Topo.create(20261125)
	var bid0 := -1
	var bid1 := -1
	var bid3 := -1
	for b in city["blocks"]:
		if bid0 < 0 and b["zoning"] == "residential":
			bid0 = b["id"]
		elif bid1 < 0 and b["zoning"] == "ghetto":
			bid1 = b["id"]
		elif bid1 >= 0 and bid3 < 0 and b["zoning"] == "ghetto":
			bid3 = b["id"]

	var npc := {
		"seed": 20261125, "npcs": [], "ephemerals": [],
		"businesses": [
			{"id": 1001, "name": "Deli", "kind": "store", "block_id": bid0, "category": "food",
			 "stock": {"food": 0.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
			{"id": 1002, "name": "Armory", "kind": "store", "block_id": bid1, "category": "weapons",
			 "stock": {"weapons": 1.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
			{"id": 1003, "name": "Fixer", "kind": "fence", "block_id": bid3, "category": "weapons",
			 "stock": {"weapons": 0.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
		],
		"roles": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
		"reports": [], "clues": [],
	}
	N._build_indexes(npc)
	var es = E.create(city, npc, 20261125)

	var cheap = {"charisma": 0.0}
	var smooth = {"charisma": 1.0}

	# economy seed + catalog size
	_printf("seed=%d catalog=%d" % [es["seed"], es["catalog"].size()])

	# pricing fingerprints across items and blocks (non-mutating quotes)
	var items := ["fresh_sushi", "quantum_chip", "hydra_rifle", "holosnap", "katana", "med_kit"]
	for it in items:
		var sq = E.sell_price_query(es, npc, bid0, smooth, it, 1)
		var bq = E.buy_price_query(es, npc, bid0, cheap, it, 1)
		var gap = E.arbitrage_gap(es, npc, bid0, smooth, it)
		_printf("%s buy=%.4f sell=%.4f gap=%.6f" % [it, bq["price"], sq["price"], gap])

	# block price factors + conflict response
	_printf("pf_food_bid0=%.4f pf_weapons_bid1=%.4f" % [
		E.price_factor(es, npc, bid0, "food"), E.price_factor(es, npc, bid1, "weapons")])
	E.escalate_conflict(es, bid1, 1)
	_printf("pf_weapons_bid1_conflict=%.4f" % E.price_factor(es, npc, bid1, "weapons"))

	# fence vs store markup on the rare
	var fp = E.market_price(es, npc, bid3, "hydra_rifle", "fence")
	var sp = E.market_price(es, npc, bid3, "hydra_rifle", "store")
	_printf("fence_rare_ratio=%.4f" % (fp / sp))

	# restock convergence trace (price_factor food over 6 days)
	deli_stock_zero(npc, 1001)
	for day in range(0, 6):
		E.restock(es, npc, day)
		_printf("day%d pf_food=%.4f" % [day, E.price_factor(es, npc, bid0, "food")])

	# van theft target + items over several days/seeds (deterministic selection)
	var van_npc := {
		"seed": 20261125, "npcs": [], "roles": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
		"reports": [], "clues": [],
		"businesses": [
			{"id": 2001, "name": "Deli", "kind": "store", "block_id": bid0, "category": "food",
			 "stock": {"food": 5.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
		],
		"ephemerals": [
			{"kind": "van", "block_id": bid0, "id": 99, "content": ["katana", "hydra_rifle", "holosnap"],
			 "lock": "reinforced", "reported": false},
		],
	}
	N._build_indexes(van_npc)
	for d in range(0, 4):
		var v = E.van_theft(E.create(city, van_npc, 20261125), van_npc, d)
		_printf("van_day%d block=%d items=%s" % [d, v["block"], JSON.stringify(v["items"])])

	# stolen + ledger chain
	var crime = C.create(city, van_npc)
	var ves = E.create(city, van_npc, 20261125)
	var theft = E.van_theft(ves, van_npc, 0)
	var dw = E.discover_van_theft(ves, van_npc, crime, 0, true)
	var stolen_flags: Array = []
	for it in theft["items"]:
		stolen_flags.append(E.is_stolen(ves, it))
	_printf("dawn_discovered=%s stolen=%s reports=%d crimes=%d" % [
		dw["discovered"], JSON.stringify(stolen_flags),
		van_npc["reports"].size(), crime["crimes"].size()])

# helper to reset a business food stock to 0
static func deli_stock_zero(npc_state: Dictionary, id: int) -> void:
	for b in npc_state["businesses"]:
		if b["id"] == id:
			b["stock"]["food"] = 0.0
