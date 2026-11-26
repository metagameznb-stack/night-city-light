# core/RateLimiter.gd — quest-offer throttle for M15 (§15, Mike's "don't let
# everyone swarm you"). Without a limiter a living city with thousands of NPCs
# would hand the player a side-quest every ten steps. This caps *concurrent*
# offers and *recency* so the world stays busy but never spammy. Fully
# deterministic (no RNG), state lives in npc_state["narrative_rate"].
#
#   var R = load("res://scripts/core/RateLimiter.gd")
#   var ok = R.can_offer(npc_state, "fixer_3", block=7, activity="make_money", hour=100)
#   R.record(npc_state, "fixer_3", 7, "make_money", 100)      # on accept
#   R.release(npc_state, "fixer_3", 7, 100)                   # on quest completion
extends RefCounted

# defaults (overridable per call via `rules`)
const DEFAULTS := {
	"cooldown_hours": 24,    # a giver won't re-offer within this window
	"block_cap": 2,          # max concurrent active offers from one block
	"player_active_cap": 5,  # max concurrent active narrative quests for a player
	"activity_window": 72,   # hours
	"activity_cap": 1,       # max offers of the SAME activity in activity_window
}

static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	if not npc_state.has("narrative_rate") or not (npc_state["narrative_rate"] is Dictionary):
		npc_state["narrative_rate"] = {"history": [], "active": {}}
	return npc_state["narrative_rate"]

static func _rules(opts: Dictionary) -> Dictionary:
	var r := {}
	for k in DEFAULTS.keys():
		r[k] = opts.get(k, DEFAULTS[k])
	return r

# A record of one offer attempt; kept for cooldown/cap math and dropped when old.
static func _prune(state: Dictionary, hour: int, cooldown: int) -> void:
	var cutoff = hour - cooldown
	var keep: Array = []
	for rec in state["history"] as Array:
		if int(rec.get("hour", 0)) >= cutoff:
			keep.append(rec)
	state["history"] = keep

# Can `giver_id` (on `block`) offer `activity` to the player at `hour`?
# Honors cooldown, per-block concurrent cap, per-player active cap and the
# per-activity throttle. Pure: reads state, returns bool.
static func can_offer(npc_state: Dictionary, giver_id, block: int, activity: String,
		hour: int, opts: Dictionary = {}) -> bool:
	var st = create(city_ref(npc_state), npc_state)
	var r = _rules(opts)
	_prune(st, hour, int(r["cooldown_hours"]))

	var gid = str(giver_id)
	# 1) cooldown: this giver hasn't offered within the window
	for rec in st["history"] as Array:
		if str(rec.get("giver")) == gid and (hour - int(rec.get("hour", hour))) < int(r["cooldown_hours"]):
			return false

	# 2) per-block concurrent cap: how many active offers already live on this block
	var block_active := 0
	for pb in st["active"].keys():
		for rec in st["active"][pb] as Array:
			if int(rec.get("block")) == block:
				block_active += 1
	if block_active >= int(r["block_cap"]):
		return false

	# 3) per-player active cap: total live narrative quests for this player's block
	var player_active = int((st["active"].get(str(block), []) as Array).size())
	if player_active >= int(r["player_active_cap"]):
		return false

	# 4) per-activity throttle: same activity offered too often in the window
	var activity_hits := 0
	var window = int(r["activity_window"])
	for rec in st["history"] as Array:
		if str(rec.get("activity")) == str(activity) and (hour - int(rec.get("hour", hour))) < window:
			activity_hits += 1
	if activity_hits >= int(r["activity_cap"]):
		return false

	return true

# Record an accepted offer so cooldown/caps apply to future attempts.
static func record(npc_state: Dictionary, giver_id, block: int, activity: String,
		hour: int, opts: Dictionary = {}) -> void:
	var st = create(city_ref(npc_state), npc_state)
	var r = _rules(opts)
	_prune(st, hour, int(r["cooldown_hours"]))
	st["history"].append({"giver": str(giver_id), "block": block,
		"activity": str(activity), "hour": hour})
	var key = str(block)
	var list = st["active"].get(key, []) as Array
	list.append({"giver": str(giver_id), "block": block,
		"activity": str(activity), "hour": hour})
	st["active"][key] = list

# Release a quest (completed / abandoned) so the per-player/per-block slot frees.
static func release(npc_state: Dictionary, giver_id, block: int, hour: int) -> void:
	var st = create(city_ref(npc_state), npc_state)
	var key = str(block)
	var list = st["active"].get(key, []) as Array
	var kept: Array = []
	for rec in list:
		if str(rec.get("giver")) != str(giver_id) or int(rec.get("hour", -1)) != hour:
			kept.append(rec)
	st["active"][key] = kept

static func city_ref(npc_state: Dictionary) -> Dictionary:
	return {}
