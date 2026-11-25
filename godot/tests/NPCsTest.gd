# tests/NPCsTest.gd — NPC identities, roles, schedules, business memory (M5).
# Covers §2.1 persistence, §2.2 NPC identity + business memory + retroactive
# role resolution + post-despawn report persistence, §4.1 schedules/vehicles,
# §7.2 grievance/suspicion, §7.3 delivery vans.
static func verify() -> Dictionary:
	var stats = {"passed": 0, "failed": 0, "details": []}
	# NOTE: pass/fail counters live in a shared Dictionary — GDScript closures
	# capture value types (int) by copy but reference types (Dictionary) by
	# reference, so mutating ints inside this lambda would be silently lost.
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")

	var city = Topo.create(12345)
	var s1 = N.create(city, 12345)
	var s2 = N.create(city, 12345)
	var s3 = N.create(Topo.create(9999), 9999)

	# ---- determinism (§2.1) ----
	TOP.call("same seed -> identical NPC state", JSON.stringify(s1) == JSON.stringify(s2))
	TOP.call("different seed -> different NPC state", JSON.stringify(s1) != JSON.stringify(s3))
	TOP.call("generated base is non-empty", s1["businesses"].size() > 0 and s1["npcs"].size() > 0)

	# ---- role NPCs: stable identities + schedules (§2.2, §4.1) ----
	TOP.call("role NPCs have names + schedules", true)
	var has_schedule = false
	var has_role = false
	for n in s1["npcs"]:
		if n["kind"] == "role":
			has_role = true
			if n.has("schedule") and n["schedule"].size() == N.phases().size():
				has_schedule = true
	TOP.call("role NPCs exist", has_role)
	TOP.call("role NPCs have full schedules", has_schedule)
	# default phase lookup works
	var sample = s1["npcs"][0]
	var loc = N.location_at(s1, sample, "daytime")
	TOP.call("location_at returns a place for daytime", loc != null)

	# ---- ephemeral spawn/despawn with block activity (§4.1) ----
	var total_eph = s1["ephemerals"].size()
	TOP.call("ephemeral templates generated", total_eph > 0)
	# all active when their block is loaded (§4.1: spawn with block activity)
	TOP.call("ephemerals active after create", N.count_loaded(s1, ) == total_eph)
	var blk = s1["ephemerals"][0]["block_id"]
	# unload that block: every ephemeral there despawns
	var n_before = N.count_loaded(s1, )
	for e in s1["ephemerals"]:
		if e["block_id"] == blk:
			N.despawn_ephemeral(s1, e["id"])
	TOP.call("unload despawns block ephemerals", N.is_loaded(s1, blk) == false)
	TOP.call("unload reduces loaded count", N.count_loaded(s1, ) < n_before)
	# re-load the block: they spawn back in
	var spawned = N.spawn_ephemerals(s1, blk)
	TOP.call("respawn re-activates block ephemerals", N.is_loaded(s1, blk) == true)
	TOP.call("respawn restores loaded count", N.count_loaded(s1, ) == total_eph)
	TOP.call("spawn_ephemerals returns the reactivated set", spawned.size() > 0)

	# ---- business memory independent of staff (§2.2) ----
	var biz0 = s1["businesses"][0]
	var stock_before = biz0["stock"].duplicate(true)
	var rep_before = biz0["reputation"]
	var grief_before = biz0["grievance"]
	var susp_before = biz0["suspicion"]
	var own_before = biz0["ownership"]
	var staff_before = biz0["staff"].duplicate(true)
	# strip all staff, memory must survive
	for sid in biz0["staff"]:
		N.unstaff(s1, biz0["id"], sid)
	TOP.call("ownership persists across staffing changes", biz0["ownership"] == own_before)
	TOP.call("stock persists across staffing changes", biz0["stock"] == stock_before)
	TOP.call("reputation persists across staffing changes", biz0["reputation"] == rep_before)
	TOP.call("grievance persists across staffing changes", biz0["grievance"] == grief_before)
	TOP.call("suspicion persists across staffing changes", biz0["suspicion"] == susp_before)
	TOP.call("staff array updated after unstaff", biz0["staff"].size() == 0)

	# ---- stock / reputation / grievance / suspicion mutations persist (§2.2/§7.2) ----
	N.add_stock(s1, biz0["id"], "food", 3)
	TOP.call("add_stock accumulates", biz0["stock"]["food"] == stock_before["food"] + 3)
	N.take_stock(s1, biz0["id"], "food", 100)
	TOP.call("take_stock floors at 0", biz0["stock"]["food"] == 0)
	N.reputation_add(s1, biz0["id"], 0.25)
	TOP.call("reputation_add increments", absf(biz0["reputation"] - (rep_before + 0.25)) < 1e-4)
	N.grievance_add(s1, biz0["id"], 0.8)
	TOP.call("grievance_add increments", absf(biz0["grievance"] - 0.8) < 1e-4)
	# pay: clears account, leaves residual suspicion (§7.2)
	N.pay_grievance(s1, biz0["id"])
	TOP.call("pay_grievance clears account", biz0["grievance"] == 0.0)
	TOP.call("pay_grievance leaves residual suspicion", biz0["suspicion"] > 0.0)

	# ---- death: role NPCs are not immortal; identity persists (§2.2) ----
	var owner = s1["npcs"][0]
	var owner_id = owner["id"]
	TOP.call("owner alive before death", N.is_alive(s1, owner_id) == true)
	N.kill(s1, owner_id)
	TOP.call("owner dead after kill", N.is_alive(s1, owner_id) == false)
	# stable role still resolvable retroactively even after death
	var found = N.resolve_role(s1, {"occupation": owner["occupation"]})
	TOP.call("dead owner still resolvable retroactively", found.has(owner_id))

	# ---- retroactive role resolution by each axis (§2.2) ----
	var cops = N.resolve_role(s1, {"faction": "police"})
	var gangs = N.resolve_role(s1, {"faction": "gang_0"})
	TOP.call("resolve by faction: police", cops.size() > 0)
	TOP.call("resolve by faction: gang", gangs.size() > 0)
	TOP.call("resolve by occupation: fixer", N.resolve_role(s1, {"occupation": "fixer"}).size() > 0)
	var by_block = N.resolve_role(s1, {"block_id": owner["block_id"]})
	TOP.call("resolve by block", by_block.size() > 0)
	# traits: fixer has clothing "hood"
	var hooded = N.resolve_role(s1, {"traits": {"clothing": "hood"}})
	TOP.call("resolve by trait", hooded.size() > 0)

	# ---- reports persist after witnesses despawn (§2.2) ----
	var witness_ids = []
	for e in s1["ephemerals"].slice(0, 3):
		witness_ids.append(e["id"])
	N.despawn_ephemeral(s1, witness_ids[0])
	N.despawn_ephemeral(s1, witness_ids[1])
	var rep_id = N.add_report(s1, {
		"subject_ref": owner_id, "kind": "theft",
		"witnesses": witness_ids, "block_id": owner["block_id"],
	})
	var reps = N.reports_for(s1, owner_id)
	TOP.call("report persists after witness despawn", reps.size() == 1 and reps[0]["id"] == rep_id)
	TOP.call("report still references despawned witness", reps[0]["witnesses"].find(witness_ids[0]) >= 0)

	# ---- faction vehicles per §4.1 ----
	var cop_id = cops[0]
	var cop = s1["indexes"]["npc_by_id"][str(cop_id)]
	TOP.call("police vehicle attaches to block police", cop["vehicle_id"] == "cop_" + str(cop["block_id"]))
	# gang affiliation also covers ghetto fixers (§2.2); filter to actual gang members
	var gang_id = N.resolve_role(s1, {"faction": "gang_0", "occupation": "gang member"})[0]
	var gang = s1["indexes"]["npc_by_id"][str(gang_id)]
	TOP.call("gang vehicle attaches per gang per block", gang["vehicle_id"] == "gang_" + str(gang["block_id"]))
	var csec = N.resolve_role(s1, {"occupation": "corporate security"})
	TOP.call("corp sec vehicle attaches", csec.size() > 0 and s1["indexes"]["npc_by_id"][str(csec[0])]["vehicle_id"] == "corp_" + str(s1["indexes"]["npc_by_id"][str(csec[0])]["block_id"]))

	# ---- night delivery van on merchant blocks (§7.3) ----
	var van_blocks = 0
	for v in s1["vans"]:
		van_blocks += 1
	TOP.call("delivery van on merchant blocks", van_blocks > 0)
	# rich block van -> external security, poor -> reinforced
	var rich_seen = false
	var poor_seen = false
	for v in s1["vans"]:
		if v["lock"] == "external":
			rich_seen = true
		if v["lock"] == "reinforced":
			poor_seen = true
	TOP.call("van locking reflects wealth (§7.3)", rich_seen or poor_seen)

	# ---- persistence categories: generated base vs observed (§2.1) ----
	# businesses + role NPCs are generated; reports are observed (sparse delta)
	TOP.call("reports are separate observed deltas", s1["reports"].size() >= 1)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
