# core/Hacks.gd — the hacking layer (M9).
#
# Security is DISTRIBUTED across local control points (§6, §18):
#
#   COMPUTERS are the hackable access points, placed by the design's rules:
#       * one per residential APARTMENT  -> the resident's own security
#       * one per BUILDING               -> the building's external security
#       * one per FLOOR of a police / corp OFFICE -> that floor's security
#       * one per GANG HQ                -> the whole HQ (gangs field more hands)
#     Hacking a computer breaches it (a detection roll); on first successful
#     access it yields the world-event data stored there and reveals the list of
#     governed devices, each with its control icon.
#
#   DEVICES are the physical/security hardware, each with a CONTROL icon that
#     makes sense for it (camera -> disarm feed, electronic_sec -> override,
#     alarm -> disarm/trip, street_light -> toggle, elevator -> call/disable,
#     apartment entry -> unlock, server -> extract, hub -> cut data). Using an
#     icon is a "talk" -> a detection roll on the device's governing computer.
#     There is NO browser: every device is directly actionable via its icon.
#
# Detection: a clean masked breach or track logs nothing; a failed or unmasked
# "talk" logs an intrusion on the governing computer; intrusions compound; once
# a computer hits alert tier dispatch_response fires (the governing faction's
# present NPCs become a threat, a tech crew is dispatched, an owner trail is
# filed). Gang HQs field more responders (more manpower).
#
# Determinism (§2.1): derives its own "hacks" sub-seed; every roll keys on
# (id, context, roll) under it => order-independent, byte-reproducible. It never
# modifies Utilities.gd; utilities control is achieved by CALLING propagate.

extends RefCounted

# --- tunable constants -------------------------------------------------------

# base hacking difficulty by device kind (a control icon's security)
const _DIFFICULTY := {
	"terminal": 0.30, "alarm": 0.45, "camera": 0.40,
	"electronic_sec": 0.55, "hub_controller": 0.40,
	"lights": 0.20, "elevator": 0.35, "entry": 0.30, "server": 0.45,
}
# wealth hardens devices slightly (§6: richer targets are tougher)
const WEALTH_HARDEN := 0.4
# a runner masks their signature when their Stealth check clears this
const DETECTION_DIFFICULTY := 0.35
# alertness tiers (§6)
const TIER_QUIET := 0
const TIER_ELEVATED := 1
const TIER_ALERT := 2
const TIER_CRITICAL := 3
# magnitude raised on each present faction npc when a control point is tampered (§6)
const THREAT_MAGNITUDE := 0.30
# damage applied to each data link on a utilities cut; a tech crew / safe time
# reverses it (DATA_REPAIR_PER_HOUR per in-game hour) once exhausted
const DATA_CUT_DAMAGE := 3.0
const DATA_REPAIR_PER_HOUR := 1.5

# control icon (verb) per device kind
const _CONTROL := {
	"camera": "disarm_feed", "electronic_sec": "override",
	"alarm": "disarm", "lights": "toggle", "elevator": "call",
	"entry": "unlock", "server": "extract", "hub_controller": "cut_data",
}

# content tags per tier — the world-event/lore/ledger flavor a computer yields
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

# Build the computer + device layer.
#   city      Topology (always).
#   npc_state full npc state (seed + response dispatch target).
#   g         the Utilities graph (optional): supplies the physical cameras /
#             electronic-sec / elevators / street-lights so hacking has a real
#             lever. When absent only the legacy logical devices are built.
#   buildings Buildings.generate output (optional): when present, the computer
#             governance layer is built (building / apartment / floor / gang-HQ).
#             When absent, the legacy per-block devices are returned unchanged so
#             UIState / older harness callers keep working.
static func create(city: Dictionary, npc_state: Dictionary, g: Dictionary = {},
		buildings: Array = []) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	var seed = _derive(master, "hacks")
	var devices := []
	var computers := []

	# legacy per-block control devices (ALWAYS present, backward compatible)
	for b in _blocks_sorted(city):
		devices.append(_hub_controller(b["id"], b["wealth"]))
		if buildings.size() == 0:
			# legacy alarm fallback (buildings case gets a governed per-building alarm)
			devices.append(_alarm(b["id"], b["wealth"]))

	# physical devices from the graph (camera / e-sec / elevator / street_light)
	var phys := _phys_from_graph(g)
	for p in phys:
		devices.append(p)

	# governance layer: computers + (when buildings given) device assignment
	if buildings.size() > 0:
		for b in _buildings_sorted(buildings):
			_build_computers(seed, b, phys, computers, devices)
	else:
		# legacy: phys devices are hackable directly, ungoverned
		for p in phys:
			p["governed_by"] = null
			p["control"] = _CONTROL.get(p["kind"], p["kind"])

	var by_id := {}
	for c in computers:
		by_id[str(c["id"])] = c
	for d in devices:
		by_id[str(d["id"])] = d
	return {"seed": seed, "computers": computers, "devices": devices, "by_id": by_id}

static func _blocks_sorted(city: Dictionary) -> Array:
	var arr = city["blocks"].duplicate()
	arr.sort_custom(func(a, b): return a["id"] < b["id"])
	return arr

static func _phys_from_graph(g: Dictionary) -> Array:
	var out := []
	if not (g and g.has("device_ids")):
		return out
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		var dt = c.get("device")
		if dt != "camera" and dt != "electronic_sec" and dt != "elevator" and dt != "street_light":
			continue
		var wealth = float(c.get("wealth", 0.5))
		out.append({"id": did, "kind": dt, "block_id": int(c.get("block", 0)),
			"building": c.get("building"), "security": _difficulty(dt, wealth),
			"fail_mode": c.get("fail_mode"), "graph_id": did, "wealth": wealth,
			"governed_by": null, "control": _CONTROL.get(dt, dt),
			"disabled": false, "triggered": false, "unlocked": false,
			"on": true, "intrusions": 0, "alert": 0})
	return out

static func _difficulty(kind: String, wealth: float) -> float:
	return _DIFFICULTY.get(kind, 0.4) + clampf((wealth - 0.5) * WEALTH_HARDEN, -0.1, 0.2)

# --- per-block logical devices (legacy) --------------------------------------

static func _alarm(bid: int, wealth: float) -> Dictionary:
	return {"id": "alarm_" + str(bid), "kind": "alarm", "block_id": bid, "building": null,
		"governed_by": null, "security": _difficulty("alarm", wealth),
		"control": _CONTROL["alarm"], "triggered": false, "intrusions": 0, "alert": 0}

static func _hub_controller(bid: int, wealth: float) -> Dictionary:
	return {"id": "hubc_" + str(bid), "kind": "hub_controller", "block_id": bid, "building": null,
		"governed_by": null, "security": _difficulty("hub_controller", wealth),
		"control": _CONTROL["hub_controller"], "controlled": false,
		"intrusions": 0, "alert": 0}

# --- computer placement (§18) ------------------------------------------------

static func _buildings_sorted(buildings: Array) -> Array:
	var arr = buildings.duplicate()
	arr.sort_custom(func(a, b): return int(str(a["id"]).lstrip("b")) < int(str(b["id"]).lstrip("b")))
	return arr

# Build the computer layer for a building and assign its physical/logical devices
# to the governing computers. Mutates `computers` + `devices`.
static func _build_computers(seed: int, b: Dictionary, phys: Array,
		computers: Array, devices: Array) -> void:
	var bid = b["id"]
	var block = int(b["block_id"])
	var faction = b.get("faction", "")
	var is_hq = b.get("is_hq", false)
	var wealth = float(b.get("wealth", 0.5))
	var zoning = b.get("zoning", "")

	# ---- building computer (external security) — normal & office HQ ----
	var bcomp := {"id": "comp_b" + str(bid), "kind": "computer", "scope": "building",
		"block_id": block, "building": bid, "floor": null, "governance": "external",
		"faction": (faction if str(faction) != "" else "residential"),
		"is_hq": is_hq, "manpower": 1.0, "devices": [], "difficulty": _difficulty("terminal", wealth),
		"data": null, "accessed": false, "intrusions": 0, "alert": 0}

	var floor_comps: Array = []
	var gang_comp: Dictionary = {}

	if is_hq and (faction == "corp" or faction == "police"):
		# ---- per-floor computers (police / corp office) ----
		for f in b["floors"]:
			floor_comps.append({"id": "comp_f" + str(bid) + "_" + str(f["level_index"]),
				"kind": "computer", "scope": "floor", "block_id": block, "building": bid,
				"floor": f["level_index"], "governance": "interior", "faction": faction,
				"is_hq": true, "manpower": 1.0, "devices": [],
				"difficulty": _difficulty("electronic_sec", wealth),
				"data": null, "accessed": false, "intrusions": 0, "alert": 0})
	elif is_hq and faction == "gang":
		# ---- single HQ computer for the whole gang block (more manpower) ----
		gang_comp = {"id": "comp_g" + str(bid), "kind": "computer", "scope": "hq",
			"block_id": block, "building": bid, "floor": null, "governance": "hq",
			"faction": "gang", "is_hq": true, "manpower": 2.0, "devices": [],
			"difficulty": _difficulty("electronic_sec", wealth),
			"data": null, "accessed": false, "intrusions": 0, "alert": 0}

	# ---- assign physical devices to a governing computer ----
	var top_fc = floor_comps[-1] if floor_comps.size() > 0 else null
	var ground_fc = floor_comps[0] if floor_comps.size() > 0 else null
	var fc_idx := 0
	for p in phys:
		if gang_comp.size() > 0:
			# gang: one computer controls the whole HQ
			gang_comp["devices"].append(p["id"])
			p["governed_by"] = gang_comp["id"]
		elif is_hq and (faction == "corp" or faction == "police"):
			# camera watches from above -> top floor; e-sec guards entry floors
			# (round-robin across floors); external lights + elevator stay on the
			# building computer (external security).
			if str(p["kind"]) == "camera" and top_fc.size() > 0:
				top_fc["devices"].append(p["id"])
				p["governed_by"] = top_fc["id"]
			elif str(p["kind"]) == "electronic_sec":
				var gfc = floor_comps[fc_idx % floor_comps.size()]
				fc_idx += 1
				gfc["devices"].append(p["id"])
				p["governed_by"] = gfc["id"]
			elif str(p["kind"]) == "street_light" or str(p["kind"]) == "elevator":
				bcomp["devices"].append(p["id"])
				p["governed_by"] = bcomp["id"]
		else:
			# normal building: building computer governs everything (external security)
			bcomp["devices"].append(p["id"])
			p["governed_by"] = bcomp["id"]

	# ---- register the computers ----
	if gang_comp.size() > 0:
		computers.append(gang_comp)  # gang HQ: single computer, no separate building one
	else:
		computers.append(bcomp)
		for fc in floor_comps:
			computers.append(fc)

	# ---- logical alarm(s) ----
	if is_hq and (faction == "corp" or faction == "police"):
		# per-floor security panel — guarantees each floor computer governs a real
		# device; the panel is what a player toggles for that floor's security.
		for f in b["floors"]:
			var fp = _alarm(block, wealth)
			fp["kind"] = "floor_panel"
			fp["floor"] = f["level_index"]
			fp["governed_by"] = null
			fp["control"] = "security_panel"
			devices.append(fp)
			for fc in floor_comps:
				if fc["floor"] == f["level_index"]:
					fc["devices"].append(fp["id"])
					fp["governed_by"] = fc["id"]
					break
	else:
		# single alarm governed by the governing computer
		var alarm_owner = gang_comp if gang_comp.size() > 0 else bcomp
		var alarm = _alarm(block, wealth)
		alarm["building"] = bid
		devices.append(alarm)
		alarm_owner["devices"].append(alarm["id"])
		alarm["governed_by"] = alarm_owner["id"]

	# ---- apartment computers + per-apartment entry devices (residential) ----
	if zoning == "residential":
		for f in b["floors"]:
			for r in f["rooms"]:
				if r.get("type") != "bedroom":
					continue
				var aid = "comp_a" + str(bid) + "_" + str(f["level_index"]) + "_" + str(r["id"])
				var ent_id = "ent" + str(bid) + "_" + str(f["level_index"]) + "_" + str(r["id"])
				var entry = {"id": ent_id, "kind": "entry", "block_id": block, "building": bid,
					"floor": f["level_index"], "apartment": r["id"],
					"governed_by": aid, "security": _difficulty("entry", wealth),
					"control": _CONTROL["entry"], "unlocked": false,
					"intrusions": 0, "alert": 0}
				devices.append(entry)
				computers.append({"id": aid, "kind": "computer", "scope": "apartment",
					"block_id": block, "building": bid, "floor": f["level_index"],
					"apartment": r["id"], "governance": "residential", "faction": "residential",
					"is_hq": false, "manpower": 1.0, "devices": [ent_id],
					"difficulty": _difficulty("terminal", wealth),
					"data": null, "accessed": false, "intrusions": 0, "alert": 0})

# --- the hack action ---------------------------------------------------------

# Hack a computer (breach + yield data + reveal governed devices) or a device
# (use its control icon). `g` is only needed by hub_controller (utilities cut).
static func hack(ss: Dictionary, reg: Dictionary, target, runner_talents: Dictionary,
	g: Dictionary = {}, extra: float = 0.0) -> Dictionary:
	var d = reg["by_id"][str(target)]
	if d == null:
		return {"success": false, "error": "no_such_device", "id": str(target)}
	if d["kind"] == "computer":
		return _hack_computer(ss, reg, d, runner_talents, extra)
	return _hack_device(ss, reg, d, runner_talents, g, extra)

# --- talk to / use a device's control icon ---------------------------------

static func talk(ss: Dictionary, reg: Dictionary, target, runner_talents: Dictionary,
		extra: float = 0.0) -> Dictionary:
	# an intruder interacts with a device (talks to its control icon / lingers).
	# the device detects unless the intruder is masked (stealth vs detection).
	# a detected talk logs an intrusion on the device's governing computer.
	var d = reg["by_id"][str(target["id"] if target is Dictionary else target)]
	if d == null:
		return {"id": str(target), "detected": false, "intrusion_delta": 0}
	var sseed = int(ss["seed"])
	var diff = float(d.get("security", DETECTION_DIFFICULTY))
	var r = _skills().resolve(sseed, runner_talents, "stealth", diff, str(d["id"]), "talk", extra)
	var masked = _skills().resolve(sseed, runner_talents, "stealth", DETECTION_DIFFICULTY, str(d["id"]), "mask")["success"]
	var delta := 0
	if not r["success"]:
		delta = 2 if r["rank"] == "critical_fail" else 1
	elif not masked:
		delta = 1
	var out := {"id": d["id"], "kind": d["kind"], "detected": delta > 0,
		"intrusion_delta": delta, "roll": r["roll"], "on": d.get("on", false)}
	var gov = d.get("governed_by")
	if gov != null and str(gov) != "":
		var comp = reg["by_id"].get(str(gov), null)
		if comp != null:
			comp["intrusions"] = comp.get("intrusions", 0) + delta
			comp["alert"] = clampi(comp.get("intrusions", 0), 0, TIER_CRITICAL)
	d["intrusions"] = d.get("intrusions", 0) + delta
	d["alert"] = clampi(d.get("intrusions", 0), 0, TIER_CRITICAL)
	return out

# --- breach a computer -------------------------------------------------------

static func _computer_data(seed: int, block: int, wealth: float, scope: String, faction: String) -> Dictionary:
	var tier = clampi(1 + int(_skills().roll0(seed, "cdata_" + str(block)) * (1 + int(wealth * 4))), 1, 5)
	var pool = _TAGS.get(tier, _TAGS[1])
	var tag = pool[clampi(int(_skills().roll0(seed, "ctag_" + str(block)) * pool.size()), 0, pool.size() - 1)]
	return {"tag": tag, "tier": tier, "value": tier * (1 + int(wealth * 3)) * 50,
		"kind": "data", "scope": scope, "faction": faction}

static func _hack_computer(ss: Dictionary, reg: Dictionary, c: Dictionary,
		runner_talents: Dictionary, extra: float) -> Dictionary:
	var sseed = int(ss["seed"])
	var diff = float(c.get("difficulty", 0.4))
	var r = _skills().resolve(sseed, runner_talents, "hacking", diff, str(c["id"]), "hack", extra)
	var masked = _skills().resolve(sseed, runner_talents, "stealth", DETECTION_DIFFICULTY, str(c["id"]), "mask")["success"]
	var out := {"id": c["id"], "kind": "computer", "rank": r["rank"], "success": r["success"],
		"roll": r["roll"], "silenced": r["success"] and masked, "intrusion_delta": 0,
		"devices": [], "data": null}
	# reveal governed devices (each with its control icon + live state)
	for did in c.get("devices", []):
		var dd = reg["by_id"][str(did)]
		if dd == null:
			continue
		out["devices"].append({"id": dd["id"], "kind": dd["kind"],
			"control": dd.get("control", dd["kind"]), "state": _device_state(dd)})
	# first successful access yields the stored world-event data
	if r["success"] and not c.get("accessed", false):
		c["accessed"] = true
		out["data"] = _computer_data(int(ss["seed"]), c["block_id"], float(c.get("wealth", 0.5)),
			str(c.get("scope")), str(c.get("faction")))
	# a breach is noticed if it fails or the runner is unmasked
	var delta := 0
	if not r["success"]:
		delta = 2 if r["rank"] == "critical_fail" else 1
	elif not masked:
		delta = 1
	out["intrusion_delta"] = delta
	if delta > 0:
		c["intrusions"] = c.get("intrusions", 0) + delta
		c["alert"] = clampi(c["intrusions"], 0, TIER_CRITICAL)
	return out

# --- use a device's control icon ---------------------------------------------

static func _hack_device(ss: Dictionary, reg: Dictionary, d: Dictionary,
		runner_talents: Dictionary, g: Dictionary, extra: float) -> Dictionary:
	var sseed = int(ss["seed"])
	var diff = float(d.get("security", 0.4))
	var r = _skills().resolve(sseed, runner_talents, "hacking", diff, str(d["id"]), "hack", extra)
	var masked = _skills().resolve(sseed, runner_talents, "stealth", DETECTION_DIFFICULTY, str(d["id"]), "mask")["success"]
	var out := {"id": d["id"], "kind": d["kind"], "rank": r["rank"], "success": r["success"],
		"roll": r["roll"], "silenced": r["success"] and masked, "intrusion_delta": 0,
		"governed_by": d.get("governed_by"), "control": d.get("control", d["kind"]),
		"on": false}
	match d["kind"]:
		"camera": out = _cam(d, out, r)
		"electronic_sec": out = _sec(d, out, r)
		"alarm": out = eff_alarm(d, out, r)
		"elevator": out = _ev(d, out, r)
		"street_light": out = _lights(d, out, r)
		"entry": out = _entry(d, out, r)
		"server": out = _server(d, out, r)
		"hub_controller": out = _hub(d, out, r, g)
		"terminal": out = _term(d, out, r)
	# attribution: the intrusion is logged on the device's governing computer
	if d.get("governed_by") and not str(d.get("governed_by")).is_empty():
		var comp = reg["by_id"].get(str(d["governed_by"]), null)
		if comp != null:
			comp["intrusions"] = comp.get("intrusions", 0) + out["intrusion_delta"]
			comp["alert"] = clampi(comp.get("intrusions", 0), 0, TIER_CRITICAL)
	# the device also keeps its own counter for block-aggregate alertness
	d["intrusions"] = d.get("intrusions", 0) + out["intrusion_delta"]
	d["alert"] = clampi(d.get("intrusions", 0), 0, TIER_CRITICAL)
	return out

# --- per-kind soft effects ---------------------------------------------------

static func _cam(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["disabled"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["disabled"] = true
	out["disabled"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _sec(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["override"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["disabled"] = true
	out["override"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _ev(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["disabled"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["disabled"] = true
	out["disabled"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _lights(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	# toggling lights is cheap; when masked it is noise-free; it flips ambient light
	if not r["success"]:
		out["on"] = true
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["on"] = not bool(d.get("on", true))
	out["on"] = d["on"]
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _term(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	# a data terminal: a failed hack is a loud intrusion (detected), a masked
	# success is silent.
	if not r["success"]:
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
	out["terminal"] = true
	return out
static func _entry(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["unlocked"] = false
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["unlocked"] = true
	out["unlocked"] = true
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _server(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if not r["success"]:
		out["extracted"] = null
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["extracted"] = true
	out["extracted"] = d.get("_server_content", {"tag": "corp_memo", "kind": "data", "value": 50})
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func eff_alarm(d: Dictionary, out: Dictionary, r: Dictionary) -> Dictionary:
	if r["rank"] == "critical_fail":
		d["triggered"] = true
		out["triggered"] = true
		out["intrusion_delta"] = 2
	elif r["rank"] == "fail":
		d["triggered"] = true
		out["triggered"] = true
		out["intrusion_delta"] = 1
	else:
		d["triggered"] = false
		out["triggered"] = false
		out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

# Utilities control — surgical DATA cut, per the daisy-chain model (§6): hacking
# the block hub strips "data" from every link delivering into the block, tagging
# each with damage so a tech crew / safe time can reverse it, then re-propagates.
# This blinds every data-dependent device (cameras, e-sec, elevators, alarms)
# while power-only devices (street lights, HVAC) stay lit — the stealthy netrunner
# play, not a loud blackout. Reversible via repair_block_data().
static func _hub(d: Dictionary, out: Dictionary, r: Dictionary, g: Dictionary) -> Dictionary:
	var bid = d["block_id"]
	var has_graph = g.has("links") and g.has("comp_by_id")
	if not r["success"]:
		out["cut"] = []
		out["links_severed"] = []
		out["intrusion_delta"] = 2 if r["rank"] == "critical_fail" else 1
		return out
	d["controlled"] = true
	out["controlled"] = true
	if not has_graph:
		out["cut"] = []
		out["links_severed"] = []
		return out
	var before := {}
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		if str(c.get("block")) != str(bid):
			continue
		if c.get("requires", []).has("data"):
			before[did] = c.get("outage", false)
	var severed = _sever_block_data(g, bid)
	_utilities().propagate(g)
	var cut := []
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		if str(c.get("block")) != str(bid):
			continue
		if c.get("requires", []).has("data") and c.get("outage", false) and not before.get(did, false):
			cut.append(did)
	out["cut"] = cut
	out["links_severed"] = severed
	out["intrusion_delta"] = 0 if out["silenced"] else 1
	return out

static func _sever_block_data(g: Dictionary, bid) -> Array:
	var severed := []
	for lk in g["links"]:
		if lk["carries"].has("data") and str(g["comp_by_id"][lk["to"]].get("block")) == str(bid):
			lk["carries"].erase("data")
			lk["_data_damage"] = lk.get("_data_damage", 0.0) + DATA_CUT_DAMAGE
			severed.append(lk["id"])
	return severed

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

# --- device state helpers ----------------------------------------------------

static func _device_state(d: Dictionary) -> Dictionary:
	if d["kind"] == "camera":
		return {"active": not d.get("disabled", false)}
	if d["kind"] == "electronic_sec":
		return {"locked": not d.get("disabled", false)}
	if d["kind"] == "alarm":
		return {"triggered": d.get("triggered", false)}
	if d["kind"] == "lights":
		return {"on": d.get("on", true)}
	if d["kind"] == "elevator":
		return {"active": not d.get("disabled", false)}
	if d["kind"] == "entry":
		return {"unlocked": d.get("unlocked", false)}
	return {}

# --- intrusion + network alertness (§6) --------------------------------------

# Block-aggregate alertness (quiet→elevated→alert→critical). tier>=alert is the
# signal for owner investigation. Kept for the UI hack bar (reads the block).
static func network_alert(reg: Dictionary, block_id) -> Dictionary:
	var total := 0
	var tier := 0
	for d in reg["devices"]:
		if d.get("block_id") == block_id:
			total += d.get("intrusions", 0)
			tier = maxi(tier, d.get("alert", 0))
	return {"block_id": block_id, "intrusions": total, "tier": tier,
		"elevated": tier >= TIER_ELEVATED, "critical": tier >= TIER_ALERT}

# Single control point's alertness (quiet→…→critical). Used for per-computer
# enforcement dispatch.
static func network_alert_point(reg: Dictionary, point_id) -> Dictionary:
	var d = reg["by_id"].get(str(point_id), null)
	if d == null:
		return {"point_id": point_id, "intrusions": 0, "tier": 0,
			"elevated": false, "critical": false}
	var tier = clampi(d.get("alert", 0), 0, TIER_CRITICAL)
	return {"point_id": point_id, "intrusions": d.get("intrusions", 0), "tier": tier,
		"elevated": tier >= TIER_ELEVATED, "critical": tier >= TIER_ALERT}

# Tampering with a control point raises alertness; once it crosses `threshold`
# the governing faction dispatches a response — a credible threat on every one of
# its NPCs present in the point's block (Awareness → investigate/confront via
# response_for), a tech crew, and an owner report + clue (§2.2) so the trail
# persists after witnesses despawn. Gang HQs field more responders. Deterministic
# and injectable: takes the hack registry, the awareness state, the full npc state
# and the control-point id. `dispatched` is false while alertness is below threshold.
static func dispatch_response(hreg: Dictionary, st: Dictionary, npc_state: Dictionary,
	point_id, threshold: int = TIER_ALERT) -> Dictionary:
	var net = network_alert_point(hreg, point_id)
	var comp = hreg["by_id"].get(str(point_id), {})
	var response := {"point_id": str(point_id), "tier": net["tier"], "alertness": net["intrusions"],
		"dispatched": false, "escorting": [], "crew": [], "report_id": null, "clue_id": null,
		"reason": ""}
	if net["intrusions"] <= 0 or net["tier"] < threshold:
		response["reason"] = "control alertness " + str(net["intrusions"]) + " below threshold " + str(threshold)
		return response
	var faction = str(comp.get("faction", "police"))
	var manpower = float(comp.get("manpower", 1.0))
	var block = int(comp.get("block_id", 0))
	# the governing faction's NPCs present in the point's block become credible threats
	for k in ["npcs", "ephemerals"]:
		for n in npc_state.get(k, []):
			if str(n.get("block_id")) != str(block):
				continue
			if str(n.get("faction", "")).to_lower() != faction and not _is_law(faction):
				continue
			if st:
				_awareness().add_threat(st, n["id"], THREAT_MAGNITUDE)
			response["escorting"].append(str(n["id"]))
	# a repair crew is dispatched to restore the cut data path (§6: damage is reversal)
	response["crew"] = [{"role": "tech_team", "purpose": "restore_data",
		"repair_rate": DATA_REPAIR_PER_HOUR, "count": maxi(1, int(manpower))}]
	response["dispatched"] = true
	response["reason"] = "control tamper raised block alertness to tier " + str(net["tier"])
	# persist the owner trail (§2.2) so it survives witness despawn
	if npc_state:
		response["report_id"] = _npcs().add_report(npc_state, {
			"subject_ref": str(point_id), "block_id": block,
			"kind": "control_tamper", "severity": net["tier"], "faction": faction})
		response["clue_id"] = _npcs().add_clue(npc_state, {
			"subject_ref": str(point_id), "block_id": block,
			"kind": "security_tampering", "tier": net["tier"]})
	return response

static func _is_law(faction: String) -> bool:
	return faction == "police" or faction == "corp"
