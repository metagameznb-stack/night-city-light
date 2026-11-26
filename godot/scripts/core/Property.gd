# core/Property.gd — §10 property, security and upkeep (M13).
#
# Ownership and security levels persist at business, apartment and vehicle scale;
# purchased hardware protects compatible entries; the security ladder grows from a
# mechanical lock through protected windows to electronic devices and guards.
# District wealth, crime pressure and fear drive installations while recurring
# costs / debt restrain the upgrade pace. An owner transition does NOT automatically
# wipe commercial (business) grievance history.
#
# The PLAYER ECONOMY of ownership — acquiring/selling/renting, deeds/occupancy,
# upkeep *rates*, storage, furnishing, evictions and property taxation — is NOT
# YET DESIGNED (§10) and is deferred to M19. This module exposes the persistence +
# security model and the upgrade-pacing lever with PROVISIONAL (P1) cost numbers so
# the economy layer can plug in later.
#
# Deterministic and pure (§2.1, §13): a plain function of (city, npc_state). No
# RNG, no mutation of shared world state beyond building the registry — byte-identical
# across processes. The property sub-seed is independent so a property crash never
# reshuffles geography/NPCs/economy (§2.1).
#
#   var P = load("res://scripts/core/Property.gd")
#   var ph = P.create(city, npc_state)                 # property registry
#   P.describe(ph, "biz_0")                            # {owner, security_level, ...}
#   P.plan_for_block(city, bid)                        # tiers a block's drivers install
#   P.install_hardware(p, "electronic", "door")        # economy-layer upgrade (debt-gated)
#   P.transfer_ownership(p, "corp")                    # owner change keeps grievance
#
# Conventions: static funcs on the load()-ed resource; `=` for load()-ed results;
# ternary `a if cond else b`; Variant for "no such property". PROVISIONAL/P1 tuning
# (costs, upkeep, ceiling) is marked so the M19 economy can re-tune without touching rules.

extends RefCounted

const _PROP_SEED := "property"

# security ladder, escalating tier rank (higher rank = stronger AND pricier).
const TIERS := ["mechanical", "protected_windows", "electronic", "guard"]
const TIER_RANK := {"mechanical": 1, "protected_windows": 2, "electronic": 3, "guard": 4}

# --- PROVISIONAL (P1) numbers — exact rates deferred to the M19 economy --------
# install cost (one-time) and daily upkeep (recurring) per tier.
const INSTALL_COST := {"mechanical": 100.0, "protected_windows": 300.0, "electronic": 800.0, "guard": 2500.0}
const UPKEEP_DAILY := {"mechanical": 5.0, "protected_windows": 10.0, "electronic": 40.0, "guard": 500.0}
# once cumulative upkeep debt reaches this, upgrades are restrained (debt pace).
const DEBT_CEILING := 500.0

# =============================================================================
# SECURITY MODEL
# =============================================================================

# which entry type each hardware protects:
#   mechanical         -> door        (a lock on the door)
#   protected_windows  -> window      (reinforced / armoured glass)
#   electronic         -> door + window (alarm / access control guards both)
#   guard              -> property     (a person protects the whole premise)
static func _entry_types(tier: String) -> Dictionary:
	var d: Dictionary = {}
	if tier == "mechanical":
		d["door"] = true
	elif tier == "protected_windows":
		d["window"] = true
	elif tier == "electronic":
		d["door"] = true
		d["window"] = true
	elif tier == "guard":
		d["property"] = true
	return d

# a tier is compatible with an entry_type unless the entry is guarded premise-wide.
static func _entry_compatible(tier: String, entry_type: String) -> bool:
	if tier == "guard":
		return true   # a guard protects every entry of the premise
	return _entry_types(tier).has(entry_type)

# highest tier rank installed on this property (0 == unsecured).
static func security_level(p: Dictionary) -> int:
	var best := 0
	for t in TIERS:
		if bool(p.get("tiers", {}).get(t, false)):
			best = maxi(best, TIER_RANK[t])
	return best

# protection level for a specific entry type (highest tier that can protect it).
static func protection(p: Dictionary, entry_type: String) -> int:
	var best := 0
	for t in TIERS:
		if bool(p.get("tiers", {}).get(t, false)) and _entry_compatible(t, entry_type):
			best = maxi(best, TIER_RANK[t])
	return best

# =============================================================================
# LIFECYCLE
# =============================================================================

# Build the property registry from the world state: every business (business
# scale), every residential bedroom (apartment scale) and every vehicle
# (vehicle scale). Ownership + security persist; drivers are read from `city`.
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = int(city["meta"]["seed"])
	var v: Dictionary = {
		"seed": _derive(master, _PROP_SEED),
		"city": city,
		"properties": {},
	}
	var buildings: Array = []
	if city.has("buildings"):
		buildings = city["buildings"]
	# business scale (ownership + grievance already tracked in npc_state businesses)
	for biz in _biz_list(npc_state):
		var id = str(biz.get("id"))
		v["properties"][id] = _biz_record(npc_state, biz, city)
	# apartment scale (one per bedroom, only where buildings enumerate them)
	_add_apartments(v, city, buildings)
	# vehicle scale (owner + armour already in the Vehicles registry)
	_add_vehicles(v, npc_state, city)
	# default install plan per block (the security ladder from district drivers)
	_plan_all(v, city)
	return v

static func get_property(v: Dictionary, id) -> Variant:
	return v["properties"].get(str(id))

static func has_property(v: Dictionary, id) -> bool:
	return v["properties"].has(str(id))

static func _biz_list(npc_state: Dictionary) -> Array:
	var out: Array = []
	if npc_state.has("businesses"):
		for biz in npc_state["businesses"]:
			if biz is Dictionary:
				out.append(biz)
	return out

# business record: owner = the business's ownership faction; grievance/suspicion
# are read straight off the live business dict so they stay in sync with §7.2.
static func _biz_record(npc_state: Dictionary, biz: Dictionary, city: Dictionary) -> Dictionary:
	var bid = int(biz.get("block_id", 0))
	var id = str(biz.get("id"))
	var owner = str(biz.get("owner", biz.get("ownership", "world")))
	var g = float(biz.get("grievance", 0.0))
	var s = float(biz.get("suspicion", 0.0))
	var p = _new_prop(id, "business", id, bid, owner, g, s, 0.0)
	_plan_property(p, city)
	return p

static func _add_apartments(v: Dictionary, city: Dictionary, buildings: Array) -> void:
	var counter := 0
	for bld in buildings:
		if bld == null:
			continue
		var zone = str(bld.get("zoning", ""))
		var bid = int(bld.get("block_id", 0))
		var owner = _apartment_owner(zone, city, bid)
		for fl in bld.get("floors", []):
			for r in fl.get("rooms", []):
				if str(r.get("type")) != "bedroom":
					continue
				var id = "unit_" + str(bid) + "_" + str(counter)
				counter += 1
				# residential premises rely on doors + windows; the plan below
				# tiers them by block wealth (guards are estate-scale, rare).
				var p = _new_prop(id, "apartment", id, bid, owner, 0.0, 0.0, 0.0)
				v["properties"][id] = p
				_plan_property(p, city)

static func _apartment_owner(zone: String, city: Dictionary, bid: int) -> String:
	if zone == "corporate":
		return "corp"
	if zone == "residential":
		if _block_is_gang(city, bid):
			return "gang"
		return "civilian"
	return "unowned"

static func _add_vehicles(v: Dictionary, npc_state: Dictionary, city: Dictionary) -> void:
	for vh in npc_state.get("vehicles", []):
		if vh == null:
			continue
		var bid = int(vh.get("block_id", 0))
		var arm = bool(vh.get("window_left_armoured", false) or vh.get("window_right_armoured", false))
		var id = "veh_" + str(vh.get("id"))
		var p = _new_prop(id, "vehicle", str(vh.get("id")), bid, str(vh.get("owner", "world")),
			float(vh.get("grievance", 0.0)), 0.0, 0.0)
		# vehicles carry a mechanical lock plus protected windows when armoured (§9.1)
		p["tiers"]["mechanical"] = true
		if arm:
			p["tiers"]["protected_windows"] = true
		_recalc_upkeep(p)
		v["properties"][id] = p

# =============================================================================
# INSTALL PLANS — the ladder, driven by district factors, paced by debt
# =============================================================================

# what tier list the district drivers + debt budget would install for a block
# (mechanical first, then higher tiers only while cumulative cost fits the budget).
# Pure function of (city, bid) so it is byte-identical across processes (§2.1).
static func plan_for_block(city: Dictionary, bid: int) -> Array:
	var d = _block_drivers(city, bid)
	var max_rank = _tier_rank_for(d["score"])
	# corporate premises run at least electronic security regardless of base wealth (§10)
	if d["zone"] == "corporate":
		max_rank = maxi(max_rank, TIER_RANK["electronic"])
	var cap = _debt_cap(city, bid)
	var installed: Array = []
	var cum := 0.0
	for t in TIERS:
		if TIER_RANK[t] > max_rank:
			break
		var cost = INSTALL_COST[t]
		if t == "mechanical" or cum + cost <= max(cap, cost):
			installed.append(t)
			cum += cost
		else:
			break   # debt restrains the pace — stop climbing the ladder
	return installed

static func _plan_all(v: Dictionary, city: Dictionary) -> void:
	for id in v["properties"]:
		_plan_property(v["properties"][id], city)

static func _plan_property(p: Dictionary, city: Dictionary) -> void:
	if p.get("kind") == "vehicle":
		return   # vehicles tiered in _add_vehicles (armour -> protected_windows)
	var tiers = plan_for_block(city, int(p.get("block_id", 0)))
	for t in tiers:
		_install_tier(p, t)
	_recalc_upkeep(p)

static func _install_tier(p: Dictionary, tier: String) -> void:
	p["tiers"][tier] = true
	var first := ""
	for k in _entry_types(tier):
		first = str(k)
		break
	p["hardware"].append({"tier": tier, "entry": first})

static func _tier_rank_for(score: float) -> int:
	if score >= 0.75:
		return TIER_RANK["guard"]
	if score >= 0.55:
		return TIER_RANK["electronic"]
	if score >= 0.30:
		return TIER_RANK["protected_windows"]
	return TIER_RANK["mechanical"]

# --- drivers + budget --------------------------------------------------------

static func _block_drivers(city: Dictionary, bid: int) -> Dictionary:
	var Topo = load("res://scripts/core/Topology.gd")
	var crime = _gang_pressure(city, bid)
	var wealth = float(Topo.wealth(city, bid))
	var fear = clampf(crime * (0.6 + 0.4 * wealth), 0.0, 1.0)
	# corporate premises run the highest security regardless of base drivers
	var bump = 0.20 if Topo.zone(city, bid) == "corporate" else 0.0
	var score = clampf(wealth * 0.6 + crime * 0.25 + fear * 0.15 + bump, 0.0, 1.0)
	return {"wealth": wealth, "crime": crime, "fear": fear, "score": score, "zone": Topo.zone(city, bid)}

# district crime pressure = the strongest gang influence over the block. Gang
# factions are gang_0..gang_N (a bare "gang" query returns 0), so iterate ids.
static func _gang_pressure(city: Dictionary, bid: int) -> float:
	var C = load("res://scripts/core/Crime.gd")
	var best := 0.0
	for i in range(6):
		best = maxf(best, C.influence(city, "gang_" + str(i), bid))
	return clampf(best, 0.0, 1.0)

static func _block_is_gang(city: Dictionary, bid: int) -> bool:
	return _gang_pressure(city, bid) >= 0.4

# the owner's debt budget scales with block wealth (richer owners carry more).
static func _debt_cap(city: Dictionary, bid: int) -> float:
	var Topo = load("res://scripts/core/Topology.gd")
	return 1000.0 + 8000.0 * float(Topo.wealth(city, bid))

# =============================================================================
# UPGRADE / DEUPGRADE / UPKEEP — the economy layer plugs upgrades in here (M19)
# =============================================================================

# buy a piece of hardware for this property (economy-layer upgrade). Gated by the
# debt ceiling: a property deep in upkeep debt cannot upgrade (§10).
static func install_hardware(p: Dictionary, tier: String, entry_type: String) -> Dictionary:
	if not TIERS.has(tier):
		return {"error": "unknown_tier"}
	if not _entry_compatible(tier, entry_type):
		return {"error": "incompatible_entry"}
	if bool(p.get("tiers", {}).get(tier, false)):
		return {"already": true}
	if p.get("debt", 0.0) >= DEBT_CEILING:
		return {"restrained": true, "reason": "debt ceiling reached"}
	_install_tier(p, tier)
	_recalc_upkeep(p)
	return {"installed": tier, "entry": entry_type, "upkeep": p["upkeep"], "debt": p["debt"]}

static func _recalc_upkeep(p: Dictionary) -> void:
	var up := 0.0
	for t in TIERS:
		if bool(p.get("tiers", {}).get(t, false)):
			up += UPKEEP_DAILY[t]
	p["upkeep"] = up

# recurring upkeep accrues into debt (§10: recurring costs restrain pace).
static func accrue_upkeep(p: Dictionary, days: int) -> Dictionary:
	var d = float(days)
	var add = p["upkeep"] * d
	p["debt"] = p["debt"] + add
	_recalc_upkeep(p)
	return {"added": add, "debt": p["debt"], "upkeep": p["upkeep"]}

static func over_debt_ceiling(p: Dictionary) -> bool:
	# matches install_hardware's restraint gate: at or above the ceiling, no upgrades
	return p.get("debt", 0.0) >= DEBT_CEILING

# =============================================================================
# OWNER TRANSITION — grievance survives (§10)
# =============================================================================

# change the owner. Owner transition does NOT automatically wipe commercial
# (business) grievance history or suspicion; only an explicit pay (§7.2) clears
# them, so they carry to the new owner.
static func transfer_ownership(p: Dictionary, new_owner: String) -> Dictionary:
	var old = p.get("owner", "")
	p["owner"] = str(new_owner)
	return {"old_owner": old, "new_owner": p["owner"],
			"grievance": p.get("grievance", 0.0), "suspicion": p.get("suspicion", 0.0)}

# re-read live commercial grievance/suspicion from the business dict (§7.2) so the
# registry reflects the same account tracked in npc_state businesses.
static func refresh_business_grievance(p: Dictionary, npc_state: Dictionary, biz_id) -> void:
	for biz in _biz_list(npc_state):
		if str(biz.get("id")) == str(biz_id):
			p["grievance"] = float(biz.get("grievance", 0.0))
			p["suspicion"] = float(biz.get("suspicion", 0.0))
			return

# =============================================================================
# VIEW
# =============================================================================

# a compact, LLM/LLM-feed-friendly summary of a property.
static func describe(v: Dictionary, id) -> Variant:
	var p = v["properties"].get(str(id))
	if p == null:
		return null
	return {
		"id": p.get("id"),
		"kind": p.get("kind"),
		"owner": p.get("owner"),
		"block_id": p.get("block_id"),
		"security_level": security_level(p),
		"protection_door": protection(p, "door"),
		"protection_window": protection(p, "window"),
		"tiers": _tier_list(p),
		"upkeep": p.get("upkeep", 0.0),
		"debt": p.get("debt", 0.0),
	}

static func _tier_list(p: Dictionary) -> Array:
	var out: Array = []
	for t in TIERS:
		if p.get("tiers", {}).has(t) and p["tiers"][t]:
			out.append(t)
	return out

# =============================================================================
# INTERNALS
# =============================================================================

static func _new_prop(id, kind, ref, bid, owner, grievance, suspicion, debt) -> Dictionary:
	var tiers: Dictionary = {"mechanical": false, "protected_windows": false, "electronic": false, "guard": false}
	return {
		"id": str(id),
		"kind": kind,
		"ref": str(ref),
		"block_id": int(bid),
		"owner": str(owner),
		"tiers": tiers,
		"hardware": [],
		"grievance": float(grievance),
		"suspicion": float(suspicion),
		"upkeep": 0.0,
		"debt": float(debt),
	}

static func _derive(master: int, label: String) -> int:
	var SB = load("res://scripts/core/SeedBank.gd")
	return SB.derive(master, label)
