# core/Awareness.gd — alertness, disposition, comms + group coordination (M7).
# Implements §4.2 (temperature vs disposition, sense motive, comms) and §4.3
# (combat groups, morale, coordination) on top of the M5 NPC identities.
#
# Deterministic and authoritative. §2.1 requires an INDEPENDENT derived sub-seed
# for the awareness subsystem so generating dispositions never reshuffles the
# identities/schedules produced by the "npcs" seed. Temperature, morale and
# group membership are mutable simulation state; dispositions are stable traits.
#
#   var A = load("res://scripts/core/Awareness.gd")
#   var st = A.create(city, npc_state)          # attaches disposition/temp/morale
#   A.add_threat(st, npc_id, 0.4)               # credible threat raises alertness
#   A.advance_time(st, 2.0)                      # safe time decays alertness
#   A.response_for(st, npc_id, {present:true})   # disposition x temp -> behaviour
#   A.form_groups(st); A.morale_state(st, gid)   # §4.3 force/morale
#   A.can_communicate(st, npc_id, "cell", util_graph)   # §4.2 outage-aware comms
#
# Conventions baked from the codebase: static funcs on the load()-ed resource;
# `=` (not `:=`) for load()-ed/call results and `Dictionary.keys()`; ternary is
# `a if cond else b`; Variant return for accessors that may signal "no result".

extends RefCounted

# Temperature bands (§4.2). Below LOW -> cautious band; at/above HIGH -> aggressive band.
const TEMP_LOW := 0.35
const TEMP_HIGH := 0.65
# Safe-time decay of alertness, per in-game hour.
const DECAY_PER_HOUR := 0.20
# Morale thresholds (§4.3): collapse near/below 50% of original force.
const MORALE_SHAKEN := 0.75
const MORALE_COLLAPSE := 0.50

# --- lifecycle ----------------------------------------------------------------

# Establish the awareness layer. Attaches `disposition`, `temperature`, `morale`
# to every npc (role + ephemeral) in npc_state, and returns a simulation-state
# Dictionary holding derived caches. Mutates npc_state in place (authoritative).
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var aseed = _derive(master, "awareness")
	var npcs: Array = []
	for k in ["npcs", "ephemerals"]:
		if npc_state.has(k):
			for n in npc_state[k]:
				npcs.append(n)
	var st := {"city": city, "npc_state": npc_state, "npcs": npcs, "seed": aseed,
			"groups": {}, "groups_by_npc": {}}
	for n in npcs:
		_attach_traits(st, n)
	return st

static func _derive(master: int, label: String) -> int:
	var SB = load("res://scripts/core/SeedBank.gd")
	return SB.derive(master, label)

static func _npc_by_id(st: Dictionary) -> Dictionary:
	var out := {}
	for n in st["npcs"]:
		out[str(n["id"])] = n
	return out

static func _fac(npc: Dictionary) -> String:
	# factions are mixed-case across M5 ("Civilian" vs "civilian"); normalise.
	return str(npc.get("faction", "")).to_lower()

static func _attach_traits(st: Dictionary, n: Dictionary) -> void:
	var d = _disposition_for(st, n)
	n["disposition"] = d
	n["temperature"] = 0.0
	n["morale"] = 1.0
	n["dominant"] = d["dominant"]

static func _disposition_for(st: Dictionary, n: Dictionary) -> Dictionary:
	var R = load("res://scripts/core/RNG.gd")
	var s = R.new_state(_derive(st["seed"], "disp_" + str(n["id"])))
	var fac = _fac(n)
	# Faction-anchored baselines (§4.2), then deterministic per-NPC noise.
	var agg := 0.20
	var cou := 0.40
	var fea := 0.30
	var pay := 0.40
	match fac:
		"police":
			agg = 0.40; cou = 0.70; fea = 0.20; pay = 0.85
		"corp":
			agg = 0.45; cou = 0.55; fea = 0.25; pay = 0.75
		_:
			if fac.begins_with("gang"):
				agg = 0.75; cou = 0.50; fea = 0.40; pay = 0.60
			else: # civilians
				agg = 0.20; cou = 0.30; fea = 0.45; pay = 0.35
	var aggression := clampf(agg + (R.rand_float(s) - 0.5) * 0.30, 0.0, 1.0)
	var courage := clampf(cou + (R.rand_float(s) - 0.5) * 0.30, 0.0, 1.0)
	var fear := clampf(fea + (R.rand_float(s) - 0.5) * 0.30, 0.0, 1.0)
	var loyalty := clampf(pay + (R.rand_float(s) - 0.5) * 0.30, 0.0, 1.0)
	var dominant = _dominant(aggression, courage, fear, loyalty)
	return {"aggression": aggression, "courage": courage, "fear": fear,
			"loyalty": loyalty, "faction": fac, "dominant": dominant}

static func _dominant(agg: float, cou: float, fea: float, pay: float) -> String:
	var best := "fear"
	var bv := fea
	if agg > bv:
		best = "aggression"; bv = agg
	if cou > bv:
		best = "courage"; bv = cou
	if pay > bv:
		best = "loyalty"; bv = pay
	return best

# --- temperature (§4.2) -------------------------------------------------------

static func temperature(st: Dictionary, npc_id) -> float:
	var n = _npc_by_id(st)[str(npc_id)]
	return n["temperature"] if n != null else -1.0

# Credible threats accumulate; alertness is capped at 1.0 (§4.2).
static func add_threat(st: Dictionary, npc_id, magnitude: float) -> float:
	var n = _npc_by_id(st)[str(npc_id)]
	n["temperature"] = clampf(n["temperature"] + magnitude, 0.0, 1.0)
	return n["temperature"]

# Safe time decays alertness toward 0 at DECAY_PER_HOUR per hour (§4.2).
static func advance_time(st: Dictionary, delta_hours: float) -> void:
	for n in st["npcs"]:
		decay_one(st, n["id"], delta_hours)

static func decay_one(st: Dictionary, npc_id, delta_hours: float) -> float:
	var n = _npc_by_id(st)[str(npc_id)]
	n["temperature"] = clampf(n["temperature"] - DECAY_PER_HOUR * delta_hours, 0.0, 1.0)
	return n["temperature"]

# --- response + sense motive (§4.2) -------------------------------------------

# Choose behaviour from temperature band x dominant disposition.
#   no threat        -> "calm"
#   low  temp        -> cautious: cover / investigate / help / restrain
#   high temp        -> aggressive: pursue / confront / rush / ram / flee
static func response_for(st: Dictionary, npc_id, threat: Dictionary) -> String:
	var n = _npc_by_id(st)[str(npc_id)]
	if n == null:
		return "calm"
	var d = n["disposition"]
	var t = n["temperature"]
	if not threat.get("present", false):
		return "calm"
	if t < TEMP_LOW:
		return _cautious(d)
	if t >= TEMP_HIGH:
		return _aggressive(d)
	return _midband(d)

static func _cautious(d: Dictionary) -> String:
	if d["fear"] >= d["aggression"] and d["fear"] >= d["courage"]:
		return "cover"
	if d["courage"] >= 0.6 and d["loyalty"] >= 0.5:
		return "help"
	if d["aggression"] < 0.35 and d["courage"] >= 0.55:
		return "restrain" # disciplined de-escalation (e.g. police)
	return "investigate" # measured investigation

static func _aggressive(d: Dictionary) -> String:
	if d["fear"] > d["courage"] and d["fear"] >= d["aggression"]:
		return "flee"
	if d["aggression"] >= d["courage"]:
		if d["courage"] < 0.45:
			return "ram" # reckless aggression
		return "confront"
	if d["courage"] >= 0.6:
		return "pursue"
	return "rush" # risk-taking

static func _midband(d: Dictionary) -> String:
	if d["aggression"] >= d["courage"]:
		return "confront"
	if d["fear"] >= 0.55:
		return "investigate"
	return "help"

# Sense Motive (§4.2): read temperament/likely intent. skill in [0,1] raises
# confidence but never fabricates — the underlying intent is deterministic.
static func read_intent(st: Dictionary, npc_id, skill: float = 0.0) -> Dictionary:
	var n = _npc_by_id(st)[str(npc_id)]
	if n == null:
		return {"intent": "", "confidence": 0.0, "readable": false}
	var d = n["disposition"]
	var t = n["temperature"]
	var intent := "calm"
	if d["fear"] >= d["aggression"] and d["fear"] >= d["courage"]:
		intent = "fearful"
	elif d["aggression"] >= d["courage"]:
		intent = "hostile" if t >= TEMP_HIGH else "tense"
	elif d["courage"] >= 0.6 or d["loyalty"] >= 0.6:
		intent = "resolved"
	else:
		intent = "watchful"
	var confidence := clampf(0.5 + 0.4 * skill + (1.0 - t) * 0.1, 0.0, 1.0)
	return {"intent": intent, "confidence": confidence, "readable": true}

# --- comms (§4.2) -------------------------------------------------------------

# Information exchange needs plausible comms. Handheld radios are independent of
# infrastructure and survive outages; cell/data comms need the block's utility
# hub currently supplying data (M4 graph). via: "radio" | "cell".
static func can_communicate(st: Dictionary, npc_id, via: String, graph) -> bool:
	if via == "radio":
		return true
	var n = _npc_by_id(st)[str(npc_id)]
	if n == null or graph == null:
		return true
	var bid = n.get("block_id", 0)
	var hub = "hub_" + str(bid)
	var Utilities = load("res://scripts/core/Utilities.gd")
	var supplied = Utilities.supplied(graph, hub)
	return _has(supplied, "data")

static func _has(arr, v) -> bool:
	for x in arr:
		if x == v:
			return true
	return false

# --- combat groups + morale (§4.3) --------------------------------------------

# Groups form per (faction, block) — the coordination scope of §4.3. Civic
# (civilian/null) NPCs still group (for flee/panic spread) but not for combat.
static func form_groups(st: Dictionary) -> Dictionary:
	var by_id = _npc_by_id(st)
	var groups := {}
	for n in st["npcs"]:
		var fac = _fac(n)
		var bid = n.get("block_id", 0)
		var gid = fac + "_" + str(bid)
		if not groups.has(gid):
			groups[gid] = {"id": gid, "faction": fac, "block_id": bid,
					"members": [], "original": 0, "effective": 0}
		groups[gid]["members"].append(n["id"])
	for gid in groups.keys():
		var g = groups[gid]
		var alive := 0
		for mid in g["members"]:
			var m = _npc_by_id(st)[str(mid)]
			if m != null and m.get("alive", true):
				alive += 1
		g["effective"] = alive
		g["original"] = maxi(g["original"], g["members"].size())
		st["groups_by_npc"][str(g["block_id"]) + "_" + str(g["faction"])] = gid
	st["groups"] = groups
	return groups

static func group_of(st: Dictionary, npc_id) -> Dictionary:
	var n = _npc_by_id(st)[str(npc_id)]
	if n == null:
		return {}
	var fac = _fac(n)
	var bid = n.get("block_id", 0)
	return st["groups"].get(fac + "_" + str(bid), {})

static func effective_force(st: Dictionary, gid: String) -> int:
	return st["groups"][gid]["effective"]

# Recompute morale after casualties/reinforcement. §4.3: collapses near/below
# 50% of original force; reinforcement recalculates on the new strength.
static func morale_state(st: Dictionary, gid: String) -> String:
	var g = st["groups"][gid]
	if g == null or g["original"] == 0:
		return "none"
	var ratio = float(g["effective"]) / float(g["original"])
	if ratio >= MORALE_COLLAPSE:
		return "shaken" if ratio < MORALE_SHAKEN else "steady"
	# below 50%: collapsing; becomes rout if panic-prone or already hot.
	var panicky := false
	for mid in g["members"]:
		var n = _npc_by_id(st)[str(mid)]
		if n == null or not n.get("alive", true):
			continue
		if n["disposition"]["fear"] >= 0.55 or n["temperature"] >= TEMP_HIGH:
			panicky = true
			break
	return "rout" if panicky else "collapsing"

static func reinforce(st: Dictionary, gid: String, count: int) -> int:
	var g = st["groups"][gid]
	if g == null:
		return 0
	# Reinforcement raises effective strength; original tracks peak strength so
	# morale is recalculated against the boosted baseline.
	g["effective"] = g["effective"] + count
	g["original"] = maxi(g["original"], g["effective"])
	return g["effective"]

# Retreat/flee/surrender. §4.3: NPCs retreat, flee or surrender to POLICE only —
# never to player characters. Surrender requires police nearby; fleeing never does.
static func retreat_decision(st: Dictionary, gid: String, police_nearby: bool) -> String:
	var g = st["groups"][gid]
	if g == null:
		return "hold"
	var ratio = float(g["effective"]) / float(g["original"]) if g["original"] > 0 else 1.0
	var m = morale_state(st, gid)
	if ratio < 0.30 or m == "rout":
		return "flee" # break contact entirely
	if m == "collapsing":
		return "surrender" if police_nearby else "retreat"
	if ratio < MORALE_COLLAPSE:
		return "surrender" if police_nearby else "retreat"
	return "hold"

# --- coordination alliances (§4.3) --------------------------------------------

# Which faction ids will coordinate with (faction, block) this tick. §4.3:
#   - same faction always
#   - police assist corporate security when it is under threat (a "request")
#   - gang + corp align only against a shared threat (interests permit)
static func coordination_allies(st: Dictionary, faction: String, block_id, threat_present: bool) -> Array:
	var fac = _fac({"faction": faction})
	var allies: Array = [fac]
	for gid in st["groups"].keys():
		var g = st["groups"][gid]
		var gf = _fac(g)
		if gf == fac or g["block_id"] != block_id:
			continue
		# police <-> corporate assistance (corporate request under threat)
		if (gf == "police" and fac == "corp" and threat_present):
			allies.append(gf)
		elif (gf == "corp" and fac == "gang" and threat_present):
			allies.append(gf)
		elif (fac == "police" and gf == "corp"):
			allies.append(gf)
	return allies
