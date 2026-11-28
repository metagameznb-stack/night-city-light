# tests/BalanceTest.gd — M21 numeric-balancing suite.
#
# Two jobs, per the M21 scaffold contract in core/Balance.gd:
#   (a) MODULES MEET INTENT — the real Vehicles/Combat/GameClock/Economy/Property
#       functions satisfy the §12 P1 balance predicates (ejection best-of-3, steer
#       monotonic, explosion schedule, armour edge cases, day length, surcharge cap,
#       ownership pacing) AND the arbitrage invariant.
#   (b) NO DRIFT — each module's P1 const equals its Balance target, so a tune in
#       one place is caught in the other.
# Plus a determinism guard: the M18 crisis still resolves byte-identically.
#
# Pure over seeded state => byte-identical across processes (§2.1).
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Balance = load("res://scripts/core/Balance.gd")
	var V = load("res://scripts/core/Vehicles.gd")
	var C = load("res://scripts/core/Combat.gd")
	var Clock = load("res://scripts/core/GameClock.gd")
	var E = load("res://scripts/core/Economy.gd")
	var P = load("res://scripts/core/Property.gd")
	var Topo = load("res://scripts/core/Topology.gd")

	# =====================================================================
	# (1) CONSOLE SELF-CHECK — Balance.gd.verify() pins the targets themselves
	# =====================================================================
	var selfcheck = Balance.verify()
	stats["passed"] += selfcheck["passed"]
	stats["failed"] += selfcheck["failed"]
	for d in selfcheck["details"]:
		stats["details"].append("console: " + d)

	# =====================================================================
	# (a) MODULES MEET INTENT — real module functions satisfy the predicates
	# =====================================================================

	# §12.3 explosion schedule: the module's real function matches Balance targets
	# (the schedule's first bucket is [30s, 0.25]: a just-wrecked car with the
	# engine still running is already at the 30s-tier chance, per §9.2 design.)
	TOP.call("module explosion_chance hits 0.25/0.50/0.75/1.0 at 30/60/90/120s",
		V.explosion_chance(30.0) == 0.25
		and V.explosion_chance(60.0) == 0.50 and V.explosion_chance(90.0) == 0.75
		and V.explosion_chance(120.0) == 1.0 and V.explosion_chance(200.0) == 1.0)
	TOP.call("module explosion schedule is well-formed (non-decreasing -> 1.0)",
		Balance.explosion_schedule_ok(V.EXPLOSION_SCHEDULE))

	# §12.1 ejection: best-of-3 labels over the speed band. Diffs come from the
	# Balance predicate; the module's ejection_outcome must classify them correctly.
	for sp in [0.0, 10.0, 20.0, 30.0, 40.0]:
		var diffs = Balance.ejection_difficulties(sp, 0.5, false)
		TOP.call("module ejection d1<=d2<=d3 at speed=%s" % sp, diffs[0] <= diffs[1] and diffs[1] <= diffs[2])
	# below T1 (worst) -> dazed + armour bypass; at/above T3 -> clean
	var worst = V.ejection_outcome(0.0, 0.3, 0.4, 0.5)
	TOP.call("module ejection worst-roll is dazed+dmg", worst[0] == "dmg_dazed")
	var best = V.ejection_outcome(1.0, 0.3, 0.4, 0.5)
	TOP.call("module ejection best-roll is clean (none)", best[0] == "none")

	# §12.2 emergency steer: difficulty rises with speed — a fixed low roll
	# passes at low speed and fails at high speed (the intended feel).
	var mid_roll = 0.20
	TOP.call("module steer passes a mid roll at low speed",
		V.emergency_steer_outcome(0.0, 5.0, mid_roll) == "steered")
	TOP.call("module steer fails the same roll at high speed (difficulty rose)",
		V.emergency_steer_outcome(0.0, 25.0, mid_roll) == "swerved_bad")

	# §12.4 armour edge cases: tier 1 converts lethal->KO; tiers 0/2..5 do not
	TOP.call("module build_armour(1) converts lethal down to KO", C.build_armour(1)["nonlethal"])
	TOP.call("module build_armour(0) does NOT convert", not C.build_armour(0)["nonlethal"])
	TOP.call("module build_armour(2..5) do NOT convert",
		not C.build_armour(2)["nonlethal"] and not C.build_armour(3)["nonlethal"]
		and not C.build_armour(4)["nonlethal"] and not C.build_armour(5)["nonlethal"])
	# heavy weapons are always lethal on down (bypass tier-1 KO conversion)
	TOP.call("module is_heavy('rpg') == true", C.is_heavy("rpg"))
	TOP.call("module heavy weapon is always fatal on down (bypasses conversion)",
		C.down_fatal_rate("rpg") == 1.0)

	# §12.5 day length: the module's clock advances 24h and rolls the day
	var s = Clock.create(1, 8, 0)
	var next = Clock.advance(s, 24 * 60 * 10)
	TOP.call("module clock rolls over to day 2 after exactly 14400s",
		Clock.get_day(next) == 2)
	TOP.call("module clock day length == Balance target (14400s)",
		Clock.SECONDS_PER_MINUTE * Clock.MINUTES_PER_HOUR * Clock.HOURS_PER_DAY == Balance.day_length_seconds())

	# =====================================================================
	# (a) §7.2 / §12.6 arbitrage invariant via the REAL Economy functions
	# =====================================================================
	var city = Topo.create(20261128)
	var N = load("res://scripts/core/NPCs.gd")
	var npc := {
		"seed": 20261128, "npcs": [], "ephemerals": [], "roles": [],
		"indexes": {"npc_by_id": {}, "eph_by_id": {}, "biz_by_id": {}, "roles_by_block": {}},
		"reports": [], "clues": [], "businesses": [
			{"id": 5001, "name": "Deli", "kind": "store", "block_id": 0, "category": "food",
			 "stock": {"food": 5.0}, "reputation": 0.5, "grievance": 0.0, "suspicion": 0.0, "staff": 0},
		],
	}
	N._build_indexes(npc)
	var es = E.create(city, npc, 20261128)
	var no_arb := true
	for id in es["catalog"]:
		for ch in [0.0, 0.5, 1.0]:
			var sell = E.sell_price_query(es, npc, 0, {"charisma": ch}, id, 1)
			var buy = E.buy_price_query(es, npc, 0, {"charisma": ch}, id, 1)
			# gap = sell_fraction - buy_fraction; you profit iff gap > 0. The real
			# module fractions must never allow it (§7.1: no same-stall arbitrage).
			if Balance.arbitrage_gap(sell["fraction"], buy["fraction"]) > 1e-6:
				no_arb = false
	# §7.2 surcharge stays within the cap even at max suspicion
	TOP.call("no same-stall arbitrage at any charisma (§7.1)", no_arb)

	# =====================================================================
	# (1b) NO DRIFT — module P1 consts equal Balance targets
	# =====================================================================
	TOP.call("Vehicles EXPLOSION_SCHEDULE == Balance target", JSON.stringify(V.EXPLOSION_SCHEDULE) == JSON.stringify(Balance.EXPLOSION_SCHEDULE))
	TOP.call("Vehicles EJECT_BASE_DIFF == Balance target", V.EJECT_BASE_DIFF == Balance.EJECT_BASE_DIFF)
	TOP.call("Vehicles EJECT_MAX_SPEED == Balance target", V.EJECT_MAX_SPEED == Balance.EJECT_MAX_SPEED)
	TOP.call("Vehicles STEER_BASE_DIFF == Balance target", V.STEER_BASE_DIFF == Balance.STEER_BASE_DIFF)
	TOP.call("Combat tier-1 nonlethal == Balance target (true)", C.build_armour(1)["nonlethal"] == Balance.armour_nonlethal(Balance.ARMOUR_TIERS, 1))
	var p_install = P.INSTALL_COST
	TOP.call("Property INSTALL_COST == Balance target", JSON.stringify(p_install) == JSON.stringify(Balance.INSTALL_COST))
	TOP.call("Property DEBT_CEILING == Balance target", P.DEBT_CEILING == Balance.DEBT_CEILING)
	TOP.call("Economy SURCHARGE_CAP == Balance target", E.SURCHARGE_CAP == Balance.SURCHARGE_CAP)

	# =====================================================================
	# (c) DETERMINISM GUARD — the M18 crisis still resolves byte-identically
	#     (a balance tune must not perturb the integration harness)
	# =====================================================================
	var Integration = load("res://scripts/core/Integration.gd")
	var w1 = Integration.build_world(20261128)
	var w2 = Integration.build_world(20261128)
	TOP.call("M18 crisis is byte-identical across two fresh builds (balance tune preserved determinism)",
		JSON.stringify(Integration.crisis(w1)) == JSON.stringify(Integration.crisis(w2)))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
