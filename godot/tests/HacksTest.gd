# tests/HacksTest.gd — the hacking layer (M9): data/lore, security devices,
# utilities control. Covers §6 hacking roles + §6 intrusion/alertness. Builds on
# Topo/NPCs/Utilities exactly like AwarenessTest; the hack sub-seed is independent
# (§2.1) so it never perturbs the baseline. Exact outcomes use raw devices at
# security 0.0 (guaranteed) / high (impossible); ranges are directional over seeds.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var B = load("res://scripts/core/Buildings.gd")
	var U = load("res://scripts/core/Utilities.gd")
	var S = load("res://scripts/core/Skills.gd")
	var A = load("res://scripts/core/Awareness.gd")
	var H = load("res://scripts/core/Hacks.gd")

	var city = Topo.create(12345)
	var s5 = N.create(city, 12345)
	var npc_state = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var ss = S.create(city, npc_state)
	var bg = B.generate(city)
	var g = U.build(city, bg["buildings"], bg["connectors"], bg["skywalks"])
	U.propagate(g)
	# registry WITH the physical devices (cameras/sec) wired in from the graph
	var reg = H.create(city, npc_state, g)
	var rich = S.player_talents({"hacking": 1.0, "stealth": 1.0})
	var noob = S.player_talents({"hacking": 0.0, "stealth": 0.0})

	# ========================================================================
	# DETERMINITY + registry (§2.1)
	# ========================================================================
	var reg2 = H.create(Topo.create(12345), npc_state, g)
	TOP.call("hacks layer deterministic (same seed)", JSON.stringify(reg) == JSON.stringify(reg2))
	var reg3 = H.create(Topo.create(999), {"seed": 999, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}, g)
	TOP.call("hacks seed-sensitive (diff seed -> diff registry)", JSON.stringify(reg) != JSON.stringify(reg3))
	TOP.call("hack sub-seed is derive(master,'hacks')", reg["seed"] == H._derive(12345, "hacks"))
	TOP.call("hack sub-seed is independent of the skills sub-seed", reg["seed"] != ss["seed"])
	# every block has terminal + alarm + hub_controller; graph adds camera + sec
	var kinds := {}
	for d in reg["devices"]:
		kinds[d["kind"]] = true
	TOP.call("registry has terminal/alarm/hub_controller per block", kinds.has("terminal") and kinds.has("alarm") and kinds.has("hub_controller"))
	var has_cam := false
	for d in reg["devices"]:
		if d["kind"] == "camera":
			has_cam = true
	TOP.call("registry includes physical cameras from the Utilities graph", has_cam)

	# deterministic across two identical hack calls (same inputs -> same outcome)
	var t0a = {"id": "t0", "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"content": {"tag": "x", "tier": 2, "value": 100, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
	var t0b = {"id": "t0", "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"content": {"tag": "x", "tier": 2, "value": 100, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
	var r_a = H.hack(ss, {"seed": reg["seed"], "devices": [t0a], "by_id": {"t0": t0a}}, "t0", rich)
	var r_b = H.hack(ss, {"seed": reg["seed"], "devices": [t0b], "by_id": {"t0": t0b}}, "t0", rich)
	TOP.call("hack outcome is deterministic (same inputs -> same result)", JSON.stringify(r_a) == JSON.stringify(r_b))

	# ========================================================================
	# 1. DATA / LORE (terminals)
	# ========================================================================
	# security 0.0 + hacking 1.0 -> guaranteed success
	TOP.call("terminal extracts content on a clean hack", r_a["success"] and typeof(r_a["extracted"]) == TYPE_DICTIONARY)
	TOP.call("extracted content carries tag/tier/value", r_a["extracted"]["value"] == 100 and r_a["extracted"]["tag"] != "")
	TOP.call("terminal marks itself extracted", t0a["extracted"] == true)
	# re-hacking the same terminal yields nothing new
	var reused = H.hack(ss, {"seed": reg["seed"], "devices": [t0a], "by_id": {"t0": t0a}}, "t0", rich)
	TOP.call("re-hacking an already-extracted terminal yields nothing", reused["extracted"] == null)
	# critical success surfaces a hidden lore layer
	var tc = {"id": "tc", "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"content": {"tag": "x", "tier": 2, "value": 50, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
	var crit_reg = {"seed": reg["seed"], "devices": [tc], "by_id": {"tc": tc}}
	# force a critical: hacking 1.0 vs security 0.0 -> score 1.0, and roll0 is <1 so
	# we can't guarantee a critical; instead check critical only raises value when it occurs
	var crits := 0
	for i in 1000:
		var did = "t" + str(i)
		var dd = {"id": did, "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.2,
			"content": {"tag": "x", "tier": 2, "value": 50, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
		var rr = H.hack(ss, {"seed": 500000 + i, "devices": [dd], "by_id": {did: dd}}, did, rich)
		if rr["rank"] == "critical" and rr["extracted"] != null and rr["extracted"].has("hidden"):
			crits += 1
	TOP.call("critical terminal hacks surface a hidden lore layer", crits > 100)
	# directional: a skilled netrunner extracts far more than an amateur
	var hi_find := 0
	var lo_find := 0
	for i in 2000:
		var dh = "h" + str(i)
		var d1 = {"id": dh, "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.4,
			"content": {"tag": "x", "tier": 2, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
		if H.hack(ss, {"seed": 600000 + i, "devices": [d1], "by_id": {dh: d1}}, dh, rich)["extracted"]:
			hi_find += 1
		var dl = "l" + str(i)
		var d2 = {"id": dl, "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.4,
			"content": {"tag": "x", "tier": 2, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
		if H.hack(ss, {"seed": 600000 + i, "devices": [d2], "by_id": {dl: d2}}, dl, noob)["extracted"]:
			lo_find += 1
	TOP.call("skilled netrunner extracts far more than an amateur", hi_find > lo_find + 400)

	# ========================================================================
	# 2. SECURITY DEVICES (camera / alarm / electronic sec)
	# ========================================================================
	# camera: guaranteed disarm (security 0.0) vs guaranteed fail (security 1.0)
	var cam_ok = {"id": "cam_ok", "kind": "camera", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"disabled": false, "intrusions": 0, "alert": 0}
	var r_cam = H.hack(ss, {"seed": reg["seed"], "devices": [cam_ok], "by_id": {"cam_ok": cam_ok}}, "cam_ok", rich)
	TOP.call("hacking a camera disarms its feed (security 0.0)", r_cam["success"] and r_cam["disabled"])
	var cam_bad = {"id": "cam_bad", "kind": "camera", "block_id": 0, "hub_id": "hub_0", "security": 1.0,
		"disabled": false, "intrusions": 0, "alert": 0}
	var r_cambad = H.hack(ss, {"seed": reg["seed"], "devices": [cam_bad], "by_id": {"cam_bad": cam_bad}}, "cam_bad", noob)
	TOP.call("an amateur cannot disarm a hard camera", not r_cambad["success"] and not r_cambad["disabled"])
	# alarm: successful disarm leaves it untriggered; a failed disarm trips it
	var alarm_ok = {"id": "alarm_ok", "kind": "alarm", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"triggered": false, "intrusions": 0, "alert": 0}
	var r_alarm = H.hack(ss, {"seed": reg["seed"], "devices": [alarm_ok], "by_id": {"alarm_ok": alarm_ok}}, "alarm_ok", rich)
	TOP.call("disarming an alarm succeeds and leaves it quiet", r_alarm["success"] and not r_alarm["triggered"])
	var alarm_bad = {"id": "alarm_bad", "kind": "alarm", "block_id": 0, "hub_id": "hub_0", "security": 1.0,
		"triggered": false, "intrusions": 0, "alert": 0}
	var r_alarmbad = H.hack(ss, {"seed": reg["seed"], "devices": [alarm_bad], "by_id": {"alarm_bad": alarm_bad}}, "alarm_bad", noob)
	TOP.call("a failed disarm trips the alarm", r_alarmbad["triggered"])
	# electronic sec: skilled override works; amateur fails
	var sec_ok = {"id": "sec_ok", "kind": "electronic_sec", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"disabled": false, "intrusions": 0, "alert": 0}
	TOP.call("skilled netrunner overrides electronic sec", H.hack(ss, {"seed": reg["seed"], "devices": [sec_ok], "by_id": {"sec_ok": sec_ok}}, "sec_ok", rich)["override"])

	# ========================================================================
	# 3. UTILITIES CONTROL (hacks the block feed -> verified Utilities cut)
	# ========================================================================
	# find a block that has a camera, so we can prove the power cut is real
	var cam_dev = null
	for d in reg["devices"]:
		if d["kind"] == "camera":
			cam_dev = d
			break
	var bid = cam_dev["block_id"]
	var cam_id = cam_dev["id"]
	TOP.call("camera is online before the hack", U.device_state(g, cam_id) == "on")
	# a raw hub_controller for that block, security 0.0 -> guaranteed hack
	var hubc = {"id": "hc0", "kind": "hub_controller", "block_id": bid, "hub_id": "hub_" + str(bid),
		"security": 0.0, "controlled": false, "intrusions": 0, "alert": 0}
	var hreg = {"seed": reg["seed"], "devices": [hubc], "by_id": {"hc0": hubc}}
	var r_hub = H.hack(ss, hreg, "hc0", rich, g)
	TOP.call("hub_controller hack succeeds", r_hub["success"] and r_hub["controlled"])
	TOP.call("utilities control blinds at least one data device", r_hub["cut"].size() > 0)
	TOP.call("the cut is a REAL utilities loss in the graph (camera now off)", U.device_state(g, cam_id) == "off")
	# software-only control (no graph) marks controlled but causes no physical cut
	var hubc2 = {"id": "hc2", "kind": "hub_controller", "block_id": bid, "hub_id": "hub_" + str(bid),
		"security": 0.0, "controlled": false, "intrusions": 0, "alert": 0}
	var r_hub2 = H.hack(ss, {"seed": reg["seed"], "devices": [hubc2], "by_id": {"hc2": hubc2}}, "hc2", rich)
	TOP.call("utilities control without a graph is software-only (no physical cut)", r_hub2["controlled"] and r_hub2["cut"].size() == 0)
	# a power-only device in the same block should stay lit during the data cut
	var sl_id = ""
	for did in g["device_ids"]:
		if g["comp_by_id"][did]["device"] == "street_light" and g["comp_by_id"][did]["block"] == bid:
			sl_id = did
			break
	if sl_id != "":
		TOP.call("power-only street light stays lit during a surgical data cut", U.device_state(g, sl_id) == "on")
	# the cut is REVERSIBLE: a tech crew repairs the severed data links over time
	var restored = H.repair_block_data(g, bid, 4.0)  # 4h x 1.5/h = 6 > 3 damage/link
	TOP.call("repair_block_data restores the severed links", restored.size() > 0)
	TOP.call("camera data is restored after repair", U.device_state(g, cam_id) == "on")
	if sl_id != "":
		TOP.call("street light stays on after repair", U.device_state(g, sl_id) == "on")

	# ========================================================================
	# 4. INTRUSION + NETWORK ALERTNESS (§6)
	# ========================================================================
	# an amateur failing a hard terminal is detected (+1 intrusion each time)
	var term_fail = {"id": "tf", "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 1.0,
		"content": {"tag": "x", "tier": 1, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
	var freg = {"seed": reg["seed"], "devices": [term_fail], "by_id": {"tf": term_fail}}
	var r1 = H.hack(ss, freg, "tf", noob)
	var delta1 = r1["intrusion_delta"]
	TOP.call("a detected hack logs at least one intrusion", delta1 >= 1)
	H.hack(ss, freg, "tf", noob)
	H.hack(ss, freg, "tf", noob)
	# same seed+key => identical rank each time => identical delta each time, so
	# three logged hacks accumulate 3*delta1 (alert clamps to critical tier)
	TOP.call("repeated intrusions compound linearly", term_fail["intrusions"] == 3 * delta1)
	# network_alert aggregates a block's devices
	var net = H.network_alert(freg, 0)
	TOP.call("network alert reports block aggregate", net["intrusions"] == 3 * delta1 and net["critical"])
	# a clean, masked hack by an expert adds NO intrusion (silenced)
	var term_sil = {"id": "ts", "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.0,
		"content": {"tag": "x", "tier": 1, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
	var sreg = {"seed": reg["seed"], "devices": [term_sil], "by_id": {"ts": term_sil}}
	H.hack(ss, sreg, "ts", rich)
	TOP.call("an expert's clean hack is silent (no intrusion logged)", term_sil["intrusions"] == 0)
	# over many seeds, high stealth masks intrusions far better than none
	var hi_silent := 0
	var lo_silent := 0
	for i in 2000:
		var ds = {"id": "d" + str(i), "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.3,
			"content": {"tag": "x", "tier": 1, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
		if H.hack(ss, {"seed": 700000 + i, "devices": [ds], "by_id": {"d" + str(i): ds}}, "d" + str(i),
				S.player_talents({"hacking": 1.0, "stealth": 1.0}))["intrusion_delta"] == 0:
			hi_silent += 1
		var dl = {"id": "e" + str(i), "kind": "terminal", "block_id": 0, "hub_id": "hub_0", "security": 0.3,
			"content": {"tag": "x", "tier": 1, "value": 10, "kind": "data"}, "extracted": false, "intrusions": 0, "alert": 0}
		if H.hack(ss, {"seed": 700000 + i, "devices": [dl], "by_id": {"e" + str(i): dl}}, "e" + str(i),
				S.player_talents({"hacking": 1.0, "stealth": 0.0}))["intrusion_delta"] == 0:
			lo_silent += 1
	TOP.call("high stealth masks intrusions far better than none", hi_silent > lo_silent + 200)

	# ========================================================================
	# 5. ENFORCEMENT RESPONSE (§6): hub tamper raises alertness -> tech crew + LE
	# ========================================================================
	var pol_bid = 0  # block 0 has police (role_cop_0_*)
	# police present in that block (from the FULL npc state, which carries reports/clues)
	var present_cops := []
	for n in s5["npcs"]:
		if str(n.get("block_id")) == str(pol_bid) and str(n.get("faction", "")).to_lower() == "police":
			present_cops.append(str(n["id"]))
	var st = A.create(city, npc_state)
	# clean block (no tamper) -> nothing dispatched
	var clean_hreg = {"seed": reg["seed"], "devices": [], "by_id": {}}
	var r_clean = H.dispatch_response(clean_hreg, st, s5, pol_bid)
	TOP.call("no tamper -> no response dispatched", not r_clean["dispatched"] and r_clean["crew"].is_empty())
	# amateur tamper on the hub (detected) accumulates intrusions to alert tier
	var hubc_tamp = {"id": "hubc_" + str(pol_bid), "kind": "hub_controller", "block_id": pol_bid,
		"hub_id": "hub_" + str(pol_bid), "security": 1.0, "controlled": false, "intrusions": 0, "alert": 0}
	var tamp_hreg = {"seed": reg["seed"], "devices": [hubc_tamp], "by_id": {"hubc_" + str(pol_bid): hubc_tamp}}
	H.hack(ss, tamp_hreg, "hubc_" + str(pol_bid), noob)
	H.hack(ss, tamp_hreg, "hubc_" + str(pol_bid), noob)
	TOP.call("amateur hub tamper raises the block to alert-tier", H.network_alert(tamp_hreg, pol_bid)["tier"] >= 2)
	# dispatch the response: tech crew escorted by present LE, owner trail filed
	var resp = H.dispatch_response(tamp_hreg, st, s5, pol_bid)
	TOP.call("hub tamper dispatches a response", resp["dispatched"])
	TOP.call("response dispatches a tech repair crew", resp["crew"].size() > 0 and resp["crew"][0]["role"] == "tech_team")
	TOP.call("response files an owner report + clue", resp["report_id"] != null and resp["clue_id"] != null)
	if present_cops.size() > 0:
		var escorted_set := {}
		for eid in resp["escorting"]:
			escorted_set[eid] = true
		var all_present = true
		var any_hot = false
		for cid in present_cops:
			if not escorted_set.has(cid):
				all_present = false
			for n in st["npcs"]:
				if str(n["id"]) == cid and float(n.get("temperature", 0.0)) > 0.0:
					any_hot = true
		TOP.call("all present police are named in the escort", all_present)
		TOP.call("escorted LE have a credible threat raised (temperature > 0)", any_hot)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
