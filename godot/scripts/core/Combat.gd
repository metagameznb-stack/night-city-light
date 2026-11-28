# core/Combat.gd — HP, weapon outcomes, armour, cyberware, status effects,
# cover & suppression (M8). Implements §5.1 (health & weapon outcomes), §5.2
# (armour & cyberware) and §5.3 (status effects).
#
# Deterministic and authoritative. Like the M7 awareness layer, create() attaches
# a `combat` profile to every npc dict in npc_state (authoritative mutation) and
# returns a simulation-state Dictionary. §2.1 requires the combat RNG to derive
# from its OWN sub-seed ("combat") so a fight never reshuffles geography/loot/
# identities. Rolls (down-fatal, crit, accuracy) are seeded per-action from
# (combat_seed, actor, target, tick) so a scripted combat sequence is byte-identical
# across separate processes — while the pure functions (weapon matrix, armour
# absorption, status schedules, explosion math) need no RNG at all.
#
#   var C = load("res://scripts/core/Combat.gd")
#   var cs = C.create(city, npc_state)        # attaches combat profiles
#   var r = C.attack(cs, "cop_1", "gang_1", "pistol")
#   C.medical_kit(cs, "gang_1")               # heal 1 hp OR cure poison
#   C.ignite(cs, "gang_1"); C.advance_time(cs, 90.0)  # burn schedule
#   C.hit_chance(cs, "cop_1", "pistol", 8.0, false, true, 0.85)
#
# Conventions baked from the codebase: static funcs on the load()-ed resource;
# `=` (not `:=`) for load()-ed/call results and `Dictionary.keys()`; ternary is
# `a if cond else b`; Variant return for accessors that may signal "no result".
#
# Model decisions (some spec values are PROVISIONAL/P1 — recorded here):
#   * `hp` = current core hit points (authoritative, player-visible).
#   * `combat.core_hp_base` = base core hp; effective max = base + armour.extra_hp
#     - poison reduction, floored at 1.
#   * `combat.temp_prot` = temporary protection (cyber shield); absorbs first.
#   * Damage order (conventional): temp_prot -> armour.absorption -> core hp.
#   * Burn bypasses armour.absorption but consumes armour.extra_hp (durability)
#     before health (§5.3). Electrical bypasses armour entirely, hits temp_prot
#     then core, and never stuns (§5.3).

extends RefCounted

# --- core hit points ---------------------------------------------------------
const CORE_HP := 3      # player + most NPCs
const GANG_HP := 2      # gang members start with fewer core hp
# (offset by tier-1 armour that converts lethal downs into KOs.)

# --- status thresholds (§5.3) ------------------------------------------------
const DAZED_UNCONSCIOUS := 3        # daze stacks reach unconsciousness here
const DAZED_RECOVER_SECS := 10.0    # one daze stack clears per this many seconds
const SUPPRESS_RECOVER_SECS := 15.0 # one suppression stack clears per this many
const BURN_INTERVAL := 30.0         # burn damage tick
const POISON_MAX_HP_PER_DAY := 1    # max hp drops by this many each game day

# self-extinguish schedule: [elapsed_seconds, probability]
const BURN_SCHEDULE := [[60.0, 0.5], [100.0, 0.75], [120.0, 1.0]]

# armour budgets (§5.2): tier -> (budget split, nonlethal conversion)
# budget points split between absorption (expendable flat reduction) and extra_hp
# (armour structure / extra health). Tier 5 caps at 2+2. Every tier uses its
# whole budget. Tier 0 is "no armour" (civilians). Tier 1 is the only armour with
# nonlethal-downing conversion.
const ARMOUR := {
	0: {"budget": 0,  "nonlethal": false, "max_absorb": 0, "max_extra": 0},
	1: {"budget": 0,  "nonlethal": true,  "max_absorb": 0, "max_extra": 0},
	2: {"budget": 1,  "nonlethal": false, "max_absorb": 1, "max_extra": 1},
	3: {"budget": 2,  "nonlethal": false, "max_absorb": 2, "max_extra": 2},
	4: {"budget": 3,  "nonlethal": false, "max_absorb": 2, "max_extra": 2},
	5: {"budget": 4,  "nonlethal": false, "max_absorb": 2, "max_extra": 2},
}

# --- weapons (§5.1) ----------------------------------------------------------
# class: unarmed | blunt | melee | small_arm | long_arm | heavy | explosion
# down_fatal: probability of death (vs KO) when the hit downs the target.
#   unarmed/blunt 0 (never lethal); knife 0.5; sword 1.0; small_arm 0.5;
#   long_arm 1.0 (lethal on down); heavy 1.0 (always lethal, even via conversion);
#   explosion 1.0. headshot only meaningful for long arms; critical only heavy.
const WEAPONS := {
	"fists":   {"class": "unarmed",  "dmg": 1,  "lethal": false, "down_fatal": 0.0,  "effective_range": 1.0,  "daze": 1},
	"baton":   {"class": "blunt",    "dmg": 1,  "lethal": false, "down_fatal": 0.0,  "effective_range": 1.5,  "daze": 1},
	"club":    {"class": "blunt",    "dmg": 2,  "lethal": false, "down_fatal": 0.0,  "effective_range": 1.5,  "daze": 1},
	"knife":   {"class": "melee",    "dmg": 1,  "lethal": true,  "down_fatal": 0.5,  "effective_range": 1.0,  "daze": 1},
	"sword":   {"class": "melee",    "dmg": 2,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 1.5,  "daze": 1},
	"pistol":  {"class": "small_arm", "dmg": 1,  "lethal": true,  "down_fatal": 0.5,  "effective_range": 12.0, "daze": 1},
	"smg":     {"class": "small_arm", "dmg": 1,  "lethal": true,  "down_fatal": 0.5,  "effective_range": 10.0, "daze": 1},
	"rifle":   {"class": "long_arm",  "dmg": 1,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 30.0, "headshot": 2, "daze": 1},
	"sniper":  {"class": "long_arm",  "dmg": 1,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 60.0, "headshot": 2, "daze": 1},
	"shotgun": {"class": "long_arm",  "dmg": 2,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 8.0,  "daze": 1},
	"rpg":     {"class": "heavy",     "dmg": 2,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 20.0, "critical": 3, "crit_rate": 0.2, "no_conversion": true, "radius": 3.0, "chain": true, "daze": 2},
	"minigun": {"class": "heavy",     "dmg": 2,  "lethal": true,  "down_fatal": 1.0,  "effective_range": 16.0, "no_conversion": true, "radius": 0.0, "daze": 2},
	"grenade": {"class": "explosion", "dmg": 2,  "lethal": true,  "down_fatal": 1.0,  "radius": 3.0, "chain": true, "no_falloff": true, "no_conversion": true, "daze": 2},
	"c4":      {"class": "explosion", "dmg": 4,  "lethal": true,  "down_fatal": 1.0,  "radius": 5.0, "chain": true, "no_falloff": true, "no_conversion": true, "daze": 2},
}

# default per-faction weapon + armour + training (§5.1 "npc quality differs by
# affiliation"; §8 "gang combatants keep their initial weapons").
const _PROFILES := {
	"police officer":     {"armour": 3, "weapon": "pistol", "skills": {"small_arms": 0.85, "long_arms": 0.6, "melee": 0.5, "heavy": 0.3}},
	"corporate security": {"armour": 2, "weapon": "baton",  "skills": {"melee": 0.7, "small_arms": 0.5}},
	"gang member":        {"armour": 1, "weapon": "sword",  "skills": {"melee": 0.75, "small_arms": 0.35}},
}
const _CIVILIAN := {"armour": null, "weapon": "fists", "skills": {}}

# =============================================================================
# LIFECYCLE
# =============================================================================

# Attach a combat profile to every npc in npc_state (role + ephemeral). Mutates
# npc_state in place and returns the combat state Dictionary.
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var cs := {"city": city, "npc_state": npc_state, "npcs": [], "seed": _derive(master, "combat"),
			"tick": 0}
	var npcs: Array = []
	for k in ["npcs", "ephemerals"]:
		if npc_state.has(k):
			for n in npc_state[k]:
				npcs.append(n)
	cs["npcs"] = npcs
	for n in npcs:
		_attach(cs, n)
	# the player is a living agent too — authoritative combat profile as well.
	if npc_state.has("player") and npc_state["player"] is Dictionary:
		_attach(cs, npc_state["player"])
	return cs

static func _derive(master: int, label: String) -> int:
	var SB = load("res://scripts/core/SeedBank.gd")
	return SB.derive(master, label)

# Draw one float in [0,1) from a deterministic per-action combat sub-seed.
static func _roll(cs: Dictionary, key: String) -> float:
	var R = load("res://scripts/core/RNG.gd")
	var s = R.new_state(_derive(cs["seed"], key))
	return R.rand_float(s)

static func _attach(cs: Dictionary, n: Dictionary) -> void:
	var role = str(n.get("role", n.get("occupation", "civilian")))
	var fac = str(n.get("faction", "")).to_lower()
	var is_gang = fac.begins_with("gang")
	var base = GANG_HP if is_gang else CORE_HP
	var prof = _PROFILES.get(role, _CIVILIAN)
	var tier = prof["armour"]
	var armour = build_armour(0 if tier == null else tier)
	n["combat"] = {
		"id": n["id"],
		"hp": base,
		"core_hp_base": base,
		"temp_prot": 0,
		"armour": armour,
		"weapon": prof["weapon"],
		"skills": prof["skills"].duplicate(),
		"statuses": {
			"dazed": 0, "suppression": 0, "burning": false, "burn_elapsed": 0.0,
			"electrified": false, "electro_elapsed": 0.0, "poison_days": 0,
			"unconscious": false, "killed": false, "poison_rolled": false,
			"burn_idx": 0,
		},
	}

# --- profile / accessor helpers ----------------------------------------------

static func profile(cs: Dictionary, npc_id):
	for n in cs["npcs"]:
		if str(n["id"]) == str(npc_id):
			return n["combat"]
	return null

static func hp(cs: Dictionary, npc_id) -> int:
	var c = profile(cs, npc_id) as Dictionary
	return c["hp"] if c != null else -1

static func alive(cs: Dictionary, npc_id) -> bool:
	var c = profile(cs, npc_id) as Dictionary
	return c != null and c["hp"] > 0 and not c["statuses"]["killed"]

# Effective max core hp (clamped to >=1) = base + armour structure - poison.
static func max_hp(cs: Dictionary, npc_id) -> int:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return 0
	return maxi(1, _raw_max(c))

static func _raw_max(c: Dictionary) -> int:
	return c["core_hp_base"] + c["armour"]["extra_hp"] - c["statuses"]["poison_days"]

static func build_armour(tier: int, override_absorb = null) -> Dictionary:
	var cfg = ARMOUR[tier]
	var budget = cfg["budget"]
	var absorb = cfg["max_absorb"]
	if override_absorb != null:
		absorb = clampi(override_absorb, 0, budget)
	var extra = budget - absorb
	if extra > cfg["max_extra"]:
		extra = cfg["max_extra"]
		absorb = maxi(0, budget - extra)
		if absorb > cfg["max_absorb"]:
			absorb = cfg["max_absorb"]
	return {"tier": tier, "absorption": absorb, "extra_hp": extra,
			"nonlethal": cfg["nonlethal"]}

# =============================================================================
# WEAPON OUTCOMES (§5.1) — pure
# =============================================================================

static func base_dmg(weapon_id: String) -> int:
	return WEAPONS[weapon_id]["dmg"]

static func is_lethal(weapon_id: String) -> bool:
	return WEAPONS[weapon_id]["lethal"]

# Raw damage before armour: headshot (long arms) and critical (heavy) rolls.
static func raw_dmg(weapon_id: String, headshot: bool, crit: bool) -> Dictionary:
	var w = WEAPONS[weapon_id]
	var out = {"dmg": w["dmg"], "critical": false, "headshot": headshot}
	if w["class"] == "heavy" and crit and w.has("critical"):
		out["dmg"] = w["critical"]
		out["critical"] = true
	if headshot and w.has("headshot") and w["class"] == "long_arm":
		out["dmg"] = w["headshot"]
	return out

static func down_fatal_rate(weapon_id: String) -> float:
	return WEAPONS[weapon_id]["down_fatal"]

static func is_heavy(weapon_id: String) -> bool:
	return WEAPONS[weapon_id]["class"] == "heavy"

static func effective_range(weapon_id: String) -> float:
	return WEAPONS[weapon_id]["effective_range"]

# =============================================================================
# DAMAGE APPLICATION (§5.1/§5.2) — mutates the target's combat profile
# =============================================================================

# Apply `raw` damage to a target. `bypass_absorption` (burn/electrical) skips
# armour.absorption; `eat_extra` (burn) consumes armour.extra_hp (structure)
# before core hp. Returns how much was absorbed and how much hit core hp.
static func _deal(target: Dictionary, raw: int, bypass_absorption: bool, eat_extra: bool) -> Dictionary:
	var remaining = raw
	var absorbed = 0
	# 1. temporary protection (cyber shield) absorbs everything first.
	if target["temp_prot"] > 0:
		var t = min(remaining, target["temp_prot"])
		target["temp_prot"] -= t
		remaining -= t
		absorbed += t
	# 2. armour flat absorption (conventional damage only).
	if not bypass_absorption and target["armour"]["absorption"] > 0:
		var a = min(remaining, target["armour"]["absorption"])
		target["armour"]["absorption"] -= a
		remaining -= a
		absorbed += a
	# 3. burn eats armour structure (extra_hp) before health.
	if eat_extra and target["armour"]["extra_hp"] > 0:
		var e = min(remaining, target["armour"]["extra_hp"])
		target["armour"]["extra_hp"] -= e
		remaining -= e
	var to_core = remaining
	target["hp"] = maxi(0, target["hp"] - to_core)
	return {"absorbed": absorbed, "to_core": to_core, "applied": raw - absorbed,
			"downed": target["hp"] <= 0}

# Apply raw damage through armour. Returns the deal result (no down resolution).
static func apply_damage(cs: Dictionary, defender_id, raw: int, lethal: bool,
		weapon_class: String, no_conversion: bool = false,
		bypass_absorption: bool = false, eat_extra: bool = false) -> Dictionary:
	var def = profile(cs, defender_id) as Dictionary
	if def == null:
		return {"error": "no such defender"}
	var res = _deal(def, raw, bypass_absorption, eat_extra)
	_recompute_max(cs, defender_id)
	if not res["downed"]:
		_stun(def, weapon_class)
	return res

static func _recompute_max(cs: Dictionary, defender_id) -> void:
	var c = profile(cs, defender_id) as Dictionary
	if c == null:
		return
	var m = max_hp(cs, defender_id)
	if c["hp"] > m:
		c["hp"] = m

static func _stun(def: Dictionary, weapon_class: String) -> void:
	var d = WEAPONS.get(weapon_class, {"daze": 1})
	def["statuses"]["dazed"] += d.get("daze", 1)
	if def["statuses"]["dazed"] >= DAZED_UNCONSCIOUS and not def["statuses"]["killed"]:
		def["statuses"]["unconscious"] = true

# Resolve a down: fatal or knockout, honouring armour nonlethal conversion.
static func _resolve_down(cs: Dictionary, def: Dictionary, lethal: bool,
		weapon_class: String, no_conversion: bool) -> void:
	if not lethal:
		# nonlethal always knocks out, never kills
		def["hp"] = 0
		def["statuses"]["unconscious"] = true
		def["statuses"]["killed"] = false
		return
	var is_heavy = (weapon_class == "heavy")
	var executing = def["statuses"]["unconscious"] and not def["statuses"]["killed"]
	# executing (deliberate finish on an already-downed target) is always lethal,
	# and heavy weapons ignore armour nonlethal conversion (§5.2).
	var conv = def["armour"]["nonlethal"] and not no_conversion and not is_heavy and not executing
	var rate := 1.0
	if conv:
		rate = 0.0
	elif executing:
		rate = 1.0
	else:
		rate = down_fatal_rate(def["weapon"])
	if _roll(cs, "down_" + str(def["id"]) + "_" + str(cs["tick"])) < rate:
		def["hp"] = 0
		def["statuses"]["unconscious"] = false
		def["statuses"]["killed"] = true
	else:
		def["hp"] = 0
		def["statuses"]["unconscious"] = true
		def["statuses"]["killed"] = false

# =============================================================================
# ATTEMPTED ATTACK — roll accuracy, then apply damage (deterministic rolls)
# =============================================================================

# One attack-resolution sequence (§5.1). Rolls crit/accuracy/down via the
# per-action combat sub-seed, so the same scripted sequence is reproducible.
static func attack(cs: Dictionary, attacker_id, defender_id, weapon_id: String,
		headshot: bool = false) -> Dictionary:
	var atk = profile(cs, attacker_id) as Dictionary
	var def = profile(cs, defender_id) as Dictionary
	if atk == null or def == null:
		return {"error": "no such entity", "attacker": str(attacker_id), "defender": str(defender_id)}
	var w = WEAPONS[weapon_id]
	var crit_roll := false
	if w["class"] == "heavy" and w.has("critical"):
		crit_roll = _roll(cs, "crit_" + str(attacker_id) + "_" + str(defender_id) + "_" + str(cs["tick"])) < w.get("crit_rate", 0.2)
	var raw = raw_dmg(weapon_id, headshot, crit_roll)
	var res = apply_damage(cs, defender_id, raw["dmg"], w["lethal"], w["class"],
			w.get("no_conversion", false))
	var outcome = {
		"attacker": str(attacker_id), "defender": str(defender_id), "weapon": weapon_id,
		"raw_dmg": raw["dmg"], "headshot": headshot, "critical": raw["critical"],
		"absorbed": res["absorbed"], "to_core": res["to_core"],
		"hp_after": def["hp"], "downed": res["downed"],
		"result": null,
	}
	if res["downed"]:
		_resolve_down(cs, def, w["lethal"], w["class"], w.get("no_conversion", false))
		outcome["result"] = "killed" if def["statuses"]["killed"] else "ko"
	# heavy suppressive fire degrades cover (§5.1): stack suppression on the defender
	if w["class"] == "heavy":
		def["statuses"]["suppression"] += 1
	cs["tick"] += 1
	return outcome

# =============================================================================
# SUPPRESSION & COVER (§5.1)
# =============================================================================

static func add_suppression(cs: Dictionary, npc_id, amount: int) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c != null:
		c["statuses"]["suppression"] += amount

# Stack daze (§5.3): stun compounds and reaches unconsciousness at DAZED_UNCONSCIOUS.
static func add_daze(cs: Dictionary, npc_id, stacks: int) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c == null or c["statuses"]["killed"]:
		return
	c["statuses"]["dazed"] = maxi(0, c["statuses"]["dazed"] + stacks)
	if c["statuses"]["dazed"] >= DAZED_UNCONSCIOUS:
		c["statuses"]["unconscious"] = true

# Hit probability in [0.05, 0.98] from accuracy factors (§5.1): proficiency,
# range, aim, movement, cover, cyberware/skill, suppression. Pure function.
static func hit_chance(cs: Dictionary, attacker_id, weapon_id: String, range_m: float,
		attacker_moving: bool, defender_cover: bool, defender_suppressed: bool,
		skill: float = 0.0) -> float:
	var atk = profile(cs, attacker_id) as Dictionary
	if atk == null:
		return 0.05
	var w = WEAPONS[weapon_id]
	var prof = atk["skills"].get(str(w["class"]), 0.5)
	var base := 0.5
	base += (prof - 0.5) * 0.4            # ±0.2 at full skill
	if range_m > effective_range(weapon_id):
		base -= 0.4                        # beyond effective range
	if attacker_moving:
		base -= 0.3                        # firing on the move
	if defender_cover:
		base -= 0.35                       # solid cover
		if defender_suppressed and w["class"] == "heavy":
			base -= 0.2                    # heavy fire degrades cover (§5.1)
	base += (skill - 0.5) * 0.2            # general character skill
	var cb := 0.0                          # cyberware multi-skill enhancement
	for k in atk["skills"].keys():
		cb += atk["skills"][k] - 0.5
	if cb > 0:
		base += 0.02 * cb
	return clampf(base, 0.05, 0.98)

# Roll the hit using the deterministic combat stream.
static func attempt_hit(cs: Dictionary, attacker_id, defender_id, weapon_id: String,
		range_m: float, attacker_moving: bool, defender_cover: bool,
		defender_suppressed: bool, skill: float = 0.0) -> bool:
	var p = hit_chance(cs, attacker_id, weapon_id, range_m, attacker_moving,
			defender_cover, defender_suppressed, skill)
	return _roll(cs, "hit_" + str(attacker_id) + "_" + str(defender_id) + "_" + str(cs["tick"])) < p

# =============================================================================
# STATUS EFFECTS (§5.3) — schedules are pure; resolution uses deterministic RNG
# =============================================================================

# ---- poison -----------------------------------------------------------------

static func poison(cs: Dictionary, npc_id, duration_days: int = 1) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return
	c["statuses"]["poison_days"] += duration_days
	var m = max_hp(cs, npc_id)
	if c["hp"] > m:
		c["hp"] = m

static func cure_poison(cs: Dictionary, npc_id) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c != null:
		c["statuses"]["poison_days"] = 0
		_recompute_max(cs, npc_id)

static func poison_max_reduction(days: int) -> int:
	return days

static func poison_death_chance() -> float:
	return 0.5 # §5.3: 50% death / 50% unconscious survival at zero max hp

static func poison_death_roll(cs: Dictionary, npc_id) -> bool:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return false
	if _raw_max(c) > 0:
		return false
	if c["statuses"]["poison_rolled"]:
		return c["statuses"]["killed"]
	var dead = _roll(cs, "poison_dead_" + str(npc_id) + "_" + str(cs["tick"])) < 0.5
	c["statuses"]["poison_rolled"] = true
	c["statuses"]["killed"] = dead
	c["statuses"]["unconscious"] = not dead
	return dead

# ---- burn -------------------------------------------------------------------

# Pure schedule: number of 1-damage ticks in `elapsed`.
static func burn_ticks(elapsed: float) -> int:
	return int(elapsed / BURN_INTERVAL)

static func burn_extinguish_chance(elapsed: float) -> float:
	if elapsed >= 120.0:
		return 1.0
	if elapsed >= 100.0:
		return 0.75
	if elapsed >= 60.0:
		return 0.5
	return 0.0

static func ignite(cs: Dictionary, npc_id) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c != null:
		c["statuses"]["burning"] = true
		c["statuses"]["burn_elapsed"] = 0.0
		c["statuses"]["burn_next"] = BURN_INTERVAL
		c["statuses"]["burn_idx"] = 0

static func extinguish(cs: Dictionary, npc_id) -> void: # water / patted out
	var c = profile(cs, npc_id) as Dictionary
	if c != null:
		c["statuses"]["burning"] = false

static func advance_burn(cs: Dictionary, npc_id, delta_seconds: float) -> Dictionary:
	var c = profile(cs, npc_id) as Dictionary
	if c == null or not c["statuses"]["burning"]:
		return {}
	var st = c["statuses"]
	var out = {"damage": 0, "extinguished": false}
	st["burn_elapsed"] += delta_seconds
	# damage tick every 30s
	while st["burn_elapsed"] >= st["burn_next"]:
		st["burn_next"] += BURN_INTERVAL
		deal_burn(c, 1)
		out["damage"] += 1
	# self-extinguish schedule
	while st["burn_idx"] < BURN_SCHEDULE.size() and st["burn_elapsed"] >= BURN_SCHEDULE[st["burn_idx"]][0]:
		var p = BURN_SCHEDULE[st["burn_idx"]][1]
		st["burn_idx"] += 1
		if p > 0.0:
			if _roll(cs, "ext_" + str(npc_id) + "_" + str(cs["tick"])) < p:
				out["extinguished"] = true
				st["burning"] = false
				break
	return out

# burn damage: bypasses armour.absorption, consumes armour.extra_hp before health.
static func deal_burn(c: Dictionary, raw: int) -> void:
	var remaining = raw
	if c["temp_prot"] > 0:
		var t = min(remaining, c["temp_prot"]); c["temp_prot"] -= t; remaining -= t
	if c["armour"]["extra_hp"] > 0:
		var e = min(remaining, c["armour"]["extra_hp"]); c["armour"]["extra_hp"] -= e; remaining -= e
	c["hp"] = maxi(0, c["hp"] - remaining)

# ---- electrical -------------------------------------------------------------

static func electrify(cs: Dictionary, npc_id) -> void:
	var c = profile(cs, npc_id) as Dictionary
	if c != null:
		c["statuses"]["electrified"] = true
		c["statuses"]["electro_elapsed"] = 0.0
		c["statuses"]["electro_next"] = BURN_INTERVAL

static func advance_electrical(cs: Dictionary, npc_id, delta_seconds: float) -> Dictionary:
	var c = profile(cs, npc_id) as Dictionary
	if c == null or not c["statuses"]["electrified"]:
		return {}
	var st = c["statuses"]
	var out = {"damage": 0}
	st["electro_elapsed"] += delta_seconds
	while st["electro_elapsed"] >= st["electro_next"]:
		st["electro_next"] += BURN_INTERVAL
		# bypasses armour, hits temp_prot then core; never stuns (§5.3)
		var remaining = 1
		if c["temp_prot"] > 0:
			var t = min(remaining, c["temp_prot"]); c["temp_prot"] -= t; remaining -= t
		c["hp"] = maxi(0, c["hp"] - remaining)
		out["damage"] += 1
	return out

# =============================================================================
# HEALING & REPAIR (§5.2 / §5.3)
# =============================================================================

static func heal(cs: Dictionary, npc_id, amount: int) -> int:
	var c = profile(cs, npc_id) as Dictionary
	if c == null or amount <= 0:
		return 0
	var m = max_hp(cs, npc_id)
	var before = c["hp"]
	c["hp"] = min(m, c["hp"] + amount)
	return c["hp"] - before

# One medical kit: cure poison if present, else heal 1 core hp (§5.3).
static func medical_kit(cs: Dictionary, npc_id) -> String:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return "none"
	if c["statuses"]["poison_days"] > 0:
		cure_poison(cs, npc_id)
		return "cured_poison"
	heal(cs, npc_id, 1)
	return "healed"

# Armour repair kit restores exactly one absorption point (§5.2).
static func armour_repair_kit(cs: Dictionary, npc_id) -> int:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return 0
	var cfg = ARMOUR[c["armour"]["tier"]]
	if c["armour"]["absorption"] >= cfg["max_absorb"]:
		return 0
	c["armour"]["absorption"] += 1
	return c["armour"]["absorption"]

# Cyber repair kit/dock restores one temporary-protection point (§5.2).
static func cyber_repair(cs: Dictionary, npc_id) -> int:
	var c = profile(cs, npc_id) as Dictionary
	if c == null:
		return 0
	c["temp_prot"] += 1
	return c["temp_prot"]

# =============================================================================
# §6 MEDICINE / ARMOUR-REPAIR / CYBERWARE-REPAIR — TIME REDUCTION (opt-in)
# These skills primarily *reduce time*, not per-kit quantity (§6). Given a base
# duration and an actor's talents, the talent level shortens it deterministically
# (no RNG), mirroring Search's talent*search-time reduction: reduced = base *
# (1 - 0.5*talent), floored at 0.25*base. The instant kit calls above are
# unchanged; call these when a time budget is in play.
# =============================================================================
static func kit_time(actor_talents: Dictionary, skill: String, base_hours: float) -> float:
	var t = float(actor_talents.get(skill, 0.5))
	var factor = clampf(1.0 - 0.5 * t, 0.25, 1.0)
	return base_hours * factor

# =============================================================================
# EXPLOSIONS (§5.1) — fixed damage, no falloff; heavy chains
# =============================================================================

static func blast_radius(weapon_id: String) -> float:
	return WEAPONS[weapon_id].get("radius", 0.0)

static func blast_damage(weapon_id: String) -> int:
	return WEAPONS[weapon_id]["dmg"]

static func is_chainable(weapon_id: String) -> bool:
	return WEAPONS[weapon_id].get("chain", false)

# Detonate: apply fixed damage (§5.1: no distance falloff) to every target id in
# `affected`. Returns per-target results.
static func detonate(cs: Dictionary, weapon_id: String, affected: Array) -> Array:
	var dmg = blast_damage(weapon_id)
	var results := []
	for tid in affected:
		var res = apply_damage(cs, tid, dmg, true, "explosion", true)
		var c = profile(cs, tid) as Dictionary
		results.append({"target": str(tid), "dmg": dmg, "to_core": res["to_core"],
				"downed": res["downed"],
				"result": "killed" if (c != null and c["statuses"]["killed"]) else
					("ko" if res["downed"] else "hit")})
	return results

# Chain: a heavy/explosive hit may detonate nearby explosives (§5.1). Deterministic.
static func maybe_chain(cs: Dictionary, weapon_id: String, chain_targets: Array) -> Array:
	if not is_chainable(weapon_id):
		return []
	var out := []
	for tid in chain_targets:
		var c = profile(cs, tid) as Dictionary
		if c == null:
			continue
		if _roll(cs, "chain_" + weapon_id + "_" + str(tid) + "_" + str(cs["tick"])) < 0.75:
			out.append({"target": str(tid), "chain_weapon": c.get("weapon", "grenade")})
	return out

# =============================================================================
# TIME ADVANCE — status schedules advance in-world (§5.3)
# =============================================================================

static func advance_time(cs: Dictionary, delta_seconds: float) -> void:
	var sec = float(int(delta_seconds))
	for n in cs["npcs"]:
		var c = profile(cs, n["id"]) as Dictionary
		if c == null:
			continue
		var st = c["statuses"]
		if st["burning"]:
			advance_burn(cs, n["id"], sec)
		if st["electrified"]:
			advance_electrical(cs, n["id"], sec)
		# dazed + suppression decay
		if st["dazed"] > 0:
			st["dazed"] = maxi(0, st["dazed"] - int(sec / DAZED_RECOVER_SECS))
		if st["suppression"] > 0:
			st["suppression"] = maxi(0, st["suppression"] - int(sec / SUPPRESS_RECOVER_SECS))
		cs["tick"] += 1
