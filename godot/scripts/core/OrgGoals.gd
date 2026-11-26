# core/OrgGoals.gd — M15 addendum: quest-giver assignment + goal derivation.
#
# Generates quest givers from the NPCs present on each block, keyed by *goal
# archetype*, on a modified percentile. A giver then develops goals appropriate to
# what it is. Four archetypes, each with its own WHAT and temperature-tinged HOW:
#
#   * org  (faction rep: police / corp / gang) — the org's goal, via its HQ:
#           police keep the peace & suppress crime; corps make money & gather
#           influence; gangs make money, weaken corps & resist cops.
#   * vendor (business owner) — wants to get rich and build a franchise.
#   * fixer  — wants to make money and become the best fixer in the city.
#   * civilian — wants comfort and safety (e.g. heat in the apartment).
#
# Two things colour EVERY archetype's plan, matching the spec's "high-temp corpo
# assassinates a rival, low-temp corpo climbs the ladder with softer methods":
#   (b) temperature: high (>= 0.65) -> aggressive methods, low (<= 0.35) -> soft.
#   (c) block wealth: street / mid / high tier — cumulatively caps how many and how
#       sophisticated the methods may be.
#
# The engine assigns givers and derives goals; the M15 narrative compactor surfaces
# them so the LLM weaves plausible, in-world quests. The engine never fabricates.
#
# Deterministic (§2.1): pure function of (city, npc_state), independent sub-seeds.
# Build order: Topology -> NPCs -> Awareness -> OrgGoals -> Narrative.
#
#   var OG = load("res://scripts/core/OrgGoals.gd")
#   OG.generate(city, npc_state)                 # attaches goal_giver / goals
#   OG.percentile(city, npc_state, "vendor", 7, cands)  # -> modified percentile
#   OG.goals_for(npc_state, "role_owner_7_0")      # -> [ {goal_id, archetype, ...}, ... ]
extends RefCounted

# --- temperature bands (mirror Awareness.gd so reads are consistent) -----------
const TEMP_LOW := 0.35
const TEMP_HIGH := 0.65

# --- modified-percentile modifiers (baseline 0.50, each term clamped first) -----
const BASE_PERCENTILE := 0.50
const TEMP_WEIGHT := 0.40     # (max_temp - 0.5) * weight -> [-0.20, +0.20]
const WEALTH_WEIGHT := 0.15   # block wealth * weight      -> [ 0.00, +0.15]
const HQ_WEIGHT := 0.25       # HQ on this block           -> +0.25
const DISTANCE_WEIGHT := 0.20 # (1 - dist) * weight        -> [ 0.00, +0.20]
const VENDOR_MARKED_WEIGHT := 0.15  # vendor on a block with a market
const CIVILIAN_NEED_WEIGHT := 0.20  # civilian wealth term is need: poorer block -> more reach for a solution

# Goal vocabularies (the WHAT) per plan.
const ARCH_GOALS := {
	"police":   ["maintain_order", "protect_civilians"],
	"corp":     ["make_money", "gain_influence"],
	"gang":     ["make_money", "weaken_corps", "resist_police"],
	"vendor":   ["get_richer", "build_franchise"],
	"fixer":    ["make_money", "become_top_fixer"],
	"civilian": ["improve_living", "stay_safe"],
}

# Method plans (the HOW): [aggression] -> [street, mid, high] method layers.
# Wealthier blocks accumulate more layers (ambition tier).
const ARCH_METHODS := {
	"corp": {
		"aggressive": [["grind_lowlifes"], ["price_gouing", "graft"],
			["eliminate_rival", "coerce_competitors", "force_takeover"]],
		"mixed": [["quiet_graft"], ["hostile_takeover", "soft_intimidation"],
			["monopoly_pressures", "outmaneuver_rivals", "squeeze_competitors"]],
		"soft": [["small_grift"], ["legit_monopoly", "lobby_officials"],
			["market_manipulation", "buy_out_rival", "influence_policy"]],
	},
	"gang": {
		"aggressive": [["extort"], ["intimidate", "control_fences"],
			["territorial_violence", "attack_corp_convoys", "war_on_police"]],
		"mixed": [["protection_rackets"], ["drug_trade", "weapon_smuggling"],
			["territory_expansion", "break_cop_cases", "alliance_raiding"]],
		"soft": [["small_fence_ops"], ["corrupt_officers", "blackmail"],
			["blackmail_syndicate", "monopoly_illicit", "infiltrate_city_hall"]],
	},
	"police": {
		"aggressive": [["stop_and_search"], ["aggressive_patrol", "predictive_strikes"],
			["raids", "heavy_presence", "pursuit_tactics"]],
		"mixed": [["respond_calls"], ["targeted_patrols", "undercover"],
			["data_driven_strikes", "task_force", "cross_jurisdiction_ops"]],
		"soft": [["community_outreach"], ["procedural_enforcement", "mediation"],
			["reform_initiatives", "policy_change", "restorative_justice"]],
	},
	"vendor": {
		# a low-temp vendor negotiates its way to the top; a high-temp one buys out rivals.
		"aggressive": [["buy_out_rivals"], ["price_competitors_out", "monopolize_stall"],
			["hostile_takeover", "franchise_monopoly", "crush_new_competition"]],
		"mixed": [["negotiate_bulk_deals"], ["second_stall", "secure_suppliers"],
			["open_branch", "franchise_licensing", "buy_competitor"]],
		"soft": [["loyal_clients"], ["loyalty_deals", "premium_stock"],
			["build_reputation", "word_of_mouth", "community_brand"]],
	},
	"fixer": {
		# wants money + to be the best fixer: low-temp builds a network, high-temp corners it.
		"aggressive": [["intimidate_clients"], ["control_tips", "take_a_heavy_cut"],
			["corner_market", "eliminate_rivals", "control_illicit_flow"]],
		"mixed": [["expand_network"], ["referral_deals", "information_brokerage"],
			["hire_subfixers", "blackmail_competitors", "control_flow"]],
		"soft": [["reliable_clients"], ["build_reputation", "trust_network"],
			["loyalty_bonds", "mutual_protection", "quiet_favors"]],
	},
	"civilian": {
		# wants heat in the apartment + safety: low-temp pools resources, high-temp fights back.
		"aggressive": [["complain_loudly"], ["withhold_rent", "confront_owner"],
			["tenant_riot", "sabotage_utilities", "pressure_eviction"]],
		"mixed": [["band_windows"], ["organize_tenants", "demand_repairs"],
			["unionize", "rent_strike", "formal_complaints"]],
		"soft": [["pool_money_heater"], ["neighbor_support", "share_supplies"],
			["community_group", "mutual_aid", "block_association"]],
	},
}

const TIER_NAMES := ["street", "mid", "high"]
const ORG_PLANS := ["police", "corp", "gang"]

static func _sb() -> Object: return load("res://scripts/core/SeedBank.gd")
static func _rng() -> Object: return load("res://scripts/core/RNG.gd")
static func _topo() -> Object: return load("res://scripts/core/Topology.gd")

# --- entry --------------------------------------------------------------------

# Assign one quest giver per (block, goal-archetype) and derive its goals.
# Mutates npc_state in place (attaches goal_giver / goal_faction / goal_archetype / goals).
# Returns {"givers": [ids], "by_block": {block_id: [giver_ids]}}.
static func generate(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var groups = _group(npc_state)
	var by_block := {}
	var givers: Array = []
	for key in groups.keys():
		var parts = key.split("|", false)
		var bid = int(parts[0])
		var giver_type = parts[1]
		var candidates = groups[key]
		if candidates.is_empty():
			continue
		var qs = _rng().new_state(_sb().derive(master, "goal_" + key))
		var chance = percentile(city, npc_state, giver_type, bid, candidates)
		if _rng().rand_float(qs) < chance:
			var giver = _pick_giver(candidates, qs)
			giver["goal_giver"] = true
			giver["goal_faction"] = str(giver.get("faction", ""))
			giver["goal_archetype"] = giver_type
			giver["goals"] = derive_goals(giver_type, _block_wealth(city, bid), _temp(giver))
			givers.append(giver["id"])
			if by_block.has(str(bid)):
				by_block[str(bid)].append(giver["id"])
			else:
				by_block[str(bid)] = [giver["id"]]
	return {"givers": givers, "by_block": by_block}

# --- the modified percentile --------------------------------------------------
# baseline 50%, nudged by the hottest candidate's temperature and the block. Each
# archetype weights the block differently, matching what it stands to gain:
#   org  rep    -> wealth (more at stake) + HQ presence + proximity to HQ
#   vendor      -> wealth + a local market (traffic = customers)
#   fixer       -> wealth (illicit volume tracks affluence)
#   civilian    -> need (1 - wealth): the poorer the block, the more they reach for a
#                  solution — heat in a frozen apartment is a poor-block concern.
static func percentile(city: Dictionary, npc_state: Dictionary,
		giver_type: String, bid: int, candidates: Array) -> float:
	var max_temp := 0.0
	for n in candidates:
		var t = _temp(n)
		if t > max_temp:
			max_temp = t
	var b = _block_by_id(city, bid)
	var wealth = float(b.get("wealth", 0.0)) if b else 0.0
	var temp_delta = (max_temp - 0.5) * TEMP_WEIGHT
	var wealth_term = wealth * WEALTH_WEIGHT
	var bonus = 0.0
	if _is_org(giver_type):
		var hq = HQ_WEIGHT if str(b.get("hq", "")).to_lower() == giver_type.to_lower() else 0.0
		var dist = _distance(city, bid, _hq_block_id(city, giver_type))
		bonus = hq + (1.0 - dist) * DISTANCE_WEIGHT
	elif giver_type == "vendor":
		if bool(b.get("market", false)):
			bonus = VENDOR_MARKED_WEIGHT
	elif giver_type == "civilian":
		wealth_term = CIVILIAN_NEED_WEIGHT * (1.0 - wealth)   # needier in poorer blocks
	return clampf(BASE_PERCENTILE + temp_delta + wealth_term + bonus, 0.0, 1.0)

# --- goal derivation (pure + deterministic) -----------------------------------

# Pure: given a goal archetype, block wealth and the candidate's temperature, return
# the goal list the engine hands to the narrative layer. No world mutation.
static func derive_goals(giver_type: String, wealth: float, temperature: float) -> Array:
	var plan = _plan_key(giver_type)
	var org = ARCH_GOALS.get(plan, [])
	var aggression = _aggression(temperature)
	var tiers = ARCH_METHODS.get(plan, {}).get(aggression, [])
	var tier_idx = _tier_index(wealth)
	var methods: Array = []
	for i in tier_idx + 1:
		if i < tiers.size():
			for m in tiers[i]:
				methods.append(m)
	var out: Array = []
	for g in org:
		out.append({"goal_id": g, "archetype": plan,
			"tier": TIER_NAMES[tier_idx], "aggression": aggression,
			"wealth": _rnd(wealth, 3), "methods": methods, "ambition": tier_idx + 1})
	return out

# --- queries ------------------------------------------------------------------

static func goals_for(npc_state: Dictionary, id) -> Array:
	var n = _npc(npc_state, id)
	return n.get("goals", []) as Array

static func is_giver(npc_state: Dictionary, id) -> bool:
	var n = _npc(npc_state, id)
	return not n.is_empty() and bool(n.get("goal_giver", false))

static func giver_blocks(npc_state: Dictionary) -> Array:
	var out: Array = []
	for n in npc_state.get("npcs", []) as Array:
		if bool(n.get("goal_giver", false)) and not out.has(n.get("block_id")):
			out.append(n.get("block_id"))
	return out

# --- internals ----------------------------------------------------------------

# Classify an NPC into a goal archetype (giver type) by role. Faction-role NPCs carry
# their org archetype (police / corp / the gang id); everyone else is vendor / fixer / civilian.
static func type_of(n: Dictionary) -> String:
	var role = str(n.get("role", ""))
	if role == "police officer":
		return "police"
	if role == "corporate security":
		return "corp"
	if role == "owner":
		return "vendor"
	if role == "fixer":
		return "fixer"
	if role == "gang member":
		return str(n.get("faction", "gang_0"))
	return "civilian"   # resident / worker / ephemeral civilian

# plan key from a giver type (gang_* all map to one gang plan).
static func _plan_key(giver_type: String) -> String:
	if giver_type == "police":
		return "police"
	if giver_type == "corp":
		return "corp"
	if giver_type.begins_with("gang"):
		return "gang"
	return giver_type   # vendor / fixer / civilian

static func _is_org(giver_type: String) -> bool:
	return _plan_key(giver_type) in ORG_PLANS

static func _group(npc_state: Dictionary) -> Dictionary:
	var out := {}
	for n in npc_state.get("npcs", []) as Array:
		if not bool(n.get("alive", true)):
			continue
		var gid = type_of(n)
		var key = str(n.get("block_id")) + "|" + gid
		if out.has(key):
			out[key].append(n)
		else:
			out[key] = [n]
	return out

static func _pick_giver(candidates: Array, qs: Dictionary) -> Dictionary:
	var best_temp := -1.0
	var pool: Array = []
	for n in candidates:
		var t = _temp(n)
		if t > best_temp:
			best_temp = t
			pool = [n]
		elif t == best_temp:
			pool.append(n)
	return pool[_rng().rand_below(qs, pool.size())] if pool.size() > 1 else pool[0]

static func _aggression(temperature: float) -> String:
	if temperature >= TEMP_HIGH:
		return "aggressive"
	if temperature <= TEMP_LOW:
		return "soft"
	return "mixed"

static func _tier_index(wealth: float) -> int:
	if wealth >= 0.66:
		return 2
	if wealth >= 0.33:
		return 1
	return 0

static func _temp(n: Dictionary) -> float:
	return float(n.get("temperature", 0.0))

static func _block_by_id(city: Dictionary, bid: int) -> Dictionary:
	for b in city.get("blocks", []) as Array:
		if int(b["id"]) == bid:
			return b
	return {}

static func _block_wealth(city: Dictionary, bid: int) -> float:
	var b = _block_by_id(city, bid)
	return float(b.get("wealth", 0.0)) if b else 0.0

static func _hq_block_id(city: Dictionary, giver_type: String) -> int:
	# org types are faction ids; non-org types have no HQ (returns 0 => distance 0).
	for f in city.get("factions", []) as Array:
		if str(f.get("id")) == giver_type:
			return int(f.get("block_id", 0))
	return 0

static func _distance(city: Dictionary, a: int, b: int) -> float:
	if a == b:
		return 0.0
	var ca = _topo().block_center(a)
	var cb = _topo().block_center(b)
	var dx = ca[0] - cb[0]
	var dy = ca[1] - cb[1]
	var d = sqrt(dx * dx + dy * dy) / 100.0   # world units -> block units
	var cols = int((city.get("meta", {}) as Dictionary).get("cols", 12))
	var rows = int((city.get("meta", {}) as Dictionary).get("rows", 12))
	var diag = sqrt(float(cols - 1) * float(cols - 1) + float(rows - 1) * float(rows - 1))
	if diag <= 0.0:
		return 0.0
	return clampf(d / diag, 0.0, 1.0)

static func _npc(npc_state: Dictionary, id) -> Dictionary:
	var list = npc_state.get("npcs", []) as Array
	for n in list:
		if str(n.get("id")) == str(id):
			return n
	return {}

static func _rnd(v: float, d: int) -> float:
	var m = pow(10.0, float(d))
	return roundf(float(v) * m) / m
