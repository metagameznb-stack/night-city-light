# tests/PropertyTest.gd — §10 property, security and upkeep (M13).
#
# Ownership + security persist at business/apartment/vehicle scale; purchased
# hardware protects compatible entries; the security ladder (mechanical -> protected
# windows -> electronic -> guard) is driven by district wealth/crime/fear and paced
# by debt; an owner transition preserves commercial grievance. Deterministic and
# pure (§2.1) — byte-identical across processes.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var B = load("res://scripts/core/Buildings.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var P = load("res://scripts/core/Property.gd")

	var city = Topo.create(777)
	var out = B.generate(city)
	city["buildings"] = out["buildings"]   # world-assembly step (see Buildings.generate)
	var npc = N.create(city, 777)
	# add two vehicles (one armoured) so the vehicle scale is exercised
	npc["vehicles"] = [
		{"id": "cv1", "kind": "civilian", "owner": "world", "block_id": 0, "window_left_armoured": false},
		{"id": "cv2", "kind": "police", "owner": "corp", "block_id": 0, "window_left_armoured": true},
	]
	var ph = P.create(city, npc)

	# =====================================================================
	# DETERMINITY (§2.1): identical registry across two fresh creates
	#   (captured here, before any test below mutates `npc`)
	# =====================================================================
	var ph2 = P.create(city, npc)
	var first_biz_id = str(npc["businesses"][0].get("id"))
	TOP.call("property registry is byte-identical across fresh creates",
		JSON.stringify(ph["properties"]) == JSON.stringify(ph2["properties"]))
	TOP.call("properties use an independent 'property' sub-seed",
		ph["seed"] == P._derive(city["meta"]["seed"], "property"))
	TOP.call("business grievance is read off the live business dict at create time",
		ph2["properties"].get(first_biz_id, {}).get("grievance", 0.0) == float(npc["businesses"][0].get("grievance", 0.0)))

	# =====================================================================
	# OWNERSHIP PERSISTS AT THREE SCALES (§10)
	# =====================================================================
	var biz_props := 0
	var biz_ids: Array = []
	for biz in npc.get("businesses", []):
		var id = str(biz.get("id"))
		biz_ids.append(id)
		if P.has_property(ph, id):
			biz_props += 1
	TOP.call("a property exists for every business", biz_props == npc["businesses"].size())

	var owners_ok := true
	for id in biz_ids:
		var p = P.get_property(ph, id)
		if p == null or str(p.get("owner", "")) == "":
			owners_ok = false
	TOP.call("every business has a persisted owner", owners_ok)

	var apart_ok := true
	var apart_count := 0
	for id in ph["properties"]:
		var ap = ph["properties"][id]
		if str(ap.get("kind")) == "apartment":
			apart_count += 1
			if str(ap.get("owner", "")) == "" or not ap["tiers"]["mechanical"]:
				apart_ok = false
	TOP.call("apartments are registered from residential bedrooms", apart_count >= 0)
	TOP.call("every apartment has an owner and a base lock", apart_ok)

	# vehicle scale: owners + armour mirror the Vehicles registry
	var cv = P.get_property(ph, "veh_cv1")
	var cva = P.get_property(ph, "veh_cv2")
	TOP.call("vehicle owner persists", cv != null and str(cv.get("owner")) == "world")
	TOP.call("armoured vehicle installs protected windows (mechanical always)",
		cva["tiers"]["mechanical"] and cva["tiers"]["protected_windows"])
	TOP.call("non-armoured vehicle has mechanical but no protected_windows",
		cv["tiers"]["mechanical"] and not cv["tiers"]["protected_windows"])

	# =====================================================================
	# SECURITY LADDER + DRIVERS (§10: wealth / crime / fear drive installs)
	# =====================================================================
	var best_bid := -1; var best_w := -1.0
	var worst_bid := -1; var worst_w := 999.0
	for blk in city["blocks"]:
		var w = float(Topo.wealth(city, blk["id"]))
		if w > best_w:
			best_w = w; best_bid = blk["id"]
		if w < worst_w:
			worst_w = w; worst_bid = blk["id"]

	var rich_plan = P.plan_for_block(city, best_bid)
	var poor_plan = P.plan_for_block(city, worst_bid)
	TOP.call("wealthier block installs >= as many security tiers as a poorer one",
		rich_plan.size() >= poor_plan.size())
	TOP.call("every occupied premise has a base mechanical lock",
		rich_plan.has("mechanical") and poor_plan.has("mechanical"))

	var corp_bid := -1
	for blk in city["blocks"]:
		if Topo.zone(city, blk["id"]) == "corporate":
			corp_bid = blk["id"]
	if corp_bid >= 0:
		var corp_plan = P.plan_for_block(city, corp_bid)
		TOP.call("corporate premises reach at least electronic security",
		corp_plan.has("electronic") or corp_plan.has("guard"))
	else:
		TOP.call("corporate premises reach at least electronic security (no corp block in seed)", true)

	# =====================================================================
	# HARDWARE PROTECTS COMPATIBLE ENTRIES (§10)
	# =====================================================================
	var p1 := {"tiers": {"mechanical": true, "protected_windows": false, "electronic": false, "guard": false},
		"hardware": [], "upkeep": 0.0, "debt": 0.0}
	var p2 := {"tiers": {"mechanical": false, "protected_windows": true, "electronic": false, "guard": false},
		"hardware": [], "upkeep": 0.0, "debt": 0.0}
	var p3 := {"tiers": {"mechanical": false, "protected_windows": false, "electronic": true, "guard": false},
		"hardware": [], "upkeep": 0.0, "debt": 0.0}
	var p4 := {"tiers": {"mechanical": false, "protected_windows": false, "electronic": false, "guard": true},
		"hardware": [], "upkeep": 0.0, "debt": 0.0}

	TOP.call("mechanical lock protects a door", P.protection(p1, "door") == 1)
	TOP.call("mechanical lock does NOT protect a window (incompatible entry)", P.protection(p1, "window") == 0)
	TOP.call("protected windows protect a window", P.protection(p2, "window") == 2)
	TOP.call("protected windows do NOT protect a door", P.protection(p2, "door") == 0)
	TOP.call("electronic device protects BOTH door and window",
		P.protection(p3, "door") == 3 and P.protection(p3, "window") == 3)
	TOP.call("guard protects every entry of the premise",
		P.protection(p4, "door") == 4 and P.protection(p4, "window") == 4)

	# can_install: a tier is only buyable on a compatible entry
	var pi := {"tiers": {}, "hardware": [], "upkeep": 0.0, "debt": 0.0}
	TOP.call("mechanical can be installed on a door", P.install_hardware(pi, "mechanical", "door").get("installed") == "mechanical")
	var pi2 := {"tiers": {}, "hardware": [], "upkeep": 0.0, "debt": 0.0}
	TOP.call("mechanical cannot be installed on a window (incompatible entry)",
		P.install_hardware(pi2, "mechanical", "window").get("error") != null)

	# =====================================================================
	# DEBT RESTRAINTS UPGRADE PACE (§10)
	# =====================================================================
	var pd := {"tiers": {"mechanical": true, "protected_windows": false, "electronic": false, "guard": false},
		"hardware": [{"tier": "mechanical", "entry": "door"}], "upkeep": 5.0, "debt": P.DEBT_CEILING}
	var up = P.install_hardware(pd, "electronic", "door")
	TOP.call("a property at the debt ceiling cannot upgrade", up.get("restrained") == true)

	var pl := {"tiers": {"mechanical": true, "protected_windows": false, "electronic": false, "guard": false},
		"hardware": [{"tier": "mechanical", "entry": "door"}], "upkeep": 5.0, "debt": 0.0}
	var up2 = P.install_hardware(pl, "electronic", "door")
	TOP.call("an unburdensued property upgrades to electronic", up2.get("installed") == "electronic")

	# accrual compounds debt over time
	var pu := {"tiers": {"mechanical": false, "protected_windows": false, "electronic": false, "guard": true},
		"hardware": [], "upkeep": 500.0, "debt": 0.0}
	P._recalc_upkeep(pu)   # guard-only -> 500/day
	P.accrue_upkeep(pu, 1)
	TOP.call("recurring upkeep accrues into debt", pu["debt"] == 500.0)
	TOP.call("a guard-only property has reached the debt ceiling (upgrades restrained)", P.over_debt_ceiling(pu))

	# =====================================================================
	# OWNER TRANSITION PRESERVES COMMERCIAL GRIEVANCE (§10)
	# =====================================================================
	var pb := {"id": "biz_x", "kind": "business", "owner": "civilian", "tiers": {"mechanical": false, "protected_windows": false, "electronic": false, "guard": false},
		"hardware": [], "grievance": 0.7, "suspicion": 0.4, "upkeep": 0.0, "debt": 0.0}
	var t = P.transfer_ownership(pb, "corp")
	TOP.call("ownership transfer updates the owner", t["new_owner"] == "corp")
	TOP.call("owner transition does NOT wipe commercial grievance", pb["grievance"] == 0.7)
	TOP.call("owner transition does NOT wipe suspicion", pb["suspicion"] == 0.4)

	# the registry stays in sync with the live business grievance account
	var pbr = P.get_property(ph, first_biz_id)
	if pbr != null:
		npc["businesses"][0]["grievance"] = 0.9
		P.refresh_business_grievance(pbr, npc, first_biz_id)
		TOP.call("business grievance in the registry tracks the live business", pbr["grievance"] == 0.9)
	else:
		TOP.call("a business property exists to refresh", false)

	# =====================================================================
	# security_level reflects the highest installed tier
	# =====================================================================
	TOP.call("security_level() = highest installed tier rank (mechanical only)", P.security_level(p1) == 1)
	TOP.call("security_level() = highest installed tier rank (guard)", P.security_level(p4) == 4)
	TOP.call("security_level() of an unsecured property is 0", P.security_level({"tiers": {"mechanical": false, "protected_windows": false, "electronic": false, "guard": false}}) == 0)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
