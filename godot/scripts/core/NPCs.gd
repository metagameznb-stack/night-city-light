# core/NPCs.gd — NPC identities, roles, schedules & business memory
#
# Specs: §2.1 persistence categories, §2.2 NPC identity & business memory,
#        §4.1 schedules & navigation, §7.2 reporting/laundering, §7.3 delivery vans.
#
# Deterministic. §2.1 requires "independent, derived seeds for ... NPC roles,
# economy ... so one subsystem change does not needlessly reshuffle unrelated
# content" — so NPCs derive their OWN sub-seed ("npcs") plus one per-block
# sub-seed. A change here never perturbs geography/architecture/utility.
#
# Model (§2.2):
#   * Routine citizens are EPHEMERAL: deterministic templates, spawned with
#     block activity, despawn on unload (§4.1). Not persisted (§2.1).
#   * Role-bound NPCs (owners, cops, gangsters, corp sec, fixers, workers) get
#     STABLE identities, can DIE, are not immortal (§2.2).
#   * Businesses retain persistent stock/ownership/reputation/grievance/suspicion
#     INDEPENDENT of which ephemeral NPC currently staffs them (§2.2).
#   * Reports/clues persist after witnesses despawn (§2.2). Stable quest roles are
#     resolvable to individuals RETROACTIVELY by role/occupation/location/traits
#     (§2.2).
#   * Faction vehicles attach per §4.1 (cop->police, corp->corp, one van per gang
#     per block; one night delivery van per merchant block per §7.3).

extends RefCounted

const PHASES := ["morning", "am_commute", "daytime", "pm_commute", "night"]

const _FIRST := ["V", "Jin", "Kara", "Dex", "Ryu", "Evelyn", "Roy", "Judy", "Olga",
	"Raven", "Sofia", "Ken", "Nina", "Max", "Panam", "Sandra"]
const _LAST := ["Takayama", "Voss", "Nakamura", "Rey", "Silva", "Chen", "Volkov",
	"Costa", "Kim", "Rossi", "Ade", "Mbeki", "Ibarra", "Diaz", "Osei", "Novak"]
const _BIZ := ["Sakura Ramen", "Cyber Clinic", "Tech Den", "Night Market", "The Kabuki",
	"Mox Vault", "Maelstrom Market", "Viper Lounge", "Bio-Tech", "Scavenger Supply",
	"Jig-Jig", "Rocks", "NetWatch Kiosk", "Wraith Racks"]

# --- deterministic entropy (§2.1) -------------------------------------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _rng() -> Object:
	return load("res://scripts/core/RNG.gd")

static func _topo() -> Object:
	return load("res://scripts/core/Topology.gd")

static func _sub(master_seed: int, label: String) -> int:
	return _sb().derive(master_seed, label)

static func _pick(state: Dictionary, pool: Array):
	return pool[_rng().rand_below(state, pool.size())]

static func _name(state: Dictionary) -> String:
	return _pick(state, _FIRST) + " " + _pick(state, _LAST)

# --- block/intersection geometry (mirrors Topology) -------------------------

static func _block_xy(city: Dictionary, bid: int) -> Array:
	var stride = city["meta"]["cols"] - 1
	return [bid % stride, int(bid / stride)]

static func _intersection_id(city: Dictionary, gx: int, gy: int) -> int:
	return _topo().int_id(gx, gy)

static func _influence(city: Dictionary, faction_id: String, bid: int) -> float:
	return _topo().influence(city, faction_id, bid)

# --- main entry -------------------------------------------------------------

static func create(city: Dictionary, master_seed: int) -> Dictionary:
	var npcs_seed = _sub(master_seed, "npcs")
	var state = {
		"seed": npcs_seed,
		"businesses": [], "npcs": [], "ephemerals": [], "roles": [],
		"reports": [], "clues": [], "vans": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
	}
	var blocks = _blocks_sorted(city)
	# one running block index so ids are stable and gap-free per block
	var biz_counter = 0
	var npc_counter = 0
	var eph_counter = 0
	var van_counter = 0
	for b in blocks:
		var bid = b["id"]
		var brs = _rng().new_state(_sub(npcs_seed, "block_" + str(bid)))
		var wealth = b["wealth"]
		var zone = b["zoning"]
		# businesses + owners/staff
		var biz = _businesses(state, brs, b, biz_counter)
		for z in biz:
			state["businesses"].append(z)
		biz_counter += 1
		# role-bound NPCs (stable, dieable)
		_roles(state, brs, city, b, biz, npc_counter, wealth, zone)
		npc_counter += 1
		# faction roles (police/corp/gang) where influenced
		_factions(state, brs, city, b, npc_counter)
		npc_counter += 1
		# ephemeral routine citizens (spawn with block activity)
		_ephemerals(state, brs, b, biz, wealth, zone, eph_counter)
		eph_counter += 1
		# night delivery van on merchant blocks (§7.3)
		if _has_merchant(biz):
			var rich = wealth > 0.55
			state["vans"].append({
				"id": "van_" + str(van_counter), "block_id": bid,
				"content": _van_stock(biz), "reported": false,
				"lock": "external" if rich else "reinforced",
			})
			van_counter += 1
	_build_indexes(state)
	return state

static func _blocks_sorted(city: Dictionary) -> Array:
	var arr = city["blocks"].duplicate()
	arr.sort_custom(func(a, b): return a["id"] < b["id"])
	return arr

# --- businesses (persistent memory, §2.2/§7.3) ------------------------------

static func _category_pool(zone: String) -> Array:
	match zone:
		"commercial": return ["food", "tech", "luxury"]
		"industrial": return ["tech", "parts", "bulk"]
		"corporate": return ["tech", "info", "luxury"]
		"ghetto": return ["black_market", "weapons", "info", "cyberware"]
		_: return ["food", "household"]

static func _businesses(state: Dictionary, s: Dictionary, b: Dictionary, counter: int) -> Array:
	var biz = []
	var zone = b["zoning"]
	var bid = b["id"]
	var cats = _category_pool(zone)
	var names = []
	match zone:
		"commercial":
			names = ["Sakura Ramen", "Night Market"]
		"industrial":
			names = ["Scavenger Supply"]
		"corporate":
			names = ["NetWatch Kiosk"]
		"ghetto":
			names = ["Maelstrom Market", "Viper Lounge"]
		"residential":
			names = ["Jig-Jig"]
	var biz_id = "biz_" + str(counter)
	for i in names.size():
		var owner = {
			"id": "role_owner_" + str(bid) + "_" + str(i),
			"name": _name(s), "kind": "role", "role": "owner",
			"occupation": "business owner", "faction": _ownfaction(zone),
			"block_id": bid, "business_id": biz_id, "home_block_id": bid,
			"alive": true, "hp": 3, "wealth": b["wealth"],
			"schedule": _schedule(s, bid, bid, biz_id), "traits": {},
			"vehicle_id": ("car_owner_" + str(bid) + "_" + str(i)) if _rng().rand_bool(s) else null,
		}
		state["npcs"].append(owner)
		# owners are stable quest roles resolvable retroactively (§2.2)
		state["roles"].append({
			"id": owner["id"], "block_id": bid, "occupation": "business owner",
			"faction": owner["faction"], "traits": {},
			"clue_ref": "clue_" + owner["id"], "alive_hint": true,
		})
		var shop = {
			"id": biz_id, "block_id": bid, "kind": _biz_kind(zone, i),
			"ownership": _ownfaction(zone), "owner_id": owner["id"],
			"stock": {}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0,
			"staff": [owner["id"]], "locked_grievance": false,
			"night_van": false,
		}
		# deterministic seed stock (§7.3: legitimate stock refreshes daily)
		for c in cats:
			shop["stock"][c] = 5 + _rng().rand_int(s, 0, 15)
		shop["night_van"] = true
		biz.append(shop)
	return biz

static func _biz_kind(zone: String, i: int) -> String:
	match zone:
		"commercial": return ["store", "food_stall"][i % 2]
		"industrial": return "warehouse"
		"corporate": return "office"
		"ghetto": return ["fence", "club"][i % 2]
		"residential": return "corner_store"
	return "store"

static func _ownfaction(zone: String) -> String:
	match zone:
		"corporate": return "corp"
		"ghetto": return "gang_0"
		_: return "civilian"

# --- role-bound NPCs (stable identities, §2.2) ------------------------------

static func _roles(state: Dictionary, s: Dictionary, city: Dictionary, b: Dictionary, biz: Array, counter: int, wealth: float, zone: String) -> void:
	var bid = b["id"]
	# residents/workers on residential & industrial blocks
	if zone == "residential" or zone == "industrial":
		var nworkers = 2 + _rng().rand_int(s, 0, 2)
		for w in nworkers:
			var wb = _near_block(city, s, b, "residential", bid)
			var role = "resident" if zone == "residential" else "warehouse_worker"
			_add_role(state, s, "role_worker_" + str(bid) + "_" + str(w), role,
				"Civilian", bid, null, wb, wealth, {})
	# fixers operate in commerce & ghetto
	if zone == "commercial" or zone == "ghetto":
		_add_role(state, s, "role_fixer_" + str(bid), "fixer",
			("gang_0" if zone == "ghetto" else "civilian"), bid, null, bid, wealth,
			{"clothing": "hood", "known_location": "the market"})

static func _factions(state: Dictionary, s: Dictionary, city: Dictionary, b: Dictionary, counter: int) -> void:
	var bid = b["id"]
	var wealth = b["wealth"]
	# police block gets officers (§4.1: police cars attach to block police)
	if _influence(city, "police", bid) > 0.35:
		var n = 2
		if b.get("hq") == "police":
			n = 3
		for i in n:
			_add_role(state, s, "role_cop_" + str(bid) + "_" + str(i), "police officer",
				"police", bid, null, bid, wealth, {"clothing": "uniform"})
	# corp sec near corporate HQ / corporate blocks (§4.1: corp vehicles)
	if _influence(city, "corp", bid) > 0.4:
		var n = 1 if b.get("hq") != "corp" else 2
		for i in n:
			_add_role(state, s, "role_csec_" + str(bid) + "_" + str(i), "corporate security",
				"corp", bid, null, bid, wealth, {"clothing": "suit"})
	# gangs on their blocks (§4.1: one representative vehicle per gang per block)
	var gid = _gang_on_block(city, bid)
	if gid != "":
		for i in 2:
			_add_role(state, s, "role_gang_" + str(bid) + "_" + str(i), "gang member",
				gid, bid, null, bid, wealth, {"clothing": "colors"})

static func _gang_on_block(city: Dictionary, bid: int) -> String:
	var best_id = ""
	var best = -1.0
	for f in city["factions"]:
		if f["kind"] != "gang":
			continue
		var inf = _influence(city, f["id"], bid)
		if inf > best:
			best = inf
			best_id = f["id"]
	return best_id

static func _add_role(state: Dictionary, s: Dictionary, id: String, role: String, faction: String,
		work_block: int, business_id, home_block: int, wealth: float, traits: Dictionary) -> void:
	var schedule = _schedule(s, work_block, home_block, business_id)
	var vhid = _rng().rand_bool(s)
	state["npcs"].append({
		"id": id, "name": _name(s), "kind": "role", "role": role,
		"occupation": role, "faction": faction, "block_id": work_block,
		"business_id": business_id, "home_block_id": home_block,
		"alive": true, "hp": _hp(role), "wealth": wealth,
		"schedule": schedule, "traits": traits,
		"vehicle_id": ("cop_" + str(work_block)) if role == "police officer"
			else ("corp_" + str(work_block)) if role == "corporate security"
			else ("gang_" + str(work_block)) if role == "gang member"
			else ("car_" + id) if vhid else null,
	})
	# stable quest role resolvable retroactively (§2.2)
	if role in ["fixer", "police officer", "corporate security", "gang member", "business owner"]:
		state["roles"].append({
			"id": id, "block_id": work_block, "occupation": role,
			"faction": faction, "traits": {"clothing": traits.get("clothing"),
				"known_location": traits.get("known_location")},
			"clue_ref": "clue_" + id, "alive_hint": true,
		})

static func _hp(role: String) -> int:
	match role:
		"police officer": return 3
		"corporate security": return 3
		"gang member": return 2
		_: return 3

# --- schedules (§4.1: AM/PM commutes, workplace/daytime, home/nighttime) -----

static func _schedule(s: Dictionary, work_block: int, home_block: int, business_id) -> Array:
	var commute = "road"
	return [
		{"phase": "morning", "loc": "home", "place_id": home_block},
		{"phase": "am_commute", "loc": "road", "place_id": commute},
		{"phase": "daytime", "loc": "work", "place_id": business_id if business_id != null else work_block},
		{"phase": "pm_commute", "loc": "road", "place_id": commute},
		{"phase": "night", "loc": "home", "place_id": home_block},
	]

static func _near_block(city: Dictionary, s: Dictionary, b: Dictionary, zone: String, bid: int) -> int:
	var candidates := []
	for cb in _blocks_sorted(city):
		if cb["zoning"] == zone and cb["id"] != bid:
			candidates.append(cb["id"])
	if candidates.is_empty():
		return bid
	return candidates[_rng().rand_below(s, candidates.size())]

# --- ephemeral routine citizens (§4.1) --------------------------------------

static func _ephemerals(state: Dictionary, s: Dictionary, b: Dictionary, biz: Array, wealth: float, zone: String, counter: int) -> void:
	var bid = b["id"]
	var activity = _activity(wealth, zone)
	var n = clampf(int(activity * 8.0), 0, 22)
	# residential blocks lean home-bound, commercial/ghetto lean street-bound
	var wander = 1.0
	if zone == "residential":
		wander = 0.6
	elif zone == "corporate":
		wander = 0.3
	elif zone == "ghetto":
		wander = 1.2
	for i in n:
		var wb = _rng().rand_bool(s)
		var home = bid
		var work = bid
		var schedule = _schedule(s, work, home, null)
		state["ephemerals"].append({
			"id": "eph_" + str(counter) + "_" + str(i), "block_id": bid,
			"kind": "ephemeral", "role": "civilian", "alive": true, "active": true,
			"home_block_id": home, "work_block_id": work, "wealth": wealth,
			"schedule": schedule, "traits": {"clothing": _civilian_cloth(s)},
			"vehicle_id": ("car_eph_" + str(counter) + "_" + str(i)) if _rng().rand_bool(s) else null,
		})

static func _activity(wealth: float, zone: String) -> float:
	var w := 1.0
	match zone:
		"commercial": w = 1.4
		"industrial": w = 1.1
		"residential": w = 1.0
		"corporate": w = 0.4
		"ghetto": w = 1.3
	return clampf(wealth * w, 0.05, 1.0)

static func _civilian_cloth(s: Dictionary) -> String:
	var p := ["street", "business", "workwear", "casual", "tech"]
	return p[_rng().rand_below(s, p.size())]

static func _has_merchant(biz: Array) -> bool:
	for z in biz:
		if z["kind"] in ["store", "food_stall", "fence", "corner_store", "warehouse"]:
			return true
	return false

static func _van_stock(biz: Array) -> Dictionary:
	var out := {}
	for z in biz:
		for c in z["stock"].keys():
			out[c] = out.get(c, 0) + 2
	return out

# --- business memory ops (§2.2/§7.2: independent of staff) -------------------

static func _biz(state: Dictionary, biz_id) -> Dictionary:
	return state["indexes"]["biz_by_id"][str(biz_id)]

static func staff(state: Dictionary, biz_id, npc_id) -> void:
	var z = _biz(state, biz_id)
	if npc_id not in z["staff"]:
		z["staff"].append(npc_id)

static func unstaff(state: Dictionary, biz_id, npc_id) -> void:
	var z = _biz(state, biz_id)
	var idx = z["staff"].find(npc_id)
	if idx >= 0:
		z["staff"].remove_at(idx)

static func add_stock(state: Dictionary, biz_id, category: String, qty: int) -> void:
	var z = _biz(state, biz_id)
	z["stock"][category] = z["stock"].get(category, 0) + qty

static func take_stock(state: Dictionary, biz_id, category: String, qty: int) -> void:
	var z = _biz(state, biz_id)
	z["stock"][category] = maxi(0, z["stock"].get(category, 0) - qty)

static func reputation_add(state: Dictionary, biz_id, amt: float) -> void:
	var z = _biz(state, biz_id)
	z["reputation"] = clampf(z["reputation"] + amt, 0.0, 1.0)

# §2.2: business grievance is persistent and independent of staff.
static func grievance_add(state: Dictionary, biz_id, amt: float) -> void:
	var z = _biz(state, biz_id)
	z["grievance"] = clampf(z["grievance"] + amt, 0.0, 1.0)

static func suspicion_add(state: Dictionary, biz_id, amt: float) -> void:
	var z = _biz(state, biz_id)
	z["suspicion"] = clampf(z["suspicion"] + amt, 0.0, 1.0)

# §7.2: paying owed damages clears the account; residual suspicion fades slowly,
# allowing up to a 50% surcharge despite Charisma.
static func pay_grievance(state: Dictionary, biz_id) -> void:
	var z = _biz(state, biz_id)
	z["grievance"] = 0.0
	if not z["locked_grievance"]:
		z["suspicion"] = clampf(z["suspicion"] + 0.5, 0.0, 1.0)

# --- reports & clues: persist after witnesses despawn (§2.2) -----------------

static func add_report(state: Dictionary, r: Dictionary) -> String:
	r["id"] = "rep_" + str(state["reports"].size())
	state["reports"].append(r)
	return r["id"]

static func add_clue(state: Dictionary, c: Dictionary) -> String:
	c["id"] = "clue_" + str(state["clues"].size())
	state["clues"].append(c)
	return c["id"]

static func reports_for(state: Dictionary, subject_ref) -> Array:
	var out := []
	for r in state["reports"]:
		if r.get("subject_ref") == subject_ref:
			out.append(r)
	return out

static func clues_for(state: Dictionary, subject_ref) -> Array:
	var out := []
	for c in state["clues"]:
		if c.get("subject_ref") == subject_ref:
			out.append(c)
	return out

# --- death (§2.2: role NPCs can die, not immortal) ---------------------------

static func kill(state: Dictionary, npc_id) -> void:
	var npc = state["indexes"]["npc_by_id"][str(npc_id)]
	if npc != null:
		npc["alive"] = false
		# stable role stays resolvable retroactively even after death (§2.2)
		var role = _role_by_id(state, npc_id)
		if role != null:
			role["alive_hint"] = false

static func is_alive(state: Dictionary, npc_id) -> bool:
	var npc = state["indexes"]["npc_by_id"][str(npc_id)]
	return npc != null and npc["alive"]

static func _role_by_id(state: Dictionary, npc_id) -> Dictionary:
	for r in state["roles"]:
		if r["id"] == npc_id:
			return r
	return {}

# --- ephemeral spawn/despawn (§4.1: spawn on activity, despawn on unload) -----

static func spawn_ephemerals(state: Dictionary, block_id) -> Array:
	var out := []
	for e in state["ephemerals"]:
		if e["block_id"] == block_id and not e["active"]:
			e["active"] = true
			out.append(e)
	return out

static func despawn_ephemeral(state: Dictionary, id) -> void:
	var e = state["indexes"]["eph_by_id"][str(id)]
	if e != null:
		e["active"] = false

static func count_loaded(state: Dictionary) -> int:
	var n = 0
	for e in state["ephemerals"]:
		if e["active"]:
			n += 1
	return n

static func is_loaded(state: Dictionary, block_id) -> bool:
	for e in state["ephemerals"]:
		if e["block_id"] == block_id and e["active"]:
			return true
	return false

# --- role resolution (retroactive, §2.2) ------------------------------------

static func resolve_role(state: Dictionary, query: Dictionary) -> Array:
	var out := []
	for r in state["roles"]:
		if _role_matches(r, query):
			out.append(r["id"])
	return out

static func _role_matches(r: Dictionary, query: Dictionary) -> bool:
	if "occupation" in query and query["occupation"] != null and r["occupation"] != query["occupation"]:
		return false
	if "role" in query and query["role"] != null and r["occupation"] != query["role"]:
		return false
	if "faction" in query and query["faction"] != null and r["faction"] != query["faction"]:
		return false
	if "block_id" in query and query["block_id"] != null and r["block_id"] != query["block_id"]:
		return false
	if "traits" in query:
		for k in query["traits"]:
			if r["traits"].get(k) != query["traits"][k]:
				return false
	return true

# --- schedule lookup ---------------------------------------------------------

static func phases() -> Array:
	return PHASES.duplicate()

static func location_at(state: Dictionary, npc, phase: String):
	var npc_id = npc if typeof(npc) == TYPE_STRING else npc["id"]
	var r = state["indexes"]["npc_by_id"][str(npc_id)]
	if r == null:
		return null
	for e in r["schedule"]:
		if e["phase"] == phase:
			return e
	return null

# --- indexes -----------------------------------------------------------------

static func _build_indexes(state: Dictionary) -> void:
	var idx = state["indexes"]
	for n in state["npcs"]:
		idx["npc_by_id"][str(n["id"])] = n
	for e in state["ephemerals"]:
		idx["eph_by_id"][str(e["id"])] = e
	for z in state["businesses"]:
		idx["biz_by_id"][str(z["id"])] = z
	for r in state["roles"]:
		var blk = r["block_id"]
		if not idx["roles_by_block"].has(str(blk)):
			idx["roles_by_block"][str(blk)] = []
		idx["roles_by_block"][str(blk)].append(r)
