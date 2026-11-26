# core/Crime.gd — crime evidence, alarm routing, response escalation (§8)
#
# The crime/police/faction layer. Builds on Awareness (threat->response), NPCs
# (faction/block membership) and Topology.influence (distance-attenuated faction
# presence). Deterministic: derives an independent "crime" sub-seed (§2.1) so
# registering crimes never reshuffles geography/npcs/combat. Pure functions over
# (city, block, crime) => byte-identical across processes.
#
#   var C = load("res://scripts/core/Crime.gd")
#   var st = C.create(city, npc_state)
#   C.register(st, {"kind":"theft","block_id":3,"severity":2,
#       "evidence":{"discovery":true}})   # -> "crime_0" ("" if no evidence)
#   var r = C.route(st, st["crimes_by_id"]["crime_0"])
#   # r = {factions, routing, escalation, owner}
extends RefCounted

# evidence types §8: a crime is actionable only with at least one of these
const _EVIDENCE := ["observation","discovery","identification","recording","report"]
# base severity per crime kind (§8: harm/murder scale, theft=fines, damage=fines)
const _SEVERITY := {
	"theft": 1, "vandalism": 1, "property_damage": 1, "accident": 1,
	"gunfire": 3, "murder": 3,
}
# violence kinds draw police regardless of owner/faction routing (§8)
const _VIOLENT := ["gunfire","murder","harm"]

# escalation tiers (§8): single officer -> pair -> police vehicle -> precinct.
# Precinct is stable world structure; patrol units are ephemeral.
const TIER_OFFICER := "officer"
const TIER_PAIR := "pair"
const TIER_VEHICLE := "vehicle"
const TIER_PRECINCT := "precinct"

# wealth above which a serious response escalates to a precinct (§8: response is
# wealth-sensitive — richer blocks buy faster/heavier police presence)
const WEALTH_PRECINCT := 0.70
# influence thresholds for faction control of a block
const INF_POLICE := 0.35
const INF_CORP := 0.40
const INF_GANG := 0.30

# --- entropy -----------------------------------------------------------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _topo() -> Object:
	return load("res://scripts/core/Topology.gd")

static func _derive(master: int, label: String) -> int:
	return _sb().derive(master, label)

# --- lifecycle ---------------------------------------------------------------

# Build crime context. Precincts are stable structure (one per police-hq block).
# `city` is retained so routing/influence stay pure functions of world state.
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	return {"seed": _derive(master, "crime"), "city": city,
		"crimes": [], "crimes_by_id": {}, "precincts": _precincts(city)}

static func _precincts(city: Dictionary) -> Array:
	var ps := []
	for b in city["blocks"]:
		if b.get("hq") == "police":
			ps.append({"id": "precinct_" + str(b["id"]), "block_id": b["id"]})
	if ps.is_empty():
		ps.append({"id": "precinct_0", "block_id": _first_police_block(city)})
	return ps

static func _first_police_block(city: Dictionary) -> int:
	for b in city["blocks"]:
		if _topo().influence(city, "police", b["id"]) >= INF_POLICE:
			return b["id"]
	return city["blocks"][0]["id"]

# --- crime records (§8: evidence first) --------------------------------------

# Register a crime. Returns the crime id, or "" if it has no actionable evidence
# (§8: crime evidence requires observation, discovery, identification, recordings
# or reporting). Mutates state.
static func register(state: Dictionary, crime: Dictionary) -> String:
	if not _has_evidence(crime.get("evidence")):
		return ""
	var id = "crime_" + str(state["crimes"].size())
	var sev = crime.get("severity", _SEVERITY.get(crime.get("kind", ""), 1))
	state["crimes"].append({"id": id, "kind": crime.get("kind", "theft"),
		"block_id": crime.get("block_id", 0), "severity": sev,
		"evidence": crime.get("evidence", {}).duplicate(true),
		"age": 0.0, "resolved": false})
	state["crimes_by_id"][id] = state["crimes"][-1]
	return id

static func _has_evidence(ev) -> bool:
	if ev == null:
		return false
	for k in _EVIDENCE:
		if ev.has(k) and ev[k]:
			return true
	return false

# Advance simulation time: age active crimes (response wanes as evidence cools).
static func advance_time(state: Dictionary, hours: float) -> int:
	var handled := 0
	for c in state["crimes"]:
		if c.get("resolved", false):
			continue
		c["age"] = c.get("age", 0.0) + hours
		handled += 1
	return handled

# --- faction presence (§8: influence attenuates with distance, may overlap) ---

static func influence(city: Dictionary, faction: String, bid) -> float:
	return _topo().influence(city, faction, bid)

# Gang factions are keyed "gang_0","gang_1",… (not "gang"), so gather the max
# gang influence across all gang factors (§8: gang-controlled premises).
static func _gang_influence(city: Dictionary, bid) -> float:
	var best := 0.0
	for f in city.get("factions", []):
		var fid = str(f.get("id", ""))
		if fid.begins_with("gang_") or str(f.get("kind", "")) == "gang":
			best = maxi(best, _topo().influence(city, fid, bid))
	return best

static func _police_present(city, bid) -> bool:
	return influence(city, "police", bid) >= INF_POLICE
static func _corp_present(city, bid) -> bool:
	return influence(city, "corp", bid) >= INF_CORP
static func _gang_holds(city, bid) -> bool:
	return _gang_influence(city, bid) >= INF_GANG
static func _is_hq(city, bid, kind: String) -> bool:
	for b in city["blocks"]:
		if b["id"] == bid and b.get("hq") == kind:
			return true
	return false

# --- alarm routing (§8) ------------------------------------------------------

# Route a crime to responding factions. §8:
#   gunfire/violence -> police (independent of owner/faction routing); gang block
#                       also pulls gang.
#   theft/armed/theft/damage/vandalism:
#       gang-controlled        -> gang (not routine police)
#       corporate / corp HQ    -> corp sec (+ police backup on severity>=2/HQ)
#       residential/civilian   -> police (+ owner routing)
#   tampering (hacked devices) -> owner routing (owner's own security; police if
#       wealthy enough to contract it).
static func route(state: Dictionary, crime: Dictionary) -> Dictionary:
	var city = state["city"]
	var bid = crime["block_id"]
	var kind = crime["kind"]
	var sev = crime["severity"]
	var facs := []
	var routing := "unreported"
	var owner := false
	var esc := TIER_OFFICER

	if kind in _VIOLENT:
		facs = ["police"]
		routing = "violence_police"
		if _gang_holds(city, bid):
			facs.append("gang")
			routing = "violence_gang_police"
		esc = _escalate(sev, _block_wealth(state, bid), _is_hq(city, bid, "police"))
		return {"factions": facs, "routing": routing, "owner": owner, "escalation": esc}

	if kind in ["theft", "armed_theft", "property_damage", "vandalism", "tampering"]:
		owner = true
		if _gang_holds(city, bid):
			return {"factions": ["gang"], "routing": "gang_own", "owner": true, "escalation": TIER_PAIR}
		if _corp_present(city, bid) or kind == "tampering":
			facs = ["corp"]
			if _is_hq(city, bid, "corp") or sev >= 2:
				facs.append("police")
			routing = "corp_sec"
			esc = _escalate(sev, _block_wealth(state, bid), _is_hq(city, bid, "corp"))
			return {"factions": facs, "routing": routing, "owner": owner, "escalation": esc}
		# residential / civilian
		facs = ["police"]
		routing = "residential_police"
		esc = _escalate(sev, _block_wealth(state, bid), _is_hq(city, bid, "police"))
		return {"factions": facs, "routing": routing, "owner": owner, "escalation": esc}

	return {"factions": facs, "routing": routing, "owner": owner, "escalation": esc}

static func _block_wealth(state: Dictionary, bid) -> float:
	for b in state["city"]["blocks"]:
		if b["id"] == bid:
			return b.get("wealth", 0.5)
	return 0.5

# --- escalation ladder (§8) --------------------------------------------------

# officer (sev<=1, low wealth) -> pair (sev>=2) -> vehicle (sev>=3) -> precinct
# (sev>=3 AND wealthy block). Precinct is stable structure, not ephemeral patrol.
static func _escalate(sev: int, wealth: float, has_hq: bool) -> String:
	if sev >= 3 and (wealth >= WEALTH_PRECINCT or has_hq):
		return TIER_PRECINCT
	if sev >= 3:
		return TIER_VEHICLE
	if sev >= 2:
		return TIER_PAIR
	return TIER_OFFICER

# --- response composition (§8) ------------------------------------------------

# Compose ephemeral response units for a routed crime. Precinct responses resolve
# to the stable precinct structure; patrol tiers to ephemeral units with a count.
static func respond(state: Dictionary, route_result: Dictionary) -> Dictionary:
	var facs = route_result.get("factions", [])
	var tier = route_result.get("escalation", TIER_OFFICER)
	var units := []
	var precinct = null
	for fac in facs:
		for u in _units_for(fac, tier):
			units.append(u)
		if fac == "police" and tier == TIER_PRECINCT:
			precinct = _precinct_for(state, state["city"])
	return {"units": units, "precinct": precinct, "tier": tier}

static func _units_for(fac: String, tier: String) -> Array:
	var out := []
	var n := 1
	if tier == TIER_PAIR:
		n = 2
	elif tier == TIER_VEHICLE:
		n = 2
	elif tier == TIER_PRECINCT:
		n = 4
	if fac == "gang":
		n = maxi(n, 2)
	for i in n:
		if fac == "police":
			if tier == TIER_VEHICLE:
				out.append({"id": "cop_" + str(i), "faction": "police", "kind": "patrol_car"})
			elif tier == TIER_PRECINCT:
				out.append({"id": "cop_" + str(i), "faction": "police", "kind": "precinct_officer"})
			else:
				out.append({"id": "cop_" + str(i), "faction": "police", "kind": "constable"})
		elif fac == "corp":
			out.append({"id": "csec_" + str(i), "faction": "corp", "kind": "corporate_security"})
		elif fac == "gang":
			out.append({"id": "gang_" + str(i), "faction": "gang", "kind": "gang_member"})
	return out

static func _precinct_for(state: Dictionary, city: Dictionary) -> Dictionary:
	# nearest stable police precinct — prefer one sitting on a police-hq block
	for p in state["precincts"]:
		if city["blocks"][p["block_id"]].get("hq") == "police":
			return p
	return state["precincts"][0] if not state["precincts"].is_empty() else null
