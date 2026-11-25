# core/Inventory.gd — carrying capacity & overcapacity (M9).
#
# §6 "Strength and cyberware determine personal carrying limit; overcapacity:
# 10% overweight = 10% slower; 100% = immobile." §5.2 "Max carry = Strength
# 15kg + 2kg/point, cyberware +20%, overload cap +10kg."
#
# Pure & deterministic. Strength is read from the player's talent table
# (_skills().skill_value) so cyberware and the strength skill both move the cap —
# this is the only place weight is computed, and movement/stealth/awareness
# draw the penalty from here. All weights provisional/P1 (§12): single constants.

extends RefCounted

static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

const CARRY_BASE_KG := 15.0       # base lift, no strength
const POINTS_PER_TALENT := 10.0   # strength talent 0..1 -> 0..10 points
const KG_PER_POINT := 2.0         # §5.2
const CYBERWARE_BONUS := 0.20     # cyberware +20% (0 if no chrome)
const OVERLOAD_CAP_KG := 10.0     # external overload rig +10kg
const IMMOBILE_RATIO := 2.0       # 100% overweight -> 0 speed

# Strength talent -> lift "points" (0..10 for a 0..1 talent).
static func strength_points(talents: Dictionary) -> int:
	var t = _skills().skill_value(talents, "strength")
	return int(t * POINTS_PER_TALENT)

# Max carry (kg) for a talent table. cyberware_bonus in [0,1]; overload in kg.
static func max_carry(talents: Dictionary, cyberware_bonus: float = CYBERWARE_BONUS,
		overload_kg: float = 0.0) -> float:
	var base = CARRY_BASE_KG + KG_PER_POINT * float(strength_points(talents))
	base *= (1.0 + cyberware_bonus)
	base += overload_kg
	return base

# Fraction of capacity in use (weight / max_carry). >1 means overweight.
static func load_ratio(weight: float, max_carry: float) -> float:
	if max_carry <= 0.0:
		return 1.0
	return weight / max_carry

# Speed multiplier from being overweight. 1.0 at/under cap, 0.9 at 10% over,
# linear down to 0.0 at 100% over (immobile). Pure — no RNG, no skill needed.
static func speed_multiplier(weight: float, max_carry: float) -> float:
	if max_carry <= 0.0:
		return 0.0
	if weight <= max_carry:
		return 1.0
	var over = (weight - max_carry) / max_carry
	return clampf(1.0 - over, 0.0, 1.0)

# Total weight of an item array (each item carries a "weight" number).
static func load_weight(items: Array) -> float:
	var w := 0.0
	for it in items:
		w += float(it.get("weight", 0.0))
	return w
