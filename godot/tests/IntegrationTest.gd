# tests/IntegrationTest.gd — M18 cross-module consistency harness.
#
# Proves the systems INTERACT THROUGH SHARED STATE, not scripted outcomes (§1).
# One world, one set of authoritative dicts: Crime registers a gunfire -> routes/
# escalates -> composes a response; a utility strike is observed by Crime (cameras
# = recording evidence), Awareness (cell comms need data) and the HUD (camera off,
# downed member); faction control erodes under the crime; Combat downs a target.
# Every value asserted is READ BACK OUT OF THE MODULES' STATE.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Integration = load("res://scripts/core/Integration.gd")
	var Topo = load("res://scripts/core/Topology.gd")
	var Crime = load("res://scripts/core/Crime.gd")
	var Faction = load("res://scripts/core/FactionStrategy.gd")
	var UIState = load("res://scripts/core/UIState.gd")

	# ========================================================================
	# WORLD CONSTRUCTION — every channel wired from one seed
	# ========================================================================
	var w = Integration.build_world(12345)
	TOP.call("build_world assembles city + npc_state + utils", w.has("city") and w.has("utils") and w["npc_state"].npcs.size() > 0)
	TOP.call("crime sub-seed is independent of the master seed", w["crime"]["seed"] != 12345)
	TOP.call("faction sub-seed is independent of the master seed", w["faction"]["seed"] != 12345)
	TOP.call("awareness and combat use independent sub-seeds", w["aware"]["seed"] != w["combat"]["seed"])

	# ========================================================================
	# DETERMINISM — same seed -> identical crisis report (two fresh builds)
	# ========================================================================
	var w2 = Integration.build_world(12345)
	var r1 = Integration.crisis(w, -1)
	var r2 = Integration.crisis(w2, -1)
	TOP.call("crisis report is byte-identical across two fresh worlds", JSON.stringify(r1) == JSON.stringify(r2))
	TOP.call("HUD snapshot is deterministic", JSON.stringify(Integration.hud_snapshot(w, r1["combat"]["defender"])) == JSON.stringify(Integration.hud_snapshot(w2, r2["combat"]["defender"])))

	# ========================================================================
	# THE CRISIS CASCADE — driven through state, observed from state
	# ========================================================================
	var B = r1["block_id"]
	TOP.call("crisis selects a real block with police presence", Topo.influence(w["city"], "police", B) >= 0.35)

	# (1) gunfire -> Crime routes to police and escalates by block wealth.
	TOP.call("gunfire registers as a crime", r1["gunfire"]["crime_id"] == "crime_0")
	TOP.call("gunfire routes to police regardless of owner", r1["gunfire"]["routing"] == "violence_police")
	TOP.call("serious rich-district gunfire escalates a police response",
		r1["gunfire"]["escalation"] == "vehicle" or r1["gunfire"]["escalation"] == "precinct")
	TOP.call("the escalation composes real response units", r1["gunfire"]["units"].size() >= 1)
	# precinct is the stable, heavy response (4 units) on a wealthy HQ block.
	TOP.call("precinct-level escalation composes four units",
		(r1["gunfire"]["escalation"] == "precinct") == (r1["gunfire"]["units"].size() == 4))

	# (2) the same block's utilities are downstream of the hub -> a single cut cascades.
	TOP.call("the utility strike isolates the block hub", r1["power_cut"]["hub_outaged"])
	TOP.call("cameras on the block go dark from the cut", r1["power_cut"]["cameras_off"].size() > 0)
	TOP.call("a dark block has no recording evidence left for crime", r1["power_cut"]["evidence_recording"])

	# (3) a credible threat raises cop temperature -> disposition selects behaviour.
	TOP.call("a cop on the block registers the threat (temperature rose)", r1["awareness"]["temperature"] > 0.0)
	TOP.call("the cop's behaviour is an active response, not calm",
		r1["awareness"]["response"] != "calm" and r1["awareness"]["cop"] != "")

	# (6) comms fall through the utilities state: cell needs data, radio does not.
	TOP.call("cell comms drop when the block loses data", r1["comms"]["cell_ok"] == false)
	TOP.call("handheld radios stay up through the outage", r1["comms"]["radio_ok"] == true)

	# (4) unresolved crime presses official control (the public-order driver).
	TOP.call("crime pressure reads the unresolved severity on the block", r1["faction"]["crime_pressure"] == 3.0)

	# (5) the gunfire downs a target through the authoritative Combat model.
	TOP.call("combat resolves the exchange to a knock-out/kill/hit",
		r1["combat"].has("result") and (r1["combat"]["result"] == "ko" or r1["combat"]["result"] == "killed" or r1["combat"]["result"] == "hit"))

	# ========================================================================
	# HUD TIE-IN — M17's projection reflects the crisis (§17)
	# ========================================================================
	var downed_id = r1["combat"]["defender"]
	var hud = Integration.hud_snapshot(w, downed_id)
	TOP.call("the HUD status panel reflects the downed target (downed)", hud.get("downed") == true)
	TOP.call("the HUD status panel shows the target at 0 HP", hud.get("hp") == 0)
	# a fresh world driven by the same scripted fight reports the same casualty.
	var w_alt = Integration.build_world(777)
	var alt = Integration.crisis(w_alt, -1)
	var alt_hud = Integration.hud_snapshot(w_alt, alt["combat"]["defender"])
	TOP.call("HUD downed flag is stable across seeds for the same scripted fight",
		hud.get("downed") == alt_hud.get("downed"))

	# ========================================================================
	# CONTROL — no crime means no pressure, no escalation
	# ========================================================================
	var bare_c = Crime.create(w["city"], w["npc_state"])
	var bare_f = Faction.create(w["city"], w["npc_state"], w["aware"], bare_c)
	TOP.call("control: zero crime -> zero official-control pressure", Faction.crime_pressure(bare_f, B) == 0.0)
	var unrouted = Crime.create(w["city"], w["npc_state"])
	var r0 = Crime.route(unrouted, {"block_id": B, "kind": "theft", "severity": 1})
	TOP.call("control: nothing routed yet stays at the baseline officer tier", r0["escalation"] == "officer")

	# ========================================================================
	# INTEGRITY — no crash on sparse worlds
	# ========================================================================
	# crisis on a stripped empty-npc world returns a well-formed report with no cop
	# (graceful "" rather than a throw — a throw would abort the whole smoke run).
	var tiny = Integration.build_world(12345)
	tiny["npc_state"] = {"seed": 12345, "npcs": [], "ephemerals": []}
	var safe = Integration.crisis(tiny, -1)
	TOP.call("crisis does not crash on an empty-npc world",
		safe.has("block_id") and safe.has("gunfire") and safe["awareness"]["cop"] == "")

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
