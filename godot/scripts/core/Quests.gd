# core/Quests.gd — §11 quests, information and discovery (M14).
#
# Typed quest grammar, deterministic target binding, continuity and locators.
#
# Quests arise from fixer requests, businesses, faction activity and world
# problems (§11.126). Every quest must refer to a REAL generated entity — a
# fixer, a business owner, a faction role, a reported crime — and the binding
# process resolves each objective's descriptor to a concrete NPC/business/block
# that exists in world state; if the primary entity is absent it falls back to a
# plausible, existing block so the quest never strands the player (§11.127,
# §13.151).
#
# Continuity (§11.127): a quest survives the quest-giver/target dying,
# disappearing or changing location. Essential clues carry fallback sites
# (on person / in home / at work / alternative plausible site); the fixer
# redirects rather than blocking progression (§11.127).
#
# Locators (§11.128): a questgiver supplies a sufficient locator (job, clothing,
# name, address, known location). ask_for_directions resolves relevant persons,
# places, markets, police precincts, HQs and local hints near an asker, with
# response quality depending on the block's knowledge and the asker's position
# (§11.128).
#
# NOT YET DESIGNED (§11.129): formal objective dependency grammar, selection
# weights, rewards, fail/recovery contracts, difficulty scaling and a systemic
# validation algorithm across many quests are deferred to the P0 procedural
# objectives milestone. This module validates individual quests only.
#
# Deterministic (§2.1): an independent "quests" sub-seed; every generator,
# binder and validator is a pure function of (city, npc_state, [crime_state]).
# A scripted generate() is byte-identical across processes (see tests/QuestsTest).
#
#   var Q = load("res://scripts/core/Quests.gd")
#   var quests = Q.generate(city, npc_state, crime_state)
#   Q.ensure_continuity(npc_state, quests[0])   # survives target death
#   Q.ask_for_directions(city, npc_state, block_id, "precinct")
extends RefCounted

const _QUEST_SEED := "quests"

# quest origin kinds — where a quest arises (§11.126)
const ORIGIN := ["fixer", "business", "faction", "world"]
# objective types kept per quest — a single typed objective, NOT a graph
# (§11.129 grammar is P0-deferred)
const OBJECTIVE_TYPES := ["locate", "retrieve", "deliver", "investigate", "neutralize", "escort"]
# clue fallback site kinds (§11.127: on person / at work / in home / alternative)
const CLUE_SITES := ["on_person", "at_work", "in_home", "alternative"]
# locator fields (§11.128)
const LOCATOR_FIELDS := ["job", "clothing", "name", "address", "known_location"]
# ask_for_directions query kinds
const QUERY_TYPES := ["person", "place", "market", "precinct", "hq", "hint"]

# provisional (P1) response-quality weights (§11.128): quality depends on block
# knowledge and the asker's position. Exact numbers are a balancing task (M19).
const KNOWLEDGE_WEIGHT := 0.6
const BASE_KNOWLEDGE := 0.3

# --- entropy -----------------------------------------------------------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _rng() -> Object:
	return load("res://scripts/core/RNG.gd")

static func _topo() -> Object:
	return load("res://scripts/core/Topology.gd")

static func _npcs() -> Object:
	return load("res://scripts/core/NPCs.gd")

# --- lifecycle ---------------------------------------------------------------

# Empty quest state store. Generation is driven by generate() (pure) — no
# persistent world mutation beyond the returned quests list (§13).
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	return {"seed": _sb().derive(master, _QUEST_SEED), "city": city, "quests": []}

# Generate a deterministic list of validated quests from the world state. Each
# block contributes at most one quest from the best-matching origin (§11.126).
static func generate(city: Dictionary, npc_state: Dictionary, crime_state = null) -> Array:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var qseed = _sb().derive(master, _QUEST_SEED)
	var quests: Array = []
	var idx := 0
	for b in _blocks_sorted(city):
		var bid = int(b["id"])
		var qs = _rng().new_state(_sb().derive(qseed, "b" + str(bid)))
		# world problem quests from reported crime on the block (highest fidelity)
		if crime_state != null and _has_crime(crime_state, bid):
			var raw = _world_quest(city, npc_state, bid)
			if not raw.is_empty():
				var q = _finish(city, npc_state, raw)
				if not q.is_empty():
					q["id"] = "q_" + str(idx); idx += 1
					quests.append(q)
		# fixer quests (commercial / ghetto)
		if _has_fixer(npc_state, bid):
			var raw = _fixer_quest(city, npc_state, bid, qs)
			if not raw.is_empty():
				var q = _finish(city, npc_state, raw)
				if not q.is_empty():
					q["id"] = "q_" + str(idx); idx += 1
					quests.append(q)
		# business quests (any merchant except the corporate office)
		var biz = _first_business(npc_state, bid)
		if not biz.is_empty() and str(biz.get("kind", "")) != "office":
			var raw = _business_quest(city, npc_state, biz, qs)
			if not raw.is_empty():
				var q = _finish(city, npc_state, raw)
				if not q.is_empty():
					q["id"] = "q_" + str(idx); idx += 1
					quests.append(q)
		# faction quests (police / corp / gang presence)
		var fac = _block_faction_role(city, npc_state, bid)
		if not fac.is_empty():
			var raw = _faction_quest(city, npc_state, bid, fac, qs)
			if not raw.is_empty():
				var q = _finish(city, npc_state, raw)
				if not q.is_empty():
					q["id"] = "q_" + str(idx); idx += 1
					quests.append(q)
	return quests

# Assemble a raw quest (real entities referenced by construction), then bind,
# attach clue sites and validate. Returns {} if the quest cannot reference any
# real entity / location and is therefore discarded (§13.151).
static func _finish(city: Dictionary, npc_state: Dictionary, raw: Dictionary) -> Dictionary:
	_bind_objective(city, npc_state, raw)
	_build_clues(city, npc_state, raw)
	var v = _validate(city, npc_state, raw)
	if not v["valid"]:
		return {}
	return raw

# A minimal quest record with a fresh locator/objective/clue skeleton.
static func _quest(qid: String, origin: String, qs: Dictionary) -> Dictionary:
	var loc: Dictionary = {}
	for f in LOCATOR_FIELDS:
		loc[f] = null
	var clue: Dictionary = {"type": "person", "subject_ref": null, "sites": []}
	return {"id": qid, "origin": origin, "giver": {}, "locator": loc,
		"objective": {"type": "", "target_ref": null, "target_kind": null,
			"block_id": null, "location": null, "fallback_location": null},
		"clues": [clue], "state": "active"}

# --- generators (reference real entities by construction) --------------------

static func _fixer_quest(city: Dictionary, npc_state: Dictionary, bid: int, qs: Dictionary) -> Dictionary:
	var fixers = _npcs().resolve_role(npc_state, {"occupation": "fixer", "block_id": bid})
	if fixers.is_empty():
		return {}
	var giver_id = fixers[0]
	var giver = _npc(npc_state, giver_id)
	var traits = giver.get("traits", {})
	var obj_type = _pick(OBJECTIVE_TYPES.slice(0, 2), qs)   # locate / retrieve
	var target = _pick_target_role(city, npc_state, bid, giver_id, qs)
	var q := _quest("", "fixer", qs)
	q["giver"] = {"id": giver_id, "block_id": bid}
	q["locator"]["job"] = "fixer"
	q["locator"]["clothing"] = traits.get("clothing", "hood")
	q["locator"]["known_location"] = traits.get("known_location", "the market")
	if not target.is_empty():
		q["objective"]["target_ref"] = target.get("id")
		q["objective"]["target_block"] = int(target.get("block_id", bid))
	q["objective"]["type"] = obj_type
	q["objective"]["block_id"] = bid
	return q

static func _business_quest(city: Dictionary, npc_state: Dictionary, biz: Dictionary, qs: Dictionary) -> Dictionary:
	var biz_id = str(biz.get("id"))
	var owner_id = str(biz.get("owner_id"))
	var owner = _npc(npc_state, owner_id)
	var work = int(biz.get("block_id", 0))
	var q := _quest("", "business", qs)
	q["giver"] = {"id": owner_id, "block_id": work, "business_id": biz_id}
	q["locator"]["job"] = "business owner"
	q["locator"]["name"] = owner_id
	q["locator"]["address"] = str(work)
	var obj_type = _pick(["deliver", "retrieve"], qs)
	q["objective"]["type"] = obj_type
	q["objective"]["target_ref"] = biz_id
	q["objective"]["target_kind"] = "business"
	q["objective"]["block_id"] = work
	q["objective"]["item"] = str(biz.get("category", ""))
	return q

static func _faction_quest(city: Dictionary, npc_state: Dictionary, bid: int, fac: Dictionary, qs: Dictionary) -> Dictionary:
	var fac_id = str(fac.get("faction", ""))
	var role = str(fac.get("role", ""))
	var rival = _rival_faction(fac_id)
	var target = _pick_target_faction(city, npc_state, bid, rival, qs)
	var q := _quest("", "faction", qs)
	var giver_id = str(fac.get("id", ""))
	q["giver"] = {"id": giver_id, "block_id": bid, "faction": fac_id}
	q["locator"]["job"] = role
	var t = _npc(npc_state, giver_id)
	q["locator"]["clothing"] = t.get("traits", {}).get("clothing", "colors")
	var obj_type = "neutralize" if rival != "" else "locate"
	q["objective"]["type"] = obj_type
	q["objective"]["target_ref"] = target.get("id", null)
	q["objective"]["target_block"] = int(target.get("block_id", bid))
	q["objective"]["faction"] = rival
	q["objective"]["block_id"] = bid
	return q

static func _world_quest(city: Dictionary, npc_state: Dictionary, bid: int) -> Dictionary:
	# a reported problem on the block becomes an investigation anchored to a real
	# block (the crime block, or the precinct if one is closer) (§11.128)
	var hq = _police_hq(city)
	var loc = hq if hq >= 0 else bid
	var q := _quest("", "world", {})
	q["giver"] = {"id": "world", "block_id": bid}
	q["locator"]["known_location"] = "the precinct"
	if hq >= 0:
		q["locator"]["address"] = str(hq)
	q["objective"]["type"] = "investigate"
	q["objective"]["target_ref"] = loc
	q["objective"]["target_kind"] = "block"
	q["objective"]["block_id"] = bid
	q["objective"]["location"] = loc
	return q

# --- binding (§11.126 / §13.151: real entity or supported fallback) ----------

# Resolve each objective to a real entity where possible; otherwise record an
# explicitly supported world-state fallback location (§11.127, §13.151).
static func _bind_objective(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> void:
	var obj = q["objective"]
	var type = obj.get("type", "")
	var loc = _resolve_loc(obj)
	if type == "locate" or type == "neutralize" or type == "escort":
		var ref = obj.get("target_ref")
		if ref == null or not _npc_exists(npc_state, ref):
			obj["target_ref"] = null
			obj["target_kind"] = null
			obj["fallback_location"] = loc
		else:
			obj["target_kind"] = "npc"
		obj["location"] = loc
	elif type == "retrieve" or type == "deliver":
		var biz_id = str(obj.get("target_ref", ""))
		if not _biz_exists(npc_state, biz_id):
			# fall back to the block the objective names (§13.151: viable location)
			obj["target_ref"] = null
			obj["target_kind"] = null
			obj["fallback_location"] = loc
		obj["location"] = loc
	elif type == "investigate":
		# anchored to a real block (crime block or precinct) — always viable
		obj["location"] = loc
		obj["target_kind"] = "block"
	if obj.get("block_id") == null:
		obj["block_id"] = loc

# Resolve an objective's location to a real, non-null block id. Uses the
# explicit location if set, else the objective block; never returns null (so
# int() is never called on null — §11.126 / §13.151).
static func _resolve_loc(obj: Dictionary) -> int:
	var loc = obj.get("location")
	if loc == null:
		loc = obj.get("block_id")
	if loc == null:
		loc = 0
	return int(loc)

# --- clue sites / continuity (§11.127) ---------------------------------------

static func _build_clues(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> void:
	var obj = q["objective"]
	var work_block = int(obj.get("block_id", 0))
	var on_block = int(obj.get("target_block", work_block))
	if not _block_exists(city, on_block):
		on_block = work_block
	var alt = _alt_block(city, work_block)
	var home_block = work_block
	if str(obj.get("target_kind", "")) == "business":
		home_block = int(_biz_by_id(npc_state, str(obj.get("target_ref"))).get("block_id", work_block))
	elif obj.get("target_ref") != null:
		var hb = _home_block(npc_state, str(obj.get("target_ref")))
		if hb != null:
			home_block = int(hb)
	var sites: Array = []
	if _block_exists(city, on_block):
		sites.append({"kind": "on_person", "block_id": on_block})
	if _block_exists(city, home_block):
		sites.append({"kind": "in_home", "block_id": home_block})
	if _block_exists(city, work_block):
		sites.append({"kind": "at_work", "block_id": work_block})
	if alt != null and alt >= 0 and _block_exists(city, alt):
		sites.append({"kind": "alternative", "block_id": alt})
	if sites.is_empty() and _block_exists(city, work_block):
		sites.append({"kind": "alternative", "block_id": work_block})
	q["clues"][0]["sites"] = sites

# Continuity (§11.127): if the giver or target NPC is dead/gone, redirect the
# quest's clues onto surviving, existing sites. Never blocks — a redirected quest
# always carries a viable location. Returns the (possibly mutated) quest.
static func ensure_continuity(npc_state: Dictionary, q: Dictionary) -> Dictionary:
	var gone = false
	var giver = q.get("giver", {})
	var obj = q.get("objective", {})
	if giver.get("id") != null and str(giver.get("id")) != "world":
		if not _npcs().is_alive(npc_state, str(giver.get("id"))):
			gone = true
	if str(obj.get("target_kind", "")) == "npc" and obj.get("target_ref") != null:
		if not _npcs().is_alive(npc_state, str(obj.get("target_ref"))):
			gone = true
	if not gone:
		return q   # nothing to redirect; quest continues as active
	var work_block = int(obj.get("block_id", 0))
	var sites: Array = []
	var home_block = work_block
	if obj.get("target_ref") != null:
		var hb = _home_block(npc_state, str(obj.get("target_ref")))
		if hb != null:
			home_block = int(hb)
	sites.append({"kind": "at_work", "block_id": work_block})
	sites.append({"kind": "in_home", "block_id": home_block})
	var alt = _alt_block(q.get("city", {}), work_block)
	if alt != null and alt >= 0:
		sites.append({"kind": "alternative", "block_id": alt})
	q["clues"][0]["sites"] = sites
	# a dead target is covered by a world-state fallback so the player is not stuck (§13.151)
	if str(obj.get("target_kind", "")) == "npc":
		obj["target_ref"] = null
		obj["target_kind"] = null
		obj["fallback_location"] = work_block
	obj["location"] = work_block
	q["state"] = "redirected"
	return q

# --- validation (§11.126 / §13.151) ------------------------------------------

static func _validate(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> Dictionary:
	var locator_full := false
	for f in LOCATOR_FIELDS:
		if q["locator"].get(f) != null:
			locator_full = true
			break
	var binds = _binds_real(city, npc_state, q)
	var has_location = q["objective"].get("location") != null or q["objective"].get("fallback_location") != null
	var has_clue = not q.get("clues", [{}])[0].get("sites", []).is_empty()
	var valid = locator_full and binds and has_location and has_clue
	var reason := ""
	if not locator_full:
		reason = "no locator"
	elif not binds:
		reason = "target does not bind to a real entity"
	elif not has_location:
		reason = "no viable location / fallback"
	elif not has_clue:
		reason = "no clue sites"
	return {"valid": valid, "reason": reason}

static func _binds_real(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> bool:
	var obj = q["objective"]
	var ref = obj.get("target_ref")
	if ref != null:
		if _biz_exists(npc_state, str(ref)):
			return true
		if _report_ref_exists(npc_state, str(ref)):
			return true
		if _npc_exists(npc_state, ref):
			return true
		var bid = _ref_as_int(ref)
		if bid >= 0 and _block_exists(city, bid):
			return true
	var fb = obj.get("fallback_location")
	if fb != null:
		var fbid = _ref_as_int(fb)
		if fbid >= 0 and _block_exists(city, fbid):
			return true
	return false

# --- locators / ask_for_directions (§11.128) ---------------------------------

# Resolve relevant persons, places, markets, precincts, HQs and local hints near
# an asker. Quality (0..1) depends on block knowledge; exact tuning is P1 (M19).
static func ask_for_directions(city: Dictionary, npc_state: Dictionary, asker_block: int, query: String) -> Array:
	var quality = _directions_quality(city, npc_state, asker_block)
	var hits: Array = []
	if query == "market":
		for b in _blocks_sorted(city):
			if bool(b.get("market", false)) or str(b.get("landmark", "")) == "bazaar":
				hits.append({"kind": "market", "block_id": int(b["id"]), "name": "the market", "quality": quality})
	elif query == "precinct":
		var p = _police_hq(city)
		if p >= 0:
			hits.append({"kind": "precinct", "block_id": p, "name": "the police precinct", "quality": quality})
	elif query == "hq":
		for f in city.get("factions", []):
			var hb = int(f.get("block_id", -1))
			if hb >= 0:
				hits.append({"kind": "hq", "block_id": hb, "faction": str(f.get("id", "")), "quality": quality})
	elif query == "person":
		for b in _blocks_sorted(city):
			var bid = int(b["id"])
			for rid in _npcs().resolve_role(npc_state, {"block_id": bid}):
				var n = _npc(npc_state, rid)
				if n != null:
					hits.append({"kind": "person", "id": rid, "block_id": bid, "role": str(n.get("role", "")),
						"quality": clampf(quality * 0.8, 0.0, 1.0)})
	elif query == "place":
		for b in _blocks_sorted(city):
			if not _first_business(npc_state, int(b["id"])).is_empty() or b.get("landmark") != null:
				hits.append({"kind": "place", "block_id": int(b["id"]), "name": str(b.get("zoning", "")), "quality": quality})
	elif query == "hint":
		var fixers = _npcs().resolve_role(npc_state, {"block_id": asker_block, "occupation": "fixer"})
		if not fixers.is_empty():
			hits.append({"kind": "hint", "text": "a fixer hangs out on this block", "block_id": asker_block, "quality": quality})
	return hits

static func _directions_quality(city: Dictionary, _npc_state: Dictionary, asker_block: int) -> float:
	var w := 0.5
	for b in city["blocks"]:
		if int(b["id"]) == asker_block:
			w = float(b.get("wealth", 0.5))
			break
	return clampf(BASE_KNOWLEDGE + KNOWLEDGE_WEIGHT * w, 0.0, 1.0)

# --- compact summary (for the M15 narrative compactor feed) ------------------

static func quest_summary(q: Dictionary) -> Dictionary:
	return {"id": q.get("id"), "origin": q.get("origin"), "state": q.get("state"),
		"objective": q.get("objective", {}).get("type"),
		"locator": _locator_summary(q.get("locator", {})),
		"clue_blocks": _clue_blocks(q)}

static func _locator_summary(loc: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for f in LOCATOR_FIELDS:
		out[f] = loc.get(f)
	return out

static func _clue_blocks(q: Dictionary) -> Array:
	var out: Array = []
	for s in q.get("clues", [{}])[0].get("sites", []):
		out.append(int(s.get("block_id", 0)))
	return out

# =============================================================================
# internal helpers
# =============================================================================

static func _blocks_sorted(city: Dictionary) -> Array:
	var arr = city["blocks"].duplicate()
	arr.sort_custom(func(a, b): return int(a["id"]) < int(b["id"]))
	return arr

static func _pick(pool: Array, qs: Dictionary):
	if pool.is_empty():
		return null
	var n = _rng().rand_below(qs, pool.size())
	return pool[n]

static func _npc(npc_state: Dictionary, id) -> Dictionary:
	for n in npc_state.get("npcs", []):
		if str(n.get("id")) == str(id):
			return n
	return {}

static func _npc_exists(npc_state: Dictionary, id) -> bool:
	if id == null:
		return false
	for n in npc_state.get("npcs", []):
		if str(n.get("id")) == str(id):
			return true
	return false

static func _biz_by_id(npc_state: Dictionary, id) -> Dictionary:
	for bz in npc_state.get("businesses", []):
		if str(bz.get("id")) == id:
			return bz
	return {}

static func _biz_exists(npc_state: Dictionary, id) -> bool:
	for bz in npc_state.get("businesses", []):
		if str(bz.get("id")) == id:
			return true
	return false

static func _report_ref_exists(npc_state: Dictionary, id) -> bool:
	for r in npc_state.get("reports", []):
		if str(r.get("id")) == id:
			return true
	return false

static func _first_business(npc_state: Dictionary, bid: int) -> Dictionary:
	for bz in npc_state.get("businesses", []):
		if int(bz.get("block_id", -1)) == bid:
			return bz
	return {}

static func _has_fixer(npc_state: Dictionary, bid: int) -> bool:
	return not _npcs().resolve_role(npc_state, {"occupation": "fixer", "block_id": bid}).is_empty()

static func _block_faction_role(city: Dictionary, npc_state: Dictionary, bid: int) -> Dictionary:
	var best: Dictionary = {}
	var best_inf := -1.0
	for r in _npcs().resolve_role(npc_state, {"block_id": bid}):
		var n = _npc(npc_state, r)
		var fac = str(n.get("faction", ""))
		if fac == "" or fac == "civilian":
			continue
		var inf = _topo().influence(city, fac, bid)
		if inf > best_inf:
			best_inf = inf
			best = {"id": r, "faction": fac, "role": str(n.get("role", "")), "block_id": bid}
	return best

static func _rival_faction(fac: String) -> String:
	if fac == "police":
		return "gang"
	if fac == "corp":
		return "gang"
	return ""

static func _faction_matches_rival(fac: String, rival: String) -> bool:
	if rival == "gang":
		return fac.begins_with("gang_")
	return fac == rival

static func _pick_target_faction(city: Dictionary, npc_state: Dictionary, bid: int, rival: String, qs: Dictionary) -> Dictionary:
	var candidates: Array = []
	var pool: Array = [bid]
	for nb in _hub_neighbors_safe(city, bid):
		pool.append(int(nb))
	for b in pool:
		for rid in _npcs().resolve_role(npc_state, {"block_id": int(b)}):
			var n = _npc(npc_state, rid)
			if _faction_matches_rival(str(n.get("faction", "")), rival) and not candidates.has(rid):
				candidates.append(rid)
	if candidates.is_empty():
		return {}
	var chosen = _pick(candidates, qs)
	return _npc(npc_state, chosen)

static func _pick_target_role(city: Dictionary, npc_state: Dictionary, bid: int, exclude_id: String, qs: Dictionary) -> Dictionary:
	var candidates: Array = []
	var pool: Array = [bid]
	for nb in _hub_neighbors_safe(city, bid):
		pool.append(int(nb))
	for b in pool:
		for rid in _npcs().resolve_role(npc_state, {"block_id": int(b)}):
			if str(rid) == str(exclude_id):
				continue
			var n = _npc(npc_state, rid)
			if str(n.get("role", "")) != "fixer" and not candidates.has(rid):
				candidates.append(rid)
	if candidates.is_empty():
		return {}
	var chosen = _pick(candidates, qs)
	return _npc(npc_state, chosen)

static func _has_crime(crime_state: Dictionary, bid: int) -> bool:
	for c in crime_state.get("crimes", []):
		if int(c.get("block_id", -1)) == bid and not bool(c.get("resolved", false)):
			return true
	return false

static func _police_hq(city: Dictionary) -> int:
	for b in city["blocks"]:
		if str(b.get("hq", "")) == "police":
			return int(b["id"])
	# fall back to the block with the strongest police influence (§11.128)
	var best := -1
	var bi := -1.0
	for b in city["blocks"]:
		var inf = _topo().influence(city, "police", int(b["id"]))
		if inf > bi:
			bi = inf
			best = int(b["id"])
	return best

static func _home_block(npc_state: Dictionary, id) -> Variant:
	var npc_id = str(id)
	# only NPCs have a schedule; biz/bid ids resolve to null (§11.127)
	if not _npc_exists(npc_state, npc_id):
		return null
	var r = _npcs().location_at(npc_state, npc_id, "night")
	if r != null and r.get("place_id") != null:
		return int(r["place_id"])
	return null

static func _alt_block(city: Dictionary, bid: int) -> int:
	var nb = _hub_neighbors_safe(city, bid)
	if not nb.is_empty():
		return int(nb[0])
	return bid

static func _hub_neighbors_safe(city: Dictionary, bid: int) -> Array:
	# Topology.hub_neighbors throws on a block without a hub entry; guard it so
	# block ids (biz blocks, etc.) never crash generation (§11.126/§11.127).
	var key = "_hubs_" + str(bid)
	if city.has(key):
		var hub = city[key]
		if hub != null:
			var nb = hub.get("neighbors", [])
			if nb != null and not nb.is_empty():
				return nb
	return []

static func _block_exists(city: Dictionary, bid: int) -> bool:
	for b in city["blocks"]:
		if int(b["id"]) == bid:
			return true
	return false

static func _ref_as_int(ref) -> int:
	if ref == null:
		return -1
	if typeof(ref) == TYPE_INT:
		return int(ref)
	if typeof(ref) == TYPE_STRING and str(ref).is_valid_int():
		return int(ref)
	return -1
