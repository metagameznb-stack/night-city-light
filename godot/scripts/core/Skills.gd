# core/Skills.gd — the universal skill system + deterministic resolver (M9).
#
# Skills are the third axis of the world on top of Temperature + Disposition
# (M7). Every §6/§9 verb (search, stealth, locks, driving, trade, medicine,
# repair) is a *skill check* resolved here, so combat, awareness, search and
# locks all speak one language. §2.1 requires the skill RNG to derive from its
# OWN sub-seed ("skills") off the npcs seed, so a search never reshuffles loot /
# identities / combat. Per-action rolls are seeded from (skills_seed, skill,
# actor, context, difficulty, extra) => a scripted search/hack is byte-identical
# across processes, AND order-independent (the same inputs roll the same way no
# matter when they were called).
#
#   var S = load("res://scripts/core/Skills.gd")
#   var ss = S.create(city, npc_state)          # attaches n["talents"], gives ss["seed"]
#   var r  = S.resolve(ss["seed"], player_tal, "search", 0.2, "cabinet_5", "search")
#   # r = {skill,value,difficulty,extra,score,roll,gap,success,rank}
#   # rank: "critical" | "success" | "fail" | "critical_fail"
#
# Talent values live in [0,1] (0.5 = neutral, matches Combat's weapon-skill
# default). Factions/roles get a sparse talents dict; unspecified skills read as
# 0.5. Values marked PROVISIONAL/P1 in §12 (talent spreads, search-time rate,
# carry weights) are tunable constants at the top; change them without touching
# any logic and nothing elsewhere moves.

extends RefCounted

# --- the full skill vocabulary (§6) ------------------------------------------
# Combat weapon proficiencies (small_arms/long_arms/melee/heavy) live in
# Combat.gd's combat.skills and are intentionally NOT here; this set is the
# general-skill layer the resolver serves.
const _ALL_SKILLS := ["search", "stealth", "lockpicking", "hacking", "engineering",
	"driving", "strength", "medicine", "streetwise", "appraisal", "awareness",
	"persuasion", "intimidation", "business", "survival", "athletics", "tactics",
	"reflexes", "biohacking", "weapon_smithing", "demolitions", "pickpocket",
	"evasion", "armour_repair", "cyberware_repair", "charisma"]

const NEUTRAL := 0.5  # default skill value for any talent not in the table

# --- PROVISIONAL talent spreads per faction (P1 balance) ---------------------
# General skills a faction trains in. Combat weapon skill stays in Combat.gd.
const _FACTION_TALENTS := {
	"police":   {"search": 0.65, "awareness": 0.6, "streetwise": 0.30, "stealth": 0.30,
		"hacking": 0.45, "engineering": 0.35, "driving": 0.60, "medicine": 0.65,
		"lockpicking": 0.45, "persuasion": 0.50, "survival": 0.55},
	"corp":     {"search": 0.50, "awareness": 0.50, "streetwise": 0.35, "stealth": 0.35,
		"hacking": 0.55, "engineering": 0.50, "driving": 0.50, "medicine": 0.50,
		"lockpicking": 0.40, "business": 0.60},
	"gang":     {"streetwise": 0.60, "stealth": 0.50, "search": 0.40, "awareness": 0.45,
		"lockpicking": 0.45, "hacking": 0.35, "engineering": 0.40, "driving": 0.55,
		"medicine": 0.30, "survival": 0.55, "intimidation": 0.55},
	"civilian": {"search": 0.40, "streetwise": 0.50, "stealth": 0.40, "awareness": 0.40,
		"driving": 0.50, "medicine": 0.40, "lockpicking": 0.20, "hacking": 0.20,
		"engineering": 0.30, "appraisal": 0.40},
}

# Role deltas layered on the faction base (fixers are street-smart, cops
# alert, etc.). Applied after the faction base, clamped to [0,1].
const _ROLE_DELTA := {
	"fixer": {"streetwise": 0.30, "persuasion": 0.30, "appraisal": 0.25, "stealth": 0.10,
		"hacking": 0.15, "search": 0.10, "intimidation": 0.10, "awareness": 0.10, "charisma": 0.15},
	"police officer": {"awareness": 0.10, "medicine": 0.10},
	"corporate security": {"hacking": 0.10, "awareness": 0.10, "stealth": 0.05},
	"gang member": {"survival": 0.10, "intimidation": 0.10, "stealth": 0.05},
	"business owner": {"appraisal": 0.20, "persuasion": 0.10, "charisma": 0.10},
	"warehouse_worker": {"strength": 0.10, "survival": 0.10},
	"resident": {"strength": 0.05},
}

# --- entropy (§2.1) ----------------------------------------------------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _rng() -> Object:
	return load("res://scripts/core/RNG.gd")

static func _derive(master: int, label: String) -> int:
	return _sb().derive(master, label)

# One deterministic float in [0,1). Public so Search/Stealth/Locks can roll the
# same stream without reaching into private combat-style helpers.
static func roll0(master_seed: int, key: String) -> float:
	var s = _rng().new_state(_derive(master_seed, key))
	return _rng().rand_float(s)

# --- talent tables -----------------------------------------------------------

static func _faction_key(fac: String) -> String:
	fac = str(fac).to_lower()
	if fac.begins_with("gang"):
		return "gang"
	if _FACTION_TALENTS.has(fac):
		return fac
	return "civilian"

static func _talents_for(faction: String, role: String, _wealth: float = 0.5) -> Dictionary:
	var base = _FACTION_TALENTS.get(_faction_key(faction), _FACTION_TALENTS["civilian"]).duplicate(true)
	var delta = _ROLE_DELTA.get(str(role), {})
	for k in delta.keys():
		base[k] = clampf(float(base.get(k, NEUTRAL)) + float(delta[k]), 0.0, 1.0)
	return base

# Build an explicit player talent profile (full dict, 0.5 default, overrides win).
static func player_talents(overrides: Dictionary = {}) -> Dictionary:
	var base := {}
	for k in _ALL_SKILLS:
		base[k] = clampf(float(overrides.get(k, NEUTRAL)), 0.0, 1.0)
	return base

# --- attach + lifecycle ------------------------------------------------------

# Attach n["talents"] to every npc + ephemeral AND an optional PLAYER entity,
# exactly the pattern Combat and Awareness use. Mutates npc_state in place;
# returns a skills state whose ["seed"] is the independent "skills" sub-seed
# (§2.1) the resolver rolls from.
#
# `player` is optional and may be:
#   null            -> no player entity (unchanged behaviour)
#   {skill: val,...}-> flat talent overrides; a full 0.5-default profile built
#   {"talents": {...}}|{"id":"p","talents":{...}} -> use as-is
# The resolved profile is stored at npc_state["player"]["talents"].
static func create(city: Dictionary, npc_state: Dictionary, player = null) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var npcs: Array = []
	for k in ["npcs", "ephemerals"]:
		if npc_state.has(k):
			for n in npc_state[k]:
				var role = str(n.get("role", n.get("occupation", "civilian")))
				var fac = str(n.get("faction", "civilian"))
				n["talents"] = _talents_for(fac, role, n.get("wealth", 0.5))
				npcs.append(n)
	# player entity -----------------------------------------------------------
	if player != null and player is Dictionary:
		var player_ent: Dictionary
		if player.has("talents") and player["talents"] is Dictionary:
			player_ent = player.duplicate(true)
		else:
			player_ent = {"talents": player_talents(player)}
		npc_state["player"] = player_ent
	return {"seed": _derive(master, "skills"), "npcs": npcs,
		"player": npc_state.get("player", null)}

# --- skill values & the universal resolver -----------------------------------

# The talent level for a skill (0.5 when the actor has no talent in it).
static func skill_value(talents: Dictionary, skill: String) -> float:
	if talents == null or not talents.has(skill):
		return NEUTRAL
	return clampf(float(talents[skill]), 0.0, 1.0)

# One universal skill check. `difficulty` and `extra` are penalties/bonuses in
# [0,1] folded into the target; the outcome rank (critical/success/fail/
# critical_fail) lets Search/Locks give crit-success loot and crit-fail noise.
# Pure & order-independent: same inputs -> same result, every run.
static func resolve(master_seed: int, talents: Dictionary, skill: String, difficulty: float = 0.0,
	actor_key = "", context: String = "default", extra: float = 0.0) -> Dictionary:
	var value = skill_value(talents, skill)
	var score = clampf(value + extra - difficulty, 0.0, 1.0)
	var key = _key(skill, actor_key, context, difficulty, extra)
	var roll = roll0(master_seed, key)
	var gap = score - roll
	var success = roll < score
	var rank := "critical_fail"
	if gap >= 0.5:
		rank = "critical"
	elif gap >= 0.0:
		rank = "success"
	elif gap >= -0.3:
		rank = "fail"
	return {"skill": skill, "value": value, "difficulty": difficulty, "extra": extra,
		"score": score, "roll": roll, "gap": gap, "success": success, "rank": rank}

# Stable per-action key. Includes int(difficulty*1000)/int(extra*1000) so a
# 0.20 difficulty and a 0.201 difficulty never collide.
static func _key(skill: String, actor_key, context: String, difficulty: float, extra: float) -> String:
	return str(skill) + "|" + str(actor_key) + "|" + str(context) + \
		"|" + str(int(difficulty * 1000)) + "|" + str(int(extra * 1000))
