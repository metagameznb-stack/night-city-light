# tests/FactionStrategyTest.gd — territorial control, contests, faction memory (§12.3 P1)
# Drives how factions gain/lose blocks over time via four factors: neighbourhood
# reputation, public order (crime pressure), faction morale, and player
# interference. Built on Topology.influence + Awareness + Crime; the "faction"
# sub-seed is independent (§2.1). Pure functions => byte-identical across processes.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var F = load("res://scripts/core/FactionStrategy.gd")
	var C = load("res://scripts/core/Crime.gd")
	var A = load("res://scripts/core/Awareness.gd")

	var city = Topo.create(12345)
	var npc_state = {"seed": 12345, "npcs": [], "ephemerals": []}
	var st = F.create(city, npc_state)

	# HQ blocks by faction (precise: each gang's OWN HQ, not the first found)
	var pol_hq := -1
	var corp_hq := -1
	var gangs := {}
	for b in city["blocks"]:
		var h = str(b.get("hq", ""))
		if h == "police":
			pol_hq = b["id"]
		elif h == "corp":
			corp_hq = b["id"]
		elif h.begins_with("gang_"):
			gangs[h] = b["id"]
	var gang_hq = gangs.get("gang_0", -1)
	TOP.call("police HQ found", pol_hq >= 0)
	TOP.call("corp HQ found", corp_hq >= 0)
	TOP.call("gang HQ found", gang_hq >= 0)

	# ========================================================================
	# SEED / DETERMINITY (§2.1)
	# ========================================================================
	var st_other = F.create(Topo.create(999), {"seed": 999})
	TOP.call("faction sub-seed independent of the master seed", st["seed"] != 12345)
	TOP.call("faction sub-seed independent of another world", st["seed"] != st_other["seed"])
	# identical scripted sequence on two fresh states -> identical snapshot (§2.1)
	var s1 = F.create(Topo.create(12345), {"seed": 12345})
	var s2 = F.create(Topo.create(12345), {"seed": 12345})
	for st_ref in [s1, s2]:
		F.set_reputation(st_ref, "police", pol_hq, 0.5)
		F.interfere(st_ref, "gang_0", gang_hq, -0.3, "raid")
		F.advance_ticks(st_ref, 21)
	TOP.call("identical sequence is byte-identical", JSON.stringify(F.snapshot(s1)) == JSON.stringify(F.snapshot(s2)))

	# ========================================================================
	# BASELINE control == Topology influence (§8): each faction anchors its HQ
	# ========================================================================
	TOP.call("faction fully controls its own HQ", F.control(st, "police", pol_hq) >= 0.99)
	TOP.call("HQ block controller is the home faction", F.controller(st, pol_hq) == "police")
	TOP.call("corp fully controls its own HQ", F.control(st, "corp", corp_hq) >= 0.99)
	TOP.call("gang fully controls its own HQ", F.control(st, "gang_0", gang_hq) >= 0.99)
	# attenuates with distance (§8): find a block police holds less strongly
	var far := -1
	for b in city["blocks"]:
		if b["id"] != pol_hq and F.control(st, "police", b["id"]) < F.control(st, "police", pol_hq):
			far = b["id"]
			break
	TOP.call("police control attenuates with distance", far >= 0 and F.control(st, "police", far) < F.control(st, "police", pol_hq))
	# contested baseline: the tight gang cluster (95/105/106) is 3-way contested
	TOP.call("overlapping gang influence is contested pre-resolution", F.contested(st, gang_hq))

	# ========================================================================
	# DRIVER 1: NEIGHBOURHOOD REPUTATION (§12.3)
	# ========================================================================
	# a police-held, non-HQ block
	var rep_good := -1
	for b in city["blocks"]:
		if b["id"] != pol_hq and F.control(st, "police", b["id"]) >= 0.5:
			rep_good = b["id"]
			break
	TOP.call("a police-held block exists for reputation test", rep_good >= 0)
	if rep_good >= 0:
		var base = F.create(Topo.create(12345), {"seed": 12345})
		F.advance_ticks(base, 20)
		var baseline = F.control(base, "police", rep_good)
		F.set_reputation(st, "police", rep_good, 1.0)
		F.advance_ticks(st, 20)
		TOP.call("positive reputation grows a faction's control", F.control(st, "police", rep_good) > baseline)
		var rep_bad := -1
		for b in city["blocks"]:
			if b["id"] != pol_hq and F.control(st, "police", b["id"]) >= 0.5:
				rep_bad = b["id"]
				break
		var base2 = F.create(Topo.create(12345), {"seed": 12345})
		F.advance_ticks(base2, 20)
		var baseline2 = F.control(base2, "police", rep_bad)
		F.set_reputation(st, "police", rep_bad, -1.0)
		F.advance_ticks(st, 20)
		TOP.call("negative reputation erodes a faction's control", F.control(st, "police", rep_bad) < baseline2)
		TOP.call("standing is clamped to [-1,1]", F.standing(st, "police", rep_good) <= 1.0 and F.standing(st, "police", rep_good) >= -1.0)

	# ========================================================================
	# DRIVER 2: PUBLIC ORDER / CRIME PRESSURE (§8, §12.3)
	# ========================================================================
	var crime_st = C.create(city, npc_state)
	C.register(crime_st, {"kind": "gunfire", "block_id": pol_hq, "severity": 3, "evidence": {"discovery": true}})
	C.register(crime_st, {"kind": "theft", "block_id": pol_hq, "severity": 2, "evidence": {"discovery": true}})
	var with_crime = F.create(city, npc_state, null, crime_st)
	var without = F.create(city, npc_state, null, null)
	TOP.call("crime_pressure reads unresolved severity on a block", F.crime_pressure(with_crime, pol_hq) >= 3.0)
	F.advance_ticks(with_crime, 20)
	F.advance_ticks(without, 20)
	TOP.call("crime pressure erodes official (police) control",
		F.control(with_crime, "police", pol_hq) < F.control(without, "police", pol_hq))

	# ========================================================================
	# DRIVER 3: FACTION MORALE (§4.3)
	# ========================================================================
	# awareness layer: 4 police NPCs stationed on their HQ, then rout morale
	var police_state = {"seed": 12345, "npcs": [], "ephemerals": []}
	for i in range(4):
		police_state["npcs"].append({"id": 100 + i, "faction": "police", "block_id": pol_hq, "alive": true})
	var ast = A.create(city, police_state)
	A.form_groups(ast)
	ast["groups"]["police_" + str(pol_hq)]["effective"] = 0   # rout morale
	var moral_st = F.create(city, npc_state, ast)
	var plain_st = F.create(city, npc_state, null, null)
	F.advance_ticks(moral_st, 25)
	F.advance_ticks(plain_st, 25)
	TOP.call("demoralised faction loses its HQ to morale decay",
		F.control(moral_st, "police", pol_hq) < F.control(plain_st, "police", pol_hq))
	# morale_factor mapping (§4.3: collapses near/below 50% force)
	ast["groups"]["police_" + str(pol_hq)]["effective"] = ast["groups"]["police_" + str(pol_hq)]["original"]
	var steady = A.morale_state(ast, "police_" + str(pol_hq))
	ast["groups"]["police_" + str(pol_hq)]["effective"] = 0
	var rout = A.morale_state(ast, "police_" + str(pol_hq))
	TOP.call("morale_state maps rout below steady", rout != steady and (rout == "rout" or rout == "collapsing"))

	# ========================================================================
	# DRIVER 4: PLAYER INTERFERENCE (§12.3)
	# ========================================================================
	var if_blk = gang_hq
	var before = F.control(st, "gang_0", if_blk)
	F.interfere(st, "gang_0", if_blk, -0.5, "player purged gang leaders")
	TOP.call("player interference directly shifts a block's control", F.control(st, "gang_0", if_blk) < before)
	TOP.call("interference is recorded in faction memory", st["memory"]["gang_0"]["player_events"].size() >= 1)
	var ev = st["memory"]["gang_0"]["player_events"][-1]
	TOP.call("player-interference memory carries block + reason", ev.get("block") == if_blk and str(ev.get("reason")).begins_with("player"))
	TOP.call("interference is clamped to [0,1.2]", F.control(st, "gang_0", if_blk) >= 0.0 and F.control(st, "gang_0", if_blk) <= 1.2)

	# ========================================================================
	# EXPANSION: a strongfaction fills a cleared neighbour ground (§12.3)
	# ========================================================================
	var exp_st = F.create(city, npc_state)
	# police HQ is a stronghold; clear its weakest neighbour to make an empty target
	var src = pol_hq
	var best_nb := -1
	var best_c := 2.0
	for nb in Topo.hub_neighbors(city, src):
		var c = F.control(exp_st, "police", nb)
		if c < best_c:
			best_c = c
			best_nb = nb
	F.interfere(exp_st, "police", best_nb, -10.0, "clear")   # zero police presence there
	var got = F.control(exp_st, "police", best_nb)
	F.advance_ticks(exp_st, 15)
	TOP.call("faction expands into a cleared neighbouring block", F.control(exp_st, "police", best_nb) > got)
	TOP.call("expansion moves control toward the empty neighbour", F.control(exp_st, "police", best_nb) > 0.0)

	# ========================================================================
	# RETREAT: thin presence evaporates (§12.3)
	# ========================================================================
	var ret_st = F.create(city, npc_state)
	# find a block where corp baseline is already thin, nudge it under RETREAT
	var ret_blk := -1
	for b in city["blocks"]:
		if F.control(ret_st, "corp", b["id"]) < 0.03:
			ret_blk = b["id"]
			break
	TOP.call("a block with a thin corp presence exists", ret_blk >= 0)
	if ret_blk >= 0:
		F.interfere(ret_st, "corp", ret_blk, 0.05)   # total ~0.05 < RETREAT(0.12)
		var ret_before = F.control(ret_st, "corp", ret_blk)
		F.advance_ticks(ret_st, 20)
		TOP.call("thin faction presence retreats toward zero",
			F.control(ret_st, "corp", ret_blk) < ret_before and F.control(ret_st, "corp", ret_blk) < 0.03)

	# ========================================================================
	# CONTEST RESOLUTION + HOME-FIELD (§12.3): clustered gangs -> one winner
	# ========================================================================
	var contest_st = F.create(city, npc_state)
	var home_gang = ""
	for b in city["blocks"]:
		if b["id"] == gang_hq:
			home_gang = str(b.get("hq", ""))
			break
	F.advance_ticks(contest_st, 21)   # 7 contest rounds (CONTEST_RATE=3)
	TOP.call("home-field faction wins the contested cluster", F.controller(contest_st, gang_hq) == home_gang)
	var others_held := 0
	for f in ["gang_0", "gang_1", "gang_2"]:
		if f != home_gang and F.control(contest_st, f, gang_hq) >= F.CONTEST:
			others_held += 1
	TOP.call("losing challengers expelled below contest threshold", others_held == 0)

	# ========================================================================
	# ASSET CAPTURE + PRESTIGE (§12.3)
	# ========================================================================
	var asset_st = F.create(city, npc_state)
	F.advance_ticks(asset_st, 9)
	TOP.call("controller metadata populated after ticks", asset_st["held"].has(pol_hq))
	TOP.call("asset capture records the controller on an HQ block", asset_st["assets"].get(pol_hq, {}).get("controller") == "police")
	TOP.call("prestige counts held blocks (police >= 1)", F.prestige(asset_st, "police") >= 1)
	TOP.call("prestige equals held-block count", asset_st["prestige"]["police"] == F.faction_blocks(asset_st, "police").size())
	var total_held = 0
	var nonnull = 0
	for b in city["blocks"]:
		if F.controller(asset_st, b["id"]) != null:
			total_held += 1
	for bid in asset_st["held"].keys():
		if asset_st["held"][bid] != null:
			nonnull += 1
	TOP.call("every held block has a controller", total_held == nonnull)

	# ========================================================================
	# INTEGRITY: no crash on empty layers / unknown block
	# ========================================================================
	var tiny = F.create(city, {"seed": 12345, "npcs": [], "ephemerals": []})
	F.advance_ticks(tiny, 5)
	TOP.call("advance_ticks on empty npc state does not crash", tiny["ticks"] == 5)
	# baseline influence means factions hold their own territory even with no NPCs
	TOP.call("prestige counts baseline territory in an empty-npc world", tiny["prestige"].get("police", 0) >= 1)
	# every controller across the map is either null or a real faction id
	var ok := true
	for b in city["blocks"]:
		var c = F.controller(tiny, b["id"])
		if c != null and not tiny["factions"].has(c):
			ok = false
	TOP.call("controller is always a real faction or null", ok)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
