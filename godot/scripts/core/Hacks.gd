# core/Hacks.gd — the hacking layer (M9): data/lore terminals, security devices,
# and utilities control. Three roles, per the design:
#   1. data/lore source     -> terminals reveal extractable content
#   2. security device access-> cameras / electronic sec / alarms (disarm/blind)
#   3. utilities control     -> hack a block's hub to cut DATA to the whole block
#
# Determinism (§2.1): derives its OWN "hacks" sub-seed off the master, so it never
# reshuffles loot/identities/combat. Every roll keys on (device id, context) under
# that sub-seed -> order-independent, byte-reproducible across processes. It never
# MODIFIES Utilities.gd — utilities control is achieved by CALLING its verified
# `propagate` on the caller's own graph (the only lever that works; severing a hub
# comp does NOT cut, and feeds have no `carries`, so the surgical cut strips
# "data" from every link delivering into the block — verified to blind every
# data-dependent device while power-only ones stay lit).

extends RefCounted

# --- tunable constants (PROVISIONAL / P1, §12) -------------------------------

# base hacking difficulty by device kind
const _DIFFICULTY := {
	"terminal": 0.30, "alarm": 0.45, "camera": 0.40,
	"electronic_sec": 0.55, "hub_controller": 0.40,
}
# wealth hardens devices slightly (§6: richer targets are tougher)
const WEALTH_HARDEN := 0.4
# a runner masks their signature when their Stealth check clears this
const DETECTION_DIFFICULTY := 0.35
# alertness tiers (§6: repeated intrusion raises network alertness)
const TIER_QUIET := 0
const TIER_ELEVATED := 1
const TIER_ALERT := 2
const TIER_CRITICAL := 3
# magnitude raised on each present LE npc when a hub is tampered with (§6 enforcement)
const THREAT_MAGNITUDE := 0.30
# damage applied to each data link on a utilities cut; a tech crew / safe time
# reverses it (DATA_REPAIR_PER_HOUR per in-game hour) once exhausted -> data restored
const DATA_CUT_DAMAGE := 3.0
const DATA_REPAIR_PER_HOUR := 1.5

# content tags per tier — the "lore/data/ledger" flavor a terminal yields
const _TAGS := {
	1: ["street_fix", "low_ledger", "gang_tag"],
	2: ["mid_ledger", "corp_memo", "data_cache"],
	3: ["corp_secret", "bounty_lead", "black_market"],
	4: ["netwatch_file", "militech_dir", "planned_op"],
	5: ["urban_legend", "the_contract", "the_breach"],
}

# --- entropy + cross-module loaders (load(), never bare-identify) ------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _skills() -> Object:
	return load("res://scripts/core/Skills.gd")

static func _utilities() -> Object:
	return load("res://scripts/core/Utilities.gd")

static func _awareness() -> Object:
	return load("res://scripts/core/Awareness.gd")

static func _npcs() -> Object:
	return load("res://scripts/core/NPCs.gd")

static func _derive(master: int, label: String) -> int:
	return _sb().derive(master, label)

# --- device registry ---------------------------------------------------------

# Build the device layer. `g` (the Utilities graph, optional) supplies the
# physical cameras + electronic-sec so hacking can act on the real devices.
static func create(city: Dictionary, npc_state: Dictionary, g: Dictionary = {}) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var seed = _derive(master, "hacks")
	var devices := []
	for b in _blocks_sorted(city):
		var bid = b["id"]
		var wealth = b["wealth"]
		devices.append(_terminal(seed, bid, wealth))
		devices.append(_alarm(bid, wealth))
		devices.append(_hub_controller(bid, wealth))
	if g and g.has("device_ids"):
		for did in g["device_ids"]:
			var c = g["comp_by_id"][did]
			if c.get("device") == "camera" or c.get("device") == "electronic_sec":
				devices.append(_sec_device(did, c))
	var by_id := {}
	for d in devices:
		by_id[str(d["id"])] = d
	return {"seed": seed, "devices": devices, "by_id": by_id}

static func _blocks_sorted(city: Dictionary) -> Array:
	var arr = city["blocks"].duplicate()
	arr.sort_custom(func(a, b): return a["id"] < b["id"])
	return arr

static func _difficulty(kind: String, wealth: float) -> float:
	return _DIFFICULTY.get(kind, 0.4) + clampf((wealth - 0.5) * WEALTH_HARDEN, -0.1, 0.2)

static func _terminal(seed: int, bid: int, wealth: float) -> Dictionary:
	var tier = clampi(1 + int(_skills().roll0(seed, "tier_" + str(bid)) * (1 + int(wealth * 4))), 1, 5)
	var pool = _TAGS.get(tier, _TAGS[1])
	var tag = pool[clampi(int(_skills().roll0(seed, "tag_" + str(bid)) * pool.size()), 0, pool.size() - 1)]
	return {"id": "term_" + str(bid), "kind": "terminal", "block_id": bid, "hub_id": "hub_" + str(bid),
		"security": _difficulty("terminal", wealth),
		"content": {"tag": tag, "tier": tier, "value": tier * (1 + int(wealth * 3)) * 50, "kind": "data"},
		"extracted": false, "intrusions": 0, "alert": 0}

static func _alarm(bid: int, wealth: float) -> Dictionary:
	return {"id": "alarm_" + str(bid), "kind": "alarm", "block_id": bid, "hub_id": "hub_" + str(bid),
		"security": _difficulty("alarm", wealth), "triggered": false, "intrusions": 0, "alert": 0}

static func _hub_controller(bid: int, wealth: float) -> Dictionary:
	return {"id": "hubc_" + str(bid), "kind": "hub_controller", "block_id": bid, "hub_id": "hub_" + str(bid),
		"security": _difficulty("hub_controller", wealth), "controlled": false, "intrusions": 0, "alert": 0}

# Wrap a physical device already in the Utilities graph (camera / electronic_sec).
static func _sec_device(did: String, c: Dictionary) -> Dictionary:
	var dt = c["device"]
	var bid = c["block"]
	return {"id": did, "kind": ("camera" if dt == "camera" else "electronic_sec"),
		"block_id": bid, "hub_id": "hub_" + str(bid), "fail_mode": c.get("fail_mode"),
		"security": _difficulty(dt, c.get("wealth", 0.5)),
		"disabled": false, "intrusions": 0, "alert": 0}

# --- the hack action ---------------------------------------------------------

# Hack a device. `g` (Utilities graph) is only needed for hub_controller
# (utilities control). Returns a flat outcome dict the caller consumes.
static func hack(ss: Dictionary, reg: Dictionary, dev_id, runner_talents: Dictionary,
	g: Dictionary = {}, extra: float = 0.0) -> Dictionary:
	var d = reg["by_id"][str(dev_id)]
	if d == null:
		return {"success": false, "error": "no_such_device", "id": str(dev_id)}
	var sseed = int(ss["seed"])
	var diff = float(d.get("security", 0.4))
	var r = _skills().resolve(sseed, runner_talents, "hacking", diff, str(dev_id), "hack", extra)
	var masked = _skills().resolve(sseed, runner_talents, "stealth", DETECTION_DIFFICULTY, str(dev_id), "mask")["success"]
	var out := {"id": str(dev_id), "kind": d["kind"], "rank": r["rank"], "success": r["success"],
		"roll": r["roll"], "silenced": r["success"] and masked, "intrusion_delta": 0, "backlash": false}
	match d["kind"]:
		"terminal": out = _term(d, out, r)
		"alarm": out = eff_alarm(d, out, r)
		"camera": out = _cam(d, out, r)
		"electronic_sec": out = _sec(d, out, r)
		"hub_controller": out = _hub(d, out, r, g)
	_record_intrusion(d, out)
	return out

# --- per-kind effect dispatch ------------------------------------------------

static func _term(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["extracted"] = null
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		out["backlash"] = (r["rank"] == "critical_fail")
		return out
	if d.get("extracted", false):
		out["extracted"] = null
		return out
	var content = d["content"].duplicate(true)
	d["extracted"] = true
	if r["rank"] == "critical":
		content = content.duplicate(true)
		content["hidden"] = {"tag": "hidden_cache", "value": content["value"] * 2, "kind": "lore"}
	out["extracted"] = content
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func eff_alarm(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if r["rank"] == "critical_fail":
		d["triggered"] = true
		out["triggered"] = true
		out["intrusion_delta"] = 2
		out["backlash"] = true
	elif r["rank"] == "fail":
		d["triggered"] = true
		out["triggered"] = true
		out["intrusion_delta"] = 1
	else:
		d["triggered"] = false
		out["triggered"] = false
		out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _cam(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["disabled"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		out["backlash"] = (r["rank"] == "critical_fail")
		return out
	d["disabled"] = true
	out["disabled"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _sec(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["override"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		out["backlash"] = (r["rank"] == "critical_fail")
		return out
	d["disabled"] = true
	out["override"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

# Utilities control — surgical DATA cut, per the design (§6): hacking the block
# hub strips "data" from every link delivering into the block, tagging each with
# damage so a tech crew / safe time can reverse it, then re-propagates. This blinds
# every data-dependent device (cameras, electronic sec, elevators, alarms) while
# power-only devices (street lights, HVAC) stay lit. Power is NOT cut — the
# stealthy netrunner play, not a loud blackout. Reversible via repair_block_data().
static func _hub(d: Dictionary, out: Dictionary, r: Dictionary, g: Dictionary) -> Dictionary:
	var bid = d["block_id"]
	var has_graph = g.has("links") and g.has("comp_by_id")
	if not r["success"]:
		out["cut"] = []
		out["links_severed"] = []
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		out["backlash"] = (r["rank"] == "critical_fail")
		return out
	d["controlled"] = true
	out["controlled"] = true
	if not has_graph:
		out["cut"] = []
		out["links_severed"] = []
		return out
	# snapshot which block data-devices are already up, so we report only what THIS
	# hack newly blinds
	var before := {}
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		if c.get("block") != bid and str(c.get("block")) != str(bid):
			continue
		if c.get("requires", []).has("data"):
			before[did] = c.get("outage", false)
	# sever the block's data path (strip + tag damage), then propagate
	var severed = _sever_block_data(g, bid)
	_utilities().propagate(g)
	# collect newly-blinded data-devices
	var cut := []
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		if c.get("block") != bid and str(c.get("block")) != str(bid):
			continue
		if c.get("requires", []).has("data") and c.get("outage", false) and not before.get(did, false):
			cut.append(did)
	out["cut"] = cut
	out["links_severed"] = severed
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

# Strip "data" from every link delivering into a block and tag each with damage, so
# the cut is tracked and reversible. The base Utilities model can't express a
# data-only cut, so the damage rides a private field and propagate handles the rest.
# Returns the severed link ids.
static func _sever_block_data(g: Dictionary, bid) -> Array:
	var severed := []
	for lk in g["links"]:
		if lk["carries"].has("data") and str(g["comp_by_id"][lk["to"]].get("block")) == str(bid):
			lk["carries"].erase("data")
			lk["_data_damage"] = lk.get("_data_damage", 0.0) + DATA_CUT_DAMAGE
			severed.append(lk["id"])
	return severed

# Reverse a utilities data-cut (§6): a tech crew or safe offscreen time eats the
# tagged damage at DATA_REPAIR_PER_HOUR per in-game hour; once a link's damage is
# exhausted its data path is restored and re-propagation returns power+data to the
# devices it was blinding. Returns the restored link ids.
static func repair_block_data(g: Dictionary, bid, hours) -> Array:
	var restored := []
	for lk in g["links"]:
		if str(g["comp_by_id"][lk["to"]].get("block")) != str(bid):
			continue
		var dmg = lk.get("_data_damage", 0.0)
		if dmg <= 0:
			continue
		lk["_data_damage"] = max(0.0, dmg - DATA_REPAIR_PER_HOUR * hours)
		if lk["_data_damage"] <= 0.0 and not lk["carries"].has("data"):
			lk["carries"].append("data")
			restored.append(lk["id"])
	if restored.size() > 0:
		_utilities().propagate(g)
	return restored

# --- intrusion + network alertness (§6: repeated intrusion raises alertness) -

static func _record_intrusion(d: Dictionary, out: Dictionary) -> void:
	if out["intrusion_delta"] > 0:
		d["intrusions"] = d.get("intrusions", 0) + out["intrusion_delta"]
		d["alert"] = clampi(d["intrusions"], 0, TIER_CRITICAL)

# Aggregate alertness for a block's network (§6). tier>=TIER_ALERT is the signal
# for owner investigation (M7/M6 follow-on).
static func network_alert(reg: Dictionary, block_id) -> Dictionary:
	var total := 0
	var tier := 0
	for d in reg["devices"]:
		if d.get("block_id") == block_id:
			total += d.get("intrusions", 0)
			tier = maxi(tier, d.get("alert", 0))
	return {"block_id": block_id, "intrusions": total, "tier": tier,
		"elevated": tier >= TIER_ELEVATED, "critical": tier >= TIER_ALERT}

# Tampering with a block's utilities hub raises network alertness; once it crosses
# `threshold` the owner dispatches a response — a repair crew (tech team) escorted by
# law-enforcement. The response raises a credible threat on every LE npc present in the
# block (Awareness → investigate/confront via response_for), dispatches the tech crew,
# and files an owner report + clue (§2.2) so the trail persists after witnesses despawn.
# Deterministic and injectable: takes the hack registry, the awareness state, and the
# full NPC state. `dispatched` is false while alertness is below threshold.
static func dispatch_response(hreg: Dictionary, st: Dictionary, npc_state: Dictionary,
	block_id, threshold: int = TIER_ALERT) -> Dictionary:
	var net = network_alert(hreg, block_id)
	var response := {"block_id": block_id, "tier": net["tier"], "alertness": net["intrusions"],
		"dispatched": false, "escorting": [], "crew": [], "report_id": null, "clue_id": null,
		"reason": ""}
	if net["intrusions"] <= 0 or net["tier"] < threshold:
		response["reason"] = "block alertness " + str(net["intrusions"]) + " below threshold " + str(threshold)
		return response
	# law-enforcement physically present in the block becomes a credible threat
	var le := []
	for k in ["npcs", "ephemerals"]:
		for n in npc_state.get(k, []):
			if str(n.get("block_id")) == str(block_id) and str(n.get("faction", "")).to_lower() == "police":
				if st:
					_awareness().add_threat(st, n["id"], THREAT_MAGNITUDE)
				le.append(str(n["id"]))
	response["escorting"] = le
	# a repair crew is dispatched to restore the cut data path (§6: damage is reversal)
	response["crew"] = [{"role": "tech_team", "purpose": "restore_data",
		"repair_rate": DATA_REPAIR_PER_HOUR}]
	response["dispatched"] = true
	response["reason"] = "hub tamper raised block alertness to tier " + str(net["tier"])
	# persist the owner trail (§2.2) so it survives witness despawn
	if npc_state:
		response["report_id"] = _npcs().add_report(npc_state, {
			"subject_ref": "hubc_" + str(block_id), "block_id": block_id,
			"kind": "hub_tamper", "severity": net["tier"]})
		response["clue_id"] = _npcs().add_clue(npc_state, {
			"subject_ref": "hubc_" + str(block_id), "block_id": block_id,
			"kind": "utilities_tampering", "tier": net["tier"]})
	return response
