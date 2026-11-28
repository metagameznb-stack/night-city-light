# core/PlayerEntity.gd — the protagonist: a neutral operator on their FIRST DAY.
# (M19)
#
# Everything below is already built and verified in isolation; this module is the
# entity the world runs around. The other systems are all *aiming* at a player and
# nothing has ever produced one: UIState.status_panel reads player_block/player_pos,
# FactionStrategy tracks "player interference", Skills.create() accepts a player
# talent profile, Combat profiles every living thing. This wires them to a real,
# seed-derived human agent so the simulation is something you can actually PLAY.
#
# The concept (Mike: neutral operator, day one becoming a mercenary):
#   * faction = "neutral" — not a cop, not a corp, not a gang. Nobody trusts yet.
#   * money = 50 creds — broke, as a day-one operator should be.
#   * gear = fists + a set of basic lockpicks — the only tool a rookie has.
#   * reputation = 0.0 with every faction, wanted = 0 — a clean slate.
#   * talents = a plausible rookie spread (streetwise/awareness/athletics a touch
#     up, no netrunning or heavy-arms mastery yet) via Skills.player_talents().
#   * starts in a residential block (a safehouse to return to) at the market phase
#     hunts gigs during the day and goes home at night.
#
#   var P = load("res://scripts/core/PlayerEntity.gd")
#   var city = Topology.create(12345)
#   var me = P.create_player(city, 12345)                 # day-one operator dict
#   P.earn(me, 120); P.move_to_room(me, rid, nav_graph)   # act in the world
#   P.snapshot(me)                                         # HUD/consumer view
#
# Deterministic: every field is a pure function of (seed, city). Movement reads the
# real Nav graph; time-of-day maps to the schedule phase. No RNG mutates player
# state after creation, so two cities from the same seed are byte-identical.

extends RefCounted

const CORE_HP := 3        # matches Combat.gd CORE_HP
const NEUTRAL_FAC := "neutral"
const START_MONEY := 50.0 # day one — broke, P1
const START_DEBT := 0.0

# --- module refs (load()-ed, like every sibling) ------------------------------

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _build() -> Object: return load("res://scripts/core/Buildings.gd")
static func _nav() -> Object: return load("res://scripts/core/Nav.gd")
static func _skills() -> Object: return load("res://scripts/core/Skills.gd")
static func _combat() -> Object: return load("res://scripts/core/Combat.gd")
static func _clock() -> Object: return load("res://scripts/core/GameClock.gd")

static func _sb() -> Object: return load("res://scripts/core/SeedBank.gd")
static func _rng() -> Object: return load("res://scripts/core/RNG.gd")
static func _derive(seed: int, label: String) -> int: return _sb().derive(seed, label)

# --- rookie talent spread (day one; not yet a specialist) ---------------------
# Overrides layered on the full 0.5-default vocabulary (Skills.player_talents).
const _ROOKIE_TALENTS := {"streetwise": 0.55, "awareness": 0.55, "athletics": 0.55,
	"survival": 0.55, "stealth": 0.50, "search": 0.50, "reflexes": 0.50,
	"intimidation": 0.45, "persuasion": 0.45, "driving": 0.45, "hacking": 0.30,
	"engineering": 0.25, "lockpicking": 0.40, "business": 0.30, "charisma": 0.40}

# --- main entry ---------------------------------------------------------------

static func create_player(city: Dictionary, seed: int, overrides: Dictionary = {}) -> Dictionary:
	var over = overrides.get("talents", {}) if overrides is Dictionary else {}
	var sb = _rng().new_state(_derive(seed, "player_start"))
	var home := _home_block_id(city, sb)
	var home_pos = position_on_block(city, home)
	var talents = _skills().player_talents(_merge(_ROOKIE_TALENTS, over))
	return {
		"id": "player", "name": "Rook", "kind": "player",
		"role": "mercenary", "occupation": "mercenary",
		"faction": NEUTRAL_FAC,
		# --- position (street level to start; a safehouse in a residential block) ---
		"home_block_id": home, "block_id": home,
		"building_id": "b" + str(home), "room_id": null,
		"layer": "street", "floor_index": 0,
		"x": home_pos[0], "y": home_pos[1],
		"city_ref": city,   # kept for topology lookups; excluded from snapshot()
		# --- body ---
		"hp": CORE_HP,
		"combat": _combat_profile("player"),
		"weapon": "fists",
		# --- economy (day one) ---
		"money": START_MONEY, "debt": START_DEBT, "wanted": 0.0,
		# --- standing in the city (all factions neutral, clean slate) ---
		"reputation": _initial_rep(city),
		# --- gear + skills + quests ---
		"talents": talents,
		"inventory": _starting_inventory(),
		"schedule": _schedule(home),
		"current_phase": _phase_at_hour(8),
		"quests": [],
		"status": "active",
		"day": 1,
	}

# --- identity / position ------------------------------------------------------

static func block_of(p: Dictionary) -> int: return int(p.get("block_id", 0))
static func pos_of(p: Dictionary) -> Array: return [float(p.get("x", 0.0)), float(p.get("y", 0.0))]
static func room_of(p: Dictionary): return p.get("room_id", null)
static func faction_of(p: Dictionary) -> String: return str(p.get("faction", NEUTRAL_FAC))

static func position_on_block(city: Dictionary, block_id: int) -> Array:
	for b in city["blocks"]:
		if int(b["id"]) == int(block_id):
			return [float(b["x"]), float(b["y"])]
	return [0.0, 0.0]

static func _has_block(city: Dictionary, block_id: int) -> bool:
	for b in city["blocks"]:
		if int(b["id"]) == int(block_id):
			return true
	return false

static func _home_block_id(city: Dictionary, sb) -> int:
	var res := []
	for b in city["blocks"]:
		if str(b["zoning"]) == "residential":
			res.append(int(b["id"]))
	if not res.is_empty():
		return res[_rng().rand_below(sb, res.size())]
	# no residential zone this seed — a day-one operator lives in the cheapest
	# block the city offers (affordable housing, wherever it is).
	var cheap := []
	var best := 2.0
	for b in city["blocks"]:
		var w = float(b["wealth"])
		if w < best:
			best = w; cheap = [int(b["id"])]
		elif w == best:
			cheap.append(int(b["id"]))
	return cheap[_rng().rand_below(sb, cheap.size())]

# --- movement (reads the REAL Nav graph) --------------------------------------

# Walk to a block (street level). Refuses a bogus block so the player never
# teleports somewhere the city doesn't contain.
static func set_block(p: Dictionary, city: Dictionary, block_id: int) -> Dictionary:
	if not _has_block(city, block_id):
		return p
	p["block_id"] = int(block_id)
	p["building_id"] = "b" + str(block_id)
	p["room_id"] = null
	p["layer"] = "street"
	var c = position_on_block(city, block_id)
	p["x"] = c[0]; p["y"] = c[1]
	return p

# Step inside a building: land in the ground-floor hall (lobby/corridor) where a
# day-one operator would actually be. `building` is a Buildings.gd building dict.
static func enter_building(p: Dictionary, building: Dictionary, graph: Dictionary) -> Dictionary:
	var floor = _ground_floor(building)
	if floor == null:
		return p
	p["building_id"] = str(building["id"])
	p["block_id"] = int(building["block_id"])
	p["room_id"] = str(floor["hallroom"])
	p["floor_index"] = int(floor["level_index"])
	p["layer"] = _layer_name(floor["level"])
	var c = _room_center(building, floor["hallroom"])
	p["x"] = c[0]; p["y"] = c[1]
	return p

# Path-find between rooms over the live graph and walk there. Unreachable => stay
# put (returns the unchanged player), never teleport through a wall.
static func move_to_room(p: Dictionary, graph: Dictionary, room_id: String) -> Dictionary:
	var cur = str(p.get("room_id", ""))
	if cur == "" or cur == str(room_id):
		return p
	var path = _nav().find_path(graph, cur, str(room_id))
	if path == null:
		return p
	_set_room(p, graph, str(room_id))
	return p

# Direct placement (tests / scripted cutscenes): assumes the room exists in graph.
static func set_room(p: Dictionary, graph: Dictionary, room_id: String) -> Dictionary:
	_set_room(p, graph, str(room_id))
	return p

static func _set_room(p: Dictionary, graph: Dictionary, room_id: String) -> void:
	p["room_id"] = room_id
	p["floor_index"] = int(_nav().floor_of_room(graph, room_id))
	p["layer"] = _nav().layer_of_room(graph, room_id)
	var node = graph["nodes"][room_id]
	p["x"] = float(node["x"]); p["y"] = float(node["y"])
	# a room lives in a building; record its block so block_of() stays honest.
	p["building_id"] = _building_for_room(graph, room_id)
	p["block_id"] = _block_for_building(p["building_id"])

# --- time / schedule (day-night loop) -----------------------------------------

# Advance the player to wherever the schedule says for the clock's current phase.
# Returns the block the player is now on. `market` blocks host day-time gig-hunting.
static func schedule_advance(p: Dictionary, clock: Dictionary) -> int:
	var phase = _phase_at_clock(clock)
	p["current_phase"] = phase
	var home := int(p.get("home_block_id", block_of(p)))
	var market := _market_block_id(p.get("city_ref", {}))
	for s in p.get("schedule", []):
		if s.get("phase") == phase:
			var pid = str(s.get("place_id"))
			if pid == "market" and market >= 0:
				set_block(p, p["city_ref"], market)
			elif pid == "home":
				set_block(p, p["city_ref"], home)
			# "road" = in transit: position holds until the destination lands.
	return block_of(p)

static func _phase_at_clock(clock: Dictionary) -> String:
	return _phase_at_hour(_clock().get_hour(clock))

static func _phase_at_hour(h: int) -> String:
	if h >= 5 and h < 7: return "morning"
	if h >= 7 and h < 9: return "am_commute"
	if h >= 9 and h < 17: return "daytime"
	if h >= 17 and h < 19: return "pm_commute"
	return "night"

# --- economy ------------------------------------------------------------------

static func money(p: Dictionary) -> float: return float(p.get("money", 0.0))

static func earn(p: Dictionary, amt: float) -> float:
	p["money"] = float(p.get("money", 0.0)) + float(amt)
	return p["money"]

# Returns false and spends nothing if the operator can't afford it (day-one broke).
static func pay(p: Dictionary, amt: float) -> bool:
	var cost = float(amt)
	if float(p.get("money", 0.0)) < cost:
		return false
	p["money"] = clampf(float(p["money"]) - cost, 0.0, 1.0e9)
	return true

static func can_afford(p: Dictionary, amt: float) -> bool:
	return float(p.get("money", 0.0)) >= float(amt)

# --- reputation / standing (all factions start neutral) -----------------------

static func rep_for(p: Dictionary, faction) -> float:
	var d = p.get("reputation", {})
	return float(d.get(str(faction), 0.0)) if d is Dictionary else 0.0

static func rep_change(p: Dictionary, faction, amt: float) -> float:
	var d = p.get("reputation", {})
	if not d is Dictionary:
		d = {}
	var key = str(faction)
	d[key] = clampf(float(d.get(key, 0.0)) + float(amt), -1.0, 1.0)
	p["reputation"] = d
	return d[key]

static func rep_all(p: Dictionary) -> Dictionary:
	return p.get("reputation", {}) if p.get("reputation") is Dictionary else {}

static func set_wanted(p: Dictionary, level: float) -> void:
	p["wanted"] = clampf(float(level), 0.0, 1.0)

# --- quests (day-one operator has an empty board; gigs land here) -------------

static func accept_quest(p: Dictionary, quest: Dictionary) -> bool:
	if not quest is Dictionary or not quest.has("id"):
		return false
	var qid = str(quest["id"])
	for q in p.get("quests", []):
		if str(q.get("id")) == qid:
			return false  # already on the board
	p["quests"].append(quest.duplicate(true))
	return true

static func complete_quest(p: Dictionary, quest_id) -> bool:
	var list = p.get("quests", []) as Array
	for i in range(list.size()):
		if str(list[i].get("id")) == str(quest_id):
			list.remove_at(i)
			return true
	return false

static func has_quest(p: Dictionary, quest_id) -> bool:
	for q in p.get("quests", []):
		if str(q.get("id")) == str(quest_id):
			return true
	return false

static func active_quests(p: Dictionary) -> Array:
	var out: Array = []
	for q in p.get("quests", []):
		out.append(str(q.get("id")))
	return out

# --- body ---------------------------------------------------------------------

static func hp(p: Dictionary) -> int: return int(p.get("hp", CORE_HP))
static func alive(p: Dictionary) -> bool: return hp(p) > 0

# --- consumer/HUD view (city_ref deliberately excluded for a clean snapshot) ---

static func snapshot(p: Dictionary) -> Dictionary:
	var inv: Array = []
	for it in p.get("inventory", []):
		inv.append(it.get("id"))
	return {
		"id": p.get("id"), "name": p.get("name"), "faction": faction_of(p),
		"block_id": block_of(p), "x": float(p.get("x", 0.0)), "y": float(p.get("y", 0.0)),
		"room_id": room_of(p), "layer": p.get("layer"),
		"hp": hp(p), "money": money(p), "debt": float(p.get("debt", 0.0)),
		"wanted": float(p.get("wanted", 0.0)),
		"reputation": rep_all(p), "talents": p.get("talents", {}),
		"inventory": inv, "weapon": p.get("weapon"),
		"phase": p.get("current_phase"), "quests": active_quests(p), "day": p.get("day", 1),
	}

# --- day-one kit (pure, no RNG) -----------------------------------------------

static func _starting_inventory() -> Array:
	return [{"id": "lockpick_set", "name": "basic lockpicks", "weight": 0.5, "quantity": 1}]

static func _initial_rep(city: Dictionary) -> Dictionary:
	var rep := {}
	for f in city["factions"]:
		rep[str(f["id"])] = 0.0
	return rep

static func _combat_profile(pid: String) -> Dictionary:
	var c = _combat().build_armour(0)
	return {"id": pid, "hp": CORE_HP, "core_hp_base": CORE_HP, "temp_prot": 0,
		"armour": c, "weapon": "fists", "skills": {},
		"statuses": {"dazed": 0, "suppression": 0, "burning": false, "burn_elapsed": 0.0,
			"electrified": false, "electro_elapsed": 0.0, "poison_days": 0,
			"unconscious": false, "killed": false, "poison_rolled": false, "burn_idx": 0}}

static func _schedule(home_block: int) -> Array:
	return [
		{"phase": "morning", "loc": "home", "place_id": home_block},
		{"phase": "am_commute", "loc": "road", "place_id": "road"},
		{"phase": "daytime", "loc": "work", "place_id": "market"},
		{"phase": "pm_commute", "loc": "road", "place_id": "road"},
		{"phase": "night", "loc": "home", "place_id": home_block},
	]

static func _market_block_id(city: Dictionary) -> int:
	for l in city.get("landmarks", []):
		if l.get("type") == "bazaar" or l.get("market"):
			return int(l["block_id"])
	return -1

# --- building helpers (mirrors Buildings.gd interior keys) --------------------

static func _ground_floor(building: Dictionary):
	for f in building.get("floors", []):
		if str(f.get("level")) == "ground":
			return f
	return null

static func _room_center(building: Dictionary, room_id: String) -> Array:
	for f in building.get("floors", []):
		for r in f.get("rooms", []):
			if str(r["id"]) == str(room_id):
				return [float(r["x"]) + float(r["w"]) / 2.0, float(r["y"]) + float(r["h"]) / 2.0]
	return [0.0, 0.0]

static func _layer_name(level) -> String:
	var l = str(level).to_lower()
	if l == "basement": return "underground"
	if l == "roof": return "sky"
	return "street"

static func _building_for_room(graph: Dictionary, room_id: String) -> String:
	# rooms are prefixed "b<bid>_f<n>..."; recover the building id "b<bid>".
	var parts = str(room_id).split("_")
	return parts[0] if parts.size() > 0 else ""

static func _block_for_building(building_id: String) -> int:
	var rest = str(building_id).lstrip("b")
	return int(rest) if rest.is_valid_int() else 0

static func _merge(base: Dictionary, over: Dictionary) -> Dictionary:
	var out := base.duplicate(true)
	for k in over:
		out[k] = over[k]
	return out
