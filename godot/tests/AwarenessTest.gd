# tests/AwarenessTest.gd — awareness, temperature, disposition + group coordination (M7).
# Covers §4.2 (temperature accumulate/decay, disposition x temp -> response,
# sense motive, outage-aware comms) and §4.3 (faction groups, 50% morale collapse,
# reinforcement recalc, police-only surrender, coordination alliances).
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
	var U = load("res://scripts/core/Utilities.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var A = load("res://scripts/core/Awareness.gd")

	var city = Topo.create(12345)
	# M5 identities first, then the M7 awareness layer on top.
	var s5 = N.create(city, 12345)
	var npc_state = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var st = A.create(city, npc_state)

	var CAUTIOUS := ["cover", "investigate", "help", "restrain"]
	var AGGRESSIVE := ["pursue", "confront", "rush", "ram", "flee"]

	# ========================================================================
	# DETERMINITY (§2.1): awareness is a stable, reproducible layer
	# ========================================================================
	var st2 = A.create(Topo.create(12345), npc_state)
	TOP.call("awareness layer deterministic (same seed)", JSON.stringify(st) == JSON.stringify(st2))
	var st3 = A.create(Topo.create(999), {"seed": 999, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]})
	TOP.call("awareness seed-sensitive (diff seed -> diff dispositions)",
		JSON.stringify(st) != JSON.stringify(st3))
	# independent sub-seed: awareness dispositions do not depend on M5 identity RNG order.
	var dep = true
	for n in st["npcs"]:
		if not n.has("disposition") or not n.has("temperature") or not n.has("morale"):
			dep = false
	TOP.call("every npc carries disposition/temperature/morale", dep)

	# ========================================================================
	# DISPOSITION (§4.2): stable, faction-anchored traits
	# ========================================================================
	var has_police := false
	var has_gang := false
	for n in st["npcs"]:
		var d = n["disposition"]
		for k in ["aggression", "courage", "fear", "loyalty"]:
			if d[k] < 0.0 or d[k] > 1.0:
				TOP.call("disposition component in [0,1]", false)
		if not ["aggression", "courage", "fear", "loyalty"].has(d["dominant"]):
			TOP.call("dominant is a real trait", false)
		if d["faction"] == "police":
			has_police = true
			if !(d["fear"] < 0.4 and d["loyalty"] > 0.6):
				TOP.call("police disposition anchored (low fear, high loyalty)", false)
		if str(d["faction"]).begins_with("gang"):
			has_gang = true
			if !(d["aggression"] > 0.6):
				TOP.call("gang dispositions anchored (high aggression)", false)
	TOP.call("police dispositions exist and are anchored", has_police)
	TOP.call("gang dispositions exist and are anchored", has_gang)

	# ========================================================================
	# TEMPERATURE CURVE (§4.2): accumulate (capped) + decay when safe
	# ========================================================================
	var n0 = st["npcs"][0]
	var id = n0["id"]
	A.add_threat(st, id, 0.4)
	A.add_threat(st, id, 0.4)
	TOP.call("threats accumulate", absf(A.temperature(st, id) - 0.8) < 1e-6)
	A.add_threat(st, id, 0.5)
	TOP.call("temperature capped at 1.0", absf(A.temperature(st, id) - 1.0) < 1e-6)
	A.decay_one(st, id, 1.0)
	TOP.call("safe time decays at 0.20/hr", absf(A.temperature(st, id) - 0.8) < 1e-6)
	# never below zero
	A.decay_one(st, id, 100.0)
	TOP.call("temperature floors at 0.0", A.temperature(st, id) == 0.0)
	# advance_time decays every npc identically
	A.add_threat(st, st["npcs"][1]["id"], 0.5)
	A.add_threat(st, st["npcs"][2]["id"], 0.3)
	var t_a = A.temperature(st, st["npcs"][1]["id"])
	var t_b = A.temperature(st, st["npcs"][2]["id"])
	A.advance_time(st, 1.0)
	TOP.call("advance_time applies the same decay rate",
		absf((t_a - A.temperature(st, st["npcs"][1]["id"])) - 0.2) < 1e-6 and
		absf((t_b - A.temperature(st, st["npcs"][2]["id"])) - 0.2) < 1e-6)

	# ========================================================================
	# RESPONSE: temperature band x disposition (§4.2)
	# ========================================================================
	# no threat -> calm regardless of alertness
	A.add_threat(st, st["npcs"][0]["id"], 1.0)
	TOP.call("no threat -> calm", A.response_for(st, st["npcs"][0]["id"], {"present": false}) == "calm")
	# low band -> cautious set
	A.decay_one(st, st["npcs"][0]["id"], 100.0)
	A.add_threat(st, st["npcs"][0]["id"], 0.2)  # 0.2 < 0.35
	var low = A.response_for(st, st["npcs"][0]["id"], {"present": true})
	TOP.call("low-temp response is in cautious band", CAUTIOUS.has(low))
	# high band -> aggressive set
	A.decay_one(st, st["npcs"][0]["id"], 100.0)
	A.add_threat(st, st["npcs"][0]["id"], 0.9)  # 0.9 >= 0.65
	var high = A.response_for(st, st["npcs"][0]["id"], {"present": true})
	TOP.call("high-temp response is in aggressive band", AGGRESSIVE.has(high))
	# disposition drives the SPECIFIC mode within a band
	var ctrl = st["npcs"][0]
	ctrl["temperature"] = 0.9
	ctrl["disposition"]["fear"] = 0.9
	ctrl["disposition"]["aggression"] = 0.1
	ctrl["disposition"]["courage"] = 0.1
	TOP.call("fear-dominant @high -> flee", A.response_for(st, ctrl["id"], {"present": true}) == "flee")
	ctrl["disposition"] = {"aggression": 0.9, "courage": 0.1, "fear": 0.1, "loyalty": 0.2}
	TOP.call("aggression-dominant @high, low courage -> ram", A.response_for(st, ctrl["id"], {"present": true}) == "ram")
	ctrl["temperature"] = 0.2
	ctrl["disposition"] = {"aggression": 0.1, "courage": 0.2, "fear": 0.9, "loyalty": 0.2}
	TOP.call("fear-dominant @low -> cover", A.response_for(st, ctrl["id"], {"present": true}) == "cover")
	ctrl["disposition"] = {"aggression": 0.1, "courage": 0.9, "fear": 0.2, "loyalty": 0.6}
	TOP.call("courage+loyalty @low -> help", A.response_for(st, ctrl["id"], {"present": true}) == "help")
	ctrl["disposition"] = {"aggression": 0.1, "courage": 0.6, "fear": 0.2, "loyalty": 0.2}
	TOP.call("disciplined @low -> restrain", A.response_for(st, ctrl["id"], {"present": true}) == "restrain")

	# ========================================================================
	# SENSE MOTIVE (§4.2): deterministic, skill-scaled confidence
	# ========================================================================
	var r0 = A.read_intent(st, st["npcs"][0]["id"], 0.0)
	var r1 = A.read_intent(st, st["npcs"][0]["id"], 1.0)
	TOP.call("sense motive is readable", r0["readable"] == true)
	var INTENTS := ["calm", "worried", "fearful", "hostile", "tense", "resolved", "watchful"]
	if INTENTS.has(r0["intent"]):
		stats["passed"] += 1
	else:
		stats["failed"] += 1
		stats["details"].append("FAIL: read_intent returned '" + str(r0["intent"]) + "'")
	TOP.call("higher Sense Motive -> higher confidence", r1["confidence"] > r0["confidence"])
	# deterministic
	TOP.call("sense motive deterministic", JSON.stringify(r0) == JSON.stringify(A.read_intent(st, st["npcs"][0]["id"], 0.0)))

	# ========================================================================
	# COMMS (§4.2): radio survives outage; cell needs data
	# ========================================================================
	var buildings = B.generate(city)
	var g = U.build(city, buildings["buildings"], buildings["connectors"], buildings["skywalks"])
	U.propagate(g)
	# healthy: cell works when utilities are up
	TOP.call("cell comms work when utilities healthy", A.can_communicate(st, st["npcs"][0]["id"], "cell", g) == true)
	# cut all feeds -> every hub loses power/data
	for fid in g["feed_ids"]:
		U.damage_comp(g, fid, 5)
	var victim = st["npcs"][0]
	TOP.call("cell comms fail after outage (no data)", A.can_communicate(st, victim["id"], "cell", g) == false)
	TOP.call("radio comms survive outage (infra-independent)", A.can_communicate(st, victim["id"], "radio", g) == true)

	# ========================================================================
	# GROUPS + MORALE (§4.3)
	# ========================================================================
	A.form_groups(st)
	TOP.call("form_groups creates groups", st["groups"].size() > 0)
	# largest group by roster
	var largest := ""
	var largest_n := 0
	for gid in st["groups"].keys():
		if st["groups"][gid]["members"].size() > largest_n:
			largest_n = st["groups"][gid]["members"].size()
			largest = gid
	TOP.call("found a group with >= 3 members", largest_n >= 3)
	if largest != "":
		TOP.call("effective == original at full strength",
			A.effective_force(st, largest) == _orig(st, largest))
		var before = _orig(st, largest)
		# simulate casualties: kill all but the first roster member
		var members = st["groups"][largest]["members"]
		for i in range(1, members.size()):
			_npc(st, members[i])["alive"] = false
		A.form_groups(st)
		TOP.call("effective drops after casualties", A.effective_force(st, largest) == 1)
		var m = A.morale_state(st, largest)
		TOP.call("morale collapses near/below 50%", m == "collapsing" or m == "rout")
		# reinforcement recalcs morale upward
		A.reinforce(st, largest, before)
		TOP.call("reinforcement raises effective force", A.effective_force(st, largest) >= before)
		var m2 = A.morale_state(st, largest)
		TOP.call("morale recovers after reinforcement", m2 == "steady")

	# ========================================================================
	# RETREAT / SURRENDER (§4.3): police only, never to players
	# ========================================================================
	# A disciplined (low-fear) 3-person group reduced to 1 survivor collapses
	# (ratio .33) without panicking -> a clean "collapsing" morale.
	st["npcs"] = [
		{"id": "p1", "alive": true, "disposition": {"aggression": 0.4, "courage": 0.7, "fear": 0.15, "loyalty": 0.9}, "temperature": 0.3},
		{"id": "p2", "alive": false, "disposition": {"aggression": 0.4, "courage": 0.7, "fear": 0.2, "loyalty": 0.9}, "temperature": 0.2},
		{"id": "p3", "alive": false, "disposition": {"aggression": 0.4, "courage": 0.7, "fear": 0.2, "loyalty": 0.9}, "temperature": 0.2},
	]
	st["groups"] = {"police_9": {"faction": "police", "block_id": 9, "members": ["p1", "p2", "p3"], "original": 3, "effective": 1}}
	TOP.call("collapsed group morale is collapsing (not rout)", A.morale_state(st, "police_9") == "collapsing")
	TOP.call("collapsing without police -> retreat", A.retreat_decision(st, "police_9", false) == "retreat")
	TOP.call("collapsing with police -> surrender", A.retreat_decision(st, "police_9", true) == "surrender")
	# healthy group holds, and never surrenders to players (no police nearby)
	st["groups"]["police_9"]["effective"] = 4
	TOP.call("at-strength group holds the line", A.retreat_decision(st, "police_9", false) == "hold")

	# ========================================================================
	# COORDINATION ALLIANCES (§4.3)
	# ========================================================================
	# synthetic same-block police + corp + gang groups to test alliance rules
	st["groups"] = {
		"police_5": {"faction": "police", "block_id": 5, "members": [], "original": 2, "effective": 2},
		"corp_5": {"faction": "corp", "block_id": 5, "members": [], "original": 2, "effective": 2},
		"gang_5": {"faction": "gang", "block_id": 5, "members": [], "original": 2, "effective": 2},
	}
	var allies_threat = A.coordination_allies(st, "corp", 5, true)
	TOP.call("police assist corporate under threat", allies_threat.has("police"))
	var allies_nothreat = A.coordination_allies(st, "corp", 5, false)
	TOP.call("police do NOT assist corporate without a request", not allies_nothreat.has("police"))
	var gang_allies = A.coordination_allies(st, "gang", 5, true)
	TOP.call("gang+corp align against shared threat", gang_allies.has("corp"))
	var gang_allies_nt = A.coordination_allies(st, "gang", 5, false)
	TOP.call("gang+corp do NOT align without shared threat", not gang_allies_nt.has("corp"))
	var self_always = A.coordination_allies(st, "police", 5, false)
	TOP.call("same faction always coordinates with itself", self_always.has("police"))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# --- tiny test helpers --------------------------------------------------------

static func _orig(st: Dictionary, gid: String) -> int:
	return st["groups"][gid]["original"]

static func _npc(st: Dictionary, id) -> Dictionary:
	return _npc_by_id(st)[str(id)]

static func _npc_by_id(st: Dictionary) -> Dictionary:
	var out := {}
	for n in st["npcs"]:
		out[str(n["id"])] = n
	return out
