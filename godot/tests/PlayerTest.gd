# tests/PlayerTest.gd — M19: the protagonist. A neutral operator on their FIRST
# day: broke, unarmed, no reputation, rookie talents, a safehouse to return to.
# Proves the entity the rest of the world was aiming at actually exists and that
# it threads cleanly through the authoritative systems (Skills/Combat/Integration).
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var Bld = load("res://scripts/core/Buildings.gd")
	var Nav = load("res://scripts/core/Nav.gd")
	var P = load("res://scripts/core/PlayerEntity.gd")
	var Skills = load("res://scripts/core/Skills.gd")
	var NPCs = load("res://scripts/core/NPCs.gd")
	var Clock = load("res://scripts/core/GameClock.gd")
	var Integration = load("res://scripts/core/Integration.gd")

	var city = Topo.create(20261124)
	var me = P.create_player(city, 20261124)
	# determinism is checked on a fresh, unmutated operator BEFORE anything else
	# touches `me`, so two same-seed cities compare apples to apples.
	var me2 = P.create_player(Topo.create(20261124), 20261124)
	TOP.call("determinism: two cities from the same seed make the identical operator",
		P.snapshot(me) == P.snapshot(me2))
	TOP.call("determinism: snapshot excludes the internal city reference (clean view)",
		not P.snapshot(me).has("city_ref"))

	var bg = Bld.generate(city)
	var graph = Nav.build_graph(city, bg)

	# --- day-one identity (the concept) -----------------------------------------
	TOP.call("identity: the protagonist is a neutral mercenary named Rook",
		me["id"] == "player" and me["name"] == "Rook" and me["role"] == "mercenary")
	TOP.call("neutrality: faction is 'neutral', not any real faction",
		P.faction_of(me) == "neutral" and not city["factions"].any(func(f): return f["id"] == "neutral"))
	TOP.call("day one: starts with modest cash (broke, not loaded)",
		P.money(me) == 50.0 and P.money(me) < 100.0)
	TOP.call("day one: unarmed with only basic lockpicks (no armour, no gun)",
		me["weapon"] == "fists" and (me.get("inventory", []) as Array).size() >= 1)
	TOP.call("day one: starts in an affordable block (residential when available, else cheapest)",
		_affordable_home(city, P.block_of(me)))
	TOP.call("reputation: every faction starts at neutral 0.0",
		_all_zero_rep(me))
	TOP.call("talents: a plausible rookie spread (streetwise/awareness up, no mastery)",
		float(me["talents"]["streetwise"]) >= 0.5 and float(me["talents"]["awareness"]) >= 0.5
		and float(me["talents"]["hacking"]) < 0.5)
	TOP.call("body: day-one operator has full CORE HP and is alive",
		P.hp(me) == 3 and P.alive(me))

	# --- movement reads the REAL nav graph --------------------------------------
	var my_building
	for bd in bg["buildings"]:
		if str(bd["id"]) == str(me["building_id"]):
			my_building = bd; break
	TOP.call("movement: the operator's building exists in the graph",
		my_building != null and str(my_building["id"]) == str(me["building_id"]))
	if my_building != null:
		P.enter_building(me, my_building, graph)
		TOP.call("movement: entering a building lands in a real ground-floor hall",
			me["room_id"] != null and me["floor_index"] == 0 and me["layer"] == "street")
		var nbrs = Nav.neighbors(graph, me["room_id"])
		if nbrs.size() > 0:
			var dest = nbrs[0]
			P.move_to_room(me, graph, dest)
			TOP.call("movement: path-finds to a connected room (room_id advances)",
				P.room_of(me) == dest)
			TOP.call("movement: floor/layer follow the destination room",
				me["floor_index"] == Nav.floor_of_room(graph, dest))
		# teleport straight to an arbitrary room, then set a block.
		var any_room = graph["nodes"].keys()[0]
		P.set_room(me, graph, any_room)
		TOP.call("movement: set_room places the player at that room's world coords",
			me["room_id"] == any_room and absf(me["x"] - graph["nodes"][any_room]["x"]) < 1e-4)
		var alt_block = _other_home_block(city, P.block_of(me))
		P.set_block(me, city, alt_block)
		TOP.call("movement: set_block moves to a real block with correct world coords",
			P.block_of(me) == alt_block and absf(me["x"] - Topo.block_center(alt_block)[0]) < 1e-4)
		var refused = me.duplicate(true)
		P.set_block(refused, city, 999999)
		TOP.call("movement: a bogus block is refused (player doesn't teleport off-map)",
			P.block_of(refused) == P.block_of(me))

	# --- time-of-day drives the schedule ----------------------------------------
	var night = Clock.create(1, 23, 0)
	P.schedule_advance(me, night)
	TOP.call("time: at night the operator is back at their home block",
		me["current_phase"] == "night" and P.block_of(me) == int(me["home_block_id"]))
	var noon = Clock.create(1, 12, 0)
	P.schedule_advance(me, noon)
	TOP.call("time: daytime phase is registered (hunting gigs / at the market)",
		me["current_phase"] == "daytime")

	# --- economy ----------------------------------------------------------------
	P.earn(me, 120.0)
	TOP.call("economy: earning adds cash", P.money(me) == 170.0)
	TOP.call("economy: paying when rich succeeds", P.pay(me, 30.0) == true and P.money(me) == 140.0)
	TOP.call("economy: cannot pay what you can't afford (stays broke)",
		P.can_afford(me, 100000.0) == false and P.pay(me, 100000.0) == false)
	me["money"] = 5.0
	TOP.call("economy: a day-one operator cannot afford a big purchase",
		P.can_afford(me, 10.0) == false and P.pay(me, 10.0) == false)

	# --- reputation shifts but clamps to [-1, 1] --------------------------------
	TOP.call("reputation: starts neutral on every faction", P.rep_for(me, "police") == 0.0)
	TOP.call("reputation: positive standing rises toward a faction",
		P.rep_change(me, "police", 0.5) == 0.5)
	TOP.call("reputation: clamps hard at -1 (won't overdraw reputation)",
		P.rep_change(me, "corp", -5.0) == -1.0)
	TOP.call("reputation: clamps hard at +1",
		P.rep_change(me, "corp", 5.0) == 1.0)

	# --- quests (board starts empty; gigs land here) ----------------------------
	TOP.call("quests: day-one board starts empty", (me.get("quests", []) as Array).size() == 0)
	TOP.call("quests: accepting a real gig adds it",
		P.accept_quest(me, {"id": "gig_1", "objective": {"type": "fetch"}}) == true
		and P.has_quest(me, "gig_1"))
	TOP.call("quests: a duplicate acceptance is refused", P.accept_quest(me, {"id": "gig_1"}) == false)
	TOP.call("quests: accepting junk (no id) is refused", P.accept_quest(me, {}) == false)
	TOP.call("quests: completing a gig clears it from the board",
		P.complete_quest(me, "gig_1") == true and not P.has_quest(me, "gig_1"))
	TOP.call("quests: completing an unknown gig is refused", P.complete_quest(me, "nope") == false)

	# --- integration: the player threads through the authoritative systems ------
	var city_int = Topo.create(12345)
	var full_npc = NPCs.create(city_int, 12345)
	var npc_state := {"seed": 12345, "npcs": full_npc["npcs"], "ephemerals": full_npc["ephemerals"]}
	var player = P.create_player(city_int, 12345)
	# Skills attaches the player's talent profile into shared state (authoritative).
	Skills.create(city_int, npc_state, player)
	TOP.call("integration: Skills.create attaches the player talent profile to shared state",
		npc_state["player"].has("talents") and npc_state["player"]["talents"]["streetwise"]
			== player["talents"]["streetwise"])
	# Combat.create now gives the player an authoritative combat profile too.
	var combat = _combat_only(city_int, npc_state)
	TOP.call("integration: Combat.create attaches a combat profile to the player",
		npc_state["player"].get("combat") != null and npc_state["player"]["combat"]["hp"] == 3
		and npc_state["player"]["combat"]["weapon"] == "fists")
	# The full assembled world exposes the player on the shared-state channel.
	var world = Integration.build_world(12345, player)
	TOP.call("integration: build_world threads the player into shared state",
		world["player"] == player and world["npc_state"]["player"] == player)
	TOP.call("integration: an assembled world still builds without a player (opt-in, no surprise)",
		Integration.build_world(12345).get("player") == null)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# Build a minimal combat state so we can prove the player gets a profile, without
# re-running every module (Combat.create just needs a city + npc_state).
static func _combat_only(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var Combat = load("res://scripts/core/Combat.gd")
	return Combat.create(city, npc_state)

static func _zone_of(city: Dictionary, block_id: int) -> String:
	for b in city["blocks"]:
		if int(b["id"]) == int(block_id):
			return str(b["zoning"])
	return ""

# A day-one operator's home is residential when the city has any; otherwise it's
# the cheapest block (affordable housing wherever it is).
static func _affordable_home(city: Dictionary, block_id: int) -> bool:
	var has_res := false
	var cheapest := []
	var best := 2.0
	for b in city["blocks"]:
		if str(b["zoning"]) == "residential":
			has_res = true
		var w = float(b["wealth"])
		if w < best:
			best = w; cheapest = [int(b["id"])]
		elif w == best:
			cheapest.append(int(b["id"]))
	if has_res:
		return _zone_of(city, block_id) == "residential"
	return cheapest.has(int(block_id))

# The cheapest block OTHER than `avoid` — used as a movement target so the player
# always steps onto a real, different, affordable block.
static func _other_home_block(city: Dictionary, avoid: int) -> int:
	var cheapest := []
	var best := 2.0
	for b in city["blocks"]:
		if int(b["id"]) == int(avoid):
			continue
		var w = float(b["wealth"])
		if w < best:
			best = w; cheapest = [int(b["id"])]
		elif w == best:
			cheapest.append(int(b["id"]))
	if cheapest.is_empty():
		return int((city["blocks"] as Array)[0]["id"])
	return cheapest[0]

static func _all_zero_rep(me: Dictionary) -> bool:
	for k in me.get("reputation", {}):
		if float(me["reputation"][k]) != 0.0:
			return false
	return me.get("reputation", {}).size() > 0
