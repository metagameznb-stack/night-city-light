# core/Topology.gd — deterministic city topology generator (§3.1, §8).
# Produces compact city metadata for new-game init: road grid + intersections,
# blocks with wealth/zoning, district wealth gradients, faction HQs and influence,
# utility backbone (feeds -> block hubs), and anchor landmarks. All derived from
# the master seed via SeedBank (§2.1). Pure data (no rendering); the renderer
# reads this and a 3D port reuses it verbatim.
#
#   var Topology = load("res://scripts/core/Topology.gd")
#   var city = Topology.create(master_seed)

const BLOCK_SIZE := 100.0
const COLS := 12          # intersections per row
const ROWS := 12          # intersections per column
const ZONES := ["residential", "commercial", "industrial", "ghetto", "corporate"]
const GANGS := ["Vipers", "Maelstrom", "Chrome Dogs"]

static func _imax(a: int, b: int) -> int:
	if b > a:
		return b
	return a

static func _imin(a: int, b: int) -> int:
	if b < a:
		return b
	return a

# --- identity helpers -------------------------------------------------------

static func int_id(gx: int, gy: int) -> int:
	return gy * COLS + gx

static func block_id(gx: int, gy: int) -> int:
	return gy * (COLS - 1) + gx

static func block_center(bid: int) -> Array:
	var gx = int(bid / (COLS - 1))
	var gy = int(bid % (COLS - 1))
	return [float(gx + 1) * BLOCK_SIZE, float(gy + 1) * BLOCK_SIZE]

# --- main entry -------------------------------------------------------------

static func create(master_seed: int) -> Dictionary:
	var SB = load("res://scripts/core/SeedBank.gd")
	var Noise = load("res://scripts/core/Noise.gd")
	var geo = SB.derive(master_seed, "geography")
	var dist_s = SB.derive(master_seed, "districts")
	var util = SB.derive(master_seed, "utility")
	var land = SB.derive(master_seed, "landmarks")

	var city = {
		"meta": {"cols": COLS, "rows": ROWS, "block_size": BLOCK_SIZE, "seed": master_seed},
		"intersections": [],
		"roads": [],
		"blocks": [],
		"districts": [],
		"factions": [],
		"landmarks": [],
		"_block_zone": {},
		"_block_wealth": {},
		"_block_district": {},
	}

	city["intersections"] = _intersections()
	city["roads"] = _roads()
	_build_districts(city, dist_s, Noise)
	_build_blocks(city)
	_build_factors(city)
	_build_utility(city, util)
	_build_landmarks(city, land)

	# public O(1) indexes derived from final block entries
	var idx = {"wealth": {}, "zone": {}, "district": {}}
	for b in city["blocks"]:
		idx["wealth"][b["id"]] = b["wealth"]
		idx["zone"][b["id"]] = b["zoning"]
		idx["district"][b["id"]] = b["district"]
	city["_indexes"] = idx
	return city

# --- roads / intersections --------------------------------------------------

static func _intersections() -> Array:
	var out = []
	for gy in ROWS:
		for gx in COLS:
			var id = int_id(gx, gy)
			var ap = {"N": -1, "S": -1, "E": -1, "W": -1}
			if gy > 0: ap["N"] = int_id(gx, gy - 1)
			if gy < ROWS - 1: ap["S"] = int_id(gx, gy + 1)
			if gx < COLS - 1: ap["E"] = int_id(gx + 1, gy)
			if gx > 0: ap["W"] = int_id(gx - 1, gy)
			out.append({
				"id": id, "gx": gx, "gy": gy,
				"x": float(gx) * BLOCK_SIZE, "y": float(gy) * BLOCK_SIZE,
				"approaches": ap, "crosswalk": true, "traffic_light": true,
			})
	return out

static func _roads() -> Array:
	var out = []
	var rid = 0
	for gy in ROWS:
		for gx in COLS - 1:
			out.append({"id": rid, "a": int_id(gx, gy), "b": int_id(gx + 1, gy), "axis": "x"})
			rid += 1
	for gx in COLS:
		for gy in ROWS - 1:
			out.append({"id": rid, "a": int_id(gx, gy), "b": int_id(gx, gy + 1), "axis": "y"})
			rid += 1
	return out

# --- districts (wealth gradients + zoning) ----------------------------------

static func _build_districts(city: Dictionary, seed: int, Noise) -> void:
	var centers = []
	for i in ZONES.size():
		var lx = 1 + int(float(COLS - 2) * float(i) / float(ZONES.size()))
		var ly = 1 + int(float(ROWS - 2) * float((i * 3) % ZONES.size()) / float(ZONES.size()))
		var jx = int(Noise.value2d(seed, float(lx), 100.0) * 1.5)
		var jy = int(Noise.value2d(seed, 100.0, float(ly)) * 1.5)
		var cx = _imax(0, _imin(COLS - 1, lx + jx))
		var cy = _imax(0, _imin(ROWS - 1, ly + jy))
		var w = 0.35 + 0.65 * Noise.value2d_int(seed + i, 0, i)
		var radius = 3 + int((1.0 - Noise.value2d_int(seed + i, i, 0)) * 5.0)
		centers.append({"id": i, "zone": ZONES[i], "gx": cx, "gy": cy, "base_wealth": w, "radius": radius})
		city["districts"].append({
			"id": i, "name": ZONES[i] + "_core", "zone": ZONES[i],
			"cx": float(cx) * BLOCK_SIZE, "cy": float(cy) * BLOCK_SIZE,
			"radius": radius, "base_wealth": w,
		})

	for gy in ROWS - 1:
		for gx in COLS - 1:
			var bx = float(gx) + 0.5
			var by = float(gy) + 0.5
			var best_inf = -1.0
			var best = centers[0]
			for d in centers:
				var dx = bx - float(d["gx"])
				var dy = by - float(d["gy"])
				var dist2 = dx * dx + dy * dy
				var sigma = float(d["radius"]) / 1.4
				var inf = d["base_wealth"] * exp(-(dist2) / (2.0 * sigma * sigma))
				if inf > best_inf:
					best_inf = inf
					best = d
			var cdx = bx - float(best["gx"])
			var cdy = by - float(best["gy"])
			var cdist = sqrt(cdx * cdx + cdy * cdy)
			var center_factor = clampf(1.0 - cdist / float(best["radius"]), 0.35, 1.0)
			var noise = 0.8 + 0.2 * Noise.value2d(seed + 777, bx, by)
			var wealth = clampf(best["base_wealth"] * center_factor * noise, 0.0, 1.0)
			var bid = block_id(gx, gy)
			city["_block_zone"][bid] = best["zone"]
			city["_block_wealth"][bid] = wealth
			city["_block_district"][bid] = best["id"]

# --- blocks -----------------------------------------------------------------

static func _build_blocks(city: Dictionary) -> void:
	for gy in ROWS - 1:
		for gx in COLS - 1:
			var bid = block_id(gx, gy)
			var c = block_center(bid)
			city["blocks"].append({
				"id": bid, "gx": gx, "gy": gy,
				"x": c[0], "y": c[1],
				"corners": [int_id(gx, gy), int_id(gx + 1, gy), int_id(gx, gy + 1), int_id(gx + 1, gy + 1)],
				"district": city["_block_district"][bid],
				"zoning": city["_block_zone"][bid],
				"wealth": city["_block_wealth"][bid],
				"utility_hub_id": bid,
				"market": false,
				"landmark": null,
			})

# --- factions (HQ + influence attenuation, §8) ------------------------------

static func _blocks_by_zone(city: Dictionary, zone: String) -> Array:
	var out = []
	for b in city["blocks"]:
		if b["zoning"] == zone:
			out.append(b)
	# sort desc by wealth (insertion sort keeps it dependency-free & deterministic)
	var i = 0
	while i < out.size():
		var j = i + 1
		while j < out.size():
			if out[j]["wealth"] > out[i]["wealth"]:
				var t = out[i]
				out[i] = out[j]
				out[j] = t
			j += 1
		i += 1
	return out

static func _world_to_blocks(wx: float, wy: float) -> float:
	return sqrt((wx) * (wx) + (wy) * (wy)) / BLOCK_SIZE

static func _build_factors(city: Dictionary) -> void:
	var residential_commercial = _blocks_by_zone(city, "residential")
	var cr = []
	for b in city["blocks"]:
		if b["zoning"] == "residential" or b["zoning"] == "commercial":
			cr.append(b)
	var police_block = cr[0]
	for b in cr:
		if b["wealth"] > police_block["wealth"]:
			police_block = b
	var corporate_block = _blocks_by_zone(city, "corporate")[0]
	var ghettos = _blocks_by_zone(city, "ghetto")

	var factions = [
		{"id": "police", "name": "City Police", "kind": "police", "base_influence": 1.0, "radius": 6.0},
		{"id": "corp", "name": "Arasaka Tower", "kind": "corporate", "base_influence": 1.0, "radius": 5.0},
	]
	for i in GANGS.size():
		if i < ghettos.size():
			factions.append({"id": "gang_" + str(i), "name": GANGS[i], "kind": "gang", "base_influence": 1.0, "radius": 4.0})

	var placed_gang = 0
	var out = []
	# police HQ
	police_block["hq"] = "police"
	out.append(_factor(city, factions[0], police_block))
	# corporate HQ
	corporate_block["hq"] = "corp"
	out.append(_factor(city, factions[1], corporate_block))
	# gangs on distinct top ghetto blocks
	for f in factions.slice(2):
		if placed_gang < ghettos.size():
			var gb = ghettos[placed_gang]
			gb["hq"] = f["id"]
			out.append(_factor(city, f, gb))
			placed_gang += 1
	city["factions"] = out

static func _factor(city: Dictionary, f: Dictionary, block: Dictionary) -> Dictionary:
	var c = block_center(block["id"])
	return {
		"id": f["id"], "name": f["name"], "kind": f["kind"],
		"block_id": block["id"],
		"cx": c[0], "cy": c[1],
		"radius": f["radius"], "base_influence": f["base_influence"],
	}

# Influence of a faction at a block (§8): attenuates with distance from HQ, may
# overlap contested blocks.
static func influence(city: Dictionary, faction_id: String, bid: int) -> float:
	var f = _find_factor(city, faction_id)
	if f.is_empty():
		return 0.0
	var c = block_center(bid)
	var dx = c[0] - f["cx"]
	var dy = c[1] - f["cy"]
	var dist = sqrt(dx * dx + dy * dy) / BLOCK_SIZE
	var sigma = float(f["radius"]) / 1.4
	return f["base_influence"] * exp(-(dist * dist) / (2.0 * sigma * sigma))

static func _find_factor(city: Dictionary, faction_id: String) -> Dictionary:
	for f in city["factions"]:
		if f["id"] == faction_id:
			return f
	return {}

# --- utility backbone (feeds -> block hubs, §3.1) ---------------------------

static func _build_utility(city: Dictionary, seed: int) -> void:
	var edges = []
	for gy in ROWS - 1:
		for gx in COLS - 1:
			var bid = block_id(gx, gy)
			var neighbors = []
			if gx < COLS - 2:
				neighbors.append(block_id(gx + 1, gy))
			if gy < ROWS - 2:
				neighbors.append(block_id(gx, gy + 1))
			city["_hubs_" + str(bid)] = {"block": bid, "neighbors": neighbors, "edge": (gx == 0 or gy == 0 or gx == COLS - 2 or gy == ROWS - 2)}
			for nb in neighbors:
				edges.append({"hub_a": bid, "hub_b": nb})
	# city feeds: each edge block connects outward to a feed point
	var feeds = []
	for gy in ROWS - 1:
		for gx in COLS - 1:
			var bid = block_id(gx, gy)
			var h = city["_hubs_" + str(bid)]
			if h["edge"]:
				feeds.append({"block": bid, "side": _edge_side(gx, gy)})
	city["_utility"] = {"hub_edges": edges, "feeds": feeds}

static func _edge_side(gx: int, gy: int) -> String:
	if gx == 0:
		return "west"
	if gy == 0:
		return "north"
	if gx == COLS - 2:
		return "east"
	if gy == ROWS - 2:
		return "south"
	return "corner"

# --- anchor landmarks (§3.1) ------------------------------------------------

static func _build_landmarks(city: Dictionary, seed: int) -> void:
	var by_zone = {}
	for b in city["blocks"]:
		if not by_zone.has(b["zoning"]):
			by_zone[b["zoning"]] = []
		by_zone[b["zoning"]].append(b)

	var hospital_block = _blocks_by_zone(city, "residential")[0]
	var arcade_block = _blocks_by_zone(city, "commercial")[0]
	var landmark_defs := [
		{"type": "hospital", "block_ref": [hospital_block]},
		{"type": "arcade", "block_ref": [arcade_block]},
	]
	var corp = by_zone.get("corporate", [])
	var pol = by_zone.get("residential", []) + by_zone.get("commercial", [])
	if corp.size() > 0:
		landmark_defs.append({"type": "corporate_tower", "block_ref": corp})
	if pol.size() > 0:
		landmark_defs.append({"type": "precinct", "block_ref": pol})
	# bazaar on a boundary commercial block
	var bazaar_block = null
	for b in by_zone.get("commercial", []):
		if b["gx"] == 0 or b["gy"] == 0 or b["gx"] == COLS - 2 or b["gy"] == ROWS - 2:
			bazaar_block = b
			break
	if bazaar_block.is_empty():
		bazaar_block = by_zone.get("commercial", [{}])[0]
	if not bazaar_block.is_empty():
		landmark_defs.append({"type": "bazaar", "block_ref": [bazaar_block], "market": true})
	# terminal at grid center
	var cbid = int((COLS - 1) / 2 * (ROWS - 1) + (ROWS - 1) / 2)
	var center_block = null
	for b in city["blocks"]:
		if b["id"] == cbid:
			center_block = b
	if not center_block.is_empty():
		landmark_defs.append({"type": "terminal", "block_ref": [center_block]})

	var out = []
	var lid = 0
	for d in landmark_defs:
		var ref = d.get("block_ref", [])
		if ref.size() == 0:
			continue
		var b = ref[0]
		var c = block_center(b["id"])
		b["landmark"] = d["type"]
		if d.get("market", false):
			b["market"] = true
		out.append({"id": lid, "type": d["type"], "block_id": b["id"], "x": c[0], "y": c[1]})
		lid += 1
	city["landmarks"] = out

# --- public queries ---------------------------------------------------------

static func wealth(city: Dictionary, bid: int) -> float:
	return city["_indexes"]["wealth"].get(bid, 0.0)

static func zone(city: Dictionary, bid: int) -> String:
	return city["_indexes"]["zone"].get(bid, "")

static func district(city: Dictionary, bid: int) -> int:
	return city["_indexes"]["district"].get(bid, 0)

static func hub_neighbors(city: Dictionary, bid: int) -> Array:
	return city["_hubs_" + str(bid)].get("neighbors", [])
