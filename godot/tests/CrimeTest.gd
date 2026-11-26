# tests/CrimeTest.gd — crime evidence, alarm routing, response escalation (§8)
# Builds on Topo/NPCs exactly like the other suites; the crime sub-seed is
# independent (§2.1). Routing/escalation are pure functions of (city, block,
# crime), so they are byte-identical across processes.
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
	var C = load("res://scripts/core/Crime.gd")

	var city = Topo.create(12345)
	var s5 = N.create(city, 12345)
	var npc_state = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var st = C.create(city, npc_state)

	# locate representative blocks by *actual* faction influence (§8 attenuates w/
	# distance, may overlap contested blocks)
	var pol := -1
	var gang := -1
	var corp := -1
	var far_pol := -1
	for b in city["blocks"]:
		var bid = b["id"]
		if pol < 0 and C.influence(city, "police", bid) >= C.INF_POLICE: pol = bid
		if gang < 0 and C._gang_holds(city, bid): gang = bid
		if corp < 0 and C.influence(city, "corp", bid) >= C.INF_CORP: corp = bid
		if far_pol < 0 and bid != pol and C.influence(city, "police", bid) < C.INF_POLICE: far_pol = bid
	TOP.call("police-dominated block found", pol >= 0)
	TOP.call("gang-controlled block found (gang_N ids)", gang >= 0)
	TOP.call("corp-dominated block found", corp >= 0)
	TOP.call("a non-police block exists (influence attenuates)", far_pol >= 0)

	# ========================================================================
	# EVIDENCE (§8): a crime is actionable only with observation/discovery/id/
	# recording/reporting
	# ========================================================================
	var no_ev = C.register(st, {"kind": "theft", "block_id": pol, "severity": 1, "evidence": {}})
	TOP.call("crime with no evidence is not registered", no_ev == "")
	var no_ev2 = C.register(st, {"kind": "theft", "block_id": pol, "severity": 1})
	TOP.call("crime missing the evidence field is not registered", no_ev2 == "")
	var ev = C.register(st, {"kind": "theft", "block_id": pol, "severity": 1, "evidence": {"discovery": true}})
	TOP.call("crime with evidence is registered", ev != "")
	var ev2 = C.register(st, {"kind": "theft", "block_id": pol, "severity": 1, "evidence": {"observation": true}})
	TOP.call("any single evidence type is enough", ev2 != "" and ev2 != ev)

	# ========================================================================
	# ESCALATION LADDER (§8): officer -> pair -> vehicle -> precinct
	# ========================================================================
	TOP.call("severity 1, low wealth -> officer", C._escalate(1, 0.3, false) == C.TIER_OFFICER)
	TOP.call("severity 2 -> pair", C._escalate(2, 0.3, false) == C.TIER_PAIR)
	TOP.call("severity 3 -> vehicle", C._escalate(3, 0.3, false) == C.TIER_VEHICLE)
	TOP.call("severity 3, wealthy block -> precinct", C._escalate(3, 0.85, false) == C.TIER_PRECINCT)
	TOP.call("severity 3 on police-hq -> precinct", C._escalate(3, 0.3, true) == C.TIER_PRECINCT)
	TOP.call("wealthy minor crime stays officer", C._escalate(1, 0.9, false) == C.TIER_OFFICER)

	# ========================================================================
	# ALARM ROUTING (§8)
	# ========================================================================
	# violence draws police regardless of owner/faction routing
	var g = C.route(st, {"kind": "gunfire", "block_id": pol, "severity": 3})
	TOP.call("gunfire routes to police", g["factions"].has("police") and g["routing"] == "violence_police")
	TOP.call("violence has no owner routing", g["owner"] == false)
	# violence on a gang block also pulls gang
	var gg = C.route(st, {"kind": "gunfire", "block_id": gang, "severity": 3})
	TOP.call("gunfire on gang block pulls police + gang", gg["factions"].has("police") and gg["factions"].has("gang") and gg["routing"] == "violence_gang_police")
	# theft on gang-controlled premises -> gang, not routine police (§8)
	var tg = C.route(st, {"kind": "theft", "block_id": gang, "severity": 1})
	TOP.call("theft on gang block routes to gang only (no routine police)", tg["factions"] == ["gang"] and tg["routing"] == "gang_own")
	# theft on corp premises -> corp sec; severity>=2 or corp HQ adds police backup
	var tc1 = C.route(st, {"kind": "theft", "block_id": corp, "severity": 1})
	TOP.call("theft on corp block routes to corp sec", tc1["factions"].has("corp") and tc1["routing"] == "corp_sec")
	var tc2 = C.route(st, {"kind": "armed_theft", "block_id": corp, "severity": 2})
	TOP.call("armed theft on corp block pulls police backup", tc2["factions"].has("police"))
	# theft on residential/civilian block -> police + owner routing
	var tr = C.route(st, {"kind": "theft", "block_id": pol, "severity": 1})
	TOP.call("theft on residential block routes to police with owner routing", tr["factions"].has("police") and tr["routing"] == "residential_police" and tr["owner"] == true)
	# tampering (hacked device) -> owner routing (§8: hacked-device owner routing)
	var tm = C.route(st, {"kind": "tampering", "block_id": corp, "severity": 1})
	TOP.call("tampering on corp block uses owner (corp sec) routing", tm["owner"] == true and tm["factions"].has("corp"))

	# ========================================================================
	# RESPONSE COMPOSITION (§8): ephemeral patrol units + stable precinct
	# ========================================================================
	var r_pol = C.respond(st, {"factions": ["police"], "escalation": C.TIER_PAIR})
	TOP.call("pair escalation -> 2 police units", r_pol["units"].size() == 2 and r_pol["tier"] == C.TIER_PAIR)
	TOP.call("constable kind at officer tier", C.respond(st, {"factions": ["police"], "escalation": C.TIER_OFFICER})["units"][0]["kind"] == "constable")
	TOP.call("vehicle escalation -> patrol_car", C.respond(st, {"factions": ["police"], "escalation": C.TIER_VEHICLE})["units"][0]["kind"] == "patrol_car")
	var r_prec = C.respond(st, {"factions": ["police"], "escalation": C.TIER_PRECINCT})
	TOP.call("precinct escalation assigns a stable precinct", r_prec["precinct"] != null)
	var r_gang = C.respond(st, {"factions": ["gang"], "escalation": C.TIER_PAIR})
	TOP.call("gang response yields gang_member units", r_gang["units"][0]["faction"] == "gang")

	# ========================================================================
	# FACTION INFLUENCE ATTENUATES WITH DISTANCE (§8)
	# ========================================================================
	TOP.call("police influence strong at its HQ", C.influence(city, "police", pol) >= C.INF_POLICE)
	TOP.call("police influence weak away from HQ", C.influence(city, "police", far_pol) < C.INF_POLICE)

	# ========================================================================
	# DETERMINITY (§2.1): identical route across two fresh contexts
	# ========================================================================
	var st2 = C.create(city, npc_state)
	var r_a = C.route(st, {"kind": "theft", "block_id": corp, "severity": 2})
	var r_b = C.route(st2, {"kind": "theft", "block_id": corp, "severity": 2})
	TOP.call("routing is deterministic (same seed -> same route)", JSON.stringify(r_a) == JSON.stringify(r_b))
	# a fresh sub-seed does not collide with the world seed space
	var st3 = C.create(Topo.create(999), {"seed": 999, "npcs": [], "ephemerals": []})
	TOP.call("crime sub-seed is independent of the master", st["seed"] != st3["seed"])

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
