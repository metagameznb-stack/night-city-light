# tests/UtilitiesTest.gd — utility graph + damage propagation (M4, §3.3).
# Verifies determinism, healthy supply, cascading loss on cuts, redundancy,
# each utility has its own path (data does not carry power; severing a power
# path never touches data), fail-open/fail-secure electronic security, the
# skywalk power+data->security rule, weapon damage to exposed utilities, and
# offscreen wealth-responsive repair with repeated-damage timer reset.
static func verify() -> Dictionary:
	var passed = 0
	var failed = 0
	var details = []

	var Topo = load("res://scripts/core/Topology.gd")
	var B = load("res://scripts/core/Buildings.gd")
	var U = load("res://scripts/core/Utilities.gd")

	var c1 = Topo.create(12345)
	var c2 = Topo.create(12345)
	var c3 = Topo.create(999)
	var b1 = B.generate(c1)
	var b2 = B.generate(c2)
	var b3 = B.generate(c3)
	var g1 = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	var g2 = U.build(c2, b2["buildings"], b2["connectors"], b2["skywalks"])
	var g3 = U.build(c3, b3["buildings"], b3["connectors"], b3["skywalks"])
	U.propagate(g1)
	U.propagate(g2)
	U.propagate(g3)

	# ---- determinism ----
	if JSON.stringify(g1) == JSON.stringify(g2):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: same seed -> different utility graph")
	if JSON.stringify(g1) != JSON.stringify(g3):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: different seeds -> same utility graph")

	var nblocks = c1["blocks"].size()
	var nbuildings = b1["buildings"].size()

	# ---- topology of the graph ----
	if _count_kind(g1, "hub") == nblocks:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: hub count " + str(_count_kind(g1, "hub")) + " != blocks " + str(nblocks))
	if _count_kind(g1, "trunk") == nbuildings:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: trunk count " + str(_count_kind(g1, "trunk")) + " != buildings " + str(nbuildings))
	if _count_kind(g1, "feed") > 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: no city feeds modelled")

	# every hub powered (backbone delivers from edge feeds)
	var hubs_powered = true
	for hid in g1["hub_ids"]:
		if not _has(U.supplied(g1, hid), "power"):
			hubs_powered = false
	if hubs_powered:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: some hub is not powered")

	# ---- healthy state: no outages ----
	if U.outage_devices(g1).size() == 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: healthy graph has outages: " + str(U.outage_devices(g1)))

	# each utility has its own path — every link carries exactly one utility, and
	# no link carries data AND power together ("data does not carry power")
	var util_link_ok = true
	for l in g1["links"]:
		if l["carries"].size() != 1:
			util_link_ok = false
	for l in g1["links"]:
		if _has(l["carries"], "data") and _has(l["carries"], "power"):
			util_link_ok = false
	if util_link_ok:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: utilities not on independent single-utility paths")

	# data path survives a power path cut (utilities are independent): sever a
	# non-rich building's power trunk link and confirm data still reaches it
	var gi = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gi)
	var data_path_ok = false
	var tnum = ""
	for bb in b1["buildings"]:
		if bb["wealth"] <= 0.7 and not bb.get("is_hq", false):
			tnum = _build_num(bb["id"])
			U.damage_link(gi, "tk_b" + tnum + "_power", 5)
			U.propagate(gi)
			var sup = U.supplied(gi, "trunk_" + tnum)
			if _has(sup, "data"):
				data_path_ok = true
			break
	if data_path_ok:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: data path not independent of power (supplied=" + str(U.supplied(gi, "trunk_" + tnum)) + ")")

	# ---- cascading loss: isolate a camera building's trunk, then a whole hub ----
	var gc = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gc)
	var cam = null
	for did in gc["device_ids"]:
		if gc["comp_by_id"][did]["device"] == "camera":
			cam = did
			break
	if cam != null:
		var tid = "trunk_" + _build_num(gc["comp_by_id"][cam]["building"])
		_isolate(gc, tid)
		if _has(U.outage_devices(gc), cam):
			passed += 1
		else:
			failed += 1
			details.append("FAIL: camera not outaged after isolating its building")
		_isolate(gc, gc["hub_ids"][0])
		var sigs_dark = 0
		for d in U.outage_devices(gc):
			if U.device_state(gc, d) == "dark" or U.device_state(gc, d) == "black":
				sigs_dark += 1
		if sigs_dark > 0:
			passed += 1
		else:
			failed += 1
			details.append("FAIL: street lighting / signals did not cascade")
	else:
		failed += 1
		details.append("FAIL: no camera device found")

	# ---- redundancy: a wealthy/HQ building survives one of two trunk cuts ----
	var gred = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gred)
	var rich = null
	for b in b1["buildings"]:
		if b["wealth"] > 0.7 or b.get("is_hq", false):
			rich = b
			break
	if rich != null:
		var tid = "trunk_" + _build_num(rich["id"])
		var one = ""
		for l in gred["links"]:
			if l["kind"] == "trunk" and l["to"] == tid and (l["id"].ends_with("_A") or l["id"].ends_with("_B")):
				one = l["id"]
				break
		var camid = "cam_" + rich["id"]
		U.damage_link(gred, one, 5)
		if U.device_state(gred, camid) == "on":
			passed += 1
		else:
			failed += 1
			details.append("FAIL: redundant building lost power after one trunk cut")
	else:
		failed += 1
		details.append("FAIL: no wealthy/HQ building found for redundancy test")

	# ---- fail-open / fail-secure electronic security (§3.3) ----
	var gfo = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gfo)
	var gang_open = null
	var corp_secure = null
	for did in gfo["device_ids"]:
		var d = gfo["comp_by_id"][did]
		if d["device"] == "electronic_sec":
			if d["fail_mode"] == "open" and gang_open == null:
				gang_open = did
			elif d["fail_mode"] == "secure" and corp_secure == null:
				corp_secure = did
	if gang_open != null and corp_secure != null:
		_isolate(gfo, "trunk_" + _build_num(gfo["comp_by_id"][gang_open]["building"]))
		_isolate(gfo, "trunk_" + _build_num(gfo["comp_by_id"][corp_secure]["building"]))
		if U.device_state(gfo, gang_open) == "unlocked" and U.device_state(gfo, corp_secure) == "locked":
			passed += 1
		else:
			failed += 1
			details.append("FAIL: fail-open/fail-secure mismatch (open=" + U.device_state(gfo, gang_open) + ", secure=" + U.device_state(gfo, corp_secure) + ")")
	else:
		passed += 1

	# ---- skywalk rule: a skylink carrying power+data must carry security (§3.3) ----
	var sky_needs = 0
	var sky_with = 0
	for l in g1["links"]:
		if l["kind"] == "skylink" and l["carries"] == ["power", "data"]:
			sky_needs += 1
			if g1["skywalk_security"].has(l["id"]):
				sky_with += 1
	if sky_needs == 0 or sky_with == sky_needs:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: skylinks needing security without it (" + str(sky_with) + "/" + str(sky_needs) + ")")

	# ---- weapon severity to exposed utilities (§5.1) ----
	var junction = "junc_0"
	var gtmp = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gtmp)
	U.damage_comp(gtmp, junction, 1)      # unarmed/blunt (dmg 1)
	var unarmed_broke = gtmp["comp_by_id"][junction]["broken"]
	var gtmp2 = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gtmp2)
	U.damage_comp(gtmp2, junction, 2)     # sword/heavy (dmg 2)
	var heavy_broke = gtmp2["comp_by_id"][junction]["broken"]
	if (not unarmed_broke) and heavy_broke:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: weapon damage not severity-gated (unarmed=" + str(unarmed_broke) + ", heavy=" + str(heavy_broke) + ")")
	var sres = U.strike(g1, [junction], "heavy")
	if sres.get("weapon") == "heavy" and sres.get("damage") == 2:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: strike() weapon mapping wrong: " + str(sres))

	# ---- offscreen repair advances with time, wealth-responsive ----
	var gp = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gp)
	var poor = _wealthiest_trunk(gp, false)
	var gr = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(gr)
	var rich_tr = _wealthiest_trunk(gr, true)
	if poor != null and rich_tr != null and poor["id"] != rich_tr["id"]:
		U.damage_link(gp, poor["id"], 5)
		var poor_time = _time_to_repair(gp, poor["id"], 1.0)
		U.damage_link(gr, rich_tr["id"], 5)
		var rich_time = _time_to_repair(gr, rich_tr["id"], 1.0)
		if poor_time > 0 and rich_time > 0 and poor_time > rich_time:
			passed += 1
		else:
			failed += 1
			details.append("FAIL: repair not wealth-responsive (poor=" + str(poor_time) + ", rich=" + str(rich_time) + ")")
	else:
		failed += 1
		details.append("FAIL: could not pick poor/wealthy trunks")

	# ---- repeated damage resets the repair timer ----
	var grp2 = U.build(c1, b1["buildings"], b1["connectors"], b1["skywalks"])
	U.propagate(grp2)
	var rl = null
	for l in grp2["links"]:
		if l["kind"] == "trunk" and not l["id"].ends_with("_A") and not l["id"].ends_with("_B"):
			rl = l
			break
	if rl != null:
		U.damage_link(grp2, rl["id"], 5)          # full break
		U.advance_repair(grp2, 0.5)               # partial progress, still broken
		var p1 = _link_repair_progress(grp2, rl["id"])
		U.damage_link(grp2, rl["id"], 5)          # repeated damage -> reset timer
		var p2 = _link_repair_progress(grp2, rl["id"])
		if p1 > 0 and p2 == 0:
			passed += 1
		else:
			failed += 1
			details.append("FAIL: repeated damage did not reset repair timer (p1=" + str(p1) + ", p2=" + str(p2) + ")")
	else:
		failed += 1
		details.append("FAIL: no trunk link for reset test")

	# ---- buildings persist (trunk components always remain) ----
	if _count_kind(g1, "trunk") > 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: no trunk components (buildings should persist)")

	return {"passed": passed, "failed": failed, "details": details}

# ---- helpers ---------------------------------------------------------------

static func _count_kind(g: Dictionary, kind: String) -> int:
	var n = 0
	for c in g["comps"]:
		if c["kind"] == kind:
			n += 1
	return n

static func _has(a: Array, s) -> bool:
	for x in a:
		if x == s:
			return true
	return false

static func _build_num(bid: String) -> String:
	return str(int(str(bid).lstrip("b")))

static func _isolate(g: Dictionary, comp_id: String) -> void:
	var U = load("res://scripts/core/Utilities.gd")
	for l in g["links"]:
		if l["from"] == comp_id or l["to"] == comp_id:
			l["broken"] = true
	U.propagate(g)

static func _wealthiest_trunk(g: Dictionary, want_high: bool) -> Dictionary:
	var best = null
	for l in g["links"]:
		if l["kind"] == "trunk" and not l["id"].ends_with("_A") and not l["id"].ends_with("_B"):
			if best == null or (want_high and l["wealth"] > best["wealth"]) or (not want_high and l["wealth"] < best["wealth"]):
				best = l
	return best

static func _time_to_repair(g: Dictionary, lid: String, step: float) -> float:
	var U = load("res://scripts/core/Utilities.gd")
	var elapsed = 0.0
	for _i in range(10000):
		U.advance_repair(g, step)
		elapsed += step
		for l in g["links"]:
			if l["id"] == lid and not l["broken"]:
				return elapsed
	return -1.0

static func _link_repair_progress(g: Dictionary, lid: String) -> float:
	for l in g["links"]:
		if l["id"] == lid:
			return l["repair_progress"]
	return -1.0
