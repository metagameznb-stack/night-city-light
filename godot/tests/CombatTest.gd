# tests/CombatTest.gd — combat, HP, armour, cyberware, status effects, cover &
# suppression (M8). Covers §5.1 (health + weapon outcomes + down-fatal odds +
# explosions + accuracy/suppression), §5.2 (armour tiers/absorption/consumption,
# nonlethal conversion, repair kits, cyber protection) and §5.3 (poison, burn,
# electrical, daze/unconscious schedules).
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var C = load("res://scripts/core/Combat.gd")

	var city = Topo.create(12345)
	var s5 = N.create(city, 12345)
	var npc_state = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var cs = C.create(city, npc_state)

	# ========================================================================
	# §6 MEDICINE / ARMOUR-REPAIR / CYBERWARE-REPAIR — reduce time (deterministic)
	# skill talent shortens the kit time: reduced = base * (1 - 0.5*talent), floored
	# at 0.25*base. No RNG — mirrors Search's talent*search-time reduction.
	# ========================================================================
	var talent := {"medicine": 1.0, "armour_repair": 0.0, "cyberware_repair": 0.5}
	TOP.call("medicine 1.0 halves time (1.0h -> 0.5h)", absf(C.kit_time(talent, "medicine", 1.0) - 0.5) < 1e-6)
	TOP.call("armour_repair 0.0 leaves time unchanged", absf(C.kit_time(talent, "armour_repair", 4.0) - 4.0) < 1e-6)
	TOP.call("cyberware_repair 0.5 -> 0.75x (8h -> 6h)", absf(C.kit_time(talent, "cyberware_repair", 8.0) - 6.0) < 1e-6)
	TOP.call("unlisted skill defaults to neutral 0.5", absf(C.kit_time(talent, "nope", 4.0) - 3.0) < 1e-6)
	TOP.call("talent above 1.0 floors the reduction at 0.25x base (4h -> 1h)", absf(C.kit_time({"medicine": 2.0}, "medicine", 4.0) - 1.0) < 1e-6)

	# ========================================================================
	# DETERMINITY (§2.1): the combat layer is a stable, reproducible slice
	# ========================================================================
	var cs2 = C.create(Topo.create(12345), npc_state)
	TOP.call("combat layer deterministic (same seed)", JSON.stringify(cs) == JSON.stringify(cs2))
	var cs3 = C.create(Topo.create(999), {"seed": 999, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]})
	TOP.call("combat seed-sensitive (diff seed -> diff profiles)",
		JSON.stringify(cs) != JSON.stringify(cs3))
	# every npc carries a combat profile with an armour dict + hp
	var fully_attached := true
	for n in cs["npcs"]:
		if not n.has("combat") or not n["combat"].has("armour") or not n["combat"]["armour"].has("absorption"):
			fully_attached = false
		if typeof(n.get("hp", -1)) != TYPE_INT:
			fully_attached = false
	TOP.call("every npc carries a combat profile (armour + hp)", fully_attached)
	# combat RNG derives from its OWN sub-seed (does not reshuffle identities)
	TOP.call("combat uses an independent 'combat' sub-seed", cs["seed"] == C._derive(12345, "combat"))
	# faction defaults: police get armour + pistol, gang get tier-1 + sword
	var has_cop := false
	var has_gang := false
	for n in cs["npcs"]:
		var role = n.get("role", n.get("occupation"))
		if role == "police officer":
			has_cop = true
			if n["combat"]["armour"]["tier"] != 3 or n["combat"]["weapon"] != "pistol":
				TOP.call("police start with tier-3 armour + pistol", false)
		if role == "gang member":
			has_gang = true
			if n["combat"]["armour"]["tier"] != 1 or n["combat"]["weapon"] != "sword":
				TOP.call("gang start with tier-1 armour + sword", false)
	# (a seeded city almost surely has both)
	TOP.call("police + gang present to check defaults", has_cop and has_gang)

	# ========================================================================
	# WEAPON OUTCOMES (§5.1) — pure lookup table
	# ========================================================================
	TOP.call("unarmed/blunt are nonlethal", not C.is_lethal("fists") and not C.is_lethal("baton"))
	TOP.call("unarmed=1 blunt=1, larger blunt=2", C.base_dmg("fists") == 1 and C.base_dmg("baton") == 1 and C.base_dmg("club") == 2)
	TOP.call("knife=1 lethal, sword=2 lethal", C.base_dmg("knife") == 1 and C.is_lethal("knife") and C.base_dmg("sword") == 2 and C.is_lethal("sword"))
	TOP.call("small arm=1", C.base_dmg("pistol") == 1)
	TOP.call("long arm=1 normal / 2 on headshot", C.raw_dmg("rifle", false, false)["dmg"] == 1 and C.raw_dmg("rifle", true, false)["dmg"] == 2)
	TOP.call("heavy=2 normal / 3 on rare critical", C.raw_dmg("rpg", false, false)["dmg"] == 2 and C.raw_dmg("rpg", false, true)["dmg"] == 3)
	TOP.call("heavy crit rolls at crit_rate", C.WEAPONS["rpg"]["crit_rate"] > 0.0 and C.WEAPONS["rpg"]["crit_rate"] < 1.0)

	# ========================================================================
	# ARMOUR TIERS (§5.2): budget split, whole budget used, tier-1 conversion
	# ========================================================================
	for t in [0, 1, 2, 3, 4, 5]:
		var a = C.build_armour(t)
		var cfg = C.ARMOUR[t]
		TOP.call("tier " + str(t) + " uses its whole budget", a["absorption"] + a["extra_hp"] == cfg["budget"])
		TOP.call("tier " + str(t) + " within absorb/durability caps",
			a["absorption"] <= cfg["max_absorb"] and a["extra_hp"] <= cfg["max_extra"])
	TOP.call("tier 1 is the only nonlethal-conversion armour",
		C.build_armour(1)["nonlethal"] and not C.build_armour(2)["nonlethal"])
	TOP.call("tier 5 caps at 2 absorption + 2 extra",
		C.build_armour(5)["absorption"] == 2 and C.build_armour(5)["extra_hp"] == 2)
	# override lets a tier split differently (tier 4: budget 3 -> 1 absorb + 2 dur)
	var split = C.build_armour(4, 1)
	TOP.call("armour budget can be split by call (4 -> 1 absorb + 2 dur)",
		split["absorption"] == 1 and split["extra_hp"] == 2)

	# ========================================================================
	# DAMAGE APPLICATION: ordering + absorption consumption (§5.1/§5.2)
	# ========================================================================
	var dcs = _make_cs(12345, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 3})
	dcs["npcs"][1]["combat"]["armour"] = C.build_armour(3) # absorb 2, extra 0
	var r1 = C.apply_damage(dcs, "vic", 1, false, "blunt")
	TOP.call("armour absorption absorbs first (abs 2->1)", dcs["npcs"][1]["combat"]["armour"]["absorption"] == 1 and r1["to_core"] == 0)
	var r2 = C.apply_damage(dcs, "vic", 1, false, "blunt")
	TOP.call("absorption consumed point by point (abs 1->0)", dcs["npcs"][1]["combat"]["armour"]["absorption"] == 0 and r2["to_core"] == 0)
	var r3 = C.apply_damage(dcs, "vic", 1, false, "blunt")
	TOP.call("damage over absorption hits core hp", dcs["npcs"][1]["combat"]["hp"] == 2 and r3["to_core"] == 1)
	# armour repair kit restores exactly one absorption point
	C.armour_repair_kit(dcs, "vic")
	TOP.call("armour repair kit restores one absorption point", dcs["npcs"][1]["combat"]["armour"]["absorption"] == 1)
	C.armour_repair_kit(dcs, "vic") # back to 2 (cap)
	TOP.call("armour repair kit respects cap", dcs["npcs"][1]["combat"]["armour"]["absorption"] == 2)

	# temp protection (cyber shield) absorbs before armour
	var tcs = _make_cs(12345, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 3})
	tcs["npcs"][1]["combat"]["armour"] = C.build_armour(3)
	tcs["npcs"][1]["combat"]["temp_prot"] = 2
	var rt = C.apply_damage(tcs, "vic", 3, false, "small_arm")
	TOP.call("temp_prot absorbs before armour (3 raw: 2 shield + 1 absorb, 0 to core)",
		rt["to_core"] == 0 and rt["absorbed"] == 3 and tcs["npcs"][1]["combat"]["temp_prot"] == 0 and tcs["npcs"][1]["combat"]["hp"] == 3)

	# ========================================================================
	# DOWNING + FATAL/KO ODDS (§5.1) — distributions over fixed master seeds
	# ========================================================================
	var small_arm_kills = _kill_rate(4000, "pistol", 0, "civilian")
	TOP.call("small arms ~50% fatal on down (0.42..0.58)", small_arm_kills > 0.42 and small_arm_kills < 0.58)
	var knife_kills = _kill_rate(4000, "knife", 0, "civilian")
	TOP.call("knife ~50% fatal on down (0.42..0.58)", knife_kills > 0.42 and knife_kills < 0.58)
	var long_arm_kills = _kill_rate(4000, "rifle", 0, "civilian")
	TOP.call("long arms 100% fatal on down", long_arm_kills > 0.99)
	var heavy_kills = _kill_rate(4000, "rpg", 0, "civilian")
	TOP.call("heavy weapons 100% fatal on down", heavy_kills > 0.99)
	var fists_kills = _kill_rate(4000, "fists", 0, "civilian")
	TOP.call("unarmed never lethal (0% fatal)", fists_kills == 0.0)
	# tier-1 armour converts a lethal down into a KO (small arm) -> ~0% fatal
	var conv_kills = _kill_rate(4000, "pistol", 1, "civilian")
	TOP.call("tier-1 armour converts lethal down to KO (~0% fatal)", conv_kills < 0.03)
	# but heavy ignores conversion -> still 100%
	var heavy_conv_kills = _kill_rate(4000, "rpg", 1, "civilian")
	TOP.call("heavy ignores armour conversion (100% fatal)", heavy_conv_kills > 0.99)

	# a single scripted down resolves deterministically: same seed + same
	# sequence => identical down roll (both states identical, tier-0 so it downs)
	var scs = _make_cs(424242, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 1})
	scs["npcs"][1]["combat"]["weapon"] = "pistol"
	scs["npcs"][1]["combat"]["armour"] = C.build_armour(0)
	var one = C.attack(scs, "att", "vic", "pistol")
	var tcs2 = _make_cs(424242, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 1})
	tcs2["npcs"][1]["combat"]["weapon"] = "pistol"
	tcs2["npcs"][1]["combat"]["armour"] = C.build_armour(0)
	var twice = C.attack(tcs2, "att", "vic", "pistol")
	TOP.call("down-fate reproducible (same seed -> same result)", one["result"] == twice["result"])

	# ========================================================================
	# EXECUTION BYPASS (§5.2): finishing an already-downed target is lethal
	# ========================================================================
	var ecs = _make_cs(777, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 1})
	ecs["npcs"][1]["combat"]["weapon"] = "knife"
	ecs["npcs"][1]["combat"]["armour"] = C.build_armour(1) # converts lethal -> KO
	ecs["npcs"][1]["combat"]["hp"] = 1
	var first = C.attack(ecs, "att", "vic", "knife")
	TOP.call("tier-1 armour saves a knife down (KO, not kill)", first["result"] == "ko" and not ecs["npcs"][1]["combat"]["statuses"]["killed"])
	var second = C.attack(ecs, "att", "vic", "knife")
	TOP.call("deliberate execution of the downed target is lethal", second["result"] == "killed")

	# ========================================================================
	# BURN §5.3: bypasses armour, eats structure before health, self-extinguishes
	# ========================================================================
	TOP.call("burn schedule: ticks = floor(elapsed/30)", C.burn_ticks(29) == 0 and C.burn_ticks(30) == 1 and C.burn_ticks(90) == 3)
	TOP.call("burn schedule: self-extinguish chances 0/.5/.75/1.0",
		C.burn_extinguish_chance(30) == 0.0 and C.burn_extinguish_chance(60) == 0.5 and
		C.burn_extinguish_chance(100) == 0.75 and C.burn_extinguish_chance(120) == 1.0)
	var bcs = _make_cs(55, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 5})
	bcs["npcs"][1]["combat"]["armour"] = C.build_armour(5) # abs 2, extra 2 ; max hp 3+2=5
	bcs["npcs"][1]["combat"]["weapon"] = "fists"
	C.ignite(bcs, "vic")
	C.advance_burn(bcs, "vic", 30.0)
	TOP.call("burn tick does 1 dmg but eats armour structure first (hp untouched)",
		bcs["npcs"][1]["combat"]["armour"]["extra_hp"] == 1 and bcs["npcs"][1]["combat"]["hp"] == 5)
	# a single 60s advance applies 2 more ticks deterministically (damage loop
	# runs fully before the self-extinguish roll, so hp is unaffected by the roll):
	# structure 1->0 then health 5->4.
	C.advance_burn(bcs, "vic", 60.0)
	TOP.call("burn reaches health once structure is gone (extra 1->0, hp 5->4)",
		bcs["npcs"][1]["combat"]["armour"]["extra_hp"] == 0 and bcs["npcs"][1]["combat"]["hp"] == 4)
	# fire fully out by 120s regardless of seed
	var fcs = _make_cs(1, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 5})
	fcs["npcs"][1]["combat"]["armour"] = C.build_armour(5)
	fcs["npcs"][1]["combat"]["weapon"] = "fists"
	C.ignite(fcs, "vic")
	C.advance_burn(fcs, "vic", 120.0)
	TOP.call("burn is always extinguished by 120s", fcs["npcs"][1]["combat"]["statuses"]["burning"] == false)

	# ========================================================================
	# ELECTRICAL §5.3: bypasses armour, no stun, 1 dmg / 30s
	# ========================================================================
	var ecs2 = _make_cs(9, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	ecs2["npcs"][1]["combat"]["armour"] = C.build_armour(5)
	ecs2["npcs"][1]["combat"]["weapon"] = "fists"
	C.electrify(ecs2, "vic")
	C.advance_electrical(ecs2, "vic", 60.0)
	TOP.call("electrical does 2 dmg over 60s bypassing armour", ecs2["npcs"][1]["combat"]["hp"] == 8 and ecs2["npcs"][1]["combat"]["armour"]["absorption"] == 2)
	TOP.call("electrical never stuns (no daze)", ecs2["npcs"][1]["combat"]["statuses"]["dazed"] == 0)

	# ========================================================================
	# POISON §5.3: max-hp sink, healing blocked, mortality roll
	# ========================================================================
	var pcs = _make_cs(3, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 3})
	pcs["npcs"][1]["combat"]["weapon"] = "fists"
	C.poison(pcs, "vic", 2)
	TOP.call("poison lowers max hp by 1/day", C.max_hp(pcs, "vic") == 1)
	TOP.call("poison clamps current hp to reduced max", pcs["npcs"][1]["combat"]["hp"] == 1)
	TOP.call("healing cannot exceed poison-reduced max", C.heal(pcs, "vic", 5) == 0)
	C.cure_poison(pcs, "vic")
	TOP.call("cure restores max hp", C.max_hp(pcs, "vic") == 3)
	TOP.call("healing works after cure", C.heal(pcs, "vic", 1) == 1)
	# mortality roll at zero max hp: 50/50, rolled once
	var deaths := 0
	for i in 2000:
		var mcs = _make_cs(900000 + i, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 3})
		mcs["npcs"][1]["combat"]["weapon"] = "fists"
		C.poison(mcs, "vic", 10) # raw_max = 3 - 10 = -7 (<=0) -> mortality roll
		if C.poison_death_roll(mcs, "vic"):
			deaths += 1
	TOP.call("poison mortality roll ~50% (880..1120 / 2000)", deaths > 880 and deaths < 1120)
	# rolled once: repeated calls on the same target are stable
	var pcs2 = _make_cs(900000, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 3})
	pcs2["npcs"][1]["combat"]["weapon"] = "fists"
	C.poison(pcs2, "vic", 10)
	var dr_first = C.poison_death_roll(pcs2, "vic")
	var dr_second = C.poison_death_roll(pcs2, "vic")
	TOP.call("poison mortality roll happens once (idempotent)", dr_first == dr_second)

	# ========================================================================
	# DAZE / UNCONSCIOUS (§5.3): stacks to unconscious; heavy suppresses
	# ========================================================================
	var dcs2 = _make_cs(4, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	dcs2["npcs"][1]["combat"]["weapon"] = "fists"
	C.add_daze(dcs2, "vic", 2)
	TOP.call("2 daze stacks do not knock out", dcs2["npcs"][1]["combat"]["statuses"]["unconscious"] == false)
	C.add_daze(dcs2, "vic", 1)
	TOP.call("3 daze stacks knock out", dcs2["npcs"][1]["combat"]["statuses"]["unconscious"] == true)
	# heavy suppressive fire stacks suppression on the defender
	var hcs = _make_cs(6, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	hcs["npcs"][1]["combat"]["weapon"] = "fists"
	C.attack(hcs, "att", "vic", "rpg")
	TOP.call("heavy weapon adds suppression", hcs["npcs"][1]["combat"]["statuses"]["suppression"] >= 1)

	# ========================================================================
	# ACCURACY / COVER / SUPPRESSION (§5.1) — directional, pure
	# ========================================================================
	var acs = _make_cs(7, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	acs["npcs"][0]["combat"]["skills"] = {"small_arms": 0.9}
	acs["npcs"][1]["combat"]["weapon"] = "fists"
	var low = C.hit_chance(acs, "att", "pistol", 5.0, false, false, false, 0.5)
	var far = C.hit_chance(acs, "att", "pistol", 40.0, false, false, false, 0.5)
	TOP.call("shooter range beats beyond-effective-range", low > far)
	var uncovered = C.hit_chance(acs, "att", "pistol", 5.0, false, false, false, 0.5)
	var covered = C.hit_chance(acs, "att", "pistol", 5.0, false, true, false, 0.5)
	TOP.call("cover reduces hit chance", uncovered > covered)
	var moving = C.hit_chance(acs, "att", "pistol", 5.0, true, false, false, 0.5)
	TOP.call("firing on the move reduces hit chance", uncovered > moving)
	var skilled = C.hit_chance(acs, "att", "pistol", 5.0, false, false, false, 1.0)
	TOP.call("higher skill raises hit chance", skilled > uncovered)
	var heavy_cover = C.hit_chance(acs, "att", "rpg", 5.0, false, true, false, 0.5)
	var heavy_cover_sup = C.hit_chance(acs, "att", "rpg", 5.0, false, true, true, 0.5)
	TOP.call("heavy suppressive fire degrades cover", heavy_cover_sup < heavy_cover)
	# accuracy is bounded to [0.05, 0.98]
	TOP.call("hit chance stays within [0.05,0.98]", low >= 0.05 and low <= 0.98)

	# ========================================================================
	# EXPLOSIONS (§5.1): fixed damage, no falloff, chain on heavy
	# ========================================================================
	TOP.call("explosion fixed damage + radius (no falloff)", C.blast_damage("grenade") == 2 and C.blast_radius("grenade") == 3.0)
	var xcs = _make_cs(11, [{"id": "a", "role": "civilian", "faction": "civilian", "hp": 10},
			{"id": "b", "role": "civilian", "faction": "civilian", "hp": 10}])
	var xd = C.detonate(xcs, "grenade", ["a", "b"])
	TOP.call("explosion hits every target in radius with fixed damage", xd.size() == 2 and xd[0]["dmg"] == 2 and xd[1]["dmg"] == 2)
	TOP.call("only chainable weapons chain", C.is_chainable("rpg") and C.is_chainable("grenade") and not C.is_chainable("pistol"))
	var chain = C.maybe_chain(xcs, "rpg", ["a"])
	TOP.call("heavy explosion may chain to a nearby explosive (returns array)", typeof(chain) == TYPE_ARRAY)

	# ========================================================================
	# TIME ADVANCE — status schedules advance in-world (§5.3)
	# ========================================================================
	# advance_time drives status schedules, each isolated on its own victim
	var tc = _make_cs(13, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	tc["npcs"][1]["combat"]["weapon"] = "fists"
	C.ignite(tc, "vic")
	C.advance_time(tc, 30.0)
	TOP.call("advance_time burns once per 30s", tc["npcs"][1]["combat"]["statuses"]["burn_elapsed"] >= 30.0)
	var ecs3 = _make_cs(14, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	ecs3["npcs"][1]["combat"]["weapon"] = "fists"
	C.electrify(ecs3, "vic")
	C.advance_time(ecs3, 60.0)
	TOP.call("advance_time electrical does 2 dmg over 60s", ecs3["npcs"][1]["combat"]["hp"] == 8)
	var dcs3 = _make_cs(15, {"id": "vic", "role": "civilian", "faction": "civilian", "hp": 10})
	dcs3["npcs"][1]["combat"]["weapon"] = "fists"
	C.add_daze(dcs3, "vic", 3)
	C.advance_time(dcs3, 10.0)
	TOP.call("advance_time decays one daze stack per 10s", dcs3["npcs"][1]["combat"]["statuses"]["dazed"] == 2)

	# ========================================================================
	# CROSS-PROCESS REPLAY (§2.1): a scripted combat sequence is byte-identical
	# ========================================================================
	var replay = _replay(987654)
	TOP.call("scripted combat sequence is byte-identical (cross-process ready)",
		JSON.stringify(replay) == JSON.stringify(_replay(987654)))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# ============================================================================
# test helpers
# ============================================================================

# Build a combat state with a single attacker ("att") + given victim(s).
# Uses a bare seed-bearing city dict: Combat only reads meta.seed, so there is
# no need to build full topology on the hot path.
static func _make_cs(seed, victim):
	var C = load("res://scripts/core/Combat.gd")
	var victims := []
	if victim.has("id"):
		victims.append(victim)
	else:
		victims = victim
	var npcs = [{"id": "att", "role": "police officer", "faction": "police", "hp": C.CORE_HP}]
	for v in victims:
		var vn = {"id": v["id"], "role": "civilian", "faction": "civilian", "hp": v["hp"]}
		npcs.append(vn)
	var cs = C.create({"meta": {"seed": seed}}, {"seed": seed, "npcs": npcs, "ephemerals": []})
	# the victim's starting hp is authoritative in the combat profile
	for v in victims:
		cs["npcs"][1]["combat"]["hp"] = v["hp"]
	return cs

# Fraction of downing hits that end in death, over `trials` fresh master seeds.
static func _kill_rate(trials: int, weapon: String, tier: int, role) -> float:
	var C = load("res://scripts/core/Combat.gd")
	var kills := 0
	for i in trials:
		var master = 500000 + i
		var npcs = [
			{"id": "att", "role": role, "faction": "civilian", "hp": 1},
			{"id": "vic", "role": role, "faction": "civilian", "hp": 1},
		]
		var cs = C.create({"meta": {"seed": master}}, {"seed": master, "npcs": npcs, "ephemerals": []})
		cs["npcs"][0]["combat"]["weapon"] = weapon
		cs["npcs"][1]["combat"]["weapon"] = weapon
		cs["npcs"][1]["combat"]["armour"] = C.build_armour(tier)
		cs["npcs"][1]["combat"]["hp"] = 1
		var r = C.attack(cs, "att", "vic", weapon)
		if r["result"] == "killed":
			kills += 1
	return float(kills) / float(trials)

# A scripted sequence of attacks; returns the serialized combat state.
static func _replay(seed: int) -> String:
	var Topo = load("res://scripts/core/Topology.gd")
	var C = load("res://scripts/core/Combat.gd")
	var city = Topo.create(seed)
	var npcs = [
		{"id": "att", "role": "police officer", "faction": "police", "hp": C.CORE_HP},
		{"id": "vic", "role": "gang member", "faction": "gang_0", "hp": C.GANG_HP},
	]
	var cs = C.create(city, {"seed": seed, "npcs": npcs, "ephemerals": []})
	cs["npcs"][0]["combat"]["hp"] = C.CORE_HP
	cs["npcs"][1]["combat"]["hp"] = C.GANG_HP
	C.attack(cs, "att", "vic", "pistol")
	C.attack(cs, "att", "vic", "pistol")
	C.medical_kit(cs, "att")
	C.ignite(cs, "vic")
	C.advance_time(cs, 45.0)
	return JSON.stringify(cs["npcs"][1]["combat"])
