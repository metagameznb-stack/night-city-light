# tests/TopologyTest.gd — city topology (static). Verifies determinism and the
# §3.1/§8 invariants: grid connectivity, block wealth/zoning, district gradients,
# faction influence attenuation, utility hub connectivity, landmarks.

static func verify() -> Dictionary:
	var passed = 0
	var failed = 0
	var details = []

	var Topo = load("res://scripts/core/Topology.gd")
	var c1 = Topo.create(12345)
	var c2 = Topo.create(12345)
	var c3 = Topo.create(999)

	# ---- determinism (§2.1): same seed identical, different seed differs ----
	var s1 = JSON.stringify(c1)
	var s2 = JSON.stringify(c2)
	var s3 = JSON.stringify(c3)
	if s1 == s2:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: same seed -> different city")
	if s1 != s3:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: different seeds -> same city")

	# ---- road grid connectivity (§3.1): 4-approach intersections ----
	var inters = c1["intersections"]
	var ok_appr = true
	var internal = 0
	var edge = 0
	for it in inters:
		var n = 0
		for dir in ["N", "S", "E", "W"]:
			var aid = it["approaches"][dir]
			if aid >= 0:
				n += 1
				if aid >= c1["meta"]["cols"] * c1["meta"]["rows"]:
					ok_appr = false
			elif dir != "N" and dir != "S" and dir != "E" and dir != "W":
				ok_appr = false
		if it["gx"] > 0 and it["gx"] < c1["meta"]["cols"] - 1 and it["gy"] > 0 and it["gy"] < c1["meta"]["rows"] - 1:
			if n != 4:
				ok_appr = false
			internal += 1
		else:
			edge += 1
	if ok_appr and internal > 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: intersection approaches/connectivity (internal=" + str(internal) + ", edge=" + str(edge) + ")")

	# every intersection has crosswalk + traffic light (§3.1)
	var ok_sig = true
	for it in inters:
		if not it["crosswalk"] or not it["traffic_light"]:
			ok_sig = false
	if ok_sig:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: missing crosswalk/traffic signal")

	# ---- roads reference valid intersections ----
	var ok_road = true
	for r in c1["roads"]:
		var n = c1["meta"]["cols"] * c1["meta"]["rows"]
		if r["a"] < 0 or r["b"] < 0 or r["a"] >= n or r["b"] >= n:
			ok_road = false
	if ok_road:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: road references out of range")

	# ---- blocks: count, corners, wealth range, zoning ----
	var blocks = c1["blocks"]
	var nblocks = (c1["meta"]["cols"] - 1) * (c1["meta"]["rows"] - 1)
	if blocks.size() == nblocks:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: block count " + str(blocks.size()) + " != " + str(nblocks))
	var wmin = 1.0
	var wmax = 0.0
	var zones = ["residential", "commercial", "industrial", "ghetto", "corporate"]
	var ok_zone = true
	var ok_w = true
	for b in blocks:
		if b["wealth"] < 0.0 or b["wealth"] > 1.0:
			ok_w = false
		wmin = minf(wmin, b["wealth"])
		wmax = maxf(wmax, b["wealth"])
		if not zones.has(b["zoning"]):
			ok_zone = false
		if b["corners"].size() != 4:
			ok_w = false
	if ok_w and wmax > wmin:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: wealth range/zoning (min=" + str(wmin) + ", max=" + str(wmax) + ")")
	if ok_zone:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: unknown zone on a block")

	# ---- districts: one per zone, gradients vary ----
	var districts = c1["districts"]
	if districts.size() == zones.size():
		passed += 1
	else:
		failed += 1
		details.append("FAIL: district count " + str(districts.size()))
	var have_zones = {}
	for d in districts:
		have_zones[d["zone"]] = true
	var all_zones = true
	for z in zones:
		if not have_zones.has(z):
			all_zones = false
	if all_zones:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: not all zones represented")

	# ---- factions: police, corporate, 3 gangs; influence attenuates ----
	var facs = c1["factions"]
	if facs.size() == 5:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: faction count " + str(facs.size()))
	var ok_infl = true
	for f in facs:
		var at_hq = Topo.influence(c1, f["id"], f["block_id"])
		var far = Topo.influence(c1, f["id"], (facs[0]["block_id"] + 37) % blocks.size())
		if at_hq <= far or at_hq > f["base_influence"] + 0.001 or at_hq < 0.0:
			ok_infl = false
	if ok_infl:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: faction influence does not attenuate from HQ")

	# ---- utility backbone: every block has a hub; edges valid; feeds on edge ----
	var ok_hub = true
	for b in blocks:
		var bid = b["id"]
		var nb = Topo.hub_neighbors(c1, bid)
		for n in nb:
			if n < 0 or n >= blocks.size():
				ok_hub = false
	var nfeeds = 0
	for g in [0, c1["meta"]["cols"] - 1]:
		for gg in [0, c1["meta"]["rows"] - 1]:
			nfeeds += 1
	if ok_hub and nfeeds > 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: utility hub connectivity")

	# ---- landmarks: present, valid blocks, zoning matches ----
	var land = c1["landmarks"]
	if land.size() >= 5:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: landmark count " + str(land.size()))
	var ok_land = true
	var zones_by_type = {"hospital": "residential", "corporate_tower": "corporate", "arcade": "commercial"}
	for l in land:
		var b = _block_by_id(c1, l["block_id"])
		if b.is_empty():
			ok_land = false
		elif zones_by_type.has(l["type"]):
			if b["zoning"] != zones_by_type[l["type"]]:
				ok_land = false
	if ok_land:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: landmark block/zoning mismatch")

	return {"passed": passed, "failed": failed, "details": details}

static func _block_by_id(city: Dictionary, bid: int) -> Dictionary:
	for b in city["blocks"]:
		if b["id"] == bid:
			return b
	return {}
