# core/Narrative.gd — M15 orchestrator (§15, §2.3, §13).
#
# The single entry point for "give the character an activity, get a plausible
# quest". It chains: rate-limit -> compact context -> propose candidate ->
# engine validation + binding -> (only then) record + append to the authoritative
# quest list. The LLM never writes state: propose() only produces a candidate,
# NarrativeQuest.bind() is the authority, and only this module appends to
# npc_state["quests"].
#
#   var Nar = load("res://scripts/core/Narrative.gd")
#   Nar.create(city, npc_state)
#   Nar.offer(city, npc_state, "fixer_3", player_block=7, "make_money", hour=100)
#     -> {"offered": true, "quest": {...}, "narrative": {hook, reasoning}}
#   Nar.suggest(city, npc_state, player_block=7, hour=100)   # world drives it
extends RefCounted

static func _rate() -> Object: return load("res://scripts/core/RateLimiter.gd")
static func _llm() -> Object: return load("res://scripts/core/NarrativeLLM.gd")
static func _gate() -> Object: return load("res://scripts/core/NarrativeQuest.gd")

# --- lifecycle ---------------------------------------------------------------

static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	return _rate().create(city, npc_state)

# --- explicit offer (a known giver offers to the player) ---------------------

static func offer(city: Dictionary, npc_state: Dictionary, target_id, player_block: int,
		activity: String, hour: int, opts: Dictionary = {}) -> Dictionary:
	var R = _rate()
	if not R.can_offer(npc_state, target_id, player_block, activity, hour, opts):
		return {"offered": false, "reason": "rate_limited", "quest": null}
	var out = _llm().propose(city, npc_state, target_id, player_block, activity, opts)
	var res = _gate().bind(city, npc_state, out["candidate"], target_id, hour, opts)
	if not res["valid"]:
		return {"offered": false, "reason": "rejected", "reasons": res["reasons"], "quest": null}
	var quest = _finalize(npc_state, res["quest"], target_id, hour)
	R.record(npc_state, target_id, player_block, activity, hour, opts)
	return {"offered": true, "quest": quest, "narrative": out["candidate"].get("narrative", {})}

# --- world-driven suggestion (idle player; the world may offer something) -----

# Pick a few distinct giver types near the player's block, try one offer each,
# return the accepted quests. The rate limiter guarantees this can't swarm the
# player: once a block/player cap is hit, further offers are throttled.
static func suggest(city: Dictionary, npc_state: Dictionary, player_block: int,
		hour: int, opts: Dictionary = {}) -> Array:
	var givers = _givers_near(city, npc_state, player_block)
	var offers: Array = []
	for g in givers:
		if offers.size() >= int(opts.get("max_offers", 1)):
			break
		var r = offer(city, npc_state, g["id"], player_block, g.get("activity", "curiosity"), hour, opts)
		if r["offered"]:
			offers.append({"giver": g["id"], "activity": g.get("activity"), "quest": r["quest"],
				"narrative": r["narrative"]})
	return offers

# --- helpers -----------------------------------------------------------------

static func _finalize(npc_state: Dictionary, q: Dictionary, giver_id, hour: int) -> Dictionary:
	var qs = npc_state.get("quests", []) as Array
	if qs == null:
		qs = []
	q["id"] = "nq_" + str(int(qs.size()))
	q["giver"] = {"id": str(giver_id)}
	q["state"] = "active"
	q["accepted_hour"] = hour
	qs.append(q)
	npc_state["quests"] = qs
	return q

# Distinct giver types around the player's block (block + road-neighbours).
# activity is chosen per role so the narrative variety is bounded and true.
static func _givers_near(city: Dictionary, npc_state: Dictionary, block: int) -> Array:
	var neigh: Array = [block]
	for nb in _topo().hub_neighbors(city, block):
		neigh.append(int(nb))
	var seen := {}
	var out: Array = []
	var roles = (npc_state.get("roles", []) as Array) + (npc_state.get("npcs", []) as Array)
	for n in roles:
		var nb = int(n.get("block_id", -1))
		if not neigh.has(nb):
			continue
		var gid = str(n.get("id"))
		if seen.has(gid) or not bool(n.get("alive", true)):
			continue
		seen[gid] = true
		var role = str(n.get("role", n.get("occupation", "resident")))
		var activity := "curiosity"
		if role == "fixer" or "fixer" in role:
			activity = "make_money"
		elif role == "business owner":
			activity = "make_money"
		elif str(n.get("faction", "")).to_lower() in ["gang", "gang_0", "corp", "police"]:
			activity = "get_involved"
		out.append({"id": gid, "activity": activity})
	return out

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
