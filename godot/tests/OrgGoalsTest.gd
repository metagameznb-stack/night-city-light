# tests/OrgGoalsTest.gd — M15 addendum: quest-giver assignment + goal derivation.
#
# One giver per (block, goal-archetype) on a modified percentile; goals appropriate
# to the archetype, coloured by temperature, bounded by block wealth. Four archetypes:
# org (police/corp/gang, goal via HQ), vendor (get rich / franchise), fixer (money +
# best), civilian (comfort/safety). Pure functions => byte-identical across processes.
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
	var A = load("res://scripts/core/Awareness.gd")
	var OG = load("res://scripts/core/OrgGoals.gd")
	var Cc = load("res://scripts/core/ContextCompactor.gd")
	var L = load("res://scripts/core/NarrativeLLM.gd")

	# --- valid archetypes and their goal vocab ---------------------------------
	var EXPECT := {
		"police": ["maintain_order", "protect_civilians"],
		"corp": ["make_money", "gain_influence"],
		"gang_0": ["make_money", "weaken_corps", "resist_police"],
		"gang_1": ["make_money", "weaken_corps", "resist_police"],
		"gang_2": ["make_money", "weaken_corps", "resist_police"],
		"vendor": ["get_richer", "build_franchise"],
		"fixer": ["make_money", "become_top_fixer"],
		"civilian": ["improve_living", "stay_safe"],
	}
	var ARCHIVES := EXPECT.keys()

	# --- derive_goals is pure: temp -> aggression, wealth -> tier (every archetype)
	for at in ["corp", "vendor", "fixer", "civilian"]:
		var soft = OG.derive_goals(at, 0.8, 0.0)
		var mid = OG.derive_goals(at, 0.8, 0.5)
		var hot = OG.derive_goals(at, 0.8, 0.9)
		TOP.call("derive_goals: low temp -> soft (" + at + ")", str(soft[0].get("aggression")) == "soft")
		TOP.call("derive_goals: mid temp -> mixed (" + at + ")", str(mid[0].get("aggression")) == "mixed")
		TOP.call("derive_goals: high temp -> aggressive (" + at + ")", str(hot[0].get("aggression")) == "aggressive")
		TOP.call("derive_goals: low wealth -> street (" + at + ")", str(OG.derive_goals(at, 0.1, 0.5)[0].get("tier")) == "street")
		TOP.call("derive_goals: high wealth -> high (" + at + ")", str(OG.derive_goals(at, 0.9, 0.5)[0].get("tier")) == "high")
	var street_n = OG.derive_goals("corp", 0.1, 0.9)[0].get("methods").size()
	var high_n = OG.derive_goals("corp", 0.9, 0.9)[0].get("methods").size()
	TOP.call("derive_goals: wealthier block yields more/broader methods", high_n >= street_n and high_n > 0)

	# --- each archetype carries its own goal vocabulary -------------------------
	TOP.call("vendor goals: get rich + build a franchise",
		"get_richer" in _ids(OG.derive_goals("vendor", 0.6, 0.5)) and "build_franchise" in _ids(OG.derive_goals("vendor", 0.6, 0.5)))
	TOP.call("fixer goals: make money + become the best fixer",
		"make_money" in _ids(OG.derive_goals("fixer", 0.6, 0.5)) and "become_top_fixer" in _ids(OG.derive_goals("fixer", 0.6, 0.5)))
	TOP.call("civilian goals: improve living + stay safe",
		"improve_living" in _ids(OG.derive_goals("civilian", 0.3, 0.5)) and "stay_safe" in _ids(OG.derive_goals("civilian", 0.3, 0.5)))
	var v_hot = _methods(OG.derive_goals("vendor", 0.8, 0.9))
	TOP.call("vendor with high temp plans to buy out rivals", "buy_out_rivals" in v_hot)
	var c_cold = _methods(OG.derive_goals("civilian", 0.1, 0.0))
	TOP.call("civilian wanting heat pools money for a heater (low temp, poor block)",
		"pool_money_heater" in c_cold)

	# --- org goals still appropriate to each faction --------------------------
	var police = _ids(OG.derive_goals("police", 0.7, 0.5))
	TOP.call("police goals include maintain_order + protect_civilians",
		"maintain_order" in police and "protect_civilians" in police)
	var gang = _ids(OG.derive_goals("gang_0", 0.4, 0.5))
	TOP.call("gang goals include make_money + weaken_corps + resist_police",
		"make_money" in gang and "weaken_corps" in gang and "resist_police" in gang)

	# --- the modified percentile ------------------------------------------------
	var city = Topo.create(20261124)
	var npc_state = N.create(city, 20261124)
	A.create(city, npc_state)
	var gang_block = _block(city, "hq", "gang_0")
	var gang_cands = _type_cands(npc_state, gang_block, "gang_0")
	if not gang_cands.is_empty():
		var c = gang_cands[0]
		var pct_low = OG.percentile(city, npc_state, "gang_0", gang_block, [c])
		c["temperature"] = 0.9
		var pct_high = OG.percentile(city, npc_state, "gang_0", gang_block, [c])
		TOP.call("org percentile is bounded 0..1", pct_low >= 0.0 and pct_low <= 1.0 and pct_high >= 0.0 and pct_high <= 1.0)
		TOP.call("percentile rises with temperature (ambitious NPCs step up)", pct_high > pct_low)
		TOP.call("example: HQ block + high temp => near-certain giver (>= 0.9)", pct_high >= 0.9)

	# vendor gains from a local market (same temp, with vs without a market)
	var mkt_block = _commercial_block_with(city, "market", true)
	var nomkt_block = _commercial_block_with(city, "market", false)
	var mkt_vendor = _first_civ(npc_state, mkt_block, "vendor") if mkt_block else null
	var nomkt_vendor = _first_civ(npc_state, nomkt_block, "vendor") if nomkt_block else null
	if mkt_vendor and nomkt_vendor:
		var pv_mkt = OG.percentile(city, npc_state, "vendor", mkt_block, [mkt_vendor])
		var pv_nomkt = OG.percentile(city, npc_state, "vendor", nomkt_block, [nomkt_vendor])
		TOP.call("vendor percentile rises with a local market", pv_mkt > pv_nomkt)

	# civilian scales with need: poorer residential block => higher percentile
	var poor_block = _residential_block_with_civ(npc_state, city, 1)   # lowest-wealth residential w/ a civilian
	var rich_block = _residential_block_with_civ(npc_state, city, -1)  # highest-wealth residential w/ a civilian
	if poor_block != rich_block:
		var pc = _type_cands(npc_state, poor_block, "civilian")
		var rc = _type_cands(npc_state, rich_block, "civilian")
		if not pc.is_empty() and not rc.is_empty():
			var p_poor = OG.percentile(city, npc_state, "civilian", poor_block, pc)
			var p_rich = OG.percentile(city, npc_state, "civilian", rich_block, rc)
			TOP.call("civilian percentile rises in poorer blocks (need)", p_poor > p_rich)

	# --- generate assigns givers: one per (block, archetype), goals match vocab --
	# hot the whole world up so every archetype with candidates reliably becomes a giver.
	_set_temps(npc_state, 1.0)
	OG.generate(city, npc_state)
	var by_key := {}
	var org_count := 0
	var nonorg_count := 0
	var block_has := {}    # block_id -> {"org":bool, "nonorg":bool}
	for n in npc_state.get("npcs", []) as Array:
		if not bool(n.get("goal_giver", false)):
			continue
		var bid = str(n.get("block_id"))
		var arch = str(n.get("goal_archetype"))
		var key = bid + "|" + arch
		if by_key.has(key):
			TOP.call("at most one giver per (block, archetype)", false)
		by_key[key] = true
		if not EXPECT.has(arch):
			TOP.call("giver archetype is one of the known archetypes", false)
			continue
		if _is_org_arch(arch):
			org_count += 1
		else:
			nonorg_count += 1
		var gs = n.get("goals", []) as Array
		for g in gs:
			if not (str(g.get("goal_id")) in EXPECT.get(arch, [])):
				TOP.call("giver goals match its archetype vocabulary", false)
		if not block_has.has(bid):
			block_has[bid] = {"org": false, "nonorg": false}
		if _is_org_arch(arch):
			block_has[bid]["org"] = true
		else:
			block_has[bid]["nonorg"] = true
	var coexist := false
	for bid in block_has.keys():
		if block_has[bid]["org"] and block_has[bid]["nonorg"]:
			coexist = true
			break
	TOP.call("generate assigns at least one giver", _has_giver(npc_state))
	TOP.call("org factions still produce givers (police/corp/gang)", org_count > 0)
	TOP.call("non-org task sources also produce givers (vendor/fixer/civilian)", nonorg_count > 0)
	TOP.call("org rep and a vendor/fixer/civilian can share a block", coexist)
	# hottest still steps up as the designated giver within a group
	var gang_m = _type_cands(npc_state, gang_block, "gang_0")
	if gang_m.size() >= 2:
		gang_m[0]["temperature"] = 1.0
		gang_m[1]["temperature"] = 0.0
		OG.generate(city, npc_state)
		var hot_giver = null
		for n in npc_state.get("npcs", []) as Array:
			if str(n.get("id")) == str(gang_m[0].get("id")) and n.get("goal_giver", false):
				hot_giver = n
		TOP.call("the hottest faction NPC is designated the giver", hot_giver != null)
		TOP.call("the hot giver plans aggressively (temp >= 0.65)",
			hot_giver != null and str((hot_giver.get("goals", []) as Array)[0].get("aggression")) == "aggressive")

	# --- determinism: two fresh worlds, same seed, identical goals --------------
	var w1 = _fresh(20261124)
	var w2 = _fresh(20261124)
	_set_temps(w1.npc_state, 1.0)
	_set_temps(w2.npc_state, 1.0)
	OG.generate(w1.city, w1.npc_state)
	OG.generate(w2.city, w2.npc_state)
	TOP.call("generate is deterministic (same seed -> identical goal sets)",
		JSON.stringify(_goals_map(w1.npc_state)) == JSON.stringify(_goals_map(w2.npc_state)))

	# --- integration: compactor surfaces goals+archetype; template weaves them in
	var g_id = _first_giver_id(w2.npc_state)
	var g = _npc(w2.npc_state, g_id)
	var gblock = int(g.get("block_id"))
	var ctx = Cc.compact(w2.city, w2.npc_state, g_id, gblock, {"ref_hour": 10, "span_hours": 48})
	TOP.call("compactor lists the giver under givers[block] with an archetype",
		(ctx.get("givers", {}) as Dictionary).has(str(gblock))
		and (ctx["givers"][str(gblock)] as Array).size() >= 1
		and str((ctx["givers"][str(gblock)] as Array)[0].get("archetype")).length() > 0)
	TOP.call("compactor carries the target's own goals (target_goals)",
		(ctx.get("target_goals", []) as Array).size() >= 1)
	var cand = L._template(ctx, w2.npc_state, "make_money")
	TOP.call("narrative template weaves the goal_id into the pitch",
		str(cand.get("narrative", {}).get("reasoning", "")).contains(str((ctx["target_goals"] as Array)[0].get("goal_id"))))
	TOP.call("narrative template still produces reasoning without goals",
		str(L._template(ctx, w2.npc_state, "curiosity").get("narrative", {}).get("reasoning", "")).length() > 0)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# --- test helpers -------------------------------------------------------------

static func _ids(gs: Array) -> Array:
	var out: Array = []
	for g in gs:
		out.append(str(g.get("goal_id")))
	return out

static func _methods(gs: Array) -> Array:
	var out: Array = []
	for g in gs:
		for m in (g.get("methods", []) as Array):
			out.append(str(m))
	return out

static func _is_org_arch(arch: String) -> bool:
	return arch == "police" or arch == "corp" or arch.begins_with("gang")

static func _type_cands(npc_state: Dictionary, bid: int, gid: String) -> Array:
	var OG = load("res://scripts/core/OrgGoals.gd")
	var out: Array = []
	for n in npc_state.get("npcs", []) as Array:
		if int(n.get("block_id", -1)) == bid and OG.type_of(n) == gid and bool(n.get("alive", true)):
			out.append(n)
	return out

static func _first_civ(npc_state: Dictionary, bid: int, gid: String) -> Dictionary:
	var cs = _type_cands(npc_state, bid, gid)
	return cs[0] if not cs.is_empty() else null

static func _set_temps(npc_state: Dictionary, t: float) -> void:
	for n in npc_state.get("npcs", []) as Array:
		n["temperature"] = t

static func _block(city: Dictionary, kind: String, val: String) -> int:
	for b in city.get("blocks", []) as Array:
		if str(b.get(kind, "")).to_lower() == val.to_lower():
			return int(b["id"])
	return 0

static func _commercial_block_with(city: Dictionary, key: String, want: bool) -> int:
	var matched := []
	for b in city.get("blocks", []) as Array:
		if str(b.get("zone", "")).to_lower() == "commercial":
			if bool(b.get(key, false)) == want:
				matched.append(int(b["id"]))
	if matched.is_empty():
		return 0
	return matched[(0 if want else matched.size() - 1)]

# lowest-wealth (want>0) / highest-wealth (want<0) residential block holding a civilian.
static func _residential_block_with_civ(npc_state: Dictionary, city: Dictionary, want: int) -> int:
	var pool: Array = []
	for b in city.get("blocks", []) as Array:
		if str(b.get("zone", "")).to_lower() == "residential" and not _type_cands(npc_state, int(b["id"]), "civilian").is_empty():
			pool.append([float(b.get("wealth", 0.0)), int(b["id"])])
	if pool.is_empty():
		return 0
	if want > 0:
		pool.sort_custom(func(a, b): return a[0] < b[0])
	else:
		pool.sort_custom(func(a, b): return a[0] > b[0])
	return int(pool[0][1])

static func _has_giver(npc_state: Dictionary) -> bool:
	for n in npc_state.get("npcs", []) as Array:
		if bool(n.get("goal_giver", false)):
			return true
	return false

static func _first_giver_id(npc_state: Dictionary) -> String:
	for n in npc_state.get("npcs", []) as Array:
		if bool(n.get("goal_giver", false)):
			return str(n.get("id"))
	return ""

static func _goals_map(npc_state: Dictionary) -> Dictionary:
	var out := {}
	for n in npc_state.get("npcs", []) as Array:
		if bool(n.get("goal_giver", false)):
			out[str(n.get("id"))] = n.get("goals", [])
	return out

static func _npc(npc_state: Dictionary, id) -> Dictionary:
	for n in npc_state.get("npcs", []) as Array:
		if str(n.get("id")) == str(id):
			return n
	return {}

static func _fresh(seed: int) -> Dictionary:
	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var A = load("res://scripts/core/Awareness.gd")
	var city = Topo.create(seed)
	var npc_state = N.create(city, seed)
	A.create(city, npc_state)
	return {"city": city, "npc_state": npc_state}
