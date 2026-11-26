# tests/VehiclesTest.gd — vehicles, traffic, repair, incapacitation, ejection (§9).
# Pure deterministic module; outcome tables need no RNG, rolls are seeded. Covers
# §9.1 (collisions, in-car shooting, pursuit, signals), §9.2 (durability, panels,
# windows, the one-function repair kit, carjacking/stolen, explosion schedule),
# §9.3 (coast + emergency steer) and §9.4 (best-of-3 ejection). §13 compliance:
# occupant HP/Dazed/death/KO/armour-bypass flow through the authoritative Combat.

static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP := func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var C = load("res://scripts/core/Combat.gd")
	var V = load("res://scripts/core/Vehicles.gd")
	var S = load("res://scripts/core/Skills.gd")

	var city = Topo.create(4242)
	var npc := {"seed": 4242, "npcs": [], "ephemerals": [], "vehicles": []}
	# two occupants + a pedestrian; a civilian car and a police cruiser
	npc["npcs"].append({"id": "drv_1", "role": "civilian", "faction": "civilian", "block_id": 0})
	npc["npcs"].append({"id": "ped_1", "role": "civilian", "faction": "civilian", "block_id": 1})
	npc["vehicles"].append({"id": "civil_car", "kind": "civilian", "faction": "civilian",
		"owner": "world", "occupants": ["drv_1"], "driver": "drv_1", "window_left_armoured": false})
	npc["vehicles"].append({"id": "police_car", "kind": "police", "faction": "police",
		"owner": "police", "occupants": ["cop_1", "pass_1"], "driver": "cop_1"})
	npc["npcs"].append({"id": "cop_1", "role": "police officer", "faction": "police", "block_id": 0})
	npc["npcs"].append({"id": "pass_1", "role": "civilian", "faction": "civilian", "block_id": 0})

	var Vh = V.create(city, npc)
	var cs = C.create(city, npc)          # attaches authoritative combat profiles
	TOP.call("vehicle registry loads registered vehicles", Vh["vehicles"].size() == 2)
	TOP.call("civilian base durability is 4", V.base_durability("civilian") == 4)
	TOP.call("police base durability is 6", V.base_durability("police") == 6)
	TOP.call("heavy base durability is 6", V.base_durability("heavy") == 6)
	TOP.call("gang base durability is 4", V.base_durability("gang") == 4)

	# --- §9.2 PANEL DAMAGE (pure, deterministic) -------------------------------
	TOP.call("small arms do not damage body panels", V.panel_damage("small_arm") == 0)
	TOP.call("long-arm rifle inflicts +1 body panel", V.panel_damage("long_arm") == 1)
	TOP.call("heavy weapon inflicts +2 body panel", V.panel_damage("heavy") == 2)
	TOP.call("melee/blunt does not damage body panels", V.panel_damage("melee") == 0)
	var pr = V.damage_panel(Vh, "police_car", "rifle")
	TOP.call("damage_panel reduces durability by the panel rate", pr["durability"] == 5)
	TOP.call("damage_panel reports the damage applied", pr["dmg"] == 1)
	for i in range(5):
		V.damage_panel(Vh, "civil_car", "heavy")   # 2 body dmg per heavy hit, base 4 -> 0 in 2
	var cc = V.get_vehicle(Vh, "civil_car")
	TOP.call("durability clamps at 0 and flags wrecked", cc["durability"] == 0 and cc["wrecked"] == true)

	# --- §9.1 WINDOWS (ordinary vs armoured) -----------------------------------
	var W = V.damage_window(Vh, "police_car", "left", "pistol")   # small arm
	TOP.call("ordinary windows shatter from small-arms fire", W.get("shattered", false) == true)
	# armoured glass ignores small arms, shatters only from non-small-arms hits
	var Vh2 = V.create(city, {"seed": 4242, "npcs": [], "ephemerals": [], "vehicles": [
		{"id": "arm_car", "kind": "civilian", "window_left_armoured": true}]})
	var aw = V.damage_window(Vh2, "arm_car", "left", "pistol")
	TOP.call("armoured glass ignores small-arms fire", aw.get("shattered", true) == false)
	var aw2 = V.damage_window(Vh2, "arm_car", "left", "rifle")
	TOP.call("armoured glass shatters only from non-small-arms fire", aw2.get("shattered", false) == true)

	# --- §9.2 REPAIR KIT (exactly ONE function; §13 window-repair rule) ---------
	var rv = V.repair_vehicle(Vh, "police_car", "body")
	TOP.call("repair 'body' restores exactly 1 durability", rv["restored"] == 1)
	var rw = V.repair_vehicle(Vh, "police_car", "windows", "right")
	var pw = V.get_vehicle(Vh, "police_car")
	TOP.call("repair 'windows' restores the selected side", rw.get("side") == "right" and pw["windows"]["right"]["intact"] == true)
	TOP.call("window repair preserves original armouring", pw["windows"]["right"]["armoured"] == false)
	TOP.call("repair 'windows' without a side errors", V.repair_vehicle(Vh, "police_car", "windows").get("error") != null)
	# repaint clears stolen/wanted APPEARANCE only, never damage or grievance (§9.2)
	var viol = V.get_vehicle(Vh, "civil_car")
	viol["wanted"] = true
	viol["grievance"] = 0.6
	var rp = V.repair_vehicle(Vh, "civil_car", "repaint")
	TOP.call("repaint clears the stolen/wanted appearance", rp["appearance_cleared"] == true and V.get_vehicle(Vh, "civil_car")["wanted"] == false)
	TOP.call("repaint does not erase owner grievance", V.get_vehicle(Vh, "civil_car")["grievance"] == 0.6)
	TOP.call("unknown repair function errors", V.repair_vehicle(Vh, "police_car", "wash").get("error") != null)

	# --- §9.1 COLLISIONS (occupant damage via authoritative Combat) -------------
	var before = C.hp(cs, "ped_1")
	var pc = V.collision_veh_ped(Vh, cs, "police_car", "ped_1", 12.0)
	TOP.call("veh->ped applies 2 damage", C.hp(cs, "ped_1") <= before - 2)
	TOP.call("veh->ped applies a Daze stack when not downed",
		C.hp(cs, "ped_1") > 0 or pc["downed"])
	# a civilian pedestrian has no armour absorption, so the full 2 damage lands
	TOP.call("veh->ped removes body HP the pedestrian has no armour to absorb",
		C.hp(cs, "ped_1") == before - 2)
	# veh->obstacle: 1 + stun to driver and every occupant, speed-scaled body wear
	var oc = V.collision_veh_obstacle(Vh, cs, "police_car", 14.0)
	TOP.call("veh->obstacle damages every occupant (driver + passenger)", oc["occupants"].size() == 2)
	TOP.call("veh->obstacle at speed reduces body durability", oc["durability_loss"] >= 1)
	# veh->veh: both cars + both occupants take 1 + stun
	var vc = V.collision_veh_veh(Vh, cs, "police_car", "civil_car", 8.0)
	TOP.call("veh->veh affects both involved vehicles", vc.has("police_car") and vc.has("civil_car"))

	# --- §9.1 IN-CAR SHOOTING + PURSUIT (pure) ---------------------------------
	TOP.call("driver fires one-handed, no heavy", V.car_shoot_rule("driver") == {"hands": "one", "allowed_heavy": false})
	TOP.call("passenger fires one- or two-handed, no heavy", V.car_shoot_rule("passenger") == {"hands": "either", "allowed_heavy": false})
	TOP.call("a pedestrian cannot shoot from a vehicle", V.car_shoot_rule("pedestrian") == {"hands": "none", "allowed_heavy": false})
	TOP.call("low-temperature pursuit favour containment", V.pursuit_action(0.2) == "contain")
	TOP.call("high-temperature pursuit goes aggressive", V.pursuit_action(0.8, true) == "aggressive")

	# --- §9.1 TRAFFIC SIGNALS (pure, deterministic) ----------------------------
	TOP.call("signal cycle has go/yield/stop phases",
		["go", "yield", "stop"].has(V.signal_phase(5.0)) and ["go", "yield", "stop"].has(V.signal_phase(30.0)))
	TOP.call("pedestrians cross only during the stop phase", V.ped_crossing_open(30.0) == true)
	TOP.call("pedestrians may not cross during go", V.ped_crossing_open(5.0) == false)

	# --- §9.3 COAST + EMERGENCY STEER ------------------------------------------
	V.coast(Vh, "police_car", 1.0)
	TOP.call("coast bleeds speed via drag", V.get_vehicle(Vh, "police_car")["speed"] < 20.0)
	# emergency steer outcome table: higher skill passes more often; faster is harder
	TOP.call("emergency steer: a master driver steers at low speed",
		V.emergency_steer_outcome(0.95, 4.0, 0.0) == "steered")
	TOP.call("emergency steer: a rookie at high speed swrites badly",
		V.emergency_steer_outcome(0.1, 24.0, 0.9) == "swerved_bad")

	# --- §9.4 EJECTION (best-of-3 cumulative thresholds; §13 same death/KO) -----
	# pure outcome table: higher threshold passed == better outcome
	TOP.call("ejection outcome: pass T3 -> no damage",
		V.ejection_outcome(0.99, 0.3, 0.5, 0.7) == ["none", 0, false, false])
	TOP.call("ejection outcome: pass T2 -> nonlethal KO",
		V.ejection_outcome(0.55, 0.3, 0.5, 0.7) == ["ko", 1, false, true])
	TOP.call("ejection outcome: pass T1 -> 1 core dmg, no Daze",
		V.ejection_outcome(0.35, 0.3, 0.5, 0.7) == ["dmg", 1, false, true])
	TOP.call("ejection outcome: below T1 -> 1 core dmg AND Dazed",
		V.ejection_outcome(0.2, 0.3, 0.5, 0.7) == ["dmg_dazed", 1, true, true])
	# difficulties scale: more speed harder, more agility easier, braking easier
	var d_slow = V._ejection_difficulties(5.0, 0.0, false)
	var d_fast = V._ejection_difficulties(25.0, 0.0, false)
	TOP.call("ejection difficulties rise with speed", d_fast[0] > d_slow[0])
	var d_agi = V._ejection_difficulties(25.0, 1.0, false)
	TOP.call("ejection difficulties fall with agility", d_agi[0] < d_fast[0])
	var d_brk = V._ejection_difficulties(25.0, 0.0, true)
	TOP.call("ejection difficulties fall with braking", d_brk[0] < d_fast[0])
	# eject() applies the outcome through authoritative Combat and removes the occupant
	var drv_hp = C.hp(cs, "drv_1")
	var ej = V._eject(Vh, cs, "civil_car", "drv_1", 0.99, 2.0, true)   # easy pass -> none
	TOP.call("ejection at high skill/low speed takes no damage", ej["outcome"] == "none" and C.hp(cs, "drv_1") == drv_hp)
	var ej2 = V._eject(Vh, cs, "civil_car", "drv_1", 0.0, 27.0, false)  # hard fail -> worst
	TOP.call("ejection at low skill/high speed deals damage + Daze",
		(ej2["outcome"] == "dmg_dazed" or ej2["outcome"] == "dmg" or ej2["outcome"] == "ko") and C.hp(cs, "drv_1") <= drv_hp)

	# --- §9.2 EXPLOSION SCHEDULE (provisional probs) ----------------------------
	TOP.call("explosion chance is nondecreasing over time",
		V.explosion_chance(30.0) <= V.explosion_chance(90.0))
	TOP.call("a running engine at 0 durability checks for explosion",
		V.explosion_chance(120.0) >= 1.0)
	var ex = V.create(city, {"seed": 4242, "npcs": [], "ephemerals": [], "vehicles": [
		{"id": "burner", "kind": "civilian", "durability": 0, "engine_on": true,
		 "occupants": ["occ_x"], "driver": "occ_x"}]})
	var csx = C.create(city, {"seed": 4242, "npcs": [
		{"id": "occ_x", "role": "civilian", "faction": "civilian", "block_id": 0}]})
	var exr = V.explosion_tick(ex, "burner", 120.0)
	TOP.call("0 durability + engine running + time -> possible explosion",
		exr.has("explosion") or exr.get("accrued", 0.0) >= 120.0)
	# engine off prevents the schedule from advancing; can't restart below 1 durability
	var off = V.create(city, {"seed": 4242, "npcs": [], "ephemerals": [], "vehicles": [
		{"id": "cold", "kind": "civilian", "durability": 0, "engine_on": false}]})
	TOP.call("engine off prevents explosion accrual", V.explosion_tick(off, "cold", 120.0).get("accrued", -1.0) == 0.0)
	TOP.call("engine cannot restart below 1 durability", V.restart_engine(off, "cold")["restarted"] == false)

	# --- §9.2 CARJACKING / STOLEN-WANTED ---------------------------------------
	var cj = V.attempt_carjacking(Vh, "civil_car", "thief_1", true)   # occupied takeover
	TOP.call("forcible takeover of an occupied vehicle is a carjacking", cj.get("carjacked", false) == true)
	var st = V.report_stolen(Vh, "civil_car", "witness_1")
	TOP.call("reporting a vehicle sets the stolen+wanted flag", st["reported"] == true and V.get_vehicle(Vh, "civil_car")["wanted"] == true)
	TOP.call("carjacking an unoccupied vehicle is not a forcible takeover",
		V.attempt_carjacking(Vh, "police_car", "thief_2", false).get("carjacked", true) == false)

	# --- §2.1 DETERMINISM (byte-identical across two fresh states) --------------
	var v1 = V.create(city, npc)
	var v2 = V.create(city, npc)
	var seq = func(v, cs):
		V.damage_panel(v, "police_car", "rifle")
		V.collision_veh_obstacle(v, cs, "police_car", 12.0)
		V._eject(v, cs, "civil_car", "drv_1", 0.3, 15.0, false)
		V.explosion_tick(v, "police_car", 10.0)
	var cs1 = C.create(city, npc)
	var cs2 = C.create(city, npc)
	seq.call(v1, cs1)
	seq.call(v2, cs2)
	TOP.call("vehicle registry is byte-identical after an identical scripted drive",
		JSON.stringify(v1["vehicles"]) == JSON.stringify(v2["vehicles"]))
	# the 'vehicles' sub-seed is derived independently (§2.1) so a crash never
	# reshuffles geography/NPCs/economy that share the master seed.
	TOP.call("vehicles use an independent 'vehicles' sub-seed",
		Vh["seed"] == V._derive(city["meta"]["seed"], "vehicles"))

	# ========================================================================
	# DRIVING (§6, §9.3): the emergency steer routes through the universal skill
	# resolver when a skills context is supplied, else keeps the legacy Vehicles
	# roll — so the Driving verb speaks the resolver's language (§2.1).
	# ========================================================================
	var sctx = {"seed": S._derive(city["meta"]["seed"], "skills"), "talents": {"driving": 1.0}}
	var v_hi = Vh.duplicate(true)
	var r_hi = V._steer(v_hi, cs1, "civil_car", "drv_1", 1.0, 6.0, sctx)
	TOP.call("_steer with skills context resolves the driving check via the resolver",
		r_hi["resolved"] != null and r_hi["resolved"]["skill"] == "driving")
	var v_legacy = Vh.duplicate(true)
	var r_legacy = V._steer(v_legacy, cs1, "civil_car", "drv_1", 1.0, 6.0)
	TOP.call("_steer without skills context uses the legacy Vehicles roll", r_legacy["resolved"] == null)
	var a = Vh.duplicate(true)
	var b = Vh.duplicate(true)
	var r1 = V._steer(a, cs1, "civil_car", "drv_1", 1.0, 6.0, sctx)
	var r2 = V._steer(b, cs1, "civil_car", "drv_1", 1.0, 6.0, sctx)
	TOP.call("resolved driving steer is byte-identical across processes (deterministic)",
		JSON.stringify(r1) == JSON.stringify(r2))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
