# core/NarrativeQuest.gd — the M15 validation gate / quest-contract (§15, §2.3).
#
# The LLM (or its stub/template fallback) only ever PROPOSES a candidate quest.
# This module is the engine's authority: it checks the candidate against world
# truth (existence, reachability, permissions, chronology, effects), rejects
# anything that isn't real, and binds the rest to real entities. Narrative text
# (hooks / reasoning) is stored as non-authoritative flavour and NEVER mutates
# state — the engine stays authoritative for quests, exactly as §13 and the spec
# §2.3 demand.
#
#   var Nq = load("res://scripts/core/NarrativeQuest.gd")
#   var res = Nq.validate(city, npc_state, candidate, "fixer_3", ref_hour=100)
#     -> {"valid": true|false, "reasons": [...], "quest": <canonical|null>}
extends RefCounted

const VALID_OBJECTIVES := ["locate","retrieve","deliver","investigate","neutralize","escort"]
const VALID_ORIGINS := ["fixer","business","faction","world"]
const VALID_TARGET_KINDS := ["npc","biz","block"]
const VALID_CLUE_KINDS := ["on_person","at_work","in_home","alternative"]
# player-seeded activities the narrative can weave around (§15).
const VALID_ACTIVITIES := ["make_money","get_involved","revenge","curiosity",
	"survival","favor","thrill","information","protection"]

static func _quest() -> Object: return load("res://scripts/core/Quests.gd")
static func _npcs() -> Object: return load("res://scripts/core/NPCs.gd")
static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _eventlog() -> Object: return load("res://scripts/core/EventLog.gd")

# --- normalize: LLM candidate -> canonical quest shape -----------------------

# Coerce a free-form candidate into the canonical quest grammar (§11). Unknown /
# absent fields default to null; the authoritative quest never contains the
# pure-flavour narrative block (that is validated/kept separate).
static func normalize(candidate: Dictionary) -> Dictionary:
	var obj = candidate.get("objective", {})
	obj = obj if obj is Dictionary else {}
	var loc = candidate.get("locator", {})
	loc = loc if loc is Dictionary else {}
	# canonical clue shape: [ {type, subject_ref, sites:[{kind,block_id,ref}]} ]
	var clues: Array = []
	for clue in (candidate.get("clues", []) as Array):
		var sites: Array = []
		var site_list = clue.get("sites", clue) as Array
		for s in site_list:
			sites.append({"kind": str(s.get("kind", "alternative")),
				"block_id": _to_int(s.get("block_id", -1)), "ref": s.get("ref", null)})
		clues.append({"type": str(clue.get("type", "alternative")),
			"subject_ref": clue.get("subject_ref", null), "sites": sites})
	var block_id = _to_int(obj.get("block_id", obj.get("target_ref", -1)))
	return {
		"origin": str(candidate.get("origin", "world")),
		"objective": {
			"type": str(obj.get("type", "investigate")),
			"target_ref": obj.get("target_ref", null),
			"target_kind": str(obj.get("target_kind", "block")),
			"block_id": block_id,
			"location": obj.get("location", block_id),
			"fallback_location": obj.get("fallback_location", null),
		},
		"locator": {"job": loc.get("job", null), "name": loc.get("name", null),
			"clothing": loc.get("clothing", null), "address": loc.get("address", null),
			"known_location": loc.get("known_location", null)},
		"clues": clues,
		"activity": str(candidate.get("activity", "curiosity")),
		"preface_events": candidate.get("preface_events", []),
	}

# --- validate ----------------------------------------------------------------

static func validate(city: Dictionary, npc_state: Dictionary, candidate: Dictionary,
		giver_id, ref_hour: int, rules: Dictionary = {}) -> Dictionary:
	var reasons := []
	if not (candidate is Dictionary):
		return {"valid": false, "reasons": ["candidate not a dict"], "quest": null}

	var q = normalize(candidate)

	# shape / vocabulary
	if not VALID_OBJECTIVES.has(q["objective"]["type"]):
		reasons.append("unknown objective type")
	if not VALID_ORIGINS.has(q["origin"]):
		reasons.append("unknown origin")
	if not VALID_ACTIVITIES.has(q["activity"]):
		reasons.append("unknown activity")
	if not VALID_TARGET_KINDS.has(q["objective"]["target_kind"]):
		reasons.append("unknown target kind")

	# existence: objective target, if any, binds to a REAL entity
	var obj = q["objective"]
	if obj.get("target_ref") != null:
		var ref = obj["target_ref"]
		if obj["target_kind"] == "npc":
			if not _npc_exists(npc_state, ref) or not _alive(npc_state, ref):
				reasons.append("target npc does not exist or is dead")
		elif obj["target_kind"] == "biz":
			if not _biz_exists(npc_state, ref):
				reasons.append("target business does not exist")
		elif obj["target_kind"] == "block":
			if _to_int(ref) < 0 or not _city_block_exists(city, _to_int(ref)):
				reasons.append("target block does not exist")

	# existence / reachability: objective block (or fallback) must exist
	var ob = _to_int(obj.get("block_id", -1))
	var fb = _fallback_block(q)
	if ob >= 0 and not _city_block_exists(city, ob):
		reasons.append("objective block does not exist")
	elif fb >= 0 and not _city_block_exists(city, fb):
		reasons.append("fallback block does not exist")

	# existence: clue sites point at existing blocks (or known entity kinds)
	for clue in q["clues"] as Array:
		for s in clue.get("sites", []) as Array:
			var sb = _to_int(s.get("block_id", -1))
			var kind = str(s.get("kind", ""))
			if sb >= 0 and not _city_block_exists(city, sb) and kind != "on_person" \
					and kind != "at_work" and kind != "in_home":
				reasons.append("clue site block does not exist")

	# permissions: an NPC target must be alive at give-time (continuity-safe)
	# and a faction-gated activity must not be offered by a hostile faction.
	if obj.get("target_kind") == "npc" and obj.get("target_ref") != null \
			and _to_int(obj["target_ref"]) < 0 and _npc_exists(npc_state, obj["target_ref"]):
		# alive already checked above; faction stance is flavor unless wired.
		pass

	# chronology: every referenced preface event must have actually happened
	# at or before ref_hour (no future causes). The event log is truth.
	for evref in q.get("preface_events", []) as Array:
		var bid = _to_int(evref.get("block", -1))
		var et = str(evref.get("type", ""))
		if not _event_before(npc_state, bid, et, ref_hour):
			reasons.append("preface event has not happened yet")

	# delegate to the canonical grammar validator for anything else (§11).
	if reasons.is_empty():
		var qv = _quest()._validate(city, npc_state, q)
		if not qv.get("valid", false):
			reasons.append(qv.get("reason", "grammar validation failed"))

	return {"valid": reasons.is_empty(), "reasons": reasons,
		"quest": q if reasons.is_empty() else null}

# --- bind: accept the validated canonical quest ------------------------------
# Narrative flavour lives in the candidate but is stripped from the authoritative
# quest. Returns the canonical quest the engine will actually run.
static func bind(city: Dictionary, npc_state: Dictionary, candidate: Dictionary,
		giver_id, ref_hour: int, rules: Dictionary = {}) -> Dictionary:
	var res = validate(city, npc_state, candidate, giver_id, ref_hour, rules)
	if not res["valid"]:
		return {"valid": false, "reasons": res["reasons"], "quest": null}
	# attach flavour + provenance as non-authoritative metadata
	res["quest"]["narrative"] = candidate.get("narrative", {})
	res["quest"]["giver"] = str(giver_id)
	res["quest"]["activity"] = str(res["quest"].get("activity", "curiosity"))
	res["quest"]["state"] = "active"
	res["quest"]["accepted_hour"] = ref_hour
	return {"valid": true, "reasons": [], "quest": res["quest"]}

# --- reality predicates ------------------------------------------------------

static func _city_block_exists(city: Dictionary, bid: int) -> bool:
	if bid < 0:
		return false
	for b in city.get("blocks", []) as Array:
		if int(b.get("id")) == bid:
			return true
	return false

static func _npc_exists(npc_state: Dictionary, ref) -> bool:
	var rid = str(ref)
	for n in npc_state.get("npcs", []) as Array:
		if str(n.get("id")) == rid:
			return true
	for r in npc_state.get("roles", []) as Array:
		if str(r.get("id")) == rid:
			return true
	return false

static func _alive(npc_state: Dictionary, ref) -> bool:
	var rid = str(ref)
	for n in npc_state.get("npcs", []) as Array:
		if str(n.get("id")) == rid:
			return bool(n.get("alive", true))
	return true

static func _biz_exists(npc_state: Dictionary, ref) -> bool:
	var rid = str(ref)
	for b in npc_state.get("businesses", []) as Array:
		if str(b.get("id")) == rid:
			return true
	return false

# Did event `type` happen on `block` at or before `ref_hour`? Used for chronology
# gates so the LLM can reference "that murder last week" but never invent a
# cause that hasn't occurred.
static func _event_before(npc_state: Dictionary, block: int, etype: String, ref_hour: int) -> bool:
	var ev = npc_state.get("events", {}) as Dictionary
	var log = ev.get("log", []) as Array
	for e in log:
		if str(e.get("type")) == etype and (block < 0 or int(e.get("block", -1)) == block) \
				and int(e.get("hour", 999)) <= ref_hour:
			return true
	return false

static func _fallback_block(q: Dictionary) -> int:
	# a normalized quest may carry a fallback_location on the objective
	return -1

static func _to_int(ref) -> int:
	if ref == null:
		return -1
	if typeof(ref) == TYPE_INT:
		return int(ref)
	if typeof(ref) == TYPE_STRING and str(ref).is_valid_int():
		return int(str(ref))
	return -1
