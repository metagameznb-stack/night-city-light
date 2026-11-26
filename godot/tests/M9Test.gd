# tests/M9Test.gd — skills, search, stealth, locks, carry (M9). Covers §6
# (skills, search, locks & hacking, stealth, carry), §5.2 (carry formula) and the
# universal-resolver determinism contract (§2.1). New subsystem, so this suite is
# self-contained: it builds its own npc_state on top of Topo/NPCs like the others.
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
	var S = load("res://scripts/core/Skills.gd")
	var Inv = load("res://scripts/core/Inventory.gd")
	var Search = load("res://scripts/core/Search.gd")
	var Locks = load("res://scripts/core/Locks.gd")
	var Stealth = load("res://scripts/core/Stealth.gd")

	var city = Topo.create(12345)
	var s5 = N.create(city, 12345)
	var npc_state = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var ss = S.create(city, npc_state)

	# ========================================================================
	# SKILLS: determinity + talent attachment (§2.1, §6)
	# ========================================================================
	var ss2 = S.create(Topo.create(12345), npc_state)
	TOP.call("skills layer deterministic (same seed)", JSON.stringify(ss) == JSON.stringify(ss2))
	var ss3 = S.create(Topo.create(999), {"seed": 999, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]})
	TOP.call("skills seed-sensitive (diff seed -> diff profiles)", JSON.stringify(ss) != JSON.stringify(ss3))
	TOP.call("skills sub-seed is derive(master,'skills')", ss["seed"] == S._derive(12345, "skills"))
	var fully := true
	for n in s5["npcs"]:
		if not n.has("talents"):
			fully = false
	TOP.call("every npc carries a talents dict", fully)

	# faction anchors: cops alert+searching, gangs street-smart, fixers smoother
	var has_cop := false
	var has_gang := false
	var has_fixer := false
	var cop_search = 0.0
	var cop_street = 1.0
	var gang_street = 1.0
	var gang_search = 0.0
	var fixer_street = 1.0
	for n in s5["npcs"]:
		var role = n.get("role", n.get("occupation"))
		var t = n["talents"]
		if role == "police officer":
			has_cop = true
			cop_search = maxf(cop_search, float(t.get("search", 0.5)))
			cop_street = minf(cop_street, float(t.get("streetwise", 0.5)))
		if role == "gang member":
			has_gang = true
			gang_street = maxf(gang_street, float(t.get("streetwise", 0.5)))
			gang_search = maxf(gang_search, float(t.get("search", 0.5)))
		if role == "fixer":
			has_fixer = true
			fixer_street = maxf(fixer_street, float(t.get("streetwise", 0.5)))
	TOP.call("police present to check defaults", has_cop)
	TOP.call("gang present to check defaults", has_gang)
	TOP.call("police are alert/searching, not street-smart", cop_search > 0.5 and cop_street < 0.5)
	TOP.call("gangs are street-smart", gang_street > 0.6)
	TOP.call("fixers are street-smart when present", (not has_fixer) or fixer_street > 0.7)
	# player_talents fills the vocabulary, neutral 0.5 default, overrides win
	var p = S.player_talents({"search": 0.9})
	TOP.call("player_talents defaults to 0.5 and applies overrides", p["stealth"] == 0.5 and p["search"] == 0.9)

	# player-entity integration into create() (§2.2): flat overrides -> full profile
	var npc_p = {"seed": 12345, "npcs": s5["npcs"], "ephemerals": s5["ephemerals"]}
	var ssp = S.create(Topo.create(12345), npc_p, {"search": 0.9, "stealth": 0.3})
	TOP.call("create(player) attaches a talent profile", ssp["player"]["talents"]["search"] == 0.9 and ssp["player"]["talents"]["stealth"] == 0.3)
	TOP.call("player profile fills the whole vocabulary (0.5 default)", ssp["player"]["talents"]["hacking"] == 0.5)
	TOP.call("create() without player leaves no player entity (unchanged)",
		S.create(Topo.create(12345), {"seed": 12345, "npcs": [], "ephemerals": []})["player"] == null)
	var full = S.create(Topo.create(12345), npc_p, {"id": "p1", "talents": {"search": 0.75}})
	TOP.call("create() accepts a full player entity dict as-is", full["player"]["id"] == "p1" and full["player"]["talents"]["search"] == 0.75)

	# ========================================================================
	# RESOLVER: deterministic + directional + ranks (§2.1, §6)
	# ========================================================================
	# same inputs -> same result (reproducible across processes)
	var a1 = S.resolve(ss["seed"], p, "search", 0.2, "c1", "find")
	var a2 = S.resolve(ss["seed"], p, "search", 0.2, "c1", "find")
	TOP.call("resolve is deterministic (same inputs -> same outcome)", JSON.stringify(a1) == JSON.stringify(a2))
	# higher skill -> more wins at fixed difficulty (directional, over many seeds)
	var hi := 0
	var lo := 0
	for i in 4000:
		var seed = 700000 + i
		if S.resolve(seed, S.player_talents({"search": 0.9}), "search", 0.2, "x", "f")["success"]:
			hi += 1
		if S.resolve(seed, S.player_talents({"search": 0.4}), "search", 0.2, "y", "f")["success"]:
			lo += 1
	TOP.call("skill 0.9 wins far more than 0.4 at difficulty 0.2", hi > 2500 and lo < 1500)
	TOP.call("skill 0.9 win rate is realistic (0.55..0.85)", float(hi) / 4000.0 > 0.55 and float(hi) / 4000.0 < 0.85)
	# ranks: a hopeless check is (almost) always critical_fail; a near-perfect one
	# never critical-fails. (score 0 -> gap = -roll; crit_fail iff roll > 0.3 ~ 70%)
	var crit_fail_bad := 0
	var bad_ok := 0
	for i in 2000:
		var seed = 800000 + i
		var r_bad = S.resolve(seed, S.player_talents({"stealth": 0.01}), "stealth", 0.9, "z", "d")
		var r_good = S.resolve(seed, S.player_talents({"stealth": 0.99}), "stealth", 0.0, "z", "d")
		if r_bad["rank"] == "critical_fail":
			crit_fail_bad += 1
		if r_good["rank"] == "critical_fail":
			bad_ok += 1
	TOP.call("hopeless check (skill 0.01 vs diff 0.9) is mostly critical_fail", crit_fail_bad > 1200)
	TOP.call("near-perfect check never critical-fails", bad_ok == 0)

	# ========================================================================
	# INVENTORY: carry & overcapacity (§5.2, §6)
	# ========================================================================
	var t25 = S.player_talents({"strength": 0.5})
	TOP.call("max_carry = (15 + 2*5) * cyberware 1.2 = 30", Inv.max_carry(t25) == 30.0)
	TOP.call("max_carry without cyberware + overload rig = 35", Inv.max_carry(t25, 0.0, 10.0) == 35.0)
	TOP.call("strength 1.0 -> 10pt -> 35kg * 1.2 = 42kg", Inv.max_carry(S.player_talents({"strength": 1.0})) == 42.0)
	# speed penalty: at/under -> 1.0, 10% over -> 0.9, 100% over -> 0.0 (immobile)
	TOP.call("no penalty at/under cap", Inv.speed_multiplier(20, 30) == 1.0)
	TOP.call("10% overweight -> 10% slower (0.9)", absf(Inv.speed_multiplier(33, 30) - 0.9) < 1e-6)
	TOP.call("100% overweight -> immobile (0.0)", Inv.speed_multiplier(60, 30) == 0.0)
	TOP.call("load_weight sums item weights", Inv.load_weight([{"weight": 0.5}, {"weight": 1.25}, {"weight": 0}]) == 1.75)

	# ========================================================================
	# SEARCH: access gate, 0-1 loot, time, witness awareness (§6)
	# Access/search use guaranteed score=1.0 so exact outcomes are deterministic.
	# ========================================================================
	var expert = S.player_talents({"search": 1.0, "stealth": 1.0})
	var rich = S.player_talents({"search": 0.9, "stealth": 1.0})
	var poor = S.player_talents({"search": 0.2, "stealth": 0.0})
	var c1 = {"id": "cabinet_5_0", "accessed": false, "clutter": 0.0, "lock": Locks.mech(0.0), "items": []}
	Search.seed_room(c1, 0.8, ss["seed"])
	# access precedes search (§6)
	var pre = Search.search(ss, c1, expert)
	TOP.call("cannot search before access", pre["success"] == false and pre["error"] == "not_accessed")
	# open it (lockpicking 1.0 vs security 0.0 -> score 1.0 -> guaranteed), then searchable
	Locks.open(ss, c1, S.player_talents({"lockpicking": 1.0}), "picker")
	TOP.call("searchable after access", Locks.is_accessible(c1))
	var sr = Search.search(ss, c1, expert)
	TOP.call("guaranteed search reveals loot", sr["success"] == true)
	TOP.call("search reveals 0-1 items", sr["items"].size() <= 1)
	TOP.call("search time is base - 10ms/level (talent 1.0 -> 2.0s)", absf(sr["time"] - 2.0) < 1e-6)
	var again = Search.search(ss, c1, expert)
	TOP.call("second search yields nothing (already searched)", again["success"] == false and again["error"] == "already_searched")
	# time is roll-independent: talent 0.9 -> 2.1s whether or not the check passes
	var c_time = {"id": "time_1", "accessed": true, "clutter": 0.2, "lock": null, "items": []}
	Search.seed_room(c_time, 0.8, ss["seed"])
	var tr = Search.search(ss, c_time, rich)
	TOP.call("search time is base - 10ms/level (talent 0.9 -> 2.1s)", absf(tr["time"] - 2.1) < 1e-6)

	# higher search skill reveals more (directional over many rooms)
	var hi_find := 0
	var lo_find := 0
	for i in 600:
		var cc = {"id": "s_%d" % i, "accessed": true, "clutter": 0.2, "lock": null, "items": []}
		Search.seed_room(cc, 0.7, ss["seed"])
		if Search.search(ss, cc, rich)["success"]:
			hi_find += 1
		var cc2 = {"id": "s2_%d" % i, "accessed": true, "clutter": 0.2, "lock": null, "items": []}
		Search.seed_room(cc2, 0.7, ss["seed"])
		if Search.search(ss, cc2, poor)["success"]:
			lo_find += 1
	TOP.call("high search talent reveals more than low", hi_find > lo_find + 100)

	# witness awareness: fresh containers; high stealth suppresses better than none
	var wit_ids := []
	for i in 20:
		wit_ids.append("w%d" % i)
	var c_high = {"id": "wh_1", "accessed": true, "clutter": 0.2, "lock": null, "items": []}
	Search.seed_room(c_high, 0.8, ss["seed"])
	var w_high = Search.search(ss, c_high, rich, wit_ids)["witnessed"].size()
	var c_low = {"id": "wl_1", "accessed": true, "clutter": 0.2, "lock": null, "items": []}
	Search.seed_room(c_low, 0.8, ss["seed"])
	var w_low = Search.search(ss, c_low, poor, wit_ids)["witnessed"].size()
	TOP.call("high stealth suppresses witness awareness better than none", w_high < w_low)

	# explicit witness time penalty: poor stealth (0.0) -> every witness notices
	var c_noise = {"id": "noise_1", "accessed": true, "clutter": 0.2, "lock": null, "items": []}
	Search.seed_room(c_noise, 0.8, ss["seed"])
	var wt = Search.search(ss, c_noise, poor, ["a", "b", "c"])
	# talent 0.2 -> level 20 -> base 2.8s; 3 noticed -> +30s = 32.8 (score 0 => certain)
	TOP.call("3 alerted witnesses add 30s (base 2.8 + 3*10)", absf(wt["time"] - 32.8) < 1e-6)

	# ========================================================================
	# APPRAISAL (§6): reveal gated by an Appraisal check; world facts fixed.
	# ========================================================================
	var appr_hi := 0
	var appr_lo := 0
	for i in 1000:
		var seed = 123000 + i
		if S.resolve(seed, S.player_talents({"appraisal": 0.9}), "appraisal", 0.45, "appr%d" % i, "appraise")["success"]:
			appr_hi += 1
		if S.resolve(seed, S.player_talents({"appraisal": 0.1}), "appraisal", 0.45, "appr%d" % i, "appraise")["success"]:
			appr_lo += 1
	TOP.call("higher appraisal skill reveals more (directional)", appr_hi > appr_lo + 300)
	var aa = Search.appraise({"seed": 123456}, S.player_talents({"appraisal": 0.9}), "cabinet_5_0")
	var ab = Search.appraise({"seed": 123456}, S.player_talents({"appraisal": 0.9}), "cabinet_5_0")
	TOP.call("appraise() is deterministic (same inputs -> same reveal)", JSON.stringify(aa) == JSON.stringify(ab))
	TOP.call("appraise() reveals trend + restricted/stolen + success",
		aa.has("trend") and aa.has("restricted_stolen") and aa.has("success"))
	# search(reveal_appraisal=true) appends an appraisal block on a successful find
	var appr_c = {"id":"appr_c1","accessed":true,"clutter":0.0,"lock":null,
		"items":[{"category":"tech","tier":3,"weight":1.0,"value":50}]}
	var sr_app = Search.search(ss, appr_c, expert, [], "search", 0.0, true)
	TOP.call("search(reveal_appraisal=true) appends an appraisal block on a find",
		sr_app["success"] and sr_app.get("appraisal", null) != null and sr_app["appraisal"].has("restricted_stolen"))
	# search() default (no reveal) is byte-for-byte unchanged: no appraisal key
	var sr_plain = Search.search(ss, c_time, rich)
	TOP.call("search() without reveal has no appraisal key", not sr_plain.has("appraisal"))

	# ========================================================================
	# LOCKS: mechanical/electronic, power loss, both-bolt, degrade (§6)
	# All single-bolt outcomes use score=1.0 (guaranteed open) or score=0 (fail).
	# ========================================================================
	# power-loss bypasses a fail-safe mechanical lock even with zero skill
	var pf = Locks.mech(0.5, false, 3, false) # powered=false (fail-safe)
	var pr = Locks.pick(ss, pf, S.player_talents({"lockpicking": 0.0}), "p")
	TOP.call("power unlock bypasses a fail-safe lock (method power_loss)", pr["opened"] and pr["method"] == "power_loss")
	# reinforced survives power loss; an unskilled pick still fails (score 0)
	var rf = Locks.mech(0.5, true, 3, false) # reinforced + powered=false
	var rr = Locks.pick(ss, rf, S.player_talents({"lockpicking": 0.0}), "p")
	TOP.call("reinforced lock ignores power loss and an unskilled pick", not rr["opened"])
	# skilled pick opens (lockpicking 1.0 vs security 0.0 -> score 1.0)
	var lk = Locks.mech(0.0)
	var op = Locks.pick(ss, lk, S.player_talents({"lockpicking": 1.0}), "p")
	TOP.call("skilled lockpick opens a mechanical lock", op["opened"] and op["method"] == "picked")
	# electronic needs a hack (skill 1.0 vs 0.0 -> open; unskilled -> score 0 -> fail)
	var hr = Locks.hack(ss, Locks.elec(0.0), S.player_talents({"hacking": 1.0}), "p")
	TOP.call("skilled hack opens an electronic lock", hr["opened"] and hr["method"] == "hack")
	var ner = Locks.hack(ss, Locks.elec(0.5), S.player_talents({"hacking": 0.0}), "p")
	TOP.call("unskilled hack fails an easy lock", not ner["opened"])
	# high-sec door: both bolts must open
	var door = {"id": "door_9", "accessed": false, "lock": Locks.both(0.0)}
	var dres = Locks.open(ss, door, S.player_talents({"lockpicking": 1.0, "hacking": 1.0}), "p")
	TOP.call("high-sec door opens only when both bolts open", dres["opened"] and door["accessed"])
	var dpartial = {"id": "door_10", "accessed": false, "lock": Locks.both(0.9)} # elec bolt score 0 -> stays shut
	var dpartial_res = Locks.open(ss, dpartial, S.player_talents({"lockpicking": 1.0}), "p") # no hacking
	TOP.call("high-sec door stays shut missing one bolt", not dpartial_res["opened"])
	# access gate: lock blocks search, opened lock allows it
	var gc = {"id": "locker_3", "accessed": false, "clutter": 0.0, "items": [], "lock": Locks.mech(0.0)}
	Search.seed_room(gc, 0.6, ss["seed"])
	TOP.call("search blocked until lock opened", Search.search(ss, gc, rich)["error"] == "not_accessed")
	Locks.open(ss, gc, S.player_talents({"lockpicking": 1.0}), "p")
	TOP.call("search succeeds after access", Search.search(ss, gc, expert)["success"])
	# tampering permanently degrades; durability only drops (unrepairable)
	var dl = Locks.mech(0.3, false, 3)
	var d1 = Locks.degrade(dl)
	TOP.call("degrade drops durability + security, not destroyed yet",
		d1["destroyed"] == false and dl["durability"] == 2 and dl["security"] < 0.3)
	# durability only ever drops -> unrepairable
	var d2 = Locks.degrade(dl)
	TOP.call("degrade never restores durability", dl["durability"] == 1)
	# at 0 durability -> destroyed
	dl = Locks.mech(0.3, false, 1)
	Locks.degrade(dl)
	Locks.degrade(dl)
	Locks.degrade(dl)
	TOP.call("degrade destroys a lock at 0 durability", dl["broken"] == true)

	# ========================================================================
	# STEALTH: detection reuses the resolver; overcapacity betrays you (§6)
	# ========================================================================
	var det_hi := 0
	var det_lo := 0
	for i in 2000:
		var seed = 950000 + i
		# actor stealth 1.0 vs difficulty 0.3 -> ~70% concealed; 0.0 -> score 0 -> 0%
		if S.resolve(seed, S.player_talents({"stealth": 1.0}), "stealth", 0.3, "hid%d" % i, "detect")["success"]:
			det_hi += 1
		if S.resolve(seed, S.player_talents({"stealth": 0.0}), "stealth", 0.3, "hid2%d" % i, "detect")["success"]:
			det_lo += 1
	TOP.call("high stealth stays concealed far more than none", det_hi > 1200 and det_lo < 300)
	# overcapacity lowers effective stealth (Inventory speed penalty -> stealth)
	TOP.call("overloaded searcher has lower effective stealth",
		Stealth.stealth_value(S.player_talents({"stealth": 0.9}), 60, 30) < 0.9)

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
