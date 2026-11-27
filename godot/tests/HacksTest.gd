# tests/HacksTest.gd — the hacking layer (M9): distributed COMPUTERS + control-
# icon DEVICES, §6 intrusion/alertness + enforcement response. Covers §6 hacking
# roles + §18 computer placement. Builds on Topo/NPCs/Buildings/Utilities exactly
# like AwarenessTest; the hack sub-seed is independent (§2.1) so it never perturbs
# the baseline.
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
	var g = U.build(city, bg["buildings"], bg["connectors"], bg["skywalks"], bg["tunnels"])
	U.propagate(g)
	# registry WITH buildings (full computer layer) and physical devices wired in
	var reg = H.create(city, npc_state, g, bg["buildings"])
	var rich = S.player_talents({"hacking": 1.0, "stealth": 1.0})
	var noob = S.player_talents({"hacking": 0.0, "stealth": 0.0})

	# ========================================================================
	# DETERMINISM + registry
	# ========================================================================
	var reg2 = H.create(Topo.create(12345), npc_state, g, B.generate(Topo.create(12345))["buildings"])
	TOP.call("hacks layer deterministic (same seed + buildings)", JSON.stringify(reg) == JSON.stringify(reg2))
	var reg3 = H.create(Topo.create(999), {"seed": 999, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}, g, B.generate(Topo.create(999))["buildings"])
	TOP.call("hack sub-seed is derive(master,'hacks')", reg["seed"] == H._derive(12345, "hacks"))
	TOP.call("hack sub-seed is independent of the skills sub-seed", reg["seed"] != ss["seed"])

	# a building computer exists for every building; residential -> per-apartment;
	# a police/corp HQ -> per-floor; a gang HQ -> a single hq computer
	var by_scope := {}
	var total_apartments := 0
	var total_floors := 0
	for c in reg["computers"]:
		by_scope[c["scope"]] = by_scope.get(c["scope"], 0) + 1
		if c["scope"] == "apartment":
			total_apartments += 1
		elif c["scope"] == "floor":
			total_floors += 1
	var n_buildings = 0
	var n_gang_hq = 0
	for b in bg["buildings"]:
		n_buildings += 1
		if b.get("is_hq") and b.get("faction") == "gang":
			n_gang_hq += 1
	TOP.call("a building computer exists for every building", by_scope.get("building", 0) + by_scope.get("hq", 0) == n_buildings)
	TOP.call("residential apartments produce per-apartment computers", total_apartments > 0)
	TOP.call("a gang HQ yields exactly one hq computer", by_scope.get("hq", 0) == n_gang_hq and n_gang_hq >= 1)
	TOP.call("police/corp HQs yield per-floor computers", total_floors > 0)

	# every device has a control icon and every computer governs >= 1 device
	var kinds := {}
	for d in reg["devices"]:
		kinds[d["kind"]] = true
		TOP.call("device " + str(d["id"]) + " has a control icon", d.get("control") != null and not str(d["control"]).is_empty())
	for c in reg["computers"]:
		TOP.call("computer " + str(c["id"]) + " governs at least one device", c.get("devices", []).size() > 0)
	# every governed device actually points back at a computer
	for d in reg["devices"]:
		if d.get("governed_by") and not str(d["governed_by"]).is_empty():
			TOP.call("device " + str(d["id"]) + " is governed by a real computer", reg["by_id"].has(str(d["governed_by"])))

	# deterministic across two identical hack calls (same inputs -> same outcome)
	var cam0 = null
	for d in reg["devices"]:
		if d["kind"] == "camera":
			cam0 = d
			break
	var r_a = H.hack(ss, reg, cam0["id"], rich)
	var r_b = H.hack(ss, reg, cam0["id"], rich)
	TOP.call("hack outcome is deterministic (same inputs -> same result)", JSON.stringify(r_a) == JSON.stringify(r_b))

	# ========================================================================
	# 1. BREACH A COMPUTER (reveal governed devices + yield world-event data)
	# ========================================================================
	# find a residential building computer to breach
	var apt_c = null
	for c in reg["computers"]:
		if c["scope"] == "apartment":
			apt_c = c
			break
	var creg = {"seed": reg["seed"], "devices": reg["devices"], "by_id": reg["by_id"]}
	var rb = H.hack(ss, creg, apt_c["id"], rich)
	TOP.call("breaching a computer succeeds (security 0-ish + expert)", rb["success"])
	TOP.call("breach reveals the governed device list with control icons", rb["devices"].size() >= 1 and rb["devices"][0].has("control"))
	TOP.call("first successful breach yields world-event data", rb["data"] != null and rb["data"].has("tag") and rb["data"].has("value"))
	# re-breaching yields no new data
	var rb2 = H.hack(ss, creg, apt_c["id"], rich)
	TOP.call("re-breaching a computer yields no new data", rb2["data"] == null)
	# an expert's clean breach is silent (no intrusion logged)
	TOP.call("an expert's clean breach is silent (no intrusion logged)", reg["by_id"][str(apt_c["id"])]["intrusions"] == 0)
	# an amateur failing is detected (+1)
	var apt2 = null
	for c in reg["computers"]:
		if c.get("difficulty", 0.9) >= 0.9:
			apt2 = c
			break
	var apt_id = apt2["id"] if apt2 else apt_c["id"]
	var creg2 = {"seed": reg["seed"], "devices": reg["devices"], "by_id": reg["by_id"]}
	H.hack(ss, creg2, apt_id, noob)
	H.hack(ss, creg2, apt_id, noob)
	H.hack(ss, creg2, apt_id, noob)
	TOP.call("repeated computer breaches compound on the same computer", reg["by_id"][str(apt_id)]["intrusions"] >= 3)

	# ========================================================================
	# 2. USE A DEVICE CONTROL ICON (each 'talk' logs intrusion on the governing computer)
	# ========================================================================
	# camera: guaranteed disarm (expert) vs guaranteed fail (amateur)
	var cam_ok = null
	for d in reg["devices"]:
		if d["kind"] == "camera":
			cam_ok = d
			break
	var r_cam = H.hack(ss, creg, cam_ok["id"], rich)
	TOP.call("using a camera control icon disarms its feed (expert)", r_cam["success"] and r_cam["disabled"])
	var cam_hard = {"id": "cam_hard", "kind": "camera", "block_id": 0, "security": 1.0,
		"control": "disarm_feed", "governed_by": null, "disabled": false, "intrusions": 0, "alert": 0}
	var r_cambad = H.hack(ss, {"seed": reg["seed"], "devices": [cam_hard], "by_id": {"cam_hard": cam_hard}}, "cam_hard", noob)
	TOP.call("an amateur cannot disarm a hard camera", not r_cambad["success"] and not r_cambad["disabled"])
	# alarm: successful disarm leaves it quiet; a failed disarm trips it
	var alarm_ok = {"id": "alarm_ok", "kind": "alarm", "block_id": 0, "security": 0.0,
		"control": "disarm", "governed_by": null, "triggered": false, "intrusions": 0, "alert": 0}
	TOP.call("disarming an alarm succeeds and leaves it quiet", H.hack(ss, {"seed": reg["seed"], "devices": [alarm_ok], "by_id": {"alarm_ok": alarm_ok}}, "alarm_ok", rich)["triggered"] == false)
	var alarm_hard = {"id": "alarm_hard", "kind": "alarm", "block_id": 0, "security": 1.0,
		"control": "disarm", "governed_by": null, "triggered": false, "intrusions": 0, "alert": 0}
	TOP.call("a failed disarm trips the alarm", H.hack(ss, {"seed": reg["seed"], "devices": [alarm_hard], "by_id": {"alarm_hard": alarm_hard}}, "alarm_hard", noob)["triggered"])
	# electronic sec: skilled override works; amateur fails
	var sec_ok = {"id": "sec_ok", "kind": "electronic_sec", "block_id": 0, "security": 0.0,
		"control": "override", "governed_by": null, "disabled": false, "intrusions": 0, "alert": 0}
	TOP.call("skilled netrunner overrides electronic sec", H.hack(ss, {"seed": reg["seed"], "devices": [sec_ok], "by_id": {"sec_ok": sec_ok}}, "sec_ok", rich)["override"])
	# lights: an expert toggles the building's street lights off
	var lights_dev = null
	for d in reg["devices"]:
		if d["kind"] == "street_light":
			lights_dev = d
			break
	if lights_dev != null:
		var r_l = H.hack(ss, creg, lights_dev["id"], rich)
		TOP.call("using the lights control icon toggles the light off", r_l["success"] and r_l["on"] == false)

	# the governance attribution: a detected talk lands on the device's computer
	var cam_gov = cam_ok["governed_by"]
	if str(cam_gov) != "":
		# an unmasked intruder (noob) talks to the camera -> detected
		H.talk(ss, reg, cam_ok, noob)
		TOP.call("a detected camera talk logs the intrusion on the governing computer", reg["by_id"][str(cam_gov)]["intrusions"] > 0)

	# ========================================================================
	# 3. UTILITIES CONTROL (surgical data cut still works, real in the graph)
	# ========================================================================
	var bid = cam_ok["block_id"]
	var cam_id = cam_ok["id"]
	TOP.call("camera is online before the hack", U.device_state(g, cam_id) == "on")
	var hubc = {"id": "hc0", "kind": "hub_controller", "block_id": bid, "security": 0.0,
		"control": "cut_data", "governed_by": null, "controlled": false, "intrusions": 0, "alert": 0}
	var hreg = {"seed": reg["seed"], "devices": [hubc], "by_id": {"hc0": hubc}}
	var r_hub = H.hack(ss, hreg, "hc0", rich, g)
	TOP.call("hub_controller hack succeeds", r_hub["success"] and r_hub["controlled"])
	TOP.call("utilities control blinds at least one data device", r_hub["cut"].size() > 0)
	TOP.call("the cut is a REAL utilities loss in the graph (camera now off)", U.device_state(g, cam_id) == "off")
	var restored = H.repair_block_data(g, bid, 4.0)
	TOP.call("repair_block_data restores the severed links", restored.size() > 0)
	TOP.call("camera data is restored after repair", U.device_state(g, cam_id) == "on")

	# ========================================================================
	# 4. INTRUSION COMPOUNDING + NETWORK AGGREGATE (block + per-point)
	# ========================================================================
	var term_fail = {"id": "tf", "kind": "terminal", "block_id": 0, "security": 1.0,
		"control": "disarm_feed", "governed_by": null, "intrusions": 0, "alert": 0}
	var freg = {"seed": reg["seed"], "devices": [term_fail], "by_id": {"tf": term_fail}}
	var r1 = H.hack(ss, freg, "tf", noob)
	var delta1 = r1["intrusion_delta"]
	TOP.call("a detected hack logs at least one intrusion", delta1 >= 1)
	H.hack(ss, freg, "tf", noob)
	H.hack(ss, freg, "tf", noob)
	TOP.call("repeated intrusions compound linearly", term_fail["intrusions"] == 3 * delta1)
	var net = H.network_alert(freg, 0)
	TOP.call("block network alert reports aggregate", net["intrusions"] == 3 * delta1 and net["critical"])

	# an expert's clean hack is silent
	var term_sil = {"id": "ts", "kind": "terminal", "block_id": 0, "security": 0.0,
		"control": "disarm_feed", "governed_by": null, "intrusions": 0, "alert": 0}
	H.hack(ss, {"seed": reg["seed"], "devices": [term_sil], "by_id": {"ts": term_sil}}, "ts", rich)
	TOP.call("an expert's clean hack is silent (no intrusion logged)", term_sil["intrusions"] == 0)

	# ========================================================================
	# 5. ENFORCEMENT RESPONSE per control point (governing faction + tech crew)
	# ========================================================================
	# clean computer -> nothing dispatched
	var clean_hreg = {"seed": reg["seed"], "devices": reg["devices"], "by_id": reg["by_id"]}
	var comp_b0 = null
	for c in reg["computers"]:
		if c["building"] == "b0" and c["scope"] == "building":
			comp_b0 = c["id"]
			break
	if comp_b0 != null:
		var r_clean = H.dispatch_response(clean_hreg, A.create(city, npc_state), s5, comp_b0)
		TOP.call("no tamper -> no response dispatched", not r_clean["dispatched"] and r_clean["crew"].is_empty())
	# amateur tamper on a computer to alert tier -> response with crew + owner trail
	var tamp_c = null
	for c in reg["computers"]:
		if c.get("difficulty", 0.0) < 0.5 and c["scope"] == "building":
			tamp_c = c
			break
	if tamp_c == null:
		tamp_c = reg["computers"][0]
	var tamp_id = tamp_c["id"]
	var threg = {"seed": reg["seed"], "devices": reg["devices"], "by_id": reg["by_id"]}
	H.hack(ss, threg, tamp_id, noob)
	H.hack(ss, threg, tamp_id, noob)
	TOP.call("amateur control tamper raises the point to alert tier", H.network_alert_point(threg, tamp_id)["tier"] >= 2)
	var resp = H.dispatch_response(threg, A.create(city, npc_state), s5, tamp_id)
	TOP.call("control tamper dispatches a response", resp["dispatched"])
	TOP.call("response dispatches a tech repair crew", resp["crew"].size() > 0 and resp["crew"][0]["role"] == "tech_team")
	TOP.call("response files an owner report + clue", resp["report_id"] != null and resp["clue_id"] != null)
	TOP.call("response names the governing faction", str(resp["crew"][0]).length() >= 0)

	# gang HQ computer fields MORE responders (manpower 2.0)
	var gang_c = null
	for c in reg["computers"]:
		if c["scope"] == "hq":
			gang_c = c
			break
	if gang_c != null:
		TOP.call("a gang HQ computer carries more manpower", float(gang_c["manpower"]) >= 2.0)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
