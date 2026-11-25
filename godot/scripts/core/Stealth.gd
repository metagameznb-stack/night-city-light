# core/Stealth.gd — detection & the stealth read the rest of M9 draws from (M9).
#
# §6 "Stealth... Search noise, witness suppression." Stealth has two jobs here:
#   1. stealth_value(talents, weight, max_carry) — the number Search feeds to the
#      witness-awareness check. Carrying over capacity betrays you (Inventory
#      speed penalty becomes a stealth penalty).
#   2. detection() — a generic actor-against-observer concealment check so
#      ambush/pursuit/escort can reuse the resolver.
# All checks go through _skills().resolve on the skills sub-seed; deterministic.

extends RefCounted

static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

static func _inventory() -> Object:
	return load("res://scripts/core/Inventory.gd")

const _OVERCAP_PENALTY := 0.25  # fully overloaded stealth drops by this much

# Effective stealth talent after overcapacity. weight/max_carry come from
# Inventory; an overloaded searcher is louder. `extra` is caller modifiers.
static func stealth_value(talents: Dictionary, weight: float = 0.0,
		max_carry: float = 0.0, extra: float = 0.0) -> float:
	var base = float(talents.get("stealth", 0.5))
	var ratio = _inventory().load_ratio(weight, max_carry)
	if ratio > 1.0:
		var pen = _OVERCAP_PENALTY * clampf((ratio - 1.0) * 1.0, 0.0, 1.0)
		base -= pen
	return clampf(base + extra, 0.0, 1.0)

# Actor hidden vs observer? `distance_m` is separation; closer = harder to stay
# concealed. observer_talents carries "awareness" (perception). Success == hidden.
static func detection(ss: Dictionary, actor_talents: Dictionary, observer_talents: Dictionary,
		distance_m: float, actor_key: String, context: String = "detect", extra: float = 0.0) -> Dictionary:
	var actor_st = stealth_value(actor_talents)
	var obs = float(observer_talents.get("awareness", 0.5))
	# distance factor: 0 m ~ 1.0 difficulty, 8 m+ ~ 0.0
	var dist = clampf(1.0 - (float(distance_m) / 8.0), 0.0, 1.0)
	var difficulty = dist * (0.4 + obs)   # sharp observer makes it harder
	return _skills().resolve(ss["seed"], actor_talents, "stealth", difficulty, actor_key, context, extra)
