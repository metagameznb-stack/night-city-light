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

# --- the search itself -------------------------------------------------------

# Search an *accessed* container. `witness_ids` are NPCs nearby who could hear.
# Returns success/time/items/witnessed so the caller feeds Awareness.
static func search(ss: Dictionary, container: Dictionary, actor_talents: Dictionary,
		witness_ids: Array = [], context: String = "search", extra: float = 0.0) -> Dictionary:
	if not container.get("accessed", false):
		return {"success": false, "error": "not_accessed", "time": 0.0,
			"items": [], "witnessed": [], "rank": null}
	if container.get("searched", false):
		return {"success": false, "error": "already_searched", "time": 0.0,
			"items": container.get("items", []), "witnessed": [], "rank": null}

	# time: base - 10ms/skill-level, floor 0.5s, +10s per alerted witness (§6)
	var st = float(actor_talents.get("search", 0.5))
	var level = maxi(1, int(st * 100))
	var t = clampf(SEARCH_BASE - TIME_PER_LEVEL * float(level), SEARCH_FLOOR, SEARCH_BASE)
	var witnessed := _witness_awareness(ss, container, actor_talents, witness_ids)
	t += WITNESS_TIME * float(witnessed.size())

	# the search check (clutter = object modifier; district handled by caller)
	var res = _skills().resolve(ss["seed"], actor_talents, "search",
		clampf(float(container.get("clutter", 0.2)), 0.0, 0.9), container["id"], context, extra)
	var found := []
	if res["success"]:
		for it in container.get("items", []):
			found.append(it)
	container["searched"] = true
	return {"success": res["success"], "rank": res["rank"], "time": t,
		"items": found, "witnessed": witnessed, "check": res}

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
