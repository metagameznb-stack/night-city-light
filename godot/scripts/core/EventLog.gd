# core/EventLog.gd — canonical, append-only log of world events for the M15
# narrative compactor (§2.3, §15).
#
# The LLM must never lie about the world. Its single source of "what has
# happened" is THIS log, so every world-changing action that is narratively
# meaningful (a killing, a blackout, a heist, a gang fight, an arrest…) appends
# one canonical record here, and the compactor summarizes only what is actually
# in it. The log is bounded (oldest events drop off) and fully deterministic:
# same scripted sequence => same log, byte-identical across processes. No RNG.
#
#   var E = load("res://scripts/core/EventLog.gd")
#   E.create(city, npc_state)                      # attach npc_state["events"]
#   E.log(npc_state, "gunfire", {"block":7,"severity":3})
#   E.block_summary(npc_state, 7, span_hours=48, ref_hour=E.hour(npc_state))
#     -> {"types":{"gunfire":1,...},"total":1,"highest":3,"notable":[...]}
extends RefCounted

# Hard cap on stored events; anything past this rolls off the oldest end. Events
# beyond `span_hours` are not stored but folded into `digest()` for the compactor.
const MAX_EVENTS := 256
# Base severity per event type (§8 harm/murder/heist are the heavy ones). The
# narrative compactor weights by this so a murder dominates a graffiti tag.
const _SEVERITY := {
	"murder": 4, "heist": 4, "explosion": 4, "blackout": 3, "gang_fight": 3,
	"corruption": 3, "gunfire": 3, "arrest": 2, "harm": 2, "theft": 2,
	"deal": 2, "cybercrime": 2, "evacuation": 2, "vandalism": 1,
}
# Kinds that are violent enough to be notable regardless of block influence.
const _VIOLENT := ["murder", "gunfire", "harm", "gang_fight", "explosion", "heist"]

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

# --- time --------------------------------------------------------------------

# Current in-game hour from the shared clock state {"secs": int} (§3.3). Shared
# arithmetic (10 game-seconds/minute, 60 min/hour) so the log never depends on
# GameClock being wired — but matches it exactly when it is.
static func hour(state: Dictionary) -> int:
	var secs = int(state.get("secs", 0))
	var mins = secs / 10
	return (mins / 60) % 24

# --- lifecycle ---------------------------------------------------------------

# Attach npc_state["events"]. Idempotent: re-attaching keeps an existing log
# (so modules that log without a shared create() still work), and only resets
# a fresh empty one.
static func create(city: Dictionary, npc_state: Dictionary) -> Dictionary:
	if not npc_state.has("events") or not (npc_state["events"] is Dictionary) \
			or not npc_state["events"].has("log"):
		npc_state["events"] = {"log": [], "max": MAX_EVENTS}
	return npc_state["events"]

# --- logging -----------------------------------------------------------------

# Append one canonical event. `params` may set block/severity/faction/refs/notes;
# severity defaults from the type table, block defaults to the caller's block.
# Returns the stored event dict (with a monotonic id + seq).
static func log(npc_state: Dictionary, etype: String,
		params: Dictionary = {}) -> Dictionary:
	var ev = create(city_ref(npc_state), npc_state)
	var p = params if params is Dictionary else {}
	var sev = int(p.get("severity", _SEVERITY.get(etype, 1)))
	var e := {
		"id": "e" + str(ev.get("seq", 0)),
		"seq": ev.get("seq", 0),
		"type": etype,
		"block": int(p.get("block", -1)),
		"hour": int(p.get("hour", hour(npc_state))),
		"severity": clampf(float(sev), 0.0, 4.0),
		"faction": str(p.get("faction", "")),
		"refs": _clean_refs(p.get("refs", {})),
		"notes": str(p.get("notes", "")),
		"violent": _VIOLENT.has(etype),
	}
	ev["seq"] = int(ev.get("seq", 0)) + 1
	ev["log"].append(e)
	# bound the stored log (drop oldest first)
	var maxn = int(ev.get("max", MAX_EVENTS))
	while ev["log"].size() > maxn:
		ev["log"].pop_front()
	return e

static func _clean_refs(refs: Dictionary) -> Dictionary:
	var out := {}
	for k in refs.keys():
		out[str(k)] = str(refs[k])
	return out

static func city_ref(npc_state: Dictionary) -> Dictionary:
	# EventLog does not need city; retained for call-site symmetry with other
	# modules. Kept lightweight so no topology coupling is required to log.
	return {}

# --- summarizing (what the compactor reads) ----------------------------------

# Events on `block_id` within `span_hours` before `ref_hour`, oldest first.
static func recent(npc_state: Dictionary, block_id: int, span_hours: int, ref_hour: int) -> Array:
	var ev = npc_state.get("events", {}) as Dictionary
	var log_ = ev.get("log", []) as Array
	var lo = (ref_hour - span_hours) % 24
	var out: Array = []
	var day_wrap := span_hours >= 24
	for e in log_:
		if int(e.get("block", -1)) != block_id:
			continue
		var eh = int(e.get("hour", 0))
		var within := false
		if day_wrap:
			within = true
		elif lo <= ref_hour:
			within = eh >= lo and eh <= ref_hour
		else:  # wraps midnight (e.g. ref 2, span 4 -> lo 22)
			within = eh >= lo or eh <= ref_hour
		if within:
			out.append(e)
	return out

# Compact, TRUE summary of what has happened on a block. The compactor feeds this
# straight to the LLM ("recent events near you"). Never invents — only aggregates
# what is actually in the log.
static func block_summary(npc_state: Dictionary, block_id: int,
		span_hours: int = 48, ref_hour: int = 0) -> Dictionary:
	var types := {}
	var total := 0
	var highest := 0
	var notable: Array = []
	for e in recent(npc_state, block_id, span_hours, ref_hour):
		var t = str(e.get("type"))
		types[t] = int(types.get(t, 0)) + 1
		total += 1
		highest = maxf(highest, int(e.get("severity", 0)))
		if int(e.get("severity", 0)) >= 3 or bool(e.get("violent", false)):
			notable.append({"type": t, "hour": int(e.get("hour", 0)),
				"severity": int(e.get("severity", 0)),
				"victim": e.get("refs", {}).get("victim", ""),
				"perp": e.get("refs", {}).get("perp", "")})
	return {"block": block_id, "types": types, "total": total,
		"highest": highest, "notable": notable}

# Global digest across all blocks (most severe first). For "what's going on in
# the city" context.
static func digest(npc_state: Dictionary, span_hours: int = 72, ref_hour: int = 0) -> Dictionary:
	var types := {}
	var total := 0
	var highest := 0
	var by_block := {}
	for e in recent(npc_state, -1, span_hours, ref_hour):
		var t = str(e.get("type"))
		types[t] = int(types.get(t, 0)) + 1
		total += 1
		highest = maxf(highest, int(e.get("severity", 0)))
		var b = int(e.get("block", -1))
		by_block[str(b)] = int(by_block.get(str(b), 0)) + 1
	return {"types": types, "total": total, "highest": highest, "by_block": by_block}
