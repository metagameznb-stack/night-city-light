# tests/GameLoopTest.gd — M20: the playable slice.
#
# Proves the frame glue works: a keypress resolves into a player action, the HUD
# re-projects the live protagonist, and the camera follows Rook — all pure and
# seed-derived. Each group builds its own world so it is isolated from the others'
# mutations (movement/enter advance `me`; a fresh operator keeps the read-only
# checks honest).
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var seed := 12345
	var Topo = load("res://scripts/core/Topology.gd")
	var P = load("res://scripts/core/PlayerEntity.gd")
	var UIState = load("res://scripts/core/UIState.gd")
	var Clock = load("res://scripts/core/GameClock.gd")
	var Integration = load("res://scripts/core/Integration.gd")
	var GameLoop = load("res://scripts/core/GameLoop.gd")

	# fresh, fully-wired world (combat/comms/city threaded through shared state)
	var w0 = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var me = w0["player"]

	# --- HUD re-projects the living protagonist ---------------------------------

	var idle = GameLoop.frame(w0, me, Clock.create(1, 8, 0), Key.KEY_ESCAPE)
	var st = idle["hud"]["status"]
	TOP.call("hud: the day-one operator shows as broke (50 creds)", st["money"] == 50.0)
	TOP.call("hud: full CORE hp on day one", st["hp"] == 3 and st["max_hp"] == 3)
	TOP.call("hud: the day-one kit (lockpicks) is on the inventory panel",
		int(idle["hud"]["inventory"]["count"]) >= 1)
	TOP.call("hud: the clock reads day 1, 08:00 at start",
		int(idle["hud"]["clock"]["day"]) == 1 and int(idle["hud"]["clock"]["hour"]) == 8)
	TOP.call("camera: the camera sits on the player's world position",
		idle["camera"][0] == me["x"] and idle["camera"][1] == me["y"])

	# --- input resolution: semantic, never chr() --------------------------------

	TOP.call("input: WASD and arrows resolve through the keymap",
		UIState.resolve_key(Key.KEY_W) == "up" and UIState.resolve_key(Key.KEY_S) == "down"
		and UIState.resolve_key(Key.KEY_A) == "left" and UIState.resolve_key(Key.KEY_D) == "right")
	TOP.call("input: an unmapped key resolves to 'null' (a safe no-op)",
		UIState.resolve_key(Key.KEY_F) == "null")
	TOP.call("input: resolving an unmapped key does not move the player",
		idle["applied"] == false)

	# --- movement: real blocks, off-map refused ---------------------------------

	var wm = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var mm = wm["player"]
	var moved := false
	for _i in range(6):
		var before = int(mm["block_id"])
		var mv = GameLoop.frame(wm, mm, Clock.create(1, 12, 0), Key.KEY_D)
		if int(mv["player"]["block_id"]) != before:
			moved = true
	TOP.call("movement: directional input steps onto a real, in-city block", moved)
	TOP.call("movement: the player never leaves a block the city contains",
		_has_block(Topo.create(seed), int(mm["block_id"])))

	# --- enter building: the interact key ---------------------------------------

	var we = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var me_ = we["player"]
	var ef = GameLoop.frame(we, me_, Clock.create(1, 12, 0), Key.KEY_SPACE)
	TOP.call("interact: stepping inside a building lands in a real room",
		ef["player"]["room_id"] != null)
	TOP.call("enter: the ground-floor hall has floor_index 0 and a street layer",
		int(ef["player"]["floor_index"]) == 0 and str(ef["player"]["layer"]) == "street")
	var bc = Topo.block_center(int(ef["player"]["block_id"]))
	TOP.call("camera: entering a building relocates the camera off the block centre (follows the player)",
		(ef["camera"][0] != bc[0] or ef["camera"][1] != bc[1]))

	# --- time: the schedule drives the operator ---------------------------------

	var wt = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var mt = wt["player"]
	var tr = GameLoop.apply_action(wt, mt, Clock.create(1, 22, 0), "advance")
	TOP.call("time: at night the schedule sends the operator to their home block",
		str(tr["player"]["current_phase"]) == "night"
		and int(tr["player"]["block_id"]) == int(tr["player"]["home_block_id"]))

	var wc = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var mc = wc["player"]
	var cf = GameLoop.frame(wc, mc, Clock.create(1, 12, 0), Key.KEY_ESCAPE)
	TOP.call("hud: the clock panel tracks the in-game clock (12:00)",
		int(cf["hud"]["clock"]["hour"]) == 12)

	# --- quests + panel switching -----------------------------------------------

	var wq = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var mq = wq["player"]
	P.accept_quest(mq, {"id": "gig_x", "objective": {"type": "fetch"}, "state": "active"})
	var qf = GameLoop.frame(wq, mq, Clock.create(1, 12, 0), Key.KEY_ESCAPE)
	TOP.call("hud: an accepted gig shows on the quest panel",
		bool(qf["hud"]["quest"]["has_active"]) and int(qf["hud"]["quest"]["count"]) >= 1)
	var mf = GameLoop.frame(wq, mq, Clock.create(1, 12, 0), Key.KEY_M)
	TOP.call("hud: pressing M selects the map panel", str(mf["panel"]) == "map")

	# --- determinism ------------------------------------------------------------

	var wa = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var da = GameLoop.frame(wa, wa["player"], Clock.create(1, 12, 0), Key.KEY_D)
	var wb = Integration.build_world(seed, P.create_player(Topo.create(seed), seed))
	var db = GameLoop.frame(wb, wb["player"], Clock.create(1, 12, 0), Key.KEY_D)
	TOP.call("determinism: same seed + input → identical frame fingerprint",
		GameLoop.fingerprint(da) == GameLoop.fingerprint(db))
	TOP.call("determinism: the HUD and camera are byte-identical across runs",
		da["hud"] == db["hud"] and da["camera"] == db["camera"])

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

static func _has_block(city: Dictionary, bid: int) -> bool:
	for b in city["blocks"]:
		if int(b["id"]) == int(bid):
			return true
	return false
