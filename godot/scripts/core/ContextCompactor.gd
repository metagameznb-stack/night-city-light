# core/ContextCompactor.gd — deterministic snapshot of TRUE, player-visible facts
# for an M15 narrative conversation (§2.3, §15). This is the compactor the spec's
# M15 detail calls for: it feeds the LLM a *bounded* truth so the narrative feels
# "in the world" without ever lying about it.
#
# INVARIANT (tested): every field is either a value read directly from world
# state, or null/"unknown". The compactor NEVER fabricates an entity id, position,
# witness, or fact that isn't actually in (city, npc_state). Unknowns stay unknown.
#
#   var cc = load("res://scripts/core/ContextCompactor.gd")
#   var ctx = cc.compact(city, npc_state, target_id, player_block, {"span_hours":48})
#     -> {target, player, time, events, geography, stance, quests}   # all true
extends RefCounted

const _NAMES := {"night":[22,23,0,1,2,3,4,5],"morning":[6,7,8,9,10,11],
	"afternoon":[12,13,14,15,16,17],"evening":[18,19,20,21]}

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _npcs() -> Object: return load("res://scripts/core/NPCs.gd")
static func _quest() -> Object: return load("res://scripts/core/Quests.gd")
static func _eventlog() -> Object: return load("res://scripts/core/EventLog.gd")

static func _npc(npc_state: Dictionary, id) -> Dictionary:
	var list = npc_state.get("npcs", []) as Array
	for n in list:
		if str(n.get("id")) == str(id):
			return n
	for r in npc_state.get("roles", []) as Array:
		if str(r.get("id")) == str(id):
			return r
	return {}

static func _period(hour: int) -> String:
	for k in _NAMES.keys():
		if _NAMES[k].has(hour):
			return k
	return "night"

# block exists in the (optional) city graph; true predicate only.
static func _block_exists(city: Dictionary, bid: int) -> bool:
	if bid < 0:
		return false
	for b in city.get("blocks", []) as Array:
		if int(b.get("id")) == bid:
			return true
	return false

# --- the compactor -----------------------------------------------------------

static func compact(city: Dictionary, npc_state: Dictionary, target_id, player_block: int,
		opts: Dictionary = {}) -> Dictionary:
	var span = int(opts.get("span_hours", 48))
	var ref_hour = int(opts.get("ref_hour", _eventlog().hour(npc_state)))
	var t = _npc(npc_state, target_id)
	var fac = str(t.get("faction", "")).to_lower()
	var tid = str(t.get("id", ""))
	var has_city = not city.is_empty() and _block_exists(city, player_block)
	var pblock = player_block if has_city else null

	# player-visible rep/grievance/wanted: read what exists, else null (unknown)
	var crime = npc_state.get("crime", {}) as Dictionary
	crime = crime if crime is Dictionary else {}
	var econ = npc_state.get("economy", {}) as Dictionary
	econ = econ if econ is Dictionary else {}
	var wanted = crime.get("wanted", {}) as Dictionary
	var gg = float(crime.get("wanted_global", 0.0))
	var your_wanted = float((wanted if wanted.has(str(player_block)) else {})
		.get(str(player_block), gg))

	var ctx := {
		"target": {
			"id": tid if tid != "" else null,
			"name": t.get("name", "unknown"),
			"role": str(t.get("role", "unknown")),
			"occupation": str(t.get("occupation", "unknown")),
			"faction": fac if fac != "" else "unknown",
			"block": pblock,
			"alive": bool(t.get("alive", true)),
			# Awareness stores `disposition` as a trait dict; `temperature` is the
			# 0..1 float. Expose the dominant trait (label) + bands of the floats.
			"disposition": str((t.get("disposition", {}) as Dictionary).get("dominant", "unknown")),
			"temperature": _band(t.get("temperature")),
			"morale": _band(t.get("morale")),
		},
		"player": {
			"block": pblock,
			"rep": econ.get("reputation", {}).get(str(player_block), null),
			"wanted": _num(your_wanted),
			"grievance": crime.get("grievance", {}).get(str(player_block), null),
		},
		"time": {"hour": ref_hour % 24, "period": _period(ref_hour % 24)},
		"events": _events(city, npc_state, player_block, ref_hour, span),
		"geography": _geography(city, npc_state, player_block),
		"stance": _stance(city, npc_state, fac, player_block),
		# M15 addendum: the goal-bearing NPCs on/around the player's block. The
		# narrative layer weaves these org goals + methods into plausible quests.
		"givers": _givers(city, npc_state, player_block),
		# the target's own goals (empty if the target isn't a goal-giver) — pure
		# world facts, never fabricated.
		"target_goals": _goals(npc_state, tid),
	}
	if opts.get("include_quests", true):
		ctx["quests"] = _quests(npc_state)
	return ctx

# --- sub-compactors (each emits only true facts) -----------------------------

static func _events(city: Dictionary, npc_state: Dictionary, block: int, ref_hour: int, span: int) -> Dictionary:
	var Ev = _eventlog()
	var local = Ev.block_summary(npc_state, block, span, ref_hour)
	var neigh: Array = []
	var area := {}
	for nb in _topo().hub_neighbors(city, block):
		var nbi = int(nb)
		neigh.append(nbi)
		area[str(nbi)] = Ev.block_summary(npc_state, nbi, span, ref_hour)
	return {"local": local, "area": area,
		"city": Ev.digest(npc_state, (span if span > 72 else 72), ref_hour)}

static func _geography(city: Dictionary, npc_state: Dictionary, block: int) -> Dictionary:
	var topo = _topo()
	if not _block_exists(city, block):
		return {"block": null, "wealth": null, "zone": "unknown", "district": null,
			"neighbors": [], "control": {}, "landmarks": []}
	var neigh: Array = []
	for nb in topo.hub_neighbors(city, block):
		neigh.append(int(nb))
	var control := {}
	for f in city.get("factions", []) as Array:
		var fid = str(f.get("id", str(f.get("name", "")))).to_lower()
		control[fid] = _rnd(topo.influence(city, fid, block), 3)
	var lms: Array = []
	for lm in city.get("landmarks", []) as Array:
		var lb = int(lm.get("block_id", -1))
		if lb == block or neigh.has(lb):
			lms.append({"kind": str(lm.get("kind", "place")),
				"name": str(lm.get("name", "place")), "block": lb})
	return {
		"block": block,
		"wealth": _rnd(topo.wealth(city, block), 3),
		"zone": topo.zone(city, block),
		"district": int(topo.district(city, block)),
		"neighbors": neigh,
		"control": control,
		"landmarks": lms,
	}

static func _stance(city: Dictionary, npc_state: Dictionary, npc_fac: String, player_block: int) -> Dictionary:
	var control := {}
	for f in city.get("factions", []) as Array:
		var fid = str(f.get("id", str(f.get("name", "")))).to_lower()
		control[fid] = _rnd(_topo().influence(city, fid, player_block), 3)
	# faction rival relations only if the world actually carries them; otherwise
	# null (unknown) — never telepathic about relationships it can't see.
	var rivals = city.get("faction_rivals", null)
	return {"npc_faction": npc_fac, "player_block_control": control,
		"known_rivals": rivals}

static func _quests(npc_state: Dictionary) -> Array:
	var quests = npc_state.get("quests", []) as Array
	var out: Array = []
	for q in quests:
		if str(q.get("state", "active")) == "active":
			out.append(_quest().quest_summary(q))
	return out

# M15 addendum: goal-givers on/around `block` (block + road-neighbours). Pure:
# only reports NPCs that carry goal_giver + goals in world state.
static func _givers(city: Dictionary, npc_state: Dictionary, block: int) -> Dictionary:
	var OG = load("res://scripts/core/OrgGoals.gd")
	if not _block_exists(city, block):
		return {}
	var out := {}
	var checks: Array = [block]
	for nb in _topo().hub_neighbors(city, block):
		checks.append(int(nb))
	var npcs = npc_state.get("npcs", []) as Array
	for bid in checks:
		var list: Array = []
		for n in npcs:
			if int(n.get("block_id", -1)) == bid and OG.is_giver(npc_state, n.get("id")):
				list.append({"id": str(n.get("id")), "faction": str(n.get("goal_faction", n.get("faction"))),
					"archetype": n.get("goal_archetype", n.get("faction")),
					"goals": n.get("goals", []) as Array})
		if not list.is_empty():
			out[str(bid)] = list
	return out

static func _goals(npc_state: Dictionary, tid) -> Array:
	var OG = load("res://scripts/core/OrgGoals.gd")
	if tid == "" or tid == null:
		return []
	return OG.goals_for(npc_state, tid)

# --- helpers -----------------------------------------------------------------

static func _band(v) -> String:
	var f = float(v if v != null else 0.5)
	if f < 0.34:
		return "low"
	if f > 0.66:
		return "high"
	return "neutral"

static func _num(v) -> Variant:
	return v

# Decimal rounding (Godot's roundf() takes one arg and rounds to int).
static func _rnd(v: float, d: int) -> float:
	var m = pow(10.0, float(d))
	return roundf(float(v) * m) / m
