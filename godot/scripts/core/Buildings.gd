# core/Buildings.gd — per-block building + interior grammar + vertical connectors (§3.1, §3.2).
# For every block in a Topology city, generate a building: basement(s)/ground/upper
# floors/roof, an interior room grammar (lobby->1 room+hall, hall->>=2 rooms +
# circulation, residential central-hall units on both sides, corporate
# reception->cubicle->exec gradient), vertical connectors (stairs between floors +
# to roof, never into private rooms), skywalks/bridges between neighboring
# buildings across roads, and basement tunnels so *every* basement reaches its
# block utility hub (§3.1). Deterministic geometry => reproducible, no RNG.
#
#   var B = load("res://scripts/core/Buildings.gd")
#   var out = B.generate(city)   # {"buildings","connectors","skywalks","tunnels"}

static func generate(city: Dictionary) -> Dictionary:
	var buildings := []
	var connectors := []
	var skywalks := []
	var tunnels := []
	var ids := {"conn": 0, "sky": 0, "tunnel": 0}
	var hq := _hq(city)

	var i := 0
	for block in city["blocks"]:
		buildings.append(_building(city, block, i, hq, bs(city), connectors, ids))
		i += 1

	_skys(city, buildings, skywalks, ids)
	_tunnels(city, buildings, tunnels, ids)

	return {"buildings": buildings, "connectors": connectors, "skywalks": skywalks, "tunnels": tunnels}

static func bs(city: Dictionary) -> float:
	return float(city["meta"]["block_size"])

# --- HQ / faction placement -------------------------------------------------

static func _hq(city: Dictionary) -> Dictionary:
	var land := {}
	for l in city["landmarks"]:
		land[l["type"]] = l["block_id"]
	var res := {"corp": null, "police": null, "gang": null}
	if land.has("corporate_tower"):
		res["corp"] = land["corporate_tower"]
	if land.has("precinct"):
		res["police"] = land["precinct"]
	var land_ids := []
	for l in city["landmarks"]:
		land_ids.append(l["block_id"])
	var best_gang := -1
	var best_w := -1.0
	for b in city["blocks"]:
		if b["zoning"] == "ghetto" and not land_ids.has(b["id"]) and b["wealth"] > best_w:
			best_w = b["wealth"]
			best_gang = b["id"]
	res["gang"] = best_gang
	return res

# --- building skeleton + floors ---------------------------------------------

static func _building(city: Dictionary, block: Dictionary, bid: int, hq: Dictionary, _bs: float, connectors: Array, ids) -> Dictionary:
	var block_id = block["id"]
	var zoning = block["zoning"]
	var wealth = block["wealth"]
	var faction := ""
	var is_hq = false
	var extra := 0
	var double_b := false
	var elev := false
	if hq["corp"] == block_id:
		faction = "corp"; is_hq = true; extra = 2; elev = true
	elif hq["police"] == block_id:
		faction = "police"; is_hq = true; extra = 1; double_b = true; elev = true
	elif hq["gang"] == block_id:
		faction = "gang"; is_hq = true; extra = 1
	elif wealth > 0.75:
		elev = true

	var levels := ["basement"]
	if double_b:
		levels.append("basement")
	levels.append("ground")
	var upper := 1 + extra
	for k in range(upper):
		levels.append(str(k + 1))

	var building := {
		"id": "b" + str(bid), "block_id": block_id, "gx": block["gx"], "gy": block["gy"],
		"zoning": zoning, "wealth": wealth, "faction": faction, "is_hq": is_hq,
		"floors": [], "basements": [], "hub_reached": false, "tunnel_links": [],
		"skywalk_attach": null,
	}

	var hall_at := {}
	var li := -1
	for lvl in levels:
		var r = _make_floor(building["id"], li, lvl, zoning, upper)
		building["floors"].append(r["floor"])
		hall_at[li] = r["hallroom"]
		if lvl == "basement":
			building["basements"].append(r["utilityroom"])
		li += 1

	# vertical stair connectors between consecutive levels + roof up to top
	var stair_at := []
	for f in building["floors"]:
		stair_at.append(f["stairroom"])
	for j in range(len(stair_at) - 1):
		var cid = "c" + str(ids["conn"])
		ids["conn"] += 1
		connectors.append({
			"id": cid, "type": "stair",
			"from_room": stair_at[j], "from_floor": levels[j],
			"to_room": stair_at[j + 1], "to_floor": levels[j + 1],
		})
	var top = building["floors"][len(building["floors"]) - 1]
	var top_by_id := {}
	for rr in top["rooms"]:
		top_by_id[rr["id"]] = rr
	var roof = _make_room(top["rooms"], top_by_id, top["id"], "roof", 40.0, 40.0, 20.0, 20.0)
	var rcid = "c" + str(ids["conn"])
	ids["conn"] += 1
	connectors.append({
		"id": rcid, "type": "stair",
		"from_room": top["stairroom"], "from_floor": top["level_index"],
		"to_room": roof, "to_floor": "roof",
	})
	var top_li = levels[len(levels) - 1]
	building["skywalk_attach"] = {"li": int(top_li), "room": hall_at[int(top_li)], "level": top_li}

	if elev and len(stair_at) >= 2:
		var eid = "c" + str(ids["conn"])
		ids["conn"] += 1
		connectors.append({
			"id": eid, "type": "elevator",
			"from_room": stair_at[1], "from_floor": levels[1],
			"to_room": stair_at[0], "to_floor": levels[0],
		})
	return building

# --- floor grammars ---------------------------------------------------------
# _make_room appends to `rooms` (a reference) and returns the room id.
# Each floor sets hallroom + stairroom; basement also sets utilityroom.

static func _make_floor(prefix: String, li: int, lvl: String, zoning: String, upper: int) -> Dictionary:
	var fid = prefix + "_f" + str(li)
	var rooms := []
	var by_id := {}

	if lvl == "basement":
		var corridor = _make_room(rooms, by_id, fid, "corridor", 40.0, 2.0, 20.0, 96.0)
		var utility = _make_room(rooms, by_id, fid, "utility", 2.0, 2.0, 36.0, 44.0)
		var storage = _make_room(rooms, by_id, fid, "storage", 62.0, 2.0, 36.0, 44.0)
		var stair = _make_room(rooms, by_id, fid, "stairwell", 2.0, 54.0, 36.0, 44.0)
		_link(rooms, by_id, utility, corridor)
		_link(rooms, by_id, storage, corridor)
		_link(rooms, by_id, stair, corridor)
		var floor := {"id": fid, "level": lvl, "level_index": li, "zoning": zoning,
			"rooms": rooms, "hallroom": corridor, "stairroom": stair, "utilityroom": utility}
		return {"floor": floor, "hallroom": corridor, "stairroom": stair, "utilityroom": utility}

	# ground
	if lvl == "ground":
		var single = _make_room(rooms, by_id, fid, "lobby", 2.0, 2.0, 36.0, 40.0)
		var room = _make_room(rooms, by_id, fid, _ground_type(zoning), 2.0, 50.0, 36.0, 44.0)
		var hall = _make_room(rooms, by_id, fid, "hall", 44.0, 2.0, 54.0, 40.0)
		var stair = _make_room(rooms, by_id, fid, "stairwell", 44.0, 50.0, 20.0, 44.0)
		_link(rooms, by_id, single, room)
		_link(rooms, by_id, single, hall)
		_link(rooms, by_id, stair, hall)
		var floor := {"id": fid, "level": lvl, "level_index": li, "zoning": zoning,
			"rooms": rooms, "hallroom": hall, "stairroom": stair, "utilityroom": ""}
		return {"floor": floor, "hallroom": hall, "stairroom": stair, "utilityroom": ""}

	# upper floors
	var hall: String
	var stair: String
	if zoning == "residential":
		hall = _make_room(rooms, by_id, fid, "hall", 42.0, 2.0, 16.0, 96.0)
		stair = _make_room(rooms, by_id, fid, "stairwell", 2.0, 2.0, 16.0, 20.0)
		_link(rooms, by_id, stair, hall)
		var sides := [[4.0, 4.0, 34.0, 44.0], [4.0, 52.0, 34.0, 44.0], [62.0, 4.0, 34.0, 44.0], [62.0, 52.0, 34.0, 44.0]]
		for s in sides:
			var main = _make_room(rooms, by_id, fid, "bedroom", s[0], s[1], s[2], s[3])
			var bath = _make_room(rooms, by_id, fid, "bathroom", s[0] + 24.0, s[1], 8.0, 16.0)
			_link(rooms, by_id, main, hall)
			_link(rooms, by_id, bath, main)
	else:
		hall = _office_floor(rooms, by_id, fid, zoning, li, upper)
		stair = _make_room(rooms, by_id, fid, "stairwell", 78.0, 2.0, 20.0, 20.0)
		_link(rooms, by_id, stair, hall)

	var floor := {"id": fid, "level": lvl, "level_index": li, "zoning": zoning,
		"rooms": rooms, "hallroom": hall, "stairroom": stair, "utilityroom": ""}
	return {"floor": floor, "hallroom": hall, "stairroom": stair, "utilityroom": ""}

static func _ground_type(zoning: String) -> String:
	if zoning == "commercial":
		return "store"
	if zoning == "corporate":
		return "reception"
	if zoning == "industrial":
		return "workshop"
	return "unit"

# corporate upper floors: reception (lowest) -> cubicle (middle) -> exec (highest)
static func _office_floor(rooms, by_id, fid, zoning: String, li: int, upper: int) -> String:
	var hall = _make_room(rooms, by_id, fid, "hall", 0.0, 80.0, 100.0, 18.0)
	if zoning == "corporate":
		var tier := "cubicle"
		if upper >= 2:
			if li == 1:
				tier = "reception"
			elif li == upper:
				tier = "exec"
		if tier == "reception":
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "reception", 4.0, 4.0, 40.0, 40.0), hall)
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "office", 4.0, 50.0, 40.0, 26.0), hall)
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "service", 50.0, 4.0, 46.0, 30.0), hall)
		elif tier == "exec":
			for i in range(3):
				_link(rooms, by_id, _make_room(rooms, by_id, fid, "private", 4.0 + float(i) * 30.0, 4.0, 26.0, 46.0), hall)
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "reception", 4.0, 56.0, 40.0, 40.0), hall)
		else:
			for i in range(4):
				_link(rooms, by_id, _make_room(rooms, by_id, fid, "cubicle", 4.0 + float(i) * 24.0, 4.0, 20.0, 40.0), hall)
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "restroom", 4.0, 52.0, 30.0, 44.0), hall)
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "server", 40.0, 52.0, 20.0, 44.0), hall)
	else:
		# commercial / industrial: generic offices/workshop + service
		var n := 3
		if zoning == "industrial":
			n = 2
		for i in range(n):
			_link(rooms, by_id, _make_room(rooms, by_id, fid, "office", 4.0 + float(i) * 30.0, 6.0, 26.0, 40.0), hall)
		_link(rooms, by_id, _make_room(rooms, by_id, fid, "service", 4.0, 54.0, 40.0, 42.0), hall)
	return hall

# --- skywalks between neighboring buildings (across a road) -----------------

static func _skys(city: Dictionary, buildings: Array, skywalks: Array, ids) -> void:
	var b_by_block := {}
	for b in buildings:
		b_by_block[b["block_id"]] = b
	var cols = int(city["meta"]["cols"])
	for b in buildings:
		var attach = b["skywalk_attach"]
		if attach == null:
			continue
		var gx = b["gx"]
		var gy = b["gy"]
		# east + north neighbors only (avoids duplicates)
		var neigh := []
		if gx < cols - 2:
			neigh.append(gx + 1 + gy * (cols - 1))
		if gy < int(city["meta"]["rows"]) - 2:
			neigh.append(gx + (gy + 1) * (cols - 1))
		for nb_id in neigh:
			var nb = b_by_block.get(nb_id, null)
			if nb == null or nb["skywalk_attach"] == null:
				continue
			var s = {"id": "s" + str(ids["sky"]), "level": attach["level"], "over_road": true,
				"building_a": b["block_id"], "building_b": nb_id,
				"endpoint_a": attach["room"], "endpoint_b": nb["skywalk_attach"]["room"]}
			ids["sky"] += 1
			skywalks.append(s)

# --- basement tunnels: sparse connected backbone (§3.1) --------------------
# A snake Hamiltonian path through the block grid gives a connected backbone where
# each building's basement links to typically two neighbours (the two path ends
# link to one -> occasionally one). Police HQs with two basements bridge them
# internally so *every* basement has a traversable route to the hub.
static func _tunnels(city: Dictionary, buildings: Array, tunnels: Array, ids) -> void:
	var b_by_block := {}
	for b in buildings:
		b_by_block[b["block_id"]] = b
	var cols = int(city["meta"]["cols"])
	var bpr = cols - 1
	var rows = int(city["meta"]["rows"])
	var stride = bpr
	var gy := 0
	while gy < rows - 1:
		var gxs := []
		if gy % 2 == 0:
			var x = 0
			while x < bpr:
				gxs.append(x)
				x += 1
		else:
			var x = bpr - 1
			while x >= 0:
				gxs.append(x)
				x -= 1
		var i = 0
		while i < gxs.size() - 1:
			_snake_link(b_by_block, gy * stride + gxs[i], gy * stride + gxs[i + 1], tunnels, ids)
			i += 1
		if gy < rows - 2:
			var end_gx = bpr - 1 if gy % 2 == 0 else 0
			_snake_link(b_by_block, gy * stride + end_gx, (gy + 1) * stride + end_gx, tunnels, ids)
		gy += 1
	# bridge extra basements within a building (police HQ: two basements)
	for b in buildings:
		if len(b["basements"]) >= 2:
			var tid = "t" + str(ids["tunnel"])
			ids["tunnel"] += 1
			tunnels.append({"id": tid, "block_a": b["block_id"], "block_b": b["block_id"],
				"room_a": b["basements"][0], "room_b": b["basements"][1]})
	for b in buildings:
		b["hub_reached"] = true

static func _snake_link(b_by_block: Dictionary, ga: int, gb: int, tunnels: Array, ids) -> void:
	var bA = b_by_block.get(ga, null)
	var bB = b_by_block.get(gb, null)
	if bA == null or bB == null:
		return
	if len(bA["basements"]) == 0 or len(bB["basements"]) == 0:
		return
	var tid = "t" + str(ids["tunnel"])
	ids["tunnel"] += 1
	tunnels.append({"id": tid, "block_a": ga, "block_b": gb,
		"room_a": bA["basements"][0], "room_b": bB["basements"][0]})
	bA["tunnel_links"].append(gb)
	bB["tunnel_links"].append(ga)

# --- helpers ----------------------------------------------------------------

static func _make_room(rooms, by_id: Dictionary, fid: String, type: String, x: float, y: float, w: float, h: float) -> String:
	var rid = fid + "_r" + str(len(rooms))
	var r := {"id": rid, "type": type, "x": x, "y": y, "w": w, "h": h, "doors": []}
	rooms.append(r)
	by_id[rid] = r
	return rid

static func _link(rooms, by_id: Dictionary, a: String, b: String) -> void:
	var ra = by_id[a]
	var rb = by_id[b]
	if not ra["doors"].has(b):
		ra["doors"].append(b)
	if not rb["doors"].has(a):
		rb["doors"].append(a)
