# core/Search.gd — per-container search
#
# §6 "Searching furniture happens per container; each room contains 0-1 generated
# items placed by wealth, category and tier. Base search time ~3s - 10ms per
# Search skill level (floor 0.5s). Access precedes search. Search noise raises
# witness awareness (Stealth); search time scales +10s per witness."
#
# Model: a "container" is any searchable thing (furniture, body, van) carrying an
# optional lock and a pre-seeded items array. Presence of loot is generated up
# front (wealth/tier) and independent of the search check; the check reveals it.
# Determinism mirrors Combat: rolls come from _skills().resolve / _skills().roll0 on the
# skills sub-seed, keyed by container id + witness id, so order-independent.

extends RefCounted

static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

# Base search noise a searcher makes (before Stealth reduces it). PROVISIONAL.
const SEARCH_NOISE := 0.30
# Per-skill-level time saving, seconds. §6 says 10 ms; talent is stored 0..1 so a
# "level" is talent*100 (0..100). Tunable (§12).
const TIME_PER_LEVEL := 0.010
const SEARCH_BASE := 3.0
const SEARCH_FLOOR := 0.5
const WITNESS_TIME := 10.0

# --- loot generation (wealth -> tier/category; deterministic) ----------------

# tier -> display name (§6: Appraisal reveals item quality).
const _TIER_NAME := {1:"scrap",2:"standard",3:"niche",4:"premium",5:"black-market"}

# 0-1 items placed by wealth (§6). Chance rises with block wealth.
static func room_has_item(wealth: float, master_seed: int, container_key: String) -> bool:
	var chance = clampf(0.15 + 0.60 * float(wealth), 0.0, 0.95)
	return _skills().roll0(master_seed, "roomitem_" + str(container_key)) < chance

# Pick one item's category/tier/weight/value from wealth. Placeholder catalog —
# the full items.md catalog (item_categories, name tables) is a follow-on; this
# returns structurally valid items with weight so carry math has something.
static func gen_item(wealth: float, master_seed: int, container_key: String) -> Dictionary:
	var cats := ["data", "tech", "parts", "medical", "junk", "weapons", "luxury"]
	var wt = _skills().roll0(master_seed, "itier_" + str(container_key))
	var tier = 1 + int(wt * (1 + int(clampf(float(wealth), 0.0, 1.0) * 4)))
	tier = clampi(tier, 1, 5)
	var cat = cats[clampi(int(_skills().roll0(master_seed, "icat_" + str(container_key)) * cats.size()), 0, cats.size() - 1)]
	var weight_by_tier := {1: 0.2, 2: 0.5, 3: 1.0, 4: 2.0, 5: 4.0}
	var value = int((0.5 + float(wealth)) * (1 + tier) * 10)
	return {"category": cat, "tier": tier, "weight": weight_by_tier[tier], "value": value}

# Seed a container's loot once (deterministic). Items persist regardless of who
# searches and when; the search check only reveals them.
static func seed_room(container: Dictionary, wealth: float, master_seed: int) -> Dictionary:
	var items := []
	if room_has_item(wealth, master_seed, container["id"]):
		items.append(gen_item(wealth, master_seed, container["id"]))
	container["items"] = items
	container["searched"] = false
	return container

# --- appraisal (§6) ----------------------------------------------------------

# Appraisal check: reveal detail the base search does NOT — a tier name, a local
# price trend ("stable"/"hot") and whether the item is restricted/stolen. The
# world facts (restricted flag, trend) are derived once from the skills sub-seed
# so they're independent of who searches; the *reveal* (whether detail surfaces at
# all) is the Appraisal skill check, easier at higher appraisal. Optional; search()
# only calls it when reveal_appraisal is true, keeping the baseline path byte-identical.
static func appraise(ss: Dictionary, actor_talents: Dictionary, container_key: String,
		extra: float = 0.0) -> Dictionary:
	var a = float(actor_talents.get("appraisal", 0.5))
	var level = maxi(1, int(a * 100))
	var diff = clampf(0.45 - 0.002 * float(level), 0.0, 0.9)
	var res = _skills().resolve(ss["seed"], actor_talents, "appraisal",
		diff, "appr_" + str(container_key), "appraise", extra)
	# world facts (order-independent, same for every appraiser): restricted/stolen
	var restricted = bool(_skills().roll0(ss["seed"], "rest_" + str(container_key)) < 0.15)
	# trend flips to "hot" with successful appraisal, more likely the higher the skill
	var hot_chance = clampf(0.10 + a * 0.4, 0.0, 1.0)
	var trend := "stable"
	if res["success"] and _skills().roll0(ss["seed"], "trend_" + str(container_key)) < hot_chance:
		trend = "hot"
	return {"success": res["success"], "rank": res["rank"],
		"restricted_stolen": restricted, "trend": trend}

# Total search time in seconds (§6): base - 10ms/skill-level, floor 0.5s, +10s
# per alerted witness. Pure — the same value the HUD progress bar computes from.
static func search_time(actor_talents: Dictionary, witnesses: int = 0) -> float:
	var st = float(actor_talents.get("search", 0.5))
	var level = maxi(1, int(st * 100))
	var t = clampf(SEARCH_BASE - TIME_PER_LEVEL * float(level), SEARCH_FLOOR, SEARCH_BASE)
	return t + WITNESS_TIME * float(witnesses)

# --- the search itself -------------------------------------------------------

# Search an *accessed* container. `witness_ids` are NPCs nearby who could hear.
# Returns success/time/items/witnessed so the caller feeds Awareness. `reveal_appraisal`
# (§6) opts into an Appraisal check that surfaces the item's quality / local price
# trend / restricted-stolen flag; off by default so existing callers are unchanged.
static func search(ss: Dictionary, container: Dictionary, actor_talents: Dictionary,
		witness_ids: Array = [], context: String = "search", extra: float = 0.0,
		reveal_appraisal = false) -> Dictionary:
	if not container.get("accessed", false):
		return {"success": false, "error": "not_accessed", "time": 0.0,
			"items": [], "witnessed": [], "rank": null}
	if container.get("searched", false):
		return {"success": false, "error": "already_searched", "time": 0.0,
			"items": container.get("items", []), "witnessed": [], "rank": null}

	# time: base - 10ms/skill-level, floor 0.5s, +10s per alerted witness (§6)
	var witnessed := _witness_awareness(ss, container, actor_talents, witness_ids)
	var t = search_time(actor_talents, int(witnessed.size()))

	# the search check (clutter = object modifier; district handled by caller)
	var res = _skills().resolve(ss["seed"], actor_talents, "search",
		clampf(float(container.get("clutter", 0.2)), 0.0, 0.9), container["id"], context, extra)
	var found := []
	if res["success"]:
		for it in container.get("items", []):
			found.append(it)
	container["searched"] = true
	var out := {"success": res["success"], "rank": res["rank"], "time": t,
		"items": found, "witnessed": witnessed, "check": res}
	# optional §6 appraisal reveal (off by default; additive to the return)
	if reveal_appraisal and res["success"] and found.size() > 0:
		out["appraisal"] = appraise(ss, actor_talents, container["id"], extra)
	return out

# Stealth vs base search noise; each witness rolls independently. Success = they
# do NOT notice; failure = they noticed (and will raise temperature upstream).
static func _witness_awareness(ss: Dictionary, container: Dictionary,
		actor_talents: Dictionary, witness_ids: Array) -> Array:
	var noticed := []
	for wid in witness_ids:
		var wr = _skills().resolve(ss["seed"], actor_talents, "stealth", SEARCH_NOISE,
			container["id"] + "_" + str(wid), "search_witness")
		if not wr["success"]:
			noticed.append(wid)
	return noticed
