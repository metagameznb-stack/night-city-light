# core/Vehicles.gd — vehicles, traffic, repair, incapacitation, ejection (M12).
# Implements §9 (vehicles and road simulation): §9.1 traffic/driving + collisions
# + in-car shooting + pursuit; §9.2 ownership, carjacking, stolen/wanted, durability,
# panel/window damage, the one-function repair kit and the 0-durability explosion
# schedule; §9.3 driver incapacitation + emergency steering; §9.4 jump-from-moving.
#
# Deterministic and authoritative (§2.1, §13). The vehicle sub-seed is independent
# so a crash never reshuffles geography/loot/NPCs (§2.1). Pure functions (durability
# tiers, panel/window math, collision damage, repair one-function rule, the ejection
# and steering outcome tables, the explosion schedule) need no RNG. Rolls (steer,
# ejection, explosion, carjacking) are keyed per-entity+per-call from the vehicle
# sub-seed, so a scripted driving sequence is byte-identical across processes.
#
# Occupant HP/durability/status flows through the authoritative Combat model
# (§13 — the SAME core-HP, Dazed, death/KO and armour-bypass rules): Vehicles deals
# damage via C.apply_damage (through armour) and C.add_daze, and resolves down-fate
# at the §9.1/§9.4 fatal rates. Windows/durability are the vehicle's own state.
#
#   var V = load("res://scripts/core/Vehicles.gd")
#   var Vh = V.create(city, npc_state)                 # vehicle registry
#   V.damage_panel(Vh, "police_car", "rifle")          # long-arm rifle +1 body
#   V.repair_vehicle(Vh, "police_car", "windows", "left")
#   V.collision_veh_ped(Vh, cs, "police_car", "ped_1") # 2 dmg + stun, 50/50 down
#   V.eject(Vh, "driver_1", 0.8, 22.0, true)           # best-of-3 thresholds
#
# Conventions: static funcs on the load()-ed resource; `=` for load()-ed results;
# ternary `a if cond else b`; Variant for "no such vehicle". PROVISIONAL/P1 tuning
# (explosion probabilities, ejection/steer speed bands) is marked and separated so
# balancing can change numbers without touching rules — per §14 status legend.

extends RefCounted

# --- durability (§9.2): base body durability by vehicle kind ---
const BASE_DUR := {
	"civilian": 4, "gang": 4,
	"police": 6, "corporate": 6, "heavy": 6,
}

# --- panel damage by weapon class (§9.2): small arms ignore panels ---
# small_arm=0 (do not damage body panels); long_arm/rifle=+1; heavy=+2.
const PANEL_DMG := {"small_arm": 0, "long_arm": 1, "heavy": 2}

# --- §9.1 collision damage ---
const PED_COLLISION_DMG := 2   # veh->ped: 2 damage + stun
const PED_FATAL_RATE := 0.5    # 50/50 lethal vs KO on downing, even with armour
const OBS_COLLISION_DMG := 1   # veh->obstacle: 1 + stun to every occupant
const VEH_COLLISION_DMG := 1   # veh->veh: 1 + stun per occupant of BOTH cars
const WINDOW_SHATTER_SPEED := 5.0  # min impact speed (m/s) to shatter a window

# --- §9.2 explosion schedule (§9.2: "exact probabilities provisional") ---
# [elapsed_seconds_since_zero_dur, chance_to_explode_this_interval]. Increasing.
const EXPLOSION_SCHEDULE := [[30.0, 0.25], [60.0, 0.50], [90.0, 0.75], [120.0, 1.0]]
const EXPLOSION_BLAST := 2          # lethal damage to occupants/nearby (heavy blast)
const EXPLOSION_INTERVAL := 30.0    # 30-second intervals

# --- §9.3 emergency-steer difficulty band (provisional speed scaling) ---
const STEER_MAX_SPEED := 25.0       # speed (m/s) at which steer difficulty peaks
const STEER_BASE_DIFF := 0.75

# --- §9.4 ejection difficulty bands (provisional) ---
const EJECT_MAX_SPEED := 30.0
const EJECT_BASE_DIFF := 0.70
const EJECT_AGILITY_WEIGHT := 0.30  # agility lowers every threshold difficulty
const EJECT_BRAKING_BONUS := 0.20   # braking before leaping materially improves odds

# =============================================================================
# LIFECYCLE
# =============================================================================

# Create/load the vehicle registry. Vehicles live in npc_state["vehicles"] as
# plain dicts (see _defaults). Mutates npc_state in place (vehicles are first-class
# entities like NPCs) and returns the state Dictionary.
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var v := {
		"seed": _derive(master, "vehicles"),
		"city": city,
		"vehicles": {},
	}
	if npc_state.has("vehicles"):
		for vh in npc_state["vehicles"]:
			var id = str(vh["id"])
			vh = _defaults(vh)
			v["vehicles"][id] = vh
	return v

static func _defaults(vh: Dictionary) -> Dictionary:
	var kind = str(vh.get("kind", "civilian"))
	var base = BASE_DUR.get(kind, BASE_DUR["civilian"])
	var occ: Array = []
	for x in vh.get("occupants", []):
		occ.append(str(x))
	var drv = vh.get("driver", "")
	return {
		"id": str(vh["id"]),
		"kind": kind,
		"faction": str(vh.get("faction", "civilian")),
		"owner": str(vh.get("owner", "world")),
		"durability": int(vh.get("durability", base)),
		"windows": {
			"left": {"intact": bool(vh.get("window_left_intact", true)), "armoured": bool(vh.get("window_left_armoured", false))},
			"right": {"intact": bool(vh.get("window_right_intact", true)), "armoured": bool(vh.get("window_right_armoured", false))},
		},
		"engine_on": bool(vh.get("engine_on", true)),
		"stolen": bool(vh.get("stolen", false)),
		"wanted": bool(vh.get("wanted", false)),
		"grievance": float(vh.get("grievance", 0.0)),
		"occupants": occ,
		"driver": (str(drv) if str(drv) != "" else null),
		"speed": float(vh.get("speed", 0.0)),
		"temp": float(vh.get("temp", 0.0)),
		"explosion_accrued": float(vh.get("explosion_accrued", 0.0)),
		"wrecked": false,
	}

static func get_vehicle(vh: Dictionary, vid) -> Variant:
	return vh["vehicles"].get(str(vid))

static func has_vehicle(vh: Dictionary, vid) -> bool:
	return vh["vehicles"].has(str(vid))

static func register_vehicle(vh: Dictionary, v: Dictionary) -> Dictionary:
	v = _defaults(v)
	vh["vehicles"][str(v["id"])] = v
	return v

# =============================================================================
# DURABILITY + PANELS (§9.2)
# =============================================================================

static func base_durability(kind: String) -> int:
	return BASE_DUR.get(kind, BASE_DUR["civilian"])

# Panel (body) damage a weapon class inflicts on vehicle sheet metal (§9.2).
# Accepts either a weapon class ("small_arm") or a weapon id ("pistol") — the id
# is resolved against Combat's WEAPONS table, falling back to the input unchanged.
static func panel_damage(weapon: String) -> int:
	var cls = _weapon_class(weapon)
	return PANEL_DMG.get(cls, 0)

static func _weapon_class(weapon: String) -> String:
	var C = load("res://scripts/core/Combat.gd")
	var w = C.WEAPONS.get(weapon)
	if w != null:
		return w["class"]
	return weapon

static func damage_panel(vh: Dictionary, vid, weapon: String) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var d = panel_damage(weapon)
	if d <= 0:
		v["wrecked"] = false
		return {"dmg": 0, "durability": v["durability"], "wrecked": false}
	v["durability"] = maxi(0, v["durability"] - d)
	var wrecked = v["durability"] <= 0
	v["wrecked"] = wrecked
	return {"dmg": d, "durability": v["durability"], "wrecked": wrecked}

# =============================================================================
# WINDOWS (§9.1): ordinary windows give no protection and shatter from anything;
# armoured glass protects occupants and can ONLY be broken by non-small-arms hits.
# =============================================================================

static func damage_window(vh: Dictionary, vid, side: String, weapon: String) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var w = v["windows"].get(side)
	if w == null:
		return {"error": "bad side"}
	if not w["intact"]:
		return {"shattered": false, "reason": "already shattered"}
	# armoured glass ignores small-arms fire (§9.1)
	if w["armoured"] and _weapon_class(weapon) == "small_arm":
		return {"shattered": false, "reason": "armoured glass"}
	w["intact"] = false
	return {"shattered": true, "armoured": w["armoured"]}

# =============================================================================
# REPAIR KIT — exactly ONE selected function (§9.2 + §13).
# "body" restores 1 body durability; "windows" (needs a side) restores BOTH
# windows of ONE selected side (keeping original armouring); "repaint" clears the
# active stolen/wanted APPEARANCE only, and does NOT repair damage or grievances.
# =============================================================================

static func repair_vehicle(vh: Dictionary, vid, function: String, side: Variant = null) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	if function == "body":
		var cap = base_durability(v["kind"])
		var before = v["durability"]
		v["durability"] = min(cap, v["durability"] + 1)
		return {"function": "body", "restored": v["durability"] - before, "durability": v["durability"]}
	if function == "windows":
		if side == null:
			return {"error": "windows repair needs a side"}
		var w = v["windows"].get(side)
		if w == null:
			return {"error": "bad side"}
		w["intact"] = true
		return {"function": "windows", "side": side, "intact": true}
	if function == "repaint":
		# repaint clears active stolen/wanted appearance only (§9.2); it never
		# repairs damage or erases owner grievance (§9.2 + §7.2).
		var cleared = v["wanted"]
		v["wanted"] = false
		return {"function": "repaint", "appearance_cleared": cleared, "grievance": v["grievance"]}
	return {"error": "unknown repair function: " + function}

# =============================================================================
# OWNERSHIP / CARJACKING / STOLEN-WANTED (§9.2, §4.1)
# stolen/wanted = report/identification + line of sight, NOT omniscience.
# =============================================================================

# A conscious occupant (the owner/driver) present = not a carjacking. An occupied
# forcible takeover of a driven vehicle IS carjacking. `occupied` = someone else
# currently in the driver/occupant seats.
static func attempt_carjacking(vh: Dictionary, vid, occupant_id: String, occupied: bool) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	if occupied:
		# forcible takeover: new owner = the taker; old owner's grievance persists
		# (§10: owner transition does not automatically wipe commercial grievance).
		v["owner"] = occupant_id
		if v["driver"] == occupant_id:
			pass
		v["driver"] = occupant_id
		v["stolen"] = true
		return {"carjacked": true, "new_owner": occupant_id, "stolen": true}
	return {"carjacked": false, "occupied": false}

# Report a vehicle stolen (needs a report/identification event, not detection).
# Sets wanted=true (active stolen flag) so enforcement can act on it (§9.2 + §13).
static func report_stolen(vh: Dictionary, vid, reporter: String) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	v["stolen"] = true
	v["wanted"] = true
	v["_reported_by"] = reporter
	return {"reported": true, "wanted": v["wanted"]}

# Break line-of-sight then repaint clears the visible stolen/wanted flag (§9.2).
# The record of the theft (grievance/report) persists; only the appearance clears.
static func break_contact_and_repaint(vh: Dictionary, vid) -> Dictionary:
	return repair_vehicle(vh, vid, "repaint")

# =============================================================================
# COLLISIONS (§9.1) — occupant damage flows through the authoritative Combat model.
# =============================================================================

static func _combat() -> Object:
	return load("res://scripts/core/Combat.gd")

# Resolve a down's fate (KO vs lethal) at a caller-specified fatal rate, using
# Combat's authoritative combat profile (§13 — same death/KO rules). Damaged was
# already applied by the caller via C.apply_damage. Deterministic per occupant.
static func _set_down_fate(vh: Dictionary, cs, npc_id: String, fatal_rate: float) -> bool:
	var C = _combat()
	var p = C.profile(cs, npc_id) as Dictionary
	if p == null:
		return false
	var killed = _roll(vh, "down_" + str(npc_id)) < fatal_rate
	p["hp"] = 0
	p["statuses"]["killed"] = killed
	p["statuses"]["unconscious"] = not killed
	return killed

# veh -> pedestrian: 2 damage + Stun, 50/50 lethal vs KO on downing even with
# armour (§9.1). No conversion, so tier-1 armour nonlethal conversion cannot save.
static func collision_veh_ped(vh: Dictionary, cs, vid, ped_id: String, speed: float = 0.0) -> Dictionary:
	var C = _combat()
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var res = C.apply_damage(cs, ped_id, PED_COLLISION_DMG, true, "vehicle", true)
	var downed = bool(res.get("downed", false))
	if downed:
		_set_down_fate(vh, cs, ped_id, PED_FATAL_RATE)
	# impact speed also bruises the sheet metal
	if speed >= WINDOW_SHATTER_SPEED:
		damage_panel(vh, vid, "blunt")
	var p = _combat().profile(cs, ped_id) as Dictionary
	var lethal = downed and (p != null and bool(p["statuses"]["killed"]))
	return {"downed": downed, "lethal": lethal, "dmg": PED_COLLISION_DMG}

# veh -> fixed obstacle: 1 damage + Stun to driver and every occupant (§9.1).
static func collision_veh_obstacle(vh: Dictionary, cs, vid, speed: float = 0.0) -> Dictionary:
	var C = _combat()
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var out = {"occupants": [], "durability_loss": 0}
	if speed >= 1.0:
		var loss = 1 if speed < 10.0 else 2
		v["durability"] = maxi(0, v["durability"] - loss)
		out["durability_loss"] = loss
	for occ in v["occupants"]:
		var r = C.apply_damage(cs, occ, OBS_COLLISION_DMG, false, "vehicle", true)
		out["occupants"].append({"id": occ, "downed": bool(r.get("downed", false))})
	return out

# veh -> veh: each involved car takes speed-scaled body damage; 1 damage + Stun to
# every occupant of BOTH cars (§9.1).
static func collision_veh_veh(vh: Dictionary, cs, a_id, b_id, speed: float = 0.0) -> Dictionary:
	var C = _combat()
	var a = get_vehicle(vh, a_id)
	var b = get_vehicle(vh, b_id)
	if a == null or b == null:
		return {"error": "no such vehicle"}
	var out = {}
	for vid in [a_id, b_id]:
		var v = get_vehicle(vh, vid)
		var loss = 1 if speed < 10.0 else 2
		v["durability"] = maxi(0, v["durability"] - loss)
		v["wrecked"] = (v["durability"] <= 0)
		if not out.has(vid):
			out[vid] = {"occupants": []}
		for occ in v["occupants"]:
			var r = C.apply_damage(cs, occ, VEH_COLLISION_DMG, false, "vehicle", true)
			out[vid]["occupants"].append({"id": occ, "downed": bool(r.get("downed", false))})
	return out

# =============================================================================
# IN-CAR SHOOTING + PURSUIT (§9.1)
# driver: one-handed weapon only; passenger: one- or two-handed; NO heavy from an
# ordinary vehicle. Pursuit behaviour follows temperature: low -> roadblock/contain,
# high -> ram/shoot if occupants believed dangerous.
# =============================================================================

static func car_shoot_slot(vid, role: String) -> Dictionary:
	# In-car shooting slots depend only on the occupant's role (§9.1), not the
	# vehicle instance; the pure rule below is what validation gates call.
	return car_shoot_rule(role)

# role-based slot check without a vehicle instance (pure), for validation gates.
static func car_shoot_rule(role: String) -> Dictionary:
	if role == "driver":
		return {"hands": "one", "allowed_heavy": false}
	if role == "passenger":
		return {"hands": "either", "allowed_heavy": false}
	return {"hands": "none", "allowed_heavy": false}

# Pursuit action from temperature (§9.1): below 0.5 -> contain/roadblock; at/over
# -> aggressive (ram/shoot) if occupants are believed dangerous.
static func pursuit_action(temp: float, threats_real: bool = true) -> String:
	if temp < 0.5:
		return "contain"
	return "aggressive" if threats_real else "track"

# =============================================================================
# TRAFFIC SIGNALS (§9.1): a deterministic 3-phase (go/yield/stop) scheduler with a
# pedestrian crossing phase. Pure clock math — no RNG.
# =============================================================================

# phase durations (seconds): main go -> yield -> stop, with a pedestrian sub-phase
# during the main stop (§9.1: "pedestrian crossing phase time").
const PHASE := {"go": 20.0, "yield": 5.0, "stop": 15.0}

static func signal_phase(clock_seconds: float) -> String:
	var cycle = PHASE["go"] + PHASE["yield"] + PHASE["stop"]
	var t = fmod(clock_seconds, cycle)
	if t < PHASE["go"]:
		return "go"
	t -= PHASE["go"]
	if t < PHASE["yield"]:
		return "yield"
	return "stop"

# Pedestrians may cross only during the stop phase (their green).
static func ped_crossing_open(clock_seconds: float) -> bool:
	return signal_phase(clock_seconds) == "stop"

# =============================================================================
# §9.3 DRIVER INCAPACITATION + EMERGENCY STEER
# =============================================================================

# When the driver is down/dead the vehicle coasts: no accel/brake/steer, drag and
# rolling resistance slowly bleed speed; it may still hit things before stopping.
static func coast(veh_state: Dictionary, vid, delta_seconds: float) -> Dictionary:
	var v = get_vehicle(veh_state, vid)
	if v == null:
		return {"error": "no such vehicle"}
	# exponential-ish drag: faster cars bleed more per second
	var drag = 0.90
	v["speed"] = max(0.0, v["speed"] * drag)
	return {"speed": v["speed"]}

# Passenger emergency steer: ONE Driving skill check, difficulty rising with speed.
# The pure outcome table is tested directly; _steer rolls it deterministically.
static func emergency_steer_outcome(driving_skill: float, speed: float, roll: float) -> String:
	var diff = clampf(STEER_BASE_DIFF * (speed / STEER_MAX_SPEED), 0.1, 0.95)
	# skill raises the effective bar the roll must clear: pass if roll < skill-adjusted
	var check = clampf(0.5 + driving_skill * 0.5 - diff, 0.0, 1.0)
	return "steered" if roll < check else "swerved_bad"

static func _steer(vh: Dictionary, cs, vid, npc_id: String, driving_skill: float, speed: float, skills = null) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var roll
	var resolved = null
	# §2.1: when a skills context is supplied the Driving skill check rolls on the
	# independent skills sub-seed via the universal resolver (driving talent), not
	# the ad-hoc Vehicles roll — so the same inputs roll the same way every run.
	if skills != null and skills is Dictionary and skills.has("seed"):
		var diff = clampf(STEER_BASE_DIFF * (speed / STEER_MAX_SPEED), 0.1, 0.95)
		resolved = _skills().resolve(skills["seed"], skills["talents"], "driving",
			clampf(diff * 0.5, 0.0, 1.0), "steer_" + str(npc_id), "steer")
		roll = resolved["roll"]
	else:
		roll = _roll(vh, "steer_" + str(npc_id))
	var outcome = emergency_steer_outcome(driving_skill, speed, roll)
	v["driver"] = npc_id
	v["swerved"] = (outcome == "swerved_bad")
	return {"outcome": outcome, "control": outcome == "steered", "resolved": resolved}

# =============================================================================
# §9.4 JUMP FROM MOVING VEHICLE — single roll, best-of-3 cumulative thresholds.
# The pure outcome table maps (roll, three threshold-difficulties) to an outcome;
# _eject computes difficulties (speed/agility/braking), rolls, and applies damage.
# =============================================================================

# best-of-3 outcome from a single roll R against three cumulative threshold
# difficulties d1<=d2<=d3 (each already modified by skill/braking). Passing a
# higher threshold is better. Returns ("label", damage_core, dazed, lethal_possible).
static func ejection_outcome(roll: float, d1: float, d2: float, d3: float) -> Array:
	var t1 = roll >= d1
	var t2 = roll >= d2
	var t3 = roll >= d3
	if t3:
		return ["none", 0, false, false]
	if t2:
		# 1 core dmg converted to NONLETHAL (KO rather than death at zero)
		return ["ko", 1, false, true]
	if t1:
		# avoid Dazed but still take potentially lethal 1 core HP
		return ["dmg", 1, false, true]
	# below T1: 1 core dmg bypassing armour AND Dazed; lethal possible at last HP
	return ["dmg_dazed", 1, true, true]

static func _ejection_difficulties(speed: float, agility: float, braking: bool) -> Array:
	var s = clampf(speed / EJECT_MAX_SPEED, 0.0, 1.0)
	var base = clampf(EJECT_BASE_DIFF * s, 0.05, 0.98)
	var ag = agility * EJECT_AGILITY_WEIGHT   # higher agility lowers every threshold
	var brk = 0.0 if not braking else EJECT_BRAKING_BONUS  # braking improves odds
	var reduce = ag + brk
	# T1 easiest -> T3 hardest (§9.4: best-of-3 cumulative; pass the highest to win)
	var d1 = clampf(base - reduce, 0.0, 0.96)
	return [d1, clampf(d1 + 0.10, 0.0, 0.96), clampf(d1 + 0.20, 0.0, 0.96)]

static func _eject(vh: Dictionary, cs, vid, npc_id: String, agility: float, speed: float, braking: bool) -> Dictionary:
	var C = _combat()
	var diffs = _ejection_difficulties(speed, agility, braking)
	var outcome = ejection_outcome(_roll(vh, "eject_" + str(npc_id)), diffs[0], diffs[1], diffs[2])
	# 1 core HP bypassing armour (§9.4); Dazed only below T1. apply_damage
	# auto-applies one Daze on a non-downed hit, so strip it unless this outcome
	# wants Dazed, then resolve the down-fate (§13 — same death/KO rules).
	var res = C.apply_damage(cs, npc_id, outcome[1], true, "vehicle", true)
	if not bool(res.get("downed", false)) and not outcome[2]:
		var p = C.profile(cs, npc_id) as Dictionary
		if p != null:
			p["statuses"]["dazed"] = maxi(0, p["statuses"]["dazed"] - 1)
	if outcome[1] > 0 and C.hp(cs, npc_id) <= 0:
		_set_down_fate(vh, cs, npc_id, 0.5)
	# occupant is ejected from the vehicle
	var v = get_vehicle(vh, vid)
	if v != null:
		var kept: Array = []
		for x in v["occupants"]:
			if x != npc_id:
				kept.append(x)
		v["occupants"] = kept
		if v.get("driver") == npc_id:
			v["driver"] = null
	return {"outcome": outcome[0], "damage": outcome[1], "dazed": outcome[2], "lethal_possible": outcome[3]}

# =============================================================================
# §9.2 EXPLOSION SCHEDULE — 0 durability + engine running, 30s intervals with
# increasing chance; switching the engine off prevents explosion but the engine
# cannot restart until durability is restored to >= 1. Exact probabilities P1.
# =============================================================================

static func explosion_chance(elapsed_seconds: float) -> float:
	for entry in EXPLOSION_SCHEDULE:
		if elapsed_seconds <= entry[0]:
			return entry[1]
	return 1.0

static func explosion_tick(vh: Dictionary, vid, delta_seconds: float) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	if v["durability"] > 0 or not v["engine_on"]:
		v["explosion_accrued"] = 0.0
		return {"explosion": false, "accrued": v["explosion_accrued"]}
	v["explosion_accrued"] += delta_seconds
	var chance = explosion_chance(v["explosion_accrued"])
	if _roll(vh, "expl_" + str(vid)) < chance:
		return explode(vh, vid)
	return {"explosion": false, "accrued": v["explosion_accrued"]}

static func explode(vh: Dictionary, vid, cs = null) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	var out = {"explosion": true, "blast": EXPLOSION_BLAST, "radius": 3.0, "chain": true, "occupants": []}
	# heavy blast: 2 lethal damage to occupants (§9.2); engine destroyed
	if cs != null:
		var C = _combat()
		for occ in v["occupants"]:
			var r = C.apply_damage(cs, occ, EXPLOSION_BLAST, true, "explosion", true)
			C.add_daze(cs, occ, 2)
			out["occupants"].append({"id": occ, "downed": bool(r.get("downed", false))})
	v["durability"] = 0
	v["engine_on"] = false
	v["wrecked"] = true
	return out

# Engine cannot restart until durability >= 1 (§9.2).
static func restart_engine(vh: Dictionary, vid) -> Dictionary:
	var v = get_vehicle(vh, vid)
	if v == null:
		return {"error": "no such vehicle"}
	if v["durability"] < 1:
		return {"restarted": false, "reason": "durability below 1"}
	v["engine_on"] = true
	return {"restarted": true}

# =============================================================================
# DETERMINISM (§2.1): independent sub-seed + keyed per-entity rolls.
# =============================================================================

static func _derive(master: int, label: String) -> int:
	var SB = load("res://scripts/core/SeedBank.gd")
	return SB.derive(master, label)

# Universal skill resolver (§6): lets the Driving verb roll on the skills
# sub-seed instead of the ad-hoc Vehicles roll when a skills context is supplied.
static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

static func _roll(vh: Dictionary, key: String) -> float:
	var R = load("res://scripts/core/RNG.gd")
	var s = R.new_state(_derive(vh["seed"], key))
	return R.rand_float(s)
