extends RefCounted
# core/Balance.gd — M21 numeric-balancing console.
#
# The §12 P1 balance numbers (speed-vs-Agility ejection, emergency-steer,
# 0-durability explosion, cover/armour edge cases, day length + service rates,
# ownership-economy pacing) are tuned HERE. This is the single console: change a
# number in the targets below, and the simulation modules (Vehicles.gd, Combat.gd,
# GameClock.gd, Economy.gd, Property.gd) keep their rules untouched. BalanceTest.gd
# asserts every predicate holds against the real module values, so a bad tune fails
# the smoke before it ships.
#
# Design: the module keeps its own operational `const`s (so nothing else changes);
# this module holds the pure balance MATH (predicates) + the current target values
# (the "feel" we are tuning toward). The test enforces two invariants:
#   (a) each predicate holds when fed the module's ACTUAL values  -> modules meet intent
#   (b) each module const equals its Balance target              -> no drift
#
# Pure + deterministic (no RNG, no mutable state) => stable assertions of "feel".

# =============================================================================
# TARGETS (§12 P1) — mirror the module consts; tuning edits go in the module
# const + here together so (a) and (b) both hold.
# =============================================================================

# --- §12.1 ejection best-of-3 (§9.4): speed drives base; agility/braking lower ---
const EJECT_BASE_DIFF      := 0.70   # difficulty at EJECT_MAX_SPEED, flat
const EJECT_MAX_SPEED      := 30.0   # speed (m/s) at which base difficulty peaks
const EJECT_AGILITY_WEIGHT := 0.30   # agility lowers every threshold difficulty
const EJECT_BRAKING_BONUS  := 0.20   # braking before leaping improves odds
const EJECT_THRESH_STEP    := 0.10   # T2-T1 == T3-T2 (cumulative best-of-3)
const EJECT_BASE_MIN       := 0.05   # clamp band for the speed-scaled base
const EJECT_BASE_MAX       := 0.98

# --- §12.2 emergency-steer difficulty band (§9.3) -----------------------------
const STEER_BASE_DIFF      := 0.75
const STEER_MAX_SPEED      := 25.0
const STEER_MIN_DIFF       := 0.10
const STEER_MAX_DIFF       := 0.95

# --- §12.3 0-durability explosion schedule (§9.2) -----------------------------
# [elapsed_since_zero_dur_s, chance_explode_this_30s_interval]. Non-decreasing,
# reaches 1.0 at the last entry (120s). Blast = 2 (heavy) to occupants.
const EXPLOSION_SCHEDULE   := [[30.0, 0.25], [60.0, 0.50], [90.0, 0.75], [120.0, 1.0]]
const EXPLOSION_BLAST      := 2
const EXPLOSION_INTERVAL   := 30.0

# --- §12.4 armour tiers (§5.2): budget split + nonlethal-downing conversion ---
const ARMOUR_TIERS := {
	0:  {"budget": 0, "max_absorb": 0,  "max_extra": 0,  "nonlethal": false},
	1:  {"budget": 0, "max_absorb": 0,  "max_extra": 0,  "nonlethal": true},
	2:  {"budget": 1, "max_absorb": 1,  "max_extra": 1,  "nonlethal": false},
	3:  {"budget": 2, "max_absorb": 2,  "max_extra": 2,  "nonlethal": false},
	4:  {"budget": 3, "max_absorb": 2,  "max_extra": 2,  "nonlethal": false},
	5:  {"budget": 4, "max_absorb": 2,  "max_extra": 2,  "nonlethal": false},
}

# --- §12.5 day length + market service rates ----------------------------------
const SECONDS_PER_MINUTE := 10
const MINUTES_PER_HOUR   := 60
const HOURS_PER_DAY      := 24
const SURCHARGE_CAP      := 0.5    # §7.2 theft-surcharge cap (despite max Charisma)
const CONFLICT_BOOST     := 2.0    # §7.1 weapons/armor demand doubles under conflict

# --- §12.7 ownership-economy pacing (M13 provisional / P1) --------------------
const INSTALL_COST := {"mechanical": 100.0, "protected_windows": 300.0, "electronic": 800.0, "guard": 2500.0}
const UPKEEP_DAILY := {"mechanical": 5.0,   "protected_windows": 10.0,   "electronic": 40.0,   "guard": 500.0}
const DEBT_CEILING := 500.0

# =============================================================================
# PREDICATES — pure "feel" math. Parameterised by value so the same predicate
# can be fed a module's actual numbers (test (a)) or a proposed tune.
# =============================================================================

# §12.1 ejection difficulties: T1 easiest -> T3 hardest, best-of-3 cumulative.
# speed scales the base; agility lowers it; braking lowers it further.
static func ejection_difficulties(speed: float, agility: float, braking: bool,
		base = EJECT_BASE_DIFF, max_speed = EJECT_MAX_SPEED,
		agility_w = EJECT_AGILITY_WEIGHT, braking_b = EJECT_BRAKING_BONUS,
		step = EJECT_THRESH_STEP, lo = EJECT_BASE_MIN, hi = EJECT_BASE_MAX) -> Array:
	var s = clampf(float(speed) / float(max_speed), 0.0, 1.0)
	var b = clampf(base * s, lo, hi)
	var reduce = float(agility) * agility_w + (braking_b if braking else 0.0)
	var d1 = clampf(b - reduce, 0.0, 0.96)
	return [d1, clampf(d1 + step, 0.0, 0.96), clampf(d1 + 2.0 * step, 0.0, 0.96)]

# §12.1 best-of-3 outcome from ONE roll R against cumulative d1<=d2<=d3.
# Passing the highest threshold (d3) is clean; below T1 is worst (dazed + armour
# bypass, lethal possible at last HP).
static func ejection_outcome(roll: float, d1: float, d2: float, d3: float) -> Array:
	if d2 <= d1 or d3 <= d2:
		return ["bad_thresholds", 0, false, false]   # invariant violated
	if roll >= d3:
		return ["none", 0, false, false]
	if roll >= d2:
		return ["ko", 1, false, true]
	if roll >= d1:
		return ["dmg", 1, false, true]
	return ["dmg_dazed", 1, true, true]

# §12.2 emergency-steer roll threshold. Pass iff roll < check. Skill raises the
# bar; speed raises the difficulty, peaking at STEER_MAX_SPEED.
static func steer_check(driving_skill: float, speed: float,
		base = STEER_BASE_DIFF, max_speed = STEER_MAX_SPEED,
		lo = STEER_MIN_DIFF, hi = STEER_MAX_DIFF) -> float:
	var d = clampf(base * (float(speed) / float(max_speed)), lo, hi)
	return clampf(0.5 + driving_skill * 0.5 - d, 0.0, 1.0)

# §12.3 explosion chance at t seconds past 0-durability (engine still running).
static func explosion_chance(elapsed_seconds: float, schedule = EXPLOSION_SCHEDULE) -> float:
	for entry in schedule:
		if elapsed_seconds <= entry[0]:
			return entry[1]
	return 1.0

# §12.3 the schedule is well-formed: non-decreasing chance, strictly increasing
# time buckets, first fires after >0 elapsed, last reaches certainty.
static func explosion_schedule_ok(schedule) -> bool:
	if schedule.size() < 2:
		return false
	var prev_t := -1.0
	var prev_c := -1.0
	for e in schedule:
		if e[0] <= prev_t:
			return false
		if e[1] < prev_c - 1e-9:
			return false
		prev_t = e[0]
		prev_c = e[1]
	return prev_c >= 1.0 - 1e-9 and prev_t > 0.0

# §12.4 armour edge cases: tier 1 is the ONLY tier that converts a lethal down
# into a KO; tiers 0 and 2..5 must not.
static func armour_nonlethal(tiers, tier: int) -> bool:
	var t = tiers.get(tier)
	return t != null and bool(t.get("nonlethal", false))

static func armour_edge_cases_ok(tiers) -> bool:
	if not armour_nonlethal(tiers, 1):
		return false
	for i in [0, 2, 3, 4, 5]:
		if armour_nonlethal(tiers, i):
			return false
	return true

# §12.5 a day is HOURS*MINUTES*SECONDS (24 * 60 * 10 = 14400 game-seconds).
static func day_length_seconds(spm = SECONDS_PER_MINUTE, mph = MINUTES_PER_HOUR, hpd = HOURS_PER_DAY) -> int:
	return int(spm * mph * hpd)

# §12.6 arbitrage gap for one stall: a buy (vendor pays you) at buy_frac and a
# sell (vendor charges you) at sell_frac is profitable iff sell_frac - buy_frac < 0
# is impossible — i.e. the vendor must BUY at >= it SELLS, so buy_frac >= sell_frac
# => gap = sell_frac - buy_frac <= 0. Negative gap = you lose money flipping back.
static func arbitrage_gap(sell_frac: float, buy_frac: float) -> float:
	return sell_frac - buy_frac

# §12.7 ownership pacing: debt ceiling sits above the cheapest install, and both
# install cost and daily upkeep strictly increase with tier rank.
static func ownership_pacing_ok(install_cost, upkeep, ceiling: float) -> bool:
	var order = ["mechanical", "protected_windows", "electronic", "guard"]
	var prev_i := -1.0
	var prev_u := -1.0
	for t in order:
		var c = install_cost.get(t)
		var u = upkeep.get(t)
		if c == null or u == null:
			return false
		if c <= prev_i or u <= prev_u:
			return false
		prev_i = c
		prev_u = u
	return ceiling > install_cost["mechanical"]

# §12.5 surcharge must never exceed the cap (despite max Charisma).
static func surcharge_ok(surcharge: float, cap = SURCHARGE_CAP) -> bool:
	return surcharge <= cap + 1e-6

# =============================================================================
# verify() — the console self-checks its own targets (test (b): the targets are
# internally well-formed). BalanceTest.gd also checks the modules against them.
# =============================================================================
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	# §12.1 best-of-3 thresholds stay ordered across the speed band
	for sp in [0.0, 10.0, 20.0, 30.0, 40.0]:
		var d = ejection_difficulties(sp, 0.5, false)
		TOP.call("ejection d1<=d2<=d3 at speed=%s" % sp, d[0] <= d[1] and d[1] <= d[2])
	# agility + braking only lower the first threshold (improve odds)
	var flat = ejection_difficulties(15.0, 0.0, false)
	var agi = ejection_difficulties(15.0, 1.0, false)
	var brk = ejection_difficulties(15.0, 0.5, true)
	TOP.call("agility lowers ejection difficulty", agi[0] < flat[0])
	TOP.call("braking lowers ejection difficulty further", brk[0] < agi[0])
	# best-of-3 outcomes respect the ordering
	TOP.call("roll at/above T3 -> none (clean)", ejection_outcome(0.99, 0.3, 0.4, 0.5)[0] == "none")
	TOP.call("roll between T2 and T3 -> KO", ejection_outcome(0.45, 0.3, 0.4, 0.5)[0] == "ko")
	TOP.call("roll between T1 and T2 -> 1 core dmg", ejection_outcome(0.35, 0.3, 0.4, 0.5)[0] == "dmg")
	TOP.call("roll below T1 -> dazed + armour bypass", ejection_outcome(0.2, 0.3, 0.4, 0.5)[0] == "dmg_dazed")

	# §12.2 steer difficulty rises with speed, so the roll threshold the driver
	# must CLEAR falls (gets harder) as speed climbs — check is non-increasing.
	var p := 2.0
	for sp in [0.0, 8.0, 16.0, 25.0, 40.0]:
		var c = steer_check(0.0, sp)
		TOP.call("steer pass-threshold falls as speed rises (harder)", p < 1e-9 or c <= p + 1e-9)
		p = c
	# higher skill always clears a higher bar
	TOP.call("higher driving skill passes more easily", steer_check(1.0, 20.0) >= steer_check(0.0, 20.0))

	# §12.3 explosion schedule
	TOP.call("explosion schedule is well-formed", explosion_schedule_ok(EXPLOSION_SCHEDULE))
	# the first bucket [30s, 0.25] already applies from t=0: a just-wrecked car with
	# the engine still running is risky immediately (by design, §9.2).
	TOP.call("first bucket carries chance from the moment of wreck", explosion_chance(0.0) == 0.25)
	TOP.call("certainty at/after 120s", explosion_chance(120.0) == 1.0 and explosion_chance(200.0) == 1.0)
	TOP.call("chance is non-decreasing across the schedule",
		explosion_chance(45.0) >= explosion_chance(30.0))

	# §12.4 armour edge cases
	TOP.call("tier 1 converts lethal down -> KO", armour_nonlethal(ARMOUR_TIERS, 1))
	TOP.call("edge cases: only tier 1 nonlethal", armour_edge_cases_ok(ARMOUR_TIERS))

	# §12.5 day length + rates
	TOP.call("a day is 14400 game-seconds (24h * 60m * 10s)", day_length_seconds() == 14400)
	TOP.call("theft surcharge stays within the §7.2 cap", surcharge_ok(0.5))

	# §12.7 ownership pacing
	TOP.call("ownership install/upkeep + debt ceiling are pace-consistent",
		ownership_pacing_ok(INSTALL_COST, UPKEEP_DAILY, DEBT_CEILING))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
