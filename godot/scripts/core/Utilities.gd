# core/Utilities.gd — utility supply graph + damage propagation (§3.3).
# Builds a deterministic graph: city feeds -> block hubs -> building trunks ->
# apartment feeds + devices (cameras, elevators, electronic security, street
# lighting, traffic signals; skywalk cables). Data/water/heat only ride a link
# that also carries power (data requires power). Cameras/elevators need power +
# data. Electronic security fails-open or fail-secure by config; removing the
# required supply disables it. Any weapon can damage an exposed utility
# connection -> graph recomputation -> cascading loss (buildings, street
# lighting, traffic signals). Wealthy buildings / HQs route through the SAME hub
# on two cables for redundancy. Offscreen repair advances with in-game time, is
# wealth-responsive, and repeated damage resets the repair timer.
#
#   var U = load("res://scripts/core/Utilities.gd")
#   var g = U.build(city, buildings, connectors, skywalks)   # {"comps","links",...}
#   U.propagate(g)
#   U.damage_link(g, "<link id>", 5)     # severs a cable; recomputes
#   U.advance_repair(g, 1000)            # offscreen repair advances with time

const UTILS := ["power", "data", "water", "heat"]

# weapon -> damage dealt to an exposed utility connection (§5.1)
const WEAPON_DMG := {
	"unarmed": 1, "blunt": 1, "knife": 1, "sword": 2,
	"small_arms": 1, "long_arms": 1, "heavy": 2, "explosion": 2,
}

static func build(city: Dictionary, buildings: Array, connectors: Array, skywalks: Array) -> Dictionary:
	var g := {"comps": [], "links": [], "comp_links": {}, "comp_by_id": {},
		"feed_ids": [], "hub_ids": [], "device_ids": [], "skywalk_security": {}}
	var cols = int(city["meta"]["cols"])
	var stride = cols - 1

	var hub_by_block := {}
	var trunk_by_building := {}
	var trunk_by_block := {}

	# --- feeds -> block hubs (each feed injects all utilities) ---------------
	var feeds = city["_utility"].get("feeds", [])
	for f in feeds:
		var fid = "feed_" + str(f["block"]) + "_" + str(f.get("side", ""))
		_add_comp(g, {"id": fid, "kind": "feed", "block": f["block"], "building": null,
			"device": null, "fail_mode": null, "produces": ["power", "data", "water", "heat"],
			"requires": [], "durability": 5, "max_durability": 5, "repairable": true,
			"wealth": _block_wealth(city, f["block"]), "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["feed_ids"].append(fid)
		_add_link(g, fid + "_l", fid, "hub_" + str(f["block"]), ["power", "data", "water", "heat"], "apfeed", false)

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
			_add_link(g, "bb_" + str(b["id"]) + "_" + str(nb), hid, hub_by_block[str(nb)],
				["power", "data", "water", "heat"], "backbone", true)

	# --- building trunks (hub -> basement utility room) ---------------------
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
		# redundant buildings get TWO cables to the SAME hub (§3.3)
		if b["wealth"] > 0.7 or b.get("is_hq", false):
			_add_link(g, "tk_" + b["id"] + "_A", hub_by_block[str(b["block_id"])], tid,
				["power", "data", "water", "heat"], "trunk", false, b["wealth"])
			_add_link(g, "tk_" + b["id"] + "_B", hub_by_block[str(b["block_id"])], tid,
				["power", "data", "water", "heat"], "trunk", false, b["wealth"])
		else:
			_add_link(g, "tk_" + b["id"], hub_by_block[str(b["block_id"])], tid,
				["power", "data", "water", "heat"], "trunk", false, b["wealth"])

	# --- apartment power loads + devices attached to each trunk -------------
	var elev_buildings := _elevator_buildings(connectors)
	for b in buildings:
		var tid = trunk_by_building[b["id"]]
		var bid = int(str(b["id"]).lstrip("b"))
		# exposed interior utility junction (durability 2) — a weapon target (§3.3)
		var junction = "junc_" + str(bid)
		_add_comp(g, {"id": junction, "kind": "device", "block": b["block_id"], "building": b["id"],
			"device": "utility_junction", "fail_mode": null, "produces": [],
			"requires": [], "durability": 2, "max_durability": 2, "repairable": true,
			"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["device_ids"].append(junction)
		_add_link(g, junction + "_j", tid, junction, ["power"], "apfeed", false, b["wealth"])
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
					_add_link(g, r["id"] + "_al", tid, aid, ["power"], "apfeed", false, b["wealth"])
		# cameras (corporate / police / gang / wealthy)
		if _has_camera(b):
			var cam = "cam_" + b["id"]
			_add_comp(g, {"id": cam, "kind": "device", "block": b["block_id"], "building": b["id"],
				"device": "camera", "fail_mode": null, "produces": [],
				"requires": ["power", "data"], "durability": 3, "max_durability": 3, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(cam)
			_add_link(g, cam + "_l", tid, cam, ["power", "data"], "apfeed", false, b["wealth"])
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
			_add_link(g, sec + "_l", tid, sec, req, "apfeed", false, b["wealth"])
		# elevators (service only some floors)
		if elev_buildings.has(b["id"]):
			var ev = "ev_" + b["id"]
			_add_comp(g, {"id": ev, "kind": "device", "block": b["block_id"], "building": b["id"],
				"device": "elevator", "fail_mode": null, "produces": [],
				"requires": ["power", "data"], "durability": 4, "max_durability": 4, "repairable": true,
				"wealth": b["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(ev)
			_add_link(g, ev + "_l", tid, ev, ["power", "data"], "apfeed", false, b["wealth"])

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
			"requires": ["power"], "durability": 3, "max_durability": 3, "repairable": true,
			"wealth": wealth, "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		_add_comp(g, {"id": ts, "kind": "device", "block": bid, "building": null,
			"device": "traffic_signal", "fail_mode": null, "produces": [],
			"requires": ["power"], "durability": 3, "max_durability": 3, "repairable": true,
			"wealth": wealth, "damage": 0.0, "repair_progress": 0.0,
			"supplied": [], "outage": false})
		g["device_ids"].append(sl)
		g["device_ids"].append(ts)
		_add_link(g, sl + "_l", hubid, sl, ["power"], "apfeed", false, wealth)
		_add_link(g, ts + "_l", hubid, ts, ["power"], "apfeed", false, wealth)
		idx += 1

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
		var carries = ["power", "data"] if rich else ["power"]
		var sid = "sky_" + str(s["id"])
		_add_link(g, sid, tA, tB, carries, "skylink", true)
		if carries == ["power", "data"]:
			var sec = "secsky_" + str(s["building_a"])
			_add_comp(g, {"id": sec, "kind": "device", "block": bA["block_id"], "building": bA["id"],
				"device": "electronic_sec", "fail_mode": "secure", "produces": [],
				"requires": ["power", "data"], "durability": 3, "max_durability": 3, "repairable": true,
				"wealth": bA["wealth"], "damage": 0.0, "repair_progress": 0.0,
				"supplied": [], "outage": false})
			g["device_ids"].append(sec)
			_add_link(g, sec + "_l", tA, sec, ["power", "data"], "apfeed", false)
			g["skywalk_security"][sid] = sec
	return g

# --- supply propagation -----------------------------------------------------

static func propagate(g: Dictionary) -> void:
	var comps = g["comps"]
	var links = g["links"]
	var cl = g["comp_links"]
	var by = g["comp_by_id"]
	for c in comps:
		c["supplied"] = []
	var queue := []
	for fid in g["feed_ids"]:
		var c = by[fid]
		if c["broken"]:
			c["supplied"] = []
		else:
			c["supplied"] = ["power", "data", "water", "heat"]
			queue.append(fid)
	while queue.size() > 0:
		var cid = queue.pop_front()
		var n = by[cid]
		var P = n["supplied"]
		var has_pow = _has(P, "power")
		for lid in cl.get(cid, []):
			var lk = links[_link_index(links, lid)]
			if lk["broken"]:
				continue
			var m = by[lk["to"]]
			var C = lk["carries"]
			var link_pow = _has(C, "power")
			var gains := []
			if link_pow and has_pow:
				gains.append("power")
			for u in C:
				if u != "power" and link_pow and has_pow and not _has(gains, u):
					gains.append(u)
			var changed = false
			for u in gains:
				if not _has(m["supplied"], u):
					m["supplied"].append(u)
					changed = true
			if changed:
				queue.append(lk["to"])
	for c in comps:
		if c["kind"] == "device" or c["kind"] == "apfeed" or c["kind"] == "skylink":
			c["outage"] = not _subset(c["supplied"], c["requires"])
		else:
			c["outage"] = false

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

static func strike(g: Dictionary, target_ids: Array, weapon: String) -> Dictionary:
	var dmg = WEAPON_DMG.get(weapon, 1)
	var before_all = outage_devices(g)
	for tid in target_ids:
		var is_link = false
		for lk in g["links"]:
			if lk["id"] == tid:
				_apply_damage(lk, dmg)
				is_link = true
				break
		if not is_link and g["comp_by_id"].has(tid):
			_apply_damage(g["comp_by_id"][tid], dmg)
		propagate(g)
	var after_all = outage_devices(g)
	var new_outages := []
	for d in after_all:
		if not before_all.has(d):
			new_outages.append(d)
	return {"weapon": weapon, "damage": dmg, "new_outages": new_outages}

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

# --- queries ----------------------------------------------------------------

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

static func _add_link(g: Dictionary, lid: String, frm, to, carries, kind: String, undirected: bool, wealth: float = 0.5) -> void:
	var md = _link_dur(kind)
	g["links"].append({"id": lid, "from": frm, "to": to, "carries": _copy(carries),
		"kind": kind, "broken": false, "durability": md, "max_durability": md,
		"repairable": true, "wealth": wealth, "repair_progress": 0.0})
	g["comp_links"][frm].append(lid)
	if undirected:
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
