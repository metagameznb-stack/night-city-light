# tests/UIStateTest.gd — M17: HUD state projection + input resolution.
# §17 HP/status, inventory, comms, map, dialogue/quest UI, search/hack progress
# bars, vehicle controls overlay. Pure projection of world state => byte-identical.
# Input: movement AND menu arrows resolve through a keymap dict, never chr().
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var R = load("res://scripts/core/Renderer.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var C = load("res://scripts/core/Combat.gd")
	var Inv = load("res://scripts/core/Inventory.gd")
	var V = load("res://scripts/core/Vehicles.gd")
	var H = load("res://scripts/core/Hacks.gd")
	var Clock = load("res://scripts/core/GameClock.gd")
	var U = load("res://scripts/core/UIState.gd")

	# a shared, partially-populated world --------------------------------------
	var city = Topo.create(20261124)
	var npc_state = N.create(city, 20261124)
	var cs = C.create(city, npc_state)
	var pid = str(cs["npcs"][0]["id"])
	var talents := {"search": 0.8, "hacking": 0.7, "strength": 0.6,
		"stealth": 0.5, "appraisal": 0.4, "driving": 0.3}
	var pb = R.player_block(city, 550.0, 550.0)
	var ppos = Topo.block_center(pb)

	# apply damage so the status panel has non-trivial HP (3 -> 0, downed)
	C.apply_damage(cs, pid, 3, false, "fists")

	# --- build() returns every panel ------------------------------------------
	var world := {
		"city": city, "npc_state": npc_state, "combat": cs, "combat_player_id": pid,
		"talents": talents, "player_id": "player", "player_block": pb, "player_pos": ppos,
		"money": 420, "heat": 2,
		"items": [{"weight": 3.0}, {"weight": 1.5}], "weight": 4.5,
		"clock": Clock.create(1, 14, 30),
		"comms": [{"text": "a", "unread": true}, {"text": "b", "unread": false},
			{"text": "c", "unread": true}],
		"quests": [
			{"id": "q1", "origin": "fixer", "state": "active",
				"objective": {"type": "locate", "block_id": pb, "target_ref": pid},
				"clues": [{"sites": [{"block_id": pb}]}]},
			{"id": "q2", "origin": "world", "state": "abandoned",
				"objective": {"type": "investigate", "block_id": 0}, "clues": [{"sites": []}]},
		],
		"dialogue": {"active": true, "speaker": "V", "text": "Hey choom",
			"options": [{"label": "ok"}, {"label": "bye"}], "cursor": 99},
		"search": {"container": "locker", "witnesses": 1, "elapsed": 100.0},
		"vehicle_id": null,
	}
	var hud = U.build(world)
	var panels := ["player_id", "selected_panel", "clock", "status", "inventory",
		"comms", "map", "quest", "dialogue", "progress", "vehicle"]
	for p in panels:
		if not hud.has(p):
			TOP.call("build: HUD has panel '" + p + "'", false)
	TOP.call("build: all 11 panels present", true)

	# --- status: HP flows through the authoritative Combat profile ------------
	var st = hud["status"]
	TOP.call("status: hp reads Combat profile after damage (0, downed)", st["hp"] == 0 and st["downed"])
	TOP.call("status: killed is false for a nonlethal down", st["killed"] == false)
	TOP.call("status: max_hp from Combat effective max", st["max_hp"] == C.max_hp(cs, pid))
	TOP.call("status: money + heat surface from world", st["money"] == 420 and st["heat"] == 2)
	TOP.call("status: skills read player talents (search 0.8)", absf(st["skills"]["search"] - 0.8) < 0.001)
	TOP.call("status: speed_mult mirrors inventory", st["speed_mult"] == hud["inventory"]["speed_mult"])

	# --- inventory: carry math + overcapacity + immobilization ----------------
	var inv = hud["inventory"]
	var maxc = inv["max_carry"]
	var w = Inv.load_weight(world["items"])
	TOP.call("inventory: weight summed from items", absf(inv["weight"] - w) < 0.001)
	TOP.call("inventory: max_carry = (15+2*strength_points)*1.2",
		absf(maxc - Inv.max_carry(talents)) < 0.001)
	TOP.call("inventory: load_ratio = weight/max_carry",
		absf(inv["load_ratio"] - Inv.load_ratio(w, maxc)) < 0.001)
	TOP.call("inventory: 100% overweight => immobilized (speed 0.0)",
		absf(Inv.speed_multiplier(2.0 * maxc, maxc) - 0.0) < 0.001)

	# --- comms ----------------------------------------------------------------
	var cm = hud["comms"]
	TOP.call("comms: unread counts only unread entries", cm["unread"] == 2 and cm["count"] == 3)
	TOP.call("comms: top entry is the last message", str(cm["top"]["text"]) == "c")

	# --- map ------------------------------------------------------------------
	var mp = hud["map"]
	TOP.call("map: player block distance is 0", mp["blocks"][0]["distance"] == 0)
	# sorted ascending by distance
	var sorted_ok = true
	for i in range(1, mp["blocks"].size()):
		if int(mp["blocks"][i - 1]["distance"]) > int(mp["blocks"][i]["distance"]):
			sorted_ok = false
	TOP.call("map: blocks sorted by distance ascending", sorted_ok)
	TOP.call("map: nearby is capped at 8", mp["nearby"].size() <= 8 and mp["nearby"].size() <= mp["blocks"].size())
	# a block with an hq field surfaces
	var has_hq = false
	for b in mp["blocks"]:
		if str(b["hq"]) != "":
			has_hq = true
			break
	TOP.call("map: hq fields surface when present", has_hq)

	# --- quest ----------------------------------------------------------------
	var q = hud["quest"]
	TOP.call("quest: abandoned quests are filtered from active", q["count"] == 1 and q["has_active"])
	var sel = q["selected"]
	TOP.call("quest: selected detail carries objective + clue blocks",
		str(sel["objective_type"]) == "locate" and sel["clue_blocks"].has(pb))

	# --- dialogue -------------------------------------------------------------
	var dg = hud["dialogue"]
	TOP.call("dialogue: active flag surfaces", dg["active"] == true)
	TOP.call("dialogue: cursor clamps into [0, count-1]", dg["cursor"] == 1)

	# --- progress: search bar (real search_time) ------------------------------
	var pr = hud["progress"]
	var stotal = H_search_time(talents, 1)
	TOP.call("progress search: ratio clamps to 1.0 when elapsed >= total",
		pr["kind"] == "search" and absf(pr["search"]["ratio"] - 1.0) < 0.001)
	var half = U.build(dict_merge(world, {"search": {"container": "locker",
		"witnesses": 1, "elapsed": stotal * 0.5}}))
	TOP.call("progress search: half-elapsed => ratio ~0.5, not done",
		absf(half["progress"]["search"]["ratio"] - 0.5) < 0.001 and not half["progress"]["search"]["done"])

	# --- progress: hack bar (real device security + network tier) -------------
	var hreg = H.create(city, npc_state)
	var did = str(hreg["devices"][0]["id"])
	var dev = hreg["by_id"][did]
	var hackw = dict_merge(world, {"hacks": hreg, "hack": {"device_id": did, "elapsed": 0.0}})
	var hh = U.build(hackw)
	TOP.call("progress hack: difficulty is the real device security",
		absf(hh["progress"]["hack"]["difficulty"] - float(dev["security"])) < 0.001)
	TOP.call("progress hack: tier comes from real network_alert (0 before intrusions)",
		hh["progress"]["hack"]["tier"] == 0)

	# --- vehicle overlay ------------------------------------------------------
	var vh = V.create(city, npc_state)
	var car = V.register_vehicle(vh, {"id": "police_car", "kind": "police", "durability": 5,
		"engine_on": true, "occupants": ["player"]})
	var vw = dict_merge(world, {"vehicles": vh, "vehicle_id": "police_car"})
	var vhud = U.build(vw)
	var vp = vhud["vehicle"]
	TOP.call("vehicle: in_vehicle + kind + durability_ratio",
		vp["in_vehicle"] == true and str(vp["kind"]) == "police" and
		absf(vp["durability_ratio"] - 5.0 / 6.0) < 0.001)
	TOP.call("vehicle: engine_on + windows + occupants surface",
		vp["engine_on"] == true and vp["windows"]["left"] == true and
		vp["occupants"].has("player") and vp["stolen"] == false)

	# --- clock ----------------------------------------------------------------
	var ck = hud["clock"]
	TOP.call("clock: day/hour/minute/period from GameClock",
		ck["day"] == 1 and ck["hour"] == 14 and ck["minute"] == 30 and ck["period"] == "day")
	TOP.call("clock: is_daytime true at 14:00", ck["is_daytime"] == true)

	# --- selected_panel -------------------------------------------------------
	TOP.call("selected_panel: defaults to status", U.selected_panel({}) == "status")
	TOP.call("selected_panel: world override wins",
		U.selected_panel({"active_panel": "map"}) == "map")

	# --- resolve_key: through the keymap, never chr() -------------------------
	TOP.call("input: Key.KEY_UP resolves to 'up'", U.resolve_key(Key.KEY_UP) == "up")
	TOP.call("input: Key.KEY_W also maps to 'up'", U.resolve_key(Key.KEY_W) == "up")
	TOP.call("input: Key.KEY_ENTER -> 'confirm', Key.KEY_TAB -> 'comms'",
		U.resolve_key(Key.KEY_ENTER) == "confirm" and U.resolve_key(Key.KEY_TAB) == "comms")
	TOP.call("input: unknown key -> 'null' (not a stray UTF codepoint)",
		U.resolve_key(123456) == "null")
	# the footguard: chr(Key.KEY_DOWN) is '²', NOT 'down' — resolution must not be
	# comparing against chr(). Confirm the semantic value is the word, not a codepoint.
	TOP.call("input: Key.KEY_DOWN resolves to the word 'down', not chr()",
		U.resolve_key(Key.KEY_DOWN) == "down")

	# --- menu_nav: both-bound clamping ----------------------------------------
	var items := [{"i": 0}, {"i": 1}, {"i": 2}]
	TOP.call("menu_nav: up at top stays 0 (low bound)", U.menu_nav(items, 0, "up") == 0)
	TOP.call("menu_nav: down at bottom stays 2 (high bound)", U.menu_nav(items, 2, "down") == 2)
	TOP.call("menu_nav: down from 0 -> 1", U.menu_nav(items, 0, "down") == 1)
	TOP.call("menu_nav: unknown action leaves selection unchanged",
		U.menu_nav(items, 1, "confirm") == 1)
	TOP.call("menu_nav: empty list -> 0", U.menu_nav([], 0, "down") == 0)

	# --- menu_select ----------------------------------------------------------
	TOP.call("menu_select: returns the clamped item", U.menu_select(items, 5)["i"] == 2)
	TOP.call("menu_select: empty list -> {}", U.menu_select([], 0).size() == 0)
	TOP.call("menu_select: non-dict item -> {}", U.menu_select([1, 2], 0).size() == 0)

	# --- partial state never crashes ------------------------------------------
	var empty = U.build({})
	TOP.call("build: empty world still produces all panels",
		empty.has("status") and empty.has("inventory") and empty.has("map"))
	TOP.call("build: empty world status hp defaults to core hp", empty["status"]["hp"] == 3)

	# --- determinism: two fresh cities, same seed => identical HUD -------------
	var c2 = Topo.create(20261124)
	var ns2 = N.create(c2, 20261124)
	var cs2 = C.create(c2, ns2)
	C.apply_damage(cs2, pid, 3, false, "fists")
	var pb2 = R.player_block(c2, 550.0, 550.0)
	var world2 = dict_merge(world, {"city": c2, "npc_state": ns2, "combat": cs2,
		"player_block": pb2, "player_pos": Topo.block_center(pb2)})
	var hud2 = U.build(world2)
	TOP.call("determinism: identical seed => identical status panel",
		hud["status"] == hud2["status"])
	TOP.call("determinism: identical seed => identical map panel",
		hud["map"] == hud2["map"])
	TOP.call("determinism: HUD fingerprint stable across processes",
		U.fingerprint(hud) == U.fingerprint(hud2))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# --- helpers (keep the test body declarative) --------------------------------

static func H_search_time(talents: Dictionary, witnesses: int) -> float:
	# mirror UIState.search_time so the test asserts against the real total
	var st = float(talents.get("search", 0.5))
	var level = maxi(1, int(st * 100))
	var base = clampf(3.0 - 0.010 * float(level), 0.5, 3.0)
	return base + 10.0 * float(witnesses)

static func dict_merge(a: Dictionary, b: Dictionary) -> Dictionary:
	var out := a.duplicate(true)
	for k in b.keys():
		out[str(k)] = b[k]
	return out
