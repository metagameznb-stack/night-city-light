# core/UIState.gd — deterministic HUD state projection + input resolution (M17).
#
# M17: "HP/status, inventory, comms, map, dialogue/quest UI, search/hack progress
# bars, vehicle controls overlay." This module is the *load-bearing* half: a pure
# function that turns a `world` dictionary (city, npc_state, combat, inventory,
# quests, clock, vehicles, hacks, comms, dialogue, search/hack progress) into a
# flat HUD state dictionary of typed panels. The HUD.gd Node2D only paints it.
#
# Design (§13): the HUD never fabricates. Every panel reads a real source —
# Combat hp, Inventory carry math, Quests grammar, Vehicles registry, Hacks
# device registry, GameClock, Topology geography — and defaults safely on partial
# state (the HUD is read-only; the engine is the only writer). Pure + no RNG =>
# byte-identical across processes.
#
# Conventions (see local-2d-game-dev references/godot4-footguns.md): static funcs
# on the load()-ed resource with the state dict first; `=` not `:=` for load()
# results; ternary is `a if cond else b`; Dictionary.get always takes a default;
# `match` default is `_:`; menu arrows resolve through a keymap dict, never chr().
#
#   var U = load("res://scripts/core/UIState.gd")
#   var hud = U.build(world)
#   var action = U.resolve_key(K_DOWN)          # -> "down"
#   var idx    = U.menu_nav(items, 0, action)    # clamped nav
#   var choice = U.menu_select(items, idx)
extends RefCounted

# Godot key constant -> semantic action. Movement AND menu arrows go through this
# dict and branch on the RESOLVED value — never on chr(key_id), which returns a
# UTF codepoint ('²' for K_DOWN), not "down" (§17 input gotcha).
const KEYMAP := {
	Key.KEY_UP: "up", Key.KEY_DOWN: "down", Key.KEY_LEFT: "left", Key.KEY_RIGHT: "right",
	Key.KEY_W: "up", Key.KEY_S: "down", Key.KEY_A: "left", Key.KEY_D: "right",
	Key.KEY_SPACE: "interact", Key.KEY_ENTER: "confirm", Key.KEY_ESCAPE: "cancel",
	Key.KEY_I: "inventory", Key.KEY_M: "map", Key.KEY_TAB: "comms", Key.KEY_Q: "questlog", Key.KEY_E: "reload",
}
const DEFAULT_PANEL := "status"
const CORE_HP := 3   # fallback when no combat profile is wired (player unarmored)

static func fingerprint(hud: Dictionary) -> int:
	var H = load("res://scripts/core/Hashing.gd")
	return H.fnv1a_32(str(hud))

# --- lifecycle ---------------------------------------------------------------

static func create() -> Dictionary:
	return {}

# --- full projection ---------------------------------------------------------

static func build(world: Dictionary) -> Dictionary:
	var inv = inventory_panel(world)
	var st = status_panel(world, inv)
	var vc = vehicle_panel(world)
	var prog = progress_panel(world)
	var dlg = dialogue_panel(world)
	return {
		"player_id": str(world.get("player_id", "")),
		"selected_panel": selected_panel(world),
		"clock": clock_panel(world),
		"status": st,
		"inventory": inv,
		"comms": comms_panel(world),
		"map": map_panel(world),
		"quest": quest_panel(world),
		"dialogue": dlg,
		"progress": prog,
		"vehicle": vc,
	}

static func selected_panel(world: Dictionary) -> String:
	return str(world.get("active_panel", DEFAULT_PANEL))

# --- status panel: HP / armor / heat / money / speed penalty / skills ---------

static func status_panel(world: Dictionary, inv: Dictionary) -> Dictionary:
	var C = load("res://scripts/core/Combat.gd")
	var cs = world.get("combat", null)
	var cid = world.get("combat_player_id", null)
	var hp = int(world.get("player_hp", CORE_HP))
	var maxhp = int(world.get("player_max_hp", CORE_HP))
	var armor := 0
	var temp_prot := 0
	var armor_tier := 0
	var killed := false
	var statuses := {}
	if cs != null and cid != null:
		var p = C.profile(cs, cid)
		if p != null:
			hp = int(p["hp"])
			maxhp = int(C.max_hp(cs, cid))
			armor = int(p["armour"].get("absorption", 0))
			temp_prot = int(p.get("temp_prot", 0))
			armor_tier = int(p["armour"].get("tier", 0))
			statuses = p.get("statuses", {})
			killed = bool(statuses.get("killed", false))
	var downed = (hp <= 0 and not killed)
	var talents = world.get("talents", {})
	var skills := {}
	for s in ["search", "hacking", "strength", "stealth", "appraisal", "driving"]:
		skills[s] = clampf(float(talents.get(s, 0.5)), 0.0, 1.0)
	return {"hp": hp, "max_hp": maxhp,
		"hp_ratio": clampf(float(hp) / float(maxhp) if maxhp > 0 else 0.0, 0.0, 1.0),
		"downed": downed, "killed": killed, "armor": armor, "armor_tier": armor_tier,
		"temp_prot": temp_prot, "heat": int(world.get("heat", 0)),
		"money": int(world.get("money", 0)),
		"speed_mult": inv["speed_mult"], "overweight": inv["overweight"],
		"immobilized": inv["immobilized"], "skills": skills}

# --- inventory panel: weight / carry / overcapacity / speed penalty -----------

static func inventory_panel(world: Dictionary) -> Dictionary:
	var Inv = load("res://scripts/core/Inventory.gd")
	var talents = world.get("talents", {})
	var items = world.get("items", [])
	var weight = world.get("weight", Inv.load_weight(items))
	var maxc = Inv.max_carry(talents, world.get("cyberware_bonus", 0.2), world.get("overload_kg", 0.0))
	var ratio = Inv.load_ratio(weight, maxc)
	var sp = Inv.speed_multiplier(weight, maxc)
	return {"items": items, "count": items.size(), "weight": weight,
		"max_carry": maxc, "load_ratio": ratio, "overweight": ratio > 1.0,
		"speed_mult": sp, "immobilized": sp <= 0.0}

# --- comms panel: recent messages + unread count ------------------------------

static func comms_panel(world: Dictionary) -> Dictionary:
	var msgs = world.get("comms", [])
	var unread := 0
	for m in msgs:
		if bool(m.get("unread", false)):
			unread += 1
	var top := {}
	if not msgs.is_empty():
		top = msgs[msgs.size() - 1]
	return {"entries": msgs, "count": msgs.size(), "unread": unread, "top": top}

# --- map panel: player + nearby blocks sorted by distance ---------------------

static func map_panel(world: Dictionary) -> Dictionary:
	var Topo = load("res://scripts/core/Topology.gd")
	var city = world.get("city", {})
	var pblock = int(world.get("player_block", 0))
	var ppos = world.get("player_pos", [0.0, 0.0])
	var blocks: Array = []
	for b in city.get("blocks", []):
		var bid = int(b["id"])
		var c = Topo.block_center(bid)
		var dx = float(c[0]) - float(ppos[0])
		var dy = float(c[1]) - float(ppos[1])
		var d = roundi(sqrt((dx * dx + dy * dy)) / Topo.BLOCK_SIZE)
		blocks.append({"id": bid, "name": str(b.get("zoning", "unknown")),
			"wealth": float(b.get("wealth", 0.5)), "distance": d,
			"hq": str(b.get("hq", "")), "landmark": b.get("landmark", null)})
	blocks.sort_custom(func(a, b): return int(a["distance"]) < int(b["distance"]))
	var nearby: Array = []
	var upto := 8
	for i in range(upto):
		if i >= blocks.size():
			break
		nearby.append(blocks[i])
	return {"player_block": pblock, "player_pos": ppos, "blocks": blocks, "nearby": nearby}

# --- quest panel: active quests + selected detail -----------------------------

static func quest_panel(world: Dictionary) -> Dictionary:
	var quests = world.get("quests", [])
	var active: Array = []
	for q in quests:
		var s = str(q.get("state", "active"))
		if s != "abandoned" and s != "completed":
			active.append(q)
	var sel := {}
	if not active.is_empty():
		sel = quest_detail(active[active.size() - 1])
	return {"active": active, "count": active.size(), "has_active": not active.is_empty(),
		"selected": sel}

static func quest_detail(q: Dictionary) -> Dictionary:
	var obj = q.get("objective", {})
	var tgt = obj.get("target_ref")
	var clue_blocks: Array = []
	for s in q.get("clues", [{}])[0].get("sites", []):
		clue_blocks.append(int(s.get("block_id", 0)))
	return {"id": q.get("id"), "origin": q.get("origin"), "state": q.get("state", "active"),
		"objective_type": str(obj.get("type", "")),
		"target": (str(tgt) if tgt != null else obj.get("fallback_location")),
		"block": int(obj.get("block_id", 0)), "clue_blocks": clue_blocks}

# --- dialogue panel: current speaker / text / options + cursor ----------------

static func dialogue_panel(world: Dictionary) -> Dictionary:
	var d = world.get("dialogue", {})
	var opts = d.get("options", [])
	var max_idx := 0
	if not opts.is_empty():
		max_idx = opts.size() - 1
	var cur = clampi(int(d.get("cursor", 0)), 0, max_idx)
	return {"active": bool(d.get("active", false)), "speaker": str(d.get("speaker", "")),
		"text": str(d.get("text", "")), "options": opts, "count": opts.size(),
		"cursor": cur, "has_options": not opts.is_empty()}

# --- progress panel: search bar + hack bar ------------------------------------

static func progress_panel(world: Dictionary) -> Dictionary:
	var out := {"kind": null, "search": null, "hack": null}
	var search = world.get("search", null)
	if search != null:
		var S = load("res://scripts/core/Search.gd")
		var total = S.search_time(world.get("talents", {}), int(search.get("witnesses", 0)))
		var elapsed = float(search.get("elapsed", 0.0))
		var done = elapsed >= total
		out["kind"] = "search"
		out["search"] = {"container": str(search.get("container", "")), "elapsed": elapsed,
			"total": total, "ratio": clampf(elapsed / total if total > 0 else 0.0, 0.0, 1.0),
			"done": done}
	var hack = world.get("hack", null)
	if hack != null:
		var dev = _hack_device(world, hack)
		var diff = float(dev.get("security", 0.40))
		var tier := 0
		var hreg = world.get("hacks", null)
		if hreg != null:
			var na = _hacks().network_alert(hreg, int(dev.get("block_id", 0)))
			tier = int(na.get("tier", 0))
		var elapsed = float(hack.get("elapsed", 0.0))
		var total = _hack_total(diff, world.get("talents", {}))
		var done = elapsed >= total
		out["kind"] = "hack"
		out["hack"] = {"device_id": str(hack.get("device_id", "")), "kind": str(dev.get("kind", "")),
			"block_id": int(dev.get("block_id", 0)), "difficulty": diff, "tier": tier,
			"elapsed": elapsed, "total": total,
			"ratio": clampf(elapsed / total if total > 0 else 0.0, 0.0, 1.0), "done": done}
	return out

static func _hack_device(world: Dictionary, hack: Dictionary) -> Dictionary:
	var hreg = world.get("hacks", null)
	if hreg == null:
		return {}
	var by_id = hreg.get("by_id", {})
	return by_id.get(str(hack.get("device_id")), {})

static func _hacks() -> Object:
	return load("res://scripts/core/Hacks.gd")

static func _hack_total(difficulty: float, talents: Dictionary) -> float:
	var hs = float(talents.get("hacking", 0.5))
	var base = difficulty * 8.0
	var talent_bonus = hs * 3.0
	return clampf(base - talent_bonus, 1.0, 30.0)

# --- vehicle panel: controls overlay (speed / durability / windows / stolen) --

static func vehicle_panel(world: Dictionary) -> Dictionary:
	var out := {"in_vehicle": false, "id": null, "kind": "", "speed": 0.0,
		"durability": 0.0, "durability_ratio": 1.0, "engine_on": true,
		"stolen": false, "wanted": false,
		"windows": {"left": true, "right": true}, "driver": null, "occupants": []}
	var veh_id = world.get("vehicle_id", null)
	var vh = world.get("vehicles", null)
	if veh_id == null or vh == null:
		return out
	var V = load("res://scripts/core/Vehicles.gd")
	var v = V.get_vehicle(vh, veh_id)
	if v == null:
		return out
	var kind = str(v.get("kind", "civilian"))
	var dur = int(v.get("durability", V.base_durability(kind)))
	var cap = V.base_durability(kind)
	var ws = v.get("windows", {})
	var occ: Array = []
	for x in v.get("occupants", []):
		occ.append(str(x))
	var drv = v.get("driver", null)
	out["in_vehicle"] = true
	out["id"] = veh_id
	out["kind"] = kind
	out["speed"] = float(v.get("speed", 0.0))
	out["durability"] = dur
	out["durability_ratio"] = float(dur) / float(cap) if cap > 0 else 0.0
	out["engine_on"] = bool(v.get("engine_on", true))
	out["stolen"] = bool(v.get("stolen", false))
	out["wanted"] = bool(v.get("wanted", false))
	out["windows"] = {"left": bool(ws.get("left", {}).get("intact", true)),
		"right": bool(ws.get("right", {}).get("intact", true))}
	out["driver"] = (str(drv) if drv != null else null)
	out["occupants"] = occ
	return out

# --- clock panel ------------------------------------------------------------

static func clock_panel(world: Dictionary) -> Dictionary:
	var C = load("res://scripts/core/GameClock.gd")
	var clock = world.get("clock", null)
	if clock == null:
		return {"day": 1, "hour": 8, "minute": 0, "period": "morning",
			"is_daytime": true, "time_of_day": 0.33}
	var hr = C.get_hour(clock)
	return {"day": C.get_day(clock), "hour": hr, "minute": C.get_minute(clock),
		"period": _period(hr), "is_daytime": C.is_daytime(clock),
		"time_of_day": C.time_of_day(clock)}

static func _period(h: int) -> String:
	if h < 6: return "night"
	if h < 10: return "morning"
	if h < 17: return "day"
	if h < 20: return "evening"
	return "night"

# =============================================================================
# INPUT RESOLUTION — movement AND menu arrows through the keymap, never chr().
# =============================================================================

static func resolve_key(key_id) -> String:
	return KEYMAP.get(int(key_id), "null")

# Navigate a menu/list. "up"/"left" decrement, "down"/"right" increment; the
# selection is clamped on BOTH bounds so it can never escape the page (the classic
# footgun: clamping only the low bound lets it run past the last item).
static func menu_nav(items: Array, selected: int, action: String) -> int:
	var n = items.size()
	if n == 0:
		return 0
	var delta := 0
	match action:
		"up", "left": delta = -1
		"down", "right": delta = 1
		_: return int(selected)
	return clampi(int(selected) + delta, 0, n - 1)

# Return the item a menu action resolves to (bounds-checked). {} when empty.
static func menu_select(items: Array, selected: int) -> Dictionary:
	var n = items.size()
	if n == 0:
		return {}
	var idx = clampi(int(selected), 0, maxi(0, n - 1))
	var item = items[idx]
	return item if item is Dictionary else {}
