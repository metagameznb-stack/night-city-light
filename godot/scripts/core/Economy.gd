# core/Economy.gd — §10 economy: trade, theft, laundering, delivery vans (§7).
# Deterministic layer built on Topology (merchant blocks / wealth / zone) and
# NPCs (businesses with stock, van content, report/clue hooks). Pure data + pure
# functions of (city, npc_state, economy sub-seed); byte-identical across
# processes (§2.1). Sub-seed "economy" is independent of the master seed.
#
#   var E = load("res://scripts/core/Economy.gd")
#   var es = E.create(city, npc_state, master_seed)
#
# Parts
#   §7.1 trade pricing — vendors buy any item; sell 25%->max75% (Charisma),
#         buy 100% with Charisma discount <=25%; NO same-stall arbitrage.
#   §7.1 block market — per-(block,category) supply/demand -> price factor,
#         restock equilibrium; conflict raises weapon/armour demand.
#   §7.1 fence — legit stock daily; fence stock every 2-3d, rare tier-4/5 at
#         150-250%, fences pay 10-25%.
#   §7.2 stolen — reported-stolen only via discovery/report (never omniscient);
#         ledgers link seller; suspicion fades slowly, up to 50% surcharge.
#   §7.3 van — one delivery van per merchant block/night; one theft/night;
#         discovered at dawn even w/o witnesses; looted -> reported-stolen.

const _ECON_SEED := "economy"

const PRICE_FLOOR := 0.5   # scarcity floor (abundant -> -50%)
const PRICE_CAP := 2.0     # scarcity cap (scarce -> +100%)
const SURCHARGE_CAP := 0.5 # up to +50% price after theft, despite Charisma (§7.2)
const SUSPICION_FADE := 0.05 # per day, suspicion erodes (§7.2 slow fade)
const FENCE_PAY_LO := 0.10 # fence buys 10% -> 25% of value (§7.2)
const FENCE_PAY_HI := 0.25
const STORE_PAY_LO := 0.25 # legit vendor buys 25% -> 75% (§7.1)
const STORE_PAY_HI := 0.75
const BUY_DISCOUNT := 0.25 # Charisma buys up to 25% off (§7.1)
const FENCE_RARE_MIN := 1.5 # tier-4/5 rare markup at fences (§7.1)
const FENCE_RARE_MAX := 2.5
const CONFLICT_BOOST := 2.0 # weapons/armor demand doubles under conflict (§7.1)

# item catalog: id -> [name, category, tier, base_value, weight]
const CATALOG := {
	"rod_broth": ["Ramen Broth", "food", 1, 15.0, 0.3],
	"synth_noodles": ["Synth Noodles", "food", 1, 25.0, 0.4],
	"fresh_sushi": ["Fresh Sushi", "food", 2, 60.0, 0.3],
	"clean_water": ["Bottled Water", "household", 1, 10.0, 0.3],
	"med_kit": ["Med Kit", "household", 2, 80.0, 0.5],
	"nano_python": ["Nano-Python OS", "tech", 2, 120.0, 0.1],
	"cyberdeck": ["Cyberdeck", "tech", 3, 400.0, 0.8],
	"quantum_chip": ["Quantum Chip", "tech", 4, 900.0, 0.2],
	"synth_oil": ["Synth Oil", "parts", 1, 30.0, 0.5],
	"power_cell": ["Power Cell", "parts", 3, 250.0, 1.0],
	"bulk_alloy": ["Bulk Alloy", "bulk", 1, 45.0, 5.0],
	"data_shard": ["Data Shard", "info", 2, 70.0, 0.05],
	"corp_secret": ["Corp Secret Files", "info", 3, 300.0, 0.1],
	"diamond_ring": ["Diamond Ring", "luxury", 3, 600.0, 0.2],
	"art_object": ["Art Object", "luxury", 4, 1500.0, 1.5],
	"holosnap": ["Limited Holosnap", "luxury", 5, 4000.0, 0.3],
	"katana": ["Katana", "weapons", 2, 200.0, 1.5],
	"militech_pistol": ["Militech Pistol", "weapons", 3, 550.0, 2.0],
	"nightstorm_smg": ["Nightstorm SMG", "weapons", 4, 900.0, 2.5],
	"hydra_rifle": ["Hydra Rifle", "weapons", 5, 1600.0, 4.0],
	"mk2_vest": ["Mk2 Body Vest", "cyberware", 2, 300.0, 1.5],
	"subdermal": ["Subdermal Armor", "cyberware", 4, 1200.0, 2.0],
}

# which retail business kinds sell to the player
const _RETAIL_KINDS := ["store", "food_stall", "corner_store", "fence"]

# which categories are "armor" (cyberware) vs "weapons" -> boosted by conflict
const _WEAPON_CAT := "weapons"
const _ARMOR_CAT := "cyberware"

# per-zone demand weights by category (0 = this zone doesn't care)
const _ZONE_DEMAND := {
	"commercial": {"food": 1.0, "tech": 0.8, "luxury": 0.6, "info": 0.4, "household": 0.3},
	"residential": {"food": 0.8, "household": 1.0, "tech": 0.4, "bulk": 0.3, "luxury": 0.2},
	"industrial": {"parts": 1.0, "bulk": 1.0, "tech": 0.5, "food": 0.3},
	"ghetto": {"weapons": 0.9, "black_market": 1.0, "info": 0.7, "cyberware": 0.8, "food": 0.4},
	"corporate": {"tech": 1.0, "info": 0.9, "luxury": 0.8, "cyberware": 0.4},
}

# --- main entry -------------------------------------------------------------

static func create(city: Dictionary, npc_state: Dictionary, master_seed: int) -> Dictionary:
	var SB = load("res://scripts/core/SeedBank.gd")
	var econ_seed = int(SB.derive(master_seed, _ECON_SEED))
	var state: Dictionary = {
		"seed": econ_seed,
		"catalog": CATALOG.duplicate(true),
		"blocks": {},
		"stolen": {},     # item_id -> {reason, day, sold}
		"ledgers": {},    # biz_id -> [ {item_id, day} ]
		"day": 0,
		"_pending_theft": {},
	}
	for b in city["blocks"]:
		state["blocks"][b["id"]] = {
			"zone": b["zoning"], "wealth": b["wealth"],
			"supply": {}, "conflict": 0, "suspicion": 0.0,
		}
	return state

# --- catalog / defs ---------------------------------------------------------

static func _item_def(state: Dictionary, item_id: String) -> Dictionary:
	if not state["catalog"].has(item_id):
		return {}
	var d = state["catalog"][item_id]  # [name, category, tier, value, weight]
	return {"name": d[0], "category": d[1], "tier": int(d[2]), "value": float(d[3]), "weight": float(d[4])}

static func base_value(state: Dictionary, item_id: String) -> float:
	var d = _item_def(state, item_id)
	return d.get("value", 0.0)

static func item_def(state: Dictionary, item_id: String) -> Dictionary:
	return _item_def(state, item_id)

static func is_rare(state: Dictionary, item_id: String) -> bool:
	return _item_def(state, item_id).get("tier", 0) >= 4

# --- NPC helpers ------------------------------------------------------------

static func _biz_list(npc_state: Dictionary) -> Array:
	if npc_state.has("businesses"):
		return npc_state["businesses"]
	var out: Array = []
	for npc in npc_state.get("npcs", []):
		if npc.is_dict() and _RETAIL_KINDS.has(npc.get("kind", "")):
			out.append(npc)
	return out

static func _biz_count_on(npc_state: Dictionary, bid: int, category: String) -> int:
	var n = 0
	for biz in _biz_list(npc_state):
		if biz.get("block_id") == bid and biz.get("category") == category:
			n += 1
	return maxi(n, 1)

static func _first_retail(npc_state: Dictionary, bid: int) -> Dictionary:
	for biz in _biz_list(npc_state):
		if biz.get("block_id") == bid:
			return biz
	return {}

static func _vendor_of_kind(npc_state: Dictionary, bid: int, kind: String) -> Dictionary:
	for biz in _biz_list(npc_state):
		if biz.get("block_id") == bid and biz.get("kind") == kind:
			return biz
	return {}

static func _merchant_blocks(npc_state: Dictionary) -> Array:
	var out: Array = []
	for biz in _biz_list(npc_state):
		if not out.has(biz["block_id"]):
			out.append(biz["block_id"])
	return out

# --- §7.1 / §7.1 block market: price factor from supply & demand ------------

static func _demand_target(state: Dictionary, bid: int, category: String, conflict: int) -> float:
	var blk = state["blocks"].get(bid, {})
	var w = _ZONE_DEMAND.get(blk.get("zone", ""), {}).get(category, 0.0)
	if w <= 0.0:
		return 0.0  # this zone doesn't demand this category
	var demand = (0.6 + float(blk.get("wealth", 0.0))) * w
	if conflict > 0 and (category == _WEAPON_CAT or category == _ARMOR_CAT):
		demand *= CONFLICT_BOOST  # conflict drives weapons/armor demand up (§7.1)
	return demand

static func _block_supply(state: Dictionary, npc_state: Dictionary, bid: int, category: String) -> float:
	var total = 0.0
	for biz in _biz_list(npc_state):
		if biz.get("block_id") == bid and biz["stock"].has(category):
			total += float(biz["stock"][category])
	return total

static func price_factor(state: Dictionary, npc_state: Dictionary, bid: int, category: String) -> float:
	var blk = state["blocks"].get(bid, {})
	blk["supply"][category] = _block_supply(state, npc_state, bid, category)
	var supply = maxf(blk["supply"].get(category, 0.0), 0.1)
	var target = _demand_target(state, bid, category, blk.get("conflict", 0))
	if target <= 0.0:
		return 1.0  # no local demand -> fair (base) price
	return clampf(target / supply, PRICE_FLOOR, PRICE_CAP)

static func block_price_factors(state: Dictionary, npc_state: Dictionary, bid: int) -> Dictionary:
	var out: Dictionary = {}
	for biz in _biz_list(npc_state):
		if biz.get("block_id") != bid:
			continue
		var cat = biz.get("category", "")
		if cat != "" and not out.has(cat):
			out[cat] = price_factor(state, npc_state, bid, cat)
	return out

# --- §7.1 trade pricing (Charisma) ------------------------------------------

static func _hash01(seed: int, a: int, b: int) -> float:
	var N = load("res://scripts/core/Noise.gd")
	# Noise.value2d in [-1,1] -> [0,1], deterministic per (a,b)
	return 0.5 + 0.5 * N.value2d(seed, float(a), float(b))

static func market_price(state: Dictionary, npc_state: Dictionary, bid: int, item_id: String, kind: String) -> float:
	var d = _item_def(state, item_id)
	if d.is_empty():
		return 0.0
	var pf = price_factor(state, npc_state, bid, d["category"])
	var price = d["value"] * pf
	# fence rare (tier-4/5) markup 150-250% (§7.1)
	if kind == "fence" and is_rare(state, item_id):
		var m = FENCE_RARE_MIN + (FENCE_RARE_MAX - FENCE_RARE_MIN) * _hash01(state["seed"], item_id.hash(), bid)
		price *= m
	# damages persist: suspicion-driven surcharge up to 50% (§7.2)
	price *= (1.0 + state["blocks"].get(bid, {}).get("suspicion", 0.0))
	return price

static func _sell_fraction(kind: String, charisma: float) -> float:
	# fraction of market price the vendor PAYS when buying from the player (§7.1)
	if kind == "fence":
		return FENCE_PAY_LO + charisma * (FENCE_PAY_HI - FENCE_PAY_LO)  # 10% -> 25%
	return STORE_PAY_LO + charisma * (STORE_PAY_HI - STORE_PAY_LO)  # 25% -> 75%

static func _buy_fraction(kind: String, charisma: float) -> float:
	# fraction of market price the vendor CHARGES when selling to the player (§7.1)
	return 1.0 - charisma * BUY_DISCOUNT  # 100% -> 75%

static func sell_to_vendor(state: Dictionary, npc_state: Dictionary, bid: int, talents: Dictionary, item_id: String, qty: int = 1) -> Dictionary:
	var d = _item_def(state, item_id)
	if d.is_empty():
		return {"error": "unknown_item"}
	var biz = _first_retail(npc_state, bid)
	if biz.is_empty():
		return {"error": "no_vendor"}
	var kind = biz.get("kind", "store")
	var charisma = float(talents.get("charisma", 0.5))
	var mp = market_price(state, npc_state, bid, item_id, kind)
	var frac = _sell_fraction(kind, charisma)
	var price = mp * frac * float(qty)
	biz["stock"][d["category"]] = float(biz["stock"].get(d["category"], 0.0)) + float(qty)
	# §7.2 ledger: link the seller when the item is stolen
	var stolen = is_stolen(state, item_id)
	if stolen:
		_ledger(state, str(biz.get("id", "")), item_id, state["day"])
	return {"price": price, "unit": price / float(qty), "biz_id": biz.get("id", ""),
			"kind": kind, "stolen": stolen, "fraction": frac}

static func buy_from_vendor(state: Dictionary, npc_state: Dictionary, bid: int, talents: Dictionary, item_id: String, qty: int = 1) -> Dictionary:
	var d = _item_def(state, item_id)
	if d.is_empty():
		return {"error": "unknown_item"}
	var biz = _first_retail(npc_state, bid)
	if biz.is_empty():
		return {"error": "no_vendor"}
	var kind = biz.get("kind", "store")
	var charisma = float(talents.get("charisma", 0.5))
	var mp = market_price(state, npc_state, bid, item_id, kind)
	var frac = _buy_fraction(kind, charisma)
	var price = mp * frac * float(qty)
	if biz["stock"].has(d["category"]):
		biz["stock"][d["category"]] = max(0.0, float(biz["stock"][d["category"]]) - float(qty))
	return {"price": price, "unit": price / float(qty), "biz_id": biz.get("id", ""),
			"kind": kind, "fraction": frac}

static func arbitrage_gap(state: Dictionary, npc_state: Dictionary, bid: int, talents: Dictionary, item_id: String) -> float:
	# §7.1: profit from buy-then-immediately-sell at the SAME stall must be <=0.
	# Non-mutating quote: compares the vendor's charge vs pay at this market state.
	var buy = buy_price_query(state, npc_state, bid, talents, item_id, 1)
	var sell = sell_price_query(state, npc_state, bid, talents, item_id, 1)
	if buy.has("error") or sell.has("error"):
		return 0.0
	return sell["price"] - buy["price"]

# --- non-mutating price quotes (§7.1) ---------------------------------------

static func sell_price_query(state: Dictionary, npc_state: Dictionary, bid: int, talents: Dictionary, item_id: String, qty: int = 1) -> Dictionary:
	# what a vendor PAYS to buy the item from the player, right now (no stock change)
	var d = _item_def(state, item_id)
	if d.is_empty():
		return {"error": "unknown_item"}
	var biz = _first_retail(npc_state, bid)
	if biz.is_empty():
		return {"error": "no_vendor"}
	var kind = biz.get("kind", "store")
	var charisma = float(talents.get("charisma", 0.5))
	var mp = market_price(state, npc_state, bid, item_id, kind)
	var frac = _sell_fraction(kind, charisma)
	return {"price": mp * frac * float(qty), "unit": mp * frac, "kind": kind, "fraction": frac, "market": mp}

static func buy_price_query(state: Dictionary, npc_state: Dictionary, bid: int, talents: Dictionary, item_id: String, qty: int = 1) -> Dictionary:
	# what a vendor CHARGES to sell the item to the player, right now (no stock change)
	var d = _item_def(state, item_id)
	if d.is_empty():
		return {"error": "unknown_item"}
	var biz = _first_retail(npc_state, bid)
	if biz.is_empty():
		return {"error": "no_vendor"}
	var kind = biz.get("kind", "store")
	var charisma = float(talents.get("charisma", 0.5))
	var mp = market_price(state, npc_state, bid, item_id, kind)
	var frac = _buy_fraction(kind, charisma)
	return {"price": mp * frac * float(qty), "unit": mp * frac, "kind": kind, "fraction": frac, "market": mp}

# --- §7.1 restock: legit daily, fence every 2-3d ---------------------------

static func restock(state: Dictionary, npc_state: Dictionary, day: int) -> Array:
	state["day"] = day
	var acted: Array = []
	for biz in _biz_list(npc_state):
		var bid = biz["block_id"]
		var blk = state["blocks"].get(bid, {})
		var cat = biz.get("category", "")
		var is_fence = biz.get("kind", "") == "fence"
		if is_fence:
			# fence restocks every 3rd day (days 2, 5, 8, ...); add a rare tier-4/5
			if day % 3 == 2 and cat != "":
				_fence_regen(state, npc_state, bid, biz)
			acted.append(biz.get("id", ""))
			continue
		if cat == "":
			acted.append(biz.get("id", ""))
			continue
		# legit daily restock toward block demand equilibrium
		var target = _demand_target(state, bid, cat, blk.get("conflict", 0))
		var per_biz = target / float(_biz_count_on(npc_state, bid, cat))
		var current = float(biz["stock"].get(cat, 0.0))
		var diff = per_biz - current
		var add = min(max(0.0, diff), 5.0)
		biz["stock"][cat] = current + add
		acted.append(biz.get("id", ""))
	_fade_suspicion(state)
	return acted

static func _fence_regen(state: Dictionary, npc_state: Dictionary, bid: int, biz: Dictionary) -> void:
	# add 1-2 rare tier-4/5 items at 150-250% (§7.1). Deterministic pick.
	var rares: Array = []
	for id in state["catalog"]:
		if is_rare(state, id):
			rares.append(id)
	if rares.is_empty():
		return
	var idx = int(state["day"]) % rares.size()
	var item_id = rares[idx]
	biz["stock"][state["catalog"][item_id][1]] = float(biz["stock"].get(state["catalog"][item_id][1], 0.0)) + 1.0

# --- §7.2 stolen / ledgers / suspicion --------------------------------------

static func is_stolen(state: Dictionary, item_id: String) -> bool:
	return state["stolen"].has(item_id)

static func mark_stolen(state: Dictionary, item_id: String, reason: String, day: int) -> void:
	state["stolen"][item_id] = {"reason": reason, "day": day, "sold": false}

static func _ledger(state: Dictionary, biz_id: String, item_id: String, day: int) -> void:
	if not state["ledgers"].has(biz_id):
		state["ledgers"][biz_id] = []
	state["ledgers"][biz_id].append({"item_id": item_id, "day": day})

static func ledgers_for(state: Dictionary, biz_id: String) -> Array:
	return state["ledgers"].get(biz_id, [])

static func _fade_suspicion(state: Dictionary) -> void:
	for bid in state["blocks"]:
		state["blocks"][bid]["suspicion"] = maxf(0.0, float(state["blocks"][bid].get("suspicion", 0.0)) - SUSPICION_FADE)

# --- §7.1 conflict raises weapon/armour demand ------------------------------

static func escalate_conflict(state: Dictionary, bid: int, amount: int = 1) -> void:
	var blk = state["blocks"].get(bid, {})
	blk["conflict"] = maxi(blk.get("conflict", 0), amount)

# --- §7.3 delivery van: nightly delivery + one theft/night, dawn discovery --

static func night_delivery(state: Dictionary, npc_state: Dictionary, day: int) -> Array:
	# one van per merchant block is delivered once per night (§7.3)
	state["day"] = day
	return _merchant_blocks(npc_state)

static func van_theft(state: Dictionary, npc_state: Dictionary, day: int) -> Dictionary:
	# exactly one merchant block's van is robbed that night (§7.3), deterministic
	var blocks = _merchant_blocks(npc_state)
	if blocks.is_empty():
		return {"block": null, "items": []}
	var bid = blocks[state["seed"] % maxi(blocks.size(), 1)]
	var van = _van_on(state, npc_state, bid)
	if van.is_empty():
		return {"block": bid, "items": []}
	state["_pending_theft"] = {"block": bid, "van_id": van.get("id", 0), "items": van.get("content", []),
		"day": day, "discovered": false}
	return {"block": bid, "van_id": van.get("id", 0), "items": van.get("content", [])}

static func _van_on(state: Dictionary, npc_state: Dictionary, bid: int) -> Dictionary:
	for e in npc_state.get("ephemerals", []):
		if e is Dictionary and e.get("kind", "") == "van" and e.get("block_id") == bid:
			return e
	return {}

static func discover_van_theft(state: Dictionary, npc_state: Dictionary, crime_state: Dictionary, day: int, at_dawn: bool = true) -> Dictionary:
	# §7.3 discovered at DAWN even without witnesses; looted -> reported-stolen
	if not at_dawn:
		return {"discovered": false}
	var p = state.get("_pending_theft", {})
	if p.is_empty():
		return {"discovered": false}
	var bid = p["block"]; var items = p["items"]
	for item_id in items:
		mark_stolen(state, item_id, "van_theft_discovered", day)  # via discovery (§7.2)
	# damage + suspicion on the block's business (§7.2): grievance persists,
	# and the Economy block suspicion drives a price surcharge (faded slowly)
	var blk = state["blocks"].get(bid, {})
	blk["suspicion"] = minf(SURCHARGE_CAP, float(blk.get("suspicion", 0.0)) + 0.6)
	var N = load("res://scripts/core/NPCs.gd")
	var biz = _first_retail(npc_state, bid)
	if not biz.is_empty():
		N.suspicion_add(npc_state, biz.get("id", 0), 0.6)
		N.grievance_add(npc_state, biz.get("id", 0), 0.5)
		N.add_report(npc_state, {"subject_ref": bid, "type": "reported_theft", "block_id": bid, "day": day, "evidence": {"report": true}})
		N.add_clue(npc_state, {"subject_ref": bid, "type": "van_theft", "block_id": bid, "day": day, "clue": "looted van"})
	# §8 evidence: registered theft with REPORT evidence (discovered, no witnesses needed)
	if crime_state != null and not crime_state.is_empty():
		var C = load("res://scripts/core/Crime.gd")
		C.register(crime_state, {"kind": "theft", "block_id": bid, "severity": 2, "evidence": {"report": true}})
	state["day"] = day
	state.erase("_pending_theft")
	return {"discovered": true, "block": bid, "items": items}
