# core/Locks.gd — mechanical / electronic locks + the access gate (M9).
#
# §6 "Search, Lockpicking, Hacking... mechanical vs electronic... some unlock on
# power loss, others retain their lock; high-sec doors have BOTH bolts...
# Tampering permanently degrades locks (unrepairable, replace only; intact units
# reusable). Access must precede search."
#
# A "lock" is a bolt dict (mechanical | electronic | both = a door with two
# bolts). `open(ss, container, ...)` resolves the container's lock through the
# universal Skills resolver and, on success, sets container["accessed"] = true so
# Search.gd will let you search it. Noise/alertness returned for the Awareness
# layer to consume; repeated intrusions flag "alerted" (§6 network alertness).

extends RefCounted

static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

const MECH_TALENT := "lockpicking"
const ELEC_TALENT := "hacking"
const BRUTE_TALENT := "strength"

# --- lock construction -------------------------------------------------------

static func mech(security: float = 0.3, reinforced: bool = false, durability: int = 3, powered: bool = true) -> Dictionary:
	return {"type": "mechanical", "security": security, "reinforced": reinforced,
		"powered": powered, "durability": durability, "opened": false, "broken": false}

static func elec(security: float = 0.3, reinforced: bool = false, powered: bool = true) -> Dictionary:
	return {"type": "electronic", "security": security, "reinforced": reinforced,
		"powered": powered, "opened": false, "broken": false}

# High-sec door: a mechanical bolt AND an electronic bolt both must open.
static func both(security: float = 0.3, reinforced: bool = false, powered: bool = true, durability: int = 3) -> Dictionary:
	return {"type": "both", "bolts": {
		"mechanical": mech(security, reinforced, durability, powered),
		"electronic": elec(security, reinforced, powered)}}

# A power cut unlocks a fail-safe lock unless it is reinforced (§6).
static func _power_opened(lock: Dictionary) -> bool:
	return not lock.get("reinforced", false) and lock.get("powered", true) == false

# --- bolt attempts (each resolves through the universal check) ---------------

# Mechanical: power-loss bypass, else pick. Critical fail breaks the pick + noise.
static func pick(ss: Dictionary, lock: Dictionary, talents: Dictionary, actor_key: String,
		context: String = "pick") -> Dictionary:
	if lock.get("broken", false):
		return {"opened": false, "method": "destroyed", "noise": 0.0}
	if _power_opened(lock):
		lock["opened"] = true
		return {"opened": true, "method": "power_loss", "noise": 0.0}
	var res = _skills().resolve(ss["seed"], talents, MECH_TALENT, lock["security"], actor_key, context)
	if res["success"]:
		lock["opened"] = true
		var noise = 0.1
		if res["rank"] == "critical_fail":
			noise = 0.5  # loud failure, snapped pick
		elif res["rank"] == "fail":
			noise = 0.2
		return {"opened": true, "method": "picked", "noise": noise}
	# failed pick
	if res["rank"] == "critical_fail":
		return {"opened": false, "method": "picked_fail", "broke_pick": true, "noise": 0.5}
	return {"opened": false, "method": "picked_fail", "broke_pick": false, "noise": 0.15}

# Mechanical: brute force (Strength). Costs durability, is loud.
static func brute(ss: Dictionary, lock: Dictionary, talents: Dictionary, actor_key: String,
		context: String = "brute") -> Dictionary:
	if lock.get("broken", false):
		return {"opened": false, "method": "destroyed", "noise": 0.0}
	if _power_opened(lock):
		lock["opened"] = true
		return {"opened": true, "method": "power_loss", "noise": 0.0}
	var diff = lock["security"] + 0.1 * float(lock.get("durability", 1))
	var res = _skills().resolve(ss["seed"], talents, BRUTE_TALENT, diff, actor_key, context)
	if res["success"]:
		lock["opened"] = true
		lock["durability"] = maxi(0, lock.get("durability", 1) - 1)
		return {"opened": true, "method": "brute", "noise": 0.6, "damaged": true}
	return {"opened": false, "method": "brute_fail", "noise": 0.5}

# Electronic: power-loss bypass or hack. Failed/hacked intrusion alerts the net.
static func hack(ss: Dictionary, lock: Dictionary, talents: Dictionary, actor_key: String,
		context: String = "hack") -> Dictionary:
	if lock.get("broken", false):
		return {"opened": false, "method": "destroyed", "noise": 0.0}
	if _power_opened(lock):
		lock["opened"] = true
		return {"opened": true, "method": "power_loss", "noise": 0.0}
	var res = _skills().resolve(ss["seed"], talents, ELEC_TALENT, lock["security"], actor_key, context)
	if res["success"]:
		lock["opened"] = true
		# repeated intrusion raises network alertness (§6)
		return {"opened": true, "method": "hack", "noise": 0.3, "alerted": true}
	if res["rank"] == "critical_fail":
		return {"opened": false, "method": "hack_fail", "noise": 0.7, "alerted": true}
	return {"opened": false, "method": "hack_fail", "noise": 0.2, "alerted": true}

# Try the sensible methods in order for one bolt: power -> pick/hack -> brute.
static func _attempt(ss: Dictionary, lock: Dictionary, talents: Dictionary, actor_key: String,
		context: String) -> Dictionary:
	if lock["type"] == "electronic":
		return hack(ss, lock, talents, actor_key, context)
	# mechanical
	var p = pick(ss, lock, talents, actor_key, context)
	if p["opened"]:
		return p
	# pick failed (or broke the pick) -> force it
	return brute(ss, lock, talents, actor_key, context + "_brute")

# --- container-level open (the access gate) ----------------------------------

# Open a container's lock. A container has "lock" (a bolt dict) and "accessed".
# Returns {opened, method, noise, alerted, bolts(both)}. On success sets
# container["accessed"] = true so Search.gd will permit a search.
static func open(ss: Dictionary, container: Dictionary, talents: Dictionary, actor_key: String,
		context: String = "lock") -> Dictionary:
	var lock = container.get("lock")
	if lock == null:
		container["accessed"] = true
		return {"opened": true, "method": "unlocked", "noise": 0.0, "alerted": false}

	var out := {"opened": false, "method": "", "noise": 0.0, "alerted": false}
	if lock["type"] == "both":
		var mr = _attempt(ss, lock["bolts"]["mechanical"], talents, actor_key, context)
		var er = _attempt(ss, lock["bolts"]["electronic"], talents, actor_key, context)
		out["bolts"] = {"mechanical": mr, "electronic": er}
		out["opened"] = mr["opened"] and er["opened"]
		out["method"] = "both" if out["opened"] else "partial"
		out["noise"] = maxi(mr["noise"], er["noise"])
		out["alerted"] = mr.get("alerted", false) or er.get("alerted", false)
		container["accessed"] = out["opened"]
	else:
		var r = _attempt(ss, lock, talents, actor_key, context)
		out["opened"] = r["opened"]
		out["method"] = r["method"]
		out["noise"] = r["noise"]
		out["alerted"] = r.get("alerted", false)
		container["accessed"] = r["opened"]
	return out

# Is the container currently accessible (opened / no lock)?
static func is_accessible(container: Dictionary) -> bool:
	var lock = container.get("lock")
	if lock == null:
		return true
	return container.get("accessed", false)

# --- tampering (§6: locks permanently degrade, unrepairable, replace only) ----

# Degrade one bolt by one durability point and a touch of security; at 0 it is
# destroyed (needs replacement). Intact-but-empty units can be uninstalled/reused
# by a later module. Returns {degraded, destroyed}.
static func degrade(lock: Dictionary) -> Dictionary:
	var d = maxi(0, lock.get("durability", 1) - 1)
	lock["durability"] = d
	lock["security"] = clampf(lock["security"] - 0.1, 0.0, 1.0)
	if d == 0:
		lock["broken"] = true
		return {"degraded": true, "destroyed": true}
	return {"degraded": true, "destroyed": false}

# Degrade every bolt of a both-lock.
static func degrade_container(container: Dictionary) -> Dictionary:
	var lock = container.get("lock")
	if lock == null:
		return {"degraded": false, "destroyed": false}
	if lock["type"] == "both":
		var r = {"degraded": true, "destroyed": false}
		for b in ["mechanical", "electronic"]:
			r = degrade(lock["bolts"][b])
		return r
	return degrade(lock)
