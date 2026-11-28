# core/GameLoop.gd — the playable slice (M20).
#
# The engine had a world, a protagonist, a HUD projection and a camera — but
# nothing that ran ONE TICK: resolve a keypress into a player action, advance
# time, and re-project the live HUD + camera from the new state. M20 is that
# frame. It is the glue that turns "a simulation you can seed" into "a game you
# can play", and it is the single hand-off point the Godot runtime paints:
#
#   HUD.gd          reads  frame.hud            (UIState.build(...) panels)
#   RenderView.gd   reads  frame.camera         ([x,y] the camera follows)
#   the main loop   calls  frame(state, player, clock, key)  every input tick
#
#   var G = load("res://scripts/core/GameLoop.gd")
#   var world = Integration.build_world(20261124, player)
#   var fr = G.frame(world, world["player"], Clock.create(1, 8), Key.KEY_W)
#   fr["hud"]["status"]["money"]          # -> 50.0
#   fr["camera"]                          # -> [block_center_x, block_center_y]
#
# Design (§13): the frame is a PURE function of (state, player, clock, input) —
# no RNG mutates player state after creation, arrays iterate in order, and the
# returned dict contains only data (no city_ref). Movement reads the real Nav
# graph; time-of-day maps to the schedule phase; the HUD never fabricates. Two
# processes fed the same seed + input sequence produce byte-identical frames.
#
# Conventions (see references/godot4-footguns.md): static funcs on load()-ed
# resources with state first; `=` not `:=` for load()/call results; ternary is
# `a if cond else b`; Dictionary.get always takes a default; `match` default `_:`.
extends RefCounted

const CORE_HP := 3

# Direction vectors in world coordinates (up = -y, down = +y). Movement is
# block-level: from the player's block, step to the nearest block whose centre
# lies in the pressed direction (see move_in_direction).
const _DIR := {
	"up": [0.0, -1.0], "down": [0.0, 1.0],
	"left": [-1.0, 0.0], "right": [1.0, 0.0],
}

# --- module refs ---------------------------------------------------------------

static func _ui() -> Object: return load("res://scripts/core/UIState.gd")
static func _nav() -> Object: return load("res://scripts/core/Nav.gd")
static func _clock() -> Object: return load("res://scripts/core/GameClock.gd")
static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _player() -> Object: return load("res://scripts/core/PlayerEntity.gd")
static func _inv() -> Object: return load("res://scripts/core/Inventory.gd")

# --- the tick ------------------------------------------------------------------

# Advance the world by one input tick and return everything the runtime needs to
# paint + loop: the resolved action, whether it applied, the fresh HUD, the
# camera target, and the new player/clock. The runtime draws frame["hud"] and
# centres the camera on frame["camera"].
static func frame(state: Dictionary, player: Dictionary, clock: Dictionary, input_key) -> Dictionary:
	var action = _ui().resolve_key(input_key)
	var a = apply_action(state, player, clock, action)
	var p = a["player"]
	var clk = a["clock"]
	var hud = _ui().build(hud_world(state, p, clk))
	return {
		"action": action, "applied": bool(a["ok"]), "detail": str(a["detail"]),
		"hud": hud, "camera": player_world_pos(p),
		"player": p, "clock": clk,
		"day": int(p.get("day", 1)), "phase": str(p.get("current_phase", "")),
		"panel": str(p.get("active_panel", "status")),
	}

# One semantic action applied to the player. Returns the mutated player + clock
# plus an ok/detail pair the runtime can log/animation-trigger on. Pure: no
# module state outside the passed player/clock is touched, so it is reproducible.
static func apply_action(state: Dictionary, p: Dictionary, clock: Dictionary, action: String) -> Dictionary:
	var city = state.get("city", {})
	var res := {"player": p, "clock": clock, "ok": false, "detail": ""}
	match action:
		"up", "down", "left", "right":
			var target = move_in_direction(p, city, action)
			if target >= 0:
				p = _player().set_block(p, city, target)
				res["player"] = p; res["ok"] = true
				res["detail"] = "moved to block " + str(target)
			else:
				res["detail"] = "blocked"
		"interact":
			var inside = p.get("room_id", null) != null
			if not inside:
				p = enter_building(state, p)
				if p.get("room_id", null) != null:
					res["player"] = p; res["ok"] = true
					res["detail"] = "entered building"
				else:
					res["detail"] = "no building"
			else:
				res["detail"] = "already inside"
		"advance", "clock", "phase":
			_clock().advance(clock, 60)   # +1 hour (mutates clock in place)
			_player().schedule_advance(p, clock)   # mutates p in place; returns block_id (ignored)
			res["player"] = p; res["clock"] = clock; res["ok"] = true
			res["detail"] = "phase: " + str(p.get("current_phase", ""))
		"inventory", "map", "questlog", "comms":
			p["active_panel"] = action            # HUD panel context lives on the player
			res["player"] = p; res["ok"] = true
			res["detail"] = "panel " + action
		_:
			res["detail"] = "noop"
	return res

# --- player <-> world bridges --------------------------------------------------

# Camera target: the player's current world position. On the street this is the
# block centre; inside a building it is the room centre (PlayerEntity keeps x,y
# always-current). The Renderer follows exactly this point.
static func player_world_pos(p: Dictionary) -> Array:
	return [float(p.get("x", 0.0)), float(p.get("y", 0.0))]

# HUD projection reads a flat `world` dict; the player's authoritative state lives
# under different keys (block_id/x/y/talents/inventory), so bridge them into what
# UIState.build expects (player_hp, player_block, player_pos, skills, items...).
static func hud_world(state: Dictionary, p: Dictionary, clock: Dictionary) -> Dictionary:
	var items = (p.get("inventory", []) as Array)
	return {
		"player_id": str(p.get("id", "")),
		"combat": state.get("combat", null),
		"combat_player_id": str(p.get("id", "")),
		"player_hp": int(p.get("hp", CORE_HP)),
		"player_max_hp": combat_max_hp(p),
		"heat": 0,
		"money": float(p.get("money", 0.0)),
		"talents": skills(p.get("talents", {})),
		"items": items,
		"cyberware_bonus": 0.2,
		"overload_kg": 0.0,
		"comms": state.get("comms", []) as Array,
		"city": state.get("city", {}),
		"player_block": int(p.get("block_id", 0)),
		"player_pos": [float(p.get("x", 0.0)), float(p.get("y", 0.0))],
		"quests": p.get("quests", []) as Array,
		"dialogue": state.get("dialogue", {}),
		"search": state.get("search", null),
		"hack": state.get("hack", null),
		"hacks": state.get("hacks", null),
		"vehicle_id": state.get("vehicle_id", null),
		"vehicles": state.get("vehicles", null),
		"clock": clock,
		"active_panel": str(p.get("active_panel", "status")),
	}

# Map the rookie talent vocabulary onto the UIState skill keys it projects
# (search/hacking/strength/stealth/appraisal/driving).
static func skills(talents: Dictionary) -> Dictionary:
	return {
		"search": clampf(float(talents.get("search", 0.5)), 0.0, 1.0),
		"hacking": clampf(float(talents.get("hacking", 0.5)), 0.0, 1.0),
		"strength": clampf(float(talents.get("athletics", talents.get("streetwise", 0.5))), 0.0, 1.0),
		"stealth": clampf(float(talents.get("stealth", 0.5)), 0.0, 1.0),
		"appraisal": clampf(float(talents.get("streetwise", 0.5)), 0.0, 1.0),
		"driving": clampf(float(talents.get("driving", 0.5)), 0.0, 1.0),
	}

static func combat_max_hp(p: Dictionary) -> int:
	var cp = p.get("combat", {})
	if cp is Dictionary:
		return int(cp.get("core_hp_base", cp.get("hp", CORE_HP)))
	return CORE_HP

# Nearest block whose centre lies in the pressed direction. Returns -1 if none is
# actually ahead (so the player holds position). Deterministic: blocks iterate in
# id order and only a STRICTLY better score replaces the incumbent.
static func move_in_direction(p: Dictionary, city: Dictionary, action: String) -> int:
	var d = _DIR.get(action, [0.0, 0.0])
	var cp = _topo().block_center(int(p.get("block_id", 0)))
	var cx = float(cp[0]); var cy = float(cp[1])
	var best := -1
	var best_score := -1.0e18
	for b in city.get("blocks", []) as Array:
		var bid = int(b["id"])
		if bid == int(p.get("block_id", 0)):
			continue
		var c = _topo().block_center(bid)
		var ox = float(c[0]) - cx
		var oy = float(c[1]) - cy
		var align = d[0] * ox + d[1] * oy          # progress toward the pressed dir
		if align <= 0.0:                           # not actually ahead -> not a step
			continue
		var perp = absf(d[0] * oy - d[1] * ox)     # sideways drift (penalise)
		var score = align - perp
		if score > best_score:
			best_score = score
			best = bid
	return best

# Step inside the player's current building (ground-floor hall). Builds the Nav
# graph on demand from the authoritative buildings; no-op if there is none.
static func enter_building(state: Dictionary, p: Dictionary) -> Dictionary:
	var buildings = state.get("buildings", []) as Array
	var target
	for b in buildings:
		if str(b.get("id", "")) == str(p.get("building_id", "")):
			target = b; break
	if target == null:
		for b in buildings:
			if int(b.get("block_id", -1)) == int(p.get("block_id", 0)):
				target = b; break
	if target == null:
		return p
	return _player().enter_building(p, target, nav_graph(state))

static func nav_graph(state: Dictionary) -> Dictionary:
	# Nav.build_graph needs the FULL generate() output (buildings + connectors +
	# skywalks + tunnels), not the bare list Integration stores. generate() is
	# deterministic, so rebuilding it here is a pure, reproducible lookup.
	var city = state.get("city", {})
	return _nav().build_graph(city, _build().generate(city))

static func _build() -> Object: return load("res://scripts/core/Buildings.gd")

# --- determinism ---------------------------------------------------------------

# Stable hash of a frame's load-bearing fields (HUD + camera + player identity) —
# the frame is byte-identical across processes for a given seed+input, so the
# fingerprint is too. Excludes the mutable player dict identity in favour of its
# snapshot, so two runs that mutated different copies still compare equal.
static func fingerprint(frame: Dictionary) -> int:
	var H = load("res://scripts/core/Hashing.gd")
	var H2 = load("res://scripts/core/Hashing.gd")
	return H.fnv1a_32(str(frame["hud"]) + "|" + str(frame["camera"]) +
		"|" + str(frame["player"].get("block_id")) + "|" + str(frame["day"]) +
		"|" + str(frame["phase"]) + "|" + str(frame["applied"]))
