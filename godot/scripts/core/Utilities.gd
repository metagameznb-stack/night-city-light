# core/Utilities.gd — utility supply graph + damage propagation (§3.3, §18).
# Builds a deterministic graph: city feeds -> block hubs -> building trunks ->
# apartment feeds + devices (cameras, elevators, electronic security, street
# lighting, traffic signals; skywalk cables).
#
# EACH UTILITY HAS ITS OWN PATH — power, data, water and heat propagate on their
# own dedicated edges, independently. Severing/cutting one utility never touches
# another ("data does not carry power"; a data cable is not a power cable). A
# device still requires its specific utilities (cameras/elevators need both power
# AND data), but those come across separate paths that can be severed separately.
# Any weapon can damage an exposed utility connection -> graph recomputation ->
# cascading loss (buildings, street lighting, traffic signals). Wealthy buildings
# / HQs route through the SAME hub on two cable-paths per utility for redundancy.
# Offscreen repair advances with in-game time, is wealth-responsive, and repeated
# damage resets the repair timer.
#
# §18 hardening + access:
#   * per-utility TERMINALS (power/data/water/heat) one per block; destroying a
#     terminal severs THAT utility's path to the block's buildings (each utility
#     flows on its own edge, so a power-terminal blast never takes down data);
#     hacking a terminal grants control (see Hacks.gd).
#   * ARMOUR / HIDDEN are per-BUILDING flags a building's connectors (and its
#     block terminals) inherit. Armoured connectors can only be severed by heavy
#     weapons or explosives; hidden connectors are invisible unless the player
#     has thermal cyberware / optics (see visible()).
#   * BACKUP GENERATORS (data-only, max 1 per building) kick in 15s after the
#     building's data path drops, gated by security volume + wealth.
#   * MARKET VENDORS tap the nearest building trunk or a manhole in the tunnel
#     network — whichever is closer.
#
#   var U = load("res://scripts/core/Utilities.gd")
#   var g = U.build(city, buildings, connectors, skywalks, tunnels)   # {"comps","links",...}
#   U.propagate(g)
#   U.damage_terminal(g, "term_power_5", "small_arms")     # armored -> no effect
#   U.damage_link(g, "<link id>", 5)     # severs one utility path; recomputes
#   U.advance_generators(g, 15)          # data backup gens kick in
#   U.advance_repair(g, 1000)            # offscreen repair advances with time
#   U.visible(g, "<comp/link id>", true) # hidden connectors revealed by thermal

const UTILS := ["power", "data", "water", "heat"]

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")

# weapon -> damage dealt to an exposed utility connection (§5.1)
const WEAPON_DMG := {
	"unarmed": 1, "blunt": 1, "knife": 1, "sword": 2,
	"small_arms": 1, "long_arms": 1, "heavy": 2, "explosion": 2,
}
# only these weapons can sever an ARMoured connection (§18)
const HEAVY_ONLY := ["heavy", "explosion"]

static func build(city: Dictionary, buildings: Array, connectors: Array, skywalks: Array, tunnels: Array = []) -> Dictionary:
	var g := {"comps": [], "links": [], "comp_links": {}, "comp_by_id": {},
		"feed_ids": [], "hub_ids": [], "device_ids": [], "skywalk_security": {},
		"gen_ids": [], "market_ids": []}
	var cols = int(city["meta"]["cols"])
	var stride = cols - 1

	var hub_by_block := {}
	var trunk_by_building := {}
	var trunk_by_block := {}

	# --- feeds -> block hubs (each utility on its own edge) --------------
	var feeds = city["_utility"].get("feeds", [])
	for f in feeds:
		var fid = "feed_" + str(f["block"]) + "_" + str(f.get("side", ""))
		_add_comp(g, {"id": fid, "kind": "feed", "block": f["block"], "building": null,
			"device": null, "fail_mode": null, "produces": ["power", "data", "water", "heat"],
			"requires": [], "durability": 5, "max_durability": 5, "repairable": true,
			"wealth": _block_wealth(city, f["block"]), "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["feed_ids"].append(fid)
		for u in UTILS:
			_add_link(g, fid + "_l_" + u, fid, "hub_" + str(f["block"]), [u], "apfeed", false)

	# --- hubs (one per block) ------------------------------------------------
	for b in city["blocks"]:
		var hid = "hub_" + str(b["id"])
		_add_comp(g, {"id": hid, "kind": "hub", "block": b["id"], "building": null,
			"device": null, "fail_mode": null, "produces": [],
			"requires": [], "durability": 8, "max_durability": 8, "repairable": true,
			"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["hub_ids"].append(hid)
		hub_by_block[str(b["id"])] = hid

	# --- backbone between adjacent hubs (all hubs now mapped) --------------
	for b in city["blocks"]:
		var hid = hub_by_block[str(b["id"])]
		var neigh := []
		if b["gx"] < cols - 2:
			neigh.append(b["gx"] + 1 + b["gy"] * stride)
		if b["gy"] < int(city["meta"]["rows"]) - 2:
			neigh.append(b["gx"] + (b["gy"] + 1) * stride)
		for nb in neigh:
			for u in UTILS:
				_add_link(g, "bb_" + str(b["id"]) + "_" + str(nb) + "_" + u, hid, hub_by_block[str(nb)],
					[u], "backbone", true)

	# --- per-block TERMINALS (power/data/water/heat) -----------------------
# destroying a terminal severs THAT utility's path to every building on the
# block; each utility flows on its own edge, so a power-terminal blast never
# takes down data, and vice-versa. Terminals are control markers — not in the path.
	for b in city["blocks"]:
		var pol = _block_policy(buildings, b["id"])
		for u in UTILS:
			var tid = "term_" + u + "_" + str(b["id"])
			_add_comp(g, {"id": tid, "kind": "terminal", "block": b["id"], "building": null,
				"device": "terminal", "utility": u, "passes": [u],
				"fail_mode": null, "produces": [], "requires": [],
				"durability": 4, "max_durability": 4, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false,
				"armored": pol["term_armored"], "hidden": pol["term_hidden"]})

	# --- building trunks (hub -> basement utility room), one edge per utility -
	for b in buildings:
		var bid = int(str(b["id"]).lstrip("b"))
		var tid = "trunk_" + str(bid)
		_add_comp(g, {"id": tid, "kind": "trunk", "block": b["block_id"], "building": b["id"],
			"device": null, "fail_mode": null, "produces": [],
			"requires": [], "durability": 5, "max_durability": 5, "repairable": true,
			"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		trunk_by_building[b["id"]] = tid
		trunk_by_block[b["block_id"]] = tid
		var pol = _building_policy(b)
		var hubid = hub_by_block[str(b["block_id"])]
		# redundant buildings get TWO cable-paths per utility to the SAME hub (§3.3)
		if b["wealth"] > 0.7 or b.get("is_hq", false):
			for u in UTILS:
				_add_link(g, "tk_" + b["id"] + "_A_" + u, hubid, tid, [u], "trunk", false, b["wealth"], pol)
				_add_link(g, "tk_" + b["id"] + "_B_" + u, hubid, tid, [u], "trunk", false, b["wealth"], pol)
		else:
			for u in UTILS:
				_add_link(g, "tk_" + b["id"] + "_" + u, hubid, tid, [u], "trunk", false, b["wealth"], pol)

	# --- apartment power loads + devices attached to each trunk -------------
	var elev_buildings := _elevator_buildings(connectors)
	for b in buildings:
		var tid = trunk_by_building[b["id"]]
		var bid = int(str(b["id"]).lstrip("b"))
		var pol = _building_policy(b)
		# exposed interior utility junction (durability 2) — a weapon target (§3.3)
		var junction = "junc_" + str(bid)
		_add_comp(g, {"id": junction, "kind": "device", "block": b["block_id"], "building": b["id"],
			"device": "utility_junction", "fail_mode": null, "produces": [],
			"requires": [], "durability": 2, "max_durability": 2, "repairable": true,
			"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["device_ids"].append(junction)
		for u in UTILS:
			_add_link(g, junction + "_j_" + u, tid, junction, [u], "apfeed", false, b["wealth"], pol)
		# apartment power feeds (residential dwellings)
		for f in b["floors"]:
			for r in f["rooms"]:
				if r["type"] == "unit":
					var aid = r["id"] + "_ap"
					_add_comp(g, {"id": aid, "kind": "apfeed", "block": b["block_id"], "building": b["id"],
						"device": "apartment_power", "fail_mode": null, "produces": [],
						"requires": ["power"], "durability": 3, "max_durability": 3, "repairable": true,
						"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
						"supplied": [], "outage": false})
					_add_link(g, r["id"] + "_al", tid, aid, ["power"], "apfeed", false, b["wealth"], pol)
		# cameras (corporate / police / gang / wealthy) — needs BOTH paths
		if _has_camera(b):
			var cam = "cam_" + b["id"]
			var cc = _topo().block_center(int(b["block_id"]))
			_add_comp(g, {"id": cam, "kind": "device", "block": b["block_id"], "building": b["id"],
				"x": cc[0], "y": cc[1],
				"device": "camera", "fail_mode": null, "produces": [],
				"requires": ["power", "data"], "durability": 3, "max_durability": 3, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(cam)
			for u in ["power", "data"]:
				_add_link(g, cam + "_l_" + u, tid, cam, [u], "apfeed", false, b["wealth"], pol)
		# electronic security (HQs / police / gang / wealthy residential)
		if _has_sec(b):
			var sec = "sec_" + b["id"]
			var req = ["power"] if (b["zoning"] == "residential" and not b.get("is_hq", false)) else ["power", "data"]
			var fail = "open" if b.get("faction", "") == "gang" else "secure"
			_add_comp(g, {"id": sec, "kind": "device", "block": b["block_id"], "building": b["id"],
				"device": "electronic_sec", "fail_mode": fail, "produces": [],
				"requires": req, "durability": 3, "max_durability": 3, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(sec)
			for u in req:
				_add_link(g, sec + "_l_" + u, tid, sec, [u], "apfeed", false, b["wealth"], pol)
		# elevators (service only some floors) — needs BOTH paths
		if elev_buildings.has(b["id"]):
			var ev = "ev_" + b["id"]
			_add_comp(g, {"id": ev, "kind": "device", "block": b["block_id"], "building": b["id"],
				"device": "elevator", "fail_mode": null, "produces": [],
				"requires": ["power", "data"], "durability": 4, "max_durability": 4, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(ev)
			for u in ["power", "data"]:
				_add_link(g, ev + "_l_" + u, tid, ev, [u], "apfeed", false, b["wealth"], pol)
		# data backup generator (data-only UPS, max 1) — §18
		if pol["gen"]:
			var gid = "gen_" + b["id"]
			_add_comp(g, {"id": gid, "kind": "backup_gen", "block": b["block_id"], "building": b["id"],
				"device": "backup_generator", "fail_mode": null, "produces": [],
				"requires": ["power"], "utility": "data", "durability": 6, "max_durability": 6,
				"repairable": true, "wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false, "active": false, "timer": 0.0,
				"armored": pol["armored"], "hidden": pol["hidden"]})
			g["gen_ids"].append(gid)

	# --- street lighting + traffic signals at intersections (§3.3) ----------
	var idx = 0
	for it in city["intersections"]:
		var bid = it["gx"] + it["gy"] * stride
		var hubid = hub_by_block.get(str(bid))
		if hubid == null:
			continue
		var wealth = city["_block_wealth"].get(bid, 0.5)
		var sl = "slight_" + str(idx)
		var ts = "sig_" + str(idx)
		_add_comp(g, {"id": sl, "kind": "device", "block": bid, "building": null,
			"device": "street_light", "fail_mode": null, "produces": [],
			"x": it["x"], "y": it["y"],
			"requires": ["power"], "durability": 3, "max_durability": 3, "repairable": true,
			"wealth": wealth, "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		_add_comp(g, {"id": ts, "kind": "device", "block": bid, "building": null,
			"device": "traffic_signal", "fail_mode": null, "produces": [],
			"x": it["x"], "y": it["y"],
			"requires": ["power"], "durability": 3, "max_durability": 3, "repairable": true,
			"wealth": wealth, "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["device_ids"].append(sl)
		g["device_ids"].append(ts)
		_add_link(g, sl + "_l", hubid, sl, ["power"], "apfeed", false, wealth)
		_add_link(g, ts + "_l", hubid, ts, ["power"], "apfeed", false, wealth)
		idx += 1

	# --- market vendors (§18): tap nearest building trunk or a manhole in the
# tunnel network — whichever is closer.
	_markets(g, city, buildings, trunk_by_block, tunnels)

	# --- skywalk cables (§3.3: a skywalk carrying BOTH power + data needs security) --
	for s in skywalks:
		if not trunk_by_block.has(s["building_a"]) or not trunk_by_block.has(s["building_b"]):
			continue
		var bA = _building_by_block_id(buildings, s["building_a"])
		var bB = _building_by_block_id(buildings, s["building_b"])
		var tA = trunk_by_block[s["building_a"]]
		var tB = trunk_by_block[s["building_b"]]
		var rich = (bA["wealth"] > 0.6 or bB["wealth"] > 0.6 or bA.get("is_hq", false) or bB.get("is_hq", false)
			or bA.get("faction", "") == "corp" or bB.get("faction", "") == "corp")
		var pol = _building_policy(bA)
		var carries = ["power", "data"] if rich else ["power"]
		var sid = "sky_" + str(s["id"])
		for u in carries:
			_add_link(g, sid + "_" + u, tA, tB, [u], "skylink", true, bA["wealth"], pol)
		if carries == ["power", "data"]:
			var sec = "secsky_" + str(s["building_a"])
			_add_comp(g, {"id": sec, "kind": "device", "block": bA["block_id"], "building": bA["id"],
				"device": "electronic_sec", "fail_mode": "secure", "produces": [],
				"requires": ["power", "data"], "durability": 3, "max_durability": 3, "repairable": true,
				"wealth": bA["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(sec)
			for u in ["power", "data"]:
				_add_link(g, sec + "_l_" + u, tA, sec, [u], "apfeed", false)
			g["skywalk_security"][sid] = sec
	return g

# --- supply propagation -----------------------------------------------------

static func propagate(g: Dictionary) -> void:
	var q := _prime(g)
	_bfs(g, q)
	# backup generators inject data into their building's trunk once active
	for gk in g["gen_ids"]:
		var gen = g["comp_by_id"][gk]
		if gen.get("active", false):
			var tid = "trunk_" + str(gen["building"])
			if g["comp_by_id"].has(tid):
				var trunk = g["comp_by_id"][tid]
				if _has(trunk["supplied"], "power") and not _has(trunk["supplied"], "data"):
					trunk["supplied"].append("data")
					q.append(tid)
	_bfs(g, q)
	for c in g["comps"]:
		if c["kind"] == "device" or c["kind"] == "apfeed" or c["kind"] == "skylink":
			c["outage"] = not _subset(c["supplied"], c["requires"])
		else:
			c["outage"] = false

# prime feeds + reset supplied; returns the initial BFS queue.
static func _prime(g: Dictionary) -> Array:
	var by = g["comp_by_id"]
	for c in g["comps"]:
		c["supplied"] = []
	var q := []
	for fid in g["feed_ids"]:
		var c = by[fid]
		if c["broken"]:
			c["supplied"] = []
		else:
			c["supplied"] = ["power", "data", "water", "heat"]
			q.append(fid)
	return q

# flow each utility independently across its OWN edge: u moves across a link if the
# link carries u and the source node already holds u. Each utility propagates through
# its own edges, so cutting power never blocks data.
static func _bfs(g: Dictionary, q: Array) -> Array:
	var links = g["links"]
	var cl = g["comp_links"]
	var by = g["comp_by_id"]
	while q.size() > 0:
		var cid = q.pop_front()
		var n = by[cid]
		var P = n["supplied"]
		for lid in cl.get(cid, []):
			var lk = links[_link_index(links, lid)]
			if lk["broken"]:
				continue
			var m = by[lk["to"]]
			var C = lk["carries"]
			var added = false
			for u in C:
				if _has(P, u) and not _has(m["supplied"], u):
					m["supplied"].append(u)
					added = true
			if added:
				q.append(lk["to"])
	return q

# --- damage -----------------------------------------------------------------

static func damage_link(g: Dictionary, lid: String, dmg: int) -> Dictionary:
	for lk in g["links"]:
		if lk["id"] == lid:
			_apply_damage(lk, dmg)
			break
	propagate(g)
	return {"cut": lid, "outaged": outage_devices(g)}

static func damage_comp(g: Dictionary, cid: String, dmg: int) -> Dictionary:
	_apply_damage(g["comp_by_id"][cid], dmg)
	propagate(g)
	return {"cut": cid, "outaged": outage_devices(g)}

# Damage a utility terminal with a weapon (§18). Armoured terminals (insecure
# buildings aside) ignore melee/small-arms/long-arms; only heavy or an explosion
# severs them. Breaking a terminal severs that utility's path for the whole block
# (each utility flows on its own edge, so power never takes data with it).
static func damage_terminal(g: Dictionary, term_id: String, weapon: String = "small_arms") -> Dictionary:
	var t = g["comp_by_id"][term_id]
	var res := {"terminal": term_id, "utility": t.get("utility"), "weapon": weapon,
		"blocked": false, "broken": false, "outaged": []}
	if t.get("armored", false) and not HEAVY_ONLY.has(weapon):
		res["blocked"] = true
		return res
	_apply_damage(t, WEAPON_DMG.get(weapon, 1))
	if t["broken"]:
		_strip_utility(g, t["block"], t["utility"])
	propagate(g)
	res["broken"] = t["broken"]
	res["outaged"] = outage_devices(g)
	return res

# Sever utility `u`'s path from every trunk link feeding `block`'s buildings.
static func _strip_utility(g: Dictionary, block, u: String) -> void:
	for lk in g["links"]:
		var to = g["comp_by_id"][lk["to"]]
		if str(to.get("block")) == str(block) and to.get("kind") == "trunk" and _has(lk["carries"], u):
			lk["carries"] = []

static func strike(g: Dictionary, target_ids: Array, weapon: String) -> Dictionary:
	var dmg = WEAPON_DMG.get(weapon, 1)
	var before_all = outage_devices(g)
	var blocked := []
	for tid in target_ids:
		var is_link = false
		for lk in g["links"]:
			if lk["id"] == tid:
				if lk.get("armored", false) and not HEAVY_ONLY.has(weapon):
					blocked.append(tid)
					is_link = true
					break
				_apply_damage(lk, dmg)
				is_link = true
				break
		if is_link:
			continue
		if g["comp_by_id"].has(tid):
			var c = g["comp_by_id"][tid]
			if c.get("armored", false) and not HEAVY_ONLY.has(weapon):
				blocked.append(tid)
				continue
			_apply_damage(c, dmg)
			if c.get("kind") == "terminal" and c["broken"]:
				_strip_utility(g, c["block"], c.get("utility", ""))
		propagate(g)
	var after_all = outage_devices(g)
	var new_outages := []
	for d in after_all:
		if not before_all.has(d):
			new_outages.append(d)
	return {"weapon": weapon, "damage": dmg, "new_outages": new_outages, "blocked": blocked}

static func _apply_damage(c: Dictionary, dmg: int) -> void:
	c["repair_progress"] = 0.0          # repeated damage resets the repair timer
	c["durability"] = c["durability"] - dmg
	if c["durability"] <= 0:
		c["durability"] = 0
		c["broken"] = true

# --- offscreen repair (advances with in-world time) -------------------------

static func advance_repair(g: Dictionary, elapsed: float) -> Array:
	var repaired := []
	for c in g["comps"]:
		if _repair_one(c, elapsed):
			repaired.append(c["id"])
	for l in g["links"]:
		if _repair_one(l, elapsed):
			repaired.append(l["id"])
	return repaired

static func _repair_one(c: Dictionary, elapsed: float) -> bool:
	if not c.get("repairable", true):
		return false
	if not c["broken"] and c["durability"] >= c["max_durability"]:
		return false
	c["repair_progress"] = c["repair_progress"] + (_repair_rate(c) * elapsed)
	if c["repair_progress"] >= c["max_durability"]:
		c["durability"] = c["max_durability"]
		c["broken"] = false
		c["repair_progress"] = 0.0
	return true

static func _repair_rate(c: Dictionary) -> float:
	var speed := 1.0
	match c["kind"]:
		"feed": speed = 0.3
		"hub": speed = 0.4
		"trunk": speed = 0.5
		"apfeed": speed = 2.0
		"skylink": speed = 1.0
	var wealth = c.get("wealth", 0.5)
	return speed * (0.2 + 2.0 * wealth)

# --- backup generators (§18) -------------------------------------------------

# Advance data backup generators by `elapsed` in-game seconds. A generator whose
# building has lost its data path charges its 15s kick-in timer; once elapsed the
# generator goes active (restoring data on the next propagate). Reset when data
# is present.
static func advance_generators(g: Dictionary, elapsed: float) -> Array:
	var fired := []
	for gk in g["gen_ids"]:
		var gen = g["comp_by_id"][gk]
		var tid = "trunk_" + str(gen["building"])
		var trunk = g["comp_by_id"].get(tid, {})
		var has_data = _has(trunk.get("supplied", []), "data")
		if has_data:
			gen["timer"] = 0.0
		else:
			if not gen.get("active", false):
				gen["timer"] = gen.get("timer", 0.0) + elapsed
				if gen["timer"] >= 15.0:
					gen["active"] = true
					fired.append(gen["id"])
	if fired.size() > 0:
		propagate(g)
	return fired

# --- visibility (§18) --------------------------------------------------------

# A hidden connector (or hidden terminal) is invisible to the player UNLESS
# thermal optics are active (`thermal == true`, i.e. the right cyberware/goggles
# are equipped — see WorldState player attribute). Armour does not affect visibility.
static func visible(g: Dictionary, cid, thermal: bool) -> bool:
	var c = g["comp_by_id"].get(cid)
	if c != null:
		return not c.get("hidden", false) or thermal
	for lk in g["links"]:
		if lk["id"] == cid:
			return not lk.get("hidden", false) or thermal
	return true

# --- queries -----------------------------------------------------------------

static func outage_devices(g: Dictionary) -> Array:
	var out := []
	for did in g["device_ids"]:
		if g["comp_by_id"][did]["outage"]:
			out.append(did)
	return out

static func device_state(g: Dictionary, cid: String) -> String:
	var c = g["comp_by_id"][cid]
	if c["kind"] != "device":
		return ""
	if not c["outage"]:
		if c["device"] == "electronic_sec":
			return "operational"
		return "on"
	match c["device"]:
		"camera", "elevator":
			return "off"
		"electronic_sec":
			return "unlocked" if c["fail_mode"] == "open" else "locked"
		"street_light":
			return "dark"
		"traffic_signal":
			return "black"
	return "?"

static func supplied(g: Dictionary, cid: String) -> Array:
	return g["comp_by_id"][cid]["supplied"]

# --- construction helpers ---------------------------------------------------

static func _add_comp(g: Dictionary, c: Dictionary) -> String:
	c["broken"] = false
	g["comps"].append(c)
	g["comp_by_id"][c["id"]] = c
	g["comp_links"][c["id"]] = []
	return c["id"]

static func _add_link(g: Dictionary, lid: String, frm, to, carries, kind: String, undirected: bool, wealth: float = 0.5, pol: Dictionary = {}) -> void:
	var md = _link_dur(kind)
	g["links"].append({"id": lid, "from": frm, "to": to, "carries": _copy(carries),
		"kind": kind, "broken": false, "durability": md, "max_durability": md,
		"repairable": true, "wealth": wealth, "repair_progress": 0.0,
		"armored": pol.get("link_armored", false), "hidden": pol.get("link_hidden", false)})
	if g["comp_links"].has(frm):
		g["comp_links"][frm].append(lid)
	if undirected and g["comp_links"].has(to):
		g["comp_links"][to].append(lid)

static func _link_dur(kind: String) -> int:
	if kind == "backbone":
		return 6
	if kind == "trunk":
		return 5
	if kind == "skylink":
		return 4
	return 3

static func _block_wealth(city: Dictionary, bid: int) -> float:
	return city["_block_wealth"].get(bid, 0.5)

static func _elevator_buildings(connectors: Array) -> Dictionary:
	var m := {}
	for cn in connectors:
		if cn["type"] == "elevator":
			m[_building_of_room(cn["from_room"])] = true
	return m

static func _building_of_room(rid: String) -> String:
	var s = str(rid).lstrip("b")
	var num = ""
	for ch in s:
		if ch >= "0" and ch <= "9":
			num += ch
		else:
			break
	return "b" + num

static func _building_by_block_id(buildings: Array, bid: int) -> Dictionary:
	for b in buildings:
		if b["block_id"] == bid:
			return b
	return {}

static func _has_camera(b: Dictionary) -> bool:
	if b["zoning"] == "corporate" or b.get("faction", "") in ["corp", "police", "gang"]:
		return true
	return b["wealth"] > 0.7

static func _has_sec(b: Dictionary) -> bool:
	if b.get("is_hq", false) or b.get("faction", "") in ["corp", "police", "gang"]:
		return true
	return b["zoning"] == "residential" and b["wealth"] > 0.7

# --- building/block policy (§18): armour / hidden / backup-gen thresholds -----

static func _building_policy(b: Dictionary) -> Dictionary:
	var fac = b.get("faction", "")
	var is_hq = b.get("is_hq", false)
	var w = b["wealth"]
	var armored = (fac == "corp" or fac == "police") or (is_hq and w >= 0.7) or w >= 0.9
	var hidden = (fac == "corp" or fac == "police") or w >= 0.85 or (is_hq and w >= 0.6)
	var sec = 0.0
	if fac == "corp": sec += 0.5
	elif fac == "police": sec += 0.45
	elif fac == "gang": sec += 0.2
	if is_hq: sec += 0.3
	sec += w * 0.2
	var gen = (is_hq) or (w >= 0.7 and sec >= 0.6)
	return {"armored": armored, "hidden": hidden, "gen": gen, "security": sec,
		"link_armored": armored, "link_hidden": hidden}

# block-level policy for a per-block terminal: armored/hidden if any building on
# the block is, plus a wealth floor.
static func _block_policy(buildings: Array, bid: int) -> Dictionary:
	var term_armored = false
	var term_hidden = false
	for b in buildings:
		if b["block_id"] != bid:
			continue
		var p = _building_policy(b)
		term_armored = term_armored or p["armored"]
		term_hidden = term_hidden or p["hidden"]
	return {"term_armored": term_armored, "term_hidden": term_hidden}

# --- market connectors (§18) -------------------------------------------------

static func _markets(g: Dictionary, city: Dictionary, buildings: Array, trunk_by_block: Dictionary, tunnels: Array) -> void:
	for b in city["blocks"]:
		if not b.get("market", false):
			continue
		var mid = "market_" + str(b["id"])
		_add_comp(g, {"id": mid, "kind": "device", "block": b["id"], "building": null,
			"device": "market_stall", "fail_mode": null, "produces": [],
			"requires": ["power"], "durability": 2, "max_durability": 2, "repairable": true,
			"wealth": city["_block_wealth"].get(b["id"], 0.5), "damage": 0.0,
			"repair_progress": 0.0, "supplied": [], "outage": false, "use": "power"})
		g["market_ids"].append(mid)
		var src = _nearest_source(g, city, buildings, b["id"], b, trunk_by_block, tunnels)
		if src == null or src == "":
			continue
		_add_link(g, mid + "_l", src, mid, ["power"], "market", false, b["wealth"])

# Choose the nearest utility source for a market block: the building trunk feeding
# the closest building, or a manhole (tunnel) endpoint — whichever is closer in
# block-grid distance. Iterates buildings (then manholes) in order for determinism.
static func _nearest_source(g, city, buildings, mblock, mblock_rec, trunk_by_block, tunnels) -> Variant:
	var b_by_block := {}
	for b in buildings:
		b_by_block[str(b["block_id"])] = b
	var mb = b_by_block.get(str(mblock), mblock_rec)
	var mx = mb.get("gx", 0)
	var my = mb.get("gy", 0)
	var best_id := ""
	var best_dist := 1e9
	# nearest building trunk (buildings in id order)
	for b in buildings:
		var tid = trunk_by_block.get(str(b["block_id"]), "")
		if tid == "":
			continue
		var d = abs(int(mx) - int(b["gx"])) + abs(int(my) - int(b["gy"]))
		if d < best_dist:
			best_dist = d
			best_id = tid
	# a manhole/tunnel endpoint closer than any building wins
	for t in tunnels:
		for key in ["block_a", "block_b"]:
			var h = t.get(key)
			if h == null:
				continue
			var hb = b_by_block.get(str(h), {})
			var d = abs(int(mx) - int(hb.get("gx", 0))) + abs(int(my) - int(hb.get("gy", 0)))
			if d > 0 and d < best_dist:
				best_dist = d
				best_id = "manhole_" + str(h)
				_add_comp(g, {"id": best_id, "kind": "manhole", "block": h, "building": null,
					"device": null, "fail_mode": null, "produces": [], "requires": [],
					"durability": 3, "max_durability": 3, "repairable": true,
					"wealth": city["_block_wealth"].get(h, 0.5), "damage": 0.0,
					"repair_progress": 0.0, "supplied": [], "outage": false})
	return best_id

static func _has(a: Array, s) -> bool:
	for x in a:
		if x == s:
			return true
	return false

static func _subset(super_arr: Array, need_arr: Array) -> bool:
	for n in need_arr:
		if not _has(super_arr, n):
			return false
	return true

static func _copy(a: Array) -> Array:
	var r := []
	for x in a:
		r.append(x)
	return r

static func _link_index(links: Array, lid: String) -> int:
	for i in links.size():
		if links[i]["id"] == lid:
			return i
	return -1
