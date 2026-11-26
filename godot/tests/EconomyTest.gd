# tests/EconomyTest.gd — §7 economy/trade, theft & laundering, delivery vans (§10).
# Built on Topo/NPCs/Crime exactly like the other suites. Market pricing, theft
# reporting and van theft are pure functions of (city, npc_state, economy sub-seed),
# so they are byte-identical across processes (§2.1).
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP := func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var C = load("res://scripts/core/Crime.gd")
	var E = load("res://scripts/core/Economy.gd")

	var city = Topo.create(12345)

	# pick a residential block (food demand), two ghetto blocks (weapons demand)
	var bid0 := -1  # residential -> food store
	var bid1 := -1  # ghetto, first -> weapons store (conflict test)
	var bid3 := -1  # ghetto, second -> fence
	for b in city["blocks"]:
		if bid0 < 0 and b["zoning"] == "residential":
			bid0 = b["id"]
		elif bid1 < 0 and b["zoning"] == "ghetto":
			bid1 = b["id"]
		elif bid1 >= 0 and bid3 < 0 and b["zoning"] == "ghetto":
			bid3 = b["id"]
	TOP.call("a residential block exists for the food store", bid0 >= 0)
	TOP.call("two ghetto blocks exist (weapons demand + fence)", bid1 >= 0 and bid3 >= 0)

	# controlled npc_state: food store on bid0, weapons store on bid1, fence on bid3
	var npc := {
		"seed": 12345,
		"npcs": [],
		"ephemerals": [],
		"businesses": [
			{"id": 1001, "name": "Corner Deli", "kind": "store", "block_id": bid0, "category": "food",
			 "stock": {"food": 0.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
			{"id": 1002, "name": "Armory", "kind": "store", "block_id": bid1, "category": "weapons",
			 "stock": {"weapons": 1.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
			{"id": 1003, "name": "Fixer", "kind": "fence", "block_id": bid3, "category": "weapons",
			 "stock": {"weapons": 0.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
		],
		"roles": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
		"reports": [],
		"clues": [],
	}
	N._build_indexes(npc)
	var es = E.create(city, npc, 12345)

	# reference to the food store (id 1001) so tests can mutate its stock/suspicion
	var deli: Dictionary = {}
	for _b in npc["businesses"]:
		if _b["id"] == 1001:
			deli = _b

	# ========================================================================
	# §7.1 TRADE PRICING — vendors buy any item; Charisma sets the deal
	# ========================================================================
	var cheap = {"charisma": 0.0}
	var smooth = {"charisma": 1.0}
	var food = "fresh_sushi"  # food, tier 2
	var sp_low = E.sell_price_query(es, npc, bid0, cheap, food, 1)
	var sp_high = E.sell_price_query(es, npc, bid0, smooth, food, 1)
	TOP.call("high Charisma vendor pays more than low", sp_high["price"] > sp_low["price"])
	# sell fraction sits in [25%, 75%] for a legit store (§7.1)
	TOP.call("store sells at 25%->75% (low charisma)", sp_low["fraction"] >= 0.25 - 1e-6 and sp_low["fraction"] <= 0.75 + 1e-6)
	TOP.call("store sells at 25%->75% (high charisma)", sp_high["fraction"] >= 0.25 - 1e-6 and sp_high["fraction"] <= 0.75 + 1e-6)
	# buy fraction in [75%, 100%]; Charisma discount <= 25% (§7.1)
	var bp_low = E.buy_price_query(es, npc, bid0, cheap, food, 1)
	var bp_high = E.buy_price_query(es, npc, bid0, smooth, food, 1)
	TOP.call("buy fraction in [75%,100%] (low charisma, max charge)", bp_low["fraction"] >= 0.75 - 1e-6 and bp_low["fraction"] <= 1.0 + 1e-6)
	TOP.call("higher Charisma charges less to buy", bp_high["price"] <= bp_low["price"])

	# ========================================================================
	# §7.1 ARBITRAGE INVARIANT — buy then immediately sell at SAME stall is never profitable
	# ========================================================================
	var no_profit := true
	var break_even_at_max := true
	for id in es["catalog"]:
		var gap = E.arbitrage_gap(es, npc, bid0, smooth, id)
		if gap > 1e-6:
			no_profit = false
		var gap_low = E.arbitrage_gap(es, npc, bid0, cheap, id)
		if gap_low > 1e-6:
			no_profit = false
		if id == food:
			# at max charisma, store buy==sell (exactly break-even, never +)
			if abs(gap) > 1e-6:
				break_even_at_max = false
	TOP.call("no same-stall arbitrage: sell <= buy for every item (any charisma)", no_profit)
	TOP.call("max charisma is exactly break-even at a store (not a profit)", break_even_at_max)

	# ========================================================================
	# §7.1 BLOCK MARKET — supply/demand drives the price factor (§7.1)
	# ========================================================================
	# scarce (food stock 0) -> factor near cap; oversupplied (food stock 100) -> near floor
	deli["stock"]["food"] = 0.0
	var scarce = E.price_factor(es, npc, bid0, "food")
	deli["stock"]["food"] = 100.0
	var gluttonous = E.price_factor(es, npc, bid0, "food")
	TOP.call("scarcity pushes price factor up (toward cap)", scarce > gluttonous and scarce >= E.PRICE_CAP - 1e-6)
	TOP.call("abundance pushes price factor down (toward floor)", gluttonous <= E.PRICE_FLOOR + 1e-6)

	# ========================================================================
	# §7.1 CONFLICT raises weapon/armour demand (§7.1)
	# ========================================================================
	var w_base = E.price_factor(es, npc, bid1, "weapons")
	E.escalate_conflict(es, bid1, 1)
	var w_hot = E.price_factor(es, npc, bid1, "weapons")
	TOP.call("conflict raises weapons price factor", w_hot > w_base)
	# demand boost is capped by PRICE_CAP, so the factor can only rise, not explode
	TOP.call("conflict price stays within the scarcity cap", w_hot <= E.PRICE_CAP + 1e-6)

	# ========================================================================
	# §7.1 RESTOCK — legit daily, converges to equilibrium (price factor -> 1)
	# ========================================================================
	# start scarce (food = 0) on the food store
	deli["stock"]["food"] = 0.0
	var start_factor = E.price_factor(es, npc, bid0, "food")
	for day in range(0, 20):
		E.restock(es, npc, day)
	var end_factor = E.price_factor(es, npc, bid0, "food")
	TOP.call("restock converges the price factor toward equilibrium (1.0)", abs(end_factor - 1.0) < 0.1)
	TOP.call("converged from a scarce start toward 1.0", end_factor < start_factor)

	# ========================================================================
	# §7.1 FENCE — pays 10-25%; rare tier-4/5 marked up 150-250% (§7.1)
	# ========================================================================
	var rare = "hydra_rifle"  # weapons, tier 5
	var fence_price = E.market_price(es, npc, bid3, rare, "fence")
	var store_price = E.market_price(es, npc, bid3, rare, "store")
	# §7.1: fence rare markup 150-250% on top of the fair block price
	TOP.call("fence rare item marked up >= 150% vs the fair store price", fence_price >= 1.5 * store_price - 1e-6)
	# fence pays the player far less than a legit store (10-25% vs 25-75%)
	var fp = E.sell_price_query(es, npc, bid3, cheap, rare, 1)   # fence, charisma 0
	var sp = E.sell_price_query(es, npc, bid1, smooth, rare, 1)  # legit store, charisma 1
	TOP.call("fence pays 10-25% at min charisma", fp["fraction"] >= 0.10 - 1e-6 and fp["fraction"] <= 0.25 + 1e-6)
	TOP.call("fence pays less than any legit vendor (<= 25% vs 25-75%)", fp["fraction"] <= sp["fraction"] + 1e-6)

	# ========================================================================
	# §7.2 STOLEN — only via discovery; ledgers link seller; suspicion surcharge
	# ========================================================================
	TOP.call("item is not reported-stolen before discovery", not E.is_stolen(es, "militech_pistol"))
	# mark stolen only via a designed event (report)
	E.mark_stolen(es, "militech_pistol", "reported_theft", 3)
	TOP.call("item is reported-stolen after discovery/report", E.is_stolen(es, "militech_pistol"))
	# §7.2: selling a stolen item links the seller in the ledger
	var sres = E.sell_to_vendor(es, npc, bid3, cheap, "militech_pistol", 1)
	var links = E.ledgers_for(es, str(sres["biz_id"]))
	var linked = false
	for l in links:
		if l["item_id"] == "militech_pistol":
			linked = true
	TOP.call("ledger links the seller who handled the stolen item", linked)
	# §7.2 damages persist: suspicion-driven surcharge up to 50%, despite max Charisma
	# (the surcharge tracks the Economy block suspicion, driven by discovered thefts)
	es["blocks"][bid0]["suspicion"] = 0.0
	var clean = E.buy_price_query(es, npc, bid0, smooth, food, 1)["price"]
	es["blocks"][bid0]["suspicion"] = 0.5
	var marked = E.buy_price_query(es, npc, bid0, smooth, food, 1)["price"]
	TOP.call("50% suspicion inflates the buy price 1.5x despite max Charisma", abs(marked / clean - 1.5) < 0.01)

	# ========================================================================
	# §7.3 VAN — one delivery/block/night, one theft/night, discovered at dawn
	# ========================================================================
	# minimal npc_state: one merchant block + one van, so van theft is deterministic
	var van_npc := {
		"seed": 12345, "npcs": [], "roles": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
		"reports": [], "clues": [],
		"businesses": [
			{"id": 2001, "name": "Corner Deli", "kind": "store", "block_id": bid0, "category": "food",
			 "stock": {"food": 5.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
		],
		"ephemerals": [
			{"kind": "van", "block_id": bid0, "id": 99, "content": ["katana", "militech_pistol"],
			 "lock": "reinforced", "reported": false},
		],
	}
	N._build_indexes(van_npc)
	var ves = E.create(city, van_npc, 12345)
	var crime = C.create(city, van_npc)

	var delivered = E.night_delivery(ves, van_npc, 4)
	TOP.call("one delivery van per merchant block each night", delivered.size() >= 1 and delivered.has(bid0))

	var theft = E.van_theft(ves, van_npc, 4)
	TOP.call("exactly one van stolen per night", theft["items"].size() == 2)  # the two looted items
	TOP.call("theft is on a merchant block", theft["block"] >= 0)
	# NOT yet reported-stolen / not discovered: night, no witnesses (§7.2/§7.3)
	var still_hidden = true
	for it in theft["items"]:
		if E.is_stolen(ves, it):
			still_hidden = false
	TOP.call("stolen items are not 'reported' before dawn discovery", still_hidden)

	# discovered at DAWN even without witnesses (§7.3)
	var dawn = E.discover_van_theft(ves, van_npc, crime, 4, true)
	TOP.call("theft is discovered at dawn", dawn["discovered"])
	var discovered_all = true
	for it in theft["items"]:
		if not E.is_stolen(ves, it):
			discovered_all = false
	TOP.call("looted items become reported-stolen at dawn", discovered_all)
	# report + clue filed at the block (§7.3)
	TOP.call("a report was filed at the block", van_npc["reports"].size() >= 1)
	var has_clue = false
	for cl in van_npc["clues"]:
		if cl.get("type", "") == "van_theft":
			has_clue = true
	TOP.call("a clue was filed for the van theft", has_clue)
	# §8: theft registered with REPORT evidence (discovered, no witnesses required)
	var crime_found = false
	for c in crime["crimes"]:
		if c.get("kind", "") == "theft" and c.get("evidence", {}).has("report"):
			crime_found = true
	TOP.call("theft is registered in the crime state with report evidence", crime_found)

	# not discovered before dawn -> nothing happens (discovery timing §7.3)
	var night = E.discover_van_theft(E.create(city, van_npc, 12345), van_npc, C.create(city, van_npc), 5, false)
	TOP.call("not discovered before dawn (timing)", not night["discovered"])

	# ========================================================================
	# DETERMINITY (§2.1): identical ops across two fresh states -> same bytes
	# ========================================================================
	var es_a = E.create(city, npc, 777)
	var es_b = E.create(city, npc, 777)
	var ra = E.sell_price_query(es_a, npc, bid1, cheap, "hydra_rifle", 1)
	var rb = E.sell_price_query(es_b, npc, bid1, cheap, "hydra_rifle", 1)
	TOP.call("trade prices are deterministic (same seed -> same result)",
		JSON.stringify(ra) == JSON.stringify(rb))
	var va = E.van_theft(E.create(city, van_npc, 777), van_npc, 7)
	var vb = E.van_theft(E.create(city, van_npc, 777), van_npc, 7)
	TOP.call("van theft target is deterministic across processes", JSON.stringify(va) == JSON.stringify(vb))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
