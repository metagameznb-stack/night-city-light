# tests/QuestsTest.gd — quests, information and discovery (§11).
#
# Typed quest grammar, deterministic target binding to REAL entities (with an
# explicitly supported world-state fallback), continuity (the fixer redirects,
# never blocks) and locators/ask_for_directions. Builds on Topo/NPCs exactly
# like the other suites; the "quests" sub-seed is independent (§2.1). Pure
# functions => byte-identical across processes.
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
	var Q = load("res://scripts/core/Quests.gd")

	var city = Topo.create(12345)
	var npc_state = N.create(city, 12345)
	var crime_state = C.create(city, npc_state)
	C.register(crime_state, {"kind": "theft", "block_id": 3, "evidence": {"discovery": true}})
	C.register(crime_state, {"kind": "gunfire", "block_id": 7, "evidence": {"recording": true}})
	var quests = Q.generate(city, npc_state, crime_state)
	# no crime context still yields quests (fixer/business/faction sources)
	var quests_nocrime = Q.generate(city, npc_state)

	var city2 = Topo.create(999)
	var npc_state2 = N.create(city2, 999)
	var quests2 = Q.generate(city2, npc_state2)

	# ========================================================================
	# SEED / DETERMINITY (§2.1)
	# ========================================================================
	var st = Q.create(city, npc_state)
	var st_other = Q.create(Topo.create(999), {"seed": 999})
	var st2 = Q.create(city, npc_state)
	TOP.call("quests sub-seed independent of the master seed", st["seed"] != 12345)
	TOP.call("quests sub-seed independent of another world", st["seed"] != st_other["seed"])
	TOP.call("independent sub-seed is stable across two creates", st["seed"] == st2["seed"])
	# identical scripted sequence on two fresh states -> identical snapshot (§2.1)
	var cs_fresh = C.create(city, npc_state)
	C.register(cs_fresh, {"kind": "theft", "block_id": 3, "evidence": {"discovery": true}})
	C.register(cs_fresh, {"kind": "gunfire", "block_id": 7, "evidence": {"recording": true}})
	TOP.call("generate() is deterministic (byte-identical JSON)",
		JSON.stringify(quests) == JSON.stringify(Q.generate(city, npc_state, cs_fresh)))
	# same world -> same quests as a fresh generate
	TOP.call("re-generating the same world is stable",
		JSON.stringify(quests) == JSON.stringify(Q.generate(city, npc_state, crime_state)))
	# different master seed -> different quests
	TOP.call("different master seed changes quest set",
		JSON.stringify(quests) != JSON.stringify(quests2))
	TOP.call("quest ids are gap-free and unique", _ids_gap_free(_ids(quests)))
	TOP.call("quest origins are a known subset", _all_in(_origins(quests)))

	# ========================================================================
	# STRUCTURE — every quest (§11.126 / §13.151)
	# ========================================================================
	for q in quests:
		TOP.call("quest " + str(q["id"]) + " has a locator key", q.has("locator"))
		TOP.call("quest " + str(q["id"]) + " has an objective key", q.has("objective"))
		TOP.call("quest " + str(q["id"]) + " has a clues key", q.has("clues"))
		# locator: at least one of the §11.128 fields is set
		var loc = q["locator"]
		var locator_full := false
		for f in ["job", "clothing", "name", "address", "known_location"]:
			if loc.get(f) != null:
				locator_full = true
		TOP.call("quest " + str(q["id"]) + " locator is complete (§11.128)", locator_full)
		# objective is one of the six typed objectives
		TOP.call("quest " + str(q["id"]) + " objective type is known",
			["locate", "retrieve", "deliver", "investigate", "neutralize", "escort"].has(q["objective"]["type"]))
		# validation passes (target binds to a real entity or a supported fallback)
		var v = Q._validate(city, npc_state, q)
		TOP.call("quest " + str(q["id"]) + " validates (viable: " + v["reason"] + ")", v["valid"])
		# objective binds to a real entity or has a fallback block
		var binds = _binds_real(city, npc_state, q)
		TOP.call("quest " + str(q["id"]) + " binds to a real entity/fallback", binds)
		# every clue site points at an existing block (§11.127)
		var sites = q["clues"][0]["sites"]
		TOP.call("quest " + str(q["id"]) + " has clue sites", not sites.is_empty())
		var sites_ok := true
		for s in sites:
			if not _block_exists(city, int(s["block_id"])):
				sites_ok = false
		TOP.call("quest " + str(q["id"]) + " all clue sites resolve to existing blocks", sites_ok)
		# at least one of the four fallback site kinds (§11.127)
		var has_known_site := false
		for s in sites:
			if ["on_person", "at_work", "in_home", "alternative"].has(s["kind"]):
				has_known_site = true
		TOP.call("quest " + str(q["id"]) + " uses a known clue site kind", has_known_site)

	# every generated quest should bind cleanly (no discarded quests)
	for q in quests:
		TOP.call("quest " + str(q["id"]) + " objective.block_id exists",
			q["objective"]["block_id"] != null and _block_exists(city, int(q["objective"]["block_id"])))

	# a world-state still generates quests without crime data
	TOP.call("generation works with no crime context", not quests_nocrime.is_empty())

	# ========================================================================
	# ORIGIN COVERAGE (§11.126)
	# ========================================================================
	var kinds := {"fixer": 0, "business": 0, "faction": 0, "world": 0}
	for q in quests:
		if kinds.has(q["origin"]):
			kinds[q["origin"]] += 1
	TOP.call("world quests created from crime reports (§11.126)", kinds["world"] >= 1)
	TOP.call("business quests created (§11.126)", kinds["business"] >= 1)
	TOP.call("faction quests created (§11.126)", kinds["faction"] >= 1)
	TOP.call("fixer quests created (§11.126)", kinds["fixer"] >= 1)
	# a world quest is an investigation; a fixer quest is locate/retrieve
	# (deterministic pick), etc. — origin matches objective shape
	for q in quests:
		if q["origin"] == "world":
			TOP.call("world quest is an investigation (§11.126/§11.128)", q["objective"]["type"] == "investigate")
		if q["origin"] == "faction":
			TOP.call("faction quest targets a real NPC or block",
				_bind_target(city, npc_state, q) != null or _fallback(city, q) >= 0)

	# ========================================================================
	# CONTINUITY (§11.127 — the fixer redirects, never blocks)
	# ========================================================================
	var q_target = _quest_with_npc_target(quests)
	if q_target != null:
		var tid = q_target["objective"]["target_ref"]
		TOP.call("continuity: found a quest with a live NPC target", N.is_alive(npc_state, str(tid)))
		# before death it stays active (no redirect)
		var before = Q._finish(city, npc_state, _clone(q_target))
		var copy = _clone(q_target)
		TOP.call("continuity: untouched quest stays 'active'", copy["state"] == "active")
		# kill the target NPC, then run continuity
		N.kill(npc_state, str(tid))
		var redir = Q.ensure_continuity(npc_state, copy)
		TOP.call("continuity: dead target -> quest is 'redirected'", redir["state"] == "redirected")
		# redirected quest still carries a viable location (§11.127)
		var loc_after = redir["objective"].get("location")
		var fb_after = redir["objective"].get("fallback_location")
		TOP.call("continuity: redirected quest has a viable location",
			(loc_after != null and _block_exists(city, int(loc_after))) or
			(fb_after != null and _block_exists(city, int(fb_after))))
		# redirected clue sites still resolve to existing blocks
		var sites_after_ok := true
		for s in redir["clues"][0]["sites"]:
			if not _block_exists(city, int(s["block_id"])):
				sites_after_ok = false
		TOP.call("continuity: redirected clue sites all exist", sites_after_ok)
		TOP.call("continuity: redirected quest still validates", Q._validate(city, npc_state, redir)["valid"])
	else:
		TOP.call("continuity: at least one NPC-targeted quest exists to test", false)

	# ========================================================================
	# LOCATORS / ask_for_directions (§11.128)
	# ========================================================================
	var market_hit = _first_by_kind(Q.ask_for_directions(city, npc_state, 1, "market"), "market")
	TOP.call("ask_for_directions market finds the market/bazaar block", market_hit != null)
	var prec_hit = _first_by_kind(Q.ask_for_directions(city, npc_state, 1, "precinct"), "precinct")
	TOP.call("ask_for_directions precinct finds a police block", prec_hit != null)
	var hq_hits = Q.ask_for_directions(city, npc_state, 1, "hq")
	TOP.call("ask_for_directions hq lists faction HQ blocks", not hq_hits.is_empty())
	var person_hits = Q.ask_for_directions(city, npc_state, 1, "person")
	TOP.call("ask_for_directions person lists role NPCs", not person_hits.is_empty())
	var place_hits = Q.ask_for_directions(city, npc_state, 1, "place")
	TOP.call("ask_for_directions place lists blocks with businesses/landmarks", not place_hits.is_empty())
	for h in person_hits:
		TOP.call("ask_for_directions quality is in [0,1]", float(h["quality"]) >= 0.0 and float(h["quality"]) <= 1.0)
		break
	# quality rises with the asker's block wealth (§11.128: knowledge-weighted)
	var rich_block := 1
	var poor_block := 1
	for b in city["blocks"]:
		if float(b.get("wealth", 0.0)) >= 0.8:
			rich_block = int(b["id"])
		if float(b.get("wealth", 0.0)) <= 0.2:
			poor_block = int(b["id"])
	if rich_block != 1 or poor_block != 1:
		var qr = Q._directions_quality(city, npc_state, rich_block)
		var qp = Q._directions_quality(city, npc_state, poor_block)
		TOP.call("ask_for_directions richer block yields higher knowledge quality", qr >= qp)

	# ========================================================================
	# DETERMINISM OF ask_for_directions (§2.1): same world -> same hits
	# ========================================================================
	var qa1 = Q.ask_for_directions(city, npc_state, 1, "person")
	var qa2 = Q.ask_for_directions(city, npc_state, 1, "person")
	var qb1 = Q.ask_for_directions(city2, npc_state2, 1, "person")
	TOP.call("ask_for_directions is deterministic per world",
		JSON.stringify(qa1) == JSON.stringify(qa2))
	TOP.call("ask_for_directions differs between worlds",
		JSON.stringify(qa1) != JSON.stringify(qb1))

	# ========================================================================
	# quest_summary feed (§11.128 -> M15 narrative compactor)
	# ========================================================================
	if not quests.is_empty():
		var s = Q.quest_summary(quests[0])
		TOP.call("quest_summary exposes id/origin/objective/locator/clue_blocks",
			s.has("id") and s.has("origin") and s.has("objective") and s.has("locator") and s.has("clue_blocks"))
		TOP.call("quest_summary clue_blocks are all real", _all_real_blocks(city, s["clue_blocks"]))

	# report
	return stats

# --- helpers -----------------------------------------------------------------

static func _ids(quests: Array) -> Array:
	var out: Array = []
	for q in quests:
		out.append(str(q["id"]))
	return out

static func _origins(quests: Array) -> Array:
	var out: Array = []
	for q in quests:
		out.append(str(q["origin"]))
	return out

static func _ids_gap_free(a: Array) -> bool:
	# ids are "q_0","q_1",… assigned per appended quest => unique AND gap-free
	var seen := {}
	for i in a.size():
		var expect = "q_" + str(i)
		if a[i] != expect:
			return false
		if seen.has(a[i]):
			return false
		seen[a[i]] = true
	return true

static func _all_in(a: Array) -> bool:
	var known := ["fixer", "business", "faction", "world"]
	for x in a:
		if not known.has(x):
			return false
	return true

static func _block_exists(city: Dictionary, bid: int) -> bool:
	for b in city["blocks"]:
		if int(b["id"]) == bid:
			return true
	return false

static func _binds_real(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> bool:
	var N = load("res://scripts/core/NPCs.gd")
	var obj = q["objective"]
	var ref = obj.get("target_ref")
	if ref != null:
		if _biz_exists(npc_state, str(ref)):
			return true
		if _is_real_npc(npc_state, ref) and N.is_alive(npc_state, ref):
			return true
		var bid = _to_int(ref)
		if bid >= 0 and _block_exists(city, bid):
			return true
	var fb = obj.get("fallback_location")
	if fb != null:
		var fbid = _to_int(fb)
		if fbid >= 0 and _block_exists(city, fbid):
			return true
	return false

static func _bind_target(city: Dictionary, npc_state: Dictionary, q: Dictionary) -> Variant:
	var N = load("res://scripts/core/NPCs.gd")
	var ref = q["objective"].get("target_ref")
	if ref == null:
		return null
	if _biz_exists(npc_state, str(ref)):
		return ref
	if _is_real_npc(npc_state, ref) and N.is_alive(npc_state, ref):
		return ref
	var bid = _to_int(ref)
	if bid >= 0 and _block_exists(city, bid):
		return bid
	return null

static func _fallback(city: Dictionary, q: Dictionary) -> int:
	var fb = q["objective"].get("fallback_location")
	if fb == null:
		return -1
	return _to_int(fb)

static func _biz_exists(npc_state: Dictionary, id) -> bool:
	for bz in npc_state.get("businesses", []):
		if str(bz.get("id")) == str(id):
			return true
	return false

# Safe membership test — guards is_alive() from receiving biz/bid refs.
static func _is_real_npc(npc_state: Dictionary, ref) -> bool:
	var rid = str(ref)
	for n in npc_state.get("npcs", []):
		if str(n.get("id")) == rid:
			return true
	return false

static func _to_int(ref) -> int:
	if ref == null:
		return -1
	if typeof(ref) == TYPE_INT:
		return int(ref)
	if typeof(ref) == TYPE_STRING and str(ref).is_valid_int():
		return int(ref)
	return -1

static func _quest_with_npc_target(quests: Array):
	for q in quests:
		if str(q["objective"].get("target_kind", "")) == "npc" and q["objective"].get("target_ref") != null:
			return q
	return null

static func _first_by_kind(hits: Array, kind: String):
	for h in hits:
		if str(h.get("kind", "")) == kind:
			return h
	return null

static func _all_real_blocks(city: Dictionary, blocks: Array) -> bool:
	for b in blocks:
		if not _block_exists(city, int(b)):
			return false
	return true

static func _clone(q: Dictionary) -> Dictionary:
	return q.duplicate(true)
